# Set up repository access and apply workstation configuration as the primary user.
[positional-arguments]
bootstrap-aurora-dx-nix-workstation branch='main':
    @/usr/libexec/aurora-dx-nix/bootstrap-aurora-dx-nix-workstation "$1"

# Explicitly validate and remove redundant local project image trust overrides.
migrate-image-trust:
    sudo -H /usr/libexec/aurora-dx-nix/bootstrap-aurora-dx-nix-image.py migrate-to-image-trust
