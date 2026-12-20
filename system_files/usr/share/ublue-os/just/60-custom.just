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
