# nix-devcontainer

Build [devcontainers](https://containers.dev/) with Nix.

`nix-devcontainer` lets you define a devcontainer the same way you'd define a
NixOS system or a `nix develop` shell, and get back a standard OCI image that
runs in Docker, containerd or Podman.

## Why

Nix works very well creating devshells - quick and easy to setup, reproducible,
but by default Nix environments are not isolated. Nix has built-in support
support for creating OCI containers, but it doesn't provide support for non-NixOS
binaries (so VSCode server won't work), no shell config, etc. nix-devcontainer
implements missing bits and provides sane defaults to get you started quickly.

## Status

I use this personaly since about a year. Initially I kept it private, but
recently I've done some improvements so I publish it now, hoping somebody finds
it useful. Right now I'm sole user of this, so I've focused on implementing the
things personally I need most.

## Features

- Build VSCode-compatible containers using Nix.
- Simple setup.
- Compatible with [nix-snapshotter](https://github.com/pdtpartners/nix-snapshotter/)
- Compatible with Docker, ContainerD, Podman.
- Supports zsh, bash, fish and nushell.

## Quick Start

- Install [Nix](https://nixos.org/download/)
- **Optional:** configure [nix-snapshotter](docs/nix-snapshotter.md)
- **Optional:** use the [binary cache](#binary-cache)
- Run `nix run .#container-clang.copyToDockerDaemon` (or `nix run .#container-clang.useNixSnapshotter.copyToDockerDaemon`)

## Binary cache

Prebuilt versions of tools used for building containers are available from
[Cachix](https://app.cachix.org/cache/nix-devcontainer), so you don't have to
compile them:

```sh
nix run nixpkgs#cachix -- use nix-devcontainer
```

Or, to enable it for everyone using your flake, add this to your `flake.nix`:

```nix
nixConfig = {
  extra-substituters = [ "https://nix-devcontainer.cachix.org" ];
  extra-trusted-public-keys = [
    "nix-devcontainer.cachix.org-1:Dr+30ndW5r72+6FQ44StosFu89s+7bYdGLdrdMUDyB0="
  ];
};
```

Nix ignores these settings if they come from flake inputs, so having
nix-devcontainer as an input isn't enough. They also work only for
[trusted users](https://nix.dev/manual/nix/latest/command-ref/conf-file#conf-trusted-users),
others need to run `cachix use` as root.

Binaries are built with nixpkgs from this repository's `flake.lock`. If you
override it (`inputs.nix-devcontainer.inputs.nixpkgs.follows`), the tools will
usually be built from source.

## Demo

https://github.com/user-attachments/assets/5d7c10fa-7e38-4e80-8b10-5a747ee1ebf8

