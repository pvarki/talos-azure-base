#!/usr/bin/env bash
# Build the version of Talos checked out alongside this workflow.
set -euo pipefail

export ARCH=${ARCH:-amd64}
[[ "$ARCH" == amd64 || "$ARCH" == arm64 ]] || exit 1
work="$RUNNER_TEMP/talos"
mkdir -p "$work/out" "$work/base" "$work/input"
git archive HEAD | tar -x -C "$work/base"
echo "TALOS_BASE=$(git rev-parse HEAD)" >> "$GITHUB_ENV"
# CI-only commits can reuse the same Terraform module and version pins.
module=$(git ls-tree HEAD -- modules/talos-single-node versions.json | sha256sum | cut -d' ' -f1)
echo "TALOS_MODULE=$module" >> "$GITHUB_ENV"
input=null
if [[ "$1" == cached ]]; then
  input=/input
  scripts/ci/package.sh "$work"
  # BusyBox is also used by local-path. Review any new overlap.
  jq -e --slurpfile workloads "$work/input/images.json" '
    [.lists[][] | select(. as $ref | $workloads[0] | index($ref))] - ["docker.io/library/busybox:1.38.0"] == []
  ' nix/lock.json >/dev/null
else
  [[ "$1" == plain ]] || exit 1
fi

# The base fetches locked system images. Only give Nix the Docker Hub login.
auth=$(mktemp -d "$RUNNER_TEMP/talos-auth.XXXXXX")
trap 'rm -rf "$auth"' EXIT
jq -e '{auths: (.auths | with_entries(select(.key == "https://index.docker.io/v1/" or .key == "docker.io")))}
  | select(.auths | length > 0)' "${DOCKER_CONFIG:-$HOME/.docker}/config.json" > "$auth/config.json"
# The file is mounted individually for the unprivileged Nix build user.
chmod 644 "$auth/config.json"

# ARC already provides container isolation. Run the pinned imager offline in
# its own container so Nix never needs a nested user namespace or a Docker socket.
mkdir "$work/inputs" "$work/empty"
builder=$(docker run --rm -d --platform linux/amd64 \
  --mount "type=bind,src=$auth/config.json,dst=/etc/nix/talos-azure-base/registry-auth/config.json,readonly" \
  --mount "type=bind,src=$work/base,dst=/base,readonly" \
  --mount "type=bind,src=$work/input,dst=/input,readonly" \
  --mount "type=bind,src=$work/inputs,dst=/inputs" \
  --mount "type=bind,src=$work/out,dst=/out,readonly" \
  nixos/nix:2.31.2@sha256:29fc5fe207f159ceb0143c25c19c774062fee02ce5eda118f3067547b3054894 sleep infinity)
trap 'docker stop -t 1 "$builder" >/dev/null; rm -rf "$auth"' EXIT
time docker exec "$builder" nix --extra-experimental-features 'nix-command flakes' build \
  --impure --max-jobs 8 -o /tmp/ci -L --expr "(builtins.getFlake \"path:/base\").lib.ci \"$ARCH\" $input"
time docker exec "$builder" /tmp/ci prepare

digest=$(jq -er .sources.imager.digest "$work/base/nix/lock.json")
[[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] || exit 1
imager="ghcr.io/siderolabs/imager@$digest"
docker pull --platform linux/amd64 "$imager"
run=(docker run --rm -i --platform linux/amd64 --network=none)
# Compare the two resolved profiles as the base does. Hide boot assets
# so the imager stops immediately after printing the profile.
profile() {
  local name=$1
  shift
  "${run[@]}" --mount "type=bind,src=$work/empty,dst=/usr/install,readonly" "$imager" "$@" > "$work/$name.log" 2>&1 || true
  awk '/^profile ready:$/ { on=1; next } on && /^([A-Za-z]+:| )/ { print; next } on { exit }' \
    "$work/$name.log" | yq -e 'select(.platform == "azure" and .arch == strenv(ARCH)) | del(.input.imageCache, .input.systemExtensions)' > "$work/$name.yaml"
  test -s "$work/$name.yaml"
}
profile imager azure --arch "$ARCH" </dev/null
profile ours - < "$work/inputs/azure.json"
diff -u "$work/imager.yaml" "$work/ours.yaml"
if [[ "$1" == cached ]]; then
  run+=(--mount "type=bind,src=$work/inputs/image-cache.oci,dst=/image-cache.oci,readonly")
fi
time "${run[@]}" \
  --mount "type=bind,src=$work/inputs/extensions,dst=/extensions,readonly" \
  --mount "type=bind,src=$work/out,dst=/out" \
  "$imager" - < "$work/inputs/raw.json"
time docker exec "$builder" /tmp/ci check
