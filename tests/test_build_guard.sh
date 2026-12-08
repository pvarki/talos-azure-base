source "$(dirname "$0")/lib.sh"

# The guard runs before any Docker call, so this needs no Docker.
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT

echo '{"credsStore":"desktop"}' > "$d/config.json"
DOCKER_CONFIG=$d assert_fails "credential helper rejected" scripts/build.sh
assert_contains "$OUTPUT" "auths" "message says plain auths entries are required"
assert_contains "$OUTPUT" "DOCKER_CONFIG" "message names DOCKER_CONFIG"

echo '{"auths":{},"credHelpers":{"gcr.io":"gcloud"}}' > "$d/config.json"
DOCKER_CONFIG=$d assert_fails "per-registry credential helper rejected" scripts/build.sh
assert_contains "$OUTPUT" "auths" "credHelpers message says plain auths entries are required"
