#!/bin/bash

# Install and verify the host RPMs required in both image streams.
# Stop the image build on command failures, unset variables or failed pipelines.
set -euo pipefail

# Required host packages
# Keep packages already provided by the Aurora-DX base image; install only
# those that are missing. List one package per line for easy maintenance.
# Commenting out a package removes it from this list, but does not uninstall
# inherited packages or dependencies or disable the independent checks below.
packages=(
    gitk
    git-gui
    mpv
    remmina
    remmina-plugins-rdp
    remmina-plugins-vnc
    remmina-plugins-spice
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

# Identify missing packages using the installed RPM database.
missing=()
for package in "${packages[@]}"; do
    if ! rpm -q --quiet "$package"; then
        missing+=("$package")
    fi
done

# Install missing packages only when needed.
# Restrict DNF to Fedora repositories, require RPM signature verification,
# fail if a selected repository is unavailable, and omit weak dependencies.
if (( ${#missing[@]} )); then
    dnf5 --repo=fedora,updates,updates-archive --setopt='*.pkg_gpgcheck=1' \
        --setopt='*.skip_if_unavailable=0' --setopt=install_weak_deps=0 -y install "${missing[@]}"
    # Record the installation transaction in the image build log.
    dnf5 history info last
fi

# Verify that every declared RPM is installed and log its installed version.
rpm -q "${packages[@]}"

# Verify that the required encryption and GnuPG executables are present
# and executable, independently of the package inventory check.
for tool in /usr/bin/gpg /usr/sbin/cryptsetup /usr/bin/systemd-cryptenroll /usr/lib/systemd/systemd-cryptsetup; do
    test -x "$tool"
done

# Remmina X2Go compatibility check and temporary workaround
# Remmina treats stderr from PyHoca's feature probe as a failure, even when
# PyHoca exits successfully. Scope the Fedora Python syntax-warning
# workaround to PyHoca and drop it when fixed upstream.

# Capture probe diagnostics separately and remove the temporary file on exit.
pyhoca_diagnostics=$(mktemp)
trap 'rm -f -- "$pyhoca_diagnostics"' EXIT
# Run the feature probe; report diagnostics and fail if the command fails.
probe_pyhoca() {
    if ! pyhoca-cli --list-cmdline-features >/dev/null 2>"$pyhoca_diagnostics"; then
        cat "$pyhoca_diagnostics" >&2
        return 1
    fi
}
# Check for Python syntax warnings before modifying the installed launcher.
probe_pyhoca
if grep -Fq 'SyntaxWarning:' "$pyhoca_diagnostics"; then
    # Require the expected original shebang before changing the launcher.
    [[ $(head -n 1 /usr/bin/pyhoca-cli) == '#! /usr/bin/python3 -sP' ]]
    # Suppress SyntaxWarning only for PyHoca, preserving its Python flags.
    sed -i '1c\#!/usr/bin/env -S /usr/bin/python3 -sP -Wignore::SyntaxWarning' /usr/bin/pyhoca-cli
    # Repeat the probe with the workaround applied.
    probe_pyhoca
fi

# Fail the build if any diagnostic output remains on stderr.
if [[ -s "$pyhoca_diagnostics" ]]; then
    cat "$pyhoca_diagnostics" >&2
    exit 1
fi
