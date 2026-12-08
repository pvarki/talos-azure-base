#!/usr/bin/env bash
# Usage: scripts/build.sh [--images FILE]
# Builds _out/azure-amd64.vhd: a Talos Azure disk image with every image of
# the assembled list (written to _out/images.txt) pre-loaded into its image
# cache. Intermediates (_out/image-cache.oci, _out/azure-amd64.vhd.zst) are
# deleted as soon as the next step has consumed them.
#
# Registry credentials come from $DOCKER_CONFIG/config.json (default
# ~/.docker). The file is mounted read-only into the cache-create container
# and never copied. Credential helpers cannot run in that container, so a
# config using `credsStore` or `credHelpers` is rejected before any pull.
#
# BUILD_OUT replaces _out/ as the output directory (the tests use it). It must
# be inside the repository, the only directory the tool containers see.
set -euo pipefail
source "$(dirname "$0")/lib.sh"

list_args=()
while (($#)); do
  case $1 in
    --images) list_args+=(--images "$2"); shift 2 ;;
    *) echo "unknown argument [$1]" >&2; exit 2 ;;
  esac
done

docker_config=${DOCKER_CONFIG:-$HOME/.docker}/config.json
TOOL_RUN_ARGS=()
if [[ -f "$docker_config" ]]; then
  if ! jq -e '((.credsStore // "") == "") and ((.credHelpers // {}) | length == 0)' \
    "$docker_config" >/dev/null; then
    cat >&2 <<EOF
$docker_config uses a credential helper (credsStore or credHelpers), or is not valid JSON.
The build container cannot run credential helpers: it needs plain "auths" entries.
Set DOCKER_CONFIG to a directory holding a config.json with plain "auths" entries,
or to an empty directory if every image is public.
EOF
    exit 1
  fi
  TOOL_RUN_ARGS=(-v "$docker_config:/docker-config/config.json:ro" -e DOCKER_CONFIG=/docker-config)
fi

out=${BUILD_OUT:-$REPO_ROOT/_out}
cache=$out/image-cache.oci
imager_out=$out/imager
mkdir -p "$out"
rm -rf "$cache" "$imager_out" "$out/azure-amd64.vhd.zst" "$out/azure-amd64.vhd"

echo "==> assembling the image list" >&2
"$REPO_ROOT/scripts/image-list.sh" ${list_args[@]+"${list_args[@]}"} >"$out/images.txt.new"
mv "$out/images.txt.new" "$out/images.txt"
echo "    $(wc -l <"$out/images.txt") images" >&2

echo "==> building the image cache" >&2
image_cache_create "$cache" <"$out/images.txt"

# The imager runs as root and writes root-owned files; hand them back to the
# caller with a container rather than sudo, whether or not it succeeded.
give_back() {
  [[ -e "$imager_out" ]] || return 0
  docker run --rm -q -v "$imager_out:/out" "docker.io/library/busybox:$(version busybox)" \
    chown -R "$(id -u):$(id -g)" /out
}
trap give_back EXIT

echo "==> building the Azure disk image" >&2
mkdir -p "$imager_out"
docker run --rm --privileged -v /dev:/dev \
  -v "$imager_out:/out" -v "$cache:/image-cache.oci:ro" \
  "ghcr.io/siderolabs/imager:$(version talos)" \
  azure --arch amd64 --image-cache /image-cache.oci
give_back
trap - EXIT
mv "$imager_out/azure-amd64.vhd.zst" "$out/azure-amd64.vhd.zst"
rm -rf "$cache" "$imager_out"

echo "==> decompressing" >&2
zstd -d --rm -q "$out/azure-amd64.vhd.zst" -o "$out/azure-amd64.vhd"

echo "==> checking the VHD" >&2
part=$("$REPO_ROOT/scripts/check-vhd.sh" "$out/azure-amd64.vhd")
virtual=$((($(stat -c %s "$out/azure-amd64.vhd") - 512) / 1048576))
echo "built $out/azure-amd64.vhd (virtual size $virtual MiB, IMAGECACHE $((part / 1048576)) MiB)" >&2
