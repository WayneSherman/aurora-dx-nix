# Aurora-DX Nix OS image

Aurora-DX Nix is a customized Linux desktop image based on Universal Blue
Aurora-DX stable for x86-64 systems. It uses bootc for OS installation,
updates, and rollback.

It adds:

- Native Fedora Nix and Nix daemon integration with persistent storage.
- Project-specific signed OS image verification.
- A reduced set of inherited Aurora Flatpak defaults, while retaining normal
  Flatpak installation and updates.
- Helpers for initial image setup and workstation configuration.

The normal public image stream is
`ghcr.io/waynesherman/aurora-dx-nix:latest`. Use an image approved for your
intended use. The private image is available only to authorized users.

## Bootstrap initial image trust

Start with an installed stock Aurora or Aurora-DX system and sign in to KDE as
the primary desktop user. Keep Secure Boot enabled, SELinux enforcing, and
backups and recovery credentials available. Allow any running OS update to
finish before proceeding.

The following commands download the image helper and approved public key from
the owner-controlled repository, verify both SHA-256 checksums, suspend
automatic OS updates, and install initial signature verification. Run the block
as your regular desktop user, not as root.

If the installed OS already provides the project's signature verification
configuration, follow the [OS deployment and maintenance guide](https://github.com/WayneSherman/aurora-dx-nix-design/blob/main/operations/os-deployment-and-maintenance.md)
instead of reinstalling image trust or following the initial switch procedure
below.

```bash
(
  set -e
  cd "$HOME"
  base=https://raw.githubusercontent.com/WayneSherman/aurora-dx-nix/main
  helper=bootstrap-aurora-dx-nix-image.py
  curl -fsSL "$base/system_files/usr/libexec/aurora-dx-nix/$helper" -o "$helper"
  curl -fsSL "$base/cosign.pub" -o cosign.pub
  echo '93f50326c9b7361e9ae8085a1043625480a4f33f0e059c1a60cfbdc1fb2dc023  bootstrap-aurora-dx-nix-image.py' | sha256sum -c -
  echo '82821fabf0ae6b3e21ede45e0bdf5ebd80c60d666c0fb0bb41a5f990efc329ed  cosign.pub' | sha256sum -c -
  chmod 700 "$helper"
  sudo -H "$HOME/$helper" disable-updates
  sudo -H "$HOME/$helper" install-trust "$HOME/cosign.pub"
)
```

The helper and public key remain in your home directory. The downloads
overwrite any existing copies. If either checksum fails, stop and obtain the
current matching bootstrap instructions; do not bypass verification. Resolve
any other failure before switching images. Keep automatic OS updates suspended until the new image and effective
signature verification have been validated.

## Switch the OS image

For the public image (normal workstation):

```bash
sudo -H ~/bootstrap-aurora-dx-nix-image.py switch-main
```

For the private image, only when authorized:

```bash
sudo -H ~/bootstrap-aurora-dx-nix-image.py switch-test
```

If private registry authentication is required, enter the approved GitHub
classic token with only `read:packages` at the Podman password prompt, not your
GitHub account password. Do not put the token on the command line.

These commands follow the public `:latest` or private `:test` stream and stage
the selected signed image with persistent container signature enforcement.
If prompted to suspend automatic updates, approve the suspension; declining
cancels the switch. Before rebooting, inspect the staged deployment with
`sudo bootc status --json` and confirm the intended repository and
`containerPolicy` signature mode.

Follow the [image bootstrap helper guide](docs/bootstrap-aurora-dx-nix-image.md)
for reboot, rechecking update suspension, migrating to image-managed signature
verification (`ujust migrate-image-trust`), and restoring saved update settings
(`restore-updates`) after successful validation. Do not resume automatic
updates until trust is verified.

The project image includes the helper at
`/usr/libexec/aurora-dx-nix/bootstrap-aurora-dx-nix-image.py`. Run it with
`--help` to see the available commands.

## Remove inherited Aurora Flatpaks

After switching from stock Aurora or Aurora-DX, optionally run from a terminal
in the local KDE session:

```bash
ujust remove-default-flatpaks
```

Review the preview and confirm only if desired. User-scope installations,
unrelated Flatpaks, and application data are preserved.

## Complete workstation setup

For users authorized to access the private workstation configuration
repository, the [complete bootstrap guide](https://github.com/WayneSherman/aurora-dx-nix-design/blob/main/operations/bootstrap.md)
covers the full procedure, including repository access, Flatpak applications,
Ubuntu support applications, and the Nix utilities environment.

## Routine updates

| Operation | Command |
| --- | --- |
| Normal OS and application updates | `ujust update` |
| OS-only update | `sudo bootc upgrade` |

Reboot when an OS update is staged. Routine OS updates follow the selected
signed image stream with signature verification enforced; no manually
maintained image digest pin is required.

## Additional documentation

- [Image bootstrap helper](docs/bootstrap-aurora-dx-nix-image.md) — image trust, switching, update controls, migration, and recovery.
- [Nix integration](docs/nix-integration.md) — Nix daemon access, persistent storage, and recovery.
- [Flatpak defaults](docs/flatpak-defaults.md) — included and excluded defaults, and optional cleanup.
- [Workstation bootstrap and maintenance](https://github.com/WayneSherman/aurora-dx-nix-design/blob/main/operations/bootstrap.md) — complete setup for authorized workstation repository users.
