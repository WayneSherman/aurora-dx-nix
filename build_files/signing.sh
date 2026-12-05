#!/bin/bash

set -euo pipefail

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

[[ -f "$policy" && ! -L "$policy" ]] || fail "Expected vendor policy at $policy"
[[ -f "$key_source" && -r "$key_source" ]] || fail "Cannot read $key_source"
printf '%s  %s\n' "$key_sha256" "$key_source" | sha256sum --check --status \
    || fail "Public key does not match the approved SHA-256"
if [[ -e "$key_path" || -L "$key_path" ]]; then
    [[ -f "$key_path" && ! -L "$key_path" ]] || fail "Expected a regular public key at $key_path"
    cmp -s -- "$key_source" "$key_path" || fail "Existing public key conflicts at $key_path"
fi

root_home=$(getent passwd root | cut -d: -f6)
[[ "$root_home" == /* ]] || fail "Cannot determine the root home directory"
config_dirs=(/usr/share/containers /usr/etc/containers /etc/containers "$root_home/.config/containers")
if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
    config_dirs+=("$XDG_CONFIG_HOME/containers")
fi
for config_dir in "${config_dirs[@]:1}"; do
    override="$config_dir/policy.json"
    [[ ! -e "$override" && ! -L "$override" ]] || fail "Policy override at $override"
done
[[ -z "${CONTAINERS_POLICY_JSON:-}" || "$CONTAINERS_POLICY_JSON" == "$policy" ]] \
    || fail "CONTAINERS_POLICY_JSON overrides the vendor policy"

# Keep the candidate on the same filesystem so the final rename is atomic.
workdir=$(mktemp -d -- "${policy%/*}/.image-signing.XXXXXXXX")
trap 'rm -rf -- "$workdir"' EXIT
for repo in "$production" "$test_image"; do
    printf 'docker:\n  %s:\n    use-sigstore-attachments: true\n' "$repo" \
        > "$workdir/${repo##*/}.yaml"
done

# jq accepts duplicate JSON keys. Reject them before rewriting the source.
# Parse discovery as YAML so quoting, aliases, and inline mappings cannot hide scopes.
python3 -I - "$policy" "$workdir" "$production" "$test_image" "${config_dirs[@]}" <<'PYTHON'
import json
from pathlib import Path
import sys

import yaml


def unique_pairs(pairs):
    mapping = dict(pairs)
    if len(mapping) != len(pairs):
        raise ValueError("duplicate mapping key")
    return mapping


def reject_constant(value):
    raise ValueError(f"invalid JSON constant {value}")


class DiscoveryLoader(yaml.SafeLoader):
    def construct_mapping(self, node, deep=False):
        self.flatten_mapping(node)
        return unique_pairs(self.construct_pairs(node, deep=deep))


def read_discovery(path):
    with path.open(encoding="utf-8") as stream:
        document = yaml.load(stream, Loader=DiscoveryLoader)
    if document is None:
        return {}
    if not isinstance(document, dict) or not isinstance(document.get("docker", {}), dict):
        raise ValueError("expected YAML mappings for the document and docker scopes")
    return document



def require_project_discovery(path, repo):
    config = read_discovery(path)
    if config != {"docker": {repo: {"use-sigstore-attachments": True}}} or (
        config["docker"][repo]["use-sigstore-attachments"] is not True
    ):
        raise ValueError(f"expected attachment discovery for {repo}")


policy, workdir = map(Path, sys.argv[1:3])
repos = sys.argv[3:5]
config_dirs = list(dict.fromkeys(map(Path, sys.argv[5:])))
vendor_discovery = config_dirs[0] / "registries.d"

try:
    path = policy
    with path.open(encoding="utf-8") as stream:
        json.load(stream, object_pairs_hook=unique_pairs, parse_constant=reject_constant)

    project_files = {repo.rsplit("/", 1)[1] + ".yaml": repo for repo in repos}
    project_prefixes = tuple(repo + suffix for repo in repos for suffix in ("/", ":", "@"))
    for name, repo in project_files.items():
        path = workdir / name
        require_project_discovery(path, repo)

    for config_dir in config_dirs:
        rootless_dir = config_dir / "registries.rootless.d"
        discovery_dirs = [config_dir / "registries.d", config_dir / "registries.rootful.d", rootless_dir]
        if rootless_dir.is_dir():
            discovery_dirs.extend(
                directory for directory in rootless_dir.iterdir()
                if directory.name.isdecimal() and directory.is_dir()
            )

        for directory in discovery_dirs:
            for path in sorted(directory.glob("*.yaml")):
                if path.name in project_files:
                    if directory != vendor_discovery or path.is_symlink():
                        raise ValueError("discovery file conflicts with the vendor file")
                    require_project_discovery(path, project_files[path.name])
                    continue
                for scope in read_discovery(path).get("docker", {}):
                    if isinstance(scope, str) and (scope in repos or scope.startswith(project_prefixes)):
                        raise ValueError(f"conflicting discovery scope {scope}")
except (OSError, ValueError, yaml.YAMLError) as error:
    raise SystemExit(f"Image signing configuration at {path}: {error}")
PYTHON

rule=$(jq -nc --arg key "$key_path" \
    '[{type: "sigstoreSigned", keyPath: $key, signedIdentity: {type: "matchRepository"}}]')
candidate="$workdir/policy.json"
jq -e --arg production "$production" --arg test "$test_image" --argjson rule "$rule" '
    def conflicts($repo):
        if .key == $repo then .value != $rule
        else .key | startswith($repo + "/") or startswith($repo + ":") or startswith($repo + "@")
        end;

    if .default != [{"type": "reject"}]
        or (.transports.docker | type) != "object"
        or .transports.docker[""] != [{"type": "insecureAcceptAnything"}]
        or (all(.transports.docker[]; type == "array" and length > 0
            and all(.[]; type == "object" and (.type | type) == "string")) | not)
    then error("Expected Aurora global reject policy and Docker transport fallback")
    elif any(.transports.docker | to_entries[]; conflicts($production) or conflicts($test))
    then error("Conflicting project Docker policy scope")
    else .transports.docker[$production] = $rule | .transports.docker[$test] = $rule
    end
' "$policy" > "$candidate"

jq -es --arg production "$production" --arg test "$test_image" --argjson rule "$rule" '
    def without_projects: del(.transports.docker[$production], .transports.docker[$test]);
    length == 2
    and .[1].default == [{"type": "reject"}]
    and .[1].transports.docker[$production] == $rule
    and .[1].transports.docker[$test] == $rule
    and (.[0] | without_projects) == (.[1] | without_projects)
' "$policy" "$candidate" > /dev/null || fail "Generated policy changed an inherited rule or lacks a required rule"

install -d -o root -g root -m 0755 -- "${key_path%/*}" "$registry_dir"
install -o root -g root -m 0644 -- "$key_source" "$key_path"
install -o root -g root -m 0644 -- "$workdir"/*.yaml "$registry_dir/"
chown root:root -- "$candidate"
chmod 0644 -- "$candidate"
restorecon -F "${key_path%/*}" "$key_path" "$registry_dir" \
    "$registry_dir/aurora-dx-nix.yaml" "$registry_dir/aurora-dx-nix-test.yaml" "$candidate"
mv -fT -- "$candidate" "$policy"
