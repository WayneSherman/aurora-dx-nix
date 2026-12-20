# Flatpak defaults

The build filters nine app and add-on declarations from Aurora's
`/usr/share/ublue-os/homebrew/system-flatpaks.Brewfile`. Aurora's
`ujust install-system-flatpaks` continues to consume the inherited Brewfiles
and honors its existing `TARGET_FLATPAK_FILE` override. The separate DX
Brewfile and native `flatpak-preinstall.service` retain their inherited
definitions. The build also removes the Fcitx migration and reinstall prompt
from Aurora's Flatpak login hook. The same hook still sets the GTK theme
overrides, and Plasma retains its own input method.

Installed Flatpaks, local configuration, trusted remotes and normal updates
remain under their existing Flatpak and Aurora mechanisms. Existing Fcitx or
other excluded apps can still be used, installed on demand, and updated.
Application and runtime versions and their persistent data need separate
recovery procedures from OS deployments.

## Remove inherited defaults after switching images

After booting the project image, run `ujust remove-default-flatpaks` from
a terminal in the desktop session. The build generates
`/usr/share/ublue-os/aurora-dx-nix/excluded-flatpaks.txt` from the same
exclusion array used to filter the Aurora Brewfile.

The command previews exact installed system refs, including excluded add-ons,
and requires explicit confirmation. It does not remove user-scope refs,
unrelated refs, unused runtimes, or application data. An excluded application
that was intentionally installed system-wide is also a cleanup target;
decline the prompt if it should be retained. The command is optional and
does not run automatically. Repeating it with no matching refs succeeds.

## Review a base image update

Inspect the exact base digest in `Containerfile`. Review the standard and DX
Brewfiles, the `install-system-flatpaks` recipe, native preinstall definitions
and service, and the privileged and user setup hooks. Review KWin's
`InputMethod` setting and the greeter's input method. Update
`build_files/remove-flatpaks.sh` if the provisioning layout changes. If the
Fcitx migration block changes, inspect the entire block and its invocation
before updating the guarded edit. An upstream removal of one of the expected
entries also requires review. Compare the built image's vendor files with
the pinned base and verify that the manifest and migration block have only
the intended deletions.

## Verify an installed candidate

1. Confirm the exact signed deployment and its signature enforcement using
   the image verification and recovery procedures. Record the starting
   system and user Flatpak refs, commits, remote configuration, and checksums
   of representative application settings and data. Include any previously
   installed excluded app available in the guest.
2. Boot the candidate and inspect the standard Brewfile, DX Brewfile and
   native preinstall definitions. Confirm that the expected vendor defaults
   are in effect and account for any administrator overrides. Verify KDE
   login, regular keyboard input, and a running desktop session.
3. Check the trusted remote configuration and use the normal Flatpak
   install, launch and update paths. Check native provisioning and, when a
   suitable fresh state is available, verify the retained apps are selected
   and excluded IDs are not automatically installed. Compare the system
   and user installations separately.
4. On a recoverable VM snapshot with excluded system refs, verify the cleanup
   preview, declined and EOF confirmation, confirmed removal, preservation of
   unrelated system refs, user refs and application data, and a successful
   repeat with no targets. Verify inventory failures are reported.
5. Run the applicable bootc update and native rollback sequence. Confirm the
   expected deployment after each reboot and compare the Flatpak refs,
   settings, and persistent data with the starting values. Use the VM
   snapshot for recovery outside the measured sequence.
