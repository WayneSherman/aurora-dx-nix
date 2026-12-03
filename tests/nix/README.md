# Nix integration acceptance tests

Use [plan Section 6][plan] and the [approved implementation design][design] for acceptance.
These tests run against the installed OS in disposable x86-64 QCOW2 guests.
The read-only GitHub Actions job checks shell and Just sources and fetches and
evaluates the committed flake. It has no publication credentials or VM duties.

## Inputs and candidate checks

- Use the exact reviewed test source. Transfer this directory to the guest at a
  path readable by its test users, for example `/var/tmp/aurora-nix-acceptance`.
  Keep the directory root-owned. Use a disposable VM with its own administrator,
  network access to GitHub and cache.nixos.org, and console access for boot
  failures. The guest uses Fedora's Bash, jq, util-linux, systemd, RPM and SELinux
  tools. Use a separate QCOW2 clone for each destructive scenario.
- The fixture uses the Nixpkgs 26.05 channel with its initial lock taken verbatim
  from the [Home Manager release-26.05 lock][lock]. Only the Nixpkgs input is
  used. Renovate's Nix manager tracks subsequent updates. Require the
  **Check locked Nix fixture** check on dependency PRs and review the lock diff
  before merge. If the bot is unavailable, regenerate with
  `nix flake update nixpkgs` in this directory on an authorized Nix host and
  submit the real result for review. Tests forbid updating or writing the lock.
- In the authorized build environment, reuse `just check`, `just lint`, the
  pinned base verification in `build.yml`, the native `just build` and rechunk
  path, and the Containerfile's `bootc container lint`. Retain the DNF transaction
  and RPM NEVRA inventory from `build.sh`. Confirm approved repository origins,
  RPM signature enforcement, empty image-backed `/nix` with ownership/mode,
  no baked-in `/var/nix`, expected policy contexts, vendor config/units and
  offline enablement. Run the following against the exact built image before
  signing (and use the guest `boot` phase for the live unit transaction):

~~~sh
podman run --rm --entrypoint /usr/bin/systemd-analyze "$built_image" verify \
  /usr/lib/systemd/system/nix.mount \
  /usr/lib/systemd/system/nix-storage-prepare.service \
  /usr/lib/systemd/system/nix-daemon.socket \
  /usr/lib/systemd/system/nix-daemon.service
~~~

- The current publication job is main-only and uses operational aliases.
  Candidate publication needs the separately approved trusted-main path in
  the [implementation design][design] (Section 4 and G6). Build the selected reviewed
  commit without secrets, publish only a candidate-specific tag from the
  trusted signing job, and verify the resulting immutable digest with
  `cosign verify --new-bundle-format=false --key cosign.pub "$candidate"`.
  Record source and base revisions, RPM inventory, workflow run and attempt,
  registry digest and signature evidence. Review changes from the inspected
  Nix, systemd and SELinux inputs before relying on the previous findings.
  For compatibility testing, use two independently reviewed signed candidate
  digests with the intended Nix versions. Record the actual versions.
- Enforce the repository-scoped `sigstoreSigned` policy for the project and
  approved stock images. Use the [baseline trust setup][trust] for the project
  policy, key and discovery files. For rebase and update run
  `bootc switch --enforce-container-sigpolicy "$candidate"` (and the same for
  the second immutable digest), save staging output and reboot. Record the
  booted digest and `containerPolicy` mode from `bootc status --json` at each
  stage. Check for overrides in both installer and installed system policy.
  The independent Cosign result is additional evidence.

## QCOW2 guest setup

1. Use a fresh QCOW2 disk of at least 20 GiB for the fresh-install path and a
   separate stock or accepted-baseline QCOW2 guest for rebase. Use a compatible
   bootc stock deployment with a verified pinned recovery image. On rebase,
   prove `/var/nix` is absent and that no workstation setup has run before
   staging the candidate. Retain these preflight results.
2. Reuse the QCOW2 builder/launch tooling in `Justfile` or libvirt where it
   can install from the verified digest under the approved container policy.
   Record the exact builder digest and tooling versions. The inherited
   `build-disk.yml` uses `latest`. A disk produced by that default or a
   cached `output/qcow2/disk.qcow2` does not establish candidate provenance.
   If the builder cannot enforce the source and target policy, use native
   bootc installation into a fresh secondary QCOW2 disk attached to a
   disposable installer VM. Verify the disk's identity in the installer
   before writing it.
3. On the native path, use a signature-policy-enforced Podman pull of the
   reviewed digest, then run that exact local image with bootc's
   `install to-disk --target-imgref "$candidate" --enforce-container-sigpolicy
   --run-fetch-check` against the identified blank disk. Supply the approved
   policy, public key and registry discovery configuration in the installer
   context where bootc performs its fetch check and in the installed
   deployment before subsequent pulls. Bootc installs from the already pulled
   image, so capture both the enforced source pull and successful target check.
   Use UEFI and retain the console/install evidence. Check that the installed
   disk is bootable and that first boot of the new disk is the exact candidate.
   If the selected builder/install path cannot supply those inputs, record
   the fresh-install case as blocked.
4. On both paths, quiesce automatic operating-system updates, including
   `uupd.timer` and `bootc-fetch-apply-updates.timer` where installed. Use
   Aurora's existing control, inspect the actual installed timers, and save
   their state on each deployment. Preserve unrelated maintenance. Use
   the console or a distinct administrative SSH session for the checks.
   No fixture-user login or workstation configuration is needed to start Nix.

## Automated guest phases

Run commands like the following with approved immutable references assigned
to the shell variables. Run each successful path on its own disk. Save
stdout/stderr, exit status, guest identity and boot ID for every phase.
The script checks the booted digest and policy mode for each invocation.

~~~sh
guest_test=/var/tmp/aurora-nix-acceptance/vm-checks.sh
sudo bash "$guest_test" fresh "$candidate"
sudo bash "$guest_test" enroll "$candidate"
sudo bash "$guest_test" seed "$candidate"
sudo bash "$guest_test" direct "$candidate"
sudo bash "$guest_test" profile "$candidate"
sudo bash "$guest_test" relabel "$candidate"
~~~

| Checkpoint | Phases and required evidence |
| --- | --- |
| First boot on fresh install and rebase | Run `fresh` before using any Nix client or creating fixture users. It checks mount identity/writeability, root metadata, real boot ordering, socket state and native parents. The daemon is still inactive and the database is absent. Record the first boot ID. Then run `enroll` and `seed` on each disk. |
| Function and security | `seed` starts from an absent fixture path, uses zero local build jobs for the cache object, verifies its signature and forces a unique local derivation with an accessible host sentinel hidden from the builder. It enters the locked dev shell, executes Hello and records a profile and roots. `direct` repeats peer authorization with the socket unit stopped. `profile` exercises profile removal, root replacement/removal and rooted state after native GC. `relabel` tests an actual context repair through each path. |
| Reboot | Reboot and run `verify`. Assert a different boot ID. Check the store/database, profile and roots, IDs, labels, native shell behavior and effective authorization. |
| Nix-enabled update | Stage the second reviewed digest under the signature policy, verify staging and reboot. Run `verify` against the new digest before changes, then `write` to create a local build root and profile with the newer Nix. Reboot again and run `verify` against the new digest. |
| Nix-enabled rollback | Use native `bootc rollback`, reboot, and run `verify` against the original candidate. It checks that older Nix can read profiles and roots written by newer Nix. Run `profile` and exercise a local build again to verify older-version writes. Record database schema, RPM/Nix versions and observed supported limits. Leave an incompatible store intact for recovery. |
| Stock rollback and return | Return to the verified pinned stock deployment with native boot selection/rollback. Reboot and run `stock` with the expected stock digest. It checks preserved on-disk database, profile manifest, roots and store files via `/var/nix`. Boot the existing Nix deployment and run `verify`. In a separate stock-based clone with preserved state, do a new signature-enforced rebase and run `verify` after documented enrollment recovery if needed. Capture any deployment-specific `/etc`, identity or authorization differences before remediation. |

Use approved, separately enrolled test users only. `enroll` specifically
creates two new ordinary fixture accounts and enrolls only the allowed account
in `nix-users`. If group membership or numeric identities differ across an
update or stock return, retain the evidence and review before re-enrollment.
Check both `/etc/group` and `/usr/lib/group` and `getent`. Never repair retained
store ownership recursively. Record the booted and selected next deployment
before using native rollback, since only one rollback slot may be available
and the accepted stock deployment should remain pinned.

## Failure and recovery procedures

Quiesce Nix workloads first. Start each case from a fresh clone of a healthy
seeded guest snapshot. Save diagnostics before restoring the clone on failure.
These cases change mount or daemon state and can intentionally leave the
guest unable to use Nix if an assertion stops execution.

~~~sh
sudo bash "$guest_test" config "$candidate"
sudo bash "$guest_test" failure "$candidate" missing
# Repeat on separate clones with: stop file link dangling readonly init partial wrong
sudo bash "$guest_test" stage-bad-boot "$candidate"
sudo systemctl reboot
# After reboot, with the same image and guest_test value:
sudo bash "$guest_test" check-bad-boot "$candidate"
~~~

- `failure` checks explicit mount deactivation with active units, the
  image-backed directory's actual label and refusal of ordinary root writes,
  a masked mount, invalid backing path types, read-only backing, invalid native
  socket-directory initialization, backing-root attribute correction without
  changing store metadata, and identity detection for a wrong live bind mount.
  Each completed scenario restores the intended mount, creates required
  parents with vendor tmpfiles, and exercises authorized recovery with the
  original data. `stage-bad-boot` and `check-bad-boot` demonstrate boot and
  unrelated tmpfiles isolation with an invalid backing path spanning a reboot.
  A skipped socket must fail the normal readiness check.
- Also run a separate missing-socket-parent case: stop mount/activation units,
  start only `nix.mount`, move the socket parent to a side name on the same
  backing filesystem, and try socket and direct service activation
  independently. Save `ConditionResult` and journal evidence. Restore the
  original parent and recover with the two scoped native tmpfiles rules and
  socket start. If a unit starts despite the required initialization failure,
  record a design gate failure.
- Test actual unplanned mount disappearance from a separate seeded clone.
  Quiesce clients and builds, activate the daemon once, and issue ordinary
  `umount /nix` outside systemd. If it succeeds, wait for the systemd
  transaction and assert the service/socket stop and no workers remain.
  If it is busy, capture mount users and worker disposition. Use repeatable
  idle conditions or record the disappearance case unverified. Avoid forced
  and lazy unmounts. Confirm recovery via the scoped native tmpfiles rules
  and an authorized reconnection.
- `config` verifies an earlier conflicting local setting is overridden, a
  later restrictive change affects new daemon connections, and missing or
  invalid includes fail in both client and daemon. For the latter checks it
  uses a valid client configuration to reach the daemon and checks the daemon
  journal. In a deployment clone, make a harmless local `/etc/nix/nix.conf`
  change and an authorized narrow test-local SELinux file-context customization,
  then run update and rollback. Capture deployment-specific configuration,
  `semanage fcontext -l -C`, policy outcomes and actual labels. Check revoked
  membership before and after rollback from new processes; older `/etc/group`
  may restore it. Disposition conflicts and authorized re-enrollment before
  accepting the transition.
- Inspect mount/sysusers/tmpfiles ordering and daemon unit state with
  `systemctl cat`, `systemctl show` and `journalctl -b`. The script allows only
  the known UP-001 remount error in normal boots. Compare its log with the
  [baseline][baseline]. Use `auditctl -s` and
  `ausearch -m AVC,USER_AVC -ts boot -i` on every relevant boot and preserve
  audit coverage and any loss indicators. Review for unresolved Nix denials
  during cache, build, tool execution and relabel, and investigate other new
  failures. Review `systemctl list-timers --all` and Nix-related unit files for
  automatic store GC and self-upgrade. Confirm only the expected native
  seven-day scratch cleanup and normal unrelated maintenance. Keep SELinux
  enforcing throughout.

## Owner checks and acceptance record

- On a disposable VM with an actual fixture-user login, install the fixture
  tool into that user's default profile with `nix --store daemon profile add`
  and a pinned fixture path. In a fresh Bash login, a representative non-login
  terminal, and a KDE terminal, record `command -v hello`, run `hello`, and
  enter the locked fixture dev shell. Exercise the inherited vendor profile
  setup and document which session changes are required. On physical hardware
  use the owner-authorized account and remove the temporary test profile entry.
- After satisfactory VM results, the workstation owner boots the approved
  digest on the physical workstation and verifies `mokutil --sb-state`,
  `mokutil --test-key /etc/pki/akmods/certs/akmods-ublue.der`, the candidate
  kernel and required loaded modules, system/module logs, desktop and applicable
  baseline peripherals. Repeat on the supported update and rollback path.
  For existing enrolled LUKS2 installations, verify TPM2 + PIN unlocking and
  the existing independent recovery path without recording either secret.
  Record unenrolled/unencrypted cases according to their applicability.
- Report authored, passed, failed, deferred, unverified and not applicable
  separately. Record the source, signed digest(s), architecture and VM disk
  origin, Nix and policy versions, boot IDs, signature evidence, phase exit
  statuses/logs, inherited exceptions and the tested rollback range. Keep
  acceptance and owner sign-off in the design repository. Task 4 authors the
  procedures. Image build/signing, guest execution and hardware acceptance
  are later authorized stages.

[plan]: https://github.com/WayneSherman/aurora-dx-nix-design/blob/0b9b1bd7c72033bfa837c60b9fd0dadd45ed1238/plans/plan-nix-integration.md#6-test-authoring-and-execution
[design]: https://github.com/WayneSherman/aurora-dx-nix-design/blob/0b9b1bd7c72033bfa837c60b9fd0dadd45ed1238/architecture/nix-integration-implementation-design.md
[trust]: https://github.com/WayneSherman/aurora-dx-nix-design/blob/0b9b1bd7c72033bfa837c60b9fd0dadd45ed1238/development/tests/README.md
[baseline]: https://github.com/WayneSherman/aurora-dx-nix-design/blob/0b9b1bd7c72033bfa837c60b9fd0dadd45ed1238/development/tests/2026-11-30-baseline-acceptance.md
[lock]: https://github.com/nix-community/home-manager/blob/8427ce843886296bcba163ed3c6ed4368a676362/flake.lock
