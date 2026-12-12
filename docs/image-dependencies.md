# Image dependency updates

Use pull requests targeting `test-image` for image dependency updates. Keep automerge disabled. Review each proposed pin or lockfile change and check its source before integration. The owner integrates accepted changes into `main` through the project's separate source integration procedure.

| Input | Update and verification |
| --- | --- |
| Aurora-DX base | Renovate proposes a new digest for the `stable` tag in `Containerfile`. Check that the update preserves the tag and verify the exact candidate digest using `keys/ublue-os.pub`. GitHub Actions verifies the base with Cosign before building. |
| GitHub Actions and Cosign | Renovate detects full commit pins and the `cosign-release` setting on `sigstore/cosign-installer`. Confirm that each SHA belongs to the upstream project and matches the intended release. Follow the owner approval requirement for privileged workflow changes. |
| Nix test fixture | Renovate detects the input in `tests/nix/flake.nix` and can maintain `tests/nix/flake.lock`. The Renovate preset normally ignores test directories, so the configuration keeps this fixture visible. Review the source ref, locked commit and NAR hash together. Use `nix flake update nixpkgs --flake path:./tests/nix` for a manual lock refresh. The Nix workflow archives and checks the committed fixture with lockfile writes disabled. |
| Fedora packages | The build selects Fedora repositories and enforces RPM package signatures. See [Host RPMs](rpm-host-packages.md) for repository metadata and vendor downloads. |

The repository includes a scheduled GitHub Actions Renovate workflow. The job is disabled in source. Activation and live verification are deferred to a separate work session. The repository Renovate configuration targets `test-image`, keeps automerge disabled, and disables the issue-based Dashboard so the App can operate with pull request permissions.

## Scheduled Renovate workflow

The workflow runs the open-source Renovate CLI through `renovatebot/github-action`. It verifies the pinned Renovate image against the upstream GitHub Actions identity before creating an installation token. GitHub runs schedules on the default branch. The workflow also requires the original image repository and `main` before any job can execute.

For the separate activation session:

1. Register a GitHub App and install it on `WayneSherman/aurora-dx-nix` only. Grant **Contents**, **Pull requests**, and **Workflows** write access. GitHub adds metadata read access. Keep the App out of ruleset bypass lists. The App needs workflow write access to propose changes to pinned Actions.
2. Create the `dependency-maintenance` Actions environment and restrict deployment branches to `main`. Store the App client ID as environment variable `RENOVATE_APP_CLIENT_ID` and its PEM key as environment secret `RENOVATE_APP_PRIVATE_KEY`. The job exchanges the key for a short-lived token scoped to the image repository and revokes it during cleanup.
3. Have the owner integrate the reviewed workflow, `.github/renovate.json5`, and Dependabot version-update configuration into the default branch. Keep the skip condition until the owner authorizes activation. Enable the schedule in a separate protected workflow change by removing the leading `false &&` term while keeping the repository and branch checks.
4. Verify the first authorized run authenticates the image, scopes the installation token to the repository and opens dependency PRs against `test-image` with automerge disabled. Confirm that the dependency checks run on any resulting PR and that the scheduled job has no image publication access. Record activation, the run URL and routing evidence in the project plan.

To update Renovate itself, choose the official release and retrieve its image by digest. Verify the exact digest with the workflow's publisher identity, then update the tag and digest together. Review the full-SHA Action updates through the same dependency PR process.

## Disabled tools

The disk-image workflow and local disk generation and VM recipes are reserved for the installation-media project. Renovate skips the disabled disk workflow until that project takes over dependency maintenance. Before enabling them, pin and authenticate the tool images, verify the OS image by signed immutable digest, and validate dependency updates and media generation. The local execution guards cover the container-loading and rebuild helpers as well as the VM launch recipes.

## Chunkah rechunker

The build uses the upstream Chunkah container pinned by release tag and digest in `Justfile`. The recipe verifies the [publisher's documented keyless Cosign identity](https://github.com/coreos/chunkah#verifying-image-signatures) before pulling and running it. To update, resolve the intended upstream release tag with `skopeo inspect --raw docker://quay.io/coreos/chunkah:<tag>`, calculate the raw manifest SHA-256, verify the exact reference with Cosign, and update the single pin in a reviewed PR. The build record includes the exact tool reference. Chunkah produces a plain bootc image using the upstream `/sysroot/` pruning and OSTree-label removal options; the recipe runs `bootc container lint` on the result. The previous rpm-ostree recipe remains available for comparison and recovery. CI compares Chunkah layer annotations, not OSTree annotations. Verify bootc switch, update, rollback and persistent data on a disposable VM before accepting this changed image format.

## ChatGPT Desktop

The private installer derives its versioned URL from the pinned package version. For an update, obtain the RPM from the official Fedora repository, verify it in an isolated RPM keyring using the checked-in OpenAI publisher key, and compare the RPM name, version, release and architecture with the intended release. Calculate SHA-256 after verifying the signature. Update the version and checksum together in a PR to `test-image`. Investigate any checksum change at the same release version and obtain approval before changing the signing key.

## Build records

CI reads the final RPM inventory after rechunking. It attaches `build-record.json` to the verified image digest in the same GHCR package, checks that the source tag points to the digest, and reads the record back before advancing the stream alias. Private records require access to the private package. The workflow summary identifies the record's digest. New builds use one source tag (`build-<full-commit-sha>` on `main`, `test-<full-commit-sha>` on `test-image`) plus the existing mutable stream tag. Historical tags are not deleted; use the recorded immutable digest to identify an exact build, including reruns of the same source. The shared `.github/scripts/private-rpms.txt` lists the RPMs excluded from public images and required in private images and their download records. Private image distribution remains restricted; ordinary build and rechunking logs, including package identities and versions, are not confidential. Keep credentials, signing secrets, and license data out of logs. Both image streams log normal command output and runner resource measurements (elapsed time, average CPU busy/I/O wait/steal, peak sampled memory use, and minimum sampled available disk space during construction and rechunking). Measurements are runner-wide estimates sampled every five seconds, not per-container accounting or exact high-water marks. Resource measurement failures are nonfatal; actual build/rechunk failures remain fatal. Disk cleanup remains enabled pending measured capacity evidence.

To find a record, run `oras discover --artifact-type application/vnd.aurora-dx-nix.build-record.v1+json ghcr.io/OWNER/IMAGE@sha256:DIGEST`. Use `oras pull ghcr.io/OWNER/IMAGE@sha256:RECORD_DIGEST` for the record identified by the CI run. More than one run can attach a record to identical image contents.
