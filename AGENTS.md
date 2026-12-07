# AGENTS.md

## Repository scope and sources of truth

This public image repo owns the custom Aurora-DX bootc OS image definition, embedded configuration, system services, CI workflows, tests, and component documentation. System-wide requirements, terminology, architecture, plans, and acceptance records spanning repositories belong in `WayneSherman/aurora-dx-nix-design`. Host and user configuration applied to the installed OS belongs in the workstation config repo (`aurora-dx-nix-private`).

Start with [README.md](README.md), `Containerfile`, `build_files/`, `system_files/`, `Justfile`, and relevant `docs/`, `tests/`, and `.github/workflows/` files. Consult the system specification, terminology, relevant plan, and deployment runbook in the design repo through authorized access. Keep shared agent instructions consistent with the design repo's AGENTS.md.

## Development approach

- Follow the system specification, terminology, approved decisions, and repository instructions. Inspect existing code and relevant upstream behavior before making changes.
- Choose the simplest implementation that meets the requirements. Reuse native Aurora, Fedora, and bootc mechanisms, existing tools, and infrastructure. Prefer direct inspection and experimentation when they resolve uncertainty more efficiently than research.
- Make focused changes and preserve unrelated behavior. Avoid speculative requirements, unnecessary abstractions, redundant checks, and unrelated improvements.
- Match research, planning, testing, and documentation to the complexity and risk. Use a brief task description for simple changes, a concise plan when needed, and a reviewed design for significant changes.
- Fix demonstrated defects and unmet requirements. Adopt worthwhile improvements selectively and defer optional refinements.
- Maintain one authoritative source for each requirement, configuration, and procedure. Avoid duplicating information already recorded in source files, CI results, commits, or pull requests.

## AI-assisted engineering and automation

The goal is to automate engineering work rather than spend excessive engineering effort creating automation.

Prefer direct agent execution using existing tools, native commands, and established APIs. Inspect system state, execute operations, evaluate results, diagnose failures, and adapt within authorized limits. Retain useful automation and create new scripts, tests, or frameworks only when their benefits to repeatability, reliability, security, operational consistency, or future effort justify their development and maintenance.

## Implementation and integration

1. **Investigate and design.** Identify requirements and acceptance criteria, inspect existing capabilities, resolve important uncertainties, and select the simplest suitable approach. Obtain owner approval for significant design decisions or changes to requirements or security boundaries.
2. **Implement and verify.** Implement, check source files, build candidates, test, diagnose failures, and make corrections continuously within authorized limits. Reuse existing CI, tests, and deployment procedures. Prefer direct checks; automate additional tests only when justified. Test successful operation, rejection of invalid inputs or unauthorized actions, updates, rollback, and recovery as applicable to the requirements and risk.
3. **Deploy and accept.** After satisfactory testing or validation, prepare accumulated changes for owner review. The owner integrates approved changes into `main`. For OS image changes, verify the signed public image, confirm existing functionality still works, and perform applicable physical workstation acceptance tests. Record final results and update permanent documentation. Obtain separate approval for operational release.

Do not stop for routine steps or create separate deliverables unnecessarily. Stop for required owner decisions or authorization, significant unresolved risks, technical blockers, or completion. Do not bypass safeguards or expand the task to avoid a blocker. Report changes, actual test results, unverified requirements, limitations, and outstanding owner actions. Distinguish tests written from tests executed, and record passes, failures, skipped tests, and deferred tests accurately.

## Development branch authorization

- **Image repo — `test-image`:** Persistent branch for candidate development, builds, and integration testing. Once the owner enables the required permissions and confirms signing and publication safeguards, agents may update this branch and repeat testing and corrections without intermediate approval.
- **Design repo — `main-staging`:** Persistent branch for accumulating, integrating, and validating changes intended for `main`. Create it from `main` if absent. Agents and human contributors may commit directly or merge pull requests into it. At the end of each project stage, the owner reviews and integrates approved changes into `main`; synchronize `main-staging` with `main` afterward and reuse it.
- Only the owner may commit or merge changes into either repository's `main` branch. Agents may prepare pull requests for owner review. Keep shared image changes consistent across branches and exclude test-only customizations from `main`. Preserve unrelated work and do not force-push or delete persistent branches.
- Both image branches may use the existing shared Cosign signing key during the current development phase. The owner accepts the risk that compromise of the shared key could affect both images. Separate signing keys or additional signing infrastructure are not required.
- Preserve image signing, repository integrity, private test-image publication, and credential protection. Never disclose signing secrets or publish unapproved production images. Branch restrictions and agent instructions alone do not protect privileged workflows from untrusted changes. Obtain explicit owner approval before changing trust anchors, signing credentials, privileged CI workflows, publication controls, repository permissions, or production security policy.

## Commits and pull requests

Use the simplest Git workflow appropriate to the scope and risk of the change.

- Commit routine, low-risk changes directly to `test-image` or `main-staging`, as applicable. Use temporary branches and pull requests for substantive, complex, experimental, or high-risk changes when isolation, review, or pre-integration validation adds value.
- Agents may create, update, and merge pull requests autonomously within authorized branches. Review changes and perform applicable validation before committing directly or merging.
- Respect task-specific instructions, required validation, and branch protection rules. Do not bypass restrictions or request owner intervention unless required by project policy, authorization limits, or an unresolved blocker.
- Remove temporary branches after successful integration when no longer needed. Do not create pull requests solely for administrative consistency when direct commits provide equivalent assurance.

## Execution and security boundaries

- Use the authenticated GitHub connector unless the owner authorizes another method. Do not obtain local repository credentials as a workaround.
- Use authorized execution environments and privileges. Verify the host, user identity, and OS deployment before making system changes. Prefer an agent environment outside the systems under test when available.
- Prefer authorized SSH for test-system inspection and privileged commands, and the Proxmox HTTP API with permissions limited to the test VM for power management, vm snapshot creation and restoration, and recovery from failed boots. Establish and verify these capabilities before relying on them. Request manual owner assistance only when a technical blocker prevents authorized execution or recovery. Confirm recovery is possible before destructive tests and keep evidence outside the storage being reverted. A vm snapshot does not replace testing native bootc rollback.
- Do not make unauthorized production or unrelated system changes, access unrelated credentials, or weaken security controls. Report unavailable execution capabilities rather than silently using a different environment.

## Image implementation and verification

- Preserve the pinned, verified Aurora-DX base, native package and dependency management, SELinux enforcing, Secure Boot compatibility, bootc deployment behavior, persistent data across OS changes, and established image signature verification. Prefer vendor defaults supplied by the image under `/usr`; preserve administrator overrides and document necessary exceptions.
- Reuse build scripts, Just recipes, and CI workflows. Run applicable `just check`, `just lint`, shell syntax and dependency checks. Retain existing image linting, signature verification, and checks before publication.
- Keep test-only changes in `test-image`. Publish signed test images to the private `ghcr.io/waynesherman/aurora-dx-nix-test` package and approved builds from `main` to the public `ghcr.io/waynesherman/aurora-dx-nix` package. Keep credentials, sensitive test evidence, and test-only software out of public images and commits.
- For candidate acceptance, record the source revision, CI run, base image digest, and signed output image digest. Independently verify the signature of the digest-pinned image before deployment. Confirm the running image digest and effective signature policy. Use the mutable test tag only for exploratory work.
- Test on authorized systems using native tools and suitable vm snapshots. Reuse `tests/nix/`, `tests/signing/`, and applicable component checks. Verify the changed functionality and confirm relevant existing functionality still works. Test the public OS image separately before accepting it for operational use. Keep component documentation alongside the implementation.
