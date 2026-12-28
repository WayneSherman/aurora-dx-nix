#!/bin/bash
# Credential-free dependency PR verification on the checked-out merge result.
set -euo pipefail
base=${1:-}
if [[ -n "$base" ]]; then
    git cat-file -e "${base}^{commit}"
fi
changed() {
    [[ -z "$base" ]] || ! git diff --quiet "$base" HEAD -- "$@" \
        .github/workflows/nix-tests.yml tests/dependencies/
}

# Validate all workflow definitions on every run, including unchanged files.
/usr/bin/python3 tests/dependencies/workflow-pins.py

if changed Justfile; then
    mapfile -t refs < <(sed -n 's/^[[:space:]]*CHUNKAH_IMAGE="\([^"]*\)"$/\1/p' Justfile)
    [[ ${#refs[@]} == 1 && "${refs[0]}" =~ ^quay[.]io/coreos/chunkah:v[0-9]+[.][0-9]+[.][0-9]+@sha256:[0-9a-f]{64}$ ]]
    cosign verify --certificate-oidc-issuer https://token.actions.githubusercontent.com \
        --certificate-identity-regexp '^https://github\.com/coreos/chunkah/' "${refs[0]}" >/dev/null
    printf 'PASS: pinned Chunkah publisher signature\n'
fi

if changed .github/workflows/renovate.yml .github/renovate.json5; then
    bot=$(/usr/bin/python3 tests/dependencies/renovate-workflow.py)
    cosign verify --certificate-oidc-issuer https://token.actions.githubusercontent.com \
        --certificate-identity https://github.com/renovatebot/renovate/.github/workflows/build.yml@refs/heads/main \
        "${bot%%:*}@${bot##*@}" >/dev/null
    docker pull "$bot"
    docker run --rm --pull=never --network=none --cap-drop=ALL --security-opt=no-new-privileges \
        --entrypoint renovate-config-validator \
        --volume "$PWD/.github/renovate.json5:/tmp/renovate.json5:ro" "$bot" --no-global /tmp/renovate.json5
    printf 'PASS: Renovate guards, publisher signature and repository configuration\n'

    # Exercise the pinned runtime's native exit setting without credentials or remote access.
    scratch=$(mktemp -d)
    trap 'rm -rf -- "$scratch"' EXIT
    chmod 755 "$scratch"
    printf '{"enabledManagers":["not-a-renovate-manager"]}\n' > "$scratch/renovate.json"
    status=0
    docker run --rm --pull=never --network=none --cap-drop=ALL --security-opt=no-new-privileges \
        --entrypoint renovate --env RENOVATE_EXIT_CODE_FOR_ERRORS=true \
        --volume "$scratch:/fixture:ro" --workdir /fixture "$bot" --platform=local --dry-run=extract || status=$?
    [[ "$status" == 5 ]]
    printf 'PASS: invalid local repository configuration propagates exit 5\n'
fi

# The private installers are intentionally absent from main. Verify only the
# changed download declarations and their keys, without installing vendor RPMs.
if changed build_files/rpm-proprietary-packages.sh && [[ -f build_files/rpm-proprietary-packages.sh ]]; then
    bash build_files/rpm-proprietary-packages.sh --verify-only
fi
if changed build_files/chatgpt-desktop.sh build_files/openai-chatgpt-rpm.asc && [[ -f build_files/chatgpt-desktop.sh ]]; then
    bash build_files/chatgpt-desktop.sh --verify-only
fi
