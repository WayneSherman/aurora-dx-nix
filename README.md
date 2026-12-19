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

The image includes `bootstrap-aurora-dx-nix-image.py` under
`/usr/libexec/aurora-dx-nix/`. Run it with `--help` for image trust, switching,
and automatic OS update commands. `ujust migrate-image-trust` starts the
explicit migration to image-managed signature verification.

Use `just check` and `just lint` for source review. Deploy and verify approved
candidate digests on the dedicated snapshot VM using known-good vm snapshots.
Keep the trusted development VM
on stock Aurora-DX and personal workstation configuration and credentials
outside this repository.
