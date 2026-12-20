# Aurora-DX Nix OS image

Custom bootc OCI image based on Universal Blue Aurora-DX stable (Linux amd64).
The [Nix integration](docs/nix-integration.md) describes native Fedora Nix,
persistent storage, daemon access, and recovery.
[Flatpak defaults](docs/flatpak-defaults.md) covers image provisioning and verification.

- Registry image `ghcr.io/waynesherman/aurora-dx-nix`
- Base digest pinned in `Containerfile` and verified against `keys/ublue-os.pub`
- Existing GitHub Actions publication uses the native Justfile, Podman, rechunking,
  and Cosign from `main`. The public verification key is `cosign.pub`.

The published initial baseline predates Nix integration. Use immutable signed
digests with a bootc signature policy and obtain approval before deploying
candidate images or enabling operational updates. Secure Boot has its own
verification path.

## Bootstrap initial image trust

On stock Aurora or Aurora-DX, install the project's signature verification
configuration before switching to a project image. Skip this step if the
installed OS image already supplies the project's trust configuration.
Run during a maintenance window with SELinux enforcing and no update running.

The following commands download the helper and public key from the project's
owner-controlled `main` branch over HTTPS and verify the public key's SHA-256
checksum before persistently suspending automatic OS updates and installing
trust. Run only code from the trusted repository. For authorized development,
substitute the reviewed candidate revision for `main`.

```bash
(
  set -e
  cd "$HOME"
  base=https://raw.githubusercontent.com/WayneSherman/aurora-dx-nix/main
  helper=bootstrap-aurora-dx-nix-image.py
  curl -fsSL "$base/system_files/usr/libexec/aurora-dx-nix/$helper" -o "$helper"
  curl -fsSL "$base/cosign.pub" -o cosign.pub
  echo '82821fabf0ae6b3e21ede45e0bdf5ebd80c60d666c0fb0bb41a5f990efc329ed  cosign.pub' | sha256sum -c -
  chmod 700 "$helper"
  sudo -H "$HOME/$helper" disable-updates
  sudo -H "$HOME/$helper" install-trust "$HOME/cosign.pub"
)
```

This installs signature verification for both project image repositories; it
does not switch images. Automatic OS updates remain suspended across the
initial switch, reboot and trust migration. The executable helper and verified public key remain
in your home directory (`~/bootstrap-aurora-dx-nix-image.py` and `~/cosign.pub`).
The downloads overwrite existing copies of these files; run the snippet as your normal
desktop user, not as root. After installing trust, use the retained helper to
switch to the appropriate owner-approved image, for example:

```bash
sudo -H ~/bootstrap-aurora-dx-nix-image.py switch-test
```

Use `switch-main` for the public image instead. Follow the image bootstrap
helper guide below for authorization, deployment verification, rechecking
suspension after reboot, and trust migration. After successful verification,
run `restore-updates` as described in the guide if normal updates should resume.
If preparation fails, resolve the failure before proceeding or restoring updates.

## Image bootstrap helper

The image includes `bootstrap-aurora-dx-nix-image.py` under
`/usr/libexec/aurora-dx-nix/`. Run it with `--help` for image trust, switching,
and automatic OS update commands. `ujust migrate-image-trust` starts the
explicit migration to image-managed signature verification.
See the [image bootstrap helper guide](docs/bootstrap-aurora-dx-nix-image.md)
for all subcommands, image switching, update controls, and migration.
For the complete initial OS and workstation setup, see the
[bootstrap guide (private design repository)](https://github.com/WayneSherman/aurora-dx-nix-design/blob/main/operations/bootstrap.md).

## Remove inherited Aurora Flatpaks

After switching from stock Aurora or Aurora-DX, optionally run from a local KDE terminal:

```bash
ujust remove-default-flatpaks
```

Review the preview and confirm to remove excluded system-wide Flatpaks. User-scope
installations, unrelated Flatpaks, and application data are preserved. See
[Flatpak defaults](docs/flatpak-defaults.md) for details.

Use `just check` and `just lint` for source review. Deploy and verify approved
candidate digests on the dedicated snapshot VM using known-good vm snapshots.
Keep the trusted development VM
on stock Aurora-DX and personal workstation configuration and credentials
outside this repository.

Image builds run only for changes to image inputs and build infrastructure.
A newer build-triggering push cancels an in-progress build on the same branch;
documentation-only pushes do not cancel builds or prevent verified stream
publication.
