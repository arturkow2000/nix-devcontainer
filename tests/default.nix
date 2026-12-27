# Container tests, executed under host's Docker.
#
# Images are loaded using nix-snapshotter, so their contents are used directly
# from the Nix store instead of being copied. Requires Docker configured as
# described in docs/nix-snapshotter.md, and access to containerd socket.
#
# These can't be exposed as flake checks as Docker isn't available in the build
# sandbox. Use instead:
#   nix run .#tests.all                 run everything in parallel
#   nix run .#tests.all -- 'cc-*' -j 2  only some of tests, 2 at a time
#   nix run .#tests.<name>              single test, with live output
#
# If host's Docker isn't configured for nix-snapshotter, see private-docker.nix.
{
  pkgs,
  nix-snapshotter,
}:
let
  inherit (pkgs) lib;

  # Use the same nixpkgs instance for all containers, evaluating separate one for
  # each of them takes most of the time.
  mkDevcontainer =
    modules: pkgs.mkDevcontainer.override { modules = [ { nixpkgs.pkgs = pkgs; } ] ++ modules; };

  mkContainerTest =
    {
      name,
      # Arguments for mkDevcontainer.
      container ? { },
      # Additional NixOS modules.
      modules ? [ ],
      # Bash script to run in the container as the default user.
      script,
      # In seconds, applies only to the script.
      timeout ? 120,
    }:
    let
      image = mkDevcontainer modules (container // { name = "nix-devcontainer-test-${name}"; });
      testScript = pkgs.writeText "test-${name}.sh" ''
        set -euo pipefail

        # Usage: assertEq <actual> <expected>
        assertEq() {
          if [ "$1" != "$2" ]; then
            echo "assertion failed: expected '$2', got '$1'" >&2
            exit 1
          fi
        }

        ${script}
      '';
    in
    pkgs.writeShellApplication {
      name = "test-${name}";
      # Docker client is deliberately taken from the host.
      runtimeInputs = [ pkgs.coreutils ];
      text = ''
        driver="$(docker info --format '{{.Driver}}')"
        if [ "$driver" != nix ]; then
          echo "Docker must use the nix storage driver (is: '$driver'), see docs/nix-snapshotter.md" >&2
          exit 1
        fi

        # Unique, so we never replace existing images and concurrent runs don't collide.
        id="nix-devcontainer-test-${name}-$(date +%s)-$$"
        cleanup() {
          docker container rm --force "$id" >/dev/null 2>&1 || true
          docker image rm --force "$id:latest" >/dev/null 2>&1 || true
        }
        trap cleanup EXIT

        # If we get killed before cleanup, containerd garbage collects the image
        # once it expires.
        ${lib.getExe image.useNixSnapshotter.copyToDockerDaemon} \
          --address "''${CONTAINERD_ADDRESS:-/run/containerd/containerd.sock}" \
          --tag "$id:latest" --expire ${toString (timeout + 3600)}

        # Extra arguments are passed to docker run.
        # Run in background, bash delays traps until foreground process exits so
        # Ctrl-C wouldn't work.
        timeout --kill-after=10 ${toString timeout} \
          docker run --rm --name "$id" --pull never --network none \
          --volume ${testScript}:/test.sh:ro \
          "$@" "$id:latest" bash /test.sh &
        wait $!
      '';
    };

  tests = lib.mapAttrs (name: args: mkContainerTest (args // { inherit name; })) (
    import ./cc.nix { inherit pkgs; }
    // import ./home.nix { inherit pkgs; }
    // import ./users.nix { inherit pkgs; }
  );
in
tests
// {
  private-docker = pkgs.callPackage ./private-docker.nix { inherit nix-snapshotter; };

  all = pkgs.writeShellScriptBin "test-all" ''
    exec ${lib.getExe pkgs.python3} ${./runner.py} ${
      pkgs.writeText "tests.json" (builtins.toJSON (lib.mapAttrs (_: lib.getExe) tests))
    } "$@"
  '';
}
