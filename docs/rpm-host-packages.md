# Host RPMs

`build_files/rpm-host-packages.sh` declares additional host RPMs for both images. The build keeps packages already supplied by Aurora-DX and installs missing ones from Fedora's `fedora`, `updates`, and `updates-archive` repositories. DNF checks package signatures and uses the base image's repository metadata verification settings. Nix remains in `build_files/nix.sh`.

Open Remmina with `GDK_BACKEND=x11 remmina` for X2Go sessions under KDE Wayland. This runs Remmina through XWayland. Fedora's Remmina Secret plugin provides keyring-backed credential storage. The build checks PyHoca's feature probe and applies a PyHoca-only warning workaround when Fedora's Python packages emit syntax warnings that break X2Go discovery.

## Private test image

The optional `build_files/rpm-proprietary-packages.sh` installs official Chrome, Beyond Compare, and Zoom RPMs only on `test-image`. The resulting image is published exclusively to the private registry package. Each RPM is verified against its vendor's pinned signing-key fingerprint in an isolated RPM keyring before installation. The private build uses Google's signed Chrome Stable download and versioned downloads for Beyond Compare and Zoom. To update a versioned download, use the vendor's release link, verify the RPM and update the URL in the installer. Obtain owner approval for signing key changes.

Chrome and Beyond Compare repository setup is disabled and Chrome's package-maintenance cron entry is removed. Update the applications by rebuilding the image and deploying it through bootc. User settings and licenses belong in the user's persistent storage.

Where Aurora links `/opt` into `/var/opt`, Chrome and Zoom are stored under `/usr/lib/opt`. At boot, systemd-tmpfiles creates the two vendor-path links as needed. If a machine already has a local installation at `/var/opt/google/chrome` or `/var/opt/zoom`, have the owner back it up and clear the conflicting path before deployment. On rollback to an image without the applications, those links can remain in `/var` and resolve again when a deployment contains the payloads.
