{ pkgs }:
let
  inherit (pkgs) lib;

  # Attribute name is also the name of compiler executable.
  compilers = {
    gcc = pkgs.gcc;
    clang = pkgs.llvmPackages_latest.clang;
  };

  # Instantiate every test for each compiler, as <test>-<compiler>.
  forEachCompiler =
    tests:
    lib.concatMapAttrs (
      cc: package:
      lib.mapAttrs' (
        name: test:
        lib.nameValuePair "${name}-${cc}" (test {
          inherit cc package;
        })
      ) tests
    ) compilers;
in
forEachCompiler {
  # Basic sanity check, depends only on libc.
  cc-hello = { cc, package }: {
    container.packages = [ package ];
    script = ''
      mkdir ~/project && cd ~/project
      cat > main.c << END
      #include <stdio.h>
      int main(void) { puts("Hello, World!"); }
      END

      ${cc} main.c -o main
      assertEq "$(./main)" "Hello, World!"
    '';
  };

  # Compiler wrappers silently drop include directories outside of the Nix store
  # if NIX_ENFORCE_PURITY leaks into the container.
  cc-include-path = { cc, package }: {
    container.packages = [ package ];
    script = ''
      # Don't use /tmp, compiler wrappers always accept it.
      mkdir -p ~/project/include && cd ~/project
      echo '#define VALUE 42' > include/value.h
      cat > main.c << END
      #include <stdio.h>
      #include <value.h>
      int main(void) { printf("%d\n", VALUE); }
      END

      # Path must be absolute, relative paths are always accepted.
      ${cc} -I"$PWD/include" main.c -o main
      assertEq "$(./main)" 42
    '';
  };

  # Libraries from buildInputs must be visible to pkg-config.
  cc-pkg-config = { cc, package }: {
    container = {
      packages = [
        package
        pkgs.pkg-config
      ];
      buildInputs = [ pkgs.zlib ];
    };
    script = ''
      mkdir ~/project && cd ~/project
      cat > main.c << END
      #include <stdio.h>
      #include <zlib.h>
      int main(void) { puts(zlibVersion()); }
      END

      # Separate assignment, so failure of pkg-config isn't ignored.
      flags="$(pkg-config --cflags --libs zlib)"
      ${cc} main.c $flags -o main
      assertEq "$(./main)" "${pkgs.zlib.version}"
    '';
  };
}
