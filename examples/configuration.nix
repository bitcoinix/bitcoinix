# Edit this configuration file to define what should be installed on
# your system.  Help is available in the configuration.nix(5) man page
# and in the NixOS manual (accessible by running ‘nixos-help’).

{ pkgs, ... }: {
  imports = [
    <nix-bitcoin/modules/modules.nix>

    # FIXME: The secure-node preset is an opinionated config to enhance security
    # and privacy.
    # Among other settings, it routes traffic of all bitcoinix services through Tor.
    # Turn it off when not needed.
    <nix-bitcoin/modules/presets/secure-node.nix>

    # FIXME: Uncomment the next line to enable the hardened-extended preset.
    # It improves security at the cost of functionality and performance.
    # See the comments at the top of `hardened-extended.nix` for further details.
    # <nix-bitcoin/modules/presets/hardened-extended.nix>

    # FIXME: Uncomment the next line to import your hardware configuration. If so,
    # add the hardware configuration file to the same directory as this file.
    #./hardware-configuration.nix
  ];
  # FIXME: Enable modules by uncommenting their respective line. Disable
  # modules by commenting out their respective line.

  ### BITCOIN CORE
  # Bitcoin Core is enabled by default via secure-node.nix.
  #
  # Set this option to enable pruning with a specified MiB value.
  # electrs, Fulcrum and mempool don't work on a pruned node. Core Lightning does.
  # See https://docs.bitcoinix.net/hardware.html#pruning
  # services.bitcoind.prune = 100000;
  #
  # Set this to announce the onion service address to peers.
  # The onion service allows accepting incoming connections via Tor.
  # nix-bitcoin.onionServices.bitcoind.public = true;
  #
  # You can add options that are not defined in modules/bitcoind.nix as follows
  # services.bitcoind.extraConfig = ''
  #   maxorphantx=110
  # '';

  ### CORE LIGHTNING
  # Enable Core Lightning, a Lightning Network implementation in C.
  services.clightning.enable = true;
  #
  # Set this to create an onion service by which Core Lightning can accept incoming connections
  # via Tor.
  # The onion service is automatically announced to peers.
  # nix-bitcoin.onionServices.clightning.public = true;
  #
  # == Plugins
  # See ../README.md (Features → Core Lightning) for the list of available plugins.
  # services.clightning.plugins.clboss.enable = true;
  #
  # == REST server
  # Set this to create a Core Lightning REST onion service.
  # This also adds binary `lnconnect-clnrest` to the system environment.
  # This binary creates QR codes or URLs for connecting applications to Core Lightning
  # via the REST onion service.
  # You can also connect via WireGuard instead of Tor.
  # See ../docs/service/zeus.md for details.
  #
  # services.clightning.plugins.clnrest = {
  #   enable = true;
  #   lnconnect = {
  #     enable = true;
  #     onion = true;
  #   };
  # };

  ### LND
  # Set this to enable LND, a Lightning Network implementation written in Go.
  # services.lnd.enable = true;
  #
  # NOTE: In order to avoid collisions with Core Lightning you must disable Core Lightning or
  # change the services.clightning.port or services.lnd.port to a port other than
  # 9735.
  #
  # Set this to create an onion service by which LND can accept incoming connections
  # via Tor.
  # The onion service is automatically announced to peers.
  # nix-bitcoin.onionServices.lnd.public = true;
  #
  # Set this to create an LND REST onion service.
  # This also adds binary `lndconnect` to the system environment.
  # This binary generates QR codes or URLs for connecting applications to LND via the
  # REST onion service.
  # You can also connect via WireGuard instead of Tor.
  # See ../docs/service/zeus.md for details.
  #
  # services.lnd.lndconnect = {
  #   enable = true;
  #   onion = true;
  # };
  #
  ## WARNING
  # If you use LND, you should manually back up your wallet mnemonic
  # seed. This will allow you to recover on-chain funds. You can run the
  # following commands after the LND service starts:
  #   mkdir -p ./backups/lnd/
  #   scp bitcoin-node:/var/lib/lnd/lnd-seed-mnemonic ./backups/lnd/
  # bitcoinix creates this file only with a new wallet. If you migrated your
  # wallet from another node, your seed is the seed of that node. See
  # "Migrate existing services to bitcoinix" in ../docs/configuration.md.
  #
  # You should also back up your channel state after opening new channels.
  # This will allow you to recover off-chain funds, by force-closing channels.
  #   scp bitcoin-node:/var/lib/lnd/chain/bitcoin/mainnet/channel.backup ./backups/lnd/
  #
  # Alternatively, you can have these files backed up by services.backups below.

  ### RIDE THE LIGHTNING
  # Set this to enable RTL, a web interface for LND and Core Lightning.
  # services.rtl.enable = true;
  #
  # Set this to add a Core Lightning node interface.
  # Automatically enables Core Lightning.
  # services.rtl.nodes.clightning.enable = true;
  #
  # Set this to add an LND node interface.
  # Automatically enables LND.
  # services.rtl.nodes.lnd.enable = true;
  #
  # You can enable both nodes simultaneously.

  ### MEMPOOL
  # Set this to enable mempool, a fully featured Bitcoin visualizer, explorer,
  # and API service.
  #
  # services.mempool.enable = true;
  #
  # Possible options for the Electrum backend server:
  #
  # - electrs (enabled by default):
  #   Small database size, slow when querying new addresses.
  #
  # - Fulcrum:
  #   Large database size, quickly serves arbitrary address queries.
  #   Enable with:
  #     services.mempool.electrumServer = "fulcrum";
  #
  # - rbitcoin (experimental):
  #   Use rbitcoin instead of bitcoind as mempool's node and Electrum server.
  #   See section RBITCOIN below, and set its P2P port there too.
  #   Enable with:
  #     services.mempool.electrumServer = "rbitcoin";
  #
  # Set this to create an onion service to make the mempool web interface
  # available via Tor:
  # nix-bitcoin.onionServices.mempool-frontend.enable = true;

  ### ELECTRS
  # Set this to enable electrs, an Electrum server implemented in Rust.
  # services.electrs.enable = true;

  ### FULCRUM
  # Set this to enable Fulcrum, an Electrum server implemented in C++.
  #
  # Compared to electrs, Fulcrum has higher storage demands but
  # can serve arbitrary address queries instantly.
  #
  # Before enabling Fulcrum, and for more info on storage demands,
  # see the description of option `enable` in ../modules/fulcrum.nix
  #
  # services.fulcrum.enable = true;

  ### RBITCOIN
  # Set this to enable rbitcoin, an experimental Bitcoin full node in Rust
  # with a built-in Electrum server. It keeps its own data directory and
  # can run next to bitcoind or replace it as mempool's node.
  # Read docs/service/rbitcoin.md before enabling it.
  #
  # rbitcoin's ports default to Bitcoin Core's. bitcoind already listens on
  # P2P port 8333, so give rbitcoin another one (LND sets bitcoind's ZMQ
  # ports to 28332 and 28333):
  # services.rbitcoin.port = 28334;
  #
  # services.rbitcoin.enable = true;
  # services.rbitcoin.electrum.enable = true;
  #
  # Set this to enable rbitcoin.space, a block explorer for rbitcoin. It enables
  # rbitcoin with its RPC, Electrum and Esplora servers.
  # See docs/service/rbitcoin-space.md.
  # services.rbitcoin-space.enable = true;
  #
  # Set this to create an onion service for the explorer:
  # nix-bitcoin.onionServices.rbitcoin-space.enable = true;

  ### BTCPay Server
  # Set this to enable BTCPay Server, a self-hosted, open-source
  # cryptocurrency payment processor.
  # services.btcpayserver.enable = true;
  #
  # bitcoinix creates the admin account `admin@localhost` before BTCPay Server
  # first accepts connections. Its password is in `$secretsDir/btcpayserver-admin-password`.
  # See `../docs/service/btcpayserver.md` for how to connect.
  #
  # Privacy Warning: BTCPay Server currently looks up price rates without
  # proxying them through Tor. This means an outside observer can correlate
  # your BTCPay Server usage, like invoice creation times, with your IP address.
  #
  # Enable this option to connect BTCPay Server to Core Lightning.
  # BTCPay Server then has full control of the node, including its funds.
  # See "Lightning backend" in ../docs/service/btcpayserver.md.
  # services.btcpayserver.lightningBackend = "clightning";
  #
  # Enable this option to connect BTCPay Server to LND.
  # services.btcpayserver.lightningBackend = "lnd";
  #
  # The Lightning backend service is automatically enabled.
  # Afterwards you need to go into Store > General Settings > Lightning Nodes
  # and select "the internal lightning node of this BTCPay Server".
  #
  # Set this to let NBXplorer scan the UTXO set, for BTCPay Server's wallet
  # UTXO scan. Each scan takes minutes of CPU on bitcoind, so it is off by
  # default.
  # services.bitcoind.rpc.users.btcpayserver.rpcwhitelist = [ "scantxoutset" ];
  #
  # Set this to create an onion service to make the BTCPay Server web interface
  # accessible via Tor.
  # nix-bitcoin.onionServices.btcpayserver.enable = true;

  # Orchard dashboard (also enables the Cashu mint):
  # https://docs.bitcoinix.net/service/orchard.html
  # services.orchard.enable = true;

  # Cashu mint (see https://docs.bitcoinix.net/service/cdk-mint.html)
  # services.cdk-mintd = {
  #   enable = true;
  #   backend = "lnd"; # or "clightning"
  #   onchain.enable = false;
  # };

  ### Bark
  # Set this to enable barkd, the REST daemon of Bark, a wallet for the Ark protocol.
  # By default, it uses signet with Second's public Ark server and Esplora server.
  # On mainnet, set `services.barkd.chainSource = "bitcoind";`.
  # The wallet mnemonic is created in /var/lib/barkd/mnemonic. Back it up.
  # See https://docs.bitcoinix.net/service/barkd.html
  # services.barkd.enable = true;

  ### Hardware wallets
  # Enable the following to allow using hardware wallets.
  # See https://github.com/bitcoin-core/HWI for more information.
  #
  # Ledger must be initialized through the official Ledger Live app and the Bitcoin app must
  # be installed and running on the device.
  # services.hardware-wallets.ledger = true;
  #
  # Trezor can be initialized with the trezorctl command in bitcoinix. More information in
  # `../docs/service/trezor.md`.
  # services.hardware-wallets.trezor = true;

  ### charge-lnd
  # Set this to enable charge-lnd, a simple policy-based fee manager for
  # LND. With this tool you can set fees to autobalance, recover channel open
  # costs, use on-chain fees as reference, or just use static fees. You decide.
  # services.charge-lnd.enable = true;
  #
  # Define policies as outlined in the project documentation.
  # services.charge-lnd.policies = ''
  # '';

  ### Nodeinfo
  # Set this to add command `nodeinfo` to the system environment.
  # It shows info about running services like onion addresses and local addresses.
  # It is enabled by default when importing `secure-node.nix`.
  # nix-bitcoin.nodeinfo.enable = true;

  ### Backups
  # Set this to enable bitcoinix's own backup service. By default, it
  # uses duplicity to incrementally back up selected node data to
  # /var/lib/localBackups. Backups are not scheduled by default.
  # Set a frequency for automatic backups, for example:
  # services.backups.frequency = "daily";
  # services.backups.enable = true;
  #
  # With nix-bitcoin.generateSecrets, bitcoinix encrypts the backups with a
  # generated password. The backups include it, but you need it to decrypt them.
  # So keep a copy off the node. With the default `nix-bitcoin.secretsDir`:
  #   mkdir -p ./backups/
  #   scp bitcoin-node:/etc/nix-bitcoin-secrets/backup-encryption-password ./backups/
  #
  # You can pull the localBackups folder with
  # `scp -r bitcoin-node:/var/lib/localBackups /my-backup-path/`
  # Alternatively, you can also set a remote target url, for example
  # services.backups.destination = "sftp://user@host[:port]/[relative|/absolute]_path";
  # Supply the sftp password by appending the FTP_PASSWORD environment variable
  # to secrets/backup-encryption-env like so
  # `echo "FTP_PASSWORD=<password>" >> secrets/backup-encryption-env`
  # You may also need to set an SSH host and public key with
  # programs.ssh.knownHosts."host" = {
  #   hostNames = [ "host" ];
  #   publicKey = "<ssh public from `ssh-keyscan`>";
  # };
  # If you also want to back up bulk data like the Bitcoin blockchain
  # and electrs data directory, enable
  # services.backups.with-bulk-data = true;

  ### netns-isolation
  # Enable this module to use Network Namespace Isolation. This feature places
  # every service in its own network namespace and only allows truly necessary
  # connections between network namespaces, making sure services are isolated on
  # a network-level as much as possible. It also keeps other local users off the
  # service ports. It drops connections from your LAN and doesn't work with every
  # setup; see "Network namespace isolation" in docs/configuration.md.
  # nix-bitcoin.netns-isolation.enable = true;

  # FIXME: Define your hostname.
  networking.hostName = "host";
  time.timeZone = "UTC";

  services.openssh = {
    enable = true;
    settings.PasswordAuthentication = false;
  };
  users.users.root = {
    openssh.authorizedKeys.keys = [
      # FIXME: Replace this with your SSH pubkey
      "ssh-ed25519 AAAAC3..."
    ];
  };

  # FIXME: Uncomment this to allow the operator user to run
  # commands as root with `sudo` or `doas`
  # users.users.operator.extraGroups = [ "wheel" ];

  # FIXME: add packages you need in your system
  environment.systemPackages = with pkgs; [
    vim
  ];

  # FIXME: Add custom options (like boot options, output of
  # nixos-generate-config, etc.):

  # This value determines the NixOS release from which the default
  # settings for stateful data, like file locations and database versions
  # on your system were taken. It's perfectly fine and recommended to leave
  # this value at the release version of the first install of this system.
  # Before changing this value read the documentation for this option
  # (e.g. man configuration.nix or on https://nixos.org/nixos/options.html).
  system.stateVersion = "26.05"; # Did you read the comment?

  # The bitcoinix release version that your config is compatible with.
  # When upgrading to a backwards-incompatible release, bitcoinix will display an
  # error and provide instructions for migrating your config to the new release.
  # On master, unreleased migrations warn; keep this at the latest released version.
  # Keep this explicit: importing version.nix would automatically acknowledge migrations.
  nix-bitcoin.configVersion = "0.2.2";
}
