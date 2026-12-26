{ config, lib, ... }:

let
  # A string that refers to a store path can't be appended to a path
  asPath = path: /. + builtins.unsafeDiscardStringContext (toString path);
  mounts = map (fs: asPath fs.mountPoint) (lib.attrValues config.fileSystems)
    ++ map (mount: asPath mount.where) (lib.filter (mount: mount.enable) config.systemd.mounts);
  # The dirs in `RequiresMountsFor` of each service
  dirs = with config.services; {
    lnd = [ lnd.networkDir "${toString lnd.dataDir}/graph/${bitcoind.network}" ];
    clightning = [ clightning.networkDir ];
    barkd = [ barkd.dataDir ];
  };
  affected = name: config.services.${name}.enable && lib.any (dir:
    lib.any (mount: mount != /. && lib.path.hasPrefix mount (asPath dir)) mounts
  ) dirs.${name};
  services = lib.filter affected [ "lnd" "clightning" "barkd" ];
in
{
  condition = services != [];
  message = ''
    Wallet services now require the mounts for their data directories.
    This applies to ${lib.concatMapStringsSep ", " (name: "`services.${name}.dataDir`") services}.
    Deploying restarts these services and mounts a missing disk first. A service that
    now runs from the directory below the mount point would then use the wallet and
    channel state on the disk, which can be older, or create a new wallet there.
    An older channel state can lose the funds in the channels. Before you deploy, do
    the checks in "Wallet services wait for their data disks" in the upgrade notes.
    From now on, a failed mount blocks startup even with `nofail`, and starting the
    service also starts `noauto` mounts.
  '';
}
