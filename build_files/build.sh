#!/bin/bash

set -ouex pipefail

# Copy the contents of system_files/ of the git repo to /
cp -avf "/ctx/system_files"/. /

# Remove excluded default Flatpaks
bash /ctx/remove-flatpaks.sh

# Configure default wallpapers
bash /ctx/wallpapers.sh

# Install and configure nix
bash /ctx/nix.sh

# Install required host RPMs
bash /ctx/rpm-host-packages.sh

# Install proprietary host RPMs (only in branch test-image)
if [[ -f /ctx/rpm-proprietary-packages.sh ]]; then
    bash /ctx/rpm-proprietary-packages.sh
fi

# Install ChatGPT Desktop (only in branch test-image)
if [[ -f /ctx/chatgpt-desktop.sh ]]; then
    bash /ctx/chatgpt-desktop.sh
fi

# Install and validate repository-specific image trust
bash /ctx/signing.sh

printf 'Installed RPM inventory (NEVRA)\n'
rpm -qa --qf '%{NAME}-%{EPOCHNUM}:%{VERSION}-%{RELEASE}.%{ARCH}\n' | LC_ALL=C sort
