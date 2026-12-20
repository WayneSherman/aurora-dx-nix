# Set up repository access and apply complete workstation configuration.
[positional-arguments]
bootstrap-workstation-full branch='main':
    @/usr/libexec/aurora-dx-nix/bootstrap-aurora-dx-nix-workstation full "$1"

# Set up repository access and mise without running component setup tasks.
[positional-arguments]
bootstrap-workstation-mise branch='main':
    @/usr/libexec/aurora-dx-nix/bootstrap-aurora-dx-nix-workstation mise "$1"

# Explicitly validate and remove redundant local project image trust overrides.
migrate-image-trust:
    sudo -H /usr/libexec/aurora-dx-nix/bootstrap-aurora-dx-nix-image.py migrate-to-image-trust

# Remove excluded Aurora defaults from the system Flatpak installation.
remove-default-flatpaks:
    #!/usr/bin/env bash
    set -euo pipefail
    manifest=/usr/share/ublue-os/aurora-dx-nix/excluded-flatpaks.txt
    mapfile -t excluded < "$manifest"
    installed=$(flatpak list --system --columns=ref)
    targets=()
    while IFS= read -r ref; do
        for id in "${excluded[@]}"; do
            case "$ref" in
                "$id"/*|app/"$id"/*|runtime/"$id"/*)
                    targets+=("$ref")
                    break
                    ;;
            esac
        done
    done <<< "$installed"
    if (( ${#targets[@]} == 0 )); then
        echo "No excluded system Flatpaks installed."
        exit 0
    fi
    printf 'System Flatpaks to remove:\n'
    printf '  %s\n' "${targets[@]}"
    if ! read -r -p 'Uninstall these Flatpaks? [y/N] ' answer || [[ ! "$answer" =~ ^[Yy]([Ee][Ss])?$ ]]; then
        echo "Cancelled."
        exit 0
    fi
    flatpak uninstall --system --noninteractive --no-related "${targets[@]}"
