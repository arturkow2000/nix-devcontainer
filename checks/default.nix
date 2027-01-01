# Everything here is run by nix flake check. Container tests are separate as
# these need Docker, see tests/default.nix.
{
  pkgs,
  packages,
}:
let
  inherit (pkgs) lib;

  isVendored = file: lib.hasPrefix "# Vendored from nixpkgs" (builtins.readFile file);
  toRelative = file: lib.removePrefix "${toString ../.}/" (toString file);

  treefmt = pkgs.treefmt.withConfig {
    runtimeInputs = with pkgs; [
      nixfmt
      ruff
      rustfmt
    ];
    settings = {
      tree-root-file = "flake.nix";
      on-unmatched = "debug";
      # Keep files from nixpkgs as they are, so these are easy to compare with
      # upstream.
      excludes = [
        # Adapted by hand.
        "modules/nixos/programs/fish.nix"
        "modules/nixos/programs/nix-ld.nix"
        "modules/nixos/programs/shadow.nix"
      ]
      ++ map toRelative (
        lib.filter (file: lib.hasSuffix ".nix" (toString file) && isVendored file) (
          lib.filesystem.listFilesRecursive ../modules
        )
      );
      formatter = {
        nixfmt = {
          command = "nixfmt";
          includes = [ "*.nix" ];
        };
        ruff = {
          command = "ruff";
          options = [ "format" ];
          includes = [ "*.py" ];
        };
        rustfmt = {
          command = "rustfmt";
          options = [
            "--edition"
            "2024"
          ];
          includes = [ "*.rs" ];
        };
      };
    };
  };

  checks = packages // {
    formatting = treefmt.check ../.;
  };

  # New versions of these tools come with new lints, so these can start failing
  # just because of nixpkgs update.
  lints = {
    # Covers entire workspace, nix2docker is used only for its dependencies.
    clippy = packages.nix2docker.overrideAttrs (prev: {
      name = "clippy";
      nativeBuildInputs = prev.nativeBuildInputs ++ [ pkgs.clippy ];
      buildPhase = ''
        runHook preBuild
        cargo clippy --offline --workspace --all-targets -- --deny warnings
        runHook postBuild
      '';
      doCheck = false;
      installPhase = "touch $out";
    });

    workflows =
      pkgs.runCommand "check-workflows"
        {
          nativeBuildInputs = with pkgs; [
            actionlint
            shellcheck
            zizmor
          ];
        }
        ''
          cd ${../.github}
          actionlint workflows/*.yml
          shellcheck scripts/*.sh
          zizmor --offline --no-progress .
          touch $out
        '';
  };
in
{
  formatter = treefmt;
  checks = checks // lints;
  # Must pass for nixpkgs to be updated.
  updateChecks = pkgs.linkFarm "update-checks" checks;
}
