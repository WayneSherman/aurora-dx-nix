#!/bin/bash

# Manifest-only signature tests. Uses a disposable OSTree store, a private copy
# of the effective policy, and an unsigned fixture served on loopback.
set -euo pipefail
if (( EUID != 0 )) || [[ "${1-}" != ghcr.io/waynesherman/aurora-dx-nix-test@sha256:* ]]; then
    printf 'Usage: run as root with the approved private candidate digest.\n' >&2
    exit 1
fi
if (( $# != 1 )) && { (( $# != 4 )) || [[ $2 != --live-rejection ]]; }; then
    printf 'Usage: native-signature-checks.sh CANDIDATE [--live-rejection OTHER_SIGNED_REF OTHER_SOURCE_TAG]\n' >&2
    exit 1
fi
# Only the dedicated VM with enforcement active and unattended updates stopped
# may run tests against the live deployment interface.
if [[ "${2-}" == --live-rejection ]]; then
    if [[ $(hostname) != aurora-dx-test ]]; then
        printf 'Live rejection checks require aurora-dx-test.\n' >&2
        exit 1
    fi
    if ! bootc status --json | jq -e '
        .spec.image.signature == "containerPolicy"
        and .status.booted.image.image.signature == "containerPolicy"
    ' >/dev/null; then
        printf 'Live rejection checks require booted and configured containerPolicy mode.\n' >&2
        exit 1
    fi
    timer=bootc-fetch-apply-updates.timer
    if [[ $(systemctl is-enabled "$timer" || :) != disabled || $(systemctl is-active "$timer" || :) != inactive ]]; then
        printf 'Live rejection checks require %s to be disabled and inactive.\n' "$timer" >&2
        exit 1
    fi
fi
exec unshare --mount --propagation private bash -s -- "$@" <<'TEST'
set -euo pipefail

candidate=$1
live=${2-}
other_signed=${3-}
other_tag=${4-}
private=ghcr.io/waynesherman/aurora-dx-nix-test
public=ghcr.io/waynesherman/aurora-dx-nix
production="$public@sha256:4e6dade581fd483936cb2697255c0ba160e74f65374c03bdb1ac85d684e14455"
auth=/etc/ostree/auth.json
work=$(mktemp -d)
server=
cleanup() {
    if [[ -n "$server" ]]; then kill "$server" 2>/dev/null || :; fi
    rm -rf -- "$work"
}
trap cleanup EXIT

mkdir "$work/etc-containers"
cp -a /etc/containers/. "$work/etc-containers/"
mount --bind "$work/etc-containers" /etc/containers
if [[ -f /etc/containers/policy.json ]]; then
    cp /etc/containers/policy.json "$work/approved-policy.json"
else
    cp /usr/share/containers/policy.json "$work/approved-policy.json"
fi
cp "$work/approved-policy.json" /etc/containers/policy.json
export XDG_CONFIG_HOME="$work/xdg"
unset CONTAINERS_POLICY_JSON CONTAINERS_REGISTRIES_CONF

probe() {
    local mode=$1 label=$2 ref=$3 auth_option=$4 expected=${5-}
    local store="$work/$label" rc=0
    local args=(--auth-anonymous)
    if [[ $auth_option == private ]]; then args=(--authfile "$auth"); fi
    mkdir "$store"
    ostree --repo="$store/repo" init --mode=bare
    timeout 40s bootc internals ostree-ext container image pull --quiet \
        "${args[@]}" --check "$store/manifest" "$store/repo" "ostree-image-signed:docker://$ref" \
        > "$store/result" 2>&1 || rc=$?
    if [[ $mode == accept ]]; then
        [[ $rc -eq 0 && -s "$store/manifest" ]] || { cat "$store/result" >&2; return 1; }
        printf 'PASS %s accepted %s\n' "$label" "$ref"
        return
    fi
    if [[ $rc -eq 0 || $rc -eq 124 || -e "$store/manifest" ]] || ! grep -Eqi -- "$expected" "$store/result"; then
        printf 'FAIL %s did not produce the expected signature rejection (exit %s)\n' "$label" "$rc" >&2
        cat "$store/result" >&2
        return 1
    fi
    printf 'PASS %s rejected %s (exit %s)\n' "$label" "$ref" "$rc"
    cat "$store/result"
}

live_reject() {
    local label=$1 expected=$2 rc=0 before after
    shift 2
    before=$(bootc status --json | jq -ce '
      select(.status.staged == null and .status.rollbackQueued == false)
      | {booted:.status.booted.image.imageDigest,staged:.status.staged,rollbackQueued:.status.rollbackQueued}')
    timeout 45s "$@" > "$work/$label.log" 2>&1 || rc=$?
    after=$(bootc status --json | jq -c '{booted:.status.booted.image.imageDigest,staged:.status.staged,rollbackQueued:.status.rollbackQueued}')
    cat "$work/$label.log"
    if [[ "$before" != "$after" || $rc -eq 0 || $rc -eq 124 ]] ||
        ! grep -Eqi -- "$expected" "$work/$label.log"; then
        printf 'FAIL live case %s (exit %s), state %s\n' "$label" "$rc" "$after" >&2
        return 1
    fi
    printf 'PASS live %s rejected (exit %s); stage remains empty\n' "$label" "$rc"
}

live_switches() {
    local label=$1 ref=$2 expected=$3
    live_reject "$label-with-flag" "$expected" bootc switch --download-only --enforce-container-sigpolicy "$ref"
    live_reject "$label-without-flag" "$expected" bootc switch --download-only "$ref"
}

probe accept private-signed "$candidate" private
probe accept production-signed "$production" anonymous

jq --arg repo "$private" \
    '.transports.docker[$repo][0].keyPath = "/usr/lib/pki/containers/ublue-os.pub"' \
    "$work/approved-policy.json" > /etc/containers/policy.json
probe reject wrong-key "$candidate" private 'cryptographic signature verification failed|invalid signature'
if [[ "$live" == --live-rejection ]]; then
    [[ "$other_signed" == "$private@sha256:"* && "$other_signed" != "$candidate" && "$other_tag" == test-* ]]
    live_switches wrong-key "$other_signed" 'cryptographic signature verification failed|invalid signature'
    live_reject upgrade-wrong-key 'cryptographic signature verification failed|invalid signature' \
        bootc upgrade --download-only --tag "$other_tag"
fi
cp "$work/approved-policy.json" /etc/containers/policy.json

# Pull real production bytes under a logical test-repository reference. The
# trusted key still verifies the signature, but matchRepository must reject it.
printf '[[registry]]\nprefix = "%s"\nlocation = "%s"\n' "$private" "$public" > "$work/mismatch.conf"
CONTAINERS_REGISTRIES_CONF="$work/mismatch.conf" probe reject repository-mismatch \
    "$private@${production#*@}" anonymous 'signature.*(identity|repository)|rejected.*(identity|repository)'
if [[ "$live" == --live-rejection ]]; then
    CONTAINERS_REGISTRIES_CONF="$work/mismatch.conf" live_switches repository-mismatch \
        "$private@${production#*@}" 'signature.*(identity|repository)|rejected.*(identity|repository)'
fi

# A small unsigned OCI manifest and its matching config need no image layers.
# The registry does not serve or synthesize any signature attachments.
python3 -I -u - "$work/fixture" > "$work/server.log" 2>&1 <<'PYTHON' &
import hashlib
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
from pathlib import Path
import sys

config = b'{"architecture":"amd64","os":"linux","rootfs":{"type":"layers","diff_ids":[]}}'
config_digest = "sha256:" + hashlib.sha256(config).hexdigest()
manifest_type = "application/vnd.oci.image.manifest.v1+json"
manifest = json.dumps({
    "schemaVersion": 2,
    "mediaType": manifest_type,
    "config": {"mediaType": "application/vnd.oci.image.config.v1+json",
               "digest": config_digest, "size": len(config)},
    "layers": [],
}, separators=(",", ":")).encode()
digest = "sha256:" + hashlib.sha256(manifest).hexdigest()


class Registry(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/v2/":
            self.reply(200, "application/json", b"{}")
        elif self.path in {"/v2/unsigned/manifests/" + digest, "/v2/unsigned/manifests/signature-step4-unsigned"}:
            self.reply(200, manifest_type, manifest, digest)
        elif self.path == "/v2/unsigned/blobs/" + config_digest:
            self.reply(200, "application/octet-stream", config, config_digest)
        else:
            self.reply(404, "application/json", b'{"errors":[{"code":"MANIFEST_UNKNOWN"}]}')

    def reply(self, status, content_type, body, content_digest=None):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Docker-Distribution-API-Version", "registry/2.0")
        self.send_header("Content-Length", str(len(body)))
        if content_digest:
            self.send_header("Docker-Content-Digest", content_digest)
        self.end_headers()
        self.wfile.write(body)


with HTTPServer(("127.0.0.1", 0), Registry) as server:
    Path(sys.argv[1]).write_text(f"{server.server_port} {digest}\n")
    server.serve_forever()
PYTHON
server=$!
for _ in {1..50}; do
    if [[ -s "$work/fixture" ]]; then break; fi
    kill -0 "$server" || { cat "$work/server.log" >&2; exit 1; }
    sleep 0.1
done
read -r port unsigned_digest < "$work/fixture"
skopeo --command-timeout 10s inspect --raw --no-creds --tls-verify=false "docker://127.0.0.1:$port/unsigned@$unsigned_digest" |
    sha256sum | awk -v expected="${unsigned_digest#sha256:}" '$1 == expected {ok=1} END {exit !ok}'
printf '[[registry]]\nprefix = "%s"\nlocation = "127.0.0.1:%s/unsigned"\ninsecure = true\n' "$private" "$port" > "$work/unsigned.conf"
CONTAINERS_REGISTRIES_CONF="$work/unsigned.conf" probe reject unsigned \
    "$private@$unsigned_digest" anonymous 'signature was required, but no signature exists'
if [[ "$live" == --live-rejection ]]; then
    CONTAINERS_REGISTRIES_CONF="$work/unsigned.conf" live_switches unsigned \
        "$private@$unsigned_digest" 'signature was required, but no signature exists'
    CONTAINERS_REGISTRIES_CONF="$work/unsigned.conf" live_reject upgrade-unsigned \
        'signature was required, but no signature exists' bootc upgrade --download-only --tag signature-step4-unsigned
fi
TEST
