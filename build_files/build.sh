#!/bin/bash

set -ouex pipefail

# Copy the contents of system_files/ of the git repo to /
cp -avf "/ctx/system_files"/. /

# Configure default wallpapers
bash /ctx/wallpapers.sh

# Install and configure nix
bash /ctx/nix.sh

# Install ChatGPT Desktop (only in branch test-image)
if [[ -f /ctx/chatgpt-desktop.sh ]]; then
    bash /ctx/chatgpt-desktop.sh
fi

# Install and validate repository-specific image trust
bash /ctx/signing.sh

printf 'Installed RPM inventory (NEVRA)\n'
rpm -qa --qf '%{NAME}-%{EPOCHNUM}:%{VERSION}-%{RELEASE}.%{ARCH}\n' | LC_ALL=C sort
