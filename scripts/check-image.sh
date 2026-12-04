#!/usr/bin/env bash
# Static checks of a built image (nothing is booted), for every target:
#   check-image.sh [target]      (in the build container, scripts/docker-build.sh --run)
#   - release files present, SHA256SUMS correct
#   - headscale is a binary for the target's architecture; the tools the appliance needs are
#     there; router services and the package manager are not; release file matches the build
#   - DHCPv6: the image's script uses only an address assigned by DHCPv6, if there is one
. "$(dirname "$0")/image-env.sh"
trap 'rm -rf "$W"' EXIT
NAME="headscale-os-$TARGET"

log "Release files ($OUT_DIR)"
for f in "$NAME.iso" "$NAME-kernel" "$NAME-initrd" "$NAME-boot.ipxe" "$NAME.manifest" "$NAME-build-info.env" SHA256SUMS; do
	check "$f" [ -s "$OUT_DIR/$f" ]
done
check "SHA256SUMS matches the files" sh -c 'cd "$1" && sha256sum -c --quiet SHA256SUMS' _ "$OUT_DIR"
# shellcheck disable=SC1090
. "$OUT_DIR/$NAME-build-info.env"

log "Root filesystem"
has() { [ -e "$R/$1" ] || [ -L "$R/$1" ]; }
for f in init sbin/switch_root sbin/ujail usr/bin/headscale usr/bin/sqlite3 usr/bin/flock usr/bin/wg usr/bin/nano \
	usr/sbin/e2fsck usr/sbin/blkid usr/sbin/headscale-os-backup usr/sbin/headscale-os-log \
	etc/capabilities/headscale.json etc/init.d/banip usr/bin/banip-service.sh; do
	check "has $f" has "$f"
done
for s in headscale headscale-os-data headscale-os-log headscale-os-backup headscale-os-wg; do
	check "service $s is enabled" t 'ls "$R"/etc/rc.d/S??"$s"'
done
for f in usr/sbin/dnsmasq usr/sbin/odhcpd usr/sbin/uhttpd usr/sbin/pppd usr/bin/apk bin/opkg www/luci-static; do
	check "no $f" t '! has "$f"'
done
check "headscale is a binary for $HEADSCALE_ARCH" python3 -I -c '
import struct, sys
h = open(sys.argv[1], "rb").read(64)
sys.exit(not (h[:4] == b"\x7fELF" and struct.unpack_from("<H", h, 18)[0] == {"amd64": 62, "arm64": 183}[sys.argv[2]]))
' "$R/usr/bin/headscale" "$HEADSCALE_ARCH"
for v in HEADSCALE_OS_VERSION OPENWRT_VERSION HEADSCALE_VERSION; do
	check "release file: $v ${!v}" grep -qx "$v=\"${!v}\"" "$R/etc/headscale-os-release"
done
check "/data is unmounted after the log is written" t '[ "$(cd "$R/etc/rc.d"; ls K??headscale-os-log | cut -c2-3)" -lt 89 ]'

# /etc/uci-defaults/91-headscale-os-ipv6 changes OpenWrt's DHCPv6 script: run the result
log "IPv6 address selection"
cat > "$R/t/v6.sh" <<'X'
sh /etc/uci-defaults/91-headscale-os-ipv6; sh /etc/uci-defaults/91-headscale-os-ipv6
: > /etc/config/network; uci set network.wan6=interface; [ -z "$3" ] || uci set network.wan6.ip6ifaceid="$3"; uci commit network
cat > /lib/netifd/netifd-proto.sh <<'Y'
proto_add_ipv6_address() { echo "addr $1"; }
proto_add_ipv6_route() { echo "route $1/$2 from $6"; }
for n in proto_init_update proto_add_dns_server proto_add_dns_search proto_add_ipv6_prefix proto_add_data proto_close_data proto_send_update; do eval "$n() { :; }"; done
Y
echo 'network_generate_iface_iaid() { eval "$1=1"; }' > /lib/functions/network.sh
INTERFACE=wan6 IFACE_464XLAT=0 ADDRESSES="$1" RA_ADDRESSES="$2" RA_ROUTES="::/0,fe80::1,1800,512" sh /lib/netifd/dhcpv6.script lo updated
X
v6() { "${PROOT[@]}" /bin/sh /t/v6.sh "$@" 2>&1 | grep '^addr\|^route' | xargs; }
assigned="2001:db8::730/128,3600,7200" slaac="2001:db8::aaaa/64,3600,7200"
check "only the assigned address if there is one" [ "$(v6 "$assigned" "$slaac")" = "addr 2001:db8::730 route ::/0 from 2001:db8::730/128" ]
check "SLAAC without an assigned address" [ "$(v6 "" "$slaac")" = "addr 2001:db8::aaaa route ::/0 from 2001:db8::aaaa/64" ]
check "NET_IPV6_IFACEID keeps the SLAAC address" [ "$(v6 "$assigned" "$slaac" ::253 | grep -o addr | wc -l)" = 2 ]

echo
[ "$fails" -eq 0 ] || die "$fails check(s) failed"
log "All checks passed ($TARGET)"
