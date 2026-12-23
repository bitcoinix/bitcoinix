{ config, lib, ... }:

let
  # A string that refers to a store path can't be appended to a path
  asPath = path: /. + builtins.unsafeDiscardStringContext (toString path);
  mounts = map (fs: asPath fs.mountPoint) (lib.attrValues config.fileSystems)
    ++ map (mount: asPath mount.where) (lib.filter (mount: mount.enable) config.systemd.mounts);
  affected = name: let
    service = config.services.${name};
    # The wallets of lnd and clightning are in `networkDir`, below `dataDir`
    dir = asPath (service.networkDir or service.dataDir);
  in service.enable && lib.any (mount: mount != /. && lib.path.hasPrefix mount dir) mounts;
  services = lib.filter affected [ "lnd" "clightning" "barkd" ];
in
{
  condition = services != [];
  message = ''
    Wallet services now require the mounts for their data directories.
    This applies to ${lib.concatMapStringsSep ", " (name: "`services.${name}.dataDir`") services}.
    Check that the mounted disk contains the expected wallet data before starting
    the service. A failed mount blocks startup even with `nofail`. Starting the
    service also pulls in `noauto` mounts.
  '';
}
