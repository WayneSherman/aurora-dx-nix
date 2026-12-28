#!/bin/bash

set -euo pipefail

verify_only=false
case "${1:-}" in
    "") (( $# == 0 )) || exit 2 ;;
    --verify-only) (( $# == 1 )) || exit 2; verify_only=true ;;
    *) printf 'Usage: %s [--verify-only]\n' "$0" >&2; exit 2 ;;
esac

version=26.1120.50957-1.x86_64
workdir=$(mktemp -d)
trap 'rm -rf -- "$workdir"' EXIT
rpm_file="$workdir/chatgpt-$version.rpm"
rpm_url="https://persistent.oaistatic.com/codex-app-prod/linux/rpm/x86_64/chatgpt-$version.rpm"

curl --proto '=https' --proto-redir '=https' --fail --location --silent --show-error \
    --retry 3 --connect-timeout 15 --max-time 300 --output "$rpm_file" "$rpm_url"
# Verify the package against the owner-approved publisher key in an isolated keyring.
signing_key="$(dirname -- "${BASH_SOURCE[0]}")/openai-chatgpt-rpm.asc"
fingerprint=3BFA0E4AE8B8CC16A2D9BA684A3B4A566C4660E4
mkdir -m 0700 "$workdir/gpg" "$workdir/rpmdb"
primary=$(gpg --homedir "$workdir/gpg" --batch --with-colons --show-keys "$signing_key" |
    awk -F: '$1 == "pub" {p=1; next} p && $1 == "fpr" {print $10; p=0}')
[[ "$primary" == "$fingerprint" ]]
rpmkeys --dbpath "$workdir/rpmdb" --import "$signing_key"
rpmkeys --dbpath "$workdir/rpmdb" --define '_pkgverify_level all' --checksig "$rpm_file"

# Check package identity after verifying the signed download and before installing it.
identity=$(rpm -qp --qf '%{NAME} %{VERSION}-%{RELEASE}.%{ARCH}' "$rpm_file" 2>/dev/null)
if [[ "$identity" != "chatgpt $version" ]]; then
    printf 'Unexpected ChatGPT Desktop RPM identity: %s\n' "$identity" >&2
    exit 1
fi

# PR checks authenticate and inspect the RPM without installing it.
if $verify_only; then
    printf 'Verified %s; updater and payload metadata (no install):\n' "$identity"
    rpm -qpl "$rpm_file" | awk '
        /^\/(etc|usr\/lib)\/(yum.repos.d|cron[^/]*|systemd\/system)\// ||
        /^\/var\/opt\// || /^\/etc\/default\// || /^\/opt\/(google\/chrome|[^/]+)\/?$/ || /^\/usr\/bin\// {print}
    '
    rpm -qp --scripts "$rpm_file"
    exit 0
fi

checksum=$(sha256sum "$rpm_file")
dnf5 --repo=fedora,updates,updates-archive --setopt='*.pkg_gpgcheck=1' \
    --setopt='*.skip_if_unavailable=0' --setopt=localpkg_gpgcheck=0 -y install "$rpm_file"
dnf5 history info last

# The authenticated RPM ships this repository on fresh installation. Updates
# to image-managed ChatGPT Desktop must come from a rebuilt bootc image.
rm -f /etc/yum.repos.d/chatgpt.repo
[[ ! -e /etc/yum.repos.d/chatgpt.repo && ! -L /etc/yum.repos.d/chatgpt.repo ]]
enabled_repos=$(dnf5 repo list --enabled)
if grep -Eq '^[[:space:]]*openai-chatgpt[[:space:]]' <<<"$enabled_repos"; then
    printf 'The image-managed ChatGPT RPM repository is enabled.\n' >&2
    exit 1
fi
printf 'PASS: ChatGPT vendor repository removed and not enabled.\n'

[[ $(rpm -q --qf '%{VERSION}-%{RELEASE}.%{ARCH}' chatgpt) == "$version" ]]
test -x /usr/bin/chatgpt
[[ $(realpath /usr/bin/chatgpt) == /usr/* ]]
test -f /usr/share/applications/chatgpt.desktop

install -d /usr/share/aurora-dx-nix/build-inputs
jq -n --arg version "$version" --arg source "$rpm_url" --arg sha256 "${checksum%% *}" --arg key "$fingerprint" \
    '[{name:"chatgpt", version:$version, source:$source, sha256:$sha256, signing_key_fingerprint:$key}]' \
    > /usr/share/aurora-dx-nix/build-inputs/chatgpt.json
