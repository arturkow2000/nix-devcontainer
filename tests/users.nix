{ ... }:
{
  # Without the default user container runs as root.
  users-no-default = {
    container.defaultUser = null;
    script = ''
      assertEq "$(id -un):$(id -gn)" root:root
    '';
  };
}
