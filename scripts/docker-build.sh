#!/usr/bin/env bash
# Run scripts/build.sh inside a clean Ubuntu container (same tooling as CI).
#   scripts/docker-build.sh [target]
# Passes OPENWRT_VERSION / HEADSCALE_VERSION / HEADSCALE_SERIES / KEYMAP / GITHUB_TOKEN through.
. "$(dirname "$0")/lib.sh"

target="${1:-x86_64}"
image="headscale-os-builder:latest"

docker build -q -t "$image" -f "$REPO_ROOT/scripts/Dockerfile.builder" "$REPO_ROOT/scripts" >/dev/null

# Low nofile limit: the Image Builder's fakeroot (faked) otherwise spins for
# ages iterating over Docker's huge default fd limit.
docker run --rm \
	--ulimit nofile=1024:1024 \
	-u "$(id -u):$(id -g)" \
	-e HOME=/tmp \
	-e OPENWRT_VERSION -e HEADSCALE_VERSION -e HEADSCALE_SERIES -e KEYMAP -e GITHUB_TOKEN -e HEADSCALE_OS_VERSION \
	-v "$REPO_ROOT:/src" -w /src \
	"$image" scripts/build.sh "$target"
