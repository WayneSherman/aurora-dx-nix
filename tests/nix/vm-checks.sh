#!/usr/bin/env bash
# Run as root inside the authorized Aurora-DX test VM.
set -Eeuo pipefail
export LC_ALL=C
trap 'printf "FAIL [%s] line %s: %s\n" "$phase" "$LINENO" "$BASH_COMMAND" >&2' ERR

phase=${1:-}
image=${2:-}
case "$phase" in
    boot|fresh|enroll|seed|verify|verify-runtime|write|stock|direct|socket-recreate|relabel|config|profile|failure|stage-bad-boot|check-bad-boot) ;;
    *) printf 'Usage: %s PHASE IMAGE@sha256:DIGEST [FAILURE_CASE]\n' "$0" >&2; exit 2 ;;
esac

die() { printf 'FAIL [%s] %s\n' "$phase" "$*" >&2; exit 1; }
[[ $EUID == 0 ]] || die "run as root in the test guest"
[[ $image =~ ^ghcr\.io/(waynesherman/aurora-dx-nix(-test)?|ublue-os/aurora-dx(:stable)?)@sha256:[a-f0-9]{64}$ ]] ||
    die "supply an approved immutable project or stock image reference"

fixture="path:$(cd -- "$(dirname -- "$0")" && pwd)"
state=/var/lib/aurora-nix-test
allowed=aurora-nix-allowed
denied=aurora-nix-denied
home=/var/home/$allowed
profile=$home/aurora-nix-test-profile
sentinel=/var/tmp/aurora-nix-test-visible-on-host
boot_id=$(cat /proc/sys/kernel/random/boot_id)
lock_flags=(--no-update-lock-file --no-write-lock-file)
cd /

active() { systemctl is-active --quiet "$1"; }
inactive() { ! active "$1"; }
property() { systemctl show --value -p "$2" "$1"; }
identity() { stat -c '%d:%i' "$1"; }

as_user() {
    local user=$1 user_home
    shift
    user_home=$(getent passwd "$user" | cut -d: -f6)
    [[ $user_home == /* ]] || die "missing home for $user"
    runuser -u "$user" -- env -i HOME="$user_home" USER="$user" LOGNAME="$user" \
        PATH=/usr/bin:/bin LC_ALL=C "$@"
}

client() {
    as_user "$allowed" nix --store daemon "$@"
}

deployment() {
    bootc status --json | jq -e --arg ref "$image" --arg digest "${image##*@}" --arg phase "$phase" '
        .status.booted as $booted |
        $booted.incompatible != true and
        $booted.image.imageDigest == $digest and
        (
            $booted.image.image.image == $ref or
            ($phase == "stock" and $booted.pinned == true and
             ($ref | startswith("ghcr.io/ublue-os/aurora-dx")) and
             ($booted.image.image.image == "ghcr.io/ublue-os/aurora-dx:stable" or
              $booted.image.image.image == "ghcr.io/ublue-os/aurora-dx"))
        ) and
        $booted.image.image.signature == "containerPolicy"
    '
    [[ $(getenforce) == Enforcing ]]
}

mount_identity() {
    findmnt --mountpoint /nix -o TARGET,SOURCE,FSTYPE,VFS-OPTIONS,FS-OPTIONS || return 1
    [[ $(identity /nix) == "$(identity /var/nix)" ]] || return 1
    # Check both mount-level and filesystem-level read-only flags.
    findmnt --mountpoint /nix -no VFS-OPTIONS,FS-OPTIONS | awk '
        { n=split($0, flags, /[,[:space:]]+/); for (i=1; i<=n; i++) if (flags[i]=="ro") exit 1 }
        END { if (!NR) exit 1 }
    '
}

storage() {
    local probe backing
    mount_identity
    [[ $(stat -c '%u:%g %a' /var/nix) == '0:0 755' ]]
    matchpathcon -V /var/nix /nix
    probe=$(mktemp /nix/.aurora-nix-test-write.XXXXXX)
    backing=/var/nix/${probe##*/}
    [[ $(identity "$probe") == "$(identity "$backing")" ]]
    printf '%s\n' "$boot_id" > "$probe"
    [[ $(cat "$backing") == "$boot_id" ]]
    rm -- "$probe"
}

updates_quiet() {
    local unit enabled
    for unit in uupd.timer bootc-fetch-apply-updates.timer; do
        [[ $(property "$unit" LoadState) != not-found ]] || continue
        enabled=$(systemctl is-enabled "$unit" || :)
        [[ $enabled == disabled || $enabled == masked ]]
        inactive "$unit"
    done
    systemctl list-timers --all --no-pager
}

boot_health() {
    local unit remount_log
    for unit in local-fs.target multi-user.target NetworkManager.service \
        systemd-tmpfiles-setup.service systemd-tmpfiles-clean.timer; do
        active "$unit"
    done
    remount_log=$(journalctl -b -u systemd-remount-fs.service --no-pager)
    while read -r unit _; do
        [[ -n $unit ]] || continue
        case "$unit" in
            systemd-remount-fs.service)
                printf '%s\n' "$remount_log"
                grep -F 'No changes allowed in reconfigure' <<< "$remount_log" >/dev/null
                printf 'Review inherited UP-001 against the baseline evidence.\n'
                ;;
            nix.mount|nix-storage-prepare.service|nix-daemon.service|nix-daemon.socket)
                [[ $phase == failure || $phase == check-bad-boot ]] || die "Nix unit failed during normal boot: $unit"
                ;;
            *) die "unexpected failed unit: $unit" ;;
        esac
    done <<< "$(systemctl --failed --no-legend --plain --no-pager)"
    local journal
    journal=$(journalctl -b -o cat --no-pager)
    if grep -Ei 'ordering cycle|deleted to break.*(job|cycle)' <<< "$journal"; then
        die "boot journal reports an ordering cycle"
    fi
}

socket_directory_labels() {
    local dir expected=system_u:object_r:var_run_t:s0
    for dir in /nix/var/nix/daemon-socket /var/nix/var/nix/daemon-socket; do
        [[ -d $dir && ! -L $dir ]]
        [[ $(matchpathcon -n -m dir "$dir") == "$expected" ]]
        [[ $(stat -c '%C' "$dir") == "$expected" ]]
        matchpathcon -V "$dir"
    done
    [[ $(identity /nix/var/nix/daemon-socket) == "$(identity /var/nix/var/nix/daemon-socket)" ]]
}

socket_labels() {
    local socket expected=system_u:object_r:var_run_t:s0
    socket_directory_labels
    for socket in /nix/var/nix/daemon-socket/socket /var/nix/var/nix/daemon-socket/socket; do
        [[ -S $socket && ! -L $socket ]]
        [[ $(matchpathcon -n -m socket "$socket") == "$expected" ]]
        [[ $(stat -c '%C' "$socket") == "$expected" ]]
        matchpathcon -V "$socket"
    done
    [[ $(identity /nix/var/nix/daemon-socket/socket) == "$(identity /var/nix/var/nix/daemon-socket/socket)" ]]
}

readiness() {
    local unit
    storage
    active nix.mount
    active nix-daemon.socket
    [[ $(property nix-daemon.socket ConditionResult) == yes ]]
    [[ -S /nix/var/nix/daemon-socket/socket && -d /nix/var/nix/builds ]]
    socket_labels
    for unit in nix.mount nix-daemon.socket; do
        [[ $(systemctl is-enabled "$unit") == enabled ]]
    done
    [[ $(systemctl is-enabled nix-daemon.service || :) == disabled ]]
    systemd-analyze verify /usr/lib/systemd/system/{nix.mount,nix-storage-prepare.service,nix-daemon.socket,nix-daemon.service}
    boot_health
    updates_quiet
}

# Only use boot ordering assertions before any manual unit restart or remount.
boot() {
    local prepared mounted tmpfiles socket
    readiness
    prepared=$(property nix-storage-prepare.service ExecMainExitTimestampMonotonic)
    mounted=$(property nix.mount ActiveEnterTimestampMonotonic)
    tmpfiles=$(property systemd-tmpfiles-setup.service ActiveEnterTimestampMonotonic)
    socket=$(property nix-daemon.socket ActiveEnterTimestampMonotonic)
    printf 'Monotonic usec: prepared=%s mounted=%s tmpfiles=%s socket=%s\n' \
        "$prepared" "$mounted" "$tmpfiles" "$socket"
    (( prepared > 0 && prepared <= mounted && mounted <= tmpfiles && tmpfiles <= socket ))
}

has_group() { as_user "$1" id -nG | tr ' ' '\n' | grep -Fx "$2" >/dev/null; }

trusted_as() {
    as_user "$1" nix --store daemon store info --json |
        jq -e --argjson expected "$2" '.trusted == $expected'
}

deny_client() (
    local user=$1 tmp cursor rc journal attempt
    tmp=$(mktemp -d /run/aurora-nix-denial.XXXXXX)
    trap 'rm -rf -- "$tmp"' EXIT
    # A boot-wide cursor works even before the daemon has written any messages.
    journalctl --sync
    cursor=$(journalctl -b -n 1 --show-cursor --no-pager -o cat | sed -n 's/^-- cursor: //p')
    [[ -n $cursor && $cursor != *$'\n'* ]] || die "could not establish a fresh journal cursor"
    if as_user "$user" timeout 30s nix --store daemon store info --json >"$tmp/stdout" 2>"$tmp/stderr"; then
        die "$user was authorized"
    else
        rc=$?
    fi
    printf 'Denied client %s exit status: %s\nstdout:\n' "$user" "$rc"
    cat "$tmp/stdout"
    printf '\nstderr:\n'
    cat "$tmp/stderr"
    (( rc > 0 && rc < 124 )) || die "$user client timed out or failed to execute"
    for attempt in {1..5}; do
        journalctl --sync
        journal=$(journalctl -b -u nix-daemon.service --after-cursor="$cursor" --no-pager -o cat)
        if grep -F "user '$user' is not allowed to connect to the Nix daemon" <<< "$journal" >/dev/null; then
            printf '%s\n' "$journal"
            exit 0
        fi
        [[ $attempt == 5 ]] || sleep 1
    done
    printf '%s\n' "$journal"
    die "no fresh daemon authorization rejection for $user"
)

access() {
    getent group nix-users nixbld
    has_group "$allowed" nix-users
    ! has_group "$allowed" nixbld || die "test user belongs to nixbld"
    ! has_group "$denied" nix-users || die "denied user belongs to nix-users"
    trusted_as root true
    trusted_as "$allowed" false
    deny_client "$denied"
    deny_client nixbld-1
}

config_json() {
    as_user "$allowed" nix config show --json
}

settings() {
    config_json | jq -e '
        def setting($k): .[$k].value;
        setting("sandbox") == true and
        setting("sandbox-fallback") == false and
        setting("build-users-group") == "nixbld" and
        (setting("trusted-users") | sort) == ["root"] and
        (setting("allowed-users") | sort) == ["@nix-users", "root"] and
        setting("require-sigs") == true and
        setting("accept-flake-config") == false and
        setting("substituters") == ["https://cache.nixos.org/"] and
        setting("trusted-public-keys") ==
            ["cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="] and
        setting("sandbox-paths")["/bin/sh"].source == "/usr/bin/busybox" and
        (setting("experimental-features") | index("nix-command")) != null and
        (setting("experimental-features") | index("flakes")) != null and
        (setting("nix-path") | index("nixpkgs=flake:nixpkgs")) != null and
        setting("ssl-cert-file") == "/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem" and
        setting("auto-optimise-store") == true and
        setting("min-free") == 0
    '
    as_user "$allowed" test -r /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem
    as_user "$allowed" test -s /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem
    [[ $(stat -c '%u:%g %a' /etc/nix/nix.conf) == '0:0 644' ]]
    [[ $(stat -c '%u:%g %a' /usr/share/aurora-dx-nix/nix-policy.conf) == '0:0 644' ]]
    rpm -qf /usr/bin/nix /usr/bin/nix-daemon /usr/bin/busybox /etc/nix/registry.json /etc/profile.d/nix.sh
    rpm -q nix nix-core nix-daemon nix-system nix-filesystem
    grep -E '^d[[:space:]]+/nix/var/nix/builds[[:space:]]+[^[:space:]]+[[:space:]]+[^[:space:]]+[[:space:]]+[^[:space:]]+[[:space:]]+7d([[:space:]]|$)' \
        /usr/lib/tmpfiles.d/nix-daemon.conf
    # Record installed vendor defaults and scheduling for review.
    grep -E '^(ssl-cert-file|max-jobs|extra-nix-path|auto-optimise-store)[[:space:]]*=' /etc/nix/nix.conf
    systemctl list-unit-files '*nix*' --no-pager
}

record_identities() {
    local user
    getent group nix-users nixbld | cut -d: -f1,3
    for user in "$allowed" "$denied" nixbld-{1..10}; do
        getent passwd "$user" | cut -d: -f1,3,4
        [[ $user != nixbld-* ]] || has_group "$user" nixbld
    done
    stat -c '%u:%g %a %n' /var/nix /var/nix/store /var/nix/var/nix
}

functional() {
    local path
    path=$(cat "$state/hello")
    [[ $path == /nix/store/* ]]
    client path-info "$path" >/dev/null
    as_user "$allowed" "$path/bin/hello" | grep -Fx 'Hello, world!'
    client develop "${lock_flags[@]}" "$fixture" --command hello | grep -Fx 'Hello, world!'
    client profile list --profile "$profile" --json |
        jq -e --arg path "$path" 'any(.elements[]; .storePaths | index($path) != null)'
    if [[ -f $state/root-newer ]]; then
        path=$(cat "$state/root-newer")
        client profile list --profile "$home/aurora-nix-newer-profile" --json |
            jq -e --arg path "$path" 'any(.elements[]; .storePaths | index($path) != null)'
    fi
    check_roots /nix
}

check_roots() {
    local prefix=$1 marker link target
    for marker in "$state"/root-*; do
        [[ -f $marker ]]
        link=$home/${marker##*/}
        target=$(cat "$marker")
        [[ $target == /nix/store/* && -L $link ]]
        [[ $(readlink "$link") == "$target" ]]
        if [[ ${marker##*/} != root-hello ]]; then
            [[ $(cat "$prefix/${target#/nix/}/result") == sandbox-ok ]]
        else
            [[ -x $prefix/${target#/nix/}/bin/hello ]]
        fi
    done
    local manifest
    manifest=$(cat "$state/profile-store")
    [[ $manifest == /nix/store/* && -s $prefix/${manifest#/nix/}/manifest.json ]]
    [[ -s $prefix/var/nix/db/db.sqlite && -s $prefix/var/nix/db/schema ]]
    printf 'DB schema: '; cat "$prefix/var/nix/db/schema"
}

build_probe_output() (
    set -e
    local link=$1 nonce path
    nonce="$boot_id-$(date +%s%N)"
    [[ ! -e $sentinel ]]
    install -m 0644 /dev/null "$sentinel"
    trap 'rm -f -- "$sentinel"' EXIT
    as_user "$allowed" test -r "$sentinel"
    path=$(as_user "$allowed" env AURORA_NIX_TEST_NONCE="$nonce" \
        nix --store daemon build "${lock_flags[@]}" --impure --max-jobs 1 \
        --option sandbox false --option sandbox-fallback true --print-build-logs \
        --out-link "$link" --print-out-paths "$fixture#sandboxProbe")
    [[ $path == /nix/store/*-aurora-nix-sandbox-"$nonce" ]]
    [[ $(cat "$path/result") == sandbox-ok ]]
    printf '%s\n' "$path"
)

build_probe() {
    local name=$1 path
    path=$(build_probe_output "$home/$name")
    printf '%s\n' "$path" > "$state/$name"
}

# Keep the previous tracked state intact until the new profile entry exists.
write_probe() (
    local newer_profile=$home/aurora-nix-newer-profile pending marker='' path entries priority
    local -a obsolete=()
    pending=$(as_user "$allowed" mktemp -d "$home/.aurora-nix-write.XXXXXX")
    trap 'as_user "$allowed" rm -rf -- "$pending"; if [[ -n $marker ]]; then rm -f -- "$marker"; fi' EXIT
    path=$(build_probe_output "$pending/root")

    # The dedicated profile may contain probes left by previous writes.
    entries='{"elements":{}}'
    if [[ -L $newer_profile ]]; then
        entries=$(client profile list --profile "$newer_profile" --json)
    else
        [[ ! -e $newer_profile ]]
    fi
    jq -e '.elements | type == "object" and all(to_entries[];
        (.key | startswith("aurora-nix-sandbox-")) and
        (.value.storePaths | length == 1 and all(.[]; test("^/nix/store/[^/]+-aurora-nix-sandbox-"))))' \
        <<< "$entries" >/dev/null || die "unexpected entries in dedicated write profile"
    # Distinct priorities avoid collisions on the probes' common result file.
    priority=$(jq -er '[5, (.elements[] | .priority // 5)] | max + 1' <<< "$entries")
    client profile add --profile "$newer_profile" --priority "$priority" "$path"
    entries=$(client profile list --profile "$newer_profile" --json)
    jq -e --arg path "$path" 'any(.elements[]; .storePaths | index($path) != null)' <<< "$entries" >/dev/null

    marker=$(mktemp "$state/.root-newer.XXXXXX")
    printf '%s\n' "$path" > "$marker"
    client build --out-link "$home/root-newer" "$path"
    [[ $(readlink "$home/root-newer") == "$path" ]]
    mv -T -- "$marker" "$state/root-newer"

    # Remove old entries only after the replacement is rooted and recorded.
    mapfile -t obsolete < <(jq -r --arg path "$path" '.elements | to_entries[] |
        select(.value.storePaths | index($path) == null) | .key' <<< "$entries")
    if ((${#obsolete[@]})); then
        client profile remove --profile "$newer_profile" "${obsolete[@]}"
    fi
    client profile list --profile "$newer_profile" --json |
        jq -e --arg path "$path" '(.elements | length == 1) and any(.elements[]; .storePaths == [$path])'
)

seed() {
    local expected path
    [[ ! -e $state ]]
    install -d -m 0700 "$state"
    access
    settings
    expected=$(client eval "${lock_flags[@]}" --raw "$fixture#hello.outPath")
    [[ $expected == /nix/store/* ]]
    if client path-info "$expected" >/dev/null 2>&1; then
        die "cache fixture already present; use a fresh test store"
    fi
    path=$(client build "${lock_flags[@]}" --max-jobs 0 --option builders '' \
        --out-link "$home/root-hello" --print-out-paths "$fixture#hello")
    [[ $path == "$expected" ]]
    client store verify --sigs-needed 1 "$path"
    printf '%s\n' "$path" | tee "$state/hello" > "$state/root-hello"
    client profile add --profile "$profile" "$path"
    readlink -f "$profile" > "$state/profile-store"
    build_probe root-sandbox
    record_identities > "$state/identities"
    chmod 0600 "$state"/{hello,root-*,identities,profile-store}
    functional
}

profile_lifecycle() {
    local trial=$home/aurora-nix-trial path
    path=$(cat "$state/hello")
    client profile add --profile "$trial" "$path"
    client profile remove --profile "$trial" --all
    client profile list --profile "$trial" --json | jq -e '.elements == {}'
    client build "${lock_flags[@]}" --out-link "$home/root-trial" "$fixture#hello"
    local previous
    previous=$(readlink "$home/root-trial")
    build_probe root-trial
    [[ $(readlink "$home/root-trial") != "$previous" ]]
    as_user "$allowed" rm -- "$home/root-trial"
    rm -- "$state/root-trial"
    nix --store daemon store gc
    functional
}

labels() {
    local rel
    matchpathcon -V /nix /var/nix
    socket_labels
    for rel in store var/nix/db/db.sqlite var/nix/daemon-socket/socket; do
        [[ $(matchpathcon -n "/nix/$rel") == "$(matchpathcon -n "/var/nix/$rel")" ]]
        matchpathcon -V "/nix/$rel" "/var/nix/$rel"
    done
}

underlying() {
    local probe
    if findmnt --mountpoint /nix; then die "Nix is still mounted"; fi
    [[ $(stat -c '%u:%g %a' /nix) == '0:0 755' && ! -L /nix ]]
    matchpathcon -V /nix
    [[ -z $(find /nix -mindepth 1 ! -type d -print -quit) ]]
    [[ -z $(find /nix/store -mindepth 1 -print -quit) ]]
    if probe=$(mktemp /nix/.aurora-nix-test-write.XXXXXX 2>&1); then
        rm -- "$probe"
        die "root wrote to the underlying image mountpoint"
    fi
    printf '%s\n' "$probe"
    grep -F 'Read-only file system' <<< "$probe" >/dev/null
}

blocked_units() {
    local unit
    for unit in nix-daemon.socket nix-daemon.service; do
        systemctl start "$unit" || :
        systemctl show "$unit" -p ActiveState -p SubState -p ConditionResult -p Result
        inactive "$unit"
    done
}

invalid_socket_parent_blocked() {
    local unit listeners
    for unit in nix-daemon.socket nix-daemon.service; do
        # A condition skip must succeed without starting the unit; a failed
        # bind or a Type=simple process that exits is not a precondition pass.
        systemctl start "$unit"
        systemctl show "$unit" -p ActiveState -p SubState -p ConditionResult -p Result
        [[ $(property "$unit" ConditionResult) == no ]]
        [[ $(property "$unit" ActiveState) == inactive ]]
    done
    inactive nix-daemon.socket
    inactive nix-daemon.service
    listeners=$(ss -H -xl)
    if grep -F '/nix/var/nix/daemon-socket/socket' <<< "$listeners"; then
        die "a Nix daemon listener remains active"
    fi
}

reset_nix_failures() {
    local unit
    for unit in nix.mount nix-storage-prepare.service nix-daemon.service nix-daemon.socket; do
        if systemctl is-failed --quiet "$unit"; then
            systemctl reset-failed "$unit"
        fi
    done
}

recover() {
    reset_nix_failures
    systemctl start nix.mount
    storage
    systemd-tmpfiles --create nix-filesystem.conf nix-daemon.conf
    systemctl start nix-daemon.socket
    readiness
    verify_seeded
}

failure() {
    local scenario=$1 scratch parent
    [[ -s $state/hello ]] || die "seed the test VM and capture a known-good vm snapshot first"
    [[ $scenario =~ ^(stop|missing|file|link|dangling|readonly|init|partial|wrong)$ ]] ||
        die "unknown failure scenario"
    # Quiesce builds before this phase. A busy mount is a failure to investigate.
    access
    active nix-daemon.service
    systemctl stop nix.mount
    inactive nix-daemon.socket
    inactive nix-daemon.service
    underlying
    case "$scenario" in
        stop) ;;
        missing)
            systemctl mask --runtime nix.mount
            blocked_units
            underlying
            systemctl unmask --runtime nix.mount
            ;;
        file|link|dangling)
            scratch=$(mktemp -d /var/aurora-nix-test.XXXXXX)
            mv -T /var/nix "$scratch/original"
            printf 'preserve me\n' > "$scratch/sentinel"
            case "$scenario" in
                file) cp -- "$scratch/sentinel" /var/nix ;;
                link) ln -s "$scratch/sentinel" /var/nix ;;
                dangling) ln -s "$scratch/absent" /var/nix ;;
            esac
            blocked_units
            underlying
            case "$scenario" in
                file) [[ -f /var/nix && ! -L /var/nix ]]; cmp /var/nix "$scratch/sentinel" ;;
                link) [[ $(readlink /var/nix) == "$scratch/sentinel" ]] ;;
                dangling) [[ $(readlink /var/nix) == "$scratch/absent" && ! -e /var/nix ]] ;;
            esac
            [[ $(cat "$scratch/sentinel") == 'preserve me' ]]
            rm -- /var/nix
            mv -T "$scratch/original" /var/nix
            rm -- "$scratch/sentinel"
            rmdir "$scratch"
            ;;
        readonly)
            mount --bind /var/nix /var/nix
            mount -o remount,bind,ro /var/nix
            findmnt --mountpoint /var/nix -no VFS-OPTIONS | grep -E '(^|,)ro(,|$)'
            blocked_units
            systemctl stop nix.mount
            umount /var/nix
            ;;
        init)
            systemctl start nix.mount
            parent=/var/nix/var/nix/daemon-socket
            mv -T "$parent" "$parent.aurora-test"
            install -m 0644 /dev/null "$parent"
            # The vendor oneshot may report CANTCREAT; verify both activation paths.
            systemd-tmpfiles --create nix-filesystem.conf nix-daemon.conf || :
            [[ -f $parent && ! -L $parent ]]
            invalid_socket_parent_blocked
            rm -- "$parent"
            mv -T "$parent.aurora-test" "$parent"
            ;;
        partial)
            # Model preparation interrupted before correcting backing-root attributes.
            scratch=$(stat -c '%d:%i %u:%g %a %C' /var/nix/store)
            chmod 0700 /var/nix
            chown "$allowed" /var/nix
            systemctl start nix-storage-prepare.service
            [[ -z $(findmnt --mountpoint /nix) ]]
            systemctl start nix.mount
            [[ $(stat -c '%d:%i %u:%g %a %C' /var/nix/store) == "$scratch" ]]
            ;;
        wrong)
            scratch=$(mktemp -d /var/aurora-nix-test.XXXXXX)
            mount --bind "$scratch" /nix
            if mount_identity; then die "wrong backing mount was accepted"; fi
            umount /nix
            rmdir "$scratch"
            ;;
    esac
    boot_health
    recover
}

activation() {
    socket_labels
    systemctl stop nix-daemon.socket nix-daemon.service
    systemctl start nix-daemon.service
    active nix-daemon.service
    inactive nix-daemon.socket
    socket_labels
    access
    # Do not remove or relabel any stale inode: systemd must recover natively.
    systemctl stop nix-daemon.service
    systemctl start nix-daemon.socket
    active nix-daemon.socket
    inactive nix-daemon.service
    socket_labels
    access
    active nix-daemon.service
    socket_labels
}

recreate_socket_directory() {
    local dir=/nix/var/nix/daemon-socket saved listeners
    [[ -s $state/hello ]] || die "seed the VM and capture a known-good vm snapshot first"
    mount_identity
    socket_labels
    # Quiesce workloads and other clients before invoking this phase.
    systemctl stop nix-daemon.socket nix-daemon.service
    inactive nix-daemon.socket
    inactive nix-daemon.service
    listeners=$(ss -H -xl)
    if grep -F '/nix/var/nix/daemon-socket/socket' <<< "$listeners"; then
        die "a Nix daemon listener remains active"
    fi
    saved=$(mktemp -d /nix/var/nix/.aurora-nix-socket.XXXXXX)
    printf 'Preserving original socket directory at %s/original\n' "$saved"
    mv -T -- "$dir" "$saved/original"
    [[ ! -e $dir && ! -L $dir ]]
    systemd-tmpfiles --create --prefix="$dir" nix-daemon.conf
    # Assert the native creation label before socket activation or any relabel.
    socket_directory_labels
    [[ $(stat -c '%u:%g %a' "$dir") == '0:0 755' ]]
    [[ ! -e $dir/socket && ! -L $dir/socket ]]
    systemctl start nix-daemon.socket
    active nix-daemon.socket
    inactive nix-daemon.service
    socket_labels
    access
    functional
    # Only discard the expected stale socket and empty saved directory.
    if [[ -S $saved/original/socket && ! -L $saved/original/socket ]]; then
        rm -- "$saved/original/socket"
    fi
    rmdir -- "$saved/original" "$saved"
}

relabel_socket_paths() {
    local dir path
    # The socket unit owns the listener; leave the service stopped and clients quiesced.
    active nix-daemon.socket
    systemctl stop nix-daemon.service
    inactive nix-daemon.service
    socket_labels
    for dir in /nix/var/nix/daemon-socket /var/nix/var/nix/daemon-socket; do
        for path in "$dir" "$dir/socket"; do
            chcon -t default_t "$path"
            [[ $(stat -c '%C' "$path") == *:default_t:* ]]
            restorecon -Fv "$path"
            socket_labels
        done
    done
    active nix-daemon.socket
    inactive nix-daemon.service
    access
    active nix-daemon.service
    socket_labels
}

config_cases() (
    local_config=/etc/nix/nix.conf
    include='include /usr/share/aurora-dx-nix/nix-policy.conf'
    tmp=$(mktemp -d /run/aurora-nix-test-conf.XXXXXX)
    chmod 0755 "$tmp"
    cp -p -- "$local_config" "$tmp/nix.conf"
    trap 'cat "$tmp/nix.conf" > "$local_config"
          systemctl stop nix-daemon.service
          systemctl start nix-daemon.socket
          rm -r -- "$tmp"' EXIT

    { printf 'sandbox = false\nallowed-users = *\n'; cat "$tmp/nix.conf"; } > "$local_config"
    systemctl stop nix-daemon.service
    settings
    access
    printf '\nallowed-users = root\n' >> "$local_config"
    systemctl stop nix-daemon.service
    trusted_as root true
    deny_client "$allowed"

    for case in missing invalid; do
        case "$case" in
            missing) pattern='included from .* not found' ;;
            invalid)
                printf '%s\n' 'sandbox = invalid-aurora-test-value' > "$tmp/invalid"
                pattern='invalid-aurora-test-value'
                ;;
        esac
        grep -Fx "$include" "$tmp/nix.conf" >/dev/null
        sed "s|^$include\$|include $tmp/$case|" "$tmp/nix.conf" > "$local_config"
        if out=$(config_json 2>&1); then die "$case policy was accepted by the client"; fi
        printf '%s\n' "$out"
        grep -E "$pattern" <<< "$out" >/dev/null
        systemctl stop nix-daemon.service
        start=$(date '+%Y-%m-%d %H:%M:%S.%6N')
        # Use the saved valid config on the client so it attempts a daemon connection.
        if as_user "$allowed" env NIX_CONF_DIR="$tmp" nix --store daemon store info --json; then
            die "daemon accepted connection with $case policy"
        fi
        journal=$(journalctl -b -u nix-daemon.service --since "$start" --no-pager)
        printf '%s\n' "$journal"
        grep -E "$pattern" <<< "$journal" >/dev/null
        inactive nix-daemon.service
        cat "$tmp/nix.conf" > "$local_config"
        reset_nix_failures
        systemctl start nix-daemon.socket
        access
    done
)

verify_seeded() {
    access
    settings
    diff -u "$state/identities" <(record_identities)
    functional
    labels
}

deployment
case "$phase" in
    boot) boot ;;
    fresh)
        boot
        [[ -z $(getent group nix-users | cut -d: -f4) ]]
        inactive nix-daemon.service
        [[ ! -e /nix/var/nix/db/db.sqlite ]]
        ;;
    enroll)
        for user in "$allowed" "$denied"; do
            if getent passwd "$user"; then die "$user already exists"; fi
        done
        useradd -m -d "$home" -s /bin/bash "$allowed"
        useradd -m -d "/var/home/$denied" -s /bin/bash "$denied"
        usermod -aG nix-users "$allowed"
        access
        ;;
    seed) boot; seed; labels ;;
    verify) boot; verify_seeded ;;
    verify-runtime) readiness; verify_seeded ;;
    write)
        boot
        access
        write_probe
        functional
        ;;
    stock)
        updates_quiet
        boot_health
        if findmnt --mountpoint /nix; then die "stock deployment mounted /nix"; fi
        check_roots /var/nix
        ;;
    direct) activation ;;
    socket-recreate) recreate_socket_directory ;;
    relabel)
        probe=$(mktemp /nix/.aurora-nix-test-label.XXXXXX)
        for alias in "$probe" "/var/nix/${probe##*/}"; do
            chcon -t default_t "$alias"
            restorecon -Fv "$alias"
            matchpathcon -V "$probe" "/var/nix/${probe##*/}"
        done
        rm -- "$probe"
        labels
        relabel_socket_paths
        functional
        ;;
    config) config_cases; access ;;
    profile) profile_lifecycle ;;
    failure) failure "${3:-}" ;;
    stage-bad-boot)
        access
        [[ -s $state/hello && ! -e /var/nix.aurora-test-backup ]]
        systemctl stop nix.mount
        underlying
        mv -T /var/nix /var/nix.aurora-test-backup
        printf '%s\n' "$boot_id" > /var/nix
        ;;
    check-bad-boot)
        [[ -d /var/nix.aurora-test-backup && -f /var/nix && ! -L /var/nix ]]
        staged_boot=$(cat /var/nix)
        [[ $staged_boot != "$boot_id" ]]
        boot_health
        underlying
        blocked_units
        [[ $(cat /var/nix) == "$staged_boot" ]]
        scratch=$(mktemp -d /run/aurora-nix-test-tmpfiles.XXXXXX)
        printf 'd %s/unrelated 0755 root root -\n' "$scratch" > "$scratch/check.conf"
        systemd-tmpfiles --create "$scratch/check.conf"
        [[ -d $scratch/unrelated ]]
        rmdir "$scratch/unrelated"
        rm -- "$scratch/check.conf"
        rmdir "$scratch"
        rm -- /var/nix
        mv -T /var/nix.aurora-test-backup /var/nix
        recover
        ;;
esac
printf 'PASS [%s] boot %s image %s\n' "$phase" "$boot_id" "$image"
