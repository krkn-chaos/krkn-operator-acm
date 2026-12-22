#!/usr/bin/env bash

set -euo pipefail

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=open-community-operators-pr.sh
source "$script_dir/open-community-operators-pr.sh"

# Assertions must fail loudly and behave the same on every bash version:
# bare `[[ ... ]]` failures are silent, and bash 3.2 does not apply errexit
# after a command substitution whose function used `||` internally.
assert_equals() {
  local description=$1 expected=$2 actual=$3
  if [[ "$expected" != "$actual" ]]; then
    echo "$description: expected '$expected', got '$actual'" >&2
    exit 1
  fi
}

assert_equals "1.0.x keeps the bare base channel" \
  "stable-acm" "$(release_channel_for_version stable-acm 1.0.8)"
assert_equals "later minors use a major.minor channel suffix" \
  "stable-acm-1.1" "$(release_channel_for_version stable-acm 1.1.0-rc.2)"

if release_channel_for_version stable-acm bad-version >/dev/null 2>&1; then
  echo "invalid release version was accepted" >&2
  exit 1
fi

config_dir=$(mktemp -d "${TMPDIR:-/tmp}/test-release-config.XXXXXX")
trap 'rm -rf "$config_dir"' EXIT
write_release_config "$config_dir" stable-acm-1.1 ""
if grep -q '^    replaces:' "$config_dir/release-config.yaml"; then
  echo "empty previous bundle must not write replaces" >&2
  exit 1
fi
write_release_config "$config_dir" stable-acm-1.1 krkn-operator-acm.v1.1.0-rc.2
grep -Fxq '    replaces: krkn-operator-acm.v1.1.0-rc.2' "$config_dir/release-config.yaml" || {
  echo "replaces line missing from release config" >&2
  exit 1
}

# A release that opens a new minor channel chains to the head of the highest
# published earlier minor. Assertions must fail loudly and behave the same on
# every bash version: bare `[[ ... ]]` failures are silent, and bash 3.2 does
# not apply errexit after a command substitution whose function used `||`.
assert_previous_minor_head() {
  local description=$1 expected=$2 fixture=$3 package_name=$4 base_channel=$5 version=$6
  assert_equals "$description" "$expected" \
    "$(previous_minor_channel_head "$fixture" "$package_name" "$base_channel" "$version")"
}

minors_fixture="$script_dir/testdata/catalog-template-minors.yaml"
assert_previous_minor_head "new minor channel chains to the previous minor head" \
  "krkn-operator-acm.v1.1.0" "$minors_fixture" krkn-operator-acm stable-acm 1.2.0
assert_previous_minor_head "bare base channel backs the 1.1.0 fallback" \
  "krkn-operator-acm.v1.0.6" "$minors_fixture" krkn-operator-acm stable-acm 1.1.0
assert_previous_minor_head "empty channels are skipped in the fallback" \
  "krkn-operator-acm.v1.1.0" "$minors_fixture" krkn-operator-acm stable-acm 1.3.0
assert_previous_minor_head "major releases fall back to the highest earlier minor" \
  "krkn-operator-acm.v1.1.0" "$minors_fixture" krkn-operator-acm stable-acm 2.0.0
assert_previous_minor_head "nothing exists below the first release line" \
  "" "$minors_fixture" krkn-operator-acm stable-acm 1.0.1
assert_previous_minor_head "package filter scopes the lookup" \
  "other-operator.v9.9.9" "$minors_fixture" other-operator stable-acm 1.2.0
assert_previous_minor_head "package without channels resolves to nothing" \
  "" "$minors_fixture" absent-operator stable-acm 1.2.0

# Invalid versions are rejected.
if previous_minor_channel_head "$minors_fixture" krkn-operator-acm stable-acm not-a-version >/dev/null 2>&1; then
  echo "invalid release version was accepted" >&2
  exit 1
fi

validate_fork "owner/community-operators-prod"
if validate_fork "owner/" >/dev/null 2>&1 || validate_fork "/community-operators-prod" >/dev/null 2>&1; then
  echo "malformed fork coordinates were accepted" >&2
  exit 1
fi

test_dir=$(mktemp -d "${TMPDIR:-/tmp}/test-community-operators.XXXXXX")
trap 'rm -rf "$test_dir" "$config_dir"' EXIT
catalog_template="$test_dir/basic.yaml"
csv_file="$test_dir/bundle.clusterserviceversion.yaml"
cp "$script_dir/testdata/catalog-template-basic.yaml" "$catalog_template"
ensure_catalog_channel "$catalog_template" krkn-operator-acm stable-acm-1.1
channel_entries=$(yq -r '[.entries[] | select(.schema == "olm.channel" and .name == "stable-acm-1.1") | .entries[]] | length' "$catalog_template")
[[ "$channel_entries" == 0 ]] || {
  echo "new release channel was not created empty" >&2
  exit 1
}
printf '%s\n' \
  'spec:' \
  '  icon:' >"$csv_file"
printf '%s\n' '    - base64data: |' >>"$csv_file"
awk 'BEGIN { for (i = 0; i < 2632; i++) printf "        %s\n", "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA" }' >>"$csv_file"
printf '%s\n' '      mediatype: image/png' >>"$csv_file"

update_catalog_icon "$catalog_template" "$csv_file" krkn-operator-acm
mediatype=$(yq -r '.entries[] | select(.schema == "olm.package" and .name == "krkn-operator-acm") | .icon.mediatype' "$catalog_template")
[[ "$mediatype" == image/png ]] || {
  echo "catalog icon was not updated" >&2
  exit 1
}
yq -r '.entries[] | select(.schema == "olm.package" and .name == "krkn-operator-acm") | .icon.base64data' "$catalog_template" >"$test_dir/catalog-icon.txt"
yq -r '.spec.icon[0].base64data' "$csv_file" >"$test_dir/csv-icon.txt"
tr -d '\n' <"$test_dir/catalog-icon.txt" >"$test_dir/catalog-icon-normalized.txt"
tr -d '\n' <"$test_dir/csv-icon.txt" >"$test_dir/csv-icon-normalized.txt"
cmp -s "$test_dir/catalog-icon-normalized.txt" "$test_dir/csv-icon-normalized.txt" || {
  echo "catalog icon payload was not preserved" >&2
  exit 1
}

echo "catalog submission helper tests passed"
