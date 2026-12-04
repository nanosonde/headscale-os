#!/usr/bin/env bash
# Build headscale-os for one target with the official OpenWrt Image Builder.
#
#   scripts/build.sh [target]            (default: x86_64)
#
# Environment:
#   OPENWRT_VERSION    OpenWrt release or "latest" (default latest stable)
#   HEADSCALE_VERSION  headscale release or "latest" (default latest)
#   KEYMAP             default console keyboard layout (default de-latin1-nodeadkeys;
#                      "us" or empty = the kernel's built-in US layout)
#   BUILD_DIR          work/cache directory (default ./build)
#   OUT_DIR            output directory (default ./out/<target>)
#
# Outputs (in OUT_DIR):
#   headscale-os-<target>-kernel          official OpenWrt kernel
#   headscale-os-<target>-initrd           complete rootfs as initramfs (cpio)
#   headscale-os-<target>.iso             hybrid ISO (USB stick / CD / VM)
#   headscale-os-<target>-boot.ipxe       iPXE script
#   headscale-os-<target>.manifest        package list
#   headscale-os-<target>-build-info.env  resolved versions
#   SHA256SUMS
# Every file but SHA256SUMS carries the target in its name, so the files of
# all targets can be published together in one GitHub Release.
. "$(dirname "$0")/lib.sh"

load_target "${1:-x86_64}"
BUILD_DIR="$(realpath -m "${BUILD_DIR:-$REPO_ROOT/build}")"
OUT_DIR="$(realpath -m "${OUT_DIR:-$REPO_ROOT/out/$TARGET}")"

KEYMAP="${KEYMAP-de-latin1-nodeadkeys}"
[[ "$KEYMAP" =~ ^[A-Za-z0-9_.+-]*$ ]] || die "invalid KEYMAP '$KEYMAP'"

eval "$("$REPO_ROOT/scripts/resolve-versions.sh" "${OPENWRT_VERSION:-latest}" "${HEADSCALE_VERSION:-latest}")"
GIT_SHA="$(git -C "$REPO_ROOT" rev-parse --short HEAD 2>/dev/null || echo unknown)"
BUILD_DATE="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
HEADSCALE_OS_VERSION="${HEADSCALE_OS_VERSION:-owrt${OPENWRT_VERSION}-hs${HEADSCALE_VERSION}-${GIT_SHA}}"
log "Target $TARGET ($IB_TARGET): OpenWrt $OPENWRT_VERSION, headscale $HEADSCALE_VERSION, keymap ${KEYMAP:-us (kernel default)}"

mkdir -p "$BUILD_DIR/cache" "$OUT_DIR"
rm -f "$OUT_DIR"/*

# --- 1. Image Builder ----------------------------------------------------------
ib_tar="$("$REPO_ROOT/scripts/fetch-imagebuilder.sh" "$OPENWRT_VERSION" "$IB_TARGET" "$BUILD_DIR/cache")"
ib_dir="$BUILD_DIR/ib-$OPENWRT_VERSION-$IB_TARGET_DASH"
rm -rf "$ib_dir"
mkdir -p "$ib_dir"
log "Extracting Image Builder"
tar -xf "$ib_tar" -C "$ib_dir" --strip-components=1
mkdir -p "$ib_dir/tmp"
# Image Builder 25.12.6 takes everything between the first two "=" of a package's tags as its
# ABI version. Since the feeds carry more tags ("openwrt:abiversion=20201210 openwrt:section=libs"),
# that yields a bogus package "openwrt:section". Read only the ABI version. No-op once fixed upstream.
sed -i "s/| grep openwrt:abiversion | awk -F= '{print \$\$2; exit}'/| grep -o 'openwrt:abiversion=[^ ]*' | head -n 1 | cut -d= -f2/" "$ib_dir/Makefile"

# --- 2. rootfs overlay -----------------------------------------------------------
overlay="$BUILD_DIR/overlay-$TARGET"
rm -rf "$overlay"
cp -a "$REPO_ROOT/files" "$overlay"
"$REPO_ROOT/scripts/fetch-headscale.sh" "$HEADSCALE_VERSION" "$HEADSCALE_ARCH" "$overlay/usr/bin/headscale"
cat > "$overlay/etc/headscale-os-release" <<EOF
HEADSCALE_OS_VERSION="$HEADSCALE_OS_VERSION"
HEADSCALE_OS_TARGET="$TARGET"
OPENWRT_VERSION="$OPENWRT_VERSION"
HEADSCALE_VERSION="$HEADSCALE_VERSION"
GIT_SHA="$GIT_SHA"
BUILD_DATE="$BUILD_DATE"
EOF
"$REPO_ROOT/scripts/mk-keymaps.sh" "$overlay/usr/share/keymaps"
if [ -n "$KEYMAP" ]; then
	[ -f "$overlay/usr/share/keymaps/$KEYMAP.bmap" ] || die "unknown KEYMAP '$KEYMAP' (available: $overlay/usr/share/keymaps/)"
	mkdir -p "$overlay/etc/headscale-os"
	echo "$KEYMAP" > "$overlay/etc/headscale-os/keymap"
fi
chmod -R go-w "$overlay"

# --- 3. packages -----------------------------------------------------------------
packages="$(sed -e 's/#.*//' "$REPO_ROOT/config/packages.common" | xargs) ${TARGET_PACKAGES:-}"
log "Packages: $packages"

# --- 4. make image ---------------------------------------------------------------
log "Running Image Builder"
make -C "$ib_dir" image \
	PROFILE="$PROFILE" \
	PACKAGES="$packages" \
	FILES="$overlay" \
	EXTRA_IMAGE_NAME=headscale-os \
	>"$BUILD_DIR/imagebuilder-$TARGET.log" 2>&1 \
	|| { tail -n 40 "$BUILD_DIR/imagebuilder-$TARGET.log" >&2; die "Image Builder failed (full log: $BUILD_DIR/imagebuilder-$TARGET.log)"; }

bin="$ib_dir/bin/targets/$IB_TARGET"
rootfs_tgz="$(ls "$bin"/*-headscale-os-*"$PROFILE"-rootfs.tar.gz 2>/dev/null | head -n1)"
kernel="$(ls "$bin"/*-headscale-os-*"$PROFILE"-kernel.bin 2>/dev/null | head -n1)"
manifest="$(ls "$bin"/*-headscale-os-*"$PROFILE".manifest 2>/dev/null | head -n1)"
[ -f "$rootfs_tgz" ] || die "rootfs.tar.gz not produced (see $BUILD_DIR/imagebuilder-$TARGET.log)"
[ -f "$kernel" ] || die "kernel not produced"

# --- 5. initramfs + kernel -------------------------------------------------------
log "Creating initramfs"
python3 -I "$REPO_ROOT/scripts/mk-initrd.py" "$rootfs_tgz" "$OUT_DIR/headscale-os-$TARGET-initrd" "${INITRD_COMPRESSION:-gzip}"
cp "$kernel" "$OUT_DIR/headscale-os-$TARGET-kernel"
cp "$manifest" "$OUT_DIR/headscale-os-$TARGET.manifest"

# --- 6. ISO ----------------------------------------------------------------------
"$REPO_ROOT/scripts/mk-iso.sh" "$TARGET" "$OUT_DIR/headscale-os-$TARGET-kernel" \
	"$OUT_DIR/headscale-os-$TARGET-initrd" "$OUT_DIR/headscale-os-$TARGET.iso" "$HEADSCALE_OS_VERSION"

# --- 7. iPXE ---------------------------------------------------------------------
sed -e "s|@VERSION@|$HEADSCALE_OS_VERSION|g" \
	-e "s|@TARGET@|$TARGET|g" \
	-e "s|@KERNEL@|headscale-os-$TARGET-kernel|g" \
	-e "s|@INITRD@|headscale-os-$TARGET-initrd|g" \
	-e "s|@CMDLINE@|$CONSOLE_VGA|g" \
	"$REPO_ROOT/ipxe/boot.ipxe.in" > "$OUT_DIR/headscale-os-$TARGET-boot.ipxe"

# --- 8. metadata -----------------------------------------------------------------
cat > "$OUT_DIR/headscale-os-$TARGET-build-info.env" <<EOF
TARGET=$TARGET
HEADSCALE_OS_VERSION=$HEADSCALE_OS_VERSION
OPENWRT_VERSION=$OPENWRT_VERSION
HEADSCALE_VERSION=$HEADSCALE_VERSION
KEYMAP=$KEYMAP
GIT_SHA=$GIT_SHA
BUILD_DATE=$BUILD_DATE
EOF
(cd "$OUT_DIR" && sha256sum -- * > SHA256SUMS.tmp && mv SHA256SUMS.tmp SHA256SUMS)

log "Done:"
ls -lh "$OUT_DIR" >&2
