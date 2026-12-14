source "$(dirname "$0")/lib.sh"

# nix/lock.sh with every outside tool replaced by a stand-in: the lock it
# writes, that images are downloaded side by side, that an image that fails
# leaves the others recorded, and how extensions are looked up.

root=$PWD
T=$root/_out/tmp/test_lock
rm -rf "$T"
mkdir -p "$T/bin" "$T/lists" "$T/talosctl/bin"
trap 'rm -rf "$T"' EXIT
export T

# stub NAME: a stand-in for NAME on PATH, its body read from stdin.
stub() {
  { printf '#!%s\nset -euo pipefail\n' "$BASH"; cat; } >"$T/bin/$1"
  chmod +x "$T/bin/$1"
}

# The hash of a download is its reference, so an entry shows which download
# it was made from. `store add` notes the store name it was given.
stub nix <<'STUB'
case "$1 $2" in
  "hash path") echo "hash-of-$(<"$3/ref")" ;;
  "store add") echo "$4" >>"$T/store.log" ;;
  "build .#talosctl") echo "$T/talosctl" ;;
  "build .#image-lists") echo "$T/lists" ;;
  "build .#downloads") ;;
  *) echo "unexpected: nix $*" >&2; exit 1 ;;
esac
STUB
# `crane export` of an extensions index gives $T/index/TAG/image-digests.
stub crane <<'STUB'
case $1 in
  digest)
    echo "$2" >>"$T/crane.log"
    echo "sha256:$(printf %s "$2" | sha256sum | cut -d' ' -f1)"
    ;;
  export)
    [[ "$2 $3 $5" == "--platform linux/amd64 -" ]] || { echo "unexpected: crane $*" >&2; exit 1; }
    echo "export $4" >>"$T/crane.log"
    index=$T/index/${4##*:}
    [[ -f $index/image-digests ]] || { echo "MANIFEST_UNKNOWN: $4" >&2; exit 1; }
    tar -C "$index" -c image-digests
    ;;
  *) echo "unexpected: crane $*" >&2; exit 1 ;;
esac
STUB
# Not a work tree, so lock.sh leaves git alone.
stub git <<'STUB'
exit 1
STUB

# The download. A reference with "broken" in it fails while $T/break exists.
# With FAKE_TOGETHER=N it waits until N downloads run at once, and fails if
# that never happens. It notes any download it finds running beside it.
cat >"$T/fetch-image.sh" <<'STUB'
set -euo pipefail
ref=$1 out=$2
echo "$ref" >>"$T/fetch.log"
if [[ -n ${FAKE_HANG:-} ]]; then
  # Like talosctl, which does not stop when asked once.
  trap '' INT TERM
  echo $$ >"$T/hanging/$$"
  sleep 30 &
  echo $! >"$T/hanging/$!"
  wait
fi
if [[ $ref == *broken* && -e $T/break ]]; then
  echo "pull access denied for $ref" >&2
  exit 1
fi
mkdir -p "$T/running"
me=$T/running/$$
touch "$me"
trap 'rm -f "$me"' EXIT
count() { find "$T/running" -type f | wc -l; }
(($(count) < 2)) || touch "$T/overlapped"
if [[ -n ${FAKE_TOGETHER:-} ]]; then
  for ((i = 0; $(count) < FAKE_TOGETHER; i++)); do
    ((i < 200)) || { echo "never ran beside another download" >&2; exit 1; }
    sleep 0.05
  done
  # Long enough for the others to see this one too.
  sleep 0.3
fi
mkdir -p "$out"
echo "$ref" >"$out/ref"
STUB

# The imager's root filesystem, which only --refresh fetches here.
printf 'mkdir -p "$2"\necho "$1" >"$2/ref"\n' >"$T/fetch-rootfs.sh"
# An extension download notes what it fetched.
printf 'echo "$1" >>"$T/extension.log"\nmkdir -p "$2"\necho "$1" >"$2/ref"\n' >"$T/fetch-extension.sh"

pinned=example.com/app/b:2@sha256:$(printf 'b%.0s' {1..64})
echo example.com/sys/c:3 >"$T/lists/system.txt"
echo example.com/addon/d:4 >"$T/lists/addons.txt"

# fresh IMAGE...: a repository whose lock holds one image that is still
# wanted and one that is not, and a spec that asks for IMAGE... as well.
fresh() {
  rm -rf "$T/repo" "$T"/*.log "$T/overlapped" "$T/running" "$T/hanging"
  mkdir -p "$T/repo/nix" "$T/hanging"
  touch "$T/repo/flake.nix" "$T/repo/versions.json"
  jq -n '{
    sources: {imager: {version: "v1", digest: "sha256:i", hash: "hash-i"}},
    lists: {system: [], addons: []},
    images: {
      "example.com/kept:1": {digest: "sha256:kept", hash: "hash-kept", talos: "v1"},
      "example.com/old:1": {digest: "sha256:old", hash: "hash-old", talos: "v1"}
    }
  }' >"$T/repo/nix/lock.json"
  jq -n '{sources: {}, imager: {version: "v1", image: "example.com/imager"}, talos: "v1",
    images: (["example.com/kept:1"] + $ARGS.positional),
    extensions: {index: "example.com/siderolabs/extensions:v1", names: []}}' --args "$@" >"$T/spec.json"
}
# spec JQ_ARGS...: change the spec with a jq program.
spec() {
  jq "$@" "$T/spec.json" >"$T/spec.new"
  mv "$T/spec.new" "$T/spec.json"
}
lock_env=(
  "PATH=$T/bin:$PATH"
  "LOCK_SPEC=$T/spec.json"
  "FETCH_IMAGE=$T/fetch-image.sh"
  "FETCH_ROOTFS=$T/fetch-rootfs.sh"
  "FETCH_EXTENSION=$T/fetch-extension.sh"
)
run_lock() {
  (cd "$T/repo" && env "${lock_env[@]}" bash "$root/nix/lock.sh" "$@")
}
lock_json() { jq -r "$1" "$T/repo/nix/lock.json"; }

# The lock a run writes.
fresh example.com/app/a:1 "$pinned"
run_lock 2>/dev/null || fail "a plain run failed"
assert_eq "example.com/addon/d:4
example.com/app/a:1
$pinned
example.com/kept:1
example.com/sys/c:3" "$(lock_json '.images | keys[]')" "locks what is wanted and drops the rest"
a_digest=sha256:$(printf %s example.com/app/a:1 | sha256sum | cut -d' ' -f1)
assert_eq "$a_digest" "$(lock_json '.images["example.com/app/a:1"].digest')" "a tag gets the registry's digest"
assert_eq "hash-of-example.com/app/a:1@$a_digest" "$(lock_json '.images["example.com/app/a:1"].hash')" \
  "an entry holds the hash of its own download"
assert_eq "v1" "$(lock_json '.images["example.com/app/a:1"].talos')" "an entry names the Talos version"
assert_eq "${pinned##*@}" "$(lock_json ".images[\"$pinned\"].digest")" "a pinned image keeps its digest"
assert_eq "hash-of-$pinned" "$(lock_json ".images[\"$pinned\"].hash")" "a pinned image is downloaded as written"
assert_not_contains "$(<"$T/crane.log")" "$pinned" "the registry is not asked about a pinned image"
assert_eq "hash-kept" "$(lock_json '.images["example.com/kept:1"].hash')" "a locked image is left as it is"
assert_not_contains "$(<"$T/fetch.log")" "example.com/kept" "a locked image is not downloaded again"
assert_eq "example.com/sys/c:3" "$(lock_json '.lists.system[]')" "the system list is recorded"
assert_eq "example.com/addon/d:4" "$(lock_json '.lists.addons[]')" "the add-on list is recorded"
assert_contains "$(<"$T/store.log")" "image-example.com-app-a-1-talos-v1" "the store name is the derivation's"
assert_eq 4 "$(wc -l <"$T/store.log")" "every download is added to the store once"
[[ -z $(find "$T/repo/_out/tmp" -mindepth 1) ]] || fail "staging files are left behind"

# Side by side: each download waits for the other one.
fresh example.com/app/a:1 example.com/app/e:5 example.com/app/f:6 example.com/app/g:7
FAKE_TOGETHER=3 run_lock --jobs 3 2>/dev/null || fail "--jobs 3 did not run three downloads at once"
assert_eq 7 "$(lock_json '.images | length')" "every entry of a parallel run is recorded"
for ref in a:1 e:5 f:6 g:7; do
  assert_contains "$(lock_json ".images[\"example.com/app/$ref\"].hash")" "hash-of-example.com/app/$ref@" \
    "example.com/app/$ref holds the hash of its own download"
done

# --jobs 1: one at a time.
fresh example.com/app/a:1 example.com/app/e:5
run_lock --jobs 1 2>/dev/null || fail "--jobs 1 failed"
[[ ! -e $T/overlapped ]] || fail "--jobs 1 ran two downloads at once"
assert_eq 5 "$(lock_json '.images | length')" "--jobs 1 locks everything"

# One image fails: the run fails and says which, the others are recorded,
# and the next run downloads only what is missing.
fresh example.com/app/a:1 example.com/app/broken:1 example.com/app/e:5
touch "$T/break"
assert_fails "a failed download" run_lock --jobs 2
assert_contains "$OUTPUT" "could not download example.com/app/broken:1" "names the image that failed"
assert_contains "$OUTPUT" "pull access denied" "shows the download's own error"
assert_contains "$OUTPUT" "run this again" "says what to do"
assert_eq "null" "$(lock_json '.images["example.com/app/broken:1"]')" "the failed image is not locked"
for ref in example.com/app/a:1 example.com/app/e:5 example.com/sys/c:3 example.com/addon/d:4; do
  assert_eq "v1" "$(lock_json ".images[\"$ref\"].talos")" "$ref is recorded although another failed"
done
rm "$T/break" "$T/fetch.log"
run_lock --jobs 2 2>/dev/null || fail "the run after a failure failed"
assert_eq 1 "$(wc -l <"$T/fetch.log")" "the next run downloads only the image that failed"
assert_eq "v1" "$(lock_json '.images["example.com/app/broken:1"].talos')" "the next run locks it"
assert_eq "null" "$(lock_json '.images["example.com/old:1"]')" "and drops what is no longer wanted"

# --refresh downloads everything again and asks the registry about every tag.
rm "$T/fetch.log" "$T/crane.log"
run_lock --refresh 2>/dev/null || fail "--refresh failed"
assert_eq 6 "$(wc -l <"$T/fetch.log")" "--refresh downloads every image"
assert_contains "$(<"$T/crane.log")" "example.com/kept:1" "--refresh looks a locked tag up again"

# Stopped half way (Ctrl-C, or a kill as here): no download is left running,
# even one that ignores being asked, and no staging files are left.
fresh example.com/app/a:1 example.com/app/e:5
# exec, so that $! is lock.sh itself.
(cd "$T/repo" && FAKE_HANG=1 exec env "${lock_env[@]}" bash "$root/nix/lock.sh" --jobs 3) 2>/dev/null &
lock_pid=$!
for ((i = 0; $(find "$T/hanging" -type f | wc -l) < 6; i++)); do
  ((i < 200)) || fail "the downloads never started"
  sleep 0.05
done
kill -TERM "$lock_pid"
wait "$lock_pid" && fail "a stopped run reports success"
for pid in "$T"/hanging/*; do
  p=${pid##*/}
  if kill -0 "$p" 2>/dev/null && ! grep -q '^State:[[:space:]]*Z' "/proc/$p/status" 2>/dev/null; then
    fail "download process $p outlives the run"
  fi
done
[[ -z $(find "$T/repo/_out/tmp" -mindepth 1) ]] || fail "a stopped run leaves staging files behind"

# Extensions: each is looked up in the index of the extension builds for the
# Talos version, and recorded with that version. The index of v1 has a name
# that starts like the one asked for, which must not match.
ext=siderolabs/util-linux-tools
u1=sha256:$(printf '1%.0s' {1..64})
u2=sha256:$(printf '2%.0s' {1..64})
mkdir -p "$T/index/v1" "$T/index/v2"
printf '%s\n' "example.com/siderolabs/util-linux-tools-next:9@sha256:$(printf '9%.0s' {1..64})" \
  "example.com/siderolabs/util-linux-tools:2.42.2@$u1" >"$T/index/v1/image-digests"
echo "example.com/siderolabs/util-linux-tools:2.43.0@$u2" >"$T/index/v2/image-digests"
ext_json() { lock_json ".extensions[\"$ext\"]$1"; }

fresh
spec --arg e "$ext" '.extensions.names = [$e]'
run_lock 2>/dev/null || fail "a run with an extension failed"
assert_eq "example.com/siderolabs/util-linux-tools:2.42.2" "$(ext_json .image)" \
  "an extension is found in the index of the Talos version"
assert_eq "$u1" "$(ext_json .digest)" "an extension is pinned to the digest in the index"
assert_eq "hash-of-example.com/siderolabs/util-linux-tools:2.42.2@$u1" "$(ext_json .hash)" \
  "an extension entry holds the hash of its own download"
assert_eq "v1" "$(ext_json .talos)" "an extension entry names the Talos version"
assert_contains "$(<"$T/store.log")" "extension-example.com-siderolabs-util-linux-tools-2.42.2" \
  "the extension's store name is the derivation's"

rm "$T/extension.log" "$T/crane.log"
run_lock 2>/dev/null || fail "the second run with an extension failed"
[[ ! -e $T/extension.log && ! -e $T/crane.log ]] || fail "a locked extension is looked up again"
assert_eq "$u1" "$(ext_json .digest)" "a locked extension is kept"

run_lock --refresh 2>/dev/null || fail "--refresh with an extension failed"
assert_eq 1 "$(wc -l <"$T/extension.log")" "--refresh downloads an extension again"

spec '.talos = "v2" | .extensions.index = "example.com/siderolabs/extensions:v2"'
run_lock 2>/dev/null || fail "a run for a new Talos version failed"
assert_eq "example.com/siderolabs/util-linux-tools:2.43.0" "$(ext_json .image)" \
  "a new Talos version looks an extension up again"
assert_eq "$u2" "$(ext_json .digest)" "and pins its new digest"
assert_eq "v2" "$(ext_json .talos)" "and records the new Talos version"

# siderolabs/util-linux is only the start of a name in the index.
spec '.extensions.names = ["siderolabs/util-linux"]'
assert_fails "an unknown extension" run_lock
assert_contains "$OUTPUT" "no extension siderolabs/util-linux for Talos v2" "names the extension and the Talos version"

# A Talos version with no index of extension builds (no such tag).
spec --arg e "$ext" '.talos = "v3" | .extensions.index = "example.com/siderolabs/extensions:v3" | .extensions.names = [$e]'
assert_fails "an index that cannot be read" run_lock
assert_contains "$OUTPUT" "could not read image-digests from example.com/siderolabs/extensions:v3" \
  "names the index it could not read"
assert_contains "$OUTPUT" "MANIFEST_UNKNOWN" "shows the registry's own error"
assert_eq "v2" "$(ext_json .talos)" "the extension's entry is left as it was"
spec '.talos = "v2" | .extensions.index = "example.com/siderolabs/extensions:v2"'

spec '.extensions.names = []'
run_lock 2>/dev/null || fail "a run without extensions failed"
assert_eq "{}" "$(lock_json '.extensions')" "an extension no longer listed is dropped"

# Arguments.
for args in "--jobs 0" "--jobs x" "--jobs" "--bogus" "--jobs 2 extra"; do
  # shellcheck disable=SC2086
  assert_fails "[$args] is rejected" run_lock $args
  assert_contains "$OUTPUT" "usage:" "[$args] prints the usage"
done
