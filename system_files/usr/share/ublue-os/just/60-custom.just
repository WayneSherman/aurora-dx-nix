# Set up repository access and apply workstation configuration as the primary user.
[positional-arguments]
workstation-bootstrap branch='main':
    @/usr/libexec/aurora-dx-nix/workstation-bootstrap "$1"

# Explicitly validate and remove redundant local project image trust overrides.
migrate-image-trust:
    #!/usr/bin/bash
    set -euo pipefail
    for timer in uupd.timer bootc-fetch-apply-updates.timer rpm-ostreed-automatic.timer; do
        if [[ $(systemctl is-enabled "$timer" || :) != disabled || $(systemctl is-active "$timer" || :) != inactive ]]; then
            printf 'Suspend automatic OS updates before migration: %s must be disabled and inactive.\n' "$timer" >&2
            exit 1
        fi
    done
    for service in uupd.service uupd-manual.service bootc-fetch-apply-updates.service rpm-ostreed-automatic.service; do
        if [[ $(systemctl is-active "$service" || :) != inactive ]]; then
            printf 'Wait for %s to become inactive before migration.\n' "$service" >&2
            exit 1
        fi
    done
    sudo -H /usr/bin/bash /usr/libexec/aurora-dx-nix/prepare-project-image-trust.sh --migrate
