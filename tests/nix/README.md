# Nix integration acceptance tests

Use [plan Section 6][plan] and the [approved implementation design][design] for acceptance.
Run the guest checks against the installed OS on the dedicated x86-64 Proxmox
`aurora-dx-test` VM. Use vm snapshots for repeatable starting points.
The read-only GitHub Actions job checks shell and Just sources and fetches and
evaluates the committed flake. It has no publication credentials or VM duties.

## Inputs and candidate checks

- Use the exact reviewed test source. Transfer this directory to the guest at a
  path readable by its test users, for example `/var/tmp/aurora-nix-acceptance`.
  Keep the directory root-owned. Use the dedicated test VM with its own administrator,
  network access to GitHub and cache.nixos.org, and console access for boot
  failures. The guest uses Fedora's Bash, jq, util-linux, coreutils, iproute,
  systemd, RPM and SELinux tools. Restore the appropriate clean vm snapshot before each disruptive scenario.
- The fixture uses the Nixpkgs 26.05 channel with its initial lock taken verbatim
  from the [Home Manager release-26.05 lock][lock]. Only the Nixpkgs input is
  used. Keep the fixture pinned; Renovate does not maintain it. Require the
  **Check locked Nix fixture** check on fixture changes and review the lock diff
  before merge. When compatibility or Nix integration work warrants a refresh, regenerate with
  `nix flake update nixpkgs` in this directory on an authorized Nix host and
  submit the real result for review. Tests forbid updating or writing the lock.
- In the authorized build environment, reuse `just check`, `just lint`, the
  pinned base verification in `build.yml`, the native `just build` and rechunk
  path, and the Containerfile's `bootc container lint`. Retain the DNF transaction
  and RPM NEVRA inventory from `build.sh`. Confirm approved repository origins,
  RPM signature enforcement, image-backed `/nix` empty of mutable state (retain
  the RPM-owned directory skeleton), correct ownership/mode,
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

- The owner integrates the reviewed revision into protected `test-image`.
  GitHub Actions builds it, publishes a source-specific test tag in the private
  `ghcr.io/waynesherman/aurora-dx-nix-test` package, signs and verifies the
  digest, and advances `:test` only after verification.
  Independently verify the immutable reference with the established public key
  using `cosign verify --new-bundle-format=false --key cosign.pub "$candidate"`.
  Record the source and base revisions, RPM inventory, workflow run and
  attempt, registry digest and signature evidence. Use the digest for
  acceptance. For compatibility testing, use two reviewed, independently
  verified digests with the intended Nix versions and record their actual
  versions.
- Follow the [project test runbook][trust] to preview and apply
  `prepare-test-workstation.sh` with the trusted project public key and verified
  digest. The script configures the repository-scoped signature policy and
  signature discovery for both project packages; do not extend them manually.
  Follow the [standard private registry authentication procedure][auth] and
  verify authenticated access before switching. Confirm pinned stock recovery,
  disabled automatic updates and no competing staged deployment. Use
  `bootc switch --enforce-container-sigpolicy "$candidate"` for the initial
  switch and repeat with the second immutable digest for update tests.
  Save staging output and reboot. Record the booted digest and
  `containerPolicy` mode from `bootc status --json` at each stage.

## Proxmox guest setup

1. Start with the existing Proxmox `aurora-dx-test` guest on an approved
   stock or accepted baseline deployment. Confirm vm snapshot support, console access and the pinned stock recovery deployment.
   Confirm `/var/nix` is absent, and capture the initial state before
   any workstation provisioning or Nix client activity. Save the starting
   vm snapshot.
2. Suspend automatic OS updates before staging the candidate. Inspect
   `uupd.timer` and `bootc-fetch-apply-updates.timer` where installed. Use
   the existing Aurora update control and save the relevant timer state for
   each deployment. Preserve unrelated maintenance. Use the console or a
   separate administrative SSH session for the automated checks.
3. Follow the [project test runbook][trust] to switch to the verified
   digest and reboot. Run the automated guest phases below, then open
   ChatGPT Desktop in the guest for applicable exploratory checks and desktop
   inspection. For failure cases, save the diagnostics outside the guest before restoring the vm snapshot.

Fresh OS installation tests are deferred to a later phase. The `fresh` script
phase below verifies Nix initialization on the first candidate boot from a
clean baseline.

## Automated guest phases

Run commands like the following with approved immutable references assigned
to the shell variables. Restore a known-good vm snapshot for each independent test path. Save
stdout/stderr, exit status, guest identity and boot ID for every phase.
The script checks the booted digest and policy mode for each invocation.

~~~sh
guest_test=/var/tmp/aurora-nix-acceptance/vm-checks.sh
sudo bash "$guest_test" fresh "$candidate"
sudo bash "$guest_test" enroll "$candidate"
sudo bash "$guest_test" seed "$candidate"
sudo bash "$guest_test" direct "$candidate"
sudo bash "$guest_test" socket-recreate "$candidate"
sudo bash "$guest_test" profile "$candidate"
sudo bash "$guest_test" relabel "$candidate"
~~~

| Checkpoint | Phases and required evidence |
| --- | --- |
| First candidate boot from the baseline | Run `fresh` before using any Nix client or creating fixture users. It checks mount identity and writability, root metadata, actual boot ordering, socket state, explicit socket directory/endpoint contexts through both aliases and native parents. The daemon is still inactive and the database is absent. Record the first boot ID, then run `enroll` and `seed`. |
| Function and security | `seed` starts from an absent fixture path, uses zero local build jobs for the cache object, verifies its signature and forces a unique local derivation with an accessible host sentinel hidden from the builder. It enters the locked dev shell, executes Hello and records a profile and roots. `direct` verifies peer authorization and explicit `var_run_t` directory/socket contexts in both activation modes, including socket-unit restart after direct daemon shutdown without manual cleanup. `socket-recreate` verifies native directory recreation, context and metadata before socket activation, then authorization and functionality. `profile` exercises profile removal, root replacement/removal and rooted state after native GC. `relabel` retains the regular-file repair test and verifies exact directory and endpoint context repair through both aliases. |
| Reboot | Reboot and run `verify`. Assert a different boot ID. Check the store/database, profile and roots, IDs, labels, native shell behavior and effective authorization. |
| Nix-enabled update | Stage the second reviewed digest under the signature policy, verify staging and reboot. Run `verify` against the new digest before changes, then `write` to create a local build root and profile with the newer Nix. Reboot again and run `verify` against the new digest. |
| Nix-enabled rollback | Use native `bootc rollback`, reboot, and run `verify` against the original candidate. It checks that older Nix can read profiles and roots written by newer Nix. Run `profile` and exercise a local build again to verify older-version writes. Record database schema, RPM/Nix versions and observed supported limits. Leave an incompatible store intact for recovery. |
| Stock rollback and return | Return to the verified pinned stock deployment with native boot selection/rollback. Reboot and run `stock` with the expected stock digest. It checks preserved on-disk database, profile manifest, roots and store files via `/var/nix`. Boot the existing Nix deployment and run `verify`. In a separate test sequence starting from a stock-based vm snapshot with preserved state, do a new signature-enforced rebase and run `verify` after documented enrollment recovery if needed. Capture any deployment-specific `/etc`, identity or authorization differences before remediation. |

Use approved, separately enrolled test users only. `enroll` specifically
creates two new ordinary fixture accounts and enrolls only the allowed account
in `nix-users`. If group membership or numeric identities differ across an
update or stock return, retain the evidence and review before re-enrollment.
Check both `/etc/group` and `/usr/lib/group` and `getent`. Never repair retained
store ownership recursively. Record the booted and selected next deployment
before using native rollback, since only one rollback slot may be available
and the accepted stock deployment should remain pinned.

Do not restore a vm snapshot within a sequence intended to verify native update, rollback or persistence. Export evidence before restoring the guest. Follow the [project test runbook][trust] for vm snapshot coverage, capacity and isolation requirements.

Perform the SELinux checks on the image-managed policy without manually adding
file-context rules. Before `direct`, `socket-recreate` and `relabel`, quiesce
all Nix clients and workloads; use the dedicated snapshot VM with no concurrent
Nix use. Run each disruptive phase from an appropriate healthy, seeded vm
snapshot. `socket-recreate` preserves the original directory under a unique
sibling path printed in its log, uses the scoped native tmpfiles rule, and
checks the new directory before starting the socket. It removes only the
expected stale socket and empty saved directory after success. On failure,
retain the saved directory and evidence; restore the vm snapshot rather than
continuing with an unverified socket state. `relabel` temporarily changes
individual contexts while the socket unit is active and the daemon service is
stopped; no other clients may connect. It restores each path non-recursively
and confirms both aliases before proceeding. A failed assertion may leave a
wrong context; export evidence and restore the vm snapshot.

Authorization checks preserve stdout and stderr separately. A denied client
must exit unsuccessfully without a timeout or execution failure and have a
fresh daemon journal entry identifying that exact account after the recorded
cursor; an old journal entry or generic connection reset is not sufficient.
The expected nonempty mountpoint warning is acceptable only with the empty
RPM-owned directory skeleton and no hidden mutable state.

### Repeatable write checks

On a healthy, seeded test VM, run the `write` phase twice consecutively
using the exact booted candidate, with no intervening snapshot restore:

```bash
sudo bash "$guest_test" write "$candidate"
sudo bash "$guest_test" write "$candidate"
sudo bash "$guest_test" verify "$candidate"
```

Each write builds a new unique sandbox probe. It temporarily roots the new
output, adds it to the dedicated write profile at a non-conflicting priority,
then advances the tracked root and state marker and removes obsolete probe
entries. The current profile must contain exactly the latest probe; the
tracked root must point to it. An unsuccessful profile add leaves the
previous tracked root, marker and profile entry intact. Unexpected entries
in the dedicated profile are rejected rather than removed. Do not run
concurrent writes or garbage collection in this test VM. A failure after the
profile add during root/marker publication still requires inspection; the
separate filesystem and Nix profile updates are not a single transaction.
Record actual results, and repeat after reboot to check persistence.

Use `boot`, `fresh`, `seed`, `verify` and `write` for their boot-time checks
before manually restarting or remounting Nix units. After intentional runtime
recovery, use `verify-runtime` on a seeded VM: it checks current readiness,
policy, authorization, identities, labels and retained data without comparing
runtime activation timestamps to the boot-time tmpfiles timestamp. The failure
phases also perform runtime readiness and seeded-data checks after recovery.

## Failure and recovery procedures

In `failure init`, a writable regular file at the socket-parent path must
cause both units to be condition-skipped (`ConditionResult=no`, inactive),
with no listener. A failed bind or transient daemon start does not pass.

Quiesce Nix workloads first. Start each case from a known healthy, seeded
vm snapshot. Save diagnostics outside the guest before restoring the vm snapshot.
These cases change mount or daemon state and can intentionally leave the
guest unable to use Nix if an assertion stops execution.

~~~sh
sudo bash "$guest_test" config "$candidate"
sudo bash "$guest_test" failure "$candidate" missing
# Restore the seeded vm snapshot before each separate case: stop file link dangling readonly init partial wrong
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
- Test actual unplanned mount disappearance after restoring the healthy seeded vm snapshot.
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
  journal. In a separate test sequence starting from the appropriate vm snapshot, make a harmless local `/etc/nix/nix.conf`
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

- On the test VM restored to an appropriate vm snapshot, with an actual fixture-user login, install the fixture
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

[plan]: https://github.com/WayneSherman/aurora-dx-nix-design/blob/main/plans/image/completed/plan-nix-integration.md#6-test-authoring-and-execution
[design]: https://github.com/WayneSherman/aurora-dx-nix-design/blob/main/architecture/nix-integration-implementation-design.md
[trust]: https://github.com/WayneSherman/aurora-dx-nix-design/blob/main/development/tests/README.md
[auth]: https://github.com/WayneSherman/aurora-dx-nix-design/blob/main/specifications/test-image-customization.md#owner-configuration
[baseline]: https://github.com/WayneSherman/aurora-dx-nix-design/blob/0b9b1bd7c72033bfa837c60b9fd0dadd45ed1238/development/tests/2026-11-30-baseline-acceptance.md
[lock]: https://github.com/nix-community/home-manager/blob/8427ce843886296bcba163ed3c6ed4368a676362/flake.lock
