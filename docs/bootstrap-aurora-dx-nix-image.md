# Aurora-DX Nix image bootstrap helper

[bootstrap-aurora-dx-nix-image.py](../system_files/usr/libexec/aurora-dx-nix/bootstrap-aurora-dx-nix-image.py)
prepares an installed Aurora or Aurora-DX system for the project's signed OS
images and helps maintain them. It installs initial local image-signature
verification, switches between the public and private images, manages
automatic OS update timers, and migrates local signature verification settings
to the settings supplied by the signed OS image.

This is an OS image helper, not the workstation configuration bootstrap.
On the project image, run `ujust bootstrap-workstation-full` from a terminal
in the active local KDE session as the primary workstation user. Use
`ujust bootstrap-workstation-mise` instead to establish repository access and
adopt the mise configuration without running component setup tasks. Run setup
and native apply or update commands that install system Flatpaks from the active
local KDE session. This helper does not replace Secure Boot or native
`mise bootstrap` commands.

## Running the helper

On a project image that includes the helper, select the installed executable:

```bash
helper=/usr/libexec/aurora-dx-nix/bootstrap-aurora-dx-nix-image.py
```

On stock Aurora or an older image, use the [README's initial trust bootstrap
snippet](../README.md#bootstrap-initial-image-trust) to download and verify both
the standalone helper and public key against the recorded SHA-256 checksums
before running the helper with administrative authorization. The verified
executable and public key remain
in your home directory. Select the retained standalone helper:

```bash
helper="$HOME/bootstrap-aurora-dx-nix-image.py"
```

The README snippet includes `disable-updates` before `install-trust` for the
complete initial transition. If using the subcommands separately, establish that
persistent suspension before trust preparation and restore the saved settings
only after validating the booted image and effective trust.

Use only the trusted owner-controlled repository. Stop if either download or
checksum verification fails; obtain the matching reviewed instructions rather
than bypassing verification. The helper also checks the public key against the
approved SHA-256 checksum during `install-trust`. The initial trust boundary is
the owner-controlled account and repositories; the standalone checksum is not
a separate trust anchor. Routine signed image updates require no manually
maintained image digest pin.

The examples below use the selected path in `$helper`. Set it again after a
reboot or when opening a new terminal. Python 3 and the native Aurora system
tools are used; no additional Python packages are required.

```bash
/usr/bin/python3 -I "$helper" --help
```

Run all system-changing commands with `sudo -H` so the root user's normal home
directory is used. The read-only `check-trust` command does not need sudo.
Keep SELinux enforcing, use a maintenance window, and allow active OS updates
to finish before making changes. Do not run concurrent image pulls, switches,
or trust configuration changes.

## Subcommands

| Subcommand | Purpose |
| --- | --- |
| `install-trust PUBLIC_KEY` | Install initial local signature verification for both project image repositories. |
| `switch-main` | Stage the signed public OS image with persistent signature enforcement. |
| `switch-test` | Stage the signed private OS image, checking registry authorization first. |
| `disable-updates` | Save existing automatic OS update timer settings and disable and stop the timers. |
| `restore-updates` | Restore exactly the settings saved by `disable-updates`. |
| `migrate-to-image-trust` | Validate image-provided signature verification and offer to remove redundant local files. |
| `check-trust` | Report local and image-managed trust, effective policy validation and whether migration is indicated. |

### Install initial trust

Use this on stock Aurora, stock Aurora-DX, or older deployments without
image-provided project trust. For the downloaded public key in the standalone
example:

```bash
sudo -H /usr/bin/python3 -I "$helper" install-trust "$HOME/cosign.pub"
```

Alternatively, supply the path to an approved local copy of `cosign.pub`.
Never copy the private signing key to the workstation.

The helper verifies the public key, installs the local key and registry
signature-discovery files, and adds the required project rules to
`/etc/containers/policy.json`. It preserves unrelated policy rules and
retains the first backup of an existing local policy at
`/etc/containers/policy.json.before-project-image-trust` when replacement is
needed. Conflicting or unsafe configuration causes the operation to stop.
It does not switch images or enroll a Secure Boot key.

Skip this operation on current project images that already contain the
verification configuration.

### Switch images

Choose one of the following commands:

```bash
sudo -H /usr/bin/python3 -I "$helper" switch-main
```

Targets `ghcr.io/waynesherman/aurora-dx-nix:latest` (public).

```bash
sudo -H /usr/bin/python3 -I "$helper" switch-test
```

Targets `ghcr.io/waynesherman/aurora-dx-nix-test:test` (private).

For an initial switch from a booted non-project image, if no persistent
suspension is saved, the helper asks `Suspend automatic OS updates and
continue? [Y/n]`. Yes or Enter saves the original timer settings, stops and
disables the timers before staging the image. No or EOF cancels normally
without switching or changing the timers. A pre-existing saved suspension is
checked without prompting; if its effective timer settings differ, rerun
`disable-updates` as instructed. Normal switches from a booted project image
retain temporary suspension behavior.

Both commands validate the project signature verification configuration,
suspend automatic OS updates, and use
`bootc switch --enforce-container-sigpolicy` to stage the requested image.
After a successful switch, inspect `sudo bootc status --json`, confirm the
intended staged image, and reboot when ready. After reboot, confirm the booted
image and persistent `containerPolicy` signature mode.

The helper uses mutable tags for routine switching on authorized test systems.
For formal acceptance or deliberate upgrades of a trusted development system,
use the separately verified immutable signed image digest instead. A signed
image is not necessarily an accepted image.

For the private image, the helper reuses working GHCR credentials in bootc's
search order: `/run/ostree/auth.json`, `/etc/ostree/auth.json`, then
`/usr/lib/ostree/auth.json`. If authorization is needed, it offers interactive
Podman login as WayneSherman. Enter an approved read-only token at Podman's
password prompt, not on the command line. The helper saves persistent
credentials in `/etc/ostree/auth.json` (root:root, mode 0600) and checks access
again. If a higher-priority runtime credential file fails authorization,
resolve that source first. Declining login or failing authorization prevents
the switch.

### Disable or restore automatic updates

```bash
sudo -H /usr/bin/python3 -I "$helper" disable-updates
```

This saves the original enabled/disabled and active/inactive states of the
following systemd OS update timers:

- `uupd.timer`
- `bootc-fetch-apply-updates.timer`
- `rpm-ostreed-automatic.timer`

It checks the corresponding update services and `uupd-manual.service`, refuses
to interrupt running or transitioning updates, and disables and stops the applicable timers.
A failed service with no remaining systemd-tracked main or control process does not prevent recovery; its failure status is left intact for diagnosis.
Absent or masked timers are preserved.

The original settings are saved in the root-only file
`/var/lib/aurora-dx-nix/automatic-updates.json`. Repeated disable operations
keep the original record, rather than saving the already-disabled settings.

```bash
sudo -H /usr/bin/python3 -I "$helper" restore-updates
```

This restores the saved settings exactly and removes the record only after
verifying restoration. With no saved record, it reports that there is nothing
to restore. It does not impose new defaults or enable every timer.

Trust installation, image switching and trust migration temporarily suspend
automatic OS updates and restore the prior timer settings on success.
An intentional suspension made with `disable-updates` is preserved. If an
operation fails after suspension, the helper attempts to keep updates
disabled and reports recovery information.

The saved record survives reboots, but systemd settings under `/etc` may differ
between OS deployments. Verify suspension after switching or rolling back,
and rerun `disable-updates` if necessary. Do not resume updates until the
intended signed deployment and its effective trust have been validated.

### Migrate to image-provided trust

After booting a project image with signature enforcement, migrate away from
the temporary local signature verification configuration:

```bash
ujust migrate-image-trust
```

Or invoke the helper directly:

```bash
sudo -H /usr/bin/python3 -I "$helper" migrate-to-image-trust
```

Migration requires a booted and configured project image in `containerPolicy`
mode with no staged deployment or queued rollback. The helper validates the
image-provided trust configuration in isolation before requesting consent.

Review the listed files and confirm with `y` or `yes` followed by Enter.
Declining, pressing Enter alone or reaching EOF cancels without removing local
trust files or creating a migration backup. If confirmed, the helper backs up
the listed local policy, public key and registry signature-discovery files
under `/var/lib/aurora-image-trust-migration.*`, then removes them. Their
customizations cease to apply. It verifies the resulting configuration and
attempts to restore the originals if removal or subsequent verification
fails. Private registry credentials are not modified.

If no local trust files remain, the command validates the image-provided
configuration without prompting. Retain the reported backup for recovery.
After successful migration or validation-only completion with a saved
suspension, it reports that automatic updates remain suspended and displays
the `restore-updates` command. It does not restore updates automatically:
validate the booted deployment and effective trust first, and keep them
suspended when controlled testing requires it.

### Check image trust status

```bash
/usr/bin/python3 -I "$helper" check-trust
```

The command always reports local trust, image-managed trust, effective signature
verification, and whether migration is indicated. Presence is advisory, not
proof that all required files are valid. An incomplete inspection is reported
as unknown. Migration is indicated when both local and image-managed project
trust are detected; local trust alone is expected before the initial switch.

For effective rootful policy and native offline discovery validation, run:

```bash
sudo -H /usr/bin/python3 -I "$helper" check-trust
```

Without sudo, effective signature verification is reported as not verified.
Validation uses temporary scratch files only; it does not change trust, timers,
credentials or deployments. It does not verify a remote image signature or
bootc deployment mode; check `bootc status` separately. Do not run concurrently
with trust or deployment changes.

| Exit status | Meaning |
| --- | --- |
| 0 | No potential legacy project trust configuration detected. |
| 1 | Potential local project trust override detected. |
| 2 | Local configuration could not be fully inspected. |

Exit statuses retain their legacy-local-trust meaning, even when rootful
validation reports invalid or not verified. The workstation bootstrap uses
`check-trust --quiet` to retain its original advisory behavior; it does not
automatically migrate trust.

## Initial stock-to-project sequence

For a complete transition, keep the standalone helper until the new image boots:

1. Save and suspend automatic OS updates with `disable-updates`. The initial switch prompt is a fallback if this was omitted; use the explicit suspension before trust preparation.
2. Run `install-trust` using the approved project public key.
3. Run either `switch-main` or `switch-test`, inspect the staged image, and reboot.
4. Select the installed helper, confirm the booted deployment and signature mode,
   and verify that updates are still suspended. Rerun `disable-updates` if needed.
5. Run `ujust migrate-image-trust`, review the proposed removals and confirm if
   appropriate.
6. After validating effective signature verification, run `restore-updates`
   to restore the saved settings if normal updates should resume.

Keep persistent data backed up and a known-good deployment or recovery point
available. Do not resume updates or bypass signature enforcement if validation
fails. For migration recovery, retain the reported backup; for failed timer
changes, retain the saved JSON file and review the reported original and
observed states. If no persistent suspension was saved, use the original
timer states printed by the failed operation to recover after validating trust.

For routine updates on an already configured project image, use native
`sudo bootc upgrade` or Aurora's `ujust update`. The bootstrap helper is not
required for every OS update.
