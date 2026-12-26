# Container tests, executed under host's Docker.
#
# Images are loaded using nix-snapshotter, so their contents are used directly
# from the Nix store instead of being copied. Requires Docker configured as
# described in docs/nix-snapshotter.md, and access to containerd socket.
#
# These can't be exposed as flake checks as Docker isn't available in the build
# sandbox. Use instead:
#   nix run .#tests.all
#   nix run .#tests.<name>
{ pkgs }:
let
  inherit (pkgs) lib;

  mkContainerTest =
    {
      name,
      # Arguments for mkDevcontainer.
      container ? { },
      # Bash script to run in the container as the default user.
      script,
      # In seconds, applies only to the script.
      timeout ? 120,
    }:
    let
      image = pkgs.mkDevcontainer (container // { name = "nix-devcontainer-test-${name}"; });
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
          --tag "$id:latest" --expire ${toString (timeout + 3600)}

        # Extra arguments are passed to docker run.
        timeout --kill-after=10 ${toString timeout} \
          docker run --rm --name "$id" --pull never --network none \
          --volume ${testScript}:/test.sh:ro \
          "$@" "$id:latest" bash /test.sh
      '';
    };

  tests = lib.mapAttrs (name: args: mkContainerTest (args // { inherit name; })) (
    import ./cc.nix { inherit pkgs; } // import ./home.nix { inherit pkgs; }
  );
in
tests
// {
  all = pkgs.writeShellApplication {
    name = "test-all";
    text = ''
      # Stop on Ctrl-C instead of moving on to the next test.
      trap 'echo; exit 130' INT
      failed=()
      ${lib.concatStrings (
        lib.mapAttrsToList (name: test: ''
          printf '=== %s: ' ${name}
          if output="$(${lib.getExe test} 2>&1)"; then
            echo ok
          else
            echo FAILED
            printf '%s\n' "$output"
            failed+=(${name})
          fi
        '') tests
      )}
      if [ "''${#failed[@]}" -gt 0 ]; then
        echo "Failed tests: ''${failed[*]}" >&2
        exit 1
      fi
    '';
  };
}
