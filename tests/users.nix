{ ... }:
{
  # Without the default user container runs as root.
  users-no-default = {
    container.defaultUser = null;
    script = ''
      assertEq "$(id -un):$(id -gn)" root:root
    '';
  };

  # Primary group does not have to be named after the user.
  users-primary-group = {
    modules = [
      {
        users.users.alice = {
          uid = 1001;
          isNormalUser = true;
          group = "devs";
        };
        users.groups.devs.gid = 2000;
      }
    ];
    script = ''
      assertEq "$(id -g alice)" 2000
      assertEq "$(stat -c %U:%G:%a /home/alice)" alice:devs:700
    '';
  };
}
