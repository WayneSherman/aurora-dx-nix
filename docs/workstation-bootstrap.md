# Workstation bootstrap

After normal installation and first login, open a terminal as the primary
workstation user (UID 1000). Once the workstation configuration is ready and
approved, run:

```bash
ujust workstation-bootstrap
```

The helper uses Aurora's Homebrew to install mise when needed. The first run
creates a dedicated SSH key and opens the GitHub deploy-key page if the key
needs to be registered. Add the displayed public key with the hostname as its
title and leave **Allow write access** unchecked. If the browser does not open,
use the displayed URL. If you protect the key with a passphrase, use your
existing SSH agent or answer the SSH prompt.

The helper checks repository read access and asks for confirmation before mise
adopts and immediately applies the approved `main` branch. The resulting
checkout is normally at `~/.config/mise`. Keep privileged host changes in
separately authorized steps. An explicitly authorized VM test can use
`ujust workstation-bootstrap test/<branch>`.

## Status, application and recovery

Review local config, edits or Git history reported by the helper and preserve
them before resolving a conflict. Rerun the helper if setup stopped before
adoption. If mise created the checkout and application was interrupted, check
the checkout with the helper, resolve the failure, then resume with native
mise. Use Homebrew's mise from your regular user shell.

| Operation | Command |
| --- | --- |
| Check | `mise bootstrap status` |
| Preview | `mise bootstrap --dry-run` |
| Apply or resume | `MISE_SYSTEM_PACKAGES_SUDO=false mise bootstrap` |
| Update and apply | `MISE_SYSTEM_PACKAGES_SUDO=false mise bootstrap --update` |

Before applying or updating, confirm the Git origin, current branch, upstream,
and local state, including ignored overrides. For a review before updating,
fetch and inspect the incoming diff with Git. After a successful application,
record the checkout's `git rev-parse HEAD` and verify the expected result.
The helper reports an existing checkout without reapplying or updating it.

If the key is lost or compromised, revoke its deploy key on GitHub. To replace
a retired or compromised key, move only
`~/.ssh/id_ed25519_github_workstation` and its `.pub` companion out of the
active SSH directory, then rerun the helper and register the new public key.
Each workstation needs its own key.
