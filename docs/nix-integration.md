# Fedora Nix integration

**Status:** Nix integration accepted on 2026-12-04 for the tested public image
digest below. Operational release approval and other workstation requirements
remain separate.

## Build inputs

The OS image installs Fedora's `nix` and `nix-daemon` RPMs at build-time.
[`build_files/nix.sh`](../build_files/nix.sh) handles Nix-specific installation,
configuration and build-time assertions. The main [`build.sh`](../build_files/build.sh)
calls it after copying image-supplied system files and records the final RPM inventory.
DNF resolves dependencies using the Fedora release, updates and updates-archive
repositories with package signature verification enabled. Fedora release and
updates use HTTPS metalinks for metadata validation. The archive uses Fedora's
HTTPS endpoint. The build log records the DNF transaction with package origins
and the full installed RPM inventory. Review differences in Nix, systemd, and
SELinux inputs before signing a candidate.

The authoring inspection used signed Aurora-DX `45.20261124.1` for Linux amd64
at the digest pinned in the [Containerfile](../Containerfile). It resolved
18 Fedora-signed packages without upgrades or removals. The table records the
transaction by repository, version and architecture. Epoch is 0 unless shown.

| Repository | Packages | Version and architecture |
| --- | --- | --- |
| `updates` | `nix`, `nix-core`, `nix-libs` | `2.35.6-1.fc45.x86_64` |
| `updates` | `nix-daemon`, `nix-filesystem`, `nix-system`, `nix-legacy` | `2.35.6-1.fc45.noarch` |
| `updates` | `busybox` | `1:1.38.0-1.fc45.x86_64` |
| `updates` | `llhttp` | `9.4.4-1.fc45.x86_64` |
| `fedora` | `boost-context`, `boost-iostreams`, `boost-random`, `boost-url` | `1.90.0-13.fc45.x86_64` |
| `fedora` | `editline` | `1.17.1-17.fc45.x86_64` |
| `fedora` | `gc` | `8.2.6-7.fc45.x86_64` |
| `fedora` | `libcpuid` | `0.8.2-1.fc45.x86_64` |
| `fedora` | `libgit2_1.9` | `1.9.7-3.fc45.x86_64` |
| `fedora` | `lowdown-libs` | `2.0.2-4.fc45.x86_64` |

BusyBox supplies Fedora Nix's sandbox shell at `/usr/bin/busybox`.
The pinned base supplies systemd `262.1-1.fc45`, bootc `1.17.1-1.fc45`,
policycoreutils and policycoreutils-python-utils `3.11-2.fc45`, and
selinux-policy-targeted `45.24-1.fc45`.

## Boot and storage

`nix.mount` is wanted by `local-fs.target`. Its required early service waits
for the filesystem serving `/var` and runs the scoped tmpfiles rules in
`/usr/share/aurora-dx-nix/nix-storage.conf`. It creates an absent
`/var/nix` or corrects the backing directory's ownership, mode and SELinux
label. Path assertions reject files and symlinks, including dangling symlinks.
The rules apply only to the backing directory itself. Treat incompatible or
untrusted existing contents as a recovery case.

The mount makes `/var/nix` available at `/nix` at boot. The image retains the
empty RPM-owned directory skeleton under `/nix`, so systemd may report that
the mountpoint is not empty. This is expected when no mutable Nix state or
store objects are hidden by the bind mount. Fedora's sysusers and
tmpfiles definitions provide the build accounts and required state parents.
Nix initializes its store and database when needed. Both vendor activation
units retain their path requirements and writability condition. Their
drop-ins bind their lifecycle to `nix.mount` and require the socket parent
`/nix/var/nix/daemon-socket` to be a directory, in addition to the vendor
writability condition. Automatic activation uses
`nix-daemon.socket`, and direct daemon starts use the same mount dependency.
The RPM's seven-day cleanup applies to build scratch directories. Automatic
store garbage collection is deferred.

## Policy and account management

The image supplies three configuration exceptions under `/etc`.

| Path | Purpose |
| --- | --- |
| `/etc/nix/nix.conf` | Fedora's configuration with a required final include of `/usr/share/aurora-dx-nix/nix-policy.conf`. Fedora provides flakes, the Nix CLI, registry, and shell setup. The include restricts daemon access, disables sandbox fallback, and requires cache signatures. |
| `/etc/systemd/system/*.wants/` | Offline systemd enablement links for the mount and socket. |
| `/etc/selinux/targeted/` | Fedora's policy store and context outputs. The build applies an equivalence from the `/nix` alias to `/var/nix` with `semanage fcontext -N -a -e /var/nix /nix`. |

On the pinned policy, the equivalence resolves both names to `var_t` for the
root, store, representative store executable and database paths. Two additional
file-context mappings assign `var_run_t` to the exact directory
`/var/nix/var/nix/daemon-socket` (directory type only) and its `socket` endpoint
(socket type only). The equivalence applies the same mappings through `/nix`.
The build verifies both aliases and the scope of the rules. Nix and daemon
executable contexts remain `bin_t`.

Exploratory testing on the installed candidate established that a socket-only
mapping permits systemd socket creation but leaves direct daemon creation with
`var_t`, preventing systemd from unlinking the stale inode. With both mappings,
vendor tmpfiles recreates the directory with the expected label, both activation
paths work, and reboot and authorization checks pass. The exploratory local
policy changes were subsequently incorporated into the image. Task 6 verified
the image-managed mappings, relabeling, first-boot initialization, same-version
updates and native rollback without manual policy repairs.

The daemon permits root and members of `nix-users`, with trusted status
reserved for root. Sysusers defines `nix-users` as an empty system group
with an allocated GID. Enrollment belongs to workstation configuration.
During authorized enrollment, check `getent group nix-users`, `/etc/group`,
and `/usr/lib/group` before changing membership. Preserve its numeric
identity and verify access in a new login session. Reserve `nixbld` for
the vendor build users. In offline inspection the RPM sysusers trigger
allocated `nix-users` before the build accounts, so the build account IDs
differed from a package-only transaction. Task 6 verified persistent ownership
across the tested same-version Nix-enabled deployments. Check numeric identity
and ownership again for each future deployment transition.

Before workstation bootstrap initializes a Nix environment, confirm that
`/nix` is a writable mount and that its device and inode match `/var/nix`.
Use the daemon explicitly for managed operations with `--store daemon`
or `NIX_REMOTE=daemon`. Check the official cache and trusted key in the
effective policy. Additional cache trust requires owner approval.

## Activation recovery and rollback

For late recovery on an installed Nix-enabled OS, quiesce builds before
deactivating storage. Inspect `systemctl status nix.mount nix-daemon.socket`
and the boot journal. After correcting the backing-storage issue, restore
the mount and verify its identity and writability.

```sh
sudo systemctl start nix.mount &&
  findmnt --mountpoint /nix -o TARGET,SOURCE,VFS-OPTIONS &&
  stat -c '%d:%i %n' /nix /var/nix
```

After verifying that check, create the Nix parents using the vendor rules
and start the socket. Then verify a connection as an authorized user.

```sh
sudo systemd-tmpfiles --create nix-filesystem.conf nix-daemon.conf &&
  sudo systemctl start nix-daemon.socket
nix store info --store daemon
```

A reboot is also a recovery option after correcting the underlying issue.
Use an authorized recovery procedure if existing store data or labels need
migration.

Back up persistent data and retain a known-working deployment before testing
updates. Use an approved signed digest, verify the bootc signature policy,
and keep automatic OS updates controlled, including Aurora's `uupd.timer`.
Use `bootc status` to confirm the deployments before invoking an authorized
`bootc rollback` and reboot. Bootc rollback restores deployment-specific
executables and `/etc`. Persistent `/var/nix` and `/var/home` carry forward.
After an update or rollback, check the Nix include and effective daemon
policy, SELinux equivalence, account IDs and authorization against the
persistent store. Older deployments can restore group memberships that
were subsequently revoked. Verify revocations and correct enrollment through
authorized workstation configuration before relying on daemon access.

### Verified deployment compatibility

Installed-VM testing verified native update and rollback between signed
Nix-enabled images using Fedora Nix `2.35.6-1.fc45`, with database schema 10
and profile manifest version 3. Store and database identities, profiles and
GC roots survived transitions. Stock Aurora-DX preserved the store without
mounting `/nix`; return to an existing Nix deployment and a new signed switch
from stock both succeeded, with authorized account re-enrollment required
for the latter.

Public-image regression also passed on the following signed image, built
from [`f12127727a1e3a6800b508ad5c22a403d0081654`](https://github.com/WayneSherman/aurora-dx-nix/commit/f12127727a1e3a6800b508ad5c22a403d0081654):

```text
ghcr.io/waynesherman/aurora-dx-nix@sha256:cf2add6e5fa24721ec1de79269a6276e2767e871f4260c95e9fcc15f27267389
```

The [signed build](https://github.com/WayneSherman/aurora-dx-nix/actions/runs/47480478491)
and public VM regression established equivalence to the tested Nix-enabled
baseline for the pinned Aurora-DX base, kernel, 15 relevant RPMs, effective
Nix policy, numeric identities and persistent storage. New sandboxed writes,
reboot persistence, native rollback and return passed after recovery from
a test-profile collision. ChatGPT Desktop was absent. The collision was
a harness repeatability issue, not an OS image defect.

The owner also accepted physical workstation testing of this exact public
digest. Secure Boot, container signature-policy enforcement, SELinux enforcing,
LUKS-backed writable Nix storage, socket activation, authorized untrusted daemon
access, package execution and profile/enrollment persistence across reboot
passed within the reported scope. Hardware and peripherals operated normally.
The inherited remount service failure remained non-blocking.

Clean initialization was tested on the corresponding private image, not
separately on this public digest. The physical native rollback test was deferred;
TPM2 + PIN unlocking was not applicable. This is Nix component acceptance,
not operational release approval. Future changed package versions require
targeted regression tests.

### Authorization and identity checks after deployment transitions

Native rollback restores the selected deployment's earlier `/etc`, not
the latest administrator intent. Testing demonstrated that a previously
revoked user's enrollment could return on rollback and that local SELinux
context rules could disappear while persistent inodes retained their labels.
Before handing the system back to users:

1. Confirm the intended booted digest and signature policy. Inspect the
   Nix configuration, effective daemon access policy, SELinux policy and
   persistent labels against the accepted configuration.
2. Review `nix-users` membership against current authorization records.
   Reapply any still-required revocations via the authorized administration
   path; verify allowed and denied access from fresh processes.
3. Reconcile required local file-context rules and affected persistent
   labels. Keep SELinux enforcing. Do not recursively relabel or change
   store ownership as a blanket recovery measure.
4. If a stock-derived rebase omits enrolled accounts, confirm retained home
   and profile ownership, recorded UID/GID values and availability in the
   current account database before restoring approved accounts at their
   original numeric IDs. Preserve existing data and enroll only authorized
   users in `nix-users`. Stop on identity conflicts rather than assigning
   different IDs or recursively changing ownership.
5. Verify the intended writable bind mount, daemon connectivity and
   authorization, rooted store objects, profiles and effective policy before
   resuming use. Retain console administrative access in case deployment-local
   SSH configuration is unavailable.

### Remaining verification limits

- **Cross-version Nix compatibility:** unverified. The tested candidates
  have the same Nix RPM version. Qualify actual version transitions before
  relying on a different-version upgrade or downgrade; do not infer a
  supported downgrade range from same-version testing.
- **Unplanned mount disappearance:** unverified. Ordinary unmount returned
  busy while daemon and socket units were active. Planned deactivation,
  activation prevention and recovery passed. Do not force or lazily unmount
  merely to satisfy a test.

- **Physical native rollback and return:** deferred by the owner. Native
  same-version VM transitions passed; retain a verified recovery deployment
  and check authorization and labels after future physical transitions.
- **Additional physical checks:** separate MOK enrollment, kernel/module
  inventory, physical AVC audit, recovery unlocking and post-reboot digest
  recheck were not evidenced. TPM2 + PIN was not applicable.
- **Fresh installation and release controls:** fresh installation/media and
  general negative image-signature tests remain separate. Operational
  release approval is not implied by component acceptance.

These are verification limits or deferred activities, not successful tests.
Automatic store GC remains deferred pending operational retention and recovery
policy.

## Integration tests

The [acceptance procedures](../tests/nix/README.md) cover the locked Nix
fixture, dependency CI, Proxmox guest checks, and owner hardware
acceptance. Use the exact reviewed source and approved signed candidate
digests when collecting acceptance evidence.

The repeatability correction in `vm-checks.sh` passed two consecutive `write`
phases between successful `verify` phases on a live seeded VM. Each write built
a new sandbox probe and removed obsolete entries, leaving exactly one active
probe in the dedicated profile with the expected tracked root. The correction
is test-only and does not change the accepted image. A separate reboot after
the corrected writes and an injected profile-add failure were not retested on
the live VM; retain these checks for future harness validation. The profile,
root and marker are not a single atomic transaction.
