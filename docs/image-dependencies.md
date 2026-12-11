# Image dependency updates

Use pull requests targeting `test-image` for image dependency updates. Keep automerge disabled. Review each proposed pin or lockfile change and check its source before integration. The owner integrates accepted changes into `main` through the project's separate source integration procedure.

| Input | Update and verification |
| --- | --- |
| Aurora-DX base | Renovate proposes a new digest for the `stable` tag in `Containerfile`. Check that the update preserves the tag and verify the exact candidate digest using `keys/ublue-os.pub`. GitHub Actions verifies the base with Cosign before building. |
| GitHub Actions and Cosign | Renovate detects full commit pins and the `cosign-release` setting on `sigstore/cosign-installer`. Confirm that each SHA belongs to the upstream project and matches the intended release. Follow the owner approval requirement for privileged workflow changes. |
| Nix test fixture | Renovate detects the input in `tests/nix/flake.nix` and can maintain `tests/nix/flake.lock`. The Renovate preset normally ignores test directories, so the configuration keeps this fixture visible. Review the source ref, locked commit and NAR hash together. Use `nix flake update nixpkgs --flake path:./tests/nix` for a manual lock refresh. The Nix workflow archives and checks the committed fixture with lockfile writes disabled. |
| Fedora packages | The build selects Fedora repositories and enforces RPM package signatures. See [Host RPMs](rpm-host-packages.md) for repository metadata and vendor downloads. |

Renovate reads its repository configuration from the default branch. The proposed config routes Renovate PRs to `test-image` and disables automatic merging. Applying it to `test-image` allows validation there. Hosted routing becomes effective after the owner integrates the configuration into the default branch and the Renovate app runs. Dependabot's overlapping GitHub Actions version updates stop when its matching configuration lands on the default branch. Check the first hosted Renovate run for a `test-image` PR and confirm CI is attached to the proposed change.

## Disabled tools

The disk-image workflow and local disk generation and VM recipes are reserved for the installation-media project. Renovate skips the disabled disk workflow until that project takes over dependency maintenance. Before enabling them, pin and authenticate the tool images, verify the OS image by signed immutable digest, and validate dependency updates and media generation. The local execution guards cover the container-loading and rebuild helpers as well as the VM launch recipes.

The Chunkah recipe is retained for a separate evaluation. Use the existing rpm-ostree rechunking recipe for image builds. A future Chunkah change must verify a pinned tool image with the [publisher's documented keyless Cosign identity](https://github.com/coreos/chunkah#verifying-image-signatures) before running it.
