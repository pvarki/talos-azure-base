source "$(dirname "$0")/lib.sh"
source scripts/lib.sh

# cache-create stages the whole cache in /tmp, so it gets a directory on disk
# there instead of the tmpfs every other tool container gets. A stub docker
# records each `docker` command line, one per line, and runs nothing.
T=_out/tmp/test_build_tmp
rm -rf "$T"
mkdir -p "$T/bin"
trap 'rm -rf "$T"' EXIT
cat >"$T/bin/docker" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$STUB_LOG"
[[ -z "${STUB_FAIL:-}" ]]
EOF
chmod +x "$T/bin/docker"
export STUB_LOG=$PWD/$T/docker.log
PATH=$PWD/$T/bin:$PATH

image_cache_create "$REPO_ROOT/$T/cache.oci" </dev/null || fail "cache-create failed"
call=$(grep -e 'cache-create' "$STUB_LOG") || fail "cache-create never ran docker"
[[ "$call" =~ -v\ ("$REPO_ROOT"/_out/[^\ :]+):/tmp( |$) ]] ||
  fail "cache-create /tmp is not a directory under _out/: [$call]"
tmp=${BASH_REMATCH[1]}
assert_not_contains "$call" "--tmpfs /tmp" "cache-create /tmp is not a tmpfs"
assert_contains "$call" "-e HOME=/tmp" "cache-create HOME is still /tmp"
[[ ! -e "$tmp" ]] || fail "cache-create left $tmp behind"

: >"$STUB_LOG"
assert_fails "failing cache-create fails" env STUB_FAIL=1 bash -c \
  'source scripts/lib.sh; image_cache_create "$1" </dev/null' _ "$REPO_ROOT/$T/cache.oci"
[[ ! -e "$tmp" ]] || fail "failed cache-create left $tmp behind"

: >"$STUB_LOG"
talosctl_c version --client >/dev/null
assert_contains "$(cat "$STUB_LOG")" "--tmpfs /tmp" "other talosctl calls keep the tmpfs"
