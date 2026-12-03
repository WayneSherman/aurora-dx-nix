#!/bin/bash

set -ouex pipefail

# Copy the contents of system_files/ of the git repo to /
cp -avf "/ctx/system_files"/. /

dnf5 --repo=fedora,updates,updates-archive --setopt=gpgcheck=1 \
    --setopt='*.skip_if_unavailable=0' -y install nix nix-daemon
dnf5 history info last

# The proprietary RPM is opt-in for private test builds.
case "${INSTALL_CHATGPT_DESKTOP:-0}" in
    0) ;;
    1)
        chatgpt_version=26.1120.50957-1.x86_64
        chatgpt_sha256=4a1c90f7a367e81976df535f286430606c69a2cb54b16244bda8722968070c28
        chatgpt_rpm="/tmp/chatgpt-${chatgpt_version}.rpm"
        curl --proto '=https' --proto-redir '=https' --fail --location \
            --silent --show-error --retry 3 --output "$chatgpt_rpm" \
            "https://persistent.oaistatic.com/codex-app-prod/linux/rpm/x86_64/${chatgpt_rpm##*/}"
        printf '%s  %s\n' "$chatgpt_sha256" "$chatgpt_rpm" | sha256sum --check
        dnf5 --repo=fedora,updates,updates-archive --setopt=gpgcheck=1 \
            --setopt='*.skip_if_unavailable=0' -y install "$chatgpt_rpm"
        dnf5 history info last
        test "$(rpm -q --qf '%{VERSION}-%{RELEASE}.%{ARCH}' chatgpt)" = "$chatgpt_version"
        test -x /usr/bin/chatgpt
        test -f /usr/share/applications/chatgpt.desktop
        ;;
    *)
        printf 'INSTALL_CHATGPT_DESKTOP must be 0 or 1\n' >&2
        exit 1
        ;;
esac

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
