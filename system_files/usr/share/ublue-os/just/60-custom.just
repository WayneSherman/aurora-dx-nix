# Set up repository access and apply workstation configuration as the primary user.
[positional-arguments]
workstation-bootstrap branch='main':
    @/usr/libexec/aurora-dx-nix/workstation-bootstrap "$1"
