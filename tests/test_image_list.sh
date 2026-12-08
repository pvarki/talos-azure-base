source "$(dirname "$0")/lib.sh"
B=tests/fixtures/k8s-bundle.txt
# A fixture list, so the owner can replace the example entry in images.yaml.
out=$(scripts/image-list.sh --k8s-bundle-file $B --images tests/fixtures/images-build.yaml)

assert_contains "$out" "docker.io/library/nginx:1.29-alpine" "user image included"
assert_contains "$out" "registry.k8s.io/kube-apiserver:v1.37.1" "system image included"
assert_not_contains "$out" "flannel" "flannel dropped"
assert_not_contains "$out" "kube-proxy" "kube-proxy dropped"
assert_eq "$(sort -u <<<"$out")" "$out" "sorted and unique"

# every image in the add-on manifests is in the list (the drift check)
for img in $(grep -hE '^\s*-?\s*image:' modules/talos-single-node/manifests/*.yaml \
             | sed -E 's/.*image:\s*"?([^"]+)"?\s*$/\1/' | sort -u); do
  assert_contains "$out" "$img" "add-on image $img is in the list"
done

# the real images.yaml validates, whatever it lists
scripts/image-list.sh --k8s-bundle-file $B >/dev/null || fail "images.yaml does not validate"

# tolerant input: comments, blank lines, quotes, duplicates, empty list
out2=$(scripts/image-list.sh --k8s-bundle-file $B --images tests/fixtures/images-messy.yaml)
assert_eq "1" "$(grep -c 'nginx:1.29-alpine' <<<"$out2")" "duplicates collapse, quotes stripped"
scripts/image-list.sh --k8s-bundle-file $B --images tests/fixtures/images-empty.yaml >/dev/null \
  || fail "an empty list is valid"

# review focus 1
assert_fails "no registry" scripts/image-list.sh --k8s-bundle-file $B --images tests/fixtures/images-noregistry.yaml
assert_contains "$OUTPUT" "nginx:1.29" "error names the entry"
assert_fails "no tag" scripts/image-list.sh --k8s-bundle-file $B --images tests/fixtures/images-notag.yaml
assert_contains "$OUTPUT" "docker.io/library/nginx" "error names the entry"
assert_fails "missing file" scripts/image-list.sh --k8s-bundle-file $B --images tests/fixtures/nope.yaml
