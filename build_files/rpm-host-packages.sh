#!/bin/bash

set -euo pipefail

# Keep the base image's packages when they already satisfy these requirements.
packages=(
    gitk git-gui mpv remmina remmina-plugins-x2go Zim ghostscript
    rclone rsync nano tmux wireguard-tools virt-viewer
    gnupg2 cryptsetup systemd-udev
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
