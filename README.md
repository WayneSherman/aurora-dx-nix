# Aurora-DX Nix OS image

Custom bootc OCI image based on Universal Blue Aurora-DX stable (Linux amd64).
The initial baseline intentionally excludes Nix and other planned customizations.

- Source: https://github.com/WayneSherman/aurora-dx-nix
- Registry: `ghcr.io/waynesherman/aurora-dx-nix:latest`
- Base: digest-pinned in `Containerfile`; verified against `keys/ublue-os.pub`.
- Build: GitHub Actions using the unchanged inherited Justfile and native Podman publication.
  Only main pushes and manual dispatch are enabled for the baseline.
- The published digest is signed with Cosign. The public verification key is `cosign.pub`.
  Configure bootc client signature policy before installation or updates; Secure Boot is separate.
- This is a baseline, not an operational release stream. Do not use automatic updates yet.
  Candidate promotion, automated build records, RPM inventory and PR validation are deferred.

Local development: `just check`, `just build`, `just ostree-rechunk`.
Use disposable test systems for deployment and boot verification. Do not rebase the
trusted development VM. Review and validate every candidate change before updating main.
Never commit credentials or personal workstation configuration to this public repo.
