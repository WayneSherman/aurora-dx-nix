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
    if [[ $(systemctl is-active "$service" || :) != inactive ]]; then
        printf 'Controlled deployment checks require %s to be inactive.\n' "$service" >&2
        exit 1
    fi
done
