#!/bin/bash

# Stage one signed lifecycle test update via a CI source tag. The expected
# immutable digest is a separate guard, and the caller controls the reboot.
set -euo pipefail
if (( $# != 3 )); then
    printf 'Usage: stage-lifecycle-upgrade.sh BOOTED_SHA256 TARGET_SHA256 TARGET_SOURCE_TAG\n' >&2
    exit 1
fi
[[ $EUID -eq 0 && $(hostname) == aurora-dx-test ]]
before=$1
expected=$2
tag=$3
[[ "$before" =~ ^sha256:[0-9a-f]{64}$ && "$expected" =~ ^sha256:[0-9a-f]{64}$ ]]
[[ "$before" != "$expected" && "$tag" =~ ^test-([0-9]{8}-)?[0-9a-f]{40}$ ]]
source_dir=$(cd -- "$(dirname -- "$0")" && pwd)
image=ghcr.io/waynesherman/aurora-dx-nix-test
authfile=/etc/ostree/auth.json
policy_check="$source_dir/effective-policy.sh"

bootc status --json | jq -e --arg before "$before" '
  .status.booted.image.imageDigest == $before
  and .status.booted.image.image.signature == "containerPolicy"
  and .status.staged == null and .status.rollbackQueued == false
' >/dev/null
bash "$policy_check"
bash "$source_dir/require-paused-updates.sh"

manifest_digest() {
    skopeo inspect --raw --authfile "$authfile" "docker://$image:$tag" | sha256sum | cut -d ' ' -f1
}
[[ "sha256:$(manifest_digest)" == "$expected" ]]
printf 'Boot ID before stage %s\n' "$(cat /proc/sys/kernel/random/boot_id)"
printf 'Source tag %s resolves to %s\n' "$tag" "$expected"
bootc upgrade --tag "$tag"
bootc status --json | jq -e --arg expected "$expected" --arg before "$before" --arg ref "$image:$tag" '
  select(.status.booted.image.imageDigest == $before and .status.staged.image.imageDigest == $expected
    and .status.staged.image.image.image == $ref and .status.staged.image.image.signature == "containerPolicy"
    and .status.rollbackQueued == false)
  | {booted:.status.booted.image,staged:.status.staged.image,rollbackQueued:.status.rollbackQueued}'
[[ "sha256:$(manifest_digest)" == "$expected" ]]
printf 'PASS signed upgrade staged %s with containerPolicy\n' "$expected"
