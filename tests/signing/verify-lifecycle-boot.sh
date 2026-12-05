#!/bin/bash

# Verify an actual boot and that no deployment change remains queued.
set -euo pipefail
if (( $# != 2 )); then
    printf 'Usage: verify-lifecycle-boot.sh EXPECTED_SHA256 PREVIOUS_BOOT_ID\n' >&2
    exit 1
fi
[[ $EUID -eq 0 && $(hostname) == aurora-dx-test && $1 =~ ^sha256:[0-9a-f]{64}$ ]]
source_dir=$(cd -- "$(dirname -- "$0")" && pwd)
boot_id=$(cat /proc/sys/kernel/random/boot_id)
[[ "$boot_id" != "$2" ]]
printf 'Boot ID changed from %s to %s\n' "$2" "$boot_id"
bootc status --json | jq -e --arg expected "$1" '
    select(.status.booted.image.imageDigest == $expected
        and .status.booted.image.image.signature == "containerPolicy"
        and .status.staged == null
        and .status.rollbackQueued == false)
    | {booted:.status.booted.image,rollback:.status.rollback.image,rollbackQueued:.status.rollbackQueued}'
bash "$source_dir/effective-policy.sh"
[[ $(systemctl is-enabled bootc-fetch-apply-updates.timer || :) == disabled ]]
[[ $(systemctl is-active bootc-fetch-apply-updates.timer || :) == inactive ]]
