source "$(dirname "$0")/lib.sh"

# scripts/vm-azure.sh: the answers Talos needs from the two Azure servers.

T=_out/tmp/test_vm_azure
rm -rf "$T"
mkdir -p "$T"
trap 'rm -rf "$T"' EXIT

# ask METHOD TARGET: the whole answer to one request, without carriage returns.
ask() {
  printf '%s %s HTTP/1.1\r\nHost: example\r\nMetadata: true\r\n\r\n' "$1" "$2" |
    bash scripts/vm-azure.sh "$T/log" | tr -d '\r'
}

out=$(ask GET '/machine/?comp=goalstate')
assert_contains "$out" "HTTP/1.1 200 OK" "the wire server answers"
assert_contains "$out" "Content-Length: 0" "with an empty goal state, which ends Talos's wait"
assert_eq "" "$(tail -n +6 <<<"$out")" "and no body"

out=$(ask GET '/metadata/instance/compute?api-version=2021-12-13&format=json')
assert_contains "$out" "HTTP/1.1 200 OK" "compute metadata answers"
body=$(tail -n 1 <<<"$out")
jq -e '.resourceId | test("/subscriptions/.+/resourceGroups/.+/providers/.+")' <<<"$body" >/dev/null ||
  fail "resourceId is not in the form Talos parses: [$body]"
assert_eq '["resourceId"]' "$(jq -c keys <<<"$body")" "nothing that sets a hostname or marks a spot instance"
assert_contains "$out" "Content-Length: ${#body}" "the length is the body's"

out=$(ask GET '/metadata/instance/network/interface?api-version=2021-12-13&format=json')
assert_eq "[]" "$(tail -n 1 <<<"$out")" "no interfaces: no external addresses"

out=$(ask GET '/metadata/loadbalancer?api-version=2021-12-13&format=json')
assert_contains "$out" "HTTP/1.1 404 Not Found" "no load balancer"
assert_contains "$(ask POST '/machine/?comp=health')" "HTTP/1.1 404" "nothing else is answered"

assert_eq 5 "$(wc -l <"$T/log")" "every request is noted"
assert_contains "$(<"$T/log")" "GET /machine/?comp=goalstate -> 200" "with its answer"

# A connection that sends nothing gets nothing, and the script ends.
assert_eq "" "$(bash scripts/vm-azure.sh "$T/log" </dev/null)" "no request, no answer"
