#!/usr/bin/env bash
# Boot the built image in QEMU and check the appliance end to end.
#   qemu-smoketest.sh [target] [out_dir]
#
# Scenarios:
#   1. ISO boot with a prepared data disk: SSH key login, headscale running
#      unprivileged with no capabilities, /health reachable through the
#      443 -> 8443 DNAT, the initial ACL policy imported into the database
#      with its comments and readable through the REST API, KEYMAP from the data disk is loaded, the QEMU guest
#      agent (x86_64) answers but refuses exec/file/password RPCs and reboots
#      the guest, state and SSH host key survive the reboot. Remote syslog
#      (LOG_* settings) reaches a UDP receiver on the host. A system UCI
#      override is applied after the reboot without changing ttylogin.
#      The WireGuard tunnel (WG_* settings) comes up with a persistent key; with
#      wireguard-tools and passwordless sudo on the host, a host-side peer checks
#      the handshake, traffic out, SSH over the tunnel from the allowed source
#      only, and that the tunnel accepts no other inbound traffic.
#      The uplink uses static IPv4 and IPv6 addresses and DNS (NET_* settings,
#      slirp's addresses), not DHCP; scenarios 2-4 use DHCP.
#      The log and the DHCP client ID survive the reboot. A backup made while
#      headscale runs is restored to a new data disk (1b), with new settings:
#      WireGuard in server mode, where a peer connects (over loopback).
#   2. Direct kernel boot (PXE path) with an EMPTY data disk: config is seeded
#      and headscale refuses to start until CHANGE-ME placeholders are gone;
#      without a guest agent channel the agent stays off. The serial console
#      shows the status screen and menu; other input gives no shell, "root
#      shell" opens one without a password and logs it, and "exit" returns
#      to the menu. Then a config is filled in: a broken one is refused with the
#      reason, a good one starts headscale with the policy imported first.
#      IPv6 is automatic (SLAAC) with a fixed interface ID (NET_IPV6_IFACEID).
#      Remote syslog to a WireGuard prefix while the tunnel is off is blocked
#      instead of going out over the uplink in plain text. SSH_ALLOW_FROM is
#      unset, so SSH is open from anywhere (the default), still rate limited.
#      SSH bans (banIP, scenario 1): a bot login gets its source blocked, the
#      uplink subnet never.
#   3. Direct kernel boot without any data disk: fail closed; the console menu
#      shows why, and its root shell works for recovery.
#   4. Data disk with SSH, remote syslog and WireGuard settings but without the
#      *_ENABLE switches: all three stay off (SSH port closed, no syslog sent).
#      NET_IPV6="off": the uplink has no IPv6 address at all, no wan6.
. "$(dirname "$0")/lib.sh"

load_target "${1:-x86_64}"
OUT_DIR="$(realpath "${2:-$REPO_ROOT/out/$TARGET}")"
WORK="$REPO_ROOT/build/smoketest-$TARGET"
BOOT_TIMEOUT="${BOOT_TIMEOUT:-600}"
. "$OUT_DIR/headscale-os-$TARGET-build-info.env"

ISO="$OUT_DIR/headscale-os-$TARGET.iso"
KERNEL="$OUT_DIR/headscale-os-$TARGET-kernel"
INITRD="$OUT_DIR/headscale-os-$TARGET-initrd"
SSH_PORT=$((20000 + RANDOM % 10000))
HTTP_PORT=$((SSH_PORT + 1))
SYSLOG_PORT=$((SSH_PORT + 2))
WG_PORT=$((SSH_PORT + 3))

rm -rf "$WORK"; mkdir -p "$WORK"
QEMU_PID="" SYSLOG_PID="" WG_LINK=""
# SSH control socket: one TCP connection for all checks, so the guest's per-source
# SSH rate limit is not hit. Short path: unix sockets are limited to ~104 bytes.
MUX_DIR="$(mktemp -d "${TMPDIR:-/tmp}/hsos-mux.XXXXXX")"
cleanup() {
	ssh -o ControlPath="$MUX_DIR/m" -O exit mux 2>/dev/null || true
	rm -rf "$MUX_DIR"
	[ -n "$QEMU_PID" ] && kill "$QEMU_PID" 2>/dev/null
	[ -n "$SYSLOG_PID" ] && kill "$SYSLOG_PID" 2>/dev/null
	[ -n "$WG_LINK" ] && sudo -n ip link del "$WG_LINK" 2>/dev/null
	true
}
trap cleanup EXIT

accel="-accel tcg"
[ -w /dev/kvm ] && [ "$TARGET" = x86_64 ] && [ "$(uname -m)" = x86_64 ] && accel="-accel kvm"

fails=0
pass() { printf '  \033[32mPASS\033[0m %s\n' "$*"; }
failed() { printf '  \033[31mFAIL\033[0m %s\n' "$*"; fails=$((fails + 1)); }
skip() { printf '  \033[33mSKIP\033[0m %s\n' "$*"; }
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then pass "$d"; else failed "$d"; fi; }

SERIAL_SOCK="$WORK/serial.sock"
qemu_start() {
	# qemu_start <serial-log> <boot args...>
	# With CONSOLE=1 the serial port is also a unix socket for serial-console.py.
	local logf="$1"; shift
	local serial=(-serial "file:$logf")
	if [ "${CONSOLE:-0}" = 1 ]; then
		rm -f "$SERIAL_SOCK"
		serial=(-chardev "socket,id=ser0,path=$SERIAL_SOCK,server=on,wait=off,logfile=$logf" -serial chardev:ser0)
	fi
	# shellcheck disable=SC2086
	$QEMU_SYSTEM $QEMU_MACHINE_ARGS $QEMU_FIRMWARE_ARGS $accel -m 1024 -smp 2 \
		-display none -monitor none "${serial[@]}" \
		-netdev "user,id=n0,hostfwd=tcp:127.0.0.1:$SSH_PORT-:22,hostfwd=tcp:127.0.0.1:$HTTP_PORT-:443" \
		-device virtio-net-pci,netdev=n0,romfile= \
		"$@" &
	QEMU_PID=$!
}

console() { python3 -I "$REPO_ROOT/scripts/serial-console.py" "$SERIAL_SOCK" "$@"; }

qemu_stop() {
	ssh -o ControlPath="$MUX_DIR/m" -O exit mux 2>/dev/null || true
	[ -n "$QEMU_PID" ] && kill "$QEMU_PID" 2>/dev/null; wait "$QEMU_PID" 2>/dev/null || true; QEMU_PID=""
}

# ServerAlive*: after a reboot the old master notices the dead connection within seconds
SSH=(ssh -q -p "$SSH_PORT" -i "$WORK/id_ed25519" -o BatchMode=yes -o ConnectTimeout=5
	-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null
	-o ControlMaster=auto -o ControlPath="$MUX_DIR/m" -o ControlPersist=30
	-o ServerAliveInterval=2 -o ServerAliveCountMax=3 root@127.0.0.1)
gssh() { "${SSH[@]}" "$@"; }

wait_for() {
	# wait_for <description> <timeout> <command...>
	local what="$1" t="$2" i=0; shift 2
	while ! "$@" >/dev/null 2>&1; do
		i=$((i + 5)); [ $i -ge "$t" ] && { log "timeout waiting for $what"; return 1; }
		sleep 5
	done
}

hostkey() { ssh-keyscan -T 5 -t ed25519 -p "$SSH_PORT" 127.0.0.1 2>/dev/null | awk '{print $3}'; }

# ----------------------------------------------------------------------------
log "Preparing test data disk"
ssh-keygen -q -t ed25519 -N '' -f "$WORK/id_ed25519"
sed -e 's|https://CHANGE-ME.example.com|http://smoketest.invalid|' \
	-e 's|"CHANGE-ME@example.com"|""|' \
	-e 's|"CHANGE-ME.example.com"|""|' \
	-e 's|CHANGE-ME.tailnet.internal|smoketest.tailnet.internal|' \
	-e '/controlplane.tailscale.com/d' -e 's|^  urls:$|  urls: []|' \
	"$REPO_ROOT/files/etc/headscale/config.template.yaml" > "$WORK/config.yaml"
! grep -v '^[[:space:]]*#' "$WORK/config.yaml" | grep -q CHANGE-ME || die "test config still contains CHANGE-ME"
# WireGuard peer on the host: a real key pair if wireguard-tools is installed
if command -v wg >/dev/null; then
	(umask 077; wg genkey > "$WORK/wg-host.key")
	WG_HOST_PUB="$(wg pubkey < "$WORK/wg-host.key")"
else
	WG_HOST_PUB="xTIBA5rboUvnH4htodjb6e697QjLERt1NAB4mZqp8Dg="
fi
# 10.0.2.2 is the host in QEMU user networking (slirp), reached on its 127.0.0.1
printf '%s\n' 'SSH_ENABLE="1"' 'SSH_ALLOW_FROM="10.0.2.2/32"' 'KEYMAP="fr-latin9"' \
	'LOG_ENABLE="1"' 'LOG_IP="10.0.2.2"' "LOG_PORT=\"$SYSLOG_PORT\"" 'LOG_PROTO="udp"' \
	'WG_ENABLE="1"' 'WG_ADDRESS="10.99.0.2/32"' "WG_PEER_PUBLIC_KEY=\"$WG_HOST_PUB\"" \
	"WG_PEER_ENDPOINT=\"10.0.2.2:$WG_PORT\"" 'WG_PEER_ALLOWED_IPS="10.99.0.0/24"' 'WG_KEEPALIVE="5"' 'WG_SSH_ALLOW_FROM="10.99.0.1/32"' \
	'NET_IPV4="10.0.2.15/24"' 'NET_IPV4_GATEWAY="10.0.2.2"' 'NET_IPV6="fec0::15/64 fd00:5:4::15/64"' 'NET_IPV6_GATEWAY="fec0::2"' \
	'NET_DNS="10.0.2.3 fec0::3"' \
	> "$WORK/headscale-os.conf"
# remote syslog receiver: appends every datagram to syslog.txt
python3 -I -c '
import socket, sys
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(("127.0.0.1", int(sys.argv[1])))
with open(sys.argv[2], "ab", buffering=0) as f:
    while True:
        f.write(s.recv(65535) + b"\n")
' "$SYSLOG_PORT" "$WORK/syslog.txt" &
SYSLOG_PID=$!
# initial ACL policy with comments: imported into the database on the first start
cat > "$WORK/policy.hujson" <<'POLICY'
// smoketest policy
{
  "groups": { "group:smoketest": ["smoketest@"] },
  // smoketest-comment: must survive the import
  "acls": [{ "action": "accept", "src": ["*"], "dst": ["*:*"] }],
}
POLICY
"$REPO_ROOT/scripts/prepare-data-disk.sh" --size 256M --ssh-key "$WORK/id_ed25519.pub" \
	--config "$WORK/config.yaml" --conf "$WORK/headscale-os.conf" --policy "$WORK/policy.hujson" "$WORK/data.img"
# "server" (scenario 1b) = WireGuard server. Its peer's key pair: the last 32 bytes of the
# DER encodings, so that the host needs no wireguard-tools
openssl genpkey -algorithm X25519 -outform DER -out "$WORK/wg-peer.der"
WG_PEER_KEY="$(tail -c 32 "$WORK/wg-peer.der" | base64)"
WG_PEER_PUB="$(openssl pkey -inform DER -in "$WORK/wg-peer.der" -pubout -outform DER | tail -c 32 | base64)"
printf '%s\n' 'SSH_ENABLE="1"' 'SSH_ALLOW_FROM="10.0.2.2/32"' \
	'WG_ENABLE="1"' 'WG_MODE="server"' 'WG_ADDRESS="10.99.0.1/24"' \
	"WG_PEER1_PUBLIC_KEY=\"$WG_PEER_PUB\"" 'WG_PEER1_ALLOWED_IPS="10.99.0.2/32"' > "$WORK/server.conf"
# "empty" = no headscale config yet; SSH only lets scenario 2 look inside.
# No SSH_ALLOW_FROM: the default "any" must apply.
# Remote syslog aimed at a tunnel prefix (here the slirp host 10.0.2.2, where the
# receiver listens) while the tunnel is off: it must be blocked, not sent.
printf '%s\n' 'SSH_ENABLE="1"' \
	'LOG_ENABLE="1"' 'LOG_IP="10.0.2.2"' "LOG_PORT=\"$SYSLOG_PORT\"" 'LOG_PROTO="udp"' \
	'WG_PEER_ALLOWED_IPS="10.0.2.2/32"' \
	'NET_IPV6_IFACEID="::253"' 'NET_IPV6_REQADDRESS="none"' 'NET_IPV6_PEERDNS="0"' > "$WORK/empty.conf"
"$REPO_ROOT/scripts/prepare-data-disk.sh" --size 64M --ssh-key "$WORK/id_ed25519.pub" --conf "$WORK/empty.conf" "$WORK/empty.img"
# "off" = SSH, remote syslog and WireGuard configured, but no *_ENABLE switch
# ... and NET_IPV6="off": no IPv6 on the uplink
grep -v '_ENABLE=' "$WORK/headscale-os.conf" | sed 's/^NET_IPV6=.*/NET_IPV6="off"/' > "$WORK/off.conf"
"$REPO_ROOT/scripts/prepare-data-disk.sh" --size 64M --ssh-key "$WORK/id_ed25519.pub" --conf "$WORK/off.conf" "$WORK/off.img"

# settings template: every setting commented out, installed when --conf is not given
TEMPLATE="$REPO_ROOT/files/etc/headscale-os/headscale-os.conf.template"
check "conf template sets nothing" sh -c '! grep -Ev "^[[:space:]]*(#|\$)" "$1"' _ "$TEMPLATE"
check "conf template mentions every setting" sh -c 'for v in $(grep -ohE "(conf_get|switch_on) [A-Z0-9_]+" "$1" "$3" "$4" "$5" | cut -d" " -f2 | sort -u); do grep -q "^# $v=" "$2" || { echo "missing $v"; exit 1; }; done' \
	_ "$REPO_ROOT/files/etc/init.d/headscale-os-data" "$TEMPLATE" "$REPO_ROOT/files/etc/init.d/headscale-os-log" "$REPO_ROOT/files/etc/init.d/headscale-os-backup" "$REPO_ROOT/files/usr/sbin/headscale-os-backup"
"$REPO_ROOT/scripts/prepare-data-disk.sh" --size 16M "$WORK/template.img" 2>/dev/null
check "data disk without --conf gets the template" \
	sh -c 'debugfs -R "cat /etc/headscale-os.conf" "$1" 2>/dev/null | cmp -s - "$2"' _ "$WORK/template.img" "$TEMPLATE"
rm -f "$WORK/template.img"

DISK=(-drive "file=$WORK/data.img,format=raw,if=none,id=d0" -device virtio-blk-pci,drive=d0)
EMPTY=(-drive "file=$WORK/empty.img,format=raw,if=none,id=d0" -device virtio-blk-pci,drive=d0)
OFF=(-drive "file=$WORK/off.img,format=raw,if=none,id=d0" -device virtio-blk-pci,drive=d0)
CD=(-drive "file=$ISO,media=cdrom,if=none,id=cd0,readonly=on" -device virtio-scsi-pci -device scsi-cd,drive=cd0,bootindex=0)

# QEMU guest agent channel (like Proxmox "QEMU Guest Agent: enabled"), if the image has the agent
QGA=() QGA_SOCK="$WORK/qga.sock"
if grep -q '^qemu-ga ' "$OUT_DIR/headscale-os-$TARGET.manifest"; then
	QGA=(-chardev "socket,path=$QGA_SOCK,server=on,wait=off,id=qga0"
		-device virtio-serial -device "virtserialport,chardev=qga0,name=org.qemu.guest_agent.0")
fi
qga() { python3 -I "$REPO_ROOT/scripts/qga-cmd.py" "$QGA_SOCK" "$@"; }
# qga_refused <command> [args]: the agent answers, but with "command is disabled"
qga_refused() { local r; r="$(qga "$@")"; [ $? -eq 1 ] && grep -q '"CommandNotFound"\|has been disabled' <<<"$r"; }

# ----------------------------------------------------------------------------
log "Scenario 1: ISO boot with data disk ($accel)"
qemu_start "$WORK/serial-1.log" "${CD[@]}" "${DISK[@]}" "${QGA[@]}"
if wait_for "SSH" "$BOOT_TIMEOUT" gssh true; then
	pass "SSH login with key from data disk"
	check "data disk mounted"            gssh 'grep -q "^OK" /var/run/headscale-os/status'
	check "release info present"         gssh "grep -q 'HEADSCALE_VERSION=\"$HEADSCALE_VERSION\"' /etc/headscale-os-release"
	check "headscale version matches"    gssh "headscale version 2>&1 | grep -q '$HEADSCALE_VERSION'"
	check "password auth disabled"       gssh '[ "$(uci get dropbear.main.PasswordAuth)" = 0 ]'
	check "SSH rate limit on the uplink" gssh 'r="$(nft list chain inet fw4 input_wan)" && echo "$r" | grep -q "update @ssh_ratelimit4 { ip saddr limit rate over 10/minute" && echo "$r" | grep -q "update @ssh_ratelimit6 { ip6 saddr & ffff:ffff:ffff:ffff:: limit rate over 10/minute" && nft list set inet fw4 ssh_ratelimit4 | grep -q "10\.0\.2\.2"'
	check "static IPv4 on the uplink"     gssh '[ "$(uci get network.wan.proto)" = static ] && ubus call network.interface.wan status | jsonfilter -e "@[\"ipv4-address\"][*].address" | grep -qx 10.0.2.15 && ip -4 route show default | grep -q "via 10.0.2.2"'
	check "static IPv6 (2 addresses)"     gssh '[ "$(uci get network.wan6.proto)" = static ] && ip -6 addr show | grep -q "fec0::15/64" && ip -6 addr show | grep -q "fd00:5:4::15/64" && ip -6 route show default | grep -q "via fec0::2"'
	check "DNS servers from NET_DNS"      gssh 'grep -q "^nameserver 10.0.2.3" /tmp/resolv.conf.d/resolv.conf.auto && grep -q "^nameserver fec0::3" /tmp/resolv.conf.d/resolv.conf.auto'
	check "root has no usable password"  gssh 'grep -q "^root:\*:" /etc/shadow'
	check "nano (full) installed"        gssh 'nano --version | grep -q "GNU nano" && [ -f /usr/share/nano/yaml.nanorc ]'
	check "no LuCI / uhttpd / dnsmasq"   gssh '[ ! -e /etc/init.d/uhttpd ] && [ ! -e /etc/init.d/dnsmasq ] && [ ! -d /www/luci-static ]'
	wait_for "headscale /health via 443" 120 curl -fsS "http://127.0.0.1:$HTTP_PORT/health" \
		&& pass "headscale /health via tcp/443 DNAT" || failed "headscale /health via tcp/443 DNAT"
	# the ujail wrapper is also named "headscale" (-n): pick the jailed server itself
	HS_PID='p=$(for q in $(pidof headscale); do grep -q "^/usr/bin/headscale" /proc/$q/cmdline && echo $q; done | head -n 1); [ -n "$p" ] || exit 1'
	check "headscale runs as user headscale" gssh "$HS_PID; [ \"\$(awk '/^Uid:/{print \$2}' /proc/\$p/status)\" = 900 ]"
	check "headscale has no capabilities" gssh "$HS_PID; grep -q '^CapEff:\s*0000000000000000' /proc/\$p/status"
	check "headscale has no_new_privs"    gssh "$HS_PID; grep -q '^NoNewPrivs:\s*1' /proc/\$p/status"
	check "headscale is jailed (own mount ns)" gssh "$HS_PID; [ \"\$(readlink /proc/\$p/ns/mnt)\" != \"\$(readlink /proc/1/ns/mnt)\" ]"
	check "ntpd running (jailed)"          gssh 'pidof ntpd'
	check "/ is a tmpfs (switch_root)"     gssh 'grep -q "^tmpfs / tmpfs" /proc/mounts'
	check "ttylogin enforced"             gssh '[ "$(uci get system.@system[0].ttylogin)" = 1 ]'
	check "SSH state reported as on"      gssh 'grep -q "^on: uplink from 10.0.2.2/32, WireGuard tunnel from 10.99.0.1/32" /var/run/headscale-os/ssh'
	# SSH bans: a bot login from a documentation address is blocked, the uplink subnet (this host) never
	check "SSH bans: a source of a bot login is blocked" wait_for "banIP" 180 gssh \
		'nft list table inet banIP >/dev/null && logger -p authpriv.warn -t dropbear "Login attempt for nonexistent user from 203.0.113.7:4242" && sleep 3 && nft get element inet banIP blocklist.v4 "{ 203.0.113.7 }"'
	check "SSH bans: the uplink subnet is never blocked" gssh 'nft get element inet banIP allowlist.v4 "{ 10.0.2.2 }" && grep -q "; bots blocked for 24h (banIP)" /var/run/headscale-os/ssh'
	check "remote syslog configured"      gssh "[ \"\$(uci get system.@system[0].log_ip)\" = 10.0.2.2 ] && ps w | grep -v grep | grep -q 'logread -f .*-r 10.0.2.2 $SYSLOG_PORT'"
	gssh 'logger -t smoketest remote-syslog-probe' || true
	wait_for "remote syslog" 30 grep -q remote-syslog-probe "$WORK/syslog.txt" \
		&& pass "remote syslog delivered to the receiver" || failed "remote syslog delivered to the receiver"
	# logread -f only forwards new messages; headscale (START=99) starts after the log reload
	check "headscale output reached remote syslog" grep -q 'headscale\[' "$WORK/syslog.txt"
	# KEYMAP on the data disk (French AZERTY) overrides the build default (German QWERTZ):
	# keycode 16 (US "q") is letter a (0x0b61 = 2913) in French, q (2929) in German and US
	KBENT='ucode -l fs -e '\''let r = fs.open("/dev/tty0", "r").ioctl(fs.IOC_DIR_RW, 0x4B46, null, chr(0, 16, 0, 0)); print(ord(r, 2) + ord(r, 3) * 256);'\'
	if gssh '[ -e /dev/tty0 ]'; then
		check "keymap from data disk loaded" gssh '[ "$(cat /var/run/headscale-os/keymap)" = fr-latin9 ]'
		check "kernel uses the data disk keymap" gssh "[ \"\$($KBENT)\" = 2913 ]"
	else
		pass "keymap: no virtual terminal on this target (skipped)"
	fi
	check "headscale CLI works"          gssh 'headscale users create smoketest'
	check "policy.mode is database"      gssh '. /lib/functions/headscale-os.sh; [ "$(headscale_os_policy_mode)" = database ]'
	check "initial policy imported, file renamed" \
		gssh '[ -f /data/headscale/policy.hujson.imported ] && [ ! -e /data/headscale/policy.hujson ]'
	wait_for "policy with comments" 60 gssh 'headscale policy get | grep -q smoketest-comment' \
		&& pass "policy imported with its comments" || failed "policy imported with its comments"
	# the REST API (as used by desktop admin tools) answers through the 443 DNAT
	APIKEY="$(gssh 'headscale api keys create --expiry 1h' | tail -n 1)"
	check "REST API returns the policy via tcp/443" \
		sh -c "curl -fsS -H 'Authorization: Bearer $APIKEY' http://127.0.0.1:$HTTP_PORT/api/v1/policy | grep -q smoketest-comment"
	check "REST API rejects requests without a key" \
		sh -c "[ \"\$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:$HTTP_PORT/api/v1/policy)\" = 401 ]"
	# change the policy (CLI over the socket); the change must survive the reboot
	gssh 'headscale policy get > /tmp/p.hujson && sed -i "s/smoketest-comment/smoketest-edited/" /tmp/p.hujson && headscale policy set /tmp/p.hujson' >/dev/null
	# WireGuard: interface, key, peer, route and firewall zone
	check "WireGuard private key generated, root only" gssh 'ls -l /data/wireguard/private.key | grep -q "^-rw-------"'
	check "network config with the key is root only" gssh 'ls -l /etc/config/network | grep -q "^-rw-------"'
	wait_for "wg0 up" 60 gssh '[ "$(ubus call network.interface.wg0 status | jsonfilter -e @.up)" = true ]' \
		&& pass "WireGuard interface wg0 up" || failed "WireGuard interface wg0 up"
	check "wg0 uses the key from the data disk" gssh '[ "$(wg show wg0 public-key)" = "$(cat /data/wireguard/public.key)" ]'
	check "wg0 peer endpoint and allowed IPs" \
		gssh "wg show wg0 endpoints | grep -q '$WG_HOST_PUB.10.0.2.2:$WG_PORT' && wg show wg0 allowed-ips | grep -q '10.99.0.0/24'"
	check "route to the peer via wg0"     gssh 'ubus call network.interface.wg0 status | jsonfilter -e "@.route[*].target" | grep -qx 10.99.0.0'
	check "tunnel prefixes rejected on the uplink" gssh '[ "$(uci get firewall.wg_only0.dest_ip)" = 10.99.0.0/24 ]'
	check "wg firewall zone drops input"  gssh '[ "$(uci get firewall.wg.input)" = DROP ] && nft list chain inet fw4 input_wg'
	check "SSH over the tunnel only from WG_SSH_ALLOW_FROM" \
		gssh '[ "$(uci get firewall.ssh_wg.src)" = wg ] && [ "$(uci get firewall.ssh_wg.src_ip)" = 10.99.0.1/32 ]'
	WG_GUEST_PUB="$(gssh cat /data/wireguard/public.key)"
	WG_TEST_LINK="hsos$((RANDOM % 10000))"
	if [ -s "$WORK/wg-host.key" ] && [ -n "$WG_GUEST_PUB" ] && sudo -n ip link add "$WG_TEST_LINK" type wireguard 2>/dev/null; then
		WG_LINK="$WG_TEST_LINK"
		sudo -n wg set "$WG_LINK" listen-port "$WG_PORT" private-key "$WORK/wg-host.key" \
			peer "$WG_GUEST_PUB" allowed-ips 10.99.0.2/32
		sudo -n ip addr add 10.99.0.1/32 dev "$WG_LINK"
		# a second host address inside the peer's allowed IPs, but not allowed to SSH
		sudo -n ip addr add 10.99.0.3/32 dev "$WG_LINK"
		sudo -n ip link set "$WG_LINK" up
		sudo -n ip route add 10.99.0.2/32 dev "$WG_LINK"
		wait_for "WireGuard handshake" 60 gssh 'wg show wg0 latest-handshakes | awk "\$2 > 0 {ok = 1} END {exit !ok}"' \
			&& pass "WireGuard handshake with the host peer" || failed "WireGuard handshake with the host peer"
		check "traffic out through the tunnel (ping peer)" gssh 'ping -c 2 -W 2 10.99.0.1'
		check "tunnel accepts no inbound ping"  sh -c '! ping -c 2 -W 2 10.99.0.2'
		TSSH=(ssh -q -i "$WORK/id_ed25519" -o BatchMode=yes -o ConnectTimeout=5
			-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null)
		check "SSH over the tunnel from the allowed source" "${TSSH[@]}" -b 10.99.0.1 root@10.99.0.2 true
		check "no SSH over the tunnel from other sources" sh -c '! timeout 10 "$@" -b 10.99.0.3 root@10.99.0.2 true' _ "${TSSH[@]}"
		check "tunnel accepts no other inbound traffic (headscale :8443)" sh -c '! timeout 5 bash -c "exec 3<>/dev/tcp/10.99.0.2/8443"'
	else
		skip "WireGuard end-to-end (needs wireguard-tools and passwordless sudo on the host)"
	fi

	# a minimal system override without ttylogin: applied after the reboot, but
	# ttylogin stays enforced
	gssh "mkdir -p /data/etc/config && printf '%s\n' 'config system' \"	option hostname 'smoketest-override'\" > /data/etc/config/system"
	gssh 'logger -t smoketest before-reboot-1; sleep 1'
	check "the log is kept in /data/log" gssh 'headscale-os-log before-reboot-1 | grep -q smoketest'
	gssh 'logger -t smoketest before-reboot-2' || true
	check "no headscale INF lines among the problems" gssh '. /lib/functions/headscale-os.sh; ! hsos_problems 300 | grep "headscale.*Z INF "'
	gssh 'headscale-os-backup /tmp/b.tar.gz >/dev/null && cat /tmp/b.tar.gz' > "$WORK/backup.tar.gz" || true
	check "backup of the running system can be restored" \
		"$REPO_ROOT/scripts/prepare-data-disk.sh" --size 256M --restore "$WORK/backup.tar.gz" --conf "$WORK/server.conf" "$WORK/restored.img"
	check "automatic backup service is running" gssh 'pgrep -f headscale-os/backupd'
	DUID="$(gssh cat /data/duid)"
	check "DHCP client ID comes from the data disk" gssh "[ -n '$DUID' ] && [ \"\$(uci get network.globals.dhcp_default_duid)\" = '$DUID' ]"
	key1="$(hostkey)"
	boot1="$(gssh cat /proc/sys/kernel/random/boot_id)"

	if [ ${#QGA[@]} -gt 0 ]; then
		wait_for "guest agent" 60 qga guest-ping && pass "guest agent answers" || failed "guest agent answers"
		check "guest agent reports network interfaces" qga guest-network-get-interfaces
		check "guest agent refuses guest-exec" qga_refused guest-exec '{"path": "/bin/true"}'
		check "guest agent refuses guest-set-user-password" \
			qga_refused guest-set-user-password '{"username": "root", "password": "eA==", "crypted": false}'
		check "guest agent refuses guest-file-open" qga_refused guest-file-open '{"path": "/etc/shadow"}'
		log "Rebooting via guest agent"
		qga guest-shutdown '{"mode": "reboot"}' >/dev/null || gssh 'reboot' || true
	else
		log "Rebooting"
		gssh 'reboot' || true
	fi
	sleep 15
	if wait_for "SSH after reboot" "$BOOT_TIMEOUT" gssh 'grep -q "^OK" /var/run/headscale-os/status'; then
		wait_for "headscale after reboot" 120 gssh 'headscale users list' || true
		check "state persisted across reboot" gssh 'headscale users list | grep -q smoketest'
		check "DHCP client ID survives the reboot" gssh "[ -n '$DUID' ] && [ \"\$(uci get network.globals.dhcp_default_duid)\" = '$DUID' ]"
		check "the log survives the reboot, with the last lines before it, not doubled" \
			gssh '[ "$(headscale-os-log before-reboot-1 | wc -l)" = 1 ] && [ "$(headscale-os-log before-reboot-2 | wc -l)" = 1 ]'
		check "edited policy kept, not re-imported" gssh 'headscale policy get | grep -q smoketest-edited'
		check "no policy file re-seeded"      gssh '[ ! -e /data/headscale/policy.hujson ]'
		check "system override applied (hostname)" gssh '[ "$(cat /proc/sys/kernel/hostname)" = smoketest-override ]'
		check "override cannot change ttylogin" gssh '[ "$(uci get system.@system[0].ttylogin)" = 1 ]'
		check "WireGuard key persisted"     gssh "[ \"\$(cat /data/wireguard/public.key)\" = '$WG_GUEST_PUB' ] && [ \"\$(wg show wg0 public-key)\" = '$WG_GUEST_PUB' ]"
		check "remote syslog still configured with override" gssh "ps w | grep -v grep | grep -q 'logread -f .*-r 10.0.2.2 $SYSLOG_PORT'"
		boot2="$(gssh cat /proc/sys/kernel/random/boot_id)"
		[ -n "$boot1" ] && [ -n "$boot2" ] && [ "$boot1" != "$boot2" ] && pass "system really rebooted (new boot_id)" \
			|| failed "system really rebooted (new boot_id)"
		key2="$(hostkey)"
		[ -n "$key1" ] && [ "$key1" = "$key2" ] && pass "SSH host key persisted" || failed "SSH host key persisted"
	else
		failed "system came back after reboot"
	fi
else
	failed "SSH login (see $WORK/serial-1.log)"
	tail -n 60 "$WORK/serial-1.log" >&2 || true
fi
qemu_stop

# ----------------------------------------------------------------------------
log "Scenario 1b: data disk restored from the backup"
if [ -s "$WORK/restored.img" ]; then
	qemu_start "$WORK/serial-1b.log" -kernel "$KERNEL" -initrd "$INITRD" -append "$CONSOLE_SERIAL" \
		-drive "file=$WORK/restored.img,format=raw,if=none,id=d0" -device virtio-blk-pci,drive=d0
	if wait_for "SSH" "$BOOT_TIMEOUT" gssh true; then
		wait_for "headscale" 120 gssh 'headscale users list' || true
		check "restored: same SSH host key and DHCP client ID" sh -c '[ "$1" = "$2" ] && [ "$3" = "$4" ]' _ \
			"$key1" "$(hostkey)" "$DUID" "$(gssh cat /data/duid)"
		check "restored: headscale runs with the old users and policy" \
			gssh 'headscale users list | grep -q smoketest && headscale policy get | grep -q smoketest-edited'
		# WireGuard server: a second interface in the guest plays the peer
		check "WireGuard server: the key is the restored one" gssh "[ -n '$WG_GUEST_PUB' ] && [ \"\$(cat /data/wireguard/public.key)\" = '$WG_GUEST_PUB' ]"
		check "WireGuard server: the port is open on the uplink" gssh 'nft list chain inet fw4 input_wan | grep -q "udp dport 51820 .*accept"'
		check "WireGuard server: bans leave the port open" wait_for "banIP" 180 gssh 'nft list table inet banIP | grep -q "dport.*51820.*accept"'
		gssh "umask 077; echo '$WG_PEER_KEY' > /tmp/wgpeer.key; ip link add dev wgpeer type wireguard && wg set wgpeer private-key /tmp/wgpeer.key peer \"\$(cat /data/wireguard/public.key)\" endpoint 127.0.0.1:51820 allowed-ips 10.99.0.1/32 persistent-keepalive 5 && ip link set wgpeer up" || true
		check "WireGuard server: a peer connects" wait_for "WireGuard handshake" 60 gssh '[ "$(wg show wg0 latest-handshakes | cut -f 2)" -gt 0 ]'
		check "WireGuard server: the connection is logged" wait_for "WireGuard log" 90 gssh 'logread | grep -q "WireGuard: peer 1 (10.99.0.2/32) connected from 127.0.0.1:"'
		check "WireGuard server: the peer is listed" gssh 'grep -q "^peer 1 (10.99.0.2/32): connected from 127.0.0.1 since" /var/run/headscale-os/wg-peers.txt && grep -qx "1 of 1 connected" /var/run/headscale-os/wg-peers.count'
	else
		failed "boot from the restored data disk (see $WORK/serial-1b.log)"
	fi
	qemu_stop
else
	failed "no restored data disk to boot"
fi

# ----------------------------------------------------------------------------
log "Scenario 2: direct kernel boot (PXE path) with empty data disk"
CONSOLE=1 qemu_start "$WORK/serial-2.log" -kernel "$KERNEL" -initrd "$INITRD" -append "$CONSOLE_SERIAL" "${EMPTY[@]}"
if wait_for "refusal message" "$BOOT_TIMEOUT" grep -q "replace all CHANGE-ME" "$WORK/serial-2.log"; then
	pass "config seeded, headscale refuses unconfigured start"
	check "seed message on console" grep -q "seeded /data/headscale/config.yaml" "$WORK/serial-2.log"
	check "existing settings file not replaced by the template" \
		sh -c '! grep -q "seeded /data/etc/headscale-os.conf" "$1"' _ "$WORK/serial-2.log"
	check "no policy file seeded in database mode" sh -c "! grep -q 'seeded /data/headscale/policy.hujson' '$WORK/serial-2.log'"
	if [ ${#QGA[@]} -gt 0 ]; then
		# this VM has no guest agent channel (bare metal-like): the agent must stay off
		wait_for "SSH" 120 gssh true
		check "guest agent not started without channel" gssh '! pidof qemu-ga'
	fi
	wait_for "SSH" 120 gssh true
	check "console: tunnel prefixes blocked while the tunnel is off" \
		grep -q "WireGuard tunnel not active: traffic to 10.0.2.2/32 is blocked" "$WORK/serial-2.log"
	check "uplink rule rejects the tunnel prefixes" \
		gssh '[ "$(uci get firewall.wg_only0.dest_ip)" = 10.0.2.2/32 ] && nft list ruleset | grep -q Tunnel-Only-Prefixes'
	check "remote syslog is running (and tries to send)" \
		gssh "ps w | grep -v grep | grep -q 'logread -f .*-r 10.0.2.2 $SYSLOG_PORT'"
	gssh 'logger -t smoketest plaintext-leak-probe' || true
	sleep 5
	check "no plain-text syslog over the uplink without the tunnel" \
		sh -c '! grep -q plaintext-leak-probe "$1"' _ "$WORK/syslog.txt"
	# slirp's IPv6 is SLAAC only (prefix fec0::/64, no DHCPv6 server)
	wait_for "SLAAC address" 60 gssh 'ip -6 addr show dev eth0 | grep -q "inet6 fec0::253/64"' \
		&& pass "SLAAC address with NET_IPV6_IFACEID" || failed "SLAAC address with NET_IPV6_IFACEID"
	check "IPv6 default route from RA"    gssh 'ip -6 route show default | grep -q "via fe80::"'
	check "wan6: reqaddress, reqprefix, peerdns" \
		gssh '[ "$(uci get network.wan6.reqaddress)" = none ] && [ "$(uci get network.wan6.reqprefix)" = no ] && [ "$(uci get network.wan6.peerdns)" = 0 ] && [ "$(uci get network.wan6.ip6ifaceid)" = ::253 ]'
	check "SSH open from anywhere by default" gssh 'grep -qx "on: uplink from anywhere; bots blocked for 24h (banIP)" /var/run/headscale-os/ssh && [ "$(uci get firewall.ssh.enabled)" = 1 ] && [ -z "$(uci -q get firewall.ssh.src_ip)" ]'
	check "conf template in the image"    gssh '[ -f /etc/headscale-os/headscale-os.conf.template ]'
	check "SSH password auth still off"  gssh '[ "$(uci get dropbear.main.PasswordAuth)" = 0 ] && [ "$(uci get dropbear.main.RootPasswordAuth)" = 0 ]'
	# serial console: status screen and menu instead of a login prompt
	# two Enters: /dev/console and the serial device may both wait for "press Enter"
	check "console shows the status screen" console 'send:\r' 'send:\r' 'expect:headscale-os console' \
		'expect:memory    : ' 'expect:headscale : NOT running' 'expect:ssh       : on: uplink from anywhere' 'expect:5 root shell'
	check "console menu shows the log"   console 'send:1\r' 'expect:last 40 log messages' 'send:\r' 'expect:headscale-os console'
	check "console gives no shell from other input" console 'send:id\r' 'absent:5:uid=' 'send:sh\r' 'absent:5:uid=|# $'
	check "root shell: menu entry 5, no password" \
		console 'send:5\r' 'expect:root shell - ' 'send:id\r' 'expect:uid=0\(root\)'
	check "root shell opening is logged (auth.warn)" gssh 'logread | grep -q "auth.warn headscale-os: console root shell opened on"'
	check "exit returns to the status screen" \
		console 'send:exit\r' 'expect:headscale-os console'
	check "root shell closing is logged" gssh 'logread | grep -q "headscale-os: console root shell closed on"'
	# first configuration on the box, as in the README: edit config.yaml, service headscale start
	{ cat "$WORK/config.yaml"; echo 'noise: "broken"'; } | gssh 'cat > /data/headscale/config.yaml'
	gssh 'service headscale start' >/dev/null 2>&1 || true
	check "a broken config is refused with the reason" gssh 'grep -q "NOT started: /data/headscale/config.yaml: cannot parse" /var/run/headscale-os/headscale-status && . /lib/functions/headscale-os.sh && ! hsos_headscale_running'
	gssh 'cat > /data/headscale/config.yaml' < "$WORK/config.yaml"
	gssh 'service headscale start' >/dev/null 2>&1 || true
	wait_for "headscale" 120 gssh 'headscale users list' || true
	check "service headscale start: default policy imported before the start" \
		gssh 'logread | grep -q "imported the ACL policy from /etc/headscale/policy.template.hujson" && headscale policy get | grep -q acls'
else
	failed "unconfigured start refused (see $WORK/serial-2.log)"
fi
qemu_stop

# ----------------------------------------------------------------------------
log "Scenario 3: no data disk -> fail closed"
CONSOLE=1 qemu_start "$WORK/serial-3.log" -kernel "$KERNEL" -initrd "$INITRD" -append "$CONSOLE_SERIAL headscale-os.datawait=3"
if wait_for "fail-closed message" "$BOOT_TIMEOUT" grep -q "headscale NOT started: data disk not available" "$WORK/serial-3.log"; then
	pass "fail closed without data disk"
	check "FAIL-CLOSED reason on console" grep -q "FAIL-CLOSED: no filesystem labelled" "$WORK/serial-3.log"
	check "console menu without data disk shows the failure" console 'send:\r' 'send:\r' \
		'expect:headscale-os console' 'expect:data disk : FAIL'
	check "root shell for recovery without data disk" \
		console 'send:5\r' 'expect:root shell - ' 'send:id\r' 'expect:uid=0\(root\)' 'send:exit\r'
else
	failed "fail closed without data disk (see $WORK/serial-3.log)"
fi
qemu_stop

# ----------------------------------------------------------------------------
log "Scenario 4: settings without *_ENABLE switches -> SSH, remote syslog, WireGuard off"
syslog_lines="$(wc -l < "$WORK/syslog.txt" 2>/dev/null || echo 0)"
CONSOLE=1 qemu_start "$WORK/serial-4.log" -kernel "$KERNEL" -initrd "$INITRD" -append "$CONSOLE_SERIAL" "${OFF[@]}"
# headscale refuses the unedited config at the end of the boot (START=99)
if wait_for "end of boot" "$BOOT_TIMEOUT" grep -q "replace all CHANGE-ME" "$WORK/serial-4.log"; then
	sleep 10
	check "SSH port closed without SSH_ENABLE" sh -c '[ -z "$(ssh-keyscan -T 5 -p '"$SSH_PORT"' 127.0.0.1 2>/dev/null)" ]'
	check "console: SSH_ALLOW_FROM ignored"   grep -q "SSH_ALLOW_FROM is set, but SSH_ENABLE is not 1" "$WORK/serial-4.log"
	check "console: SSH off"                  grep -q "SSH off (SSH_ENABLE is not 1)" "$WORK/serial-4.log"
	check "console: remote syslog off"        grep -q "LOG_ENABLE is not 1 - remote syslog off" "$WORK/serial-4.log"
	check "console: no WireGuard tunnel"      grep -q "WG_ENABLE is not 1 - no WireGuard tunnel" "$WORK/serial-4.log"
	check "no WireGuard key generated"        sh -c '! grep -q "WireGuard: generated" "$1"' _ "$WORK/serial-4.log"
	check "console: status screen" console 'send:\r' 'send:\r' 'expect:headscale-os console' \
		'expect:ssh       : off'
	check "console: IPv6 off"                 grep -q "uplink: IPv6 off, IPv4 10.0.2.15/24" "$WORK/serial-4.log"
	check "NET_IPV6=off: no IPv6 on the uplink" console 'send:5\r' 'expect:root shell - ' \
		'send:echo "dis=$(cat /proc/sys/net/ipv6/conf/eth0/disable_ipv6) n6=$(ip -6 addr show dev eth0 | grep -c inet6) wan6=$(uci -q get network.wan6)x"\r' \
		'expect:dis=1 n6=0 wan6=x' 'send:exit\r' 'expect:headscale-os console'
	check "nothing sent to remote syslog" \
		sh -c '[ "$(wc -l < "$1" 2>/dev/null || echo 0)" = "$2" ]' _ "$WORK/syslog.txt" "$syslog_lines"
else
	failed "boot with switches off (see $WORK/serial-4.log)"
fi
qemu_stop

echo
if [ "$fails" -eq 0 ]; then log "All smoketests passed"; else die "$fails smoketest check(s) failed"; fi
