#!/bin/bash

set -euo pipefail

version=26.1120.50957-1.x86_64
sha256=4a1c90f7a367e81976df535f286430606c69a2cb54b16244bda8722968070c28
workdir=$(mktemp -d)
trap 'rm -rf -- "$workdir"' EXIT
rpm_file="$workdir/chatgpt-$version.rpm"
rpm_url="https://persistent.oaistatic.com/codex-app-prod/linux/rpm/x86_64/chatgpt-$version.rpm"

curl --proto '=https' --proto-redir '=https' --fail --location --silent --show-error \
    --retry 3 --connect-timeout 15 --max-time 300 --output "$rpm_file" "$rpm_url"
printf '%s  %s\n' "$sha256" "$rpm_file" | sha256sum --check
# Check package identity after verifying the pinned download and before installing it.
identity=$(rpm -qp --qf '%{NAME} %{VERSION}-%{RELEASE}.%{ARCH}' "$rpm_file" 2>/dev/null)
if [[ "$identity" != "chatgpt $version" ]]; then
    printf 'Unexpected ChatGPT Desktop RPM identity: %s\n' "$identity" >&2
    exit 1
fi

dnf5 --repo=fedora,updates,updates-archive --setopt='*.pkg_gpgcheck=1' \
    --setopt='*.skip_if_unavailable=0' -y install "$rpm_file"
dnf5 history info last

[[ $(rpm -q --qf '%{VERSION}-%{RELEASE}.%{ARCH}' chatgpt) == "$version" ]]
test -x /usr/bin/chatgpt
test -f /usr/share/applications/chatgpt.desktop
