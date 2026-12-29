{
  description = "Nix devcontainer";

  # Used only when running this flake directly, see README.md for using the cache
  # from other flakes.
  nixConfig = {
    extra-substituters = [ "https://nix-devcontainer.cachix.org" ];
    extra-trusted-public-keys = [
      "nix-devcontainer.cachix.org-1:Dr+30ndW5r72+6FQ44StosFu89s+7bYdGLdrdMUDyB0="
    ];
  };

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-parts.url = "github:hercules-ci/flake-parts";
    nix2container = {
      url = "github:nlewo/nix2container";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nix-snapshotter = {
      url = "github:pdtpartners/nix-snapshotter";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      flake-parts,
      ...
    }@inputs:
    flake-parts.lib.mkFlake { inherit inputs; } {
      systems = [ "x86_64-linux" ];
      imports = [ ./lib ];

      flake.overlays =
        let
          overlay = final: prev: {
            mkDevcontainer = self.lib.mkDevcontainer.override {
              modules = [
                {
                  nixpkgs.hostPlatform = prev.stdenv.hostPlatform;
                }
              ];
            };
          };
        in
        {
          default = overlay;
          nix-devcontainer = overlay;
        };

      perSystem =
        {
          system,
          inputs',
          config,
          ...
        }:
        let
          devPackages = with pkgs; [ llvmPackages_latest.clang ];
          pkgs = inputs'.nixpkgs.legacyPackages.extend self.overlays.nix-devcontainer;
          checks = import ./checks {
            inherit pkgs;
            inherit (config) packages;
          };
        in
        {
          devShells.clang = pkgs.mkShellNoCC {
            packages = devPackages;
          };
          packages.nix2docker = pkgs.callPackage ./packages/nix2docker.nix { };
          packages.mklayer = pkgs.callPackage ./packages/mklayer.nix { };
          packages.umoci = pkgs.callPackage ./packages/umoci.nix { };
          packages.container-clang = pkgs.mkDevcontainer {
            name = "nix-devcontainer-clang";
            packages = devPackages;
          };
          inherit (checks) checks formatter;
          # Private stuff for CI/CD, kept as legacy so they are hidden from nix flake show.
          legacyPackages =
            let
              inherit (inputs.nixpkgs) lib;
              baseModules = import ./modules/nixos/module-list.nix {
                __nixpkgs_path = pkgs.path;
              };
              optionsToJSON =
                { options }:
                let
                  rawOpts = builtins.listToAttrs (
                    map (value: {
                      inherit (value) name;
                      inherit value;
                    }) (lib.optionAttrSetToDocList options)
                  );
                  filterEntries = n: v: !lib.any (v: v == "_module") v.loc && v.visible && !v.internal;
                  filterFields =
                    v:
                    removeAttrs v [
                      "declarations"
                      "loc"
                      "name"
                      "visible"
                      "internal"
                    ];
                in
                lib.pipe rawOpts [
                  (lib.filterAttrs filterEntries)
                  (lib.mapAttrs (_: filterFields))
                  builtins.toJSON
                ];
              optionsToJSONDrv =
                args:
                let
                  options = optionsToJSON args;
                in
                pkgs.runCommand "options.json"
                  {
                    nativeBuildInputs = with pkgs; [ jq ];
                    passAsFile = [ "options" ];
                    options = builtins.unsafeDiscardStringContext options;
                  }
                  ''
                    cat "$optionsPath" | jq > "$out"
                  '';
            in
            rec {
              # Subset of checks used by automatic nixpkgs updates.
              update-checks = checks.updateChecks;
              # Tools used for building any devcontainer which aren't available on
              # cache.nixos.org, pushed by CI to our own binary cache. Images aren't
              # included, everyone builds their own.
              cached = pkgs.linkFarm "cached" {
                inherit (config.packages) mklayer nix2docker umoci;
                inherit (inputs'.nix-snapshotter.packages) nix-snapshotter;
                inherit (inputs'.nix2container.packages) nix2container-bin skopeo-nix2container;
              };
              # Container tests, see tests/default.nix.
              tests = import ./tests {
                inherit pkgs;
                inherit (inputs'.nix-snapshotter.packages) nix-snapshotter;
              };
              __nix-devcontainer-options = optionsToJSONDrv {
                options =
                  (lib.evalModules {
                    modules = baseModules ++ [
                      {
                        # Required, or eval will fail.
                        nixpkgs.hostPlatform = system;
                      }
                    ];
                  }).options;
              };
              __nixos-options = optionsToJSONDrv {
                options =
                  (lib.nixosSystem {
                    modules = [
                      ({ config, ... }: {
                        # Required, or eval will fail.
                        nixpkgs.hostPlatform = system;
                        # silence warning
                        system.stateVersion = config.system.nixos.release;
                      })
                    ];
                  }).options;
              };
              # Small helper for quicker comparison.
              compare-options = pkgs.writeShellScriptBin "compare-options" ''
                ${lib.getExe pkgs.python3} ${./util/compare-options.py} ${__nixos-options} ${__nix-devcontainer-options}
              '';
            };
        };
    };
}
