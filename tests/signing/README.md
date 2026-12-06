# Image signature acceptance checks

Run these checks as root on the dedicated Aurora-DX test VM. Use the immutable candidate references from the accepted build records. Keep a known-good VM snapshot and use the project deployment runbook for owner approvals, reboots, and recovery.

- `effective-policy.sh` validates the current vendor policy, approved key, effective rootful discovery, deployed SELinux labels, and persistent `containerPolicy` mode. During migration, `--pre-migration` checks that the externally provisioned policy and discovery agree with the vendor configuration.
- `native-signature-checks.sh CANDIDATE` exercises signed public and private manifests and rejects wrong-key, mismatched-repository, and unsigned fixtures in a temporary OSTree store.
- `native-signature-checks.sh CANDIDATE --live-rejection OTHER_SIGNED_REF OTHER_SOURCE_TAG` also runs both forms of `bootc switch` and applicable `bootc upgrade` rejections against the live deployment interface. The VM must be `aurora-dx-test` with persistent `containerPolicy` mode and the update units quiescent. Start with an empty stage and use a signed alternate source revision whose manifest is absent from the VM’s live image store. Each attempt uses `--download-only` and verifies that staging remains empty after rejection. If the state changes unexpectedly, stop and follow the owner-approved recovery process.
- `stage-lifecycle-upgrade.sh BOOTED_SHA256 TARGET_SHA256 TARGET_SOURCE_TAG` checks that the CI tag resolves to the recorded digest before and after staging, then confirms the staged digest and `containerPolicy` setting. Reboot only after the checks pass.
- `verify-lifecycle-boot.sh EXPECTED_SHA256 PREVIOUS_BOOT_ID` confirms an actual reboot into the expected digest, an empty stage and rollback queue, preserved vendor trust and labels, and quiescent update units.

Disruptive checks require `uupd.timer`, `bootc-fetch-apply-updates.timer`, and `rpm-ostreed-automatic.timer` to be disabled and inactive. The three corresponding services and `uupd-manual.service` must be inactive. For controlled timer acceptance, exercise the selected inherited timer separately with the others stopped. In normal use, keep Aurora's `uupd.timer` enabled.

Use `effective-policy.sh` for controlled acceptance testing, trust maintenance, and diagnosis. It checks both the effective policy and the configured and booted enforcement mode.
