#!/bin/bash

# Run only before controlled tests that need exclusive access to deployments.
set -euo pipefail
for timer in uupd.timer bootc-fetch-apply-updates.timer rpm-ostreed-automatic.timer; do
    if [[ $(systemctl is-enabled "$timer" || :) != disabled || $(systemctl is-active "$timer" || :) != inactive ]]; then
        printf 'Controlled deployment checks require %s to be disabled and inactive.\n' "$timer" >&2
        exit 1
    fi
done
for service in uupd.service uupd-manual.service bootc-fetch-apply-updates.service rpm-ostreed-automatic.service; do
    if ! status=$(systemctl show --all -p ActiveState -p MainPID -p ControlPID "$service") ||
        ! grep -Fxq 'MainPID=0' <<<"$status" || ! grep -Fxq 'ControlPID=0' <<<"$status" ||
        ! grep -Exq 'ActiveState=(inactive|failed)' <<<"$status"; then
        printf 'Controlled deployment checks require %s to be stopped (inactive or failed).\n' "$service" >&2
        exit 1
    fi
    if grep -Fxq 'ActiveState=failed' <<<"$status"; then
        printf 'Update service %s is failed but stopped. Review its failure with systemctl status.\n' "$service" >&2
    fi
done
