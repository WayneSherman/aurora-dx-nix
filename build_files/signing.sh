#!/bin/bash

set -euo pipefail

# Install repository-specific trust during the image build.
# Leave Aurora's policy for all other repositories unchanged.
production=ghcr.io/waynesherman/aurora-dx-nix
test_image=ghcr.io/waynesherman/aurora-dx-nix-test
policy=/usr/share/containers/policy.json
registry_dir=/usr/share/containers/registries.d
key_path=/usr/lib/pki/containers/aurora-dx-nix.pub
key_source="$(dirname -- "$0")/cosign.pub"
key_sha256=82821fabf0ae6b3e21ede45e0bdf5ebd80c60d666c0fb0bb41a5f990efc329ed

fail() {
    printf 'Image signing configuration: %s\n' "$*" >&2
    exit 1
}

# Use the approved public key only. A different key requires owner approval.
# Reject an existing conflicting key rather than silently replacing it.
[[ -f "$policy" && ! -L "$policy" ]] || fail "Expected vendor policy at $policy"
[[ -f "$key_source" && -r "$key_source" ]] || fail "Cannot read $key_source"
printf '%s  %s\n' "$key_sha256" "$key_source" | sha256sum --check --status \
    || fail "Public key does not match the approved SHA-256"
if [[ -e "$key_path" || -L "$key_path" ]]; then
    [[ -f "$key_path" && ! -L "$key_path" ]] || fail "Expected a regular public key at $key_path"
    cmp -s -- "$key_source" "$key_path" || fail "Existing public key conflicts at $key_path"
fi

# A higher-precedence policy would hide the vendor policy we install.
# Check root's configuration and the system paths, including OSTree defaults.
root_home=$(getent passwd root | cut -d: -f6)
[[ "$root_home" == /* ]] || fail "Cannot determine the root home directory"
user_configs=("$root_home/.config/containers")
if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
    user_configs+=("$XDG_CONFIG_HOME/containers")
fi
for config_dir in /usr/etc/containers /etc/containers "${user_configs[@]}"; do
    override="$config_dir/policy.json"
    [[ ! -e "$override" && ! -L "$override" ]] || fail "Policy override at $override"
done
[[ -z "${CONTAINERS_POLICY_JSON:-}" || "$CONTAINERS_POLICY_JSON" == "$policy" ]] \
    || fail "CONTAINERS_POLICY_JSON overrides the vendor policy"

# Keep the candidate on the same filesystem so the final rename is atomic.
workdir=$(mktemp -d -- "${policy%/*}/.image-signing.XXXXXXXX")
trap 'rm -rf -- "$workdir"' EXIT
# Skopeo loads the policy and discovery before reporting the blocked registry.
# Require that result so the checks never need registry access.
registry='image-signature-validation.invalid'
image="docker://$registry/probe:latest"
probe_config="$workdir/registries.conf"
printf '[[registry]]\nlocation = "%s"\nblocked = true\n' "$registry" > "$probe_config"
validate_native() {
    local policy_path=$1 output
    shift
    if output=$(CONTAINERS_REGISTRIES_CONF="$probe_config" skopeo --policy "$policy_path" "$@" \
        --command-timeout 5s copy --src-no-creds "$image" "dir:$workdir/probe-output" 2>&1) ||
        [[ "${output##*$'\n'}" != "Error: initializing source $image: registry $registry is blocked in "* ]]; then
        fail "${output:-Skopeo did not reach the blocked registry}"
    fi
    printf '%s\n' "$output"
}

# Check the original first so jq cannot hide malformed or duplicate fields.
mkdir "$workdir/empty"
validate_native "$policy" --registries.d "$workdir/empty" > /dev/null

# Require a valid signature from the approved key for the same repository.
# matchRepository permits different tags and digests within that repository.
rule=$(jq -nc --arg key "$key_path" \
    '[{type: "sigstoreSigned", keyPath: $key, signedIdentity: {type: "matchRepository"}}]')
candidate="$workdir/policy.json"
# Check Aurora's expected policy structure and reject conflicting project rules.
# Add only the two project entries; keep the existing Docker fallback.
jq -e --arg production "$production" --arg test "$test_image" --argjson rule "$rule" '
    def conflicts($repo):
        if .key == $repo then .value != $rule
        else .key | startswith($repo + "/") or startswith($repo + ":") or startswith($repo + "@")
        end;

    if .default != [{"type": "reject"}]
        or (.transports.docker | type) != "object"
        or .transports.docker[""] != [{"type": "insecureAcceptAnything"}]
    then error("Expected Aurora global reject policy and Docker transport fallback")
    elif any(.transports.docker | to_entries[]; conflicts($production) or conflicts($test))
    then error("Conflicting project Docker policy scope")
    else .transports.docker[$production] = $rule | .transports.docker[$test] = $rule
    end
' "$policy" > "$candidate"

# Compare the old and new policies without the two project entries.
# Any unrelated policy change is a build error.
jq -es --arg production "$production" --arg test "$test_image" --argjson rule "$rule" '
    def without_projects: del(.transports.docker[$production], .transports.docker[$test]);
    length == 2
    and .[1].default == [{"type": "reject"}]
    and .[1].transports.docker[$production] == $rule
    and .[1].transports.docker[$test] == $rule
    and (.[0] | without_projects) == (.[1] | without_projects)
' "$policy" "$candidate" > /dev/null || fail "Generated policy changed an inherited rule or lacks a required rule"

# Install discovery before testing so Skopeo can use its normal rootful lookup.
install -d -o root -g root -m 0755 -- "${key_path%/*}" "$registry_dir"
for repo in "$production" "$test_image"; do
    name=${repo##*/}.yaml
    printf 'docker:\n  %s:\n    use-sigstore-attachments: true\n' "$repo" > "$workdir/$name"
    target="$registry_dir/$name"
    if [[ -e "$target" || -L "$target" ]]; then
        [[ ! -L "$target" ]] || fail "Expected a regular discovery file at $target"
        cmp -s "$target" "$workdir/$name" || fail "Existing project discovery file differs: $target"
    fi
    install -o root -g root -m 0644 -- "$workdir/$name" "$target"
done
install -o root -g root -m 0644 -- "$key_source" "$key_path"

validate_native "$candidate" --debug > "$workdir/discovery.log"
# Check only the files selected by Skopeo. The native parser already validated
# their YAML and rejected duplicate scopes.
python3 -I - "$workdir/discovery.log" "$registry_dir" "$production" "$test_image" <<'PYTHON'
import json
from pathlib import Path
import sys

import yaml

log, vendor = map(Path, sys.argv[1:3])
repos = sys.argv[3:]
required = {vendor / (repo.rsplit("/", 1)[1] + ".yaml") for repo in repos}
prefixes = tuple(repo + suffix for repo in repos for suffix in ("/", ":", "@"))

try:
    files = set()
    for line in log.read_text().splitlines():
        _, marker, filename = line.partition("Reading registries signature storage configuration from ")
        if marker:
            files.add(Path(json.loads(filename)))

    missing = required - files
    if missing:
        raise ValueError("Vendor discovery not loaded: " + ", ".join(map(str, sorted(missing))))

    for path in sorted(files - required):
        with path.open(encoding="utf-8") as stream:
            config = next(yaml.safe_load_all(stream), None) or {}
        for scope in config.get("docker", {}) or {}:
            if isinstance(scope, str) and (scope in repos or scope.startswith(prefixes)):
                raise ValueError(f"Conflicting project discovery scope {scope} in {path}")
except (OSError, ValueError, yaml.YAMLError) as error:
    raise SystemExit(f"Image signing configuration: {error}")
PYTHON

chown root:root -- "$candidate"
chmod 0644 -- "$candidate"
mv -fT -- "$candidate" "$policy"
