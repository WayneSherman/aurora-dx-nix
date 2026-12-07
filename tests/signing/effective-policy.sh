#!/bin/bash

# Read-only check for a booted image with the project vendor trust configuration.
# --pre-migration permits the known externally provisioned files for comparison.
set -euo pipefail

fail() {
    printf 'Effective image signing policy: %s\n' "$*" >&2
    exit 1
}

[[ $EUID -eq 0 ]] || fail 'Run as root to check rootful configuration'
case "${1-}" in
    '') effective=/usr/share/containers/policy.json; key_dir=/usr/lib/pki/containers; discovery=/usr/share/containers/registries.d ;;
    --pre-migration) effective=/etc/containers/policy.json; key_dir=/etc/pki/containers; discovery=/etc/containers/registries.d ;;
    *) fail 'Usage: effective-policy.sh [--pre-migration]' ;;
esac
(( $# <= 1 )) || fail 'Usage: effective-policy.sh [--pre-migration]'

vendor=/usr/share/containers/policy.json
vendor_key=/usr/lib/pki/containers/aurora-dx-nix.pub
key="$key_dir/aurora-dx-nix.pub"
production=ghcr.io/waynesherman/aurora-dx-nix
test_image=ghcr.io/waynesherman/aurora-dx-nix-test
checksum=82821fabf0ae6b3e21ede45e0bdf5ebd80c60d666c0fb0bb41a5f990efc329ed
# Both references must use the repository-specific registry policy.
bootc status --json | jq -e --arg p "$production" --arg t "$test_image" '
    def project($repo): . == $repo or startswith($repo + ":") or startswith($repo + "@");
    def approved:
        .transport == "registry" and .signature == "containerPolicy"
        and (.image | type == "string" and (project($p) or project($t)));
    (.spec.image | approved) and (.status.booted.image.image | approved)
' >/dev/null || fail 'Booted and configured deployments must use approved project registry images in containerPolicy mode'

repos=("$production" "$test_image")
files=("$vendor" "$vendor_key")

[[ -z "${CONTAINERS_POLICY_JSON:-}" || "$CONTAINERS_POLICY_JSON" == "$effective" ]] ||
    fail "CONTAINERS_POLICY_JSON overrides $effective"
root_home=$(getent passwd root | cut -d: -f6)
[[ $root_home == /* ]] || fail 'Cannot determine root home'
for dir in /etc/containers /usr/etc/containers "$root_home/.config/containers" \
    "${XDG_CONFIG_HOME:-${HOME:-$root_home}/.config}/containers"; do
    path="$dir/policy.json"
    [[ "$path" == "$effective" || ( ! -e "$path" && ! -L "$path" ) ]] || fail "Unexpected policy override $path"
done

jq -es --arg p "$production" --arg t "$test_image" --arg vendor "$vendor_key" --arg active "$key" '
    def required($key): [{type:"sigstoreSigned",keyPath:$key,signedIdentity:{type:"matchRepository"}}];
    def scoped($repo): startswith($repo + ":") or startswith($repo + "@") or startswith($repo + "/");
    length == 2 and
    .[0].default == [{type:"reject"}] and
    .[0].transports.docker[""] == [{type:"insecureAcceptAnything"}] and
    .[0].transports.docker[$p] == required($vendor) and .[0].transports.docker[$t] == required($vendor) and
    (any(.[0].transports.docker | keys[]; scoped($p) or scoped($t)) | not) and
    (.[0] | .transports.docker[$p] = required($active) | .transports.docker[$t] = required($active)) == .[1]
' "$vendor" "$effective" >/dev/null || fail 'Vendor or effective policy differs from the required rules'
printf '%s  %s\n' "$checksum" "$vendor_key" "$checksum" "$key" | sha256sum --check

for repo in "${repos[@]}"; do
    name=${repo##*/}.yaml
    files+=("/usr/share/containers/registries.d/$name")
    if [[ "$key" == "$vendor_key" ]]; then
        for legacy in "/etc/pki/containers/aurora-dx-nix.pub" "/etc/containers/registries.d/$name"; do
            [[ ! -e "$legacy" && ! -L "$legacy" ]] || fail "Unexpected legacy trust file $legacy"
        done
    fi
done
for path in "${files[@]}"; do
    [[ -f "$path" && ! -L "$path" && $(stat -c '%u:%g %a' "$path") == '0:0 644' ]] ||
        fail "Unexpected vendor file metadata at $path"
done
[[ $(getenforce) == Enforcing ]] || fail 'SELinux is not enforcing'
matchpathcon -V "${files[@]}"

# Let containers/image choose and parse its effective drop-ins without contacting a registry.
temp=$(mktemp -d)
trap 'rm -rf -- "$temp"' EXIT
registry=image-signature-validation.invalid
probe="docker://$registry/probe:latest"
printf '[[registry]]\nlocation = "%s"\nblocked = true\n' "$registry" > "$temp/registries.conf"
if CONTAINERS_REGISTRIES_CONF="$temp/registries.conf" skopeo --debug --command-timeout 5s copy \
   --src-no-creds "$probe" "dir:$temp/probe" > "$temp/log" 2>&1; then
    fail 'Blocked-registry check unexpectedly succeeded'
fi
tail -n 1 "$temp/log" | grep -Fq "Error: initializing source $probe: registry $registry is blocked in " ||
    { cat "$temp/log" >&2; fail 'Native policy or discovery validation failed'; }

python3 -I - "$temp/log" "$discovery" "${repos[@]}" <<'PYTHON'
import json
from pathlib import Path
import sys

import yaml

log, active = map(Path, sys.argv[1:3])
repos = sys.argv[3:]
loaded = set()
for line in log.read_text().splitlines():
    _, marker, path = line.partition("Reading registries signature storage configuration from ")
    if marker:
        loaded.add(Path(json.loads(path)))
required = {active / (repo.rsplit("/", 1)[1] + ".yaml"): repo for repo in repos}
for path, repo in required.items():
    vendor = Path("/usr/share/containers/registries.d") / path.name
    expected = {"docker": {repo: {"use-sigstore-attachments": True}}}
    for file in {vendor, path}:
        config = yaml.safe_load(file.read_text())
        if config != expected or config["docker"][repo]["use-sigstore-attachments"] is not True:
            raise SystemExit(f"Unexpected project discovery configuration: {file}")
    if path not in loaded:
        raise SystemExit(f"Native loader did not use {path}")
    print(f"Native loader selected {path}")

prefixes = tuple(repo + suffix for repo in repos for suffix in (":", "@", "/"))
for path in sorted(loaded - required.keys()):
    with path.open(encoding="utf-8") as stream:
        config = next(yaml.safe_load_all(stream), None) or {}
    for scope in config.get("docker", {}) or {}:
        if isinstance(scope, str) and (scope in repos or scope.startswith(prefixes)):
            raise SystemExit(f"Conflicting project discovery scope {scope} in {path}")
PYTHON

printf 'PASS effective policy %s and approved key %s\n' "$effective" "$key"
