# Set up repository access and apply workstation configuration as the primary user.
[positional-arguments]
workstation-bootstrap branch='main':
    @/usr/libexec/aurora-dx-nix/workstation-bootstrap "$1"

# Explicitly validate and remove redundant local project image trust overrides.
migrate-image-trust:
    sudo -H /usr/bin/bash /usr/libexec/aurora-dx-nix/prepare-project-image-trust.sh --migrate
