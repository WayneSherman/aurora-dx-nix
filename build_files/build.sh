#!/bin/bash

set -ouex pipefail

# Copy the contents of system_files/ of the git repo to /
cp -avf "/ctx/system_files"/. /

# Install and configure components.
bash /ctx/nix.sh

if [[ -f /ctx/chatgpt-desktop.sh ]]; then
    bash /ctx/chatgpt-desktop.sh
fi

printf 'Installed RPM inventory (NEVRA)\n'
rpm -qa --qf '%{NAME}-%{EPOCHNUM}:%{VERSION}-%{RELEASE}.%{ARCH}\n' | LC_ALL=C sort
