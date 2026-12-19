#!/bin/bash

# Install local OS image signature verification configuration or remove redundant local files.
set -euo pipefail
umask 077

fail() { printf 'OS image signature verification: %s\n' "$*" >&2; exit 1; }

public=ghcr.io/waynesherman/aurora-dx-nix
private=ghcr.io/waynesherman/aurora-dx-nix-test
vendor=/usr/share/containers/policy.json
policy=/etc/containers/policy.json
backup=$policy.before-project-image-trust
key=/etc/pki/containers/aurora-dx-nix.pub
discovery=/etc/containers/registries.d
checksum=82821fabf0ae6b3e21ede45e0bdf5ebd80c60d666c0fb0bb41a5f990efc329ed

# Advisory only: inspect known project-specific local overrides without sudo,
# writes, or environment-dependent configuration changes.
check_legacy_image_trust() {
    local config_root=$1 path status
    local local_policy="$config_root/${policy#/etc/}"
    local local_key="$config_root/${key#/etc/}"
    local local_discovery="$config_root/${discovery#/etc/}"
    local legacy=false uncertain=false

    for path in "$config_root" "${local_policy%/*}" "$local_discovery" \
        "${local_key%/*/*}" "${local_key%/*}"; do
        if [[ -e $path || -L $path ]] && [[ ! -d $path || ! -x $path ]]; then
            uncertain=true
        fi
    done
    for path in "$local_key" "$local_discovery/${public##*/}.yaml" "$local_discovery/${private##*/}.yaml"; do
        if [[ -e $path || -L $path ]]; then
            legacy=true
        fi
    done
    if [[ -e $local_policy || -L $local_policy ]]; then
        if [[ -f $local_policy && ! -L $local_policy && -r $local_policy ]]; then
            if grep -Fq -e "$public" -e "$private" -e "$key" -- "$local_policy"; then
                legacy=true
            else
                status=$?
                [[ $status == 1 ]] || uncertain=true
            fi
        else
            uncertain=true
        fi
    fi

    if $legacy; then
        printf 'NOTICE: Potential legacy project OS image trust configuration detected.\n' >&2
    fi
    if $uncertain; then
        printf 'NOTICE: The local OS image trust configuration could not be fully inspected.\n' >&2
        return 2
    fi
    if $legacy; then
        return 1
    fi
    return 0
}

if [[ $# -eq 1 && $1 == --check ]]; then
    check_legacy_image_trust /etc
    exit 0
fi
[[ $EUID -eq 0 && $# -eq 1 ]] ||
    fail 'Usage: --check, or run as root with PUBLIC_KEY or --migrate'

# Both privileged modes use the standard rootful search paths.
root_home=$(getent passwd root | cut -d: -f6)
[[ $root_home == /* && ${HOME:-} == "$root_home" && -z ${XDG_CONFIG_HOME:-} &&
   -z ${CONTAINERS_POLICY_JSON:-} && -z ${CONTAINERS_POLICY:-} &&
   -z ${CONTAINERS_REGISTRIES_CONF:-} && -z ${CONTAINERS_REGISTRIES_CONF_DIR:-} ]] ||
    fail 'Inspect nonstandard root container settings manually'
for path in "$root_home/.config/containers/"{policy.json,registries.d}; do
    [[ ! -e $path && ! -L $path ]] || fail "Review the override at $path first"
done

# /usr/etc contains OSTree factory defaults, not active administrator overrides.
# The project image must not ship a competing factory policy during cleanup.
if [[ $1 == --migrate ]]; then
    [[ ! -e /usr/etc/containers/policy.json && ! -L /usr/etc/containers/policy.json ]] ||
        fail "Review the factory policy at /usr/etc/containers/policy.json first"
fi

for tool in bootc skopeo jq python3; do
    command -v "$tool" >/dev/null || fail "Required utility missing: $tool"
done
python3 -I -c 'import yaml' || fail 'Python PyYAML is required'

# Protect the integrity of existing local configuration and its parent directories.
check_local_metadata() {
    local path=$1 kind=$2 owner mode links
    [[ ! -L $path ]] || fail "Unexpected symbolic link at $path"
    [[ -e $path ]] || return 0
    if [[ $kind == directory ]]; then
        [[ -d $path ]] || fail "Unexpected directory at $path"
    else
        [[ -f $path ]] || fail "Unexpected file type at $path"
    fi
    read -r owner mode links < <(stat -c '%u %a %h' -- "$path")
    [[ $owner == 0 ]] && (( (8#$mode & 0022) == 0 )) ||
        fail "Unsafe ownership or write permissions at $path"
    [[ $kind == directory || $links == 1 ]] ||
        fail "Unexpected hard links at $path"
}

check_local_directories() {
    local path
    for path in /etc /etc/containers /etc/pki "$discovery" "${key%/*}"; do
        check_local_metadata "$path" directory
    done
}

# Compare the actual YAML data, including the boolean type, not its formatting.
check_project_discovery_file() {
    python3 -I - "$1" "$2" <<'PYTHON'
from pathlib import Path
import sys
import yaml

path, repo = Path(sys.argv[1]), sys.argv[2]
config = yaml.safe_load(path.read_text())
expected = {"docker": {repo: {"use-sigstore-attachments": True}}}
if config != expected or config["docker"][repo]["use-sigstore-attachments"] is not True:
    raise SystemExit(f"Unexpected project discovery configuration: {path}")
PYTHON
}

# Validate both references and capture the relevant state for the final comparison.
deployment_state() {
    bootc status --json | jq -ceS --arg p "$public" --arg t "$private" '
        def project($repo): . == $repo or startswith($repo + ":") or startswith($repo + "@");
        def approved:
            .transport == "registry" and .signature == "containerPolicy"
            and (.image | type == "string" and (project($p) or project($t)));
        select((.spec.image | approved)
            and (.status.booted.image.image | approved)
            and .status.staged == null and .status.rollbackQueued == false
            and (.status.booted.image.imageDigest | test("^sha256:[0-9a-f]{64}$")))
        | {configured: .spec.image, booted: .status.booted.image.image,
           digest: .status.booted.image.imageDigest}
    '
}

# Use the native policy and registry discovery loader without registry access.
probe_registry=image-signature-validation.invalid
probe="docker://$probe_registry/probe:latest"
validate() {
    local selected=$1; shift
    local -a options=()
    [[ -z $selected ]] || options=(--policy "$selected")
    if "$@" skopeo --registries-conf "$work/registries.conf" "${options[@]}" --debug \
        --command-timeout 5s copy --src-no-creds "$probe" "dir:$work/probe" > "$work/probe.log" 2>&1; then
        fail 'Blocked-registry probe unexpectedly succeeded'
    fi
    # Require a terminal error for this exact probe and temporary configuration.
    # Older loaders report a path; newer ones report an ordered list of paths.
    if ! python3 -I - "$work/probe.log" "$probe" "$probe_registry" "$work/registries.conf" <<'PYTHON'
import json
from pathlib import Path
import re
import sys

log, probe, registry, config = sys.argv[1:]
lines = Path(log).read_text().splitlines()
last = lines[-1].strip() if lines else ""
if last.startswith("Error: "):
    message = last.removeprefix("Error: ")
elif match := re.fullmatch(r"FATA\[\d+\]\s+(.*)", last):
    message = match.group(1)
elif match := re.fullmatch(r'time="[^"]+" level=fatal msg=("(?:\\.|[^"\\])*")', last):
    message = json.loads(match.group(1))
else:
    sys.exit(1)

prefix = f"initializing source {probe}: registry {registry} is blocked in "
if not message.startswith(prefix):
    sys.exit(1)
locations = message.removeprefix(prefix)
if locations.startswith("one of ["):
    # The explicit registries.conf must be the first entry, not just a substring.
    match = re.fullmatch(r'one of \[("(?:\\.|[^"\\])*")(?: "(?:\\.|[^"\\])*")*\]', locations)
    valid = bool(match and json.loads(match.group(1)) == config)
else:
    valid = locations == config or locations.startswith(config + " or /")
sys.exit(0 if valid else 1)
PYTHON
    then
        cat "$work/probe.log" >&2
        fail 'Native policy or registry discovery validation failed'
    fi
}

# Skopeo selects and validates the effective files. Check only project scopes.
check_discovery() {
    python3 -I - "$work/probe.log" "$discovery" "$1" "$public" "$private" <<'PYTHON'
import json
from pathlib import Path
import re
import sys

import yaml

log, discovery = map(Path, sys.argv[1:3])
phase, *repos = sys.argv[3:]
expected = {discovery / (repo.rsplit("/", 1)[1] + ".yaml") for repo in repos}
prefixes = tuple(repo + suffix for repo in repos for suffix in (":", "@", "/"))
loaded = set()
directories = set()
for line in log.read_text().splitlines():
    # Decode Logrus's non-terminal text formatter before parsing Go %q paths.
    match = re.search(r'\blevel=debug msg=("(?:\\.|[^"\\])*")', line)
    if match:
        line = json.loads(match.group(1))
    _, marker, filename = line.partition("Reading registries signature storage configuration from ")
    if marker:
        loaded.add(Path(json.loads(filename.strip())))
    _, marker, dirname = line.partition("Using registries.d directory ")
    if marker:
        dirname = dirname.strip()
        directories.add(Path(json.loads(dirname) if dirname.startswith('"') else dirname))

# Older containers/image versions report one selected directory, not each file.
# Only .yaml files are read in that layout. The successful native blocked probe
# has already parsed the configuration and rejected duplicate scopes.
if not loaded:
    if len(directories) != 1:
        raise SystemExit("Cannot identify native registry signature discovery configuration")
    directory = directories.pop()
    if directory not in (Path("/etc/containers/registries.d"), Path("/usr/share/containers/registries.d")):
        raise SystemExit(f"Unexpected native registry discovery directory: {directory}")
    if not directory.is_dir():
        raise SystemExit(f"Missing native registry discovery directory: {directory}")
    loaded = set(directory.glob("*.yaml"))

missing = expected - loaded
if phase == "prepared" and missing:
    raise SystemExit("Native discovery did not select: " + ", ".join(map(str, sorted(missing))))
for path in sorted(loaded - expected):
    with path.open(encoding="utf-8") as stream:
        config = next(yaml.safe_load_all(stream), None) or {}
    for scope in config.get("docker", {}) or {}:
        if isinstance(scope, str) and (scope in repos or scope.startswith(prefixes)):
            raise SystemExit(f"Conflicting project discovery scope {scope} in {path}")
PYTHON
}

# Migration is deliberately limited to the known, redundant project overrides.
migration_cleanup() {
    local rc=$? path i failed=0
    trap - EXIT HUP INT TERM
    set +e
    if (( ! migration_committed && ${#migration_removed[@]} )); then
        for ((i=${#migration_removed[@]}-1; i>=0; i--)); do
            path=${migration_removed[i]}
            if [[ -e $path || -L $path ]]; then
                [[ ! -L $path && -f $path ]] && cmp -s -- "$migration_backup$path" "$path" || failed=1
            else
                cp -a -- "$migration_backup$path" "$path" && cmp -s -- "$migration_backup$path" "$path" || failed=1
            fi
        done
        if (( failed )); then
            printf 'ERROR: automatic restoration incomplete; use the backup at %s\n' "$migration_backup" >&2
            rc=1
        else
            printf 'Removal of redundant verification files failed; originals restored from %s\n' "$migration_backup" >&2
        fi
    fi
    rm -rf -- "$work"
    exit "$rc"
}

migrate() {
    local vendor_key=/usr/lib/pki/containers/aurora-dx-nix.pub
    local vendor_discovery=/usr/share/containers/registries.d
    local path repo name booted_digest initial_state final_state
    local -a vendor_files=("$vendor" "$vendor_key") legacy_files=("$policy" "$key")
    migration_paths=()
    migration_removed=()
    migration_backup=''
    migration_committed=0

    initial_state=$(deployment_state) ||
        fail 'Boot and configure approved project registry images in containerPolicy mode with no pending deployment changes first'
    booted_digest=$(jq -er '.digest' <<< "$initial_state")
    check_local_directories
    for repo in "$public" "$private"; do
        name=${repo##*/}.yaml
        vendor_files+=("$vendor_discovery/$name")
        legacy_files+=("$discovery/$name")
    done
    for path in "${vendor_files[@]}"; do
        [[ -f $path && ! -L $path && $(stat -c '%u:%g %a' "$path") == '0:0 644' ]] ||
            fail "Missing or unexpected vendor trust file: $path"
    done
    [[ $(getenforce) == Enforcing ]] || fail 'SELinux must be enforcing'
    matchpathcon -V "${vendor_files[@]}"
    printf '%s  %s\n' "$checksum" "$vendor_key" | sha256sum --check --status || fail 'Unapproved vendor public key'
    jq -e --arg p "$public" --arg t "$private" --arg vk "$vendor_key" --arg old "$key" '
        def required: [{type:"sigstoreSigned",keyPath:$vk,signedIdentity:{type:"matchRepository"}}];
        def scoped($repo): startswith($repo + ":") or startswith($repo + "@") or startswith($repo + "/");
        .default == [{type:"reject"}] and .transports.docker[""] == [{type:"insecureAcceptAnything"}]
        and .transports.docker[$p] == required and .transports.docker[$t] == required
        and (any(.transports.docker | keys[]; scoped($p) or scoped($t)) | not)
        and ([.. | strings] | index($old) == null)
    ' "$vendor" >/dev/null || fail 'Unexpected vendor signature policy'
    for path in "${legacy_files[@]}"; do
        check_local_metadata "$path" file
        if [[ -e $path ]]; then
            migration_paths+=("$path")
        fi
    done
    if [[ -e $key ]]; then
        cmp -s -- "$vendor_key" "$key" || fail "Conflicting public key at $key"
    fi
    if [[ -e $policy ]]; then
        if jq -es --arg p "$public" --arg t "$private" --arg old "$key" '
            .[0] == .[1] or
            ((.[0] | .transports.docker[$p][0].keyPath = $old | .transports.docker[$t][0].keyPath = $old) == .[1])
        ' "$vendor" "$policy" >/dev/null; then
            :
        else
            # Normalize only the deliberate local key path; preserve other differences.
            diff -u --label 'OS image policy' --label 'Local policy (normalized key paths)' \
                <(jq -S . "$vendor") \
                <(jq -S --arg p "$public" --arg t "$private" --arg old "$key" --arg vk "$vendor_key" '
                    reduce [$p, $t][] as $repo (.;
                        if .transports.docker[$repo][0].keyPath? == $old
                        then .transports.docker[$repo][0].keyPath = $vk else . end)
                ' "$policy") >&2 || :
            fail 'Local policy differs from OS image policy; preserve it and review administrator modifications or upstream/project policy changes'
        fi
        if jq -e --arg old "$key" '[.. | strings] | index($old) != null' "$policy" >/dev/null; then
            [[ -f $key ]] || fail 'Local policy references a missing legacy public key'
        fi
    fi
    for repo in "$public" "$private"; do
        name=${repo##*/}.yaml
        check_project_discovery_file "$vendor_discovery/$name" "$repo"
        if [[ -e $discovery/$name ]]; then
            check_project_discovery_file "$discovery/$name" "$repo"
        fi
    done
    work=$(mktemp -d -- /var/tmp/.project-image-trust-migration.XXXXXXXX)
    trap migration_cleanup EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    printf '[[registry]]\nlocation = "%s"\nblocked = true\n' "$probe_registry" > "$work/registries.conf"

    # Preserve all other configuration in the isolated view; hide only the
    # candidate overrides. The native loader must select the vendor drop-ins.
    if (( ${#migration_paths[@]} )); then
        if [[ -d /etc/containers ]]; then
            cp -a -- /etc/containers "$work/etc-containers"
            rm -f -- "$work/etc-containers/policy.json" "$work/etc-containers/registries.d/aurora-dx-nix"{,-test}.yaml
        fi
        if [[ -d ${key%/*} ]]; then
            cp -a -- "${key%/*}" "$work/pki-containers"
            rm -f -- "$work/pki-containers/${key##*/}"
        fi
        discovery=$vendor_discovery
        validate '' unshare --mount --propagation private -- bash -c '
            set -e
            if [[ -d $1 ]]; then mount --bind -- "$1" /etc/containers; fi
            if [[ -d $2 ]]; then mount --bind -- "$2" /etc/pki/containers; fi
            shift 2
            exec "$@"
        ' bash "$work/etc-containers" "$work/pki-containers"
        check_discovery prepared

        migration_backup=$(mktemp -d -- /var/lib/aurora-image-trust-migration.XXXXXXXX)
        for path in "${migration_paths[@]}"; do
            mkdir -p -- "$migration_backup${path%/*}"
            cp -a -- "$path" "$migration_backup$path"
            cmp -s -- "$path" "$migration_backup$path" || fail "Backup verification failed: $path"
        done
        printf 'Signature verification configuration backup: %s\n' "$migration_backup"
        for path in "${migration_paths[@]}"; do
            check_local_metadata "$path" file
            [[ -f $path ]] && cmp -s -- "$path" "$migration_backup$path" ||
                fail "Local verification file changed during removal: $path"
            migration_removed+=("$path")
            rm -- "$path"
        done
    else
        discovery=$vendor_discovery
    fi
    # Verify the actual default loader after removing the redundant overrides.
    validate ''
    check_discovery prepared
    for path in "${legacy_files[@]}"; do
        [[ ! -e $path && ! -L $path ]] || fail "Unexpected remaining legacy override: $path"
    done
    final_state=$(deployment_state) || fail 'Deployment state changed during removal'
    [[ $final_state == "$initial_state" ]] || fail 'Deployment state changed during removal'
    migration_committed=1
    printf 'Built-in signature verification configuration validated for both project repositories on %s.\n' "$booted_digest"
    [[ -z $migration_backup ]] || printf 'Original overrides retained at %s\n' "$migration_backup"
}

prepare_local() {

    # Incomplete built-in configuration also requires review before local installation.
    for path in /usr/lib/pki/containers/aurora-dx-nix.pub /usr/share/containers/registries.d/aurora-dx-nix{,-test}.yaml; do
        [[ ! -e $path && ! -L $path ]] || fail "Built-in signature verification configuration is present at $path"
    done
    check_local_directories
    [[ $(getenforce) == Enforcing ]] || fail 'SELinux must be enforcing'
    for path in "$key" "$policy" "$backup" "$discovery/aurora-dx-nix"{,-test}.yaml; do
        check_local_metadata "$path" file
    done

    # The native rootful loader prefers /etc over /usr/share. Do not use
    # /usr/etc as a fallback: it is OSTree's factory configuration snapshot.
    if [[ -f $policy ]]; then
        source_policy=$policy
    elif [[ -f $vendor ]]; then
        source_policy=$vendor
    else
        fail 'No supported container signature verification policy found'
    fi

    # Check image-provided defaults separately from the active policy. The latter
    # may already contain the exact local project rules on repeated preparation.
    for path in "$vendor" /usr/etc/containers/policy.json; do
        [[ -e $path || -L $path ]] || continue
        check_local_metadata "$path" file
        jq -e --arg public "$public" --arg private "$private" '
            def project_scope($repo): . == $repo or startswith($repo + ":") or startswith($repo + "@") or startswith($repo + "/");
            .transports.docker | type == "object" and
                (any(keys[]; project_scope($public) or project_scope($private)) | not)
        ' "$path" >/dev/null || fail "Review the OS image signature verification configuration at $path first; use the built-in configuration when present"
    done

    work=$(mktemp -d -- /etc/containers/.project-image-trust.XXXXXXXX)
    trap 'rm -rf -- "$work"' EXIT
    install -m 0644 -- "$1" "$work/key"
    printf '%s  %s\n' "$checksum" "$work/key" | sha256sum --check --status ||
        fail 'Public key does not match the approved SHA-256'
    [[ ! -e $key ]] || cmp -s -- "$work/key" "$key" || fail "Conflicting public key at $key"

    printf '[[registry]]\nlocation = "%s"\nblocked = true\n' "$probe_registry" > "$work/registries.conf"

    validate ''

    # Preserve the inherited rules and reject conflicting project requirements.
    jq -e --arg public "$public" --arg private "$private" --arg key "$key" '
        def required: [{type:"sigstoreSigned",keyPath:$key,signedIdentity:{type:"matchRepository"}}];
        def conflict($repo): if .key == $repo then .value != required
            else .key | startswith($repo + ":") or startswith($repo + "@") or startswith($repo + "/")
            end;
        if .default != [{type:"reject"}] or .transports.docker[""] != [{type:"insecureAcceptAnything"}]
            then error("Expected Aurora global reject and Docker fallback")
        elif any(.transports.docker | to_entries[]; conflict($public) or conflict($private))
            then error("Conflicting project policy scope")
        else .transports.docker[$public] = required | .transports.docker[$private] = required
        end
    ' "$source_policy" > "$work/policy.json"

    for repo in "$public" "$private"; do
        name=${repo##*/}.yaml
        printf 'docker:\n  %s:\n    use-sigstore-attachments: true\n' "$repo" > "$work/$name"
        if [[ -e $discovery/$name ]]; then
            check_project_discovery_file "$discovery/$name" "$repo"
        fi
    done
    check_discovery inherited

    [[ -e $key ]] || install -D -o root -g root -m 0644 -- "$work/key" "$key"
    restorecon "$key"
    for repo in "$public" "$private"; do
        name=${repo##*/}.yaml
        [[ -e $discovery/$name ]] || install -D -o root -g root -m 0644 -- "$work/$name" "$discovery/$name"
        restorecon "$discovery/$name"
    done
    validate "$work/policy.json"
    check_discovery prepared

    # Replace the policy last and keep the first administrator backup.
    if ! jq -es '.[0] == .[1]' "$source_policy" "$work/policy.json" >/dev/null; then
        if [[ -e $policy && ! -e $backup ]]; then
            cp -a -- "$policy" "$backup"
        fi
        install -o root -g root -m 0644 -- "$work/policy.json" "$work/install-policy.json"
        mv -T -- "$work/install-policy.json" "$policy"
    fi
    restorecon "$policy"

    # Check the actual default loader, installed contents and metadata before success.
    check_local_directories
    for path in "$key" "$policy" "$discovery/aurora-dx-nix"{,-test}.yaml; do
        [[ -f $path ]] || fail "Missing installed verification file: $path"
        check_local_metadata "$path" file
        matchpathcon -V "$path"
    done
    printf '%s  %s\n' "$checksum" "$key" | sha256sum --check --status ||
        fail 'Installed public key does not match the approved SHA-256'
    jq -es 'length == 2 and .[0] == .[1]' "$work/policy.json" "$policy" >/dev/null ||
        fail 'Installed local policy differs from validated candidate'
    validate ''
    check_discovery prepared
    for repo in "$public" "$private"; do
        check_project_discovery_file "$discovery/${repo##*/}.yaml" "$repo"
    done
    printf 'Installed and validated local signature verification configuration for both project repositories.\n'
}

# Manage only the inherited automatic-update timers, preserving enabled and
# active states independently. Unusual systemd configurations require review.
update_timers=(uupd.timer bootc-fetch-apply-updates.timer rpm-ostreed-automatic.timer)
update_services=(uupd.service uupd-manual.service bootc-fetch-apply-updates.service rpm-ostreed-automatic.service)
declare -A original_enabled=() original_active=()
timers_changed=false

read_timer_state() {
    local output field value
    unit_load='' unit_enabled='' unit_active=''
    output=$(systemctl show --property=LoadState --property=UnitFileState --property=ActiveState "$1") || return 1
    while IFS='=' read -r field value; do
        case "$field" in
            LoadState) unit_load=$value ;;
            UnitFileState) unit_enabled=$value ;;
            ActiveState) unit_active=$value ;;
        esac
    done <<< "$output"
    [[ -n $unit_load && -n $unit_active ]]
}

check_update_services() {
    local service state
    for service in "${update_services[@]}"; do
        state=$(systemctl show --property=ActiveState --value "$service") ||
            fail "Cannot determine update service state: $service"
        [[ $state == inactive ]] ||
            fail "Update service $service is $state; wait for it to finish safely and retry"
    done
}

record_update_timers() {
    local timer
    for timer in "${update_timers[@]}"; do
        read_timer_state "$timer" || fail "Cannot inspect timer $timer"
        case "$unit_load:$unit_enabled:$unit_active" in
            not-found::inactive)
                printf 'Original update timer %s: not installed\n' "$timer"
                continue ;;
            loaded:enabled:active|loaded:enabled:inactive|loaded:disabled:active|loaded:disabled:inactive|masked:masked:inactive|loaded:masked:inactive)
                original_enabled["$timer"]=$unit_enabled
                original_active["$timer"]=$unit_active ;;
            *) fail "Unexpected update timer $timer state ($unit_load/$unit_enabled/$unit_active); review manually" ;;
        esac
        printf 'Original update timer %s: %s, %s\n' "$timer" "$unit_enabled" "$unit_active"
    done
}

# Also used for best-effort suspension on an error, including a failed restore.
pause_update_timers() {
    local timer failed=0
    for timer in "${update_timers[@]}"; do
        [[ -v original_enabled[$timer] ]] || continue
        if ! read_timer_state "$timer"; then
            printf 'Cannot inspect %s during suspension.\n' "$timer" >&2
            failed=1
            continue
        fi
        if [[ ${original_enabled[$timer]} == masked ]]; then
            [[ $unit_enabled == masked && $unit_active == inactive ]] || failed=1
            continue
        fi
        if [[ $unit_enabled == enabled ]]; then
            systemctl disable --now "$timer" || failed=1
        elif [[ $unit_enabled == disabled ]]; then
            if [[ $unit_active != inactive ]]; then
                systemctl stop "$timer" || failed=1
            fi
        else
            printf 'Unexpected timer state for %s during suspension: %s\n' "$timer" "$unit_enabled" >&2
            failed=1
        fi
    done
    for timer in "${update_timers[@]}"; do
        [[ -v original_enabled[$timer] ]] || continue
        if ! read_timer_state "$timer" || [[ $unit_active != inactive ]] ||
            { [[ ${original_enabled[$timer]} == masked ]] && [[ $unit_enabled != masked ]]; } ||
            { [[ ${original_enabled[$timer]} != masked ]] && [[ $unit_enabled != disabled ]]; }; then
            printf 'Unable to confirm suspension of %s.\n' "$timer" >&2
            failed=1
        fi
    done
    return "$failed"
}

restore_update_timers() {
    local timer
    # Restore enablement before starting any timer.
    for timer in "${update_timers[@]}"; do
        [[ -v original_enabled[$timer] ]] || continue
        if [[ ${original_enabled[$timer]} == enabled ]]; then
            systemctl enable "$timer" || fail "Could not restore enablement of $timer"
        fi
    done
    for timer in "${update_timers[@]}"; do
        [[ -v original_active[$timer] ]] || continue
        if [[ ${original_active[$timer]} == active ]]; then
            systemctl start "$timer" || fail "Could not restore activity of $timer"
        fi
    done
    for timer in "${update_timers[@]}"; do
        [[ -v original_enabled[$timer] ]] || continue
        read_timer_state "$timer" &&
            [[ $unit_enabled == "${original_enabled[$timer]}" && $unit_active == "${original_active[$timer]}" ]] ||
            fail "Restored timer state differs from the original for $timer"
        printf 'Restored update timer %s: %s, %s\n' "$timer" "$unit_enabled" "$unit_active"
    done
}

update_cleanup() {
    local rc=$?
    trap - EXIT HUP INT TERM
    if $timers_changed && (( rc != 0 )); then
        if pause_update_timers; then
            printf 'Automatic update timers remain suspended.\n' >&2
        else
            printf 'ERROR: Could not confirm all automatic update timers are suspended. Inspect them manually.\n' >&2
        fi
        printf 'Review the failure, validate effective trust and restore the original timer settings printed above only when safe.\n' >&2
    fi
    exit "$rc"
}

# The privileged operation runs in a child shell so its existing backup and
# cleanup traps do not replace the timer-lifecycle trap. Do not run competing
# deployment or trust changes while this utility is in progress.
run_with_paused_updates() {
    exec {update_lock}>/run/aurora-dx-nix-image-trust.lock
    flock -n "$update_lock" || fail 'Another OS image trust operation is running'
    record_update_timers
    check_update_services
    trap update_cleanup EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    timers_changed=true
    pause_update_timers || fail 'Could not suspend automatic updates'
    check_update_services
    ( trap - EXIT HUP INT TERM; "$@" )
    restore_update_timers
    timers_changed=false
}

if [[ $1 == --migrate ]]; then
    run_with_paused_updates migrate
else
    [[ -f $1 && -r $1 ]] || fail 'Provide the approved project public key or --migrate'
    run_with_paused_updates prepare_local "$1"
fi
