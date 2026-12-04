#!/usr/bin/env bash
# Build a hybrid (dd-able) boot ISO with GRUB.
#   mk-iso.sh <target> <kernel> <initrd> <out.iso> <version-string>
# x86_64: BIOS + UEFI; armsr-armv8: UEFI (arm64).
. "$(dirname "$0")/lib.sh"

load_target "$1"
kernel="$2"; initrd="$3"; out="$4"; version="$5"

command -v grub-mkrescue >/dev/null || die "grub-mkrescue not found (install grub-common)"
command -v xorriso >/dev/null || die "xorriso not found"

stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/boot/grub"
cp "$kernel" "$stage/boot/kernel"
cp "$initrd" "$stage/boot/initrd"

serial_cmd=""
[ "$TARGET" = x86_64 ] && serial_cmd="serial --unit=0 --speed=115200
terminal_input console serial
terminal_output console serial"

cat > "$stage/boot/grub/grub.cfg" <<EOF
# headscale-os $version
$serial_cmd
set timeout=5
set default=0

menuentry "headscale-os $version" {
	linux /boot/kernel $CONSOLE_VGA
	initrd /boot/initrd
}
menuentry "headscale-os $version (serial console)" {
	linux /boot/kernel $CONSOLE_SERIAL
	initrd /boot/initrd
}
EOF

# grub-mkrescue either takes ONE platform via -d, or auto-detects every platform
# installed in /usr/lib/grub. Foreign platforms (arm64-efi on an x86 builder)
# therefore live in /opt/grub so they never leak into the x86 ISO.
grub_dir() {
	local d
	for d in "/usr/lib/grub/$1" "/opt/grub/$1"; do
		[ -f "$d/moddep.lst" ] && { echo "$d"; return 0; }
	done
	return 1
}
args=()
set -- $GRUB_PLATFORMS
if [ $# -eq 1 ]; then
	d="$(grub_dir "$1")" || die "GRUB platform $1 not installed"
	args+=(-d "$d")
else
	installed="$(for d in /usr/lib/grub/*/moddep.lst; do basename "$(dirname "$d")"; done | sort | xargs)"
	wanted="$(printf '%s\n' "$@" | sort | xargs)"
	[ "$installed" = "$wanted" ] || die "GRUB platforms in /usr/lib/grub ($installed) must be exactly: $wanted"
fi

log "Building ISO $out ($GRUB_PLATFORMS)"
grub-mkrescue "${args[@]}" --compress=xz --fonts= --locales= --themes= \
	-o "$out" "$stage" -- -volid HEADSCALE_OS 2>&1 | grep -v '^xorriso : UPDATE' >&2 || true
[ -s "$out" ] || die "ISO creation failed"
