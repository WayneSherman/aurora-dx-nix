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
# Check system and root-specific locations before modifying any files.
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
# Stage the discovery files that tell containers/image where to find signatures.
for repo in "$production" "$test_image"; do
    printf 'docker:\n  %s:\n    use-sigstore-attachments: true\n' "$repo" \
        > "$workdir/${repo##*/}.yaml"
done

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
        or (all(.transports.docker[]; type == "array" and length > 0
            and all(.[]; type == "object" and (.type | type) == "string")) | not)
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

# Validate with the same native parser used by container tools.
# This catches invalid requirement types and discovery settings that JSON/YAML syntax alone cannot detect.
python3 -I - "$policy" "$candidate" "$production" "$test_image" "${user_configs[@]}" <<'PYTHON'
import os
from pathlib import Path
import subprocess
import sys

import yaml

policy, candidate = map(Path, sys.argv[1:3])
workdir = candidate.parent
repos = sys.argv[3:5]
user_dirs = list(dict.fromkeys(map(Path, sys.argv[5:])))
system_dirs = [policy.parent, Path("/usr/etc/containers"), Path("/etc/containers")]
vendor_discovery = policy.parent / "registries.d"
project_files = {repo.rsplit("/", 1)[1] + ".yaml": repo for repo in repos}
staged = {name: workdir / name for name in project_files}
project_prefixes = tuple(repo + suffix for repo in repos for suffix in ("/", ":", "@"))

# Skopeo loads the policy and discovery before checking whether a registry is
# blocked. Require that exact result so validation never needs registry access.
registry = "image-signature-validation.invalid"
image = f"docker://{registry}/probe:latest"
probe_config = workdir / "registries.conf"
probe_config.write_text(f'[[registry]]\nlocation = "{registry}"\nblocked = true\n')
marker = f"Error: initializing source {image}: registry {registry} is blocked in "


# A blocked-registry error confirms the parser reached the expected checkpoint.
# Any other result fails validation, including an unexpected successful copy.
def validate_native(policy_path, directory, profile):
    result = subprocess.run(
        [
            "skopeo", "--policy", str(policy_path), "--registries.d", str(directory),
            "--command-timeout", "5s", "copy", "--src-no-creds", image,
            f"dir:{workdir / 'probe-output'}",
        ],
        env={**os.environ, "CONTAINERS_REGISTRIES_CONF": str(probe_config)},
        capture_output=True, text=True, check=False,
    )
    if not result.returncode or not any(
        line.startswith(marker) for line in result.stderr.splitlines()
    ):
        raise ValueError(f"{profile}: {result.stderr.strip() or 'blocked probe was not reached'}")


def discovery_paths(kind, uid=None, user_dir=None):
    # Within each system layer, the mode-specific and UID-specific directories
    # take precedence over the common directory. A user directory comes last.
    files = {}

    # Files with the same name are replaced by higher-precedence copies.
    def overlay(directory):
        files.update((path.name, path) for path in directory.glob("*.yaml") if not path.is_dir())

    for config_dir in system_dirs:
        overlay(config_dir / "registries.d")
        if config_dir == policy.parent:
            files.update(staged)
        variant = config_dir / f"registries.{kind}.d"
        overlay(variant)
        if uid is not None:
            overlay(variant / uid)
    if user_dir is not None:
        overlay(user_dir / "registries.d")
    return files


# Even valid discovery configuration must not replace project trust settings.
def check_project_paths(files):
    for name, path in files.items():
        if name in staged:
            if path != staged[name]:
                raise ValueError(f"discovery file masks the vendor file: {path}")
            continue
        # The native loader checks schema and duplicates. Read only the scope
        # names here to keep non-project files from overriding project trust.
        with path.open(encoding="utf-8") as stream:
            document = next(yaml.safe_load_all(stream), None) or {}
        for scope in document.get("docker", {}) or {}:
            if isinstance(scope, str) and (scope in repos or scope.startswith(project_prefixes)):
                raise ValueError(f"conflicting discovery scope {scope} in {path}")


try:
    # Check the inherited policy independently before testing the new configuration.
    empty = workdir / "empty"
    empty.mkdir()
    validate_native(policy, empty, "inherited policy")

    # Allow an identical existing vendor file so the script can be run again.
    for name, path in staged.items():
        existing = vendor_discovery / name
        if existing.is_symlink() or (
            existing.exists() and existing.read_bytes() != path.read_bytes()
        ):
            raise ValueError(f"existing project discovery file differs: {existing}")

    # Test each configuration view separately; unrelated users and modes
    # do not share one combined set of discovery files.
    uids = {
        directory.name
        for config_dir in system_dirs
        for directory in (config_dir / "registries.rootless.d").glob("*")
        if directory.name.isdecimal() and directory.is_dir()
    }
    profiles = [
        (f"rootful ({user_dir})", discovery_paths("rootful", user_dir=user_dir))
        for user_dir in user_dirs
    ]
    profiles.append(("rootless", discovery_paths("rootless")))
    profiles.extend((f"rootless UID {uid}", discovery_paths("rootless", uid)) for uid in sorted(uids))
    # Present only the effective files to Skopeo, without changing system configuration.
    for index, (profile, files) in enumerate(profiles):
        effective = workdir / f"discovery-{index}"
        effective.mkdir()
        for name, path in files.items():
            (effective / name).symlink_to(path.absolute())
        validate_native(candidate, effective, profile)
        check_project_paths(files)
except (OSError, ValueError, yaml.YAMLError) as error:
    raise SystemExit(f"Image signing configuration: {error}")
PYTHON

# All configuration checks passed. Install the public key and discovery files
# with root ownership and read-only access for non-root users.
install -d -o root -g root -m 0755 -- "${key_path%/*}" "$registry_dir"
install -o root -g root -m 0644 -- "$key_source" "$key_path"
install -o root -g root -m 0644 -- "$workdir"/*.yaml "$registry_dir/"
chown root:root -- "$candidate"
chmod 0644 -- "$candidate"
restorecon -F "${key_path%/*}" "$key_path" "$registry_dir" \
    "$registry_dir/aurora-dx-nix.yaml" "$registry_dir/aurora-dx-nix-test.yaml" "$candidate"
# Replace the policy atomically, then verify the label at its final path.
mv -fT -- "$candidate" "$policy"
if selinuxenabled; then
    restorecon -F "$policy"
    matchpathcon -V "$policy" || fail "Unexpected SELinux context on $policy"
fi
