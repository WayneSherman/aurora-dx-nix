#!/bin/bash

set -euo pipefail

# Keep the base image's packages when they already satisfy these requirements.
packages=(
    gitk
    git-gui
    mpv
    remmina
    remmina-plugins-x2go
    remmina-plugins-secret
    Zim
    ghostscript
    rclone
    rsync
    nano
    tmux
    wireguard-tools
    virt-viewer
    gnupg2
    cryptsetup
    systemd-udev
)

missing=()
for package in "${packages[@]}"; do
    if ! rpm -q --quiet "$package"; then
        missing+=("$package")
    fi
done

if (( ${#missing[@]} )); then
    dnf5 --repo=fedora,updates,updates-archive --setopt='*.pkg_gpgcheck=1' \
        --setopt='*.skip_if_unavailable=0' --setopt=install_weak_deps=0 -y install "${missing[@]}"
    dnf5 history info last
fi

rpm -q "${packages[@]}"
for tool in /usr/bin/gpg /usr/sbin/cryptsetup /usr/bin/systemd-cryptenroll /usr/lib/systemd/systemd-cryptsetup; do
    test -x "$tool"
done

# Remmina treats stderr from PyHoca's feature probe as a failure. Scope the
# Fedora Python syntax-warning workaround to PyHoca and drop it when fixed.
pyhoca_diagnostics=$(mktemp)
trap 'rm -f -- "$pyhoca_diagnostics"' EXIT
probe_pyhoca() {
    if ! pyhoca-cli --list-cmdline-features >/dev/null 2>"$pyhoca_diagnostics"; then
        cat "$pyhoca_diagnostics" >&2
        return 1
    fi
}
probe_pyhoca
if grep -Fq 'SyntaxWarning:' "$pyhoca_diagnostics"; then
    [[ $(head -n 1 /usr/bin/pyhoca-cli) == '#! /usr/bin/python3 -sP' ]]
    sed -i '1c\#!/usr/bin/env -S /usr/bin/python3 -sP -Wignore::SyntaxWarning' /usr/bin/pyhoca-cli
    probe_pyhoca
fi
if [[ -s "$pyhoca_diagnostics" ]]; then
    cat "$pyhoca_diagnostics" >&2
    exit 1
fi
