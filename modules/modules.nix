{
  # The modules are topologically sorted by their dependencies.
  # This means that modules only depend on modules higher in the list
  # (unless otherwise noted).
  imports = [
    # Core modules
    ./nix-bitcoin.nix
    ./secrets/secrets.nix
    ./operator.nix

    # Main features
    ./bitcoind.nix
    ./rbitcoin.nix
    ./clightning.nix
    ./clightning-plugins
    ./clightning-replication.nix
    ./lnd.nix
    ./lnd-macaroons.nix
    ./cdk-mintd.nix
    ./orchard.nix
    ./unbeholden-lnurl.nix
    ./charge-lnd.nix
    ./lndconnect.nix # Requires onion-addresses.nix
    ./rtl.nix
    ./mempool.nix
    ./electrs.nix
    ./fulcrum.nix
    ./rbitcoin-space.nix
    ./unbeholden-wallet.nix
    ./btcpayserver.nix
    ./barkd.nix
    ./hardware-wallets.nix

    # Support features
    ./versioning.nix
    ./security.nix
    ./tor-socks-proxy.nix
    ./i2pd-sam-socket.nix
    ./onion-addresses.nix
    ./onion-services.nix
    ./netns-isolation.nix
    ./nodeinfo.nix
    ./backups.nix
  ];

  disabledModules = [ "services/networking/bitcoind.nix" ];
}
