{
  description = "Aurora-DX Nix integration test fixture";
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";

  outputs = { nixpkgs, ... }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      # Pure evaluation uses a fixed value; the guest passes a unique value for a real build.
      nonce = builtins.getEnv "AURORA_NIX_TEST_NONCE";
    in {
      packages.${system} = {
        inherit (pkgs) hello;
        sandboxProbe = pkgs.runCommandNoCC
          "aurora-nix-sandbox-${if nonce == "" then "eval" else nonce}"
          { allowSubstitutes = false; preferLocalBuild = true; }
          ''
            test ! -e /var/tmp/aurora-nix-test-visible-on-host
            mkdir -p "$out"
            printf '%s\n' sandbox-ok > "$out/result"
          '';
      };

      devShells.${system}.default = pkgs.mkShellNoCC {
        packages = [ pkgs.hello ];
      };
    };
}
