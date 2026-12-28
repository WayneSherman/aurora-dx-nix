# Host RPMs

`build_files/rpm-host-packages.sh` declares additional host RPMs for both images. The build keeps packages already supplied by Aurora-DX and installs missing ones from Fedora's `fedora`, `updates`, and `updates-archive` repositories. DNF checks package signatures and uses the base image's repository metadata verification settings. Nix remains in `build_files/nix.sh` and uses the same Fedora repositories and package-signature enforcement.

On the Fedora 45 Aurora-DX base inspected on 2026-12-11, `fedora` and `updates` use Fedora's HTTPS MirrorManager metalinks. `updates-archive` uses Fedora's HTTPS archive. DNF reported `pkg_gpgcheck=1` and `repo_gpgcheck=0` for all three. Forcing metadata signature checking in a disposable container failed for each repository because its `repomd.xml.asc` returned HTTP 404. The mirror metalinks supply metadata hashes, and downloaded RPMs still require Fedora package signatures. The build fails if a selected repository is unavailable. Repeat the check when changing Fedora releases or repository definitions.

Remmina includes built-in SSH and SFTP support. The image explicitly installs the Fedora RDP, VNC (including incoming VNC), SPICE, X2Go and Secret Service plugins. The WWW plugin (`remmina-plugins-www`) is not explicitly installed.

Open Remmina with `GDK_BACKEND=x11 remmina` for X2Go sessions under KDE Wayland. This runs Remmina through XWayland. Fedora's Remmina Secret plugin provides keyring-backed credential storage. The build checks PyHoca's feature probe and applies a PyHoca-only warning workaround when Fedora's Python packages emit syntax warnings that break X2Go discovery.

## Private test image

The optional `build_files/rpm-proprietary-packages.sh` installs official Chrome, Beyond Compare, and Zoom RPMs only on `test-image`. The resulting image is published exclusively to the private registry package. Each RPM is verified against its vendor's pinned signing-key fingerprint in an isolated RPM keyring before installation. The private build uses Google's signed Chrome Stable download and versioned downloads for Beyond Compare and Zoom. For Beyond Compare and Zoom, find the Fedora or RPM release on the [Scooter Software downloads page](https://www.scootersoftware.com/download) or the [Zoom Download Center](https://zoom.us/download). Use the vendor-provided versioned URL. Download and verify the RPM with the same isolated vendor keyring and pinned fingerprint used by the installer. After verification, run `rpm -qp --qf '%{NAME} %{VERSION}-%{RELEASE}.%{ARCH}\\n' <downloaded-rpm>` and compare the result with the vendor release and the intended `x86_64` package. Update `bcompare_version` or `zoom_version` in the installer in a pull request targeting `test-image`. The installer derives the download URL and compares the authenticated package version with that setting. Obtain owner approval for signing key changes. Confirm the expected version in the signed candidate. For Chrome, each image build resolves the publisher's current signed RPM and reports the installed version.

Chrome and Beyond Compare repository setup is disabled and Chrome's package-maintenance cron entry is removed. The private ChatGPT Desktop installer also removes the package-supplied `/etc/yum.repos.d/chatgpt.repo`. Build-time checks reject enabled vendor RPM repositories and a remaining Chrome cron updater. Update the applications by rebuilding the image and deploying it through bootc. User settings and licenses belong in the user's persistent storage.

### Chrome and Zoom payload relocation

Aurora-DX uses a symbolic link from `/opt` to `/var/opt`, which is persistent writable storage outside the deployment-specific OS filesystem.

Chrome and Zoom are installed normally using DNF5 during the OS image build. After installation, `rpm-proprietary-packages.sh` moves their application payloads into image-backed storage:

| Original location | Image-backed location |
|---|---|
| `/opt/google/chrome` | `/usr/lib/opt/google/chrome` |
| `/opt/zoom` | `/usr/lib/opt/zoom` |

This is a post-installation filesystem relocation, not an RPM or DNF relocation feature. The build verifies the relocated executables and rejects a remaining vendor payload at the original `/var/opt` paths.

The build installs a systemd-tmpfiles configuration that creates symbolic links at boot, preserving the original vendor application paths. Existing local payloads are not overwritten.

This approach:

- Preserves Aurora's existing `/opt` filesystem layout.
- Includes application binaries in the OS image.
- Delivers application updates through normal bootc updates.
- Restores the corresponding application binaries during native bootc rollback.
- Preserves persistent user application data.

**Accepted limitations:** The RPM database retains the original vendor-defined file paths. RPM file verification, removal, and reinstallation may therefore behave differently from a conventional RPM installation. This is acceptable because the applications are installed during OS image builds and managed through bootc rather than runtime RPM transactions.

The symbolic links may persist in `/var/opt` after rollback to an image that does not contain the corresponding applications.
