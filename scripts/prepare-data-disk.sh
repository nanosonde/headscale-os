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
#                      SSH_ENABLE="1", LOG_ENABLE="1", WG_ENABLE="1").
#                      Without it, the template with every setting commented
#                      out is installed, ready to edit.
#   --restore FILE     start from a backup (headscale-backup-*.tar.gz made by
#                      headscale-os-backup): database, keys, config and settings.
#                      --ssh-key, --config and --conf replace its files.
#   --size SIZE        create <image-file> with this size (e.g. 1G) instead of
#                      formatting an existing block device
#   --label LABEL      filesystem label (default HEADSCALE_DATA)
#   --yes              do not ask for confirmation
#
# Formatting a block device needs root and DESTROYS all data on it.
# Creating an image file needs no root (uses mkfs.ext4 -d).
set -euo pipefail

label=HEADSCALE_DATA
ssh_key="" config="" policy="" conf="" restore="" size="" yes=0
while [ $# -gt 0 ]; do
	case "$1" in
		--ssh-key) ssh_key="$2"; shift 2 ;;
		--config) config="$2"; shift 2 ;;
		--policy) policy="$2"; shift 2 ;;
		--conf) conf="$2"; shift 2 ;;
		--restore) restore="$2"; shift 2 ;;
		--size) size="$2"; shift 2 ;;
		--label) label="$2"; shift 2 ;;
		--yes) yes=1; shift ;;
		-h|--help) sed -n '2,25p' "$0"; exit 0 ;;
		-*) echo "unknown option $1" >&2; exit 1 ;;
		*) break ;;
	esac
done
[ $# -eq 1 ] || { sed -n '2,25p' "$0"; exit 1; }
target="$1"

stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
if [ -n "$restore" ]; then
	# only the folders and files of a backup, nothing absolute, no "..", no links
	list="$(tar -tzf "$restore")" || { echo "$restore is damaged or not a .tar.gz" >&2; exit 1; }
	if grep -qvE '^((headscale|etc|ssh|wireguard)(/[^/]+)*/?|duid|backup-info\.txt)$' <<<"$list" \
		|| grep -qE '(^|/)\.\.(/|$)' <<<"$list" || ! grep -qx 'headscale/db\.sqlite' <<<"$list" \
		|| grep -qv '^[d-]' <<<"$(tar -tvzf "$restore")"; then
		echo "$restore is not a headscale-os backup" >&2
		exit 1
	fi
	tar -xzf "$restore" -C "$stage" --numeric-owner
	sed -n 's/^\(DATE\|HEADSCALE_VERSION\)=/backup: &/p' "$stage/backup-info.txt" 2>/dev/null || true
	rm -f "$stage/backup-info.txt"
fi
mkdir -p "$stage/headscale/acme" "$stage/ssh" "$stage/etc/config"
chmod 0700 "$stage/ssh"
[ -n "$ssh_key" ] && install -m 0600 "$ssh_key" "$stage/ssh/authorized_keys"
[ -n "$config" ] && install -m 0640 "$config" "$stage/headscale/config.yaml"
[ -n "$policy" ] && install -m 0640 "$policy" "$stage/headscale/policy.hujson"
conf_template="$(dirname "$0")/../files/etc/headscale-os/headscale-os.conf.template"
[ -n "$conf" ] || [ ! -f "$stage/etc/headscale-os.conf" ] || conf="$stage/etc/headscale-os.conf"
[ "$conf" = "$stage/etc/headscale-os.conf" ] || install -m 0600 "${conf:-$conf_template}" "$stage/etc/headscale-os.conf"
[ -s "$stage/ssh/authorized_keys" ] || echo "WARNING: no SSH key (--ssh-key), you will not be able to log in via SSH" >&2
if [ -s "$stage/ssh/authorized_keys" ] && ! { [ -n "$conf" ] && grep -Eq '^[[:space:]]*SSH_ENABLE=["'"'"']?1["'"'"']?[[:space:]]*(#.*)?$' "$conf"; }; then
	echo "NOTE: SSH is off: set SSH_ENABLE=\"1\" in etc/headscale-os.conf on the disk (or the --conf file) to log in via SSH (and SSH_ALLOW_FROM to narrow the sources, default any)" >&2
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
