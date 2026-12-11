let
  # FIXME:
  target = "root@HOSTNAME_OR_IP_ADDRESS";

  extraSources = {
    "hardware-configuration.nix".file = toString ../hardware-configuration.nix;
  };

  inherit (import <nix-bitcoin> {}) krops;
in
krops.pkgs.krops.writeDeploy "deploy" {
  inherit target;

  source = import ./sources.nix { inherit extraSources krops; };

  # Avoid having to create the sentinel.
  # Otherwise /var/src/.populate (a directory, or a file that krops turns into one)
  # must be created on the target node to signal krops that it is allowed to deploy.
  force = true;
}
