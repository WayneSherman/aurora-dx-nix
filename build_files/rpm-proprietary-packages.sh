#!/bin/bash

set -euo pipefail

verify_only=false
case "${1:-}" in
    "") (( $# == 0 )) || exit 2 ;;
    --verify-only) (( $# == 1 )) || exit 2; verify_only=true ;;
    *) printf 'Usage: %s [--verify-only]\n' "$0" >&2; exit 2 ;;
esac

workdir=$(mktemp -d)
trap 'rm -rf -- "$workdir"' EXIT
mkdir -m 0700 "$workdir/gpg"

download() {
    curl --proto '=https' --proto-redir '=https' --fail --location --silent --show-error \
        --retry 3 --connect-timeout 15 --max-time 300 --output "$2" "$1"
}

verified_rpm() {
    local package=$1 url=$2 key_url=$3 fingerprint=$4 expected_version=${5:-}
    local rpm_file="$workdir/$package.rpm" key="$workdir/$package.key"
    local rpmdb="$workdir/rpmdb-$package" primary

    download "$key_url" "$key"
    primary=$(gpg --homedir "$workdir/gpg" --batch --with-colons --show-keys "$key" |
        awk -F: '$1 == "pub" {primary=1; next} primary && $1 == "fpr" {print $10; primary=0}')
    if [[ "$primary" != "$fingerprint" ]]; then
        printf 'Unexpected signing key for %s: %s\n' "$package" "$primary" >&2
        return 1
    fi

    download "$url" "$rpm_file"
    mkdir "$rpmdb"
    rpmkeys --dbpath "$rpmdb" --import "$key"
    rpmkeys --dbpath "$rpmdb" --define '_pkgverify_level all' --checksig "$rpm_file"
    local identity version
    identity=$(rpm -qp --qf '%{NAME}.%{ARCH}' "$rpm_file" 2>/dev/null)
    version=$(rpm -qp --qf '%{VERSION}-%{RELEASE}' "$rpm_file" 2>/dev/null)
    if [[ "$identity" != "$package.x86_64" || ( -n "$expected_version" && "$version" != "$expected_version" ) ]]; then
        printf 'Unexpected RPM identity or version for %s: %s %s\n' "$package" "$identity" "$version" >&2
        return 1
    fi
    if $verify_only; then
        printf 'Verified %s %s; updater and payload metadata (no install):\n' "$identity" "$version"
        rpm -qpl "$rpm_file" | awk '
            /^\/(etc|usr\/lib)\/(yum.repos.d|cron[^/]*|systemd\/system)\// ||
            /^\/var\/opt\// || /^\/etc\/default\// || /^\/opt\/(google\/chrome|[^/]+)\/?$/ || /^\/usr\/bin\// {print}
        '
        rpm -qp --scripts "$rpm_file"
    fi
    verified_versions["$package"]="$version.x86_64"
    local checksum
    checksum=$(sha256sum "$rpm_file")
    jq -cn --arg name "$package" --arg version "$version.x86_64" --arg source "$url" \
        --arg sha256 "${checksum%% *}" --arg key "$fingerprint" \
        '{name:$name, version:$version, source:$source, sha256:$sha256, signing_key_fingerprint:$key}' \
        >> "$workdir/artifacts.jsonl"
}

declare -A verified_versions
bcompare_version=5.2.8-33052
zoom_version=7.3.0.7663-1

verified_rpm google-chrome-stable \
    https://dl.google.com/linux/direct/google-chrome-stable_current_x86_64.rpm \
    https://dl.google.com/linux/linux_signing_key.pub \
    EB4C1BFD4F042F6DDDCCEC917721F63BD38B4796
verified_rpm bcompare \
    "https://www.scootersoftware.com/files/bcompare-${bcompare_version%-*}.${bcompare_version##*-}.x86_64.rpm" \
    https://www.scootersoftware.com/RPM-GPG-KEY-scootersoftware \
    8484769E2BD4790BCFD3FD44EC34ED227AFAE3F2 "$bcompare_version"
verified_rpm zoom \
    "https://cdn.zoom.us/prod/${zoom_version%-*}/zoom_x86_64.rpm" \
    'https://zoom.us/linux/download/pubkey?version=6-7-5' \
    84C365D6CC9A4886CA926BCC4F2197399706AC24 "$zoom_version"

# PR checks authenticate and inspect downloads without installing packages or running scriptlets.
if $verify_only; then
    exit 0
fi

# RPM installs through the base image's /opt symlink before payload relocation.
if [[ -L /opt && $(realpath -m /opt) == /var/opt ]]; then
    mkdir -p /var/opt
fi

# Prevent the vendor scriptlets from configuring host package repositories.
mkdir -p /etc/default
printf 'repo_add_once="false"\nrepo_reenable_on_distupgrade="false"\n' > /etc/default/google-chrome
touch /etc/default/bcompare

# The three local inputs have already been checked in separate vendor keyrings.
dnf5 --repo=fedora,updates,updates-archive --setopt='*.pkg_gpgcheck=1' \
    --setopt='*.skip_if_unavailable=0' --setopt=localpkg_gpgcheck=0 \
    --setopt=install_weak_deps=0 --setopt="system_cachedir=$workdir/dnf-cache" -y install \
    "$workdir/google-chrome-stable.rpm" "$workdir/bcompare.rpm" "$workdir/zoom.rpm"
dnf5 history info last

rm -f /etc/cron.daily/google-chrome
[[ ! -e /etc/cron.daily/google-chrome && ! -L /etc/cron.daily/google-chrome ]]
# A disabled inherited vendor repository is harmless; an enabled one is not.
enabled_repos=$(dnf5 repo list --enabled)
if grep -Eiq '^[[:space:]]*(google-chrome|scootersoftware|bcompare|zoom)[^[:space:]]*[[:space:]]' <<<"$enabled_repos"; then
    printf 'An image-managed vendor RPM repository is enabled.\n' >&2
    exit 1
fi
printf 'PASS: Chrome cron updater absent and Chrome/Beyond Compare/Zoom repositories not enabled.\n'

# Preserve the vendors' /opt paths on bootc deployments with /opt in /var.
# tmpfiles creates only missing links, leaving any pre-existing local payload alone.
if [[ -L /opt && $(realpath -m /opt) == /var/opt ]]; then
    mkdir -p /usr/lib/opt/google
    mv -T /opt/google/chrome /usr/lib/opt/google/chrome
    mv -T /opt/zoom /usr/lib/opt/zoom
    rmdir --ignore-fail-on-non-empty /opt/google
    install -d /usr/lib/tmpfiles.d
    cat > /usr/lib/tmpfiles.d/aurora-dx-rpm-host-packages.conf <<'EOF'
L /var/opt/google/chrome - - - - /usr/lib/opt/google/chrome
L /var/opt/zoom - - - - /usr/lib/opt/zoom
EOF
    test -x /usr/lib/opt/google/chrome/google-chrome
    test -x /usr/lib/opt/zoom/ZoomLauncher
    for payload in /var/opt/google/chrome /var/opt/zoom; do
        if [[ -e "$payload" || -L "$payload" ]]; then
            printf 'Persistent vendor payload remains at %s.\n' "$payload" >&2
            exit 1
        fi
    done
    printf 'PASS: Chrome and Zoom payloads are image-backed, not stored in /var/opt.\n'
elif [[ -d /opt && ! -L /opt ]]; then
    test -x /usr/bin/google-chrome-stable
    test -x /usr/bin/zoom
else
    printf 'Unexpected /opt layout; cannot verify image-backed vendor payloads.\n' >&2
    exit 1
fi

for package in google-chrome-stable bcompare zoom; do
    [[ $(rpm -q --qf '%{VERSION}-%{RELEASE}.%{ARCH}' "$package") == "${verified_versions[$package]}" ]]
done
rpm -q google-chrome-stable bcompare zoom
test -x /usr/bin/bcompare
[[ $(realpath /usr/bin/bcompare) == /usr/* ]]
test -f /usr/share/applications/google-chrome.desktop
test -f /usr/share/applications/bcompare.desktop
test -f /usr/share/applications/Zoom.desktop

install -d /usr/share/aurora-dx-nix/build-inputs
jq -s . "$workdir/artifacts.jsonl" > /usr/share/aurora-dx-nix/build-inputs/vendor-rpms.json
