{
  config,
  lib,
  flake,
  parsedArchToFlake,
  utils,
  pkgs,
  ...
}:
let
  inherit (flake.inputs.nix-snapshotter.packages.${flakeArchBuild}) nix-snapshotter;
  flakeArchBuild = parsedArchToFlake pkgs.stdenv.buildPlatform.parsed;
  # Build a layer from contents of copyToRoot packages. meta overrides ownership
  # and permissions of selected paths.
  #
  # NOTE: this processes every single file in the image (thousands of them), so
  # stick to plain attrsets, module system is far too slow for that.
  mkLayer =
    {
      copyToRoot ? [ ],
      meta ? { },
    }:
    let
      # List of all files in the package, as entries expected by mklayer.
      getFileList =
        pkg:
        let
          file =
            pkgs.runCommand "${pkg.name}-file-list"
              {
                nativeBuildInputs = with pkgs; [ jq ];
              }
              ''
                cd ${pkg}
                find -mindepth 1 -printf '%y\0%m\0%l\0%p\0' | jq -Rsc '
                  { d: "directory", f: "regular", l: "symlink" } as $types
                  | split("\u0000")
                  | [
                      range(0; length - 1; 4) as $i
                      | .[$i:$i + 4] as [$type, $mode, $target, $path]
                      | {
                          type: ($types[$type] // error("unsupported file type \($type): \($path)")),
                          uid: 0,
                          gid: 0,
                          mode: $mode,
                          path: ("/" + ($path | ltrimstr("./"))),
                        }
                        + if $type == "l" then { target: $target } else {} end
                    ]
                ' > $out
              '';
        in
        lib.pipe file [
          builtins.readFile
          builtins.unsafeDiscardStringContext
          builtins.fromJSON
          (map (e: if e.type == "regular" then e // { source = "${pkg}${e.path}"; } else e))
        ];

      applyMeta = e: if meta ? ${e.path} then e // { inherit (meta.${e.path}) uid gid mode; } else e;

      # Convert package into attrset, keyed by path.
      getFiles = pkg: lib.listToAttrs (map (e: lib.nameValuePair e.path (applyMeta e)) (getFileList pkg));

      # Packages may share directories (or identical files), anything else is a conflict.
      mergeFiles =
        a: b:
        let
          conflicts = lib.filter (path: a.${path} != b.${path}) (lib.attrNames (builtins.intersectAttrs a b));
        in
        if conflicts != [ ] then
          throw "\nConflicting files in container image:\n${
            lib.concatMapStringsSep "\n" (
              path: "- ${path}\n  - ${builtins.toJSON a.${path}}\n  - ${builtins.toJSON b.${path}}"
            ) conflicts
          }"
        else
          a // b;

      root = applyMeta {
        type = "directory";
        path = "/";
        uid = 0;
        gid = 0;
        mode = "755";
      };
      files = lib.foldl' mergeFiles { "/" = root; } (map getFiles copyToRoot);

      notApplied = lib.attrNames (removeAttrs meta (lib.attrNames files));
      checkedFiles = lib.warnIf (notApplied != [ ]) ''
        Could not apply permissions to following files:
        ${lib.concatMapStringsSep "\n" (x: "- ${x}") notApplied}
      '' files;

      mklayer = pkgs.callPackage ../../../packages/mklayer.nix { };
    in
    pkgs.runCommand "layer.tar"
      {
        nativeBuildInputs = [ mklayer ];
        passAsFile = [ "spec" ];
        # Attrsets are sorted by name, so directories always precede their contents.
        spec = lib.concatMapStringsSep "\n" builtins.toJSON (lib.attrValues checkedFiles);
      }
      ''
        mklayer - --output $out < $specPath
      '';
  withLayers =
    { base, layers }:
    pkgs.runCommand base.name
      {
        nativeBuildInputs = with pkgs; [
          flake.packages.${flakeArchBuild}.umoci
          jq
        ];
      }
      ''
        mkdir temp
        cd temp
        tar xf ${base}
        if [ ! -f oci-layout ]; then
          echo "No oci-layout" >&2
          exit 1
        fi

        temp="$(jq -r '.mediaType == "application/vnd.oci.image.index.v1+json" and .schemaVersion == 2' < index.json)"
        if [ "$temp" != "true" ]; then
          echo "Unsupported $(jq -r '.mediaType + " schema v" + (.schemaVersion | tostring)' < index.json) for index" >&2
          exit 1
        fi

        temp="$(jq -r '.manifests | length' < index.json)"
        if [ "$temp" != 1 ]; then
          echo "Expected exactly 1 manifest in the index" >&2
          exit 1
        fi

        tag="$(jq -r '.manifests.[].annotations."org.opencontainers.image.ref.name"' < index.json)"
        if [ "$tag" == "null" ]; then
          echo "Can't determine image tag" >&2
          exit 1
        fi

        ${lib.concatMapStringsSep "\n" (
          layer: "umoci raw add-layer --image \"$PWD:$tag\" --prepend ${layer}"
        ) (lib.reverseList layers)}
        tar cf $out *
      '';
in
{
  options = {
    system.build.nix-snapshotter = lib.mkOption {
      type = lib.types.package;
      internal = true;
      readOnly = true;
    };
  };

  config = {
    system.build.nix-snapshotter =
      let
        copyToRoot = [
          (
            # Some of issues:
            # - no support for creating nix gcroots and nix database (nix2container has its own logic for that)
            # - no support for changing nix store uid/gid - could be easily added (we already support suid wrappers),
            #   except for store paths that are bind-mounted into container by the snapshotter. On typical system
            #   (system-global nix daemon, store owned by root, rootful containerd/docker) nix mounts will be seen as
            #   owned by root, on other setups it may be seen as owned by nobody.
            # - nix attempts to chown bind-mounted paths, idk why it happens but currently it breaks nix completely even
            #   when running as root
            lib.warnIf config.nix.enable
              "config.nix.enable is not supported on nix-snapshotter images and will not work as expected"
              config.system.build.toplevel
          )
          config.system.build.etc
        ]
        ++ lib.optional config.security.enableWrappers config.security.wrapperPackage;
      in
      withLayers {
        base =
          let
            name =
              if (config.system.nixos.containerName != null) then
                config.system.nixos.containerName
              else
                "nixos-${config.system.nixos.label}";
            tag = "latest";
            baseName = lib.baseNameOf name;
            imageName = lib.toLower name;
            imageRef = "${imageName}:${tag}";

            nix-snapshotter-config = {
              cmd = [
                (utils.toShellPath config.users.users.root.shell)
                "--login"
              ];
              env = lib.mapAttrsToList (n: v: "${n}=${v}") config.environment.variables;
              user = "${toString config.system.nixos.defaultUser}:${toString config.system.nixos.defaultGroup}";
            };
            configFile = pkgs.writeText "config-${baseName}.json" (builtins.toJSON nix-snapshotter-config);
            runtimeClosureInfo = pkgs.closureInfo {
              rootPaths = [ configFile ] ++ copyToRoot;
            };
          in
          pkgs.runCommand "nix-image-${baseName}.tar"
            {
              nativeBuildInputs = [ nix-snapshotter ];
              passthru = {
                inherit name tag;
                image = imageRef;
              };
            }
            ''
              echo '[]' > empty
              nix2container build \
                --config "${configFile}" \
                --closure "${runtimeClosureInfo}/store-paths" \
                --copy-to-root empty \
                --ref "${imageRef}" \
                $out
            '';
        layers = [
          (mkLayer {
            inherit copyToRoot;
            meta = lib.listToAttrs (
              map (v: {
                name = v.file;
                value = {
                  inherit (v) uid gid mode;
                };
              }) config.system.build.perms
            );
          })
        ];
      };
  };
}
