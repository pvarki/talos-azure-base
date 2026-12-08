source "$(dirname "$0")/lib.sh"

# The registry credentials reach only the cache-create container, read-only
# and outside the repository mount, so nothing can copy them into the image.
# A stub docker records each `docker` command line, one per line, and runs
# nothing; for `images k8s-bundle` it prints the fixture bundle. The build
# writes to its own directory under _out/tmp, never to a real build in _out/.
T=_out/tmp/test_build_creds
rm -rf "$T"
mkdir -p "$T/bin" "$T/docker-config"
trap 'rm -rf "$T"' EXIT
cat >"$T/bin/docker" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$STUB_LOG"
[[ "$*" != *" images k8s-bundle"* ]] || cat tests/fixtures/k8s-bundle.txt
EOF
chmod +x "$T/bin/docker"
echo '{"auths":{}}' >"$T/docker-config/config.json"
cfg=$PWD/$T/docker-config/config.json
export STUB_LOG=$PWD/$T/docker.log

# The stub imager writes no disk image, so the build stops after it.
env PATH="$PWD/$T/bin:$PATH" DOCKER_CONFIG="$PWD/$T/docker-config" BUILD_OUT="$PWD/$T/out" \
  scripts/build.sh --images tests/fixtures/images-build.yaml >/dev/null 2>&1 || true

create=$(grep -e 'images cache-create' "$STUB_LOG") || fail "cache-create never ran docker"
imager=$(grep -e 'siderolabs/imager:' "$STUB_LOG") || fail "the imager never ran docker"

[[ "$create" =~ -v\ "$cfg":([^\ ]+)( |$) ]] || fail "cache-create does not mount $cfg: [$create]"
target=${BASH_REMATCH[1]}
[[ "$target" == *:ro ]] || fail "config.json is mounted writable: [$target]"
target=${target%:ro}
[[ "$target" == /* && "$target" != "$PWD" && "$target" != "$PWD"/* ]] ||
  fail "config.json is mounted inside the repository mount: [$target]"
assert_contains "$create" "-e DOCKER_CONFIG=${target%/config.json}" "cache-create points DOCKER_CONFIG at the mount"

assert_not_contains "$imager" "$cfg" "the imager does not get config.json"
assert_not_contains "$imager" "${target%/config.json}" "the imager does not get the config mount"
assert_not_contains "$imager" "DOCKER_CONFIG" "the imager does not get DOCKER_CONFIG"
