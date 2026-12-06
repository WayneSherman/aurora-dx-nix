# AGENTS.md

## Repository scope and sources of truth

This public image repo owns the custom Aurora-DX bootc OS image definition, embedded configuration, system services, CI builds, and associated tests and component documentation. System-wide requirements, terminology, architecture, plans, and cross-repository acceptance records belong in `WayneSherman/aurora-dx-nix-design`; installed-workstation host and user configuration belongs in the workstation config repo.

Start with [README.md](README.md), `Containerfile`, `build_files/`, `system_files/`, `Justfile`, and relevant `docs/`, `tests/`, and `.github/workflows/` files. Consult the authoritative system specification, terminology, relevant plan, and deployment runbook in the design repo through authorized access. Keep this policy in harmony with the design repo's AGENTS.md.

## Development approach

- Implement the stated objective in accordance with the system specification, terminology, applicable accepted decisions, and repository instructions. Inspect current source and relevant upstream behavior before changing it.
- Prefer the simplest direct implementation that meets actual requirements. Reuse native Aurora, Fedora, bootc, and other established mechanisms, tools, and infrastructure. Use practical inspection and experimentation to resolve uncertainty when more efficient than theoretical research.
- Make focused changes; preserve existing behavior outside the task. Avoid speculative requirements, unnecessary abstractions, redundant checks, and unrelated improvements.
- Scale research, planning, verification, and documentation to complexity and risk. A brief task description is sufficient for straightforward changes; use a concise plan or reviewed design where warranted.
- Treat review findings according to impact: resolve demonstrated deficiencies and unmet requirements, selectively adopt beneficial improvements, and defer optional refinements.
- Maintain one authoritative source for each requirement, configuration, and procedure. Avoid duplicating information available in source, CI results, commits, or pull requests.

## AI-assisted engineering and automation

The goal is to automate engineering work rather than spend excessive engineering effort creating automation.

Prefer direct agent execution using existing tools, native commands, and established APIs. Inspect actual system state, execute operations, evaluate results, diagnose failures, and adapt within authorized boundaries. Use persistent automation only when repeatability, reliability, security, operational consistency, or reduced future effort justifies its creation and maintenance. Do not create scripts, frameworks, orchestration systems, or elaborate test harnesses merely to automate work an authorized agent can perform effectively with existing tools. Retain useful existing automation.

## Implementation and integration

1. **Investigate and design.** Identify requirements and acceptance criteria, inspect native capabilities, resolve material uncertainties, and select the simplest suitable approach. Obtain owner approval for significant design decisions or material changes to requirements or security boundaries.
2. **Implement and verify.** Perform implementation, source checks, candidate builds, testing, troubleshooting, and corrections as one continuous activity where authorized. Reuse existing CI, tests, and deployment procedures. Run direct native checks when sufficient; automate additional tests only where justified. Scale positive, negative, lifecycle, and recovery tests to risk and applicable requirements.
3. **Deploy and accept.** Once candidate verification is satisfactory, prepare the appropriate pull request(s) for owner review. The owner integrates approved changes into `main`. Verify applicable signed public-image regression and physical workstation acceptance, then consolidate the final results and update necessary permanent documentation. Operational release approval remains separate.

Continue through routine engineering steps without intermediate approval or separate deliverables. Stop for material design decisions, required authorization, significant unresolved risk, technical blockers, or completion. Do not bypass safeguards or expand scope to avoid a blocker. Report changes, exact verification results, unverified criteria, limitations, and required owner actions concisely. Distinguish authored checks from executed checks and actual passes from failures, skips, and deferrals; never claim unexecuted work passed.

## Development branch authorization

- The image repo's `test-image` branch is an AI-managed integration and testing branch. Once the owner enables the required repository permissions and confirms signing and publication protections, authorized agents may commit directly, create branches and pull requests, merge pull requests into `test-image`, trigger candidate builds, and iterate through integration testing without intermediate owner approval. Use a feature branch when isolation or review is useful; direct updates are allowed for focused changes. Respect task-specific instructions requiring a pull request or a stop.
- `main` in both repos remains authoritative and owner-controlled. Agents may prepare feature branches and pull requests targeting `main`; only the owner integrates approved changes into `main`. The image repo's relaxed test-branch policy does not authorize direct changes to the design repo's `main` or any other protected branch.
- Develop shared changes once and synchronize accepted changes without overwriting unrelated work or including test-only customizations in `main`. Preserve history; do not force-push or delete publishing branches.
- Retain repository integrity, image signing, private test publication, and credential protection. Do not change trust anchors, signing credentials, privileged CI or publication controls, repository permissions, or production security policy without explicit owner approval. Both `main` and `test-image` may use the existing shared project Cosign signing key during the current development phase. The owner accepts the associated shared-trust risk; separate signing keys or additional signing infrastructure are not required. Preserve existing credential protection and publication safeguards: never disclose signing secrets or publish unapproved production images. Branch restrictions and agent instructions alone do not isolate privileged workflows. Do not bypass existing repository enforcement while the transition is pending.

## Execution and security boundaries

Use the authenticated GitHub connector for repository operations unless the owner explicitly authorizes another method. Do not request or provision local repository credentials for an agent as a workaround. Use only authorized execution environments and privileges; verify the actual host, identity, and deployment before modifying a system. Prefer a stable agent environment outside the systems under test when available. Use authorized SSH and scoped management APIs for test-system inspection, reboots, and vm snapshots rather than requiring manual coordination of routine operations. Confirm recoverability before destructive tests; keep evidence outside rollback scope. A vm snapshot is not a substitute for native bootc rollback testing. Do not perform production or unrelated system changes, access unrelated credentials, or weaken security controls. Report unavailable execution capabilities rather than silently substituting an environment.

## Image implementation and verification

- Preserve the pinned and verified Aurora-DX base, native package and dependency management, SELinux enforcing, Secure Boot compatibility, bootc deployment and persistent state semantics, and established image trust. Prefer image-managed vendor defaults under `/usr`; document necessary exceptions and preserve administrator overrides.
- Use existing build scripts, Just recipes, and CI. Run applicable `just check`, `just lint`, shell syntax and dependency checks; use the existing image lint, signature verification and publication gates. Avoid introducing duplicate build or test infrastructure.
- Keep test-only changes in `test-image`. Publish signed candidates to the private `ghcr.io/waynesherman/aurora-dx-nix-test` package and accepted public builds from `main` to `ghcr.io/waynesherman/aurora-dx-nix`. Never include private credentials, sensitive test evidence or test-only software in public images or commits.
- For candidate acceptance, identify the exact source revision, CI run, base and signed output digest. Independently verify the signed immutable reference before deployment; confirm the actual booted digest and effective signature policy. Use the mutable test tag only for exploratory work.
- Test on authorized systems using existing native tools and suitable vm snapshots. Reuse `tests/nix/`, `tests/signing/`, and relevant component checks when applicable; run targeted tests for the change and relevant regressions. Verify the public candidate separately before operational acceptance. Keep component documentation alongside the implementation.
