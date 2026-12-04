#!/usr/bin/env bash
# Prepare an headscale-os data disk (ext4, label HEADSCALE_DATA).
#
#   prepare-data-disk.sh [options] <block-device | image-file>
#
# Options:
#   --ssh-key FILE     install FILE as /ssh/authorized_keys (strongly recommended)
#   --config FILE      install FILE as /headscale/config.yaml
#   --policy FILE      install FILE as /headscale/policy.hujson (the initial ACL
#                      policy; imported into headscale's database on first start)
#   --conf FILE        install FILE as /etc/headscale-os.conf (settings; SSH,
#                      remote syslog and WireGuard stay off unless it sets
#                      SSH_ENABLE="1", LOG_ENABLE="1", WG_ENABLE="1")
#   --size SIZE        create <image-file> with this size (e.g. 1G) instead of
#                      formatting an existing block device
#   --label LABEL      filesystem label (default HEADSCALE_DATA)
#   --yes              do not ask for confirmation
#
# Formatting a block device needs root and DESTROYS all data on it.
# Creating an image file needs no root (uses mkfs.ext4 -d).
set -euo pipefail

label=HEADSCALE_DATA
ssh_key="" config="" policy="" conf="" size="" yes=0
while [ $# -gt 0 ]; do
	case "$1" in
		--ssh-key) ssh_key="$2"; shift 2 ;;
		--config) config="$2"; shift 2 ;;
		--policy) policy="$2"; shift 2 ;;
		--conf) conf="$2"; shift 2 ;;
		--size) size="$2"; shift 2 ;;
		--label) label="$2"; shift 2 ;;
		--yes) yes=1; shift ;;
		-h|--help) sed -n '2,20p' "$0"; exit 0 ;;
		-*) echo "unknown option $1" >&2; exit 1 ;;
		*) break ;;
	esac
done
[ $# -eq 1 ] || { sed -n '2,20p' "$0"; exit 1; }
target="$1"

stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/headscale/acme" "$stage/ssh" "$stage/etc/config"
chmod 0700 "$stage/ssh"
[ -n "$ssh_key" ] && install -m 0600 "$ssh_key" "$stage/ssh/authorized_keys"
[ -n "$config" ] && install -m 0640 "$config" "$stage/headscale/config.yaml"
[ -n "$policy" ] && install -m 0640 "$policy" "$stage/headscale/policy.hujson"
[ -n "$conf" ] && install -m 0600 "$conf" "$stage/etc/headscale-os.conf"
[ -n "$ssh_key" ] || echo "WARNING: no --ssh-key given, you will not be able to log in via SSH" >&2
if [ -n "$ssh_key" ] && ! { [ -n "$conf" ] && grep -Eq '^[[:space:]]*SSH_ENABLE=["'"'"']?1["'"'"']?[[:space:]]*(#.*)?$' "$conf"; }; then
	echo "NOTE: SSH is off: set SSH_ENABLE=\"1\" in the --conf file to log in via SSH (and SSH_ALLOW_FROM to narrow the sources, default any)" >&2
fi

if [ -n "$size" ]; then
	[ -e "$target" ] && { echo "$target already exists" >&2; exit 1; }
	truncate -s "$size" "$target"
	mkfs.ext4 -q -L "$label" -d "$stage" -E root_owner=0:0 "$target"
	echo "created $target ($size, label $label)"
	exit 0
fi

[ -b "$target" ] || { echo "$target is not a block device (use --size to create an image file)" >&2; exit 1; }
[ "$(id -u)" = 0 ] || { echo "formatting a block device requires root" >&2; exit 1; }
if [ "$yes" != 1 ]; then
	lsblk -o NAME,SIZE,MODEL,FSTYPE,LABEL,MOUNTPOINTS "$target" || true
	read -r -p "ALL DATA ON $target WILL BE DESTROYED. Type the device path to confirm: " answer
	[ "$answer" = "$target" ] || { echo "aborted" >&2; exit 1; }
fi
mkfs.ext4 -q -F -L "$label" -d "$stage" -E root_owner=0:0 "$target"
echo "formatted $target (label $label)"
