#!/bin/bash

set -euo pipefail

# Called after the workflow has verified the signature on the pushed digest.
: "${IMAGE_NAME:?}" "${DEFAULT_TAG:?}" "${PUBLISH_IMAGE:?}" "${DIGEST:?}" "${BASE_IMAGE:?}" "${BUILD_STARTED_AT:?}"
: "${GITHUB_SHA:?}" "${GITHUB_REF_NAME:?}" "${GITHUB_STEP_SUMMARY:?}" "${GITHUB_WORKSPACE:?}"
: "${GITHUB_SERVER_URL:?}" "${GITHUB_REPOSITORY:?}" "${GITHUB_RUN_ID:?}" "${GITHUB_RUN_ATTEMPT:?}"
[[ "$DIGEST" =~ ^sha256:[0-9a-f]{64}$ ]]
[[ "$BASE_IMAGE" =~ ^ghcr[.]io/ublue-os/aurora-dx:stable@sha256:[0-9a-f]{64}$ ]]

subject="$PUBLISH_IMAGE@$DIGEST"
authfile="${DOCKER_CONFIG:-$HOME/.docker}/config.json"
artifact_type=application/vnd.aurora-dx-nix.build-record.v1+json
workdir=$(mktemp -d)
trap 'rm -rf -- "$workdir"' EXIT
cd "$workdir"

# All source-specific tags must resolve to the same digest that was signed.
read -r -a aliases <<< "${ALIAS_TAGS:?}"
source_tags=()
local_tag=
for tag in "${aliases[@]}"; do
    [[ "$tag" != "$DEFAULT_TAG" ]] || continue
    ref="$PUBLISH_IMAGE:$tag"
    if [[ $(skopeo inspect --authfile "$authfile" --no-tags --format '{{.Digest}}' "docker://$ref") != "$DIGEST" ]]; then
        printf 'Source tag did not resolve to the verified image: %s\n' "$ref" >&2
        exit 1
    fi
    source_tags+=("$ref")
    local_tag=${local_tag:-$tag}
done
(( ${#source_tags[@]} > 0 ))
jq -n '$ARGS.positional' --args "${source_tags[@]}" > source-tags.json

# Inventory the final local contents after rechunking, using the same local
# image that supplied the pushed tags. Tagging discards the local stream tag.
local_image="$IMAGE_NAME:$local_tag"
container=(podman run --rm --pull=never --network=none)
"${container[@]}" --entrypoint /usr/bin/rpm "$local_image" -qa \
    --qf '%{NAME}-%{EPOCHNUM}:%{VERSION}-%{RELEASE}.%{ARCH}\n' | LC_ALL=C sort > rpm-nevra.txt
test -s rpm-nevra.txt

case "$GITHUB_REF_NAME" in
    test-image)
        "${container[@]}" --entrypoint /usr/bin/cat "$local_image" \
            /usr/share/aurora-dx-nix/build-inputs/vendor-rpms.json \
            /usr/share/aurora-dx-nix/build-inputs/chatgpt.json |
            jq -es '
                add | select((map(.name) | sort) == ["bcompare", "chatgpt", "google-chrome-stable", "zoom"])
                | select(all(.[]; (.sha256 | test("^[a-f0-9]{64}$")) and
                    (.signing_key_fingerprint | test("^[A-F0-9]{40}$")) and
                    (.source | startswith("https://")) and (.version | length > 0)))
            ' > downloads.json
        ;;
    main) printf '[]\n' > downloads.json ;;
    *) exit 1 ;;
esac

# These are the pinned Actions from this source revision's publishing workflow.
awk '$1 == "uses:" {print $2}' "$GITHUB_WORKSPACE/.github/workflows/build.yml" |
    jq -nR '[inputs | select(length > 0)] | select(length > 0 and all(.[]; test("@[a-f0-9]{40}$")))'         > actions.json
test -s actions.json

jq -n \
    --arg source "$GITHUB_SHA" --arg branch "$GITHUB_REF_NAME" \
    --arg run "$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID/attempts/$GITHUB_RUN_ATTEMPT" \
    --arg start "$BUILD_STARTED_AT" --arg time "$(date -u +%FT%TZ)" --arg base "$BASE_IMAGE" --arg ref "$PUBLISH_IMAGE" --arg digest "$DIGEST" \
    --arg podman "$(podman --version)" --arg skopeo "$(skopeo --version)" --arg just "$(just --version)" \
    --arg cosign "$(cosign version)" --arg oras "$(oras version)" \
    --slurpfile tags source-tags.json --slurpfile downloads downloads.json --slurpfile actions actions.json \
    --rawfile inventory rpm-nevra.txt '{
        schema_version: 1,
        build: {source_commit:$source, source_branch:$branch, run_url:$run, started_at_utc:$start, recorded_at_utc:$time},
        inputs: {base_image:$base, base_signature_verified:true, downloaded_rpms:$downloads[0],
            actions:$actions[0], tools:{podman:$podman, skopeo:$skopeo, just:$just, cosign:$cosign, oras:$oras}},
        image: {repository:$ref, manifest_digest:$digest, signature_verified:true, source_tags:$tags[0]},
        rpm_nevra: ($inventory | split("\n") | map(select(length > 0)))
    }' > build-record.json

oras attach --registry-config "$authfile" --format json --artifact-type "$artifact_type" \
    "$subject" build-record.json:application/json > attachment.json
attachment=$(jq -er '.digest | select(test("^sha256:[a-f0-9]{64}$"))' attachment.json)
oras discover --registry-config "$authfile" --format json --artifact-type "$artifact_type" "$subject" |
    jq -e --arg attachment "$attachment" 'any(.referrers[]; .digest == $attachment)' > /dev/null
oras pull --registry-config "$authfile" -o retrieved "$PUBLISH_IMAGE@$attachment" > /dev/null
cmp -s build-record.json retrieved/build-record.json

if [[ "$GITHUB_REF_NAME" == test-image ]]; then
    printf '{}\n' > anonymous.json
    if oras manifest fetch --registry-config "$workdir/anonymous.json" \
        "$PUBLISH_IMAGE@$attachment" > /dev/null 2> anonymous.log; then
        printf 'Private build record was readable without authentication.\n' >&2
        exit 1
    fi
    if ! grep -Eiq 'unauthorized|denied|forbidden|401|403' anonymous.log; then
        printf 'Could not verify anonymous access was denied for the build record.\n' >&2
        exit 1
    fi
fi

printf '\nVerified build record: %s@%s\n' "$PUBLISH_IMAGE" "$attachment" >> "$GITHUB_STEP_SUMMARY"
