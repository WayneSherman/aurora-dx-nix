#!/bin/bash
# Measure runner-wide resource use while a build command runs.
# No command arguments, environment contents, or credentials are logged.
set -euo pipefail

label=$1
shift
(( $# > 0 ))
# Initialize container storage and measure the filesystem actually used.
if ! graphroot=$(podman info --format '{{.Store.GraphRoot}}') || ! workdir=$(mktemp -d); then
    printf 'Resource measurements unavailable; running command normally.\n' >&2
    exec "$@"
fi
sampler_pid=
cleanup() {
    if [[ -n "$sampler_pid" ]]; then
        kill "$sampler_pid" 2>/dev/null || true
        wait "$sampler_pid" 2>/dev/null || true
    fi
    rm -rf -- "$workdir" || true
}
trap cleanup EXIT

sample() {
    local now available memavailable memtotal
    now=$(date +%s) || return 1
    available=$(df -B1 --output=avail "$graphroot" | tail -n 1) || return 1
    read -r memtotal memavailable < <(awk '/^MemTotal:/ {t=$2} /^MemAvailable:/ {a=$2} END {print t,a}' /proc/meminfo) || return 1
    # Aggregate CPU counters include container processes, not just the Podman client.
    awk -v time="$now" -v disk="$available" -v total="$memtotal" -v avail="$memavailable" '
        /^cpu / {print time, disk, total-avail, $2+$3+$4+$5+$6+$7+$8+$9, $5, $6, $9; exit}
    ' /proc/stat
}

printf '\nResource measurement: %s\n' "$label"
df -hT "$graphroot" || true
if ! sample > "$workdir/samples"; then
    printf 'Resource measurements unavailable; running command normally.\n' >&2
    cleanup
    exec "$@"
fi
(
    while sleep 5; do
        sample >> "$workdir/samples" || break
    done
) &
sampler_pid=$!

start=$SECONDS
status=0
"$@" || status=$?
elapsed=$((SECONDS - start))
kill "$sampler_pid" 2>/dev/null || true
wait "$sampler_pid" 2>/dev/null || true
sampler_pid=
sample >> "$workdir/samples" || printf 'Final resource sample unavailable.\n' >&2

# Approximate runner-wide totals and sampled extrema, not per-process attribution.
awk -v label="$label" -v elapsed="$elapsed" -v status="$status" '
    NF == 7 {
        if (++n == 1) {firstdisk=$2; min=$2; firstcpu=$4; firstidle=$5; firstwait=$6; firststeal=$7}
        if ($2 < min) min=$2
        if ($3 > peakmem) peakmem=$3
        lastdisk=$2; lastcpu=$4; lastidle=$5; lastwait=$6; laststeal=$7
    }
    END {
        if (!n) exit 1
        printf "%s: elapsed=%ds exit=%d samples=%d\n",label,elapsed,status,n
        printf "Disk available: start=%.2f GiB minimum sampled=%.2f GiB end=%.2f GiB\n",firstdisk/1073741824,min/1073741824,lastdisk/1073741824
        printf "Peak sampled runner memory used (MemTotal-MemAvailable): %.2f GiB\n",peakmem/1048576
        d=lastcpu-firstcpu
        if (d>0) printf "Runner CPU: busy=%.1f%% iowait=%.1f%% steal=%.1f%%\n",100*(d-lastidle+firstidle-lastwait+firstwait-laststeal+firststeal)/d,100*(lastwait-firstwait)/d,100*(laststeal-firststeal)/d
    }
' "$workdir/samples" || printf 'Resource summary unavailable.\n' >&2
df -hT "$graphroot" || true
exit "$status"
