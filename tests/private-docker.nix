# Runs a command with a private Docker instance using nix-snapshotter, for
# machines where host's Docker isn't configured for that (like CI runners).
#
# Doesn't touch host's Docker. Everything is kept in a temporary directory which
# is removed on exit. Must be run as root:
#   sudo "$(nix build --no-link --print-out-paths .#tests.private-docker)/bin/private-docker" \
#     nix run .#tests.all
{
  lib,
  writeShellApplication,
  writeText,
  coreutils,
  containerd,
  docker,
  gnugrep,
  iptables,
  kmod,
  nix,
  nix-snapshotter,
  runc,
  stdenv,
  util-linux,
}:
let
  # @state@ is replaced at runtime.
  containerdConfig = writeText "containerd.toml" ''
    version = 3
    root = "@state@/containerd"
    state = "@state@/run/containerd"

    [grpc]
    address = "@state@/containerd.sock"

    [[plugins."io.containerd.transfer.v1.local".unpack_config]]
    differ = "walking"
    platform = "linux/${stdenv.hostPlatform.go.GOARCH}"
    snapshotter = "nix"

    [proxy_plugins.nix]
    type = "snapshot"
    address = "@state@/nix-snapshotter.sock"
  '';
  dockerConfig = writeText "daemon.json" (
    builtins.toJSON {
      features.containerd-snapshotter = true;
      storage-driver = "nix";
      # Tests don't use network, leave host's firewall alone.
      bridge = "none";
      iptables = false;
      ip6tables = false;
    }
  );
in
writeShellApplication {
  name = "private-docker";
  runtimeInputs = [
    containerd
    coreutils
    docker
    gnugrep
    iptables
    kmod
    nix
    nix-snapshotter
    runc
    util-linux
  ];
  text = ''
    if [ "$(id -u)" != 0 ]; then
      echo "private-docker must be run as root" >&2
      exit 1
    fi
    if [ $# = 0 ]; then
      echo "Usage: private-docker <command> [args...]" >&2
      exit 1
    fi

    # Keep the path short, length of unix socket path is limited.
    state="$(mktemp -d --tmpdir private-docker.XXXXXX)"
    mkdir "$state/run"
    pids=()
    # shellcheck disable=SC2329 # called by trap
    cleanup() {
      status=$?
      trap - EXIT
      if [ "$status" != 0 ]; then
        grep --with-filename --invert-match level=info "$state"/*.log | tail -n 50 >&2 || true
      fi
      # Reverse order, dockerd needs containerd to shut down.
      for ((i = ''${#pids[@]} - 1; i >= 0; i--)); do
        kill "''${pids[i]}" 2>/dev/null || true
        wait "''${pids[i]}" 2>/dev/null || true
      done
      # Never delete through a leftover mount.
      findmnt --raw --noheadings --output TARGET | { grep -F "$state/" || true; } | sort -r |
        while read -r target; do umount "$target" || true; done
      rm -rf --one-file-system "$state"
      exit "$status"
    }
    trap cleanup EXIT

    # Usage: start <name> <socket> <command> [args...]
    start() {
      local name="$1" socket="$2"
      shift 2
      "$@" >"$state/$name.log" 2>&1 &
      local pid=$!
      pids+=("$pid")
      for _ in $(seq 300); do
        if [ -S "$socket" ]; then
          return
        fi
        if ! kill -0 "$pid" 2>/dev/null; then
          break
        fi
        sleep 0.1
      done
      echo "$name failed to start" >&2
      exit 1
    }

    substituteConfig() {
      local contents
      contents="$(<"$1")"
      echo "''${contents//@state@/"$state"}" >"$2"
    }
    substituteConfig ${containerdConfig} "$state/containerd.toml"
    touch "$state/nix-snapshotter.toml"

    start nix-snapshotter "$state/nix-snapshotter.sock" \
      nix-snapshotter --config "$state/nix-snapshotter.toml" \
      --address "$state/nix-snapshotter.sock" --root "$state/nix-snapshotter"
    start containerd "$state/containerd.sock" \
      containerd --config "$state/containerd.toml"
    start dockerd "$state/docker.sock" \
      dockerd --config-file ${dockerConfig} --containerd "$state/containerd.sock" \
      --host "unix://$state/docker.sock" --pidfile "$state/docker.pid" \
      --data-root "$state/docker" --exec-root "$state/run/docker"

    export DOCKER_HOST="unix://$state/docker.sock"
    export CONTAINERD_ADDRESS="$state/containerd.sock"
    for _ in $(seq 300); do
      if docker info >/dev/null 2>&1; then
        break
      fi
      sleep 0.1
    done
    docker info >/dev/null

    "$@"
  '';
}
