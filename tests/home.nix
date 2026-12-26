{ ... }:
{
  # Everything in home directory must belong to the user, and be writable.
  home-permissions = {
    # Enable all shells, as they may put their own files in there.
    container.enabledShells = [
      "bash"
      "fish"
      "nushell"
      "zsh"
    ];
    script = ''
      # Make sure we are not checking an empty directory.
      test -f ~/.zshrc

      bad="$(find ~ \( ! -user vscode -o ! -group vscode -o ! -type l ! -writable \) -printf '%u:%g %m %p\n')"
      assertEq "$bad" ""
    '';
  };
}
