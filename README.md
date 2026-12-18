# headscale-os

[![Build](https://github.com/nanosonde/headscale-os/actions/workflows/build.yml/badge.svg?branch=headscale-0.30)](https://github.com/nanosonde/headscale-os/actions/workflows/build.yml)
[![License: MIT](https://img.shields.io/github/license/nanosonde/headscale-os)](LICENSE)
[![headscale 0.30.x](https://img.shields.io/badge/headscale-0.30.x-4f46e5)](https://github.com/juanfont/headscale)
[![OpenWrt stable](https://img.shields.io/badge/OpenWrt-stable-00b5e2?logo=openwrt&logoColor=white)](https://openwrt.org/)
[![Targets](https://img.shields.io/badge/targets-x86__64%20%7C%20arm64-555)](#building)
[![Boot](https://img.shields.io/badge/boot-BIOS%20%7C%20UEFI%20%7C%20PXE%20%7C%20iPXE-555)](#2-boot)

> [!WARNING]
> **Development branch `headscale-0.30`: not for production.** It adapts headscale-os to the upcoming
> [headscale 0.30.x](https://github.com/juanfont/headscale/releases/tag/v0.30.0-alpha.1) series, which is still in
> pre-release (alpha). Builds of this branch use the newest 0.30 pre-release, and CI publishes nothing built from
> it, not even a pre-release. Once headscale 0.30 is stable, the branch is merged into
> [`main`](https://github.com/nanosonde/headscale-os/tree/main) (headscale 0.29.x).

> [!IMPORTANT]
> **This project is for PCs, servers and virtual machines** (x86_64, and arm64 with UEFI).
> For a Raspberry Pi, use [headscale-os-pi](https://github.com/nanosonde/headscale-os-pi) instead.

An immutable, hardened [headscale](https://github.com/juanfont/headscale) appliance built on OpenWrt.
It runs entirely from RAM. headscale-os is a community project, not affiliated with the headscale project.

- **Immutable:** the whole OS is an initramfs that runs from RAM. Every boot starts from the pristine image, and nothing outside the data disk survives a reboot.
- **Official bits only:** built with the official [OpenWrt Image Builder](https://openwrt.org/docs/guide-user/additional-software/imagebuilder), using the official kernel and official packages. Nothing is compiled, so a build takes about 2 minutes. headscale is the official static release binary.
- **Verified inputs:** the Image Builder is checked against the GPG-signed `sha256sums` (OpenWrt release key pinned in [config/keys/](config/keys/)), and headscale is checked against its release `checksums.txt`.
- **Boots from USB / CD / VM** (hybrid ISO, BIOS + UEFI), **PXE** and **iPXE** (kernel + initrd).
- **State on an external disk:** an ext4 filesystem labelled `HEADSCALE_DATA` holds the headscale DB, keys, config, ACME certificates and SSH keys.
- **Targets:** `x86_64` (default) and `armsr-armv8` (generic arm64 UEFI).

## Hardening at a glance

| Area | What headscale-os does |
|---|---|
| Attack surface | No LuCI, uhttpd, dnsmasq, odhcpd, ppp or package manager. Not a router: forwarding is disabled. |
| Firewall | Default `DROP`. Open: tcp/443 (DNAT to headscale :8443), udp/3478 (STUN). Nothing else unless enabled. |
| Off by default | SSH, dynamic DNS, remote syslog and the WireGuard tunnel only run when switched on explicitly (`SSH_ENABLE`, `DDNS_ENABLE`, `LOG_ENABLE`, `WG_ENABLE`). Administration works through the console (KVM, serial). |
| SSH | Off by default. When enabled: key-only (dropbear), with no password and no root-password auth, open on the uplink to any source unless narrowed with an allow-list, and new connections are rate limited per source. Sources of bot logins are blocked for a day ([SSH bans](#ssh-bans)). Root has no usable password. Host keys persist on the data disk. |
| Console | One boot mode. Every console shows a read-only status screen with a small menu (log, nodes, reboot, power off, root shell). The root shell needs no password, because the console is the trust boundary (see [Console](#console)); opening it is logged. |
| headscale | Runs as user `headscale` (uid 900) in a procd **ujail** (own mount namespace, read-only binary, write access only to `/data/headscale`), with no capabilities and `no_new_privs`. It never binds privileged ports. |
| Fail closed | With no data disk, an ambiguous one, a broken one, or an unedited or invalid config (`headscale check all`), headscale does not start. The console and syslog say why. |
| QEMU guest agent | x86_64 only. Starts only if the VM provides the agent channel. Restricted to info queries, shutdown/reboot and filesystem freeze/thaw/trim; `guest-exec`, file access, password and SSH-key RPCs are disabled. |
| Kernel | sysctl hardening (kptr/dmesg restrict, no redirects, rp_filter, BPF hardening, …). |
| Supply chain | Signature and checksum verification of all downloads. GitHub Actions are pinned by commit SHA (updated by Dependabot). |

> Secure Boot is **not** supported: OpenWrt kernels are not signed. Disable Secure Boot in the firmware.

## Building

### GitHub Actions (recommended)

**Actions → Build headscale-os image → Run workflow**. The inputs are:

| Input | Default | Meaning |
|---|---|---|
| `target` | `all` | `all`, `x86_64` or `armsr-armv8`. The targets are built in parallel. |
| `openwrt_version` | `latest` | OpenWrt release, e.g. `25.12.7`. `latest` is the newest stable release from downloads.openwrt.org. |
| `headscale_version` | `latest` | headscale release, e.g. `0.30.0`. `latest` is the newest stable **0.30.x**, or its newest pre-release while there is no stable one; other series are refused (see [headscale versions](#headscale-versions)). |
| `keymap` | `de-latin1-nodeadkeys` | Default console keyboard layout, e.g. `fr-latin9`, `uk`, `us` (see [Keyboard layout](#keyboard-layout)) |
| `smoketest` | `true` | Boots the image in QEMU and runs the tests in [scripts/qemu-smoketest.sh](scripts/qemu-smoketest.sh) |
| `publish_release` | `false` | Refused on this development branch. On `main`: with `target` `all` only: creates one GitHub pre-release `owrt<ver>-hs<ver>-<date>-<sha>` with the files of both targets and one `SHA256SUMS`. Its notes list the commits since the previous release. A single-target run only uploads workflow artifacts. Releases with a version number come from tags (see [Releases](#releases)). |

A build of all targets with the smoketest also runs for every pull request, and every Monday against the newest OpenWrt
and headscale 0.30.x, to find breakage upstream early. These builds publish nothing.

### Locally

```sh
scripts/docker-build.sh x86_64          # or armsr-armv8; needs Docker only
OPENWRT_VERSION=25.12.6 HEADSCALE_VERSION=0.30.0-alpha.1 scripts/docker-build.sh x86_64
KEYMAP=us scripts/docker-build.sh x86_64   # US console layout instead of the German default
scripts/docker-build.sh --run scripts/check-image.sh x86_64   # static checks; also log-test.sh, backup-test.sh, ddns-test.sh, config-test.sh
scripts/qemu-smoketest.sh x86_64        # needs qemu-system-x86_64, mkfs.ext4, ssh
```

Output goes to `out/<target>/`:

| File | Use |
|---|---|
| `headscale-os-<target>.iso` | USB stick (`dd`), CD, VM |
| `headscale-os-<target>-kernel` | PXE / iPXE / direct kernel boot |
| `headscale-os-<target>-initrd` | PXE / iPXE / direct kernel boot (the complete OS) |
| `headscale-os-<target>-boot.ipxe` | iPXE script |
| `headscale-os-<target>.manifest` | installed OpenWrt packages |
| `headscale-os-<target>-build-info.env` | resolved build versions |
| `SHA256SUMS` | checksums |

## Deployment

### 1. Prepare the data disk

Any block device works: USB stick, SATA/NVMe disk, or a VM disk. The disk must hold an **ext4 filesystem labelled `HEADSCALE_DATA`**.

```sh
# DESTROYS the device. Installs a filled-in headscale config, your SSH key and settings.
sudo scripts/prepare-data-disk.sh --config config.yaml --ssh-key ~/.ssh/id_ed25519.pub \
    --conf headscale-os.conf /dev/sdX

# or a disk image for a VM (no root needed)
scripts/prepare-data-disk.sh --size 2G --config config.yaml --conf headscale-os.conf data.img
```

SSH is **off** unless the settings file (`--conf`, see [Settings](#settings)) switches it on. Once on, it is open
to any source on the uplink, so narrow it to your admin addresses where you can:

```sh
SSH_ENABLE="1"
SSH_ALLOW_FROM="192.168.1.0/24"   # optional, default "any"
```

Without `--conf`, the disk gets the settings template: every setting, commented out. Edit `etc/headscale-os.conf`
on the disk, or on the box later.

Or by hand: `mkfs.ext4 -L HEADSCALE_DATA /dev/sdX`, then put your public key into `ssh/authorized_keys` on the disk.
The settings file is created from the template on first boot, if the disk doesn't have one.

Data disk layout:

```
/headscale/config.yaml        headscale config (seeded from a template on first boot)
/headscale/policy.hujson      optional initial ACL policy, imported into the database on first start
                              (then renamed to policy.hujson.imported)
/headscale/db.sqlite          database
/headscale/*.key              noise + DERP private keys (generated by headscale)
/headscale/acme/              Let's Encrypt account + certificates
/ssh/authorized_keys          SSH public keys for root
/ssh/dropbear_*_host_key      SSH host keys (generated on first boot)
/etc/headscale-os.conf        settings (see below; seeded from a template on first boot, all commented out)
/etc/config/<name>            optional full UCI overrides (network, firewall, system, …)
/log/                         the log of the last 90 days (see Log)
/backup/                      automatic backups (contain SECRETS)
/duid                         DHCP client ID (generated; keeps the address the same after a reboot)
```

### 2. Boot

- **USB:** `dd if=headscale-os-x86_64.iso of=/dev/sdY bs=4M conv=fsync`. Boots on BIOS and UEFI.
  The GRUB menu offers *normal* (VGA console) and *serial console*; both boot the same system.
- **iPXE:** put `headscale-os-<target>-boot.ipxe`, the kernel and the initrd in one directory on an HTTP server, then:
  ```
  chain http://server/headscale-os/headscale-os-x86_64-boot.ipxe
  ```
  Paths are relative to the script. Optional variables before `chain`: `set headscale-os-base http://other/path/` and `set headscale-os-args headscale-os.datawait=60`.
  Chaining the GitHub release URL directly needs an iPXE build with HTTPS support.
- **Classic PXE** (pxelinux / lpxelinux, GRUB netboot):
  ```
  LABEL headscale-os
    KERNEL headscale-os-x86_64-kernel
    INITRD headscale-os-x86_64-initrd
    APPEND console=ttyS0,115200n8 console=tty0
  ```
- **VM:** attach the ISO plus a second disk with the `HEADSCALE_DATA` filesystem.
  On x86_64 the QEMU guest agent is included: enable it in the VM (Proxmox: **Options → QEMU Guest Agent**, or
  `qm set <vmid> --agent enabled=1`) to see the IP address in the UI, shut down cleanly and freeze the filesystems
  during backups. `qm guest exec` and `qm guest passwd` are deliberately refused.

RAM: at least **512 MB**; **1 GB** is recommended. The OS and the headscale binary live in RAM.
The initrd is gzip-compressed on x86_64. On armsr-armv8 it is an uncompressed cpio (about 60 MB), because the official armsr kernel is built without initramfs decompressors.

### 3. First boot and configuration

1. Boot with the data disk attached. `config.yaml` is seeded, and headscale refuses to start while `CHANGE-ME` placeholders remain.
2. Make sure DNS for your headscale hostname points to the server, and that **tcp/443** and **udp/3478** reach it.
3. Edit `/data/headscale/config.yaml`: `server_url`, `tls.acme.hostname`, `tls.acme.email` and `dns.base_domain`.
   headscale checks the file strictly: it also refuses to start with a key it doesn't know, and `headscale check all`
   lists every problem.
   Either fill it in beforehand and install it with `prepare-data-disk.sh --config`, or edit it on the box with `nano`
   (full version) or `vi`: on the console (KVM or serial) with menu entry `5` (root shell, see
   [Console](#console)), or over SSH if you enabled it.
4. `service headscale start`, then follow the logs with `logread -f -e headscale`.
5. Create a user and a key: `headscale users create alice`, then `headscale auth keys create alice --expiry 1h`.
   Clients need Tailscale 1.86 or newer. `headscale --help` and `man headscale` list every command.

### ACL policy

The ACL policy is stored in headscale's database (`policy.mode: database`), so it can be changed both on the
appliance and through the headscale API:

- **First start:** if the database has no policy yet, headscale-os imports `/data/headscale/policy.hujson`
  (e.g. from `prepare-data-disk.sh --policy`) or the built-in default, which allows all traffic. This happens
  *before* headscale starts, so it never runs without a policy. An imported file is renamed to
  `policy.hujson.imported`. Comments in the file are kept.
- **Later:** the database is authoritative. A `policy.hujson` that appears later is ignored, with a warning in the log.
- **Change it on the appliance:**
  ```sh
  headscale policy get > /tmp/p.hujson
  nano /tmp/p.hujson
  headscale check policy /tmp/p.hujson && headscale policy set /tmp/p.hujson
  ```
  Changes take effect immediately; no restart is needed.
- **File mode:** if you prefer editing a file, set `policy.mode: file` in `config.yaml`; `service headscale reload`
  then applies changes to `policy.hujson`. The policy can't be changed through the API in this mode, and the login
  banner points this out. `headscale-os-policy-to-db` switches a data disk back to database mode: it checks the file,
  backs up `config.yaml`, imports the policy (comments included) and restarts headscale.

### Remote administration (API)

headscale's REST API (`/api/v1/...`) is served on the same port as the clients use, **tcp/443**, so a desktop
admin tool can manage users, machines and the ACL policy without SSH. Every API request needs an API key:

```sh
headscale api keys create --expiry 90d   # shown only once; store it in a password manager or OS keyring
headscale api keys list                  # IDs, prefixes and expiry dates
headscale api keys delete <prefix>       # revoke a key
```

An API key has **full admin rights** over the tailnet. Use short expiry times and revoke keys you no longer need.
The CLI on the appliance uses the local unix socket. headscale 0.30 has no gRPC API any more; `/api/v1` is served
until headscale 0.33.

### headscale versions

headscale-os supports one headscale release series at a time, currently **0.30.x**. `latest` (build input and
`HEADSCALE_VERSION`) resolves to the newest stable 0.30.x release, or to its newest pre-release (alpha < beta < rc)
while there is none, and other versions are refused. A new series changes the config, the CLI and the database in
ways headscale-os has to follow first. For experiments, `HEADSCALE_SERIES=0.31 scripts/docker-build.sh x86_64`
overrides the series.

headscale migrates its database one minor version at a time and never back: an image may keep the headscale series
of the data disk or move to the next one (0.30 → 0.31), and a migrated database can't be used by the older headscale
again. The first start on a new data disk, or after such a step, creates or migrates the database with a short local
run of headscale (reachable only from the box itself) before the ACL policy is read; the console shows
`migrating the database (can take minutes)`.

### Settings

`/data/etc/headscale-os.conf` (shell syntax), read at boot: reboot after a change. If the data disk has no such file,
it is created on first boot from `/etc/headscale-os/headscale-os.conf.template`, which lists every setting,
commented out, with its default or an example. Remove the leading `# ` to use one. The template in the running image
is always current: after an upgrade, compare it with your file
(`diff /etc/headscale-os/headscale-os.conf.template /data/etc/headscale-os.conf`) to spot new settings.

SSH, dynamic DNS, remote syslog and the WireGuard tunnel are **off** unless their switch is `"1"`. Their other settings are
ignored while the switch is off (the boot log says so). Any value other than `0` or `1` counts as off and is reported.

```sh
# SSH (tcp/22). Default: off
SSH_ENABLE="1"
SSH_ALLOW_FROM="192.0.2.10/32 2001:db8::/48"   # sources on the uplink; "any" (default, also when unset) or "none" = closed
SSH_BAN_TIME="24h"                             # sources of bot logins blocked this long (s, m, h, d); "0" = no bans
# Uplink device (default eth0, DHCPv4 + DHCPv6)
NET_DEVICE="eth1"
# Static uplink addresses, see "Static IP addresses" below. Default: DHCPv4 + DHCPv6
NET_IPV4="192.0.2.10/24"
NET_IPV4_GATEWAY="192.0.2.1"
NET_IPV6="2001:db8::10/64 fd12:3456:789a::10/64"
NET_IPV6_GATEWAY="2001:db8::1"
NET_DNS="192.0.2.1 2001:db8::1"
# Automatic IPv6 (NET_IPV6 unset): fixed SLAAC suffix, no DHCPv6 address, no DNS from IPv6
NET_IPV6_IFACEID="::253"
NET_IPV6_REQADDRESS="none"
NET_IPV6_PEERDNS="0"
# Dynamic DNS, see "Dynamic DNS" below. Default: off
DDNS_ENABLE="1"
DDNS_PROVIDER="desec.io"
DDNS_HOSTNAME="myname.dedyn.io"
DDNS_PASSWORD='the token'
# Console keyboard layout (default: the build default, de-latin1-nodeadkeys)
KEYMAP="us"
# Days the log is kept on the data disk, see "Log" below (default 90, 0 = only in memory)
LOG_KEEP_DAYS="30"
# Automatic backups, see "Backup and restore" below: every 24 hours (0 = off), keep 3 (the defaults)
BACKUP_INTERVAL="24"
BACKUP_KEEP="3"
# Remote syslog, see "Remote syslog" below. Default: off
LOG_ENABLE="1"
LOG_IP="192.0.2.20"
LOG_PORT="514"       # default 514
LOG_PROTO="tcp"      # udp (default) or tcp
# WireGuard tunnel to one peer (or as server: WG_MODE), see "WireGuard tunnel" below. Default: off
WG_ENABLE="1"
WG_ADDRESS="10.99.0.2/32"
WG_PEER_PUBLIC_KEY="xTIBA5rboUvnH4htodjb6e697QjLERt1NAB4mZqp8Dg="
WG_PEER_ENDPOINT="logs.example.com:51820"
WG_PEER_ALLOWED_IPS="10.99.0.1/32"
WG_SSH_ALLOW_FROM="10.99.0.1/32"            # optional: SSH over the tunnel (needs SSH_ENABLE="1")
```

For anything more complex (VLANs, several interfaces, several addresses), put complete UCI files into `/data/etc/config/`, for example `/data/etc/config/network`. They replace the image defaults on every boot.
The settings above are applied after these files, so they win. A `/data/etc/config/system` also applies its hostname,
timezone and log options. Some settings are always enforced by headscale-os, whatever these files say:

- SSH runs only with `SSH_ENABLE="1"`, and the uplink SSH rule opens only for `SSH_ALLOW_FROM` (default `any`).
- A `/data/etc/config/banip` replaces the settings made from `SSH_BAN_TIME` (see [SSH bans](#ssh-bans)).
- Remote syslog (`log_ip`) is removed unless `LOG_ENABLE="1"`.
- OpenWrt's console login option `ttylogin` stays `1` (see [`ttylogin`](#ttylogin) for what it does and why).

A syntax error in `headscale-os.conf` disables all its settings; the console and the log report it.

The login banner and `/var/run/headscale-os/ssh` show whether SSH is on, and from where.

**SSH rate limit.** New SSH connections on the uplink are limited per IPv4 source address and per IPv6 /64: a burst
of 20, then 10 per minute. This applies whatever `SSH_ALLOW_FROM` says. Dropped attempts count too, so a source that
keeps hammering stays blocked until it slows down. It does not limit SSH through the WireGuard tunnel. The limit is a
fixed default (`/usr/share/nftables.d/`). `nft list set inet fw4 ssh_ratelimit4` (or `ssh_ratelimit6`) shows the
sources it is tracking. Scripts that open many SSH sessions should reuse one connection (OpenSSH `ControlMaster` /
`ControlPersist`, as Ansible does by default).

#### SSH bans

Bots try to log in within minutes of SSH being reachable. Login is key-only, so they cannot get in, but they fill
the log. [banIP](https://github.com/openwrt/packages/blob/master/net/banip/README.md) follows the log and blocks a
source on the uplink for `SSH_BAN_TIME` (default 24 hours) after one login attempt that only a bot makes:

- a user name that does not exist, or several user names in one connection;
- a failed login as root. Your own machines offer a key that works, and a machine without one gets blocked too.

Blocked sources can still reach headscale (443/tcp, 3478/udp); everything else on the uplink is closed anyway. The
uplink's own subnet (for example the LAN behind the same router) is never blocked, the WireGuard tunnel is not
affected (in server mode its port stays reachable), and a reboot lifts all bans. `SSH_BAN_TIME="0"` switches the bans off. banIP only runs while SSH is open on
the uplink, and it downloads no blocklists.

```sh
/etc/init.d/banip report             # blocked sources, by set
/etc/init.d/banip search 203.0.113.7 # is an address blocked?
headscale-os-log banIP               # what banIP did
```

A complete `/data/etc/config/banip` (see [Settings](#settings)) replaces the settings made from `SSH_BAN_TIME`.

#### Static IP addresses

IPv4 and IPv6 are set independently: a family without its `NET_IPV4` or `NET_IPV6` stays
on DHCP or DHCPv6 (with SLAAC). For example, a static IPv4 address with IPv6 from the router needs only the `NET_IPV4*`
lines and `NET_DNS`.

| Setting | Meaning |
|---|---|
| `NET_IPV4` | one IPv4 address with prefix length, e.g. `192.0.2.10/24` |
| `NET_IPV4_GATEWAY` | IPv4 default gateway. Without it there is no IPv4 default route. |
| `NET_IPV6` | one or more IPv6 addresses with prefix length, separated by spaces, e.g. a GUA and a ULA: `2001:db8::10/64 fd12:3456:789a::10/64`. Replaces DHCPv6 and SLAAC on the uplink. Or `off`: no IPv6 on the uplink at all, see below. |
| `NET_IPV6_GATEWAY` | IPv6 default gateway, often the router's link-local address (`fe80::1`). Without it there is no IPv6 default route. |
| `NET_DNS` | DNS servers, IPv4 and/or IPv6, separated by spaces. They replace the servers from DHCP/DHCPv6. IPv4 servers are used while IPv4 is up, IPv6 servers while IPv6 is up. |

**Automatic IPv6.** Without `NET_IPV6`, IPv6 uses SLAAC and DHCPv6 (OpenWrt's `dhcpv6` protocol), which also
works on networks with SLAAC only. If DHCPv6 assigns an address, it is the only one used: some providers route only
that one, and connections from a SLAAC address would fail. With `NET_IPV6_IFACEID`, the SLAAC address is used as well. No prefix delegation is requested: the box is not a router. These settings
adjust it, and are ignored while `NET_IPV6` is set:

| Setting | Meaning |
|---|---|
| `NET_IPV6_IFACEID` | fixed interface ID for SLAAC addresses, e.g. `::253`: the box gets the router's prefix plus this suffix, such as `2001:db8:1:2::253`, so its address is easy to read and to put into DNS, and doesn't change with the network card. Default: derived from the MAC address (EUI-64). (`ip6ifaceid`) |
| `NET_IPV6_REQADDRESS` | request an address via DHCPv6: `try` (default), `force`, or `none` for SLAAC addresses only. (`reqaddress`) |
| `NET_IPV6_PEERDNS` | `0` ignores DNS servers from DHCPv6 and router advertisements. Default `1`. `NET_DNS` always replaces them. (`peerdns`) |

**IPv6 off.** `NET_IPV6="off"` removes the IPv6 interface (`wan6`) and switches IPv6 off on the uplink device
(`disable_ipv6`): no address, not even link-local, and no router advertisements or DHCPv6. The other
`NET_IPV6_*` settings and IPv6 servers in `NET_DNS` are then ignored. The tailnet's own IPv6 addresses
(`prefixes.v6` in headscale's config) are not affected: they live inside the WireGuard tunnels. Remove any AAAA
record for the server name, or clients try IPv6 first and wait for a timeout.

- If both families are static, set `NET_DNS`: otherwise the box has no DNS server, and ACME, NTP and DERP map
  downloads fail.
- An invalid value is reported on the console and in the log, and that family stays on DHCP, so a typo doesn't
  take the box offline on a network that has DHCP.
- The boot log shows what was applied, e.g. `uplink: IPv4 192.0.2.10/24 via 192.0.2.1, DNS 192.0.2.1`.
- These settings change the interfaces `wan` (IPv4) and `wan6` (IPv6). With a `/data/etc/config/network` override,
  they still win, as long as the override keeps those interface names.

#### Dynamic DNS

For a box whose public addresses can change. OpenWrt's [ddns-scripts](https://openwrt.org/docs/guide-user/services/ddns/client) enter its
IPv4 and IPv6 address in the DNS at boot and whenever they change.

- **Provider:** set `DDNS_PROVIDER` to its name in ddns-scripts, e.g. `desec.io`, `duckdns.org`, `dynv6.com` or
  `cloudflare.com-v4` (`ls /usr/share/ddns/default` on the box lists them all), and `DDNS_USERNAME` (default:
  `DDNS_HOSTNAME`) and `DDNS_PASSWORD` to the login or API token. Some also need `DDNS_DOMAIN`, `DDNS_PARAM_ENC` or
  `DDNS_PARAM_OPT`.
- **Any other provider:** set `DDNS_URL` (IPv4) and/or `DDNS_URL_IPV6` to its update URL. `[IP]`, `[DOMAIN]`,
  `[USERNAME]` and `[PASSWORD]` in it are replaced.
- **Private addresses are never published.** The box waits for a public one. `DDNS_FAMILY` (`both`, `4`, `6`) limits
  the update to one address family.
- **Behind a router with NAT:** set `DDNS_IP_SOURCE_IPV4="web"`. A web service then reports the IPv4 address the box
  reaches the internet with: by default deSEC's `https://checkipv4.dedyn.io/`, or another one in `DDNS_IP_URL_IPV4`,
  such as `https://ipv4.icanhazip.com/` (any service whose answer contains the address; it is asked over IPv4 only,
  every 10 minutes). The router must forward 443/tcp and 3478/udp to the box. `DDNS_IP_SOURCE_IPV6` and
  `DDNS_IP_URL_IPV6` (default `https://checkipv6.dedyn.io/`) do the same for IPv6, which normally needs no NAT: its
  default, `interface` (the box's own address), is right almost always.
- **Or copy another name:** if the router already keeps a name of its own up to date (MyFRITZ!, its provider's dynamic
  DNS, ...), set `DDNS_IP_SOURCE_IPV4="dnscopy"` and `DDNS_IP_HOSTNAME_IPV4` to that name: its IPv4 address (A record)
  is published, checked every 10 minutes. A change reaches the box once that name's DNS cache time (TTL) has run out,
  unless `DDNS_IP_DNS_SERVER_IPV4` names a DNS server to ask instead: the name's authoritative server (see
  `nslookup -type=ns`) answers without that delay. If the router answers its own name with its LAN address, nothing is
  published: set `DDNS_IP_DNS_SERVER_IPV4` or `NET_DNS` to a public server.
  (`DDNS_IP_SOURCE_IPV6="dnscopy"` with `DDNS_IP_HOSTNAME_IPV6` and `DDNS_IP_DNS_SERVER_IPV6` copies the AAAA record,
  but that is only right for a name that has the box's own IPv6 address.)
- `server_url`, `tls.acme.hostname` and `DDNS_HOSTNAME` must be the same name.
- The console and the login banner show the result: `update sent`, and `ok` once the DNS shows the address. Details
  are in `/var/log/ddns/`.
- After every boot, each family sends one update, even if the DNS is right. deSEC may refuse the second one
  seconds later (too many requests): the console then says so, and the next check 10 minutes later shows `ok`.
- Put the password in single quotes; it can't contain a backslash. It is stored in plain text on the data disk: use a
  token that can only change this one name, if the provider offers that.

#### Log

The log, including headscale's own output, is kept for 90 days in `/data/log` (`LOG_KEEP_DAYS`), compressed by day:

```sh
headscale-os-log                     # today
headscale-os-log --since 7d ssh      # the last 7 days, lines with "ssh"
headscale-os-log 203.0.113.7         # everything from one address
headscale-os-log --list              # files and sizes
logread -f                           # new messages as they arrive
```

- Lines are written every 15 minutes and at shutdown; warnings, errors and SSH logins within about 10 seconds. A power
  cut can lose up to 15 minutes of other messages.
- Successful `GET` requests that repeat, for example from an admin tool that polls the API, are logged once an hour
  per address and path, and the others are counted in one line. Failed requests and changes are always kept.
- The log takes at most 200 MB, or a quarter of a smaller data disk; the oldest files are deleted first.
- It contains visitors' IP addresses (and those of WireGuard peers), which are personal data in the EU. Set `LOG_KEEP_DAYS` to what you need.

#### Remote syslog

With `LOG_ENABLE="1"` and `LOG_IP` set, headscale-os also streams the log to a syslog server (OpenWrt's `logread -f -r`, configured as `log_ip`, `log_port`
and `log_proto` in `/etc/config/system`):

- Only messages logged after the data disk is mounted are forwarded, including everything from headscale. Messages
  from earlier in the boot, and messages logged while the server is unreachable, are only in the local log.
  `logread` reconnects every second.
- The messages are **not encrypted**, and they contain node names, user names and client IP addresses. Use a
  collector on the local network, or one you reach through a tunnel. Don't send logs across the internet in plain text.
- With `LOG_PROTO="tcp"` a lost connection is noticed and re-established; with UDP, messages can be lost silently.
- Invalid values are rejected with a message in the local log, and remote syslog then stays off.
- Check it with `ps w | grep 'logread -f'` and `logger test`.

#### WireGuard tunnel

A tunnel that is independent of headscale, for example to send logs encrypted over the internet, or to reach SSH
without opening port 22. `WG_MODE` selects who connects:

- **`client`** (default): headscale-os connects **out** to one peer, for example the log server. It opens no port in the
  uplink firewall.
- **`server`**: headscale-os waits for connections from any number of peers, see [Server mode](#wireguard-server-mode).

In both modes the tunnel's firewall zone (`wg`) drops all new inbound connections: a peer can't reach headscale or
anything else on this box through the tunnel, not even with a ping, and SSH only if you allow it with
`WG_SSH_ALLOW_FROM`. Nothing is forwarded, neither between peers nor to the box's network. The box is not a router, so
`0.0.0.0/0` and `::/0` are refused as allowed IPs.

| Setting | Meaning |
|---|---|
| `WG_ENABLE` | `"1"` switches the tunnel on. Default: off, and the other `WG_*` settings are ignored. |
| `WG_MODE` | `client` (default) or `server`. The settings of the other mode are ignored. |
| `WG_ADDRESS` | this box's tunnel address(es), e.g. `10.99.0.2/32`, for a server e.g. `10.99.0.1/24` |
| `WG_SSH_ALLOW_FROM` | tunnel addresses allowed to SSH to this box, e.g. `10.99.0.1/32`, or `any`. Needs `SSH_ENABLE="1"`. Default: no SSH over the tunnel. |
| **Client** | |
| `WG_PEER_PUBLIC_KEY` | the peer's public key |
| `WG_PEER_ENDPOINT` | the peer's `host:port`, `[IPv6]:port` or `host` (port 51820) |
| `WG_PEER_ALLOWED_IPS` | the addresses reached through the tunnel, e.g. `10.99.0.1/32` |
| `WG_KEEPALIVE` | keepalive in seconds, default `25`, `0` = off. Keeps the connection open through NAT and stateful firewalls. |
| **Server** | |
| `WG_LISTEN_PORT` | UDP port, default `51820`. Opened in the box's own firewall; a router or provider firewall in front must let it through. |
| `WG_PEER1_PUBLIC_KEY`, `WG_PEER2_PUBLIC_KEY`, … | the public key of each peer |
| `WG_PEER1_ALLOWED_IPS`, `WG_PEER2_ALLOWED_IPS`, … | the tunnel address(es) of each peer, e.g. `10.99.0.2/32` |

**Client mode, for example for logs:**

1. Put the settings into `/data/etc/headscale-os.conf` with `WG_ENABLE="1"`, and send logs through the tunnel with
   `LOG_ENABLE="1"` and `LOG_IP="10.99.0.1"` (use `LOG_PROTO="tcp"` for a reliable connection).
2. On first boot, headscale-os generates the box's key pair in `/data/wireguard/` (`private.key`, `public.key`).
   The public key is shown in the login banner and in `logread -e headscale-os-data`. To use your own key, put it
   into `/data/wireguard/private.key` before booting. An optional `/data/wireguard/preshared.key` is used as the
   preshared key.
3. Add the box as a peer on the log server, with its public key and `AllowedIPs = 10.99.0.2/32`. No endpoint is
   needed there: the box connects out, so it also works behind NAT.
   ```ini
   # /etc/wireguard/wg0.conf on the log server
   [Interface]
   Address = 10.99.0.1/24
   ListenPort = 51820
   PrivateKey = <log server private key>

   [Peer]
   PublicKey = <contents of /data/wireguard/public.key>
   AllowedIPs = 10.99.0.2/32
   ```
4. Let the syslog server listen on `10.99.0.1` only. On the box, `wg show` shows the latest handshake.

**SSH over the tunnel.** With `SSH_ENABLE="1"` and `WG_SSH_ALLOW_FROM`, admins reach SSH through the tunnel, while
SSH stays closed on the public uplink:

```sh
SSH_ENABLE="1"
WG_ENABLE="1"
WG_SSH_ALLOW_FROM="10.99.0.1/32"      # SSH only from the tunnel peer
SSH_ALLOW_FROM="none"                 # keep the uplink closed (unset would mean "any")
```

- Login is key-only, as on the uplink.
- WireGuard only accepts packets from the peer whose source is inside `WG_PEER_ALLOWED_IPS`. To SSH from machines
  behind the peer (the peer as a hub, e.g. an admin laptop at `10.99.0.5`), include them in both settings, e.g.
  `WG_PEER_ALLOWED_IPS="10.99.0.0/24"` and `WG_SSH_ALLOW_FROM="10.99.0.1/32 10.99.0.5/32"`.
- If the tunnel can't come up (peer down, settings invalid), SSH over it is gone too. The console (KVM, serial) always
  works.

##### WireGuard server mode

Example with two peers, and SSH only through the tunnel:

```sh
WG_ENABLE="1"
WG_MODE="server"
WG_ADDRESS="10.99.0.1/24"
WG_PEER1_PUBLIC_KEY="the laptop's public key"
WG_PEER1_ALLOWED_IPS="10.99.0.2/32"
WG_PEER2_PUBLIC_KEY="the phone's public key"
WG_PEER2_ALLOWED_IPS="10.99.0.3/32"

SSH_ENABLE="1"
SSH_ALLOW_FROM="none"
WG_SSH_ALLOW_FROM="any"
```

On the laptop:

```ini
[Interface]
PrivateKey = <the laptop's private key>
Address = 10.99.0.2/32

[Peer]
PublicKey = <contents of /data/wireguard/public.key>
Endpoint = headscale.example.com:51820
AllowedIPs = 10.99.0.1/32
PersistentKeepalive = 25
```

- **Connections are logged:** `headscale-os-log WireGuard` shows when a peer connected, from which address, and when it
  was gone. The login banner lists all peers, the console shows how many are connected. WireGuard has no disconnect: a
  peer without a handshake for 3 minutes counts as gone, also an idle one without `PersistentKeepalive`. Attempts with
  unknown keys are dropped silently.
- **The box can't call a peer** that has not connected yet. For syslog to a peer, that peer needs `PersistentKeepalive`.
- **An invalid peer** is left out and reported in the log; the others keep working.
- **Preshared keys** are optional: `/data/wireguard/preshared1.key` for peer 1 and so on.

**Tunnel prefixes never use the uplink.** Whenever allowed IPs are set, in either mode, a firewall rule rejects new
connections to those prefixes on the uplink, even with `WG_ENABLE` off or invalid `WG_*` settings. Without it,
traffic for the tunnel (e.g. syslog to `LOG_IP="10.99.0.1"`) would follow the default route in plain text whenever the
tunnel is not up. With the rule it goes through the tunnel or nowhere; the console and log warn while the tunnel is
not active. Because of this, the prefixes must not overlap the uplink network (gateway, DNS or DHCP server), and
replies to connections that come in over the uplink are not affected.

Invalid settings are rejected with a message in the local log, and the tunnel then stays off. The tunnel uses the
interface name `wg0`; don't define one with that name in a `/data/etc/config/network` override.

Kernel command line options (GRUB `e`, iPXE `headscale-os-args`, PXE `APPEND`):

| Option | Meaning |
|---|---|
| `headscale-os.datalabel=LABEL` | use a different filesystem label |
| `headscale-os.datawait=SECONDS` | how long to wait for the data disk (default 20; slow USB) |
| `headscale-os.keymap=NAME` | console keyboard layout, overrides `KEYMAP` |

### Keyboard layout

The local (VGA/keyboard) console uses the German layout (`de-latin1-nodeadkeys`) by default. The keymap applies to every
virtual terminal, including the console root shell and VM consoles such as Proxmox noVNC. A serial console is not affected:
there the layout is the terminal client's (e.g. xterm.js).

The first of these that is set wins:

1. Kernel command line `headscale-os.keymap=NAME`
2. `KEYMAP="NAME"` in `/data/etc/headscale-os.conf` (applied once the data disk is mounted)
3. The build default: `KEYMAP` for `scripts/build.sh` / `scripts/docker-build.sh`, or the `keymap` workflow input
   (default `de-latin1-nodeadkeys`; `us` or empty keeps the kernel's US layout).
   It is active before the data disk is mounted, so it also covers the console without a data disk.

`NAME` is one of the built-in keymaps, which are compiled at build time from Debian's `console-data` (the classic kbd
keymaps). Examples: `de-latin1-nodeadkeys` (German), `sg-latin1` (Swiss German), `fr-latin9`, `uk`, `us`.
`headscale-os-keymap -l` lists them all. `NAME` can also be the path to a binary keymap, created on any Linux system with
`loadkeys -b <map> > my.bmap`, for example `/data/etc/my.bmap`. To switch the layout at runtime,
run `headscale-os-keymap NAME`.

### Console

There is one boot mode. Every console (KVM, VGA, serial) shows a **status screen** instead of a login prompt. It
refreshes every 15 seconds and shows the versions, memory use, the data disk, whether headscale runs (and if not, why), the IP
addresses, dynamic DNS, SSH, log and WireGuard state, and the last warnings and errors from the log. A small menu offers:

| Key | Action |
|---|---|
| Enter | refresh |
| `1` | the last 40 log messages |
| `2` | headscale users and nodes (read-only) |
| `3` | reboot (confirm by typing `reboot`) |
| `4` | power off (confirm by typing `poweroff`) |
| `5` | root shell (no password) |

The screen itself gives no shell: input is only compared with the menu keys, and it uses no pager or editor that
could open one. Ctrl-C and Ctrl-Z are ignored. Leaving the root shell (`exit`) returns to the status screen.
headscale keeps running the whole time, and the root shell also works without a data disk, for recovery.

**Why there is no console password.** The console is the trust boundary: **whoever has the console has root.** They
can edit the kernel command line in GRUB (e.g. `rdinit=/bin/sh`), boot other media, or start the kernel from the
hypervisor with any options, and the data disk is not encrypted. A password on the menu would only pretend to
protect it, and it would lock you out exactly when the data disk (where it would live) is broken. Closing that would
need Secure Boot, disk encryption and locked firmware; OpenWrt kernels are not signed, so headscale-os does not try.
Instead:

- Protect the console access itself: KVM-over-IP, IPMI/BMC, serial console servers, hypervisor consoles.
- Opening the root shell is logged as `console root shell opened on <tty>` (facility `auth`, level `warn`), and
  leaving it as `console root shell closed on <tty>`, so with remote syslog on (`LOG_ENABLE`) both reach the log server.
- Root still has no usable password, and SSH stays key-only.

#### `ttylogin`

`ttylogin` is a standard OpenWrt setting (`option ttylogin` in `/etc/config/system`). On stock OpenWrt, procd
starts `/usr/libexec/login.sh` on every console (`askconsole`/`askfirst` in `/etc/inittab`), and that script
reads the option:

```sh
# OpenWrt's /usr/libexec/login.sh (package base-files), after setting TERM
[ "$(uci -q get system.@system[0].ttylogin)" = 1 ] || exec /bin/login -f root
exec /bin/login
```

| `ttylogin` | Stock OpenWrt console |
|---|---|
| `0` (OpenWrt's default) | root shell without a password (`login -f root` skips the password) |
| `1` | password prompt (`/bin/login`) |

headscale-os replaces `/usr/libexec/login.sh` with its own script, the status screen and menu described above.
That script ignores `ttylogin`: the console always shows the menu, and entry `5` opens the root shell. The option has
no effect on a normal headscale-os system.

headscale-os still sets `ttylogin='1'`: once at first boot (`files/etc/uci-defaults/90-headscale-os`), and again on
every boot after the `/data/etc/config/` overrides (`headscale-os-data`), because a `system` override file without
the option would bring back OpenWrt's default `0`. This only keeps OpenWrt's own setting consistent. If the
headscale-os script were ever missing from an image, OpenWrt's script would ask for a password instead of opening a
shell, and since root has no usable password, nobody could log in that way.

### Status and troubleshooting

Logging in over SSH or opening the console root shell shows a status summary. The same information is on the [console](#console) and in:

- `/var/run/headscale-os/status`: data disk state or failure reason
- `/var/run/headscale-os/headscale-status`: why headscale did or did not start
- `logread -e headscale-os -e headscale`

If SSH is off or unreachable (the default, or no data disk, no key) and you need a shell, use the console's root
shell (menu entry `5`): on the local console, or on the **serial console** entry with a serial terminal (e.g. Proxmox
xterm.js with a `serial0` socket). It works without a data disk too.

### Public IP deployment

headscale-os can run directly on a public IP, for example on a VPS or a dedicated server, with no router or
NAT in front of it. The defaults already treat the uplink as untrusted:

- Only **tcp/443** (headscale, REST API and DERP) and **udp/3478** (STUN) are open to everyone. Metrics
  listen on localhost only, and :8443 is reachable only through the 443 DNAT.
- Let's Encrypt uses TLS-ALPN-01 on port 443, so port 80 stays closed.
- The embedded DERP server only relays for nodes of this tailnet (`verify_clients: true`).

Before exposing the machine, check the following:

1. **Keep SSH off, or narrow.** SSH is off by default; with provider console access (KVM, serial) you can leave it
   off. `SSH_ENABLE="1"` alone opens it to the whole internet: still key-only and rate limited per source, but
   every scanner will knock. Better, allow only your admin address or bastion:
   ```sh
   # /data/etc/headscale-os.conf  (or: prepare-data-disk.sh --conf FILE)
   SSH_ENABLE="1"
   SSH_ALLOW_FROM="203.0.113.7/32 2001:db8:1234::/48"
   ```
   Avoid `"any"` and broad private ranges: on a hoster's shared network segment those admit other customers.
   With the [WireGuard tunnel](#wireguard-tunnel) you can keep SSH closed on the uplink and allow it only through
   the tunnel (`WG_SSH_ALLOW_FROM`, and `SSH_ALLOW_FROM="none"`).
2. **Replace the allow-all ACL policy** (see [ACL policy](#acl-policy)) before you onboard users. Otherwise every
   registered node can reach every other node.
3. **Protect API keys.** The REST API is served on the public port 443. Every API key is a full admin credential:
   give keys short expiry times and revoke keys you no longer use (see [Remote administration](#remote-administration-api)).
4. **Use the provider's firewall as a second layer**, if there is one: allow tcp/443 and udp/3478 from anywhere, and
   tcp/22 only from the admin address (and the port of the WireGuard server, if you use it).
5. **Rebuild regularly.** There is no package manager, so security fixes for headscale, dropbear or the kernel only
   reach the machine through a new image (see [Upgrades](#upgrades)). A build takes about 2 minutes.
6. **Make [backups](#backup-and-restore).** Losing `noise_private.key` forces every client to register again.
7. **Plan for DERP traffic.** When clients can't connect directly, their traffic is relayed through this machine.
   Check the provider's bandwidth limits.
8. **Keep logs elsewhere if you need an audit trail.** Whoever takes over the box can change the log on its data
   disk. Send it to a remote syslog server with `LOG_ENABLE="1"` and `LOG_IP` (see [Remote syslog](#remote-syslog)). Syslog is unencrypted: over the
   internet, send it through the built-in [WireGuard tunnel](#wireguard-tunnel), or use a collector on the
   provider's private network.
9. **Unused IPv6:** if the server has no IPv6 connectivity, or you don't want headscale reachable over IPv6, set
   `NET_IPV6="off"` (see [IPv6 off](#static-ip-addresses)) and publish no AAAA record. With IPv6 on, the same two
   ports are open on both address families.

Limitations: Secure Boot is not supported, and on a VPS the provider can read the data disk and memory, as with
any self-hosted control server.

### Behind a NAT router

headscale-os also runs behind a router (here an OpenWrt router; other routers need the same settings). The
router's firewall then provides a second layer, and SSH is not reachable from the internet at all.

On the router:

1. **Give headscale-os a fixed LAN address**, e.g. a static DHCP lease on the router, or `NET_IPV4` (see
   [Static IP addresses](#static-ip-addresses)) in `/data/etc/headscale-os.conf` on headscale-os.
2. **Forward tcp/443 and udp/3478** to that address. Do not forward tcp/22. Forward to port **443**, not 8443:
   headscale-os redirects 443 to headscale itself.
   ```sh
   # on the OpenWrt router; 192.168.1.10 = headscale-os
   for p in tcp:443 udp:3478; do
     uci add firewall redirect
     uci set firewall.@redirect[-1].name="headscale-${p%%:*}-${p##*:}"
     uci set firewall.@redirect[-1].src='wan'
     uci set firewall.@redirect[-1].dest='lan'
     uci set firewall.@redirect[-1].proto="${p%%:*}"
     uci set firewall.@redirect[-1].src_dport="${p##*:}"
     uci set firewall.@redirect[-1].dest_ip='192.168.1.10'
     uci set firewall.@redirect[-1].dest_port="${p##*:}"
     uci set firewall.@redirect[-1].target='DNAT'
   done
   uci commit firewall && service firewall restart
   ```
3. **Let LAN clients reach the public hostname**, using either NAT reflection (on by default for OpenWrt redirects,
   `reflection '1'`) or split DNS (resolve the hostname to the LAN address of headscale-os, e.g. in the router's
   dnsmasq). The Let's Encrypt certificate is issued for the hostname, so it stays valid either way.
4. **Dynamic public IP:** set up DDNS on the router (headscale-os only sees its private IPv4 address).
5. **IPv6:** port forwards are IPv4 only. If headscale-os gets a global IPv6 address, add traffic rules from `wan` to
   `lan` that allow tcp/443 and udp/3478 to that address, and publish an AAAA record. Otherwise publish no AAAA record,
   so clients don't try an unreachable address first.
6. **WireGuard server** (if you use it, see [Server mode](#wireguard-server-mode)): forward its port too, udp/51820 by
   default.

On headscale-os:

- **SSH** (if you want it): allow only the admin subnet, not all private ranges, especially with double NAT,
  where the router's WAN side is a private network too:
  `SSH_ENABLE="1"` and `SSH_ALLOW_FROM="192.168.1.0/24"` in `/data/etc/headscale-os.conf`.
- **Embedded DERP:** leave `derp.server.ipv4` empty or set it to the **public** IP, never to the LAN address.
- **Let's Encrypt** needs nothing extra: TLS-ALPN-01 only uses the forwarded port 443.

The other points of [Public IP deployment](#public-ip-deployment) still apply: ACL policy, API keys, regular rebuilds,
backups and DERP bandwidth.

## Backup and restore

`headscale-os-backup` writes everything that makes up the installation into one file, also while headscale runs: the
database (a consistent copy), `config.yaml`, settings and UCI overrides, noise and DERP keys, certificates, SSH and
WireGuard keys. The log is not included.

- **Automatic:** the first one 10 minutes after boot, then every `BACKUP_INTERVAL` hours, if something changed. They go
  to `/data/backup/`, and the newest `BACKUP_KEEP` are kept. **Copy them to another machine:** if the data disk
  fails, they are gone too.
- **Manual:** `headscale-os-backup` writes to the same folder, `headscale-os-backup FILE` to a file of your choice.

```sh
ssh root@headscale.example.com headscale-os-backup /tmp/backup.tar.gz
scp -O root@headscale.example.com:/tmp/backup.tar.gz .      # -O: there is no SFTP server
```

> **A backup contains secrets and is not encrypted:** private keys, and passwords and tokens from `headscale-os.conf`.

To restore, create a data disk from it, and boot it with the same headscale minor version or the next one (for example
0.30 → 0.31). An older headscale refuses the database, and headscale migrates it only one minor version at a time:

```sh
sudo scripts/prepare-data-disk.sh --restore backup.tar.gz /dev/sdX
```

`--config`, `--conf` and `--ssh-key` replace the backup's files. Don't run the old and the restored box at the same
time: they are the same server.

## Upgrades

Upgrades replace the image: boot the new ISO, or point PXE/iPXE at the new kernel and initrd. All state is on the data disk. Make a [backup](#backup-and-restore) before major headscale upgrades (headscale migrates the DB on start).

## Testing

`scripts/qemu-smoketest.sh <target>` boots the image in QEMU with a prepared data disk and checks it end to end. The
workflow runs it for every target before publishing. It checks, among other things:

- the data disk is mounted, and the root filesystem is a tmpfs
- static IPv4/IPv6 addresses, gateways and DNS servers from `NET_*` are applied to the uplink; with automatic IPv6
  on a SLAAC-only network, the address uses `NET_IPV6_IFACEID` and the default route comes from the router;
  `NET_IPV6="off"` leaves the uplink without any IPv6 address
- the settings template sets nothing, lists every setting, is installed by `prepare-data-disk.sh` without `--conf`,
  and never replaces an existing settings file
- SSH password auth is off, root has no usable password, and LuCI, uhttpd and dnsmasq are absent
- the SSH rate limit rules are loaded on the uplink, and SSH is open from anywhere when `SSH_ALLOW_FROM` is unset
- headscale runs in its ujail as user `headscale`, with no capabilities and `no_new_privs`
- the ACL policy is imported into the database before headscale starts, comments included
- the REST API answers on tcp/443 and rejects requests without an API key
- the console keymap from the data disk overrides the build default (read back from the kernel)
- on x86_64, the QEMU guest agent answers info queries but refuses `guest-exec`, file access and password changes,
  and does not start when the VM has no agent channel
- a reboot really happens (the kernel's `boot_id` changes), and users and policy edits survive it
- without a data disk, headscale fails closed and the console shows why
- remote syslog reaches a receiver on the host, and a system UCI override is applied without changing `ttylogin`
- the WireGuard tunnel comes up with a key that persists across reboots; with `wireguard-tools` and passwordless
  `sudo` on the host (as in the workflow), a host-side peer checks the handshake, traffic out, and that the tunnel
  allows SSH only from the source in `WG_SSH_ALLOW_FROM` and nothing else inbound
- in WireGuard server mode the port is open on the uplink, also for banned sources, and a peer that connects is logged
  and listed
- with the tunnel off, syslog aimed at a tunnel prefix is blocked instead of leaving over the uplink in plain text
- with the settings present but no `SSH_ENABLE` / `LOG_ENABLE` / `WG_ENABLE`, the SSH port is closed, nothing is sent
  to the syslog server, no WireGuard key is generated, and the console says why
- the serial console shows the status screen and menu, other input gives no shell, menu entry `5` opens a root
  shell without a password and logs it, and `exit` returns to the menu
- without a data disk, the console shows why and the root shell still works

`check-image.sh`, `log-test.sh`, `backup-test.sh`, `ddns-test.sh`, `wireguard-test.sh` and `config-test.sh` don't boot the image: they run its own programs in
the build container (`scripts/docker-build.sh --run scripts/<test> <target>`), because the image's busybox lacks common
tools that a PC has. They check the image's contents and IPv6 address selection, the log on the data disk, backup and
restore, the configuration made from the WireGuard settings of both modes, dynamic DNS against a simulated provider, and the config template and the first start of headscale on a new
data disk (database created, policy imported with its comments). The smoketest also restarts with a restored backup, and checks
that the log and the DHCP client ID survive a reboot.

## Repository layout

```
.github/workflows/build.yml   manual build workflow (target selectable), test builds (weekly, pull requests)
config/targets/*.env          per-target settings (IB target, headscale arch, consoles, GRUB)
config/packages.common        package selection (+add / -remove)
config/keys/                  pinned OpenWrt release signing key(s)
files/                        rootfs overlay (init, services, hardening, console menu, templates)
ipxe/boot.ipxe.in             iPXE script template
scripts/build.sh              build pipeline (runs in scripts/Dockerfile.builder)
scripts/docker-build.sh       local build in Docker
scripts/qemu-smoketest.sh     end-to-end boot tests
scripts/check-image.sh        static checks of an image; *-test.sh: log, backup, dynamic DNS, WireGuard
scripts/serial-console.py     drives the serial console in the smoketest
scripts/prepare-data-disk.sh  data disk helper
scripts/release-notes.sh      GitHub Release notes (commits since the previous release)
```

## Design notes

Things that are easy to break again:

- **Everything in `/etc` is new at every boot.** What has to survive belongs on the data disk, for example the DHCP
  client ID (`/data/duid`): with a new one each time, the router may hand out another address.
- **Never use a bare `pidof headscale`.** It also matches `/etc/init.d/headscale` itself, so `service headscale start`
  would believe that headscale runs and skip the import of the ACL policy. Use `hsos_headscale_running`.
- **headscale logs to stderr,** which procd records as `daemon.err`, whatever the level. `hsos_problems` filters by
  headscale's own level.
- **Two IPv6 addresses:** some providers route only the address assigned by DHCPv6, not the one built from the
  announced prefix. `/etc/uci-defaults/91-headscale-os-ipv6` changes OpenWrt's DHCPv6 script for this.
- **Shutdown order:** OpenWrt stops `logd` at 89 and unmounts everything at 90. A service that writes to `/data` when
  it stops needs a lower `STOP`.
- **The image's busybox** lacks common tools. Tests with a PC's tools don't notice, so `check-image.sh` and the
  `*-test.sh` scripts run the image's own programs.
- **OpenWrt's feeds change after a release.** The Image Builder of 25.12.6 misreads their additional package tags
  ("openwrt:section (no such package)"); 25.12.7 fixed it, so builds need 25.12.7 or newer.
- **ddns-scripts** drops backslashes in passwords, so they are refused. Its log can contain a password with a `'`
  unmasked, so only root can read it.
- **The RAM holds the whole OS:** check what a new package pulls in. Dynamic DNS providers that need OpenSSL or BIND
  (about 10 MB) are left out, see `config/packages.common`.

## Contributing

Commits follow [Conventional Commits](https://www.conventionalcommits.org/en/v1.0.0/) (`feat:`, `fix:`, `docs:`, `ci:`, …).
Record user-visible changes in [CHANGELOG.md](CHANGELOG.md) under **Unreleased**.
Release notes are generated from the commit subjects (see `scripts/release-notes.sh`), so write them for users.

### Releases

A release with a version number ([Semantic Versioning](https://semver.org/spec/v2.0.0.html)) is made by pushing a
tag. Every other release is a pre-release named after the commit (a manual run with `publish_release`).

1. In [CHANGELOG.md](CHANGELOG.md), rename **Unreleased** to `## [X.Y.Z] - YYYY-MM-DD` and start a new empty
   **Unreleased** section. Commit (`chore(release): X.Y.Z`) and push to `main`.
2. Tag that commit and push the tag: `git tag vX.Y.Z && git push origin vX.Y.Z`. The workflow builds and tests all
   targets and publishes the release `vX.Y.Z`. It refuses a tag that is not `vX.Y.Z`, not on `main`, or has no
   changelog section, and a headscale pre-release. The release notes hold that section and the commits since the
   previous version.

When OpenWrt rotates its release signing key, add the new public key from
<https://github.com/openwrt/keyring/tree/master/gpg> to `config/keys/` and verify its fingerprint
against <https://openwrt.org/docs/guide-user/security/signatures>.
