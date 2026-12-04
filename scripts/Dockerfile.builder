# Build environment for headscale-os (used locally and by GitHub Actions).
FROM debian:trixie-slim
ENV DEBIAN_FRONTEND=noninteractive
RUN dpkg --add-architecture arm64 \
    && apt-get update && apt-get install -y --no-install-recommends \
      build-essential file gawk gettext git libncurses-dev libssl-dev \
      python3 python3-setuptools rsync unzip wget curl ca-certificates zstd xz-utils \
      xsltproc gnupg gpgv cpio \
      grub-common grub-pc-bin grub-efi-amd64-bin xorriso mtools \
      e2fsprogs openssh-client openssl \
    # running the image's own programs in the tests (check-image.sh, *-test.sh)
      proot qemu-user \
    # console keymap sources + loadkeys to compile them (scripts/mk-keymaps.sh)
      kbd console-data \
    # arm64 GRUB modules (data only) so x86_64 hosts can build arm64 EFI ISOs.
    # Kept out of /usr/lib/grub so they do not end up in the x86 ISO.
    && cd /tmp && apt-get download grub-efi-arm64-bin:arm64 \
    && dpkg-deb -x grub-efi-arm64-bin_*_arm64.deb /tmp/grub-arm64 \
    && mkdir -p /opt/grub && mv /tmp/grub-arm64/usr/lib/grub/arm64-efi /opt/grub/arm64-efi \
    && rm -rf /tmp/grub-arm64 /tmp/*.deb /var/lib/apt/lists/*
RUN git config --system --add safe.directory '*'
