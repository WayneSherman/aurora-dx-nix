#!/bin/bash

set -euo pipefail

die() {
    printf 'Flatpak defaults: %s\n' "$*" >&2
    exit 1
}

ublue=/usr/share/ublue-os
manifest="$ublue/homebrew/system-flatpaks.Brewfile"
dx_manifest="$ublue/homebrew/system-dx-flatpaks.Brewfile"
recipe="$ublue/just/system.just"
preinstall_service=/usr/lib/systemd/system/flatpak-preinstall.service
user_hook="$ublue/user-setup.hooks.d/40-flatpak.sh"

excluded=(
    org.deskflow.deskflow
    org.mozilla.thunderbird
    org.fcitx.Fcitx5
    org.fcitx.Fcitx5.Addon.Chewing
    org.fcitx.Fcitx5.Addon.ChineseAddons
    org.fcitx.Fcitx5.Addon.Hangul
    org.fcitx.Fcitx5.Addon.Mozc
    org.fcitx.Fcitx5.Addon.Unikey
    org.fkoehler.KTailctl
)

for file in "$manifest" "$dx_manifest" "$recipe" "$preinstall_service" "$user_hook"; do
    [[ -f "$file" && ! -L "$file" ]] || die "expected Aurora file missing or not a regular file: $file"
done

for brewfile in "$manifest" "$dx_manifest"; do
    # Match the literal Just recipe, including its administrator override.
    # shellcheck disable=SC2016
    grep -Fq 'brew bundle --file="${TARGET_FLATPAK_FILE:-'"$brewfile"'}"' "$recipe" ||
        die "review the inherited Brewfile consumer in $recipe"
done

grep -Fxq 'ExecStart=/usr/bin/flatpak preinstall -y' "$preinstall_service" ||
    die "review the inherited provisioning command in $preinstall_service"

if grep -nEv '^[[:blank:]]*(#.*)?$|^flatpak "[[:alnum:]_.-]+"$' "$manifest"; then
    die "review the inherited format of $manifest"
else
    [[ $? == 1 ]] || die "could not inspect $manifest"
fi

excluded_patterns=()
for id in "${excluded[@]}"; do
    [[ "$(grep -Fxc "flatpak \"$id\"" "$manifest")" == 1 ]] ||
        die "expected exactly one declaration of $id in $manifest"
    excluded_patterns+=("${id//./\\.}")
done
printf -v excluded_pattern '%s|' "${excluded_patterns[@]}"
excluded_pattern=${excluded_pattern%|}

# A new default source needs review before this build can proceed.
shopt -s nullglob
for file in "$ublue"/homebrew/system*.Brewfile \
    "$ublue"/{privileged,user}-setup.hooks.d/*.sh \
    /{usr/share,usr/etc,etc}/flatpak/preinstall.d/*.preinstall; do
    [[ "$file" != "$manifest" && "$file" != "$user_hook" ]] || continue
    if grep -nHE "(^|[^[:alnum:]_.-])(${excluded_pattern})([^[:alnum:]_.-]|$)" "$file"; then
        die "review the additional default or setup reference in $file"
    else
        [[ $? == 1 ]] || die "could not inspect $file"
    fi
done

# Limit the edit to the reviewed Fcitx migration block, including its call.
migration='/^# https:\/\/github\.com\/ublue-os\/aurora\/issues\/3038$/,/^migrate_fcitx$/'
migration_hash=$(sed -n "${migration}p" "$user_hook" | sha256sum)
[[ "${migration_hash%% *}" == 4f5e1941d5a64c6106f1d437d07aa5f247935a1d0ae1d902c550bdd0bfea5703 ]] ||
    die "review the inherited Fcitx migration block in $user_hook"

remaining_hook=$(sed "${migration}d" "$user_hook")
if grep -in 'fcitx' <<< "$remaining_hook"; then
    die "review the additional Fcitx references in $user_hook"
fi

sed -Ei "/^flatpak \"(${excluded_pattern})\"$/d" "$manifest"
sed -i "${migration}d" "$user_hook"
bash -n "$user_hook"
printf 'Flatpak defaults: removed %d entries and the Fcitx migration hook.\n' "${#excluded[@]}"

# Publish the same exclusion list for explicit migration cleanup.
install -d -m 0755 "$ublue/aurora-dx-nix"
printf '%s\n' "${excluded[@]}" > "$ublue/aurora-dx-nix/excluded-flatpaks.txt"
chmod 0644 "$ublue/aurora-dx-nix/excluded-flatpaks.txt"
