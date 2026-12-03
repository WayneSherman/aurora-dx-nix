#!/bin/bash

set -ouex pipefail

# Copy the contents of system_files/ of the git repo to /
cp -avf "/ctx/system_files"/. /

dnf5 --repo=fedora,updates,updates-archive --setopt=gpgcheck=1 \
    --setopt='*.skip_if_unavailable=0' -y install nix nix-daemon
dnf5 history info last

if [[ -f /ctx/chatgpt-desktop.sh ]]; then
    bash /ctx/chatgpt-desktop.sh
fi

printf 'Installed RPM inventory (NEVRA)\n'
rpm -qa --qf '%{NAME}-%{EPOCHNUM}:%{VERSION}-%{RELEASE}.%{ARCH}\n' | LC_ALL=C sort
/usr/bin/busybox sh -c 'true'

# Keep the RPM-owned directories under the image-backed mountpoint empty of state.
test ! -L /nix
install -d -o root -g root -m 0755 /nix
test "$(stat -c '%u:%g %a' /nix)" = '0:0 755'
nix_payload=$(find /nix -mindepth 1 ! -type d -print -quit)
store_payload=$(find /nix/store -mindepth 1 -print -quit)
test -z "$nix_payload"
test -z "$store_payload"
test ! -e /var/nix
test ! -L /var/nix

vendor_config=/etc/nix/nix.conf
policy_file=/usr/share/aurora-dx-nix/nix-policy.conf
policy_include="include $policy_file"
test -f "$vendor_config"
test ! -L "$vendor_config"
if ! grep -Fxq "$policy_include" "$vendor_config"; then
    printf '\n%s\n' "$policy_include" >> "$vendor_config"
fi
test "$(grep -Fxc "$policy_include" "$vendor_config")" = 1
test "$(tail -n 1 "$vendor_config")" = "$policy_include"
for config in "$vendor_config" "$policy_file"; do
    test "$(stat -c '%u:%g %a' "$config")" = '0:0 644'
done

# Use the persistent backing path's contexts for the bind mount alias as well.
semanage fcontext -N -a -e /var/nix /nix
nix_context=$(matchpathcon -n /nix)
backing_context=$(matchpathcon -n -m dir /var/nix)
test "$nix_context" = "$backing_context"

systemctl --root=/ enable nix.mount nix-daemon.socket
test "$(systemctl --root=/ is-enabled nix.mount)" = enabled
test "$(systemctl --root=/ is-enabled nix-daemon.socket)" = enabled
test "$(systemctl --root=/ is-enabled nix-daemon.service || :)" = disabled
