source "$(dirname "$0")/../lib.sh"

# An empty Docker config, so the build never depends on the developer's own.
T=_out/tmp/test_build
rm -rf "$T"
mkdir -p "$T/dockercfg"
trap 'rm -rf "$T"' EXIT
export DOCKER_CONFIG=$PWD/$T/dockercfg

# A fixed public list, not images.yaml, which may name private images.
scripts/build.sh --images tests/fixtures/images-build.yaml || fail "build failed"
scripts/check-vhd.sh _out/azure-amd64.vhd || fail "VHD check failed"
assert_contains "$(cat _out/images.txt)" "docker.io/library/nginx:1.29-alpine" "list recorded"
[[ ! -e _out/image-cache.oci && ! -e _out/azure-amd64.vhd.zst ]] || fail "intermediates left behind"
# nothing credential-shaped in the output directory
assert_eq "" "$(find _out -name 'config.json' -o -name '.docker*')" "no docker config in _out"
# everything in _out belongs to the caller, not root
assert_eq "" "$(find _out ! -user "$(id -u)")" "files in _out owned by someone else"
