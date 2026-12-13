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
checkout is normally at `~/.config/mise`. Run mise as the primary user; native mise resources may use sudo for
owner-approved host changes. Sensitive operations retain their required
interactive authorization. An explicitly authorized VM test can use
`ujust workstation-bootstrap test/<branch>`.

## Status, application and recovery

Rerun the helper if setup stopped before adoption or to restore SSH access
or missing mise. If the global configuration directory already contains files,
the helper preserves them, ensures authentication and mise are available, and
exits without adopting, applying or updating configuration. It does not validate
the existing checkout or scan its contents. Review the existing repository and
configuration before resuming an interrupted apply with native mise. Use Homebrew's mise from your regular user shell. Mise uses its native privilege elevation when required; do not run the entire
bootstrap with sudo. Normal commands require no environment-variable prefix.
Sudo may reuse cached authorization. Custom tasks must observe the same
owner-approved scope and sensitive-operation authorization requirements.
If a previous experimental deployment left a local mise sudo override,
review it and remove only that obsolete restriction before testing.

| Operation | Command |
| --- | --- |
| Check | `mise bootstrap status` |
| Preview | `mise bootstrap --dry-run` |
| Apply or resume | `mise bootstrap` |
| Update and apply | `mise bootstrap --update` |

Before applying or updating, confirm the Git origin, current branch, upstream,
and local state, including ignored configuration overrides and task inputs.
Unrelated ignored logs and caches are permitted; do not reference unreviewed
local files from managed configuration or tasks. For a review before updating,
fetch and inspect the incoming diff with Git. After a successful application,
record the checkout's `git rev-parse HEAD` and verify the expected result.
Use native Git and mise tools for these checks and any conflict resolution;
the helper does not manage the checkout after initial adoption.

If the key is lost or compromised, revoke its deploy key on GitHub. To replace
a retired or compromised key, move only
`~/.ssh/id_ed25519_github_workstation` and its `.pub` companion out of the
active SSH directory, then rerun the helper and register the new public key.
Each workstation needs its own key.

## GitHub host key maintenance

The image supplies the trusted GitHub Ed25519 host key in
`system_files/usr/share/aurora-dx-nix/github-workstation-known-hosts` (installed
at `/usr/share/aurora-dx-nix/github-workstation-known-hosts`). A changed host key
must stop authentication. Do not disable strict host verification or accept an
unverified replacement. If GitHub announces a rotation, verify the new key and
fingerprint against [GitHub's published SSH fingerprints](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/githubs-ssh-key-fingerprints)
and the official rotation announcement. With owner approval, update the image
source file, verify the fingerprint with `ssh-keygen -lf`, build and sign the
candidate, and verify repository access and rejection of an incorrect key in
the test VM before normal image integration. Deploy the accepted signed image
through the normal bootc update process. No automatic key rotation is used.
