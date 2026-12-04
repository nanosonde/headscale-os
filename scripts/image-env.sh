# shellcheck shell=bash
# Sourced by the tests that run a built image's own programs without booting it
# (check-image.sh, ddns-test.sh, wireguard-test.sh, log-test.sh, backup-test.sh), in the build container:
#   scripts/docker-build.sh --run scripts/log-test.sh [target]
# Unpacks the image's root filesystem to $R (a temporary folder $W/rootfs) and runs programs
# in it with proot, and qemu-user for another architecture. The image's busybox lacks common
# tools, which tests with the build container's own tools would not notice.
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

load_target "${1:-x86_64}"
OUT_DIR="$(realpath "${OUT_DIR:-$REPO_ROOT/out/$TARGET}")"
INITRD="$OUT_DIR/headscale-os-$TARGET-initrd"
[ -s "$INITRD" ] || die "missing $INITRD (build it first: scripts/docker-build.sh $TARGET)"
W="$(mktemp -d)"; R="$W/rootfs"
mkdir "$R"
if [ "${INITRD_COMPRESSION:-gzip}" = none ]; then cat "$INITRD"; else gzip -dc "$INITRD"; fi |
	(cd "$R" && cpio -idm --quiet --no-absolute-filenames 2>/dev/null) || true   # device nodes need root
[ -x "$R/bin/busybox" ] || die "cannot unpack $INITRD"
mkdir -p "$R/tmp/run/headscale-os" "$R/tmp/log" "$R/tmp/lock" "$R/data" "$R/t/bin"
STATE="$R/tmp/run/headscale-os"

PROOT=(proot -0)
case "$HEADSCALE_ARCH:$(uname -m)" in
	amd64:x86_64|arm64:aarch64) ;;
	arm64:*) PROOT+=(-q qemu-aarch64) ;;
	amd64:*) PROOT+=(-q qemu-x86_64) ;;
esac
PROOT+=(-r "$R" -b /proc -b /dev -w /)

fails=0
t() { eval "$1"; }   # check "description" t '<shell condition>'
check() {
	local d="$1"; shift
	if "$@" >/dev/null 2>&1; then printf '  \033[32mPASS\033[0m %s\n' "$d"
	else printf '  \033[31mFAIL\033[0m %s\n' "$d"; fails=$((fails + 1)); fi
}
