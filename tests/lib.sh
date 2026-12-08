# Assertion helpers for the bash tests. Source this from a test file.

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

assert_eq() {
  local expected=$1 actual=$2 msg=$3
  [[ "$expected" == "$actual" ]] ||
    fail "$msg: expected [$expected], got [$actual]"
}

assert_contains() {
  local haystack=$1 needle=$2 msg=$3
  [[ "$haystack" == *"$needle"* ]] || fail "$msg: missing [$needle]"
}

assert_not_contains() {
  local haystack=$1 needle=$2 msg=$3
  [[ "$haystack" != *"$needle"* ]] || fail "$msg: found [$needle]"
}

# assert_fails MSG CMD... passes when CMD exits non-zero.
# The command's combined output is left in $OUTPUT.
assert_fails() {
  local msg=$1
  shift
  if OUTPUT=$("$@" 2>&1); then
    fail "$msg: command succeeded: $*"
  fi
}
