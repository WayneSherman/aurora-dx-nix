#!/bin/bash

# Exercise the build-time trust setup with small, controlled configurations.
# These tests do not replace bootc deployment or signature verification tests.
# Run as root on an Aurora-DX test VM, for example through the VM's root SSH alias.
# The private mount namespace keeps test policy and discovery files off the host.
set -euo pipefail

if (( EUID != 0 )); then
    printf 'Run this test as root on the Aurora-DX test VM.\n' >&2
    exit 1
fi
source_dir=$(cd -- "$(dirname -- "$0")/../.." && pwd)
exec unshare --mount --propagation private bash -s -- "$source_dir" <<'TEST'
set -euo pipefail

source_dir=$1
# Bind temporary directories over the real configuration paths inside this
# namespace. The test can use the production script without altering host trust.
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
mkdir "$fixture"/{vendor,defaults,admin,pki,ctx,xdg,root-home}
root_home=$(getent passwd root | cut -d: -f6)
[[ "$root_home" == /* && "$root_home" != / ]]
mount --bind "$fixture/root-home" "$root_home"
cp "$source_dir/build_files/signing.sh" "$source_dir/cosign.pub" "$fixture/ctx/"
mount --bind "$fixture/vendor" /usr/share/containers
mount --bind "$fixture/defaults" /usr/etc/containers
mount --bind "$fixture/admin" /etc/containers
mount --bind "$fixture/pki" /usr/lib/pki/containers
export HOME="$root_home" XDG_CONFIG_HOME="$fixture/xdg"
unset CONTAINERS_POLICY_JSON

policy=/usr/share/containers/policy.json
registry_dir=/usr/share/containers/registries.d
admin_registries=/etc/containers/registries.d
production=ghcr.io/waynesherman/aurora-dx-nix
test_image=ghcr.io/waynesherman/aurora-dx-nix-test
key=/usr/lib/pki/containers/aurora-dx-nix.pub

# Use a minimal valid Aurora-style policy with one unrelated repository.
# This makes accidental changes to inherited rules easy to detect.
cat > "$fixture/inherited.json" <<'JSON'
{
  "default": [{"type": "reject"}],
  "transports": {
    "docker": {
      "": [{"type": "insecureAcceptAnything"}],
      "unrelated.example": [{"type": "reject"}]
    }
  }
}
JSON
mkdir -p "$registry_dir" "$admin_registries"
cp "$fixture/inherited.json" "$policy"

run_setup() {
    bash "$fixture/ctx/signing.sh"
}

# Negative tests must fail for the expected reason, not an unrelated error.
# Prove the inherited policy remains unchanged, even if discovery was installed
# for the native probe in this disposable build fixture.
expect_rejection() {
    local description=$1 diagnostic=$2 identity digest
    identity=$(stat -c '%d:%i' "$policy")
    digest=$(sha256sum "$policy")
    if run_setup > "$fixture/result" 2>&1; then
        printf 'FAIL accepted %s\n' "$description" >&2
        exit 1
    fi
    if ! grep -Fq -- "$diagnostic" "$fixture/result"; then
        cat "$fixture/result" >&2
        exit 1
    fi
    test "$(stat -c '%d:%i' "$policy")" = "$identity"
    test "$(sha256sum "$policy")" = "$digest"
    printf 'PASS rejected %s before policy replacement\n' "$description"
}

# Protect the approved key, the inherited defaults, and the policy's precedence.
printf 'unapproved public key\n' > "$fixture/ctx/cosign.pub"
expect_rejection 'source key checksum mismatch' 'Public key does not match'
cp "$source_dir/cosign.pub" "$fixture/ctx/cosign.pub"
printf 'different installed public key\n' > "$key"
expect_rejection 'conflicting installed public key' 'Existing public key conflicts'
grep -Fxq 'different installed public key' "$key"
unlink "$key"

jq '.default = [{type: "insecureAcceptAnything"}]' "$fixture/inherited.json" > "$policy"
expect_rejection 'permissive global default' 'Expected Aurora global reject policy'
jq 'del(.transports.docker[""])' "$fixture/inherited.json" > "$policy"
expect_rejection 'missing Docker fallback' 'Expected Aurora global reject policy'
for scope in "$production" "$test_image:test" "$production@sha256:$(printf '%064d' 0)"; do
    jq --arg scope "$scope" '.transports.docker[$scope] = [{type: "insecureAcceptAnything"}]' \
        "$fixture/inherited.json" > "$policy"
    expect_rejection "weakened project rule for $scope" 'Conflicting project Docker policy scope'
done
cp "$fixture/inherited.json" "$policy"

for dir in /etc/containers /usr/etc/containers "$root_home/.config/containers" "$XDG_CONFIG_HOME/containers"; do
    mkdir -p "$dir"
    cp "$fixture/inherited.json" "$dir/policy.json"
    expect_rejection "higher-precedence policy at $dir" 'Policy override'
    unlink "$dir/policy.json"
done
CONTAINERS_POLICY_JSON="$fixture/inherited.json" \
    expect_rejection 'policy override from the environment' 'CONTAINERS_POLICY_JSON overrides'

# Reject invalid policy requirements and ambiguous duplicate JSON fields.
jq '.transports.docker["unrelated.example"] = [{"type": "unsupportedType"}]' \
    "$fixture/inherited.json" > "$policy"
expect_rejection 'unsupported inherited requirement' 'Unknown policy requirement type'
jq '.transports.docker["unrelated.example"] = [{"type": "signedBy", "keyType": "invalid"}]' \
    "$fixture/inherited.json" > "$policy"
expect_rejection 'malformed known requirement' 'loading trust policy'
printf '{"default":[{"type":"reject"}],"default":[{"type":"reject"}],"transports":{"docker":{"":[{"type":"insecureAcceptAnything"}]}}}\n' \
    > "$policy"
expect_rejection 'duplicate JSON fields' 'loading trust policy'
cp "$fixture/inherited.json" "$policy"

# Reject discovery files that are valid YAML but invalid for containers/image.
printf 'docker: {unrelated.example: invalid}\n' > "$admin_registries/malformed.yaml"
expect_rejection 'scalar discovery scope value' 'cannot unmarshal'
printf 'docker: {unrelated.example: {use-sigstore-attachments: [true]}}\n' \
    > "$admin_registries/malformed.yaml"
expect_rejection 'malformed discovery setting' 'cannot unmarshal'
unlink "$admin_registries/malformed.yaml"

# Different effective files must not declare the same repository scope.
printf 'docker: {duplicate.example: {use-sigstore-attachments: true}}\n' > "$registry_dir/vendor.yaml"
cp "$registry_dir/vendor.yaml" "$admin_registries/administrator.yaml"
expect_rejection 'duplicate unrelated scope across different filenames' 'namespace "duplicate.example" defined both'
unlink "$admin_registries/administrator.yaml"
unlink "$registry_dir/vendor.yaml"

# Protect project discovery from more-specific scopes and filename overrides.
printf 'docker: {"%s:test": {use-sigstore-attachments: false}}\n' "$test_image" \
    > "$admin_registries/project-tag.yaml"
expect_rejection 'more-specific project discovery scope' 'Conflicting project discovery scope'
unlink "$admin_registries/project-tag.yaml"
printf 'docker: {}\n' > "$admin_registries/aurora-dx-nix.yaml"
expect_rejection 'override of a project discovery filename' 'Vendor discovery not loaded'
unlink "$admin_registries/aurora-dx-nix.yaml"

# Higher-precedence files of the same name replace lower-precedence files.
printf 'docker: {shadowed.example: invalid}\n' > "$registry_dir/override.yaml"
printf 'docker: {shadowed.example: {use-sigstore-attachments: true}}\n' \
    > "$admin_registries/override.yaml"
# Check that the policy was replaced and only the intended rules were added.
policy_identity=$(stat -c '%d:%i' "$policy")
run_setup
test "$(stat -c '%d:%i' "$policy")" != "$policy_identity"
jq -es --arg p "$production" --arg t "$test_image" --arg k "$key" '
    [{type: "sigstoreSigned", keyPath: $k, signedIdentity: {type: "matchRepository"}}] as $rule
    | .[1].transports.docker[$p] == $rule
    and .[1].transports.docker[$t] == $rule
    and (.[1] | del(.transports.docker[$p], .transports.docker[$t])) == .[0]
' "$fixture/inherited.json" "$policy" >/dev/null
test "$(stat -c '%u:%g %a' "$policy")" = '0:0 644'
printf 'PASS accepted a legitimate same-name rootful override\n'
# Run again to ensure the installed policy remains unchanged.
cp "$policy" "$fixture/expected.json"
run_setup
cmp "$policy" "$fixture/expected.json"
printf 'PASS semantic preservation and repeatable installation\n'
TEST
