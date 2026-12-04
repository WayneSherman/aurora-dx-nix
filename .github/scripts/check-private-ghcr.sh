#!/usr/bin/env bash
# Fail closed if GHCR does not explicitly deny anonymous access to the test package.
set -euo pipefail

if [[ $# != 1 || $1 != ghcr.io/waynesherman/aurora-dx-nix-test ]]; then
    echo 'Expected the private test package as the sole argument.' >&2
    exit 1
fi
image=$1
response=$(mktemp)
trap 'rm -f -- "$response"' EXIT

status=$(curl --disable --proto '=https' --silent --show-error --max-time 30 \
    --output "$response" --write-out '%{http_code}' --get \
    --data-urlencode 'service=ghcr.io' \
    --data-urlencode "scope=repository:${image#ghcr.io/}:pull" \
    https://ghcr.io/token)
case "$status" in
    401) expected=UNAUTHORIZED ;;
    403) expected=DENIED ;;
    *) expected= ;;
esac
if [[ -z $expected ]] || ! jq -e --arg code "$expected" '.errors[0].code == $code' "$response" >/dev/null; then
    printf 'Expected GHCR to deny anonymous pulls for %s (HTTP %s).\n' "$image" "$status" >&2
    exit 1
fi
printf 'GHCR denied anonymous pulls for %s (HTTP %s %s).\n' "$image" "$status" "$expected"
