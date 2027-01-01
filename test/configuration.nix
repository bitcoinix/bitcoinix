# Configuration contracts that need evaluation, not a running node.
{ pkgs, nixBitcoinModule }:
let
  inherit (pkgs) lib;
  base = pkgs.nixos {
    imports = [ nixBitcoinModule ];
    boot.isContainer = true;
    system.stateVersion = "26.05";
    nix-bitcoin.secretsSetupMethod = "manual";
  };
  evaluate = module: (base.extendModules { modules = [ module ]; }).config;
  customTorClient = evaluate {
    services.tor = {
      enable = true;
      client.enable = true;
      client.socksListenAddress = lib.mkForce { addr = "127.0.0.2"; port = 19150; };
    };
  };
  failedAssertions = config:
    map (a: a.message) (builtins.filter (a: !a.assertion) config.assertions);
  versioningErrors = config: builtins.filter (message:
    lib.hasInfix "This version of nix-bitcoin contains" message
    || lib.hasInfix "is newer than the latest finalized release" message
  ) (failedAssertions config);
  releasedVersion = import ../version.nix;
  changes020Released = lib.versionAtLeast releasedVersion "0.2.0";
  publicTestNetworks = [ "signet" "testnet4" ];

  # These fixtures are independent of VM scenarios and their overrides.
  restAllowed = {
    enable ? true, allowNonLocal ? false, allowUncheckedConfig ? false,
    allowip ? [ "127.0.0.1" ], extraConfig ? ""
  }: let
    config = evaluate {
      services.bitcoind = {
        enable = true;
        rest = { inherit enable allowNonLocal allowUncheckedConfig; };
        rpc.allowip = allowip;
        inherit extraConfig;
      };
    };
  in !(lib.any (message: lib.hasInfix "bitcoind REST interface is unauthenticated" message)
    (failedAssertions config));
  lan = { allowip = [ "10.10.0.0/24" ]; };
  raw = { extraConfig = "rpcallowip=10.10.0.0/24\nincludeconf=/etc/bitcoin-extra.conf"; };
  restCases = {
    localhost = { args.allowip = [ "127.0.0.1" "::1" ]; expected = true; };
    lanRefused = { args = lan; expected = false; };
    lanOptIn = { args = lan // { allowNonLocal = true; }; expected = true; };
    loopbackCidrs = { args.allowip = [ "127.0.0.0/8" "127.0.0.1/32" "::1/128" ]; expected = true; };
    broadIPv4 = { args.allowip = [ "127.0.0.0/7" ]; expected = false; };
    broadIPv6 = { args.allowip = [ "::1/127" ]; expected = false; };
    rawAllowip = { args.extraConfig = "rpcbind=0.0.0.0\nrpcallowip=10.10.0.0/24"; expected = false; };
    rawWhitespace = { args.extraConfig = " \trpcallowip = 10.10.0.0/24 # LAN\r"; expected = false; };
    rawSection = { args.extraConfig = "regtest.rpcallowip=10.10.0.0/24"; expected = false; };
    rawInclude = { args.extraConfig = "[main]\nincludeconf=/etc/bitcoin-extra.conf"; expected = false; };
    rawOptIn = { args = raw // { allowNonLocal = true; }; expected = true; };
    rawUnchecked = { args = raw // { allowUncheckedConfig = true; }; expected = true; };
    rawUncheckedKeepsAllowip = { args = raw // lan // { allowUncheckedConfig = true; }; expected = false; };
    rawRestDisabled = { args = raw // { enable = false; }; expected = true; };
    rawComments = {
      args.extraConfig = "# rpcallowip=10.10.0.0/24\n  # regtest.includeconf=extra.conf\nconnect=0 # rpcallowip";
      expected = true;
    };
    rawNegated = { args.extraConfig = "norpcallowip=0"; expected = false; };
    rawNegatedInclude = { args.extraConfig = "regtest.noincludeconf=0"; expected = false; };
  };

  # A host that only imports the modules
  modulesOnly = evaluate {};
  bitcoin = evaluate { services.bitcoind.enable = true; };
  # Services that connect to each other over IPv6
  ipv6 = evaluate {
    services.bitcoind = {
      rpc.address = "::1";
      # lnd's ZMQ client can't use IPv6
      zmqpubrawblock = "tcp://127.0.0.1:28332";
      zmqpubrawtx = "tcp://127.0.0.1:28333";
    };
    services.lnd = { enable = true; address = "::"; restAddress = "::"; };
    nix-bitcoin.onionServices.lnd.enable = true;
    services.btcpayserver = { enable = true; lightningBackend = "lnd"; };
  };
  # Services listening on and connecting over IPv6 (both bare and bracketed input)
  ipv6Listeners = evaluate {
    services.bitcoind = { enable = true; address = "::1"; rpc.address = "[::1]"; listen = true; };
    services.clightning = { enable = true; address = "::1"; };
    services.electrs = { enable = true; address = "::"; };
    services.fulcrum = { enable = true; address = "::1"; port = 50002; };
    services.mempool = { enable = true; address = "[::1]"; frontend.address = "::1"; };
    services.unbeholden-lnurl = {
      enable = true;
      address = "::1";
      backend = "clightning";
      settings.addresses.test = { description = "Test"; min_sendable = 1000; max_sendable = 10000; };
    };
    services.backups.enable = true;
  };
  # The generated file that a unit's script or command names. It keeps only the
  # file's own string context, so reading or using the file builds nothing else.
  storePathIn = suffix: command: let
    # A command can also be a list, one line each
    text = toString command;
    strip = s: lib.removePrefix "--conf=" (lib.removePrefix "'" (lib.removeSuffix "'" s));
    path = strip (lib.findFirst (s: lib.hasSuffix suffix (strip s))
      (throw "No file ending in ${suffix}")
      (lib.concatMap (lib.splitString " ") (lib.splitString "\n" (builtins.unsafeDiscardStringContext text))));
  in builtins.appendContext path
    (lib.filterAttrs (key: _: key == path || lib.hasSuffix "${suffix}.drv" key) (builtins.getContext text));
  regtest = evaluate { services.bitcoind = { enable = true; network = "regtest"; }; };
  electrs = evaluate { services.electrs.enable = true; };
  prunedElectrs = evaluate {
    services.electrs.enable = true;
    services.bitcoind.prune = 1000;
  };
  # Both use port 50001 by default
  electrsAndFulcrum = evaluate {
    services.electrs.enable = true;
    services.fulcrum.enable = true;
  };
  lightning = {
    services.lnd = { enable = true; lndconnect.enable = true; };
    services.clightning = {
      enable = true;
      plugins.clnrest = { enable = true; lnconnect.enable = true; };
    };
  };
  conflictingLightning = evaluate lightning;
  localLightning = evaluate {
    imports = [ lightning ];
    services.lnd.port = 9736;
  };
  customLightning = evaluate {
    imports = [ lightning ];
    services.lnd = { port = 9736; restAddress = "10.0.0.2"; };
    services.clightning.plugins.clnrest.address = "10.0.0.3";
  };
  backupsWithCompression = compression: evaluate {
    services.btcpayserver.enable = true;
    services.backups.enable = true;
    services.postgresqlBackup.compression = compression;
  };
  # What lnd's config appends to the announced address
  lndAddressSuffix = module: let
    config = evaluate {
      imports = [ module ];
      services.lnd = { enable = true; port = 9736; };
    };
    externalip = lib.findFirst (lib.hasInfix "externalip=") ""
      (lib.splitString "\n" config.systemd.services.lnd.preStart);
  in lib.head (builtins.match ''.*externalip=\$publicAddress(.*)"'' externalip);
  netns = evaluate {
    imports = [ lightning ];
    services.lnd.port = 9736;
    services.electrs.enable = true;
    nix-bitcoin.netns-isolation.enable = true;
  };
  netnsNftables = evaluate {
    services.bitcoind.enable = true;
    nix-bitcoin.netns-isolation.enable = true;
    networking.nftables.enable = true;
  };
  netnsNftablesIptablesBackend = evaluate {
    services.bitcoind.enable = true;
    nix-bitcoin.netns-isolation.enable = true;
    networking.nftables.enable = true;
    networking.firewall.backend = "iptables";
  };
  netnsNftablesIptables = {
    services.bitcoind.enable = true;
    nix-bitcoin.netns-isolation.enable = true;
    networking.nftables.enable = true;
    networking.firewall.backend = "iptables";
    networking.firewall.package = pkgs.iptables;
  };
  netnsNftablesIptablesPackage = evaluate netnsNftablesIptables;
  netnsNftablesRuleset = evaluate {
    imports = [ netnsNftablesIptables ];
    networking.nftables.ruleset = "table inet extra { }";
  };
  netnsNftablesOldStateVersion = evaluate {
    imports = [ netnsNftablesIptables ];
    system.stateVersion = lib.mkForce "23.05";
  };
  netnsNftablesTables = evaluate {
    imports = [ netnsNftablesIptables ];
    networking.nftables.tables.extra = { family = "inet"; content = ""; };
  };
  netnsNftablesTable = { family, name, module ? {} }: evaluate {
    imports = [ netnsNftablesIptables module ];
    networking.nftables.tables.${name} = { inherit family; content = ""; };
  };
  noFirewall.networking.firewall.enable = false;
  noIPv6.networking.enableIPv6 = false;
  noForwardRules.nix-bitcoin.netns-isolation.restrictForwarding = false;
  noReversePath.networking.firewall.checkReversePath = false;
  strictReversePath.networking.firewall.checkReversePath = "strict";
  # The bridge runs iptables-nft, the host firewall iptables-legacy
  legacyFirewallPath.systemd.services.firewall.path = lib.mkBefore [ pkgs.iptables-legacy ];
  netnsNftablesIptablesLegacy = {
    imports = [ netnsNftablesIptables ];
    networking.firewall.package = lib.mkForce pkgs.iptables-legacy;
  };
  netnsNftablesIptablesLegacyRuleset = evaluate {
    imports = [ netnsNftablesIptablesLegacy ];
    networking.nftables.ruleset = "table inet extra { }";
  };
  netnsNftablesIptablesLegacyTable = evaluate {
    imports = [ netnsNftablesIptablesLegacy ];
    networking.nftables.tables.nat = { family = "ip"; content = ""; };
  };
  # The bridge runs iptables-legacy, the host firewall iptables-nft
  netnsNftablesIptablesOnFirewallPathRuleset = evaluate {
    imports = [ netnsNftablesIptablesLegacy ];
    systemd.services.firewall.path = lib.mkBefore [ pkgs.iptables ];
    networking.nftables.ruleset = "table inet extra { }";
  };
  # A wrapper around iptables-nft
  netnsNftablesWrappedIptablesRuleset = evaluate {
    imports = [ netnsNftablesIptables ];
    networking.firewall.package = lib.mkForce
      (pkgs.symlinkJoin { name = "fw-tools"; paths = [ pkgs.iptables ]; });
    networking.nftables.ruleset = "table inet extra { }";
  };
  netnsBitcoind = {
    services.bitcoind.enable = true;
    nix-bitcoin.netns-isolation.enable = true;
  };
  # Ids that disabled module entries have, given to enabled entries
  disabledEntryIds = [
    # electrs's and fulcrum's
    { bitcoind = 16; custom = 31; }
    # rbitcoin's and rbitcoin-space's
    { bitcoind = 35; custom = 38; }
  ];
  # Enabled entries that share an id, and the shared ids in the error
  sharedIdCases = [
    {
      module = {
        services.electrs.enable = true;
        nix-bitcoin.netns-isolation.services.electrs.id = lib.mkForce 12;
      };
      shared = "12 (bitcoind, electrs)";
    }
    {
      module = {
        services.rbitcoin.enable = true;
        nix-bitcoin.netns-isolation.services.bitcoind.id = lib.mkForce 35;
      };
      shared = "35 (bitcoind, rbitcoin)";
    }
    {
      module = {
        services.rbitcoin-space.enable = true;
        nix-bitcoin.netns-isolation.services.bitcoind.id = lib.mkForce 38;
      };
      shared = "38 (bitcoind, rbitcoin-space)";
    }
  ];
  # Whether netns-isolation rejects a node that forwards for other networks
  netnsRejectsForwarding = module: lib.any (lib.hasInfix "so this node forwards traffic for other networks")
    (failedAssertions (evaluate { imports = [ netnsBitcoind module ]; }));
  mempool = evaluate { services.mempool.enable = true; };
  mempoolRpcPassword = evaluate {
    services.mempool = {
      enable = true;
      settings.CORE_RPC.PASSWORD = lib.mkForce "literal-password";
    };
  };
  wireguardLndconnect = {
    imports = [ ../modules/presets/wireguard.nix ];
    services.lnd = { enable = true; lndconnect.enable = true; };
  };
  wireguardNftablesIptablesBackend = evaluate {
    imports = [ wireguardLndconnect ];
    networking.nftables.enable = true;
    networking.firewall.backend = "iptables";
  };
  wireguardNftablesIptables = {
    imports = [ wireguardLndconnect ];
    networking.nftables.enable = true;
    networking.firewall.backend = "iptables";
    networking.firewall.package = pkgs.iptables;
  };
  wireguardNftablesIptablesPackage = evaluate wireguardNftablesIptables;
  wireguardNftablesIptablesExtraPackage = evaluate {
    imports = [ wireguardLndconnect ];
    networking.nftables.enable = true;
    networking.firewall.backend = "iptables";
    networking.firewall.extraPackages = [ pkgs.iptables ];
  };
  wireguardNftablesRuleset = evaluate {
    imports = [ wireguardNftablesIptables ];
    networking.nftables.ruleset = "table inet extra { }";
  };
  wireguardNftablesOldStateVersion = evaluate {
    imports = [ wireguardNftablesIptables ];
    system.stateVersion = lib.mkForce "23.05";
  };
  wireguardNftablesTables = evaluate {
    imports = [ wireguardNftablesIptables ];
    networking.nftables.tables.extra = { family = "inet"; content = ""; };
  };
  wireguardNftablesIptablesTable = evaluate {
    imports = [ wireguardNftablesIptables ];
    networking.nftables.tables.filter = { family = "ip"; content = ""; };
  };
  wireguardNftablesIptablesLegacy = {
    imports = [ wireguardLndconnect ];
    networking.nftables.enable = true;
    networking.firewall.backend = "iptables";
    networking.firewall.package = pkgs.iptables-legacy;
  };
  wireguardNftablesIptablesLegacyRuleset = evaluate {
    imports = [ wireguardNftablesIptablesLegacy ];
    networking.nftables.ruleset = "table inet extra { }";
  };
  wireguardNftablesIptablesLegacyTable = evaluate {
    imports = [ wireguardNftablesIptablesLegacy ];
    networking.nftables.tables.filter = { family = "ip"; content = ""; };
  };
  wireguardNftablesIptablesLegacyExtraPackageRuleset = evaluate {
    imports = [ wireguardLndconnect ];
    networking.nftables.enable = true;
    networking.firewall.backend = "iptables";
    networking.firewall.extraPackages = [ pkgs.iptables-legacy ];
    networking.nftables.ruleset = "table inet extra { }";
  };
  wireguardNftablesIptablesBeforeLegacyRuleset = evaluate {
    imports = [ wireguardLndconnect ];
    networking.nftables.enable = true;
    networking.firewall.backend = "iptables";
    networking.firewall.extraPackages = [ pkgs.iptables pkgs.iptables-legacy ];
    networking.nftables.ruleset = "table inet extra { }";
  };
  # An iptables-nft package under another name still runs first
  wireguardNftablesRenamedIptablesRuleset = evaluate {
    imports = [ wireguardLndconnect ];
    networking.nftables.enable = true;
    networking.firewall.backend = "iptables";
    networking.firewall.package = pkgs.iptables.overrideAttrs { pname = "iptables-nft"; };
    networking.firewall.extraPackages = [ pkgs.iptables-legacy ];
    networking.nftables.ruleset = "table inet extra { }";
  };
  # The legacy build comes first on the PATH, so it runs
  wireguardNftablesIptablesAfterLegacyRuleset = evaluate {
    imports = [ wireguardLndconnect ];
    networking.nftables.enable = true;
    networking.firewall.backend = "iptables";
    networking.firewall.extraPackages = [ pkgs.iptables-legacy pkgs.iptables ];
    networking.nftables.ruleset = "table inet extra { }";
  };
  wireguardNftablesRenamedIptablesExtraPackageRuleset = evaluate {
    imports = [ wireguardLndconnect ];
    networking.nftables.enable = true;
    networking.firewall.backend = "iptables";
    networking.firewall.extraPackages = [
      (pkgs.iptables.overrideAttrs { pname = "iptables-nft"; })
      pkgs.iptables-legacy
    ];
    networking.nftables.ruleset = "table inet extra { }";
  };
  # An iptables-nft package under any other name counts as iptables-nft
  wireguardNftablesCustomIptablesRuleset = evaluate {
    imports = [ wireguardLndconnect ];
    networking.nftables.enable = true;
    networking.firewall.backend = "iptables";
    networking.firewall.package = pkgs.iptables.overrideAttrs { pname = "xtables-nft"; };
    networking.firewall.extraPackages = [ pkgs.iptables-legacy ];
    networking.nftables.ruleset = "table inet extra { }";
  };
  # A wrapper without "tables" in its name
  wireguardNftablesWrappedIptablesRuleset = evaluate {
    imports = [ wireguardLndconnect ];
    networking.nftables.enable = true;
    networking.firewall.backend = "iptables";
    networking.firewall.package = pkgs.symlinkJoin { name = "fw-tools"; paths = [ pkgs.iptables ]; };
    networking.firewall.extraPackages = [ pkgs.iptables-legacy ];
    networking.nftables.ruleset = "table inet extra { }";
  };
  # The service's PATH replaced directly
  wireguardNftablesIptablesForcedPathRuleset = evaluate {
    imports = [ wireguardNftablesIptablesLegacy ];
    systemd.services.firewall.environment.PATH =
      lib.mkForce (lib.makeBinPath [ pkgs.iptables pkgs.coreutils ]);
    networking.nftables.ruleset = "table inet extra { }";
  };
  # PATH can be unset and come from serviceConfig.Environment instead
  wireguardNullPath = evaluate {
    imports = [ wireguardLndconnect ];
    systemd.services.firewall.environment.PATH = lib.mkForce null;
  };
  # iptables-nft added to the service PATH directly
  wireguardNftablesIptablesOnServicePathRuleset = evaluate {
    imports = [ wireguardNftablesIptablesLegacy ];
    systemd.services.firewall.path = lib.mkBefore [ pkgs.iptables ];
    networking.nftables.ruleset = "table inet extra { }";
  };
  torEnforced = evaluate {
    imports = [ ../modules/presets/enable-tor.nix ];
    services.electrs.enable = true;
  };
  torEnforcedNetns = evaluate {
    imports = [ ../modules/presets/enable-tor.nix ];
    services.electrs.enable = true;
    services.charge-lnd.enable = true;
    nix-bitcoin.netns-isolation = { enable = true; addressblock = 7; };
  };
  torCustomSocks = evaluate {
    imports = [ ../modules/presets/enable-tor.nix ];
    services.tor.client.socksListenAddress = { addr = "127.0.0.2"; port = 9150; };
  };
  torEnforcedAvahi = evaluate {
    imports = [ ../modules/presets/enable-tor.nix ];
    services.electrs.enable = true;
    services.avahi.enable = true;
  };
  getNetworkRestriction = config: service: let
    serviceConfig = config.systemd.services.${service}.serviceConfig;
  in {
    allow = serviceConfig.IPAddressAllow;
    inaccessible = serviceConfig.InaccessiblePaths or [];
  };
  customMempoolUser = evaluate {
    services.mempool = { enable = true; user = "mempool-custom"; };
  };
  customClightningUser = evaluate {
    services.clightning = {
      enable = true;
      user = "cln-custom";
      dataDir = "/var/lib/cln custom";
      plugins.feeadjuster = { enable = true; adjustDaily = true; };
    };
  };
  btcpayserverCustomClightningGroup = evaluate {
    services.btcpayserver = { enable = true; lightningBackend = "clightning"; };
    services.clightning = { user = "cln-custom"; group = "cln-rpc"; };
  };
  trezor = { services.hardware-wallets.trezor = true; };
  trezorWithBridge = {
    imports = [ trezor ];
    services.hardware-wallets.trezorBridge = true;
  };
  # The rule lines of the Ledger and Trezor udev rules
  hardwareWalletRules = let
    config = evaluate { services.hardware-wallets = { ledger = true; trezor = true; }; };
    packages = builtins.filter (pkg: lib.elem pkg.name [ "ledger-udev-rules" "trezord-udev-rules" ])
      config.services.udev.packages;
  in map (pkg: builtins.filter (line: line != "" && !lib.hasPrefix "#" line)
    (lib.splitString "\n" pkg.text)) packages;
  # A system with udev and the Trezor Bridge, whose rules the build below checks
  hardwareWalletSystem = (pkgs.nixos {
    imports = [ nixBitcoinModule ];
    boot.loader.grub.enable = false;
    fileSystems."/" = { device = "/dev/vda"; fsType = "ext4"; };
    system.stateVersion = "26.05";
    nix-bitcoin.secretsSetupMethod = "manual";
    services.hardware-wallets = { ledger = true; trezor = true; trezorBridge = true; };
  }).config;
  trezorBridge = module: let config = evaluate module; in {
    enable = config.services.trezord.enable;
    groups = config.systemd.services.trezord.serviceConfig.SupplementaryGroups or null;
    warnings = builtins.length
      (builtins.filter (lib.hasInfix "trezord can't open the Trezor") config.warnings);
  };
  btcpayserverCustomUser = evaluate {
    services.btcpayserver = { enable = true; user = "btcpay-custom"; group = "payments"; };
  };
  # The URL of the health check in the script of btcpayserver-admin
  btcpayserverAdminHealthUrl = rootpath: let
    script = (evaluate {
      services.btcpayserver = { enable = true; inherit rootpath; };
    }).systemd.services.btcpayserver-admin.script;
    line = lib.findFirst (lib.hasInfix "curl -fs -o /dev/null") "" (lib.splitString "\n" script);
  in lib.head (builtins.match ".*(http://[^' ;]*).*" line);
  lndMacaroon = name: macaroon: evaluate {
    services.lnd = { enable = true; macaroons.${name} = macaroon; };
  };
  lndMacaroonId = name: user: permissions:
    (lndMacaroon name { inherit user permissions; }).services.lnd.macaroons.${name}.rootKeyId;
  clightningReplication = replication: {
    services.clightning = { enable = true; replication = { enable = true; } // replication; };
  };
  replicationHostKeyWarnings = replication: builtins.filter
    (lib.hasInfix "disables SSH host key checking")
    (evaluate (clightningReplication replication)).warnings;
  replicationUnits = replication: (evaluate (clightningReplication replication)).systemd.services;
  replicationRequiredMounts = replication: let
    services = replicationUnits replication;
  in lib.genAttrs [ "clightning" "clightning-replication-mounts" ]
    (unit: services.${unit}.unitConfig.RequiresMountsFor or null);
  # A local replica directory, with disks declared at `mountPoints`
  replicationToLocalMounts = directory: mountPoints: {
    imports = [ (clightningReplication { local.directory = directory; }) ];
    fileSystems = lib.genAttrs mountPoints (_: { device = "/dev/disk/by-label/replica"; fsType = "ext4"; });
  };
  lndconnectOnion = {
    services.lnd = { enable = true; lndconnect = { enable = true; onion = true; }; };
  };
  lndconnectNoOperator = evaluate lndconnectOnion;
  lndconnectWithOperator = evaluate {
    imports = [ lndconnectOnion ];
    nix-bitcoin.operator.enable = true;
  };
  lnconnectNoOperator = evaluate {
    services.clightning = {
      enable = true;
      plugins.clnrest = { enable = true; lnconnect = { enable = true; onion = true; }; };
    };
  };
  # An existing account named as the operator, with the operator role disabled
  operatorAccountOnion = {
    imports = [ lndconnectOnion ];
    users.users.alice.isNormalUser = true;
    nix-bitcoin.operator.name = "alice";
    services.clightning = {
      enable = true;
      # Don't conflict with the lnd p2p port
      port = 9736;
      plugins.clnrest = { enable = true; lnconnect = { enable = true; onion = true; }; };
    };
  };
  operatorAccountRoleDisabled = evaluate operatorAccountOnion;
  # The migration that docs/upgrading/0.1.6.md describes for a disabled role
  operatorAccountGrant = {
    imports = [ operatorAccountOnion ];
    nix-bitcoin.onionAddresses.access.alice = [ "clnrest" ];
    users.users.alice.extraGroups = [ "clightning" ];
  };
  operatorAccountExplicitAccess = evaluate operatorAccountGrant;
  # Whether a config written for the last release passes the versioning check
  passesVersionCheckAt = version: module: versioningErrors (evaluate {
    imports = [ module ];
    nix-bitcoin.configVersion = version;
  }) == [];
  hasNoticeAt = version: phrase: module: lib.any (lib.hasInfix phrase) (evaluate {
    imports = [ module ];
    nix-bitcoin.configVersion = version;
  }).nix-bitcoin.versioning.incompatibleChanges;
  # Check individual notices even when the unstable migration also applies.
  hasNotice = hasNoticeAt "0.1.5";
  hasOperatorAccessNotice = hasNotice "lnconnect-clnrest now gives the operator user";
  hasAccessUsersNotice = hasNotice "now accepts only users that are defined";
  hasReplicationMountNotice = hasNotice "clightning now requires the mounts for";
  hasWgConnectNotice = hasNotice "`nix-bitcoin-wg-connect` from the WireGuard preset now needs";
  hasRpcUsersNotice = hasNotice "now connect to bitcoind as their own RPC users";
  # The services that call RPC methods outside the public whitelist
  rpcUsersServices = {
    services.clightning.enable = true;
    services.mempool.enable = true;
    services.btcpayserver.enable = true;
  };
  rpcUsers = evaluate rpcUsersServices;
  hasSshPasswordNotice = hasNotice "so sshd accepts only keys";
  # The preset publishes sshd as an onion service
  secureNodeSsh = settings: {
    imports = [ ../modules/presets/secure-node.nix ];
    services.openssh = { enable = true; inherit settings; };
  };
  sshPasswordOptions = [ "PasswordAuthentication" "KbdInteractiveAuthentication" ];
  sshPasswordLogin = lib.genAttrs sshPasswordOptions (_: true);
  getSshPasswordLogin = module:
    lib.getAttrs sshPasswordOptions (evaluate module).services.openssh.settings;
  # A user that exists only outside `users.users`, for example via useradd or LDAP
  onionAccessExternalUser = {
    nix-bitcoin.onionAddresses.access.external-user = [ "bitcoind" ];
  };
  onionAccessUnknownUser = evaluate {
    nix-bitcoin.onionAddresses.access."no-such-user" = [ "bitcoind" ];
  };
  # The access key is a login name, which can differ from the attribute name
  onionAccessLoginName = {
    users.users.account = { name = "renamed-user"; isNormalUser = true; };
    nix-bitcoin.onionAddresses.access."renamed-user" = [ "bitcoind" ];
  };
  onionAccessRenamedUser = evaluate onionAccessLoginName;
  onionAccessDisabledUser = evaluate {
    users.users.disabled-user = { isNormalUser = true; enable = false; };
    nix-bitcoin.onionAddresses.access."disabled-user" = [ "bitcoind" ];
  };
  getOnionAccessUsers = config:
    lib.sort lib.lessThan (builtins.attrNames config.nix-bitcoin.onionAddresses.access);
  getBitcoinDefaults = config: with config.services.bitcoind; {
    inherit network port listen;
    rpc = { inherit (rpc) address port allowip; };
    rest = { inherit (rest) enable allowNonLocal allowUncheckedConfig; };
  };
  getRestAddresses = config: [
    config.services.lnd.restAddress
    config.services.clightning.plugins.clnrest.address
  ];

  extraConfigFixtures = map (service: {
    name = service;
    enablePath = [ "services" service "enable" ];
    optionPath = [ "services" service "extraConfig" ];
    value = "bitcoinix-test-private-setting=1";
    empty = "";
    module = {};
  }) [ "bitcoind" "clightning" "lnd" "fulcrum" ] ++ map (node: {
    name = "rtl-${node}";
    enablePath = [ "services" "rtl" "nodes" node "enable" ];
    optionPath = [ "services" "rtl" "nodes" node "extraConfig" ];
    value.Settings.logLevel = "bitcoinix-test-private-setting";
    empty = {};
    module.services.rtl.enable = true;
  }) [ "clightning" "lnd" ];
  extraConfigTests = lib.listToAttrs (lib.concatMap (fixture:
    map (case: lib.nameValuePair "testExtraConfig-${fixture.name}-${case.name}" {
      expr = let
        config = evaluate {
          imports = [
            fixture.module
            (lib.setAttrByPath fixture.enablePath case.enable)
            (lib.setAttrByPath fixture.optionPath case.value)
          ];
        };
        warnings = builtins.filter
          (lib.hasInfix "${lib.concatStringsSep "." fixture.optionPath} is non-empty.")
          config.warnings;
      in {
        count = builtins.length warnings;
        explainsResponsibility = lib.all (lib.hasInfix "responsibility") warnings;
        explainsUnsupported = lib.all (lib.hasInfix "unsupported by bitcoinix") warnings;
        keepsContentsPrivate = lib.all
          (warning: !(lib.hasInfix "bitcoinix-test-private-setting" warning)) warnings;
      };
      expected = {
        inherit (case) count;
        explainsResponsibility = true;
        explainsUnsupported = true;
        keepsContentsPrivate = true;
      };
    }) [
      { name = "populated"; enable = true; inherit (fixture) value; count = 1; }
      { name = "empty"; enable = true; value = fixture.empty; count = 0; }
      { name = "disabled"; enable = false; inherit (fixture) value; count = 0; }
    ]
  ) extraConfigFixtures);
  # Modules that write config lines themselves must not trigger the warning
  extraConfigWarnings = option: config: builtins.filter
    (lib.hasInfix "${option} is non-empty.") config.warnings;
  clightningPlugins = [
    "clboss" "clnrest" "feeadjuster" "trustedcoin" "zmq" "currencyrate" "monitor" "rebalance"
  ];
  pluginsConfigTests = lib.listToAttrs (map (plugin:
    lib.nameValuePair "testExtraConfig-clightning-plugin-${plugin}" {
      expr = map (lib.hasInfix "bitcoinix-test-private-setting") (lib.concatMap (extraConfig:
        extraConfigWarnings "services.clightning.extraConfig" (evaluate {
          services.clightning = {
            enable = true;
            plugins.${plugin}.enable = true;
            inherit extraConfig;
          };
        })
      ) [ "" "bitcoinix-test-private-setting=1" ]);
      expected = [ false ];
    }) clightningPlugins) // {
    testExtraConfig-bitcoind-remote-preset = {
      expr = let
        config = evaluate {
          imports = [ ../modules/presets/bitcoind-remote.nix ];
          services.bitcoind.enable = true;
        };
      in {
        warnings = extraConfigWarnings "services.bitcoind.extraConfig" config;
        cookie = lib.hasInfix "/run/bitcoind/.cookie" config.systemd.services.bitcoind.preStart;
        keepCookie = config.systemd.services.bitcoind.serviceConfig.RuntimeDirectoryPreserve;
      };
      expected = { warnings = []; cookie = true; keepCookie = true; };
    };
  };
  pluginMigrationTests = lib.listToAttrs (map (plugin:
    lib.nameValuePair "testClightningPluginMigration-${plugin}" {
      expr = map (case: passesVersionCheckAt case.version {
        services.clightning = {
          enable = true;
          plugins.${plugin}.enable = case.enable;
        };
      }) [
        { version = "0.1.4"; enable = true; }
        { version = "0.1.4"; enable = false; }
        { version = "0.1.5"; enable = true; }
        { version = "0.1.6"; enable = true; }
        { version = releasedVersion; enable = true; }
        { version = null; enable = true; }
      ];
      expected = [ false (!changes020Released) (!changes020Released) (!changes020Released) true true ];
    }) [ "currencyrate" "rebalance" ]);
  # Secret generation with the replication SSH key, run by the check below
  replicationGenerator = (evaluate {
    services.clightning = {
      enable = true;
      replication = { enable = true; sshfs.destination = "user@host:dir"; };
    };
  }).nix-bitcoin.generateSecretsScript;
  # lnd with these extra alt names in its cert. setup-secrets makes the
  # secrets, as on a node with `generateSecrets`. Used by the checks below.
  lndWithCert = certificate: evaluate {
    nix-bitcoin = { generateSecrets = true; secretsSetupMethod = lib.mkForce "setup-secrets"; };
    services.lnd = { enable = true; inherit certificate; };
  };
  lndCertGenerator = domain: (lndWithCert { extraDomains = [ domain ]; }).nix-bitcoin.generateSecretsScript;

  # The preset's preStart lines, run by the check below against scratch dirs
  # Data directory names that tmpfiles and systemd would otherwise split,
  # unescape or expand
  rbitcoinOddPaths = evaluate {
    services.rbitcoin = {
      enable = true;
      dataDir = "/srv/Node's archive";
      coldDataDir = "/srv/Bitcoin Archive %m \\ \"x\"";
    };
    services.rbitcoin-space = {
      enable = true;
      dataDir = "/srv/Explorer's store %m";
    };
  };
  rbitcoinTmpfiles = pkgs.writeText "rbitcoin-tmpfiles.conf"
    (lib.concatMapStrings (rule: rule + "\n")
      (lib.filter (lib.hasPrefix "d \"/srv/") rbitcoinOddPaths.systemd.tmpfiles.rules));

  # `ss -Hltne` lines for the port check's awk program, with rbitcoin's
  # socket inode 1 and another process's inode 2. A field after `ino:` that
  # names inode 1 (a cgroup path that a user chose) doesn't count.
  rbitcoinPortCheckCases = let
    program = address: (evaluate {
      services.rbitcoin = { enable = true; rpc = { enable = true; inherit address; port = 8332; }; };
    }).services.rbitcoin.rpc.portOwnedBy.program;
    line = local: ino: "LISTEN 0 4096 ${local}:8332 *:* ino:${toString ino} sk:1 cgroup:/x ino:1";
    own4 = line "127.0.0.1" 1;
    own6 = line "[::1]" 1;
    case = address: owned: lines: { program = program address; inherit owned lines; };
  in [
    (case "127.0.0.1" true [ own4 ])
    # An IPv6-only wildcard takes no IPv4 connection
    (case "127.0.0.1" true [ own4 (line "[::]" 2) ])
    (case "127.0.0.1" true [ own4 (line "127.0.0.2" 2) ])
    (case "127.0.0.1" true [ own4 (line "[::1]" 2) ])
    (case "127.0.0.1" true [ own4 (line "[::ffff:127.0.0.2]" 2) ])
    (case "127.0.0.1" false [ own4 (line "*" 2) ])
    (case "127.0.0.1" false [ own4 (line "0.0.0.0" 2) ])
    (case "127.0.0.1" false [ own4 (line "[::ffff:127.0.0.1]" 2) ])
    (case "127.0.0.1" false [ own4 (line "[::ffff:0.0.0.0]" 2) ])
    (case "127.0.0.1" false [ own4 (line "127.0.0.2%lo" 2) ])
    (case "127.0.0.1" false [ (line "[::]" 2) ])
    (case "127.0.0.1" false [ ])
    (case "127.0.0.1" false [ "LISTEN 0 4096 127.0.0.1:8332 *:* sk:1 cgroup:/ino:1" ])
    (case "::1" true [ own6 ])
    (case "::1" true [ own6 (line "0.0.0.0" 2) ])
    (case "::1" true [ own6 (line "127.0.0.1" 2) ])
    (case "::1" true [ own6 (line "[::2]" 2) ])
    (case "::1" true [ own6 (line "[::ffff:0.0.0.0]" 2) ])
    (case "::1" false [ own6 (line "[::]" 2) ])
    (case "::1" false [ own6 (line "*" 2) ])
    (case "::1" false [ own6 (line "[::1]%lo" 2) ])
  ];

  remoteRpcUser = "rpc$USER'$(id)";
  remotePresetPreStart = pkgs.writeText "bitcoind-remote-prestart"
    (import ../modules/presets/bitcoind-remote.nix {
      inherit lib pkgs;
      config = {
        services.bitcoind.rpc.users.privileged.name = remoteRpcUser;
        nix-bitcoin.secretsDir = "@secretsDir@";
      };
    }).systemd.services.bitcoind.preStart.content;

  # The command that warns about the key of bitcoind's own onion service from
  # before 0.2.2
  onionKeyWarning = config: lib.removePrefix "-"
    (lib.findFirst (lib.hasSuffix "-bitcoind-onion-key-warning") (throw "No onion key warning")
      config.systemd.services.bitcoind.serviceConfig.ExecStartPre);
  remoteBitcoind = evaluate { imports = [ ../modules/presets/bitcoind-remote.nix ]; services.bitcoind.enable = true; };

  # The public address read of bitcoind, lnd and clightning, run by the check
  # below with `set -e`, like systemd runs preStart
  publicAddressRead = cmd: pkgs.writeText "read-public-address" ''
    set -e
    ${base.config.nix-bitcoin.lib.readPublicAddress "lnd" cmd}
    echo "address: $publicAddress"
  '';

  # Every numeric listen-address option uses the unified `ipAddress` type:
  # refuses host names and zone IDs, accepts IPv4 / bare IPv6 / bracketed IPv6
  # (normalizing `[::1]` to `::1`), and works with netns-isolation.
  addressOptionTests = let
    listeners = {
      "btcpayserver.address" = 24;
      "cdk-mintd.address" = 36;
      "clightning.address" = 13;
      "clightning.plugins.clnrest.address" = 13;
      "electrs.address" = 16;
      "fulcrum.address" = 31;
      "lnd.address" = 14;
      "lnd.restAddress" = 14;
      "mempool.address" = 32;
      "mempool.frontend.address" = 21;
      "nbxplorer.address" = 23;
      "orchard.address" = 37;
      "rtl.address" = 29;
      "unbeholden-lnurl.address" = 34;
      "unbeholden-wallet.address" = 33;
    };
    # One module evaluation per probe, shared by every listener.
    probe = value: evaluate {
      imports = lib.mapAttrsToList (name: _: {
        services = lib.setAttrByPath (lib.splitString "." name) value;
      }) listeners;
    };
    probes = map probe [ "localhost" "fe80::1%lo" "10.0.0.2" "fd00::2" "[::1]" ];
    bracketedProbe = lib.last probes;
    isolated = evaluate {
      nix-bitcoin.netns-isolation.enable = true;
      services = {
        btcpayserver.enable = true;
        cdk-mintd.enable = true;
        clightning = { enable = true; plugins.clnrest.enable = true; };
        electrs.enable = true;
        fulcrum = { enable = true; port = 50002; };
        lnd = { enable = true; port = 9736; };
        mempool.enable = true;
        orchard.enable = true;
        rtl = { enable = true; nodes.lnd.enable = true; };
        unbeholden-lnurl.enable = true;
        unbeholden-wallet.enable = true;
      };
    };
  in lib.mapAttrs' (name: octet: let
    address = cfg: lib.getAttrFromPath (lib.splitString "." name) cfg.services;
  in lib.nameValuePair "testAddressOption-${name}" {
    expr = {
      accepts = map (cfg: (builtins.tryEval (address cfg)).success) probes;
      normalized = address bracketedProbe;
      netns = address isolated;
    };
    expected = {
      accepts = [ false false true true true ];
      normalized = "::1";
      netns = "169.254.1.${toString octet}";
    };
  }) listeners;

  # Tor with bitcoinix's SOCKS relay, from the preset
  withTor = module: evaluate { imports = [ ../modules/presets/enable-tor.nix module ]; };
  # The socket units that hold Tor's SOCKS port, the first of them, and their listeners
  torSocketsOf = cfg: lib.filterAttrs (n: _: lib.hasPrefix "tor-socks-proxy-" n) cfg.systemd.sockets;
  torSocketOf = cfg: lib.head (lib.attrValues (torSocketsOf cfg));
  torSocketStreams = cfg: lib.concatMap (s: s.listenStreams) (lib.attrValues (torSocketsOf cfg));
  # The services that bind to Tor's socket and start after it
  torClientsOf = cfg: let unit = "${lib.head (lib.attrNames (torSocketsOf cfg))}.socket"; in
    builtins.attrNames (lib.filterAttrs (_: service: builtins.elem unit service.bindsTo && builtins.elem unit service.after)
      cfg.systemd.services);
  failsWith = phrase: cfg: builtins.any (lib.hasInfix phrase) (failedAssertions cfg);
  # Unit settings as merged by NixOS, from services of one evaluation, for cases
  # that test only how bitcoinix reads a setting and need no evaluation of their
  # own. Takes and returns lists of `serviceConfig` by group.
  unitSettings = groups: let
    name = group: i: "nb-${group}-${toString i}";
    services = (evaluate {
      systemd.services = lib.listToAttrs (lib.concatLists (lib.mapAttrsToList (group: cases:
        lib.imap0 (i: serviceConfig: lib.nameValuePair (name group i) { inherit serviceConfig; }) cases) groups));
    }).systemd.services;
  in lib.mapAttrs (group: cases: lib.genList (i: services.${name group i}.serviceConfig) (lib.length cases)) groups;

  # A build check of the system, run by the checks below
  systemCheck = name: config: lib.head (builtins.filter (check: check.name == name)
    config.system.checks);
  # The build check of the torrc that Tor reads
  torrcCheck = systemCheck "check-tor-socks-torrc";
  # The check reports every line that it refuses, so each case below is one
  # torrc with the lines that it must report
  torrcRefused = map ({ module, errors, reason }: pkgs.testers.testBuildFailure' {
    drv = torrcCheck (withTor module);
    expectedBuilderLogEntries = map (error: "Error: ${error}") errors ++ [ reason ];
  }) [
    # Tor reads each of these lines as SocksPolicy or %include. A newline in a
    # setting, an onion service's path, a SOCKS flag or a log adds a line. Each
    # line has a reject address of its own, so that each refusal shows.
    { module = {
        services.tor.settings = {
          SocksPolicy = [ "reject 192.0.2.1/32" ];
          SocksP = "reject 192.0.2.2/32";
          "+SocksPolicy" = "reject 192.0.2.3/32";
          sockspo = "reject 192.0.2.4/32";
          "\tSocksPolicy" = "reject 192.0.2.5/32";
          "SocksPolicy\treject" = "192.0.2.6/32";
          ContactInfo = "operator\nSocksPolicy reject 192.0.2.7/32";
          "%include" = "/etc/tor/extra1.conf";
          Log = [
            "notice stdout\n+%include /etc/tor/extra2.conf"
            # Tor drops every CR. So the comments run to the newline, and a CRLF
            # ends a line like a newline.
            "notice stdout\n#\r\\\nSocksPolicy reject 192.0.2.8/32"
            "notice stdout\n#\r\\\n%include /etc/tor/extra3.conf"
            "notice stdout\r\nSocksPolicy reject 192.0.2.9/32"
          ];
          # Tor binds a bare port on 127.0.0.1, reads "SocksPor" as SocksPort, and
          # __SocksPort is SocksPort too. 0.0.0.0 takes 127.0.0.1's port.
          SocksPor = "9050";
          "__SocksPort" = "0.0.0.0:9050 IsolateDestAddr";
        };
        services.tor.relay.onionServices.test.path = "/var/lib/tor/onion/test\nSocksPolicy reject 192.0.2.10/32";
        services.tor.client.socksListenAddress.flags = [ "IsolateSOCKSAuth\nSocksPolicy reject 192.0.2.11/32" ];
      };
      errors = map (line: "torrc line ${line}") [
        "'SocksPolicy reject 192.0.2.1/32' is a SocksPolicy"
        "'SocksP reject 192.0.2.2/32' is a SocksPolicy"
        "'+SocksPolicy reject 192.0.2.3/32' is a SocksPolicy"
        "'sockspo reject 192.0.2.4/32' is a SocksPolicy"
        "'SocksPolicy reject 192.0.2.5/32' is a SocksPolicy"
        "'SocksPolicy\\treject 192.0.2.6/32' is a SocksPolicy"
        "'SocksPolicy reject 192.0.2.7/32' is a SocksPolicy"
        "'%include /etc/tor/extra1.conf' is a %include"
        "'+%include /etc/tor/extra2.conf' is a %include"
        "'SocksPolicy reject 192.0.2.8/32' is a SocksPolicy"
        "'%include /etc/tor/extra3.conf' is a %include"
        "'SocksPolicy reject 192.0.2.9/32' is a SocksPolicy"
        "'SocksPolicy reject 192.0.2.10/32' is a SocksPolicy"
        "'SocksPolicy reject 192.0.2.11/32 IsolateDestAddr' is a SocksPolicy"
        "'SocksPor 9050' makes Tor bind 127.0.0.1:9050, which systemd holds"
        "'__SocksPort 0.0.0.0:9050 IsolateDestAddr' makes Tor bind 127.0.0.1:9050, which systemd holds"
      ];
      reason = "Tor sees every client as the relay";
    }
    # A SOCKSPort of its own replaces the relay's socket, and Tor binds the port
    # that systemd holds
    { module.services.tor.settings.SOCKSPort = lib.mkForce [ { addr = "127.0.0.1"; port = 9050; } ];
      errors = [
        "torrc line 'SOCKSPort 127.0.0.1:9050' makes Tor bind 127.0.0.1:9050, which systemd holds"
        "no SocksPort in the torrc listens on the relay's socket unix:/run/tor-socks/socks"
      ];
      reason = "Keep the SocksPort that bitcoinix sets in services.tor.settings.SOCKSPort.";
    }
    # Without a SocksPort, Tor binds 127.0.0.1:9050. A line starting with `/`
    # clears the SocksPort lines before it.
    { module.services.tor.settings.SOCKSPort = lib.mkForce [];
      errors = [
        "the torrc has no SocksPort, so Tor binds 127.0.0.1:9050, which systemd holds"
        "no SocksPort in the torrc listens on the relay's socket unix:/run/tor-socks/socks"
      ];
      reason = "set `services.tor.client.socksListenAddress.unix = null;`";
    }
    { module.services.tor.relay.onionServices.test.path = "/var/lib/tor/onion/test\n/SocksPort";
      errors = [
        "the torrc has no SocksPort, so Tor binds 127.0.0.1:9050, which systemd holds"
        "no SocksPort in the torrc listens on the relay's socket unix:/run/tor-socks/socks"
      ];
      reason = "relays it to Tor's Unix socket /run/tor-socks/socks";
    }
    # Tor refuses a value for SocksPortLines, also with a key that Tor takes for
    # it and when a later line clears SocksPort. The last line keeps the
    # relay's socket.
    { module = {
        services.tor.settings = {
          SocksPortLines = "9150";
          SOCKSPORTL = "unix:/run/tor-socks/other";
          "+socksportlines" = "127.0.0.1:9152";
        };
        services.tor.relay.onionServices.test.path =
          "/var/lib/tor/onion/test\nSocksPortLines 9153\n/SocksPort\nSocksPort unix:/run/tor-socks/socks";
      };
      errors = map (line: "torrc line ${line} assigns a value to SocksPortLines") [
        "'SocksPortLines 9150'"
        "'SOCKSPORTL unix:/run/tor-socks/other'"
        "'+socksportlines 127.0.0.1:9152'"
        "'SocksPortLines 9153'"
      ];
      reason = "Tor refuses a value for SocksPortLines, so Tor doesn't start.";
    }
  ];
  # With a value for SocksPortLines, the check doesn't offer `unix = null` for
  # the other errors, because Tor refuses that line in both modes
  torrcPortLinesMixed = pkgs.testers.testBuildFailure (torrcCheck (withTor {
    services.tor.settings = {
      SOCKSPort = lib.mkForce [ { addr = "127.0.0.1"; port = 9050; } ];
      SocksPortLines = "9150";
    };
  }));
  # Tor refuses a backslash-newline in a quoted value
  torrcUnreadable = pkgs.testers.testBuildFailure' {
    drv = torrcCheck (withTor { services.tor.settings.ContactInfo = "\"operator \\\nfoo\""; });
    expectedBuilderLogEntries = [ "Error: Tor can't read" "a quoted value has an invalid escape" ];
  };
  # systemd binds Tor's SOCKS address IPv6-only, so it can't bind an
  # IPv4-mapped address
  torAddressCheck = addr: systemCheck "check-tor-socks-address"
    (withTor { services.tor.client.socksListenAddress.addr = addr; });
  torAddressRefused = pkgs.testers.testBuildFailure' {
    drv = torAddressCheck "[::ffff:127.0.0.1]";
    expectedBuilderLogEntries = [ "Error: services.tor.client.socksListenAddress.addr must not be an IPv4-mapped IPv6 address, use 127.0.0.1 instead of [::ffff:127.0.0.1]" ];
  };
  torAddressAccepted = map torAddressCheck [ "127.0.0.1" "[::1]" ];
  # `torEnforced` has the onion services of bitcoind and electrs
  torrcAccepted = map torrcCheck [
    torEnforced
    torEnforcedNetns
    (withTor {
      services.tor.relay.onionServices.test.path = "/var/lib/tor/onion/test";
      services.tor.settings = {
        # Tor reads "Socks" as Socks4Proxy and "__S" as __SbwsExit
        SocksTimeout = 120; Socks = "127.0.0.1:1080"; "__S" = "9050";
        # The relay's socket in quotes, and SOCKS ports that systemd doesn't
        # hold: another port, another address, IPv6 and a port that Tor picks
        SOCKSPort = lib.mkForce [];
        SocksPort = "unix:\"/run/tor-socks/socks\" IsolateDestAddr";
        SocksPor = [ "127.0.0.1:19050" "127.0.0.2:9050" "[::1]:9050" "auto" ];
        # Tor drops every CR and reads no SocksPolicy here: a backslash before a
        # CRLF continues the line, a lone CR joins two lines, and a `#` on a
        # continued line comments out the rest of it, while the value goes on.
        ContactInfo = "operator\\\r\nSocksPolicy reject 192.0.2.0/24";
        Log = [
          "notice stdout\rSocksPolicy reject 192.0.2.0/24"
          "notice stdout\\\nsecond # note\nSocksPolicy reject 192.0.2.0/24"
          # Tor skips an empty value for SocksPortLines
          "notice stdout\nSocksPortLines # note"
          "notice stdout\nSocksPortLines \"\""
        ];
        # A key with a leading `/` clears SocksPort, and NixOS writes this line
        # before the SocksPort lines
        "/SocksPortLines" = "9150";
      };
    })
  ];

  lnurlConfig = backend: module: evaluate {
    imports = [ module ];
    services.unbeholden-lnurl = {
      enable = true;
      inherit backend;
      settings.addresses.test = {
        description = "Bitcoinix test";
        min_sendable = 1000;
        max_sendable = 1000000;
      };
    };
  };
  lnurlTests = lib.listToAttrs (lib.concatMap (backend: let
    config = lnurlConfig backend {};
    unit = config.systemd.services.unbeholden-lnurl;
  in [
    (lib.nameValuePair "testLnurl-${backend}-backend" {
      expr = {
        lnd = config.services.lnd.enable;
        cln = config.services.clightning.enable;
        assertions = failedAssertions config;
      };
      expected = { lnd = backend == "lnd"; cln = backend == "clightning"; assertions = []; };
    })
    (lib.nameValuePair "testLnurl-${backend}-unit" {
      expr = {
        user = unit.serviceConfig.User;
        startsWithBackend = builtins.elem "${backend}.service" unit.after;
        # A switch that changes the keys runs setup-secrets first
        startsAfterSecrets = map (builtins.elem "nix-bitcoin-secrets.target") [ unit.wants unit.after ];
        privateTmp = unit.serviceConfig.PrivateTmp;
        noNewPrivileges = unit.serviceConfig.NoNewPrivileges;
      };
      expected = {
        user = "unbeholden-lnurl";
        startsWithBackend = true;
        startsAfterSecrets = [ true true ];
        privateTmp = true;
        noNewPrivileges = true;
      };
    })
    (lib.nameValuePair "testLnurl-${backend}-secrets" {
      expr = map (name: config.nix-bitcoin.secrets.${name}.user)
        [ "unbeholden-lnurl-verify" "unbeholden-lnurl-withdraw" ];
      expected = [ "unbeholden-lnurl" "unbeholden-lnurl" ];
    })
    (lib.nameValuePair "testLnurl-${backend}-netns" {
      expr = let
        isolated = lnurlConfig backend { nix-bitcoin.netns-isolation.enable = true; };
      in {
        inherit (isolated.services.unbeholden-lnurl) address;
        inherit (isolated.nix-bitcoin.netns-isolation.services.unbeholden-lnurl) connections;
      };
      expected = {
        address = "169.254.1.34";
        connections = [ backend "nginx" ];
      };
    })
  ]) [ "lnd" "clightning" ]) // {
    testLnurlLndReceivePermissions = {
      expr = builtins.fromJSON ("["
        + (lnurlConfig "lnd" {}).services.lnd.macaroons.unbeholden-lnurl.permissions + "]");
      expected = map (action: { entity = "uri"; inherit action; }) [
        "/lnrpc.Lightning/AddInvoice"
        "/lnrpc.Lightning/LookupInvoice"
        "/lnrpc.Lightning/ListInvoices"
        "/lnrpc.Lightning/SubscribeInvoices"
      ];
    };
    testLnurlPaymentsPermissions = {
      expr = builtins.fromJSON ("[" + (evaluate {
        services.unbeholden-lnurl = {
          enable = true;
          settings.payments.clients.shop.token_file = "/run/shop";
        };
      }).services.lnd.macaroons.unbeholden-lnurl.permissions + "]");
      expected = map (action: { entity = "uri"; inherit action; }) [
        "/routerrpc.Router/SendPaymentV2"
        "/routerrpc.Router/TrackPaymentV2"
        "/lnrpc.Lightning/GetInfo"
      ];
    };
    testLnurlWebhooksOnlyPermissions = let
      config = evaluate {
        services.unbeholden-lnurl = {
          enable = true;
          settings.notifications.webhooks.hook = {
            url = "https://example.com/hook";
            events = [ "payment.received" ];
            secret_file = "/run/hook";
          };
        };
      };
    in {
      expr = {
        assertions = failedAssertions config;
        permissions = builtins.fromJSON
          ("[" + config.services.lnd.macaroons.unbeholden-lnurl.permissions + "]");
      };
      expected = {
        assertions = [];
        permissions = map (action: { entity = "uri"; inherit action; }) [
          "/lnrpc.Lightning/LookupInvoice"
          "/lnrpc.Lightning/ListInvoices"
          "/lnrpc.Lightning/SubscribeInvoices"
        ];
      };
    };
    testLnurlSentWebhookPermissions = {
      expr = builtins.fromJSON ("[" + (evaluate {
        services.unbeholden-lnurl = {
          enable = true;
          settings.payments.clients.shop.token_file = "/run/shop";
          settings.notifications.webhooks.hook = {
            url = "https://example.com/hook";
            events = [ "payment.sent" "payment.failed" ];
            secret_file = "/run/hook";
          };
        };
      }).services.lnd.macaroons.unbeholden-lnurl.permissions + "]");
      expected = map (action: { entity = "uri"; inherit action; }) [
        "/routerrpc.Router/SendPaymentV2"
        "/routerrpc.Router/TrackPaymentV2"
        "/lnrpc.Lightning/GetInfo"
      ];
    };
    testLnurlRejectsStoredSecrets = let
      rejected = settings: lib.any (lib.hasInfix "instead of `token`, `secret` or a Nix path")
        (failedAssertions (evaluate {
          services.unbeholden-lnurl = { enable = true; inherit settings; };
        }));
      client = token: { payments.clients.shop = token; };
      hook = secret: {
        notifications.webhooks.hook = { url = "https://example.com/hook";
          events = [ "payment.received" ]; } // secret;
      };
      ntfy = token: { notifications.ntfy = { url = "https://ntfy.sh"; topic = "test"; } // token; };
      # The service opens a relative path from its data dir, /var/lib/unbeholden-lnurl
      relativeStored = "../../..${builtins.storeDir}/00000000000000000000000000000000-secret";
    in {
      expr = map rejected [
        (client { token_file = "/run/shop"; })
        (client { token = "0123456789abcdef0123456789abcdef"; })
        (client { token_file = ./configuration.nix; })
        (client { token_file = "${./configuration.nix}"; })
        (client { token_file = relativeStored; })
        (client { token_file = "shop-token"; })
        (hook { secret_file = "/run/hook"; })
        (hook { secret = "whsec_" + "MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY="; })
        (hook { secret_file = ./configuration.nix; })
        (hook { secret_file = relativeStored; })
        # Unlike a payments client, ntfy works without a token
        (ntfy {})
        (ntfy { token_file = "/run/ntfy"; })
        (ntfy { token = "tk_0123456789abcdef0123456789abc"; })
        (ntfy { token_file = ./configuration.nix; })
        (ntfy { token_file = "${builtins.storeDir}/00000000000000000000000000000000-secret"; })
        (ntfy { token_file = relativeStored; })
        # The service treats an empty value as unset, and the module drops null
        (ntfy { token = ""; })
        (ntfy { token = null; })
        (ntfy { token_file = null; })
      ];
      expected = [ false true true true true false false true true true false false true true true true
        false false false ];
    };
    # A key file in the store would put the key in the world-readable store
    testLnurlRejectsStoredKeyFiles = let
      rejectedWith = module: lib.any (lib.hasInfix "instead of `token`, `secret` or a Nix path")
        (failedAssertions (lnurlConfig "lnd" module));
      rejected = settings: rejectedWith { services.unbeholden-lnurl = { inherit settings; }; };
      runtimeAndStored = setting: map (file: rejected (lib.setAttrByPath setting file))
        [ "/run/keys/lnurl-key" "${pkgs.writeText "lnurl-key" "x"}"
          "${builtins.storeDir}/00000000000000000000000000000000-lnurl-key"
          "/${builtins.storeDir}/./00000000000000000000000000000000-lnurl-key"
          # Relative to the data dir, /var/lib/unbeholden-lnurl
          "../../..${builtins.storeDir}/00000000000000000000000000000000-lnurl-key" ];
    in {
      expr = {
        unset = rejected { withdraw_secret = "0123456789abcdef0123456789abcdef"; };
        verify = runtimeAndStored [ "verify_key_file" ];
        withdraw = runtimeAndStored [ "withdraw_secret_file" ];
        nostr = runtimeAndStored [ "nostr" "private_key_file" ];
        # /var/run/.. is /, since /var/run links to /run
        varRun = rejected {
          verify_key_file = "/var/run/..${builtins.storeDir}/00000000000000000000000000000000-lnurl-key";
        };
        # In the store only from the data dir. From /, it would be /store/….
        dataDir = rejectedWith {
          services.unbeholden-lnurl = {
            dataDir = "/nix";
            settings.verify_key_file = "store/00000000000000000000000000000000-lnurl-key";
          };
        };
      };
      expected = {
        unset = false;
        varRun = true;
        dataDir = true;
        verify = [ false true true true true ];
        withdraw = [ false true true true true ];
        nostr = [ false true true true true ];
      };
    };
    testLnurlWarnsAboutPaymentsExposure = let
      warnings = module: map (warning: lib.head (lib.splitString "\n" warning))
        (builtins.filter (lib.hasPrefix "services.unbeholden-lnurl:") (evaluate {
          imports = [ module ];
          services.unbeholden-lnurl = {
            enable = true;
            settings.payments.clients.shop.token_file = "/run/shop";
          };
        }).warnings);
      noClient = lnurlConfig "lnd" { nix-bitcoin.onionServices.unbeholden-lnurl.enable = true; };
    in {
      expr = {
        default = warnings {};
        isolated = warnings { nix-bitcoin.netns-isolation.enable = true; };
        onion = warnings {
          nix-bitcoin.netns-isolation.enable = true;
          nix-bitcoin.onionServices.unbeholden-lnurl.enable = true;
        };
        noClient = builtins.filter (lib.hasPrefix "services.unbeholden-lnurl:") noClient.warnings;
      };
      expected = {
        default = [ "services.unbeholden-lnurl: payments clients without nix-bitcoin.netns-isolation." ];
        isolated = [];
        onion = [ "services.unbeholden-lnurl: the onion service exposes the payments API at /payments." ];
        noClient = [];
      };
    };
    testLnurlRejectsTorAddress = let
      rejected = { netns ? false, onion ? true, address ? "127.0.0.1",
                   trusted ? [], allowed ? null }: let
        messages = lib.filter (lib.hasInfix "where Tor connects from")
          (failedAssertions (evaluate {
            nix-bitcoin.netns-isolation.enable = netns;
            nix-bitcoin.onionServices.unbeholden-lnurl.enable = onion;
            services.unbeholden-lnurl = {
              enable = true;
              address = lib.mkIf (!netns) address;
              settings.trusted_proxies = trusted;
              settings.payments.clients.shop = { token_file = "/run/shop"; }
                // lib.optionalAttrs (allowed != null) { allowed_ips = allowed; };
            };
          }));
      in lib.filter (option: lib.any (lib.hasPrefix "services.unbeholden-lnurl: ${option}") messages)
        [ "`trusted_proxies`" "the `allowed_ips`" ];
    in {
      expr = lib.mapAttrs (_: rejected) {
        trustedLoopback = { trusted = [ "127.0.0.1" ]; };
        allowedLoopbackRange = { allowed = [ "10.0.0.0/8" "127.0.0.0/8" ]; };
        allowedEverything = { allowed = [ "0.0.0.0/0" ]; };
        allowedMapped = { allowed = [ "::ffff:127.0.0.1" ]; };
        allowedMappedRange = { allowed = [ "::ffff:127.0.0.0/104" ]; };
        allowedOtherFamily = { allowed = [ "::1" ]; trusted = [ "::/0" ]; };
        allowedOther = { allowed = [ "127.0.0.2" "10.0.0.0/8" ]; };
        noAllowedIps = {};
        withoutOnion = { onion = false; trusted = [ "127.0.0.1" ]; allowed = [ "127.0.0.1" ]; };
        ipv6Any = { address = "::"; allowed = [ "::/0" ]; trusted = [ "::0:1" ]; };
        ipv6Loopback = { address = "::"; allowed = [ "127.0.0.1" ]; trusted = [ "::2/127" ]; };
        netnsBridge = { netns = true; allowed = [ "169.254.1.0/24" ]; trusted = [ "169.254.1.10" ]; };
        netnsNginx = { netns = true; allowed = [ "127.0.0.1" ]; trusted = [ "169.254.1.21" ]; };
        ipv6AnyZero = { address = "::0"; allowed = [ "::1" ]; trusted = [ "::1" ]; };
        ipv6AnyFull = { address = "0:0:0:0:0:0:0:0"; allowed = [ "::1" ]; trusted = [ "::1" ]; };
        ipv4Any = { address = "0.0.0.0"; allowed = [ "127.0.0.1" ]; };
        loopbackOther = { address = "127.0.0.2"; allowed = [ "127.0.0.1" ]; trusted = [ "127.0.0.1" ]; };
        loopbackOtherSelf = { address = "127.0.0.2"; allowed = [ "127.0.0.2" ]; trusted = [ "127.0.0.3" ]; };
      };
      expected = {
        trustedLoopback = [ "`trusted_proxies`" ];
        allowedLoopbackRange = [ "the `allowed_ips`" ];
        allowedEverything = [ "the `allowed_ips`" ];
        allowedMapped = [ "the `allowed_ips`" ];
        allowedMappedRange = [];
        allowedOtherFamily = [];
        allowedOther = [];
        noAllowedIps = [];
        withoutOnion = [];
        ipv6Any = [ "`trusted_proxies`" "the `allowed_ips`" ];
        ipv6Loopback = [];
        netnsBridge = [ "`trusted_proxies`" "the `allowed_ips`" ];
        netnsNginx = [];
        ipv6AnyZero = [ "`trusted_proxies`" "the `allowed_ips`" ];
        ipv6AnyFull = [ "`trusted_proxies`" "the `allowed_ips`" ];
        ipv4Any = [ "the `allowed_ips`" ];
        loopbackOther = [ "`trusted_proxies`" "the `allowed_ips`" ];
        loopbackOtherSelf = [ "the `allowed_ips`" ];
      };
    };
    # Host names, zone IDs and out-of-range CIDRs fail option typing even without an onion service.
    testLnurlRejectsInvalidAllowlistEntries = let
      evaluates = settings: (builtins.tryEval (builtins.deepSeq
        (lnurlConfig "lnd" { services.unbeholden-lnurl.settings = settings; })
          .services.unbeholden-lnurl.settings true)).success;
      client = allowed_ips: { payments.clients.shop = { token_file = "/run/shop"; inherit allowed_ips; }; };
    in {
      expr = map evaluates [
        { trusted_proxies = [ "::1%lo" ]; }
        { trusted_proxies = [ "127.0.0.1/33" ]; }
        (client [ "::1%lo" ])
        (client [ "::ffff:169.254.1.10%nb-br" ])
        (client [ "localhost" ])
        { trusted_proxies = [ "192.0.2.0/24" "2001:db8::/64" ]; }
        (client [ "192.0.2.10" "2001:db8::/64" ])
      ];
      expected = [ false false false false false true true ];
    };
    testLnurlRejectsDuplicateVoucherIds = let
      voucher = attrs: { domain = "example.com"; description = "Tip"; amount = 1000; } // attrs;
      duplicates = withdraw: lib.filter (lib.hasPrefix "services.unbeholden-lnurl: duplicate withdraw voucher IDs")
        (failedAssertions (evaluate {
          services.unbeholden-lnurl = { enable = true; settings.withdraw = withdraw; };
        }));
    in {
      expr = map duplicates [
        [ (voucher { id = "tip-001"; }) (voucher { prefix = "tip"; count = 2; }) ]
        [ (voucher { id = "tip-1000"; }) (voucher { prefix = "tip"; count = 1000; }) ]
        [ (voucher { id = "tip-003"; }) (voucher { prefix = "tip"; count = 2; }) ]
      ];
      expected = [
        [ "services.unbeholden-lnurl: duplicate withdraw voucher IDs: tip-001" ]
        [ "services.unbeholden-lnurl: duplicate withdraw voucher IDs: tip-1000" ]
        []
      ];
    };
    testLnurlRevokesUnusedRune = {
      expr = lib.mapAttrs (_: config: lib.hasInfix "unbeholden-lnurl-rune"
        config.systemd.services.clightning.postStart) {
        cln = lnurlConfig "clightning" {};
        lnd = lnurlConfig "lnd" { services.clightning.enable = true; };
        disabled = evaluate { services.clightning.enable = true; };
      };
      expected = { cln = false; lnd = true; disabled = true; };
    };
    testLnurlTorProxy = {
      expr = let config = lnurlConfig "clightning" {
        imports = [ ../modules/presets/enable-tor.nix ];
      }; in {
        enforce = config.services.unbeholden-lnurl.tor.enforce;
        proxy = config.services.unbeholden-lnurl.settings.outbound_proxy;
      };
      expected = { enforce = true; proxy = "socks5://127.0.0.1:9050"; };
    };
    testLnurlRequiresFeature = {
      expr = builtins.elem "services.unbeholden-lnurl requires addresses, withdraw vouchers, payments clients, notifications or nostr in its settings."
        (failedAssertions (evaluate { services.unbeholden-lnurl.enable = true; }));
      expected = true;
    };
    # An inline voucher secret would be in the world-readable store
    testLnurlRejectsInlineWithdrawSecret = let
      lnurl = settings: lnurlConfig "lnd" { services.unbeholden-lnurl = { inherit settings; }; };
      inline = lnurl { withdraw_secret = "0123456789abcdef0123456789abcdef"; };
      # The service treats an empty value as unset, and the module drops null
      unset = map (secret: lnurl { withdraw_secret = secret; }) [ null "" ];
      default = lnurl {};
    in {
      expr = {
        # Only this assertion. The test config has no vouchers, and
        # `withdraw_secret_file` is null.
        inline = map (lib.hasPrefix "services.unbeholden-lnurl: remove `withdraw_secret`.")
          (failedAssertions inline);
        unset = map failedAssertions unset;
        files = map (config: config.services.unbeholden-lnurl.settings.withdraw_secret_file)
          ([ inline ] ++ unset ++ [ default ]);
        # The secret is declared only without `withdraw_secret`
        secrets = map (config: config.nix-bitcoin.secrets ? unbeholden-lnurl-withdraw)
          ([ inline ] ++ unset ++ [ default ]);
      };
      expected = {
        inline = [ true ];
        unset = [ [] [] ];
        files = [ null null null "/etc/nix-bitcoin-secrets/unbeholden-lnurl-withdraw" ];
        secrets = [ false false false true ];
      };
    };
    # Without a voucher secret, the service refuses to start with vouchers
    testLnurlVouchersNeedSecret = let
      voucher = { id = "tip-001"; domain = "example.com"; description = "Tip"; amount = 1000; };
      failed = settings: failedAssertions
        (lnurlConfig "lnd" { services.unbeholden-lnurl = { inherit settings; }; });
      rejected = settings: lib.any
        (lib.hasPrefix "services.unbeholden-lnurl: withdraw vouchers need a voucher secret")
        (failed ({ withdraw = [ voucher ]; } // settings));
    in {
      expr = {
        unset = rejected { withdraw_secret_file = null; };
        empty = rejected { withdraw_secret_file = ""; };
        # Any `withdraw_secret` leaves `withdraw_secret_file` null
        nullSecret = rejected { withdraw_secret = null; };
        default = rejected {};
        runtime = rejected { withdraw_secret_file = "/run/keys/withdraw"; };
        # Without vouchers, no setting needs the secret
        noVouchers = failed { withdraw_secret_file = null; };
      };
      expected = {
        unset = true; empty = true; nullSecret = true; default = false; runtime = false;
        noVouchers = [];
      };
    };
    # Credentials in the ntfy URL would be in the world-readable store
    testLnurlRejectsNtfyUrlCredentials = let
      failed = url: failedAssertions (lnurlConfig "lnd" {
        services.unbeholden-lnurl.settings.notifications.ntfy = { inherit url; topic = "test"; };
      });
      rejected = url: map
        (lib.hasPrefix "services.unbeholden-lnurl: remove the credentials from `notifications.ntfy.url`.")
        (failed url);
      queryRejected = ntfy: map
        (lib.hasPrefix "services.unbeholden-lnurl: remove the `?` and the query after it")
        (failedAssertions (lnurlConfig "lnd" {
          services.unbeholden-lnurl.settings.notifications = { inherit ntfy; };
        }));
    in {
      expr = {
        password = rejected "https://user:password@ntfy.example.com";
        user = rejected "https://user@ntfy.example.com";
        # As for Go's url.Parse, an `@` after the host isn't userinfo
        path = failed "https://ntfy.example.com/user@example.com";
        # ntfy accepts credentials in the query. The service appends the topic to the URL.
        # The `@` in the query must not count as userinfo
        urlQuery = queryRejected { url = "https://ntfy.example.com?auth=dGVzdA&email=user@example.com"; topic = "test"; };
        topicQuery = queryRejected { url = "https://ntfy.example.com"; topic = "test?auth=dGVzdA"; };
        topicNotString = queryRejected { url = "https://ntfy.example.com"; topic = 1; };
        fragment = failed "https://ntfy.example.com#user@example.com";
        notString = failed 1;
        plain = failed "https://ntfy.example.com";
        noNtfy = failedAssertions (lnurlConfig "lnd" {});
      };
      expected = {
        password = [ true ]; user = [ true ];
        urlQuery = [ true ]; topicQuery = [ true ]; topicNotString = [];
        path = []; fragment = []; notString = []; plain = []; noNtfy = [];
      };
    };
    # A key file at another path replaces the secret
    testLnurlCustomKeyFiles = let
      secrets = settings: let
        inherit (lnurlConfig "lnd" { services.unbeholden-lnurl = { inherit settings; }; }) nix-bitcoin;
      in {
        declared = lib.filter (lib.hasPrefix "unbeholden-lnurl-") (lib.attrNames nix-bitcoin.secrets);
        generated = lib.filter (name: lib.hasInfix "writeSecret ${name} " nix-bitcoin.generateSecretsCmds.unbeholden-lnurl)
          [ "unbeholden-lnurl-nostr" "unbeholden-lnurl-verify" "unbeholden-lnurl-withdraw" ];
      };
      both = names: { declared = names; generated = names; };
    in {
      expr = {
        default = secrets {};
        nostr = secrets { nostr = {}; };
        customVerify = secrets { verify_key_file = "/run/keys/verify"; };
        customWithdraw = secrets { withdraw_secret_file = "/run/keys/withdraw"; };
        customNostr = secrets { nostr.private_key_file = "/run/keys/nostr"; };
      };
      expected = {
        default = both [ "unbeholden-lnurl-verify" "unbeholden-lnurl-withdraw" ];
        nostr = both [ "unbeholden-lnurl-nostr" "unbeholden-lnurl-verify" "unbeholden-lnurl-withdraw" ];
        customVerify = both [ "unbeholden-lnurl-withdraw" ];
        customWithdraw = both [ "unbeholden-lnurl-verify" ];
        customNostr = both [ "unbeholden-lnurl-verify" "unbeholden-lnurl-withdraw" ];
      };
    };
    # Another spelling of the default file keeps the secret. Without it,
    # setup-secrets would make the existing key readable only by root.
    testLnurlNormalizedKeyFiles = let
      declared = secretsDir: settings: lib.filter (lib.hasPrefix "unbeholden-lnurl-")
        (lib.attrNames (lnurlConfig "lnd" {
          nix-bitcoin = { inherit secretsDir; };
          services.unbeholden-lnurl = { inherit settings; };
        }).nix-bitcoin.secrets);
      verify = file: lib.elem "unbeholden-lnurl-verify" (declared "/secrets" { verify_key_file = file; });
    in {
      expr = {
        dot = verify "/secrets/./unbeholden-lnurl-verify";
        slashes = verify "//secrets//unbeholden-lnurl-verify";
        parent = verify "/secrets/keys/../unbeholden-lnurl-verify";
        other = verify "/secrets/keys/unbeholden-lnurl-verify";
        # The service opens a relative path from its data dir, /var/lib/unbeholden-lnurl
        relative = verify "../../../secrets/unbeholden-lnurl-verify";
        relativeOther = verify "unbeholden-lnurl-verify";
        # The default file only from the data dir. From /, it would be /secrets/….
        relativeDataDir = (lnurlConfig "lnd" {
          nix-bitcoin.secretsDir = "/srv/secrets";
          services.unbeholden-lnurl = {
            dataDir = "/srv/lnurl";
            settings.verify_key_file = "../secrets/unbeholden-lnurl-verify";
          };
        }).nix-bitcoin.secrets ? unbeholden-lnurl-verify;
        # NixOS links /var/run to /run
        varRun = lib.elem "unbeholden-lnurl-verify" (declared "/run/lnurl-secrets"
          { verify_key_file = "/var/run/lnurl-secrets/unbeholden-lnurl-verify"; });
        runVarRun = lib.elem "unbeholden-lnurl-verify" (declared "/var/run/lnurl-secrets"
          { verify_key_file = "/run/lnurl-secrets/unbeholden-lnurl-verify"; });
        varRunner = lib.elem "unbeholden-lnurl-verify" (declared "/runner/lnurl-secrets"
          { verify_key_file = "/var/runner/lnurl-secrets/unbeholden-lnurl-verify"; });
        # The kernel follows /var/run before it applies the `..` after it
        varRunParent = lib.elem "unbeholden-lnurl-verify" (declared "/etc/nix-bitcoin-secrets"
          { verify_key_file = "/var/run/../etc/nix-bitcoin-secrets/unbeholden-lnurl-verify"; });
        varDotRunParent = lib.elem "unbeholden-lnurl-verify" (declared "/etc/nix-bitcoin-secrets"
          { verify_key_file = "/var/./run/../etc/nix-bitcoin-secrets/unbeholden-lnurl-verify"; });
        secretsDir = declared "//secrets/./" {
          verify_key_file = "/secrets/unbeholden-lnurl-verify";
          withdraw_secret_file = "/secrets/unbeholden-lnurl-withdraw";
          nostr.private_key_file = "/secrets/unbeholden-lnurl-nostr";
        };
      };
      expected = {
        dot = true;
        slashes = true;
        parent = true;
        other = false;
        relative = true;
        relativeOther = false;
        relativeDataDir = true;
        varRun = true;
        runVarRun = true;
        varRunner = false;
        varRunParent = true;
        varDotRunParent = true;
        secretsDir = [ "unbeholden-lnurl-nostr" "unbeholden-lnurl-verify" "unbeholden-lnurl-withdraw" ];
      };
    };
    testLnurlDisabled = {
      expr = builtins.hasAttr "unbeholden-lnurl" modulesOnly.systemd.services;
      expected = false;
    };
    testLnurlRejectsNonPositiveAmounts = {
      expr = (builtins.tryEval (builtins.deepSeq
        (lnurlConfig "lnd" {
          services.unbeholden-lnurl.settings.addresses.test.min_sendable = lib.mkForce 0;
        }).services.unbeholden-lnurl.settings.addresses true)).success;
      expected = false;
    };
  };

  addressTypeTests = import ./address-types.nix { inherit lib base; };
  addressMigrationTests = import ./address-migrations.nix { inherit lib base; };
  orchardTests = import ./orchard-configuration.nix { inherit lib evaluate failedAssertions; };
  cdkMintdTests = import ./cdk-mintd-configuration.nix { inherit lib evaluate failedAssertions; };

  tests = lib.mapAttrs' (name: case: lib.nameValuePair "testREST-${name}" {
    expr = restAllowed case.args;
    inherit (case) expected;
  }) restCases // addressTypeTests // addressMigrationTests // cdkMintdTests // orchardTests // lnurlTests // extraConfigTests // pluginsConfigTests // pluginMigrationTests
     // addressOptionTests // {
    testLockedPackagesDefault = {
      expr = bitcoin.nix-bitcoin.useVersionLockedPkgs;
      expected = true;
    };
    # With `useVersionLockedPkgs = false`, the Python packages of the clightning
    # plugins keep the operator's `python3` package overrides.
    testPythonPackageOverridesKept = {
      expr = let
        operatorPkgs = pkgs.extend (_: super: {
          python3 = super.python3.override {
            packageOverrides = _: _: { nbTestOverride = true; };
          };
        });
      in (import ../pkgs { pkgs = operatorPkgs; }).nbPython3Packages.nbTestOverride or false;
      expected = true;
    };
    testConfigVersionAssertion = {
      # Exercise both release states even after version.nix advances.
      expr = map (release: map (version: !(passesVersionCheckAt version {
        nix-bitcoin.versioning.releasedVersion = release;
      })) [ "0.1.6" "0.2.0" "0.2.1" null ]) [ "0.1.6" "0.2.0" ];
      expected = [ [ false true true false ] [ true false true false ] ];
    };
    testFutureConfigVersionMessage = {
      expr = let
        messages = versioningErrors (evaluate {
          nix-bitcoin = {
            configVersion = "0.2.0";
            versioning.releasedVersion = "0.1.6";
          };
        });
      in map (phrase: lib.any (lib.hasInfix phrase) messages) [
        ''nix-bitcoin.configVersion = "0.2.0" is newer than the latest finalized release (0.1.6).''
        ''Set nix-bitcoin.configVersion = "0.1.6" until the release is finalized.''
      ];
      expected = [ true true ];
    };
    testUnreleasedMigrationWarnings = {
      expr = map (release: map (version: let
        inherit (evaluate {
          nix-bitcoin = {
            configVersion = version;
            versioning.releasedVersion = release;
          };
        }) warnings;
      in lib.all (phrase: lib.any (lib.hasInfix phrase) warnings) [
        "bitcoinix now uses only unstable nixpkgs"
        "checkReversePath from true"
        (if changes020Released then "See docs/upgrading/0.2.0.md." else "See docs/upgrading/0.2.0/.")
      ]) [ "0.1.6" "0.2.0" null ]) [ "0.1.6" "0.2.0" ];
      expected = [ [ true true false ] [ false false false ] ];
    };
    testReleasedMigrationError = {
      expr = map (release: let
        messages = versioningErrors (evaluate {
          nix-bitcoin = {
            configVersion = "0.1.5";
            versioning.releasedVersion = release;
            setupSecrets = true;
            secretsSetupMethod = lib.mkForce "setup-secrets";
          };
        });
      in {
        released = lib.any (message:
          lib.hasInfix "setup-secrets now fails" message && lib.hasInfix "See docs/upgrading/0.1.6.md." message
        ) messages;
        upcoming = lib.any (lib.hasInfix "bitcoinix now uses only unstable nixpkgs") messages;
        target = lib.any (lib.hasInfix ''set nix-bitcoin.configVersion = "${release}";'') messages;
      }) [ "0.1.6" "0.2.0" ];
      expected = [
        { released = true; upcoming = false; target = true; }
        { released = true; upcoming = true; target = true; }
      ];
    };
    testUnstableDefaultNotices = {
      expr = {
        reversePath = hasNotice "checkReversePath from true" {};
        strict = hasNotice "checkReversePath from true" {
          networking.firewall.checkReversePath = true;
        };
        noFirewall = hasNotice "checkReversePath from true" {
          networking.firewall.enable = false;
        };
        fuse = hasNotice "disables programs.fuse.enable" {};
        explicitFuse = hasNotice "disables programs.fuse.enable" {
          programs.fuse.enable = true;
        };
        replication = hasNotice "disables programs.fuse.enable" {
          services.clightning = {
            enable = true;
            replication = {
              enable = true;
              encrypt = true;
              local.directory = "/var/backup/clightning";
            };
          };
        };
      };
      expected = {
        reversePath = true; strict = false; noFirewall = false;
        fuse = true; explicitFuse = false; replication = false;
      };
    };
    testI2pSAM = {
      expr = let
        cfg = evaluate { services.bitcoind = { enable = true; i2p = true; }; };
      in cfg.services.i2pd.settings.sam;
      expected = { enabled = true; address = "127.0.0.1"; port = 7656; };
    };
    testI2pExposureDefaults = {
      expr = let
        cfg = evaluate { services.bitcoind = { enable = true; i2p = true; }; };
      in with cfg.services.i2pd.settings; [
        http.enabled httpproxy.enabled socksproxy.enabled ntcp2.published ssu2.published
      ];
      expected = [ false false false false false ];
    };
    testI2pExposureOverrides = {
      expr = let
        cfg = evaluate {
          services.bitcoind = { enable = true; i2p = true; };
          services.i2pd.settings = {
            http.enabled = true;
            httpproxy.enabled = true;
            socksproxy.enabled = true;
            ntcp2.published = true;
            ssu2.published = true;
          };
        };
      in with cfg.services.i2pd.settings; [
        http.enabled httpproxy.enabled socksproxy.enabled ntcp2.published ssu2.published
      ];
      expected = [ true true true true true ];
    };
    testI2pSAMNetns = {
      expr = let
        cfg = evaluate {
          services.bitcoind = { enable = true; i2p = true; };
          nix-bitcoin.netns-isolation.enable = true;
        };
      in {
        inherit (cfg.services.i2pd.settings.sam) enabled address port;
        inherit (cfg.services.i2pd) checkConfig;
        firewall = builtins.elem cfg.services.i2pd.settings.sam.port
          cfg.networking.firewall.interfaces.nb-br.allowedTCPPorts;
      };
      expected = { enabled = true; address = "169.254.1.10"; port = 7656; firewall = true; checkConfig = false; };
    };
    # bitcoind never uses Tor's control port. The command line wins over every
    # section of bitcoin.conf, so `extraConfig` can't enable it.
    testBitcoindListenOnion = {
      expr = lib.hasSuffix " -listenonion=0" (evaluate {
        services.bitcoind = {
          enable = true;
          listen = true;
          extraConfig = "listenonion=1\n[main]\nlistenonion=1";
        };
      }).systemd.services.bitcoind.serviceConfig.ExecStart;
      expected = true;
    };
    # `extraConfig` can end in a section that bitcoind ignores on the selected
    # network. The lines that preStart adds after bitcoin.conf, like the
    # `externalip` of the public onion service, start the section of this network.
    testBitcoindPreStartSection = let
      appended = network: lib.unique (lib.remove null (map (line: let
          text = lib.trim line;
          section = builtins.match "echo '\\[(.*)]'" text;
        in
          if builtins.match "cat /nix/store/.*-bitcoin.conf" text != null then "bitcoin.conf"
          else if section != null then "[${lib.head section}]"
          else if lib.hasPrefix ''echo "rpcauth='' text then "rpcauth"
          else if lib.hasPrefix ''echo "externalip='' text then "externalip"
          else null
        ) (lib.splitString "\n" (evaluate {
          services.bitcoind = { enable = true; listen = true; inherit network; extraConfig = "[test]"; };
          nix-bitcoin.onionServices.bitcoind.public = true;
        }).systemd.services.bitcoind.preStart)));
    in {
      expr = map appended [ "mainnet" "regtest" ];
      expected = [
        [ "bitcoin.conf" "[main]" "rpcauth" "externalip" ]
        [ "bitcoin.conf" "[regtest]" "rpcauth" "externalip" ]
      ];
    };
    # Before 0.2.2, a listening bitcoind used a reachable Tor control port, and
    # `listenonion` let it start without an onion proxy
    testVersioningBitcoindListenOnion = let
      bitcoind = settings: { services.bitcoind = { enable = true; } // settings; };
      listening = bitcoind { listen = true; };
      listeningWith = extraConfig: bitcoind { listen = true; inherit extraConfig; };
      regtestWith = extraConfig: bitcoind { listen = true; network = "regtest"; inherit extraConfig; };
      controlPort = port: { services.tor = { enable = true; settings.ControlPort = port; }; };
      cases = [
        [ (bitcoind {}) false ]
        [ listening false ]
        # Tor's control port
        [ { imports = [ listening (controlPort 9051) ]; } true ]
        [ { imports = [ listening (controlPort [ { addr = "127.0.0.1"; port = 9051; } ]) ]; } true ]
        [ { imports = [ listening ]; services.tor = { enable = true; controlSocket.enable = true; }; } false ]
        [ { imports = [ listening (controlPort 0) ]; } false ]
        [ { imports = [ listening (controlPort [ 0 ]) ]; } false ]
        [ { imports = [ listening (controlPort "auto") ]; } false ]
        [ { imports = [ listening (controlPort 9052) ]; } false ]
        [ { imports = [ listening (controlPort [ { port = 9051; } ]) ]; } true ]
        [ { imports = [ listening (controlPort [ { addr = "0.0.0.0"; port = 9051; } ]) ]; } true ]
        [ { imports = [ listening (controlPort [ { addr = "10.0.0.1"; port = 9051; } ]) ]; } false ]
        [ { imports = [ (bitcoind {}) (controlPort 9051) ]; } false ]
        [ { imports = [ listening (controlPort 9051) ]; nix-bitcoin.netns-isolation.enable = true; } false ]
        [ (bitcoind { listenWhitelisted = true; extraConfig = "torcontrol=127.0.0.1:9051"; }) true ]
        [ (listeningWith "torpassword=secret") true ]
        [ (listeningWith "# torcontrol=127.0.0.1:9051") false ]
        [ (bitcoind { extraConfig = "torcontrol=127.0.0.1:9051"; }) false ]
        # `listenonion`
        [ (listeningWith "main.listenonion=1") true ]
        [ (listeningWith "[main]\nlistenonion=1") true ]
        [ (listeningWith "listenonion=0") false ]
        [ (listeningWith "listenonion=") true ]
        [ (listeningWith "listenonion=0\ntorcontrol=127.0.0.1:9051") false ]
        [ (listeningWith "nolistenonion=1\nonlynet=onion") false ]
        [ (listeningWith "[test]\nlistenonion=1") false ]
        [ (regtestWith "listenonion=1") true ]
        [ (regtestWith "[main]\nlistenonion=1") false ]
        # `listen` in `extraConfig` beats the generated `listen=0` on mainnet
        [ (bitcoind { extraConfig = "[main]\nlisten=1\nonlynet=onion"; }) true ]
        [ (bitcoind { extraConfig = "listen=1\nonlynet=onion"; }) false ]
        # `onlynet=onion` without an onion proxy
        [ (listeningWith "onlynet=onion") true ]
        [ (listeningWith "onlynet=ONION") true ]
        [ (listeningWith "onlynet=ipv4") false ]
        [ (bitcoind { listen = true; extraConfig = "onlynet=onion"; proxy = "127.0.0.1:9050"; }) false ]
        [ { imports = [ (bitcoind { listen = true; extraConfig = "onlynet=onion"; tor.proxy = true; }) ];
            services.tor = { enable = true; client.enable = true; }; } false ]
        [ (listeningWith "onlynet=onion\nonion=127.0.0.1:9050") false ]
        [ (listeningWith "onlynet=onion\nproxy=127.0.0.1:9050=onion") false ]
        [ (listeningWith "onlynet=onion\nproxy=127.0.0.1:9050=ipv4") true ]
        [ (listeningWith "onlynet=onion\nonion=0") false ]
        [ (listeningWith "onlynet=onion\nproxy=127.0.0.1:9050\nnoonion=1") false ]
        [ (listeningWith "onlynet=onion\nproxy=127.0.0.1:9050\nnoproxy=1") true ]
        # A negation in the network section drops the generated proxy in the default section
        [ (bitcoind { listen = true; proxy = "127.0.0.1:9050"; extraConfig = "onlynet=onion\n[main]\nnoproxy=1"; }) true ]
        [ (listeningWith "[main]\nonlynet=onion") true ]
        [ (regtestWith "onlynet=onion\n[main]\nonion=127.0.0.1:9150") true ]
        [ (regtestWith "onlynet=onion\n[regtest]\nonion=127.0.0.1:9150") false ]
        [ (regtestWith "[main]\nonlynet=onion") false ]
        [ (listeningWith "[test]\nonlynet=onion") false ]
        # `privatebroadcast` without Tor or I2P
        [ (listeningWith "privatebroadcast=1") true ]
        [ (listeningWith "privatebroadcast=0") false ]
        [ (listeningWith "privatebroadcast=1\nonion=127.0.0.1:9050") false ]
        [ (listeningWith "privatebroadcast=1\nproxy=127.0.0.1:9050\nonion=0") true ]
        [ (bitcoind { listen = true; extraConfig = "privatebroadcast=1"; i2p = true; }) false ]
        [ (bitcoind { listen = true; extraConfig = "privatebroadcast=1\nonlynet=onion"; i2p = true; }) true ]
        [ (listeningWith "privatebroadcast=1\nonlynet=ipv4") false ]
        [ (regtestWith "privatebroadcast=1\n[main]\nproxy=127.0.0.1:9050") true ]
        [ { imports = [ ../modules/presets/secure-node.nix listening ]; } false ]
        # The bitcoind-remote.nix preset runs no local bitcoind
        [ { imports = [ ../modules/presets/secure-node.nix ../modules/presets/bitcoind-remote.nix (controlPort 9051) ]; } false ]
        [ { imports = [ ../modules/presets/bitcoind-remote.nix (listeningWith "onlynet=onion") ]; } false ]
        [ { imports = [ ../modules/presets/bitcoind-remote.nix (listeningWith include) ]; } false ]
        # Included files can change every setting, also `listen`
        [ (listeningWith include) true ]
        [ (bitcoind { extraConfig = include; }) true ]
        [ (bitcoind { network = "regtest"; extraConfig = include; }) true ]
        [ (listeningWith "listenonion=0\n${include}") true ]
        [ (listeningWith "# ${include}") false ]
        [ (listeningWith "${include}\nnoincludeconf=1") false ]
        [ (listeningWith "[test]\n${include}") false ]
        [ (regtestWith "[main]\n${include}") false ]
        [ (regtestWith "[regtest]\n${include}") true ]
        # Core reads the includes of both sections, each after its own last negation
        [ (listeningWith "${include}\n[main]\nnoincludeconf=1") true ]
        [ (listeningWith "[main]\n${include}\n[]\nnoincludeconf=1") true ]
      ];
      include = "includeconf=/etc/bitcoin/privacy.conf";
      hasIncludeNote = hasNotice "can't check the files that `includeconf`";
    in {
      expr = {
        notice = map (case: hasNotice "bitcoind now always runs with `-listenonion=0`" (lib.head case)) cases;
        includeNote = map hasIncludeNote [ (listeningWith include) (listeningWith "onlynet=onion") ];
      };
      expected = {
        notice = map lib.last cases;
        includeNote = [ true false ];
      };
    };
    testBitcoinDefaults = {
      expr = getBitcoinDefaults bitcoin;
      expected = {
        network = "mainnet";
        port = 8333;
        listen = false;
        rpc = { address = "127.0.0.1"; port = 8332; allowip = [ "127.0.0.1" ]; };
        rest = { enable = false; allowNonLocal = false; allowUncheckedConfig = false; };
      };
    };
    testRegtestDefaults = {
      expr = getBitcoinDefaults regtest;
      expected = tests.testBitcoinDefaults.expected // {
        network = "regtest";
        port = 18444;
        rpc = tests.testBitcoinDefaults.expected.rpc // { port = 18443; };
      };
    };
    testRegtestOnionPort = let
      check = { network ? "regtest", enable ? true, onion ? true, settings ? {} }: let
        config = evaluate {
          services.bitcoind = { inherit network enable; listen = true; } // settings;
          nix-bitcoin.onionServices.bitcoind.enable = onion;
          nix-bitcoin.configVersion = "0.1.6";
        };
        mappings = config.services.tor.relay.onionServices.bitcoind.map or [];
      in {
        ports = map (m: [ m.port m.target.port ]) mappings;
        notice = lib.any (lib.hasInfix "default regtest onion target port")
          config.nix-bitcoin.versioning.incompatibleChanges;
      };
    in {
      expr = map check [
        {} { settings.onionPort = 8334; } { settings.onionPort = 18445; }
        { onion = false; } { enable = false; } { network = "mainnet"; }
      ];
      expected = [
        { ports = [[ 18444 18445 ]]; notice = true; }
        { ports = [[ 18444 8334 ]]; notice = false; }
        { ports = [[ 18444 18445 ]]; notice = false; }
        { ports = []; notice = false; }
        { ports = []; notice = false; }
        { ports = [[ 8333 8334 ]]; notice = false; }
      ];
    };
    testNetworkRejectsUnsupportedValues = {
      expr = map (network: (builtins.tryEval
        (evaluate { services.bitcoind.network = network; }).services.bitcoind.network).success)
        [ "testnet" "testnet5" "" true ];
      expected = [ false false false false ];
    };
    testPublicTestNetworks = {
      expr = map (network: let
        config = evaluate {
          services.bitcoind = { inherit network; dataDir = "/srv/bitcoin"; };
          nix-bitcoin.onionServices.bitcoind.enable = true;
          services.btcpayserver = { enable = true; lightningBackend = "clightning"; };
          services.clightning.plugins = {
            clboss.enable = network == "signet";
            trustedcoin.enable = network == "signet";
          };
          services.mempool = { enable = true; electrumServer = "fulcrum"; };
          services.fulcrum.port = 50002;
          services.unbeholden-wallet.enable = true; # Also enables electrs
          services.backups.enable = true;
        };
        inherit (config.services) bitcoind;
        fileList = lib.splitString "\n" (builtins.readFile config.services.duplicity.includeFileList);
      in {
        errors = failedAssertions config;
        inherit (bitcoind) port onionPort networkDir;
        rpcPort = bitcoind.rpc.port;
        clnDir = config.services.clightning.networkDir;
        excludesBulkData = lib.all (net: lib.all (dir:
          lib.elem "- ${bitcoind.dataDir}/${net}/${dir}" fileList
        ) [ "blocks" "chainstate" "indexes" ]) publicTestNetworks;
      }) publicTestNetworks;
      expected = [
        { errors = []; port = 38333; rpcPort = 38332; onionPort = 38334;
          networkDir = "/srv/bitcoin/signet"; clnDir = "/var/lib/clightning/signet"; excludesBulkData = true; }
        { errors = []; port = 48333; rpcPort = 48332; onionPort = 48334;
          networkDir = "/srv/bitcoin/testnet4"; clnDir = "/var/lib/clightning/testnet4"; excludesBulkData = true; }
      ];
    };
    testLndRejectsPublicTestNetworks = {
      expr = map (network: failedAssertions (evaluate {
        services.bitcoind.network = network;
        # Also covers dependencies which enable LND implicitly.
        services.charge-lnd.enable = true;
      })) publicTestNetworks;
      expected = map (network: [
        "services.lnd cannot use ${network}: lndinit does not support wallet initialization on this network."
      ]) publicTestNetworks;
    };
    testTestnet4RejectsUnsupportedPlugins = {
      expr = map (plugin: failedAssertions (evaluate {
        services.bitcoind.network = "testnet4";
        services.clightning = { enable = true; plugins.${plugin}.enable = true; };
      })) [ "clboss" "trustedcoin" ];
      expected = [
        [ "services.clightning.plugins.clboss does not support testnet4." ]
        [ "services.clightning.plugins.trustedcoin does not support testnet4." ]
      ];
    };
    testLegacyRegtestOption = {
      expr = map (value: let
        config = evaluate {
          services.bitcoind.regtest = value;
          nix-bitcoin.configVersion = releasedVersion;
        };
      in {
        inherit (config.services.bitcoind) network;
        warned = lib.any (lib.hasInfix "services.bitcoind.regtest") config.warnings;
      }) [ true false ];
      expected = [
        { network = "regtest"; warned = true; }
        { network = "mainnet"; warned = true; }
      ];
    };
    testConflictingNetworkOptions = {
      expr = (builtins.tryEval (evaluate {
        services.bitcoind = { regtest = true; network = "mainnet"; };
      }).services.bitcoind.network).success;
      expected = false;
    };
    testRemovedNetworkNameHelper = {
      expr = (builtins.tryEval (evaluate ({ config, ... }: {
        services.electrs.dataDir = "/var/lib/electrs/${config.services.bitcoind.makeNetworkName "bitcoin" "regtest"}";
      })).services.electrs.dataDir).success;
      expected = false;
    };
    testNetworkMigration = {
      expr = map (module: !(hasNotice
        "services.bitcoind.regtest has been replaced" module)) [
        { services.bitcoind.regtest = true; }
        { services.bitcoind.regtest = false; }
        { services.bitcoind.network = "regtest"; }
        {}
      ];
      expected = [ false false true true ];
    };
    # Before 0.2.2, Unbeholden LNURL titled voucher payouts "Voucher claimed" in ntfy
    testVersioningLnurlVoucherNtfy = let
      lnurl = settings: { services.unbeholden-lnurl = { enable = true; inherit settings; }; };
      ntfy.notifications.ntfy = { url = "https://ntfy.sh"; topic = "test"; };
      withdraw.withdraw = [ { id = "tip"; domain = "example.com"; description = "Tip"; amount = 1000; } ];
    in {
      expr = map (hasNotice "titles the ntfy message for a voucher payout") [
        (lnurl (ntfy // withdraw))
        (lnurl ntfy)
        (lnurl withdraw)
      ];
      expected = [ true false false ];
    };
    # Before 0.2.2, a secret file of Unbeholden LNURL could be in the Nix store
    testVersioningLnurlSecretFilesInStore = let
      phrase = "Unbeholden LNURL now rejects";
      storeKey = "${builtins.storeDir}/00000000000000000000000000000000-lnurl-key";
      lnurl = settings: { services.unbeholden-lnurl = { enable = true; inherit settings; }; };
      hook = secret_file: {
        notifications.webhooks.hook = { url = "https://example.com/hook";
          events = [ "payment.received" ]; inherit secret_file; };
      };
      flat = builtins.replaceStrings [ "\n" ] [ " " ];
      # Whether a message has `first`, and `second` after it
      inOrder = first: second: lib.any (message: let
        parts = lib.splitString first (flat message);
      in lib.length parts > 1 && lib.hasInfix second (lib.concatStrings (lib.tail parts)));
      # A user of 0.2.1 gets the module's assertion together with the notice,
      # once 0.2.2 is released. Before, the notice is a warning, which NixOS
      # doesn't show while an assertion fails. Both advise a new secret first.
      shown = release: let
        config = evaluate {
          imports = [ (lnurl { verify_key_file = storeKey; }) ];
          nix-bitcoin = { configVersion = "0.2.1"; versioning.releasedVersion = release; };
        };
        failed = failedAssertions config;
      in {
        assertion = inOrder "set verify_key_file to the path" "Unless you trust them all, make a new secret." failed
          && inOrder "make a new secret." "Otherwise put the same secret in that file." failed;
        notice = inOrder phrase "Unless you trust every local user, make new secrets." failed
          && inOrder "make new secrets." "install -o" failed;
        warning = lib.any (lib.hasInfix phrase) config.warnings;
      };
    in {
      expr = {
        verify = hasNotice phrase (lnurl { verify_key_file = storeKey; });
        withdraw = hasNotice phrase (lnurl { withdraw_secret_file = "${pkgs.writeText "lnurl-key" "x"}"; });
        nostr = hasNotice phrase (lnurl { nostr.private_key_file = "/${builtins.storeDir}/./lnurl-key"; });
        # Relative to the data dir, /var/lib/unbeholden-lnurl
        relative = hasNotice phrase (lnurl { withdraw_secret_file = "../../..${storeKey}"; });
        runtime = hasNotice phrase (lnurl { verify_key_file = "/run/keys/lnurl-verify"; });
        # /var/run/.. is /, since /var/run links to /run
        varRun = hasNotice phrase (lnurl { verify_key_file = "/var/run/..${storeKey}"; });
        relativeRuntime = hasNotice phrase (lnurl { verify_key_file = "keys/lnurl-verify"; });
        # A store path as a string passed the check for these before
        token = hasNotice "to payments.clients.shop.token_file."
          (lnurl { payments.clients.shop.token_file = storeKey; });
        webhook = hasNotice "to notifications.webhooks.hook.secret_file."
          (lnurl (hook "../../..${storeKey}"));
        runtimeWebhook = hasNotice phrase (lnurl (hook "/run/keys/hook"));
        # The module rejects a path value or a derivation as well
        tokenPath = hasNotice "to payments.clients.shop.token_file."
          (lnurl { payments.clients.shop.token_file = ./configuration.nix; });
        webhookDerivation = hasNotice "to notifications.webhooks.hook.secret_file."
          (lnurl (hook (pkgs.writeText "hook-secret" "x")));
        # In the store only from the data dir
        dataDir = hasNotice phrase {
          imports = [ (lnurl { verify_key_file = "store/00000000000000000000000000000000-lnurl-key"; }) ];
          services.unbeholden-lnurl.dataDir = "/nix";
        };
        # The copy must be readable only by the service user
        install = hasNotice "install -o lnurl -g lnurl -m 400 <secret> <file>" {
          imports = [ (lnurl { verify_key_file = storeKey; }) ];
          services.unbeholden-lnurl.user = "lnurl";
        };
        default = hasNotice phrase (lnurl {});
        disabled = hasNotice phrase { services.unbeholden-lnurl.settings.verify_key_file = storeKey; };
        acknowledged = hasNoticeAt "0.2.2" phrase {
          imports = [ (lnurl { verify_key_file = storeKey; }) ];
          nix-bitcoin.versioning.releasedVersion = "0.2.2";
        };
        unreleased = shown "0.2.1";
        released = shown "0.2.2";
      };
      expected = {
        verify = true; withdraw = true; nostr = true; relative = true; runtime = false;
        varRun = true;
        relativeRuntime = false; token = true; webhook = true; runtimeWebhook = false;
        tokenPath = true; webhookDerivation = true; dataDir = true;
        install = true; default = false; disabled = false; acknowledged = false;
        unreleased = { assertion = true; notice = false; warning = true; };
        released = { assertion = true; notice = true; warning = false; };
      };
    };
    # 0.2.1 declared the default file of each key, also while its setting named
    # another file. A setting that leads there through a link then breaks.
    testVersioningLnurlCustomKeyFiles = let
      phrase = "only while the key's setting names that file";
      setup = { setupSecrets = true; secretsSetupMethod = lib.mkForce "setup-secrets"; };
      lnurl = settings: {
        services.unbeholden-lnurl = { enable = true; inherit settings; };
        nix-bitcoin = setup;
      };
      custom = { verify_key_file = "/run/lnurl-verify"; };
      storeKey = "${builtins.storeDir}/00000000000000000000000000000000-lnurl-key";
      # A deployable config, with a Lightning Address
      deployable = nix-bitcoin: settings: lnurlConfig "lnd" {
        services.unbeholden-lnurl = { inherit settings; };
        nix-bitcoin = nix-bitcoin // { secretsSetupMethod = lib.mkForce "setup-secrets"; };
      };
      # A switch restarts setup-secrets when the text of its unit changes
      rerun = nix-bitcoin: let
        configs = map (deployable nix-bitcoin) [ {} custom ];
        unit = config: config.systemd.units."setup-secrets.service".text;
      in {
        changed = unit (lib.head configs) != unit (lib.last configs);
        assertions = map failedAssertions configs;
      };
      # The text of this notice, on one line
      notice = module: builtins.replaceStrings [ "\n" ] [ " " ] (lib.findFirst (lib.hasInfix phrase) ""
        (evaluate { imports = [ module ]; nix-bitcoin.configVersion = "0.1.5"; })
          .nix-bitcoin.versioning.incompatibleChanges);
      # Whether `text` has `first`, and `second` after it
      before = first: second: text: let parts = lib.splitString first text;
        in lib.length parts > 1 && lib.hasInfix second (lib.concatStrings (lib.tail parts));
    in {
      expr = {
        verify = hasNotice phrase (lnurl custom);
        withdraw = hasNotice phrase (lnurl { withdraw_secret_file = "/run/lnurl-withdraw"; });
        nostr = hasNotice phrase (lnurl { nostr.private_key_file = "/run/lnurl-nostr"; });
        # Relative to the data dir, /var/lib/unbeholden-lnurl
        relative = hasNotice phrase (lnurl { verify_key_file = "keys/lnurl-verify"; });
        # Only the settings with another file, not the default withdraw_secret_file
        names = hasNotice "This applies to nostr.private_key_file, verify_key_file. "
          (lnurl (custom // { nostr.private_key_file = "/run/lnurl-nostr"; }));
        nixops = hasNotice phrase {
          services.unbeholden-lnurl = { enable = true; settings = custom; };
          nix-bitcoin.secretsSetupMethod = lib.mkForce "nixops";
        };
        default = hasNotice phrase (lnurl {});
        dot = hasNotice phrase
          (lnurl { verify_key_file = "/etc/nix-bitcoin-secrets/./unbeholden-lnurl-verify"; });
        parent = hasNotice phrase
          (lnurl { verify_key_file = "/etc/../etc/nix-bitcoin-secrets/unbeholden-lnurl-verify"; });
        # With an inline secret, there's no withdraw file
        inlineWithdraw = hasNotice phrase
          (lnurl { withdraw_secret = "0123456789abcdef0123456789abcdef"; });
        # Only the notice for files in the store applies
        store = {
          custom = hasNotice phrase (lnurl { verify_key_file = storeKey; });
          inStore = hasNotice "Unbeholden LNURL now rejects" (lnurl { verify_key_file = storeKey; });
        };
        manual = hasNotice phrase { services.unbeholden-lnurl = { enable = true; settings = custom; }; };
        disabled = hasNotice phrase {
          services.unbeholden-lnurl.settings = custom;
          nix-bitcoin = setup;
        };
        acknowledged = hasNoticeAt "0.2.2" phrase {
          imports = [ (lnurl custom) ];
          nix-bitcoin.versioning.releasedVersion = "0.2.2";
        };
        # Removing the only Nostr setting would turn off Nostr
        nostrAdvice = map (settings: lib.hasInfix "keep `nostr = {}`" (notice (lnurl settings)))
          [ { nostr.private_key_file = "/run/lnurl-nostr"; } custom ];
        # The advised config declares the Nostr key and gets no notice
        nostrKept = let module = lnurl { nostr = {}; }; in {
          declared = (evaluate module).nix-bitcoin.secrets ? unbeholden-lnurl-nostr;
          notice = hasNotice phrase module;
        };
        # Only a path to the key's own default file needs the recovery
        recovery = let text = notice (lnurl custom); in
          before "default file of its own key" "If you already deployed" text
          && before "If you already deployed" "default file of another key" text;
        # A path to the default file of another key needs a copy
        otherKey = lib.hasInfix "install -o lnurl -g lnurl -m 400 <default file> <file>"
          (notice { imports = [ (lnurl custom) ]; services.unbeholden-lnurl.user = "lnurl"; });
        # Each key reads the default file of the other
        swap = lib.hasInfix "This applies to verify_key_file, withdraw_secret_file. " (notice (lnurl {
          verify_key_file = "/etc/nix-bitcoin-secrets/unbeholden-lnurl-withdraw";
          withdraw_secret_file = "/etc/nix-bitcoin-secrets/unbeholden-lnurl-verify";
        }));
        # Removing the setting after a deployment reruns setup-secrets
        rerun = map rerun [ { generateSecrets = true; } { setupSecrets = true; } ];
      };
      expected = {
        verify = true; withdraw = true; nostr = true; relative = true; names = true;
        nixops = true; default = false; dot = false; parent = false; inlineWithdraw = false;
        store = { custom = false; inStore = true; }; manual = false; disabled = false;
        acknowledged = false;
        rerun = let deployed = { changed = true; assertions = [ [] [] ]; }; in [ deployed deployed ];
        nostrAdvice = [ true false ]; nostrKept = { declared = true; notice = false; };
        recovery = true; otherKey = true; swap = true;
      };
    };
    # Before 0.2.3, an inline voucher secret and an ntfy token could be in the Nix store
    testVersioningLnurlInlineSecrets = let
      phrase = "Unbeholden LNURL now rejects an inline voucher secret";
      notice = hasNoticeAt "0.2.2";
      lnurl = settings: { services.unbeholden-lnurl = { enable = true; inherit settings; }; };
      inline.withdraw_secret = "0123456789abcdef0123456789abcdef";
      ntfy = token: { notifications.ntfy = { url = "https://ntfy.sh"; topic = "test"; } // token; };
      token = ntfy { token = "tk_0123456789abcdef0123456789abc"; };
      storeKey = "${builtins.storeDir}/00000000000000000000000000000000-secret";
    in {
      expr = {
        withdraw = notice phrase (lnurl inline);
        token = notice phrase (lnurl token);
        tokenPath = notice phrase (lnurl (ntfy { token_file = ./configuration.nix; }));
        tokenStore = notice phrase (lnurl (ntfy { token_file = storeKey; }));
        runtimeToken = notice phrase (lnurl (ntfy { token_file = "/run/keys/ntfy"; }));
        noToken = notice phrase (lnurl (ntfy {}));
        # The service treats an empty value as unset, and the module drops null, so
        # no secret is in the store
        unset = map (settings: notice phrase (lnurl settings)) [
          (ntfy { token = ""; }) (ntfy { token = null; }) (ntfy { token_file = null; })
          { withdraw_secret = null; } { withdraw_secret = ""; }
        ];
        neither = notice phrase (lnurl {});
        disabled = notice phrase { services.unbeholden-lnurl.settings = inline // token; };
        # 0.2.2 already rejects this, and only its notice applies
        storedPaymentsToken = notice phrase (lnurl { payments.clients.shop.token_file = storeKey; });
        # The notice names the settings that apply, and gives advice only for them
        names = notice "This applies to withdraw_secret, notifications.ntfy.token."
          (lnurl (inline // token));
        storeName = notice "This applies to notifications.ntfy.token_file."
          (lnurl (ntfy { token_file = storeKey; }));
        withdrawOnly = map (text: notice text (lnurl inline))
          [ "Remove `withdraw_secret`." "make a new token at the ntfy server" ];
        tokenOnly = map (text: notice text (lnurl token))
          [ "Remove `withdraw_secret`." "make a new token at the ntfy server" ];
        # The copy must be readable only by the service user
        install = notice "install -o lnurl -g lnurl -m 400 <secret> <file>" {
          imports = [ (lnurl token) ];
          services.unbeholden-lnurl.user = "lnurl";
        };
        acknowledged = hasNoticeAt "0.2.3" phrase {
          imports = [ (lnurl (inline // token)) ];
          nix-bitcoin.versioning.releasedVersion = "0.2.3";
        };
      };
      expected = {
        withdraw = true; token = true; tokenPath = true; tokenStore = true;
        runtimeToken = false; noToken = false; unset = [ false false false false false ];
        neither = false; disabled = false;
        storedPaymentsToken = false; names = true; storeName = true;
        withdrawOnly = [ true false ]; tokenOnly = [ false true ];
        install = true; acknowledged = false;
      };
    };
    # Before 0.2.3, credentials in the ntfy URL could be in the Nix store
    testVersioningLnurlNtfyUrlCredentials = let
      phrase = "Unbeholden LNURL now rejects credentials in `notifications.ntfy.url`.";
      notice = hasNoticeAt "0.2.2" phrase;
      ntfy = url: { notifications.ntfy = { inherit url; topic = "test"; }; };
      lnurl = url: { services.unbeholden-lnurl = { enable = true; settings = ntfy url; }; };
      password = "https://user:password@ntfy.example.com";
    in {
      expr = {
        password = notice (lnurl password);
        user = notice (lnurl "https://user@ntfy.example.com");
        # As for Go's url.Parse, an `@` after the host isn't userinfo
        path = notice (lnurl "https://ntfy.example.com/user@example.com");
        urlQuery = notice (lnurl "https://ntfy.example.com/test?auth=dGVzdA&x=");
        topicQuery = notice {
          services.unbeholden-lnurl = {
            enable = true;
            settings.notifications.ntfy = { url = "https://ntfy.example.com"; topic = "test?auth=dGVzdA"; };
          };
        };
        fragment = notice (lnurl "https://ntfy.example.com#user@example.com");
        notString = notice (lnurl 1);
        noUrl = notice {
          services.unbeholden-lnurl = { enable = true; settings.notifications.ntfy.topic = "test"; };
        };
        plain = notice (lnurl "https://ntfy.example.com");
        noNtfy = notice { services.unbeholden-lnurl.enable = true; };
        disabled = notice { services.unbeholden-lnurl.settings = ntfy password; };
        # The token file must be readable only by the service user
        install = hasNoticeAt "0.2.2" "install -o lnurl -g lnurl -m 400 <token> <file>" {
          imports = [ (lnurl password) ];
          services.unbeholden-lnurl.user = "lnurl";
        };
        acknowledged = hasNoticeAt "0.2.3" phrase {
          imports = [ (lnurl password) ];
          nix-bitcoin.versioning.releasedVersion = "0.2.3";
        };
      };
      expected = {
        password = true; user = true; urlQuery = true; topicQuery = true; path = false; plain = false;
        fragment = false; notString = false; noUrl = false;
        noNtfy = false; disabled = false; install = true; acknowledged = false;
      };
    };
    # Before 0.2.2, BTCPay Server used `services.tor.client.socksListenAddress`
    # without the Tor client
    testVersioningBtcpaySocksEndpoint = let
      phrase = "BTCPay Server's `socksendpoint` is now the closed port";
      btcpay = { services.btcpayserver.enable = true; };
      # Pin the release, so these cases hold after version.nix advances
      notices = release: version: let
        cfg = evaluate {
          imports = [ btcpay ];
          nix-bitcoin = { configVersion = version; versioning.releasedVersion = release; };
        };
      in {
        warning = lib.any (lib.hasInfix phrase) cfg.warnings;
        error = lib.any (lib.hasInfix phrase) (versioningErrors cfg);
      };
    in {
      expr = {
        conditions = map (hasNoticeAt "0.2.1" phrase) [
          btcpay
          { imports = [ btcpay ]; services.tor.client.socksListenAddress = { addr = "127.0.0.1"; port = 19150; }; }
          { imports = [ btcpay ]; nix-bitcoin.netns-isolation.enable = true; }
          { imports = [ btcpay ]; services.tor.enable = true; }
          { imports = [ btcpay ../modules/presets/enable-tor.nix ]; }
          { services.tor.client.socksListenAddress = { addr = "127.0.0.1"; port = 19150; }; }
        ];
        unreleased = notices "0.2.1" "0.2.1";
        released = notices "0.2.2" "0.2.1";
        acknowledged = notices "0.2.2" "0.2.2";
      };
      expected = {
        conditions = [ true true true true false false ];
        unreleased = { warning = true; error = false; };
        released = { warning = false; error = true; };
        acknowledged = { warning = false; error = false; };
      };
    };
    # Before 0.2.2, CLBOSS's torify used Tor's SOCKS port, whatever Core Lightning's proxy was
    testVersioningClbossTorifyProxy = let
      clboss = proxy: { services.clightning = { enable = true; tor.proxy = true; inherit proxy; plugins.clboss.enable = true; }; };
      tor = ../modules/presets/enable-tor.nix;
      # Tor disabled, with a SOCKS proxy outside `services.tor` on 0.0.0.0:9050
      wildcard = proxy: {
        imports = [ (clboss proxy) ];
        services.tor.client.socksListenAddress = { addr = "0.0.0.0"; port = 9050; unix = null; };
      };
    in {
      expr = map (hasNoticeAt "0.2.1" "CLBOSS's torify wrapper now connects through") [
        { imports = [ tor (clboss "127.0.0.2:9150") ]; }
        (clboss "127.0.0.2:9150")
        { imports = [ tor (clboss "127.0.0.1:9050") ]; }
        { imports = [ tor (clboss null) ]; }
        { imports = [ tor ]; services.clightning = { enable = true; tor.proxy = true; proxy = "127.0.0.2:9150"; }; }
        { imports = [ tor (clboss "127.0.0.2:9150") ]; services.clightning.tor.proxy = lib.mkForce false; }
        # The old wrapper connected to loopback in place of Tor's wildcard bind address
        (wildcard "127.0.0.2:9050")
        (wildcard "127.0.0.1:9050")
      ];
      expected = [ true true false false false false true false ];
    };
    # Before 0.2.2, lnd with `tor.proxy` and `tor-socks = null` used localhost:9050
    testVersioningLndTorSocksNull = let
      tor = ../modules/presets/enable-tor.nix;
    in {
      expr = map (hasNoticeAt "0.2.1" "`services.lnd.tor-socks = null;` used lnd's") [
        { services.lnd = { enable = true; tor.proxy = true; tor-socks = null; }; }
        { imports = [ tor ]; services.lnd = { enable = true; tor-socks = null; }; }
        { imports = [ tor ]; services.lnd.enable = true; }
        # Without the Tor client, the default of `tor-socks` throws
        { services.lnd = { enable = true; tor.proxy = true; }; }
        { services.lnd = { enable = true; tor-socks = null; }; }
      ];
      expected = [ true true false false false ];
    };
    # Before 0.2.2, services used Tor's SOCKS port also when Tor didn't listen there
    testVersioningTorProxyNeedsTheTorClient = let
      phrase = "These settings use Tor's SOCKS port";
      tor = ../modules/presets/enable-tor.nix;
      # A SOCKS proxy outside `services.tor` at Tor's SOCKS address
      external = { services.tor.client.socksListenAddress = { addr = "127.0.0.1"; port = 19150; unix = null; }; };
      # Tor binds its SOCKS port itself, with the forced SOCKSPort entries `ports`
      direct = ports: {
        imports = [ tor ];
        services.tor.client.socksListenAddress.unix = null;
        services.tor.settings.SOCKSPort = lib.mkForce ports;
      };
      bitcoind = { services.bitcoind = { enable = true; tor.proxy = true; }; };
      clboss = proxy: { services.clightning = {
        enable = true; tor.proxy = true; inherit proxy; always-use-proxy = false; plugins.clboss.enable = true;
      }; };
      trustedcoin = { services.clightning = { enable = true; plugins.trustedcoin = { enable = true; tor.proxy = true; }; }; };
      # The settings that the notice names, if it applies
      users = module: let
        system = base.extendModules { modules = [ module ]; };
        notice = import ../modules/versioning/0.2.2/tor-proxy-needs-the-tor-client.nix {
          inherit lib; inherit (system) config options;
        };
      in lib.optionals notice.condition notice.users;
      # Pin the release, so these cases hold after version.nix advances.
      # The services' warnings evaluate the proxy, so read versioning's own.
      notices = release: version: let
        module = {
          imports = [ bitcoind ];
          nix-bitcoin = { configVersion = version; versioning.releasedVersion = release; };
        };
        system = base.extendModules { modules = [ module ]; };
        versioning = (import ../modules/versioning.nix { inherit lib; inherit (system) config options; }).config;
      in {
        warning = lib.any (lib.hasInfix phrase) versioning.warnings;
        error = lib.any (lib.hasInfix phrase) (versioningErrors (evaluate module));
      };
    in {
      expr = {
        users = map users [
          { imports = [ external ]; services.orchard = { enable = true; tor.proxy = true; }; }
          # Orchard migrated as the upgrade notes describe
          { imports = [ external ];
            services.orchard.enable = true;
            systemd.services.orchard.environment.TOR_PROXY_SERVER = "socks5h://127.0.0.1:19150";
          }
          bitcoind
          { imports = [ bitcoind external ]; services.bitcoind.proxy = "127.0.0.1:19150"; }
          { imports = [ bitcoind ]; services.bitcoind.proxy = null; }
          { imports = [ bitcoind ]; nix-bitcoin.netns-isolation.enable = true; }
          { imports = [ bitcoind tor ]; }
          { services.clightning = { enable = true; tor.proxy = true; plugins.clboss.enable = true; }; }
          (clboss null)
          (clboss "127.0.0.1:19150")
          trustedcoin
          { imports = [ trustedcoin ]; services.clightning.proxy = "127.0.0.1:19150"; }
          { services.lnd = { enable = true; tor.proxy = true; }; }
          { services.lnd = { enable = true; tor.proxy = true; tor-socks = "127.0.0.1:19150"; }; }
          # Only the lnd-tor-socks-null.nix notice applies
          { services.lnd = { enable = true; tor.proxy = true; tor-socks = null; }; }
          { services.mempool = { enable = true; tor.proxy = true; }; }
          { services.mempool = { enable = true; settings.SOCKS5PROXY = { ENABLED = true; HOST = "127.0.0.1"; PORT = 19150; }; }; }
          { services.unbeholden-lnurl = { enable = true; tor.proxy = true; }; }
          { services.unbeholden-lnurl = { enable = true; tor.proxy = true; settings.outbound_proxy = "socks5://127.0.0.1:19150"; }; }
          # With the Tor client, Tor doesn't listen on its SOCKS address
          { imports = [ bitcoind (direct [ 19151 ]) ]; }
          # Without SOCKSPort entries, Tor listens on 127.0.0.1:9050
          { imports = [ bitcoind (direct []) ]; }
          { imports = [ bitcoind (direct []) ]; services.tor.client.socksListenAddress.port = 19150; }
          # A SOCKS address without a TCP port fails on its own, before and after 0.2.2
          { imports = [ bitcoind tor ]; services.tor.client.socksListenAddress = lib.mkForce { unix = "/run/tor/socks"; }; }
          # A SocksPort line from another key of `services.tor.settings`
          { imports = [ bitcoind (direct []) ]; services.tor.settings.SocksPort = "127.0.0.1:9150"; }
          { imports = [ bitcoind (direct []) ];
            services.tor.settings.SocksPort = "127.0.0.1:9150"; services.tor.client.socksListenAddress.port = 9150; }
          # BTCPay Server with the Tor client. Without it, btcpayserver-socks-endpoint.nix applies.
          { imports = [ (direct [ 19151 ]) ]; services.btcpayserver.enable = true;
            services.tor.client.socksListenAddress.port = 19150; }
          { imports = [ tor ]; services.btcpayserver.enable = true; }
          { services.btcpayserver.enable = true; }
          # Overrides of the settings that have no option of their own. To find
          # `mkForce`, the module system evaluates each definition to its top
          # level, which fails for the strings of Orchard and trustedcoin.
          { services.mempool = { enable = true; tor.proxy = true;
            settings.SOCKS5PROXY = lib.mkForce { ENABLED = true; USE_ONION = true; HOST = "127.0.0.1"; PORT = 19150; }; }; }
          { services.mempool = { enable = true; tor.proxy = true; settings.SOCKS5PROXY.HOST = lib.mkForce "127.0.0.1"; }; }
          { services.orchard = { enable = true; tor.proxy = true; };
            systemd.services.orchard.environment.TOR_PROXY_SERVER = lib.mkForce "socks5h://127.0.0.1:19150"; }
          { services.orchard = { enable = true; tor.proxy = true; };
            systemd.services.orchard.environment = lib.mkForce { TOR_PROXY_SERVER = "socks5h://127.0.0.1:19150"; }; }
          { imports = [ trustedcoin ];
            systemd.services.clightning.environment.HTTPS_PROXY = lib.mkForce "socks5://127.0.0.1:19150"; }
          # With the client's SocksPort line, an included file, a value that
          # bitcoinix can't read, or port 0, which Tor refuses next to it
          { imports = [ bitcoind (direct [ 9050 ]) ]; services.tor.settings."%include" = "/etc/tor/socks.conf"; }
          { imports = [ bitcoind (direct [ 9050 ]) ]; services.tor.settings.SocksPort = "localhost:9051"; }
          { imports = [ bitcoind (direct [ 9050 0 ]) ]; }
          { imports = [ bitcoind (direct [ 9050 ]) ]; services.tor.settings.SocksPort = "9051 GroupWritable"; }
          # A value for SocksPortLines, which Tor refuses
          { imports = [ bitcoind (direct [ 9050 ]) ]; services.tor.settings.SocksPortLines = "9150"; }
          # barkd, on its own so that no other service shows the notice
          { services.barkd = { enable = true; tor.proxy = true; }; }
          { imports = [ tor ]; services.barkd = { enable = true; tor.proxy = true; }; }
          { services.barkd.enable = true; }
        ];
        unreleased = notices "0.2.1" "0.2.1";
        released = notices "0.2.2" "0.2.1";
        acknowledged = notices "0.2.2" "0.2.2";
      };
      expected = {
        users = [
          [ "systemd.services.orchard.environment.TOR_PROXY_SERVER" ]
          []
          [ "services.bitcoind.proxy" ]
          []
          []
          [ "services.bitcoind.proxy" ]
          []
          [ "services.clightning.proxy" "services.clightning.plugins.clboss.torify" ]
          [ "services.clightning.plugins.clboss.torify" ]
          []
          [ "systemd.services.clightning.environment.HTTPS_PROXY" ]
          []
          [ "services.lnd.tor-socks" ]
          []
          []
          [ "services.mempool.settings.SOCKS5PROXY" ]
          []
          [ "services.unbeholden-lnurl.settings.outbound_proxy" ]
          []
          [ "services.bitcoind.proxy" ]
          []
          [ "services.bitcoind.proxy" ]
          []
          [ "services.bitcoind.proxy" ]
          []
          [ "services.bitcoind.proxy" "BTCPay Server's `socksendpoint`" ]
          []
          []
          []
          [ "services.mempool.settings.SOCKS5PROXY" ]
          [ "systemd.services.orchard.environment.TOR_PROXY_SERVER" ]
          []
          [ "systemd.services.clightning.environment.HTTPS_PROXY" ]
          [ "services.bitcoind.proxy" ]
          [ "services.bitcoind.proxy" ]
          [ "services.bitcoind.proxy" ]
          [ "services.bitcoind.proxy" ]
          [ "services.bitcoind.proxy" ]
          [ "barkd's `socks5_proxy` and `ALL_PROXY`" ]
          []
          []
        ];
        unreleased = { warning = true; error = false; };
        released = { warning = false; error = true; };
        acknowledged = { warning = false; error = false; };
      };
    };
    # Once 0.2.2 is released, upgrading operators see why Tor's SOCKS port
    # doesn't work, not an error from evaluating the services that use it.
    # Malformed explicit proxies are still reported as such.
    testVersioningTorProxyReleasedUpgrade = let
      released = module: let
        errors = versioningErrors (evaluate {
          imports = [ module ];
          nix-bitcoin = { configVersion = "0.2.1"; versioning.releasedVersion = "0.2.2"; };
        });
      in {
        tor = lib.any (lib.hasInfix "These settings use Tor's SOCKS port") errors;
        ip = lib.any (lib.hasInfix "Network option validation now rejects") errors;
      };
      # Every service that derives a setting from Tor's SOCKS port
      all = {
        services.bitcoind = { enable = true; tor.proxy = true; };
        services.clightning = {
          enable = true; tor.proxy = true; plugins.clboss.enable = true; plugins.trustedcoin.enable = true;
        };
        services.lnd = { enable = true; tor.proxy = true; port = 9736; };
        services.mempool = { enable = true; tor.proxy = true; };
        services.orchard = { enable = true; tor.proxy = true; };
        services.unbeholden-lnurl = { enable = true; tor.proxy = true; };
        services.barkd = { enable = true; tor.proxy = true; };
      };
    in {
      expr = map released [
        { services.clightning = { enable = true; tor.proxy = true; }; }
        all
        { imports = [ all ]; nix-bitcoin.netns-isolation.enable = true; }
        # With the Tor client, Tor doesn't listen on its SOCKS address
        { imports = [ ../modules/presets/enable-tor.nix ];
          services.clightning = { enable = true; tor.proxy = true; };
          services.tor.client.socksListenAddress = { addr = "127.0.0.1"; port = 19150; unix = null; };
          services.tor.settings.SOCKSPort = lib.mkForce [ 19151 ];
        }
        { imports = [ all ../modules/presets/enable-tor.nix ];
          services.tor.client.socksListenAddress = { addr = "127.0.0.1"; port = 19150; unix = null; };
          services.tor.settings.SOCKSPort = lib.mkForce [ 19151 ];
        }
        { services.clightning = { enable = true; tor.proxy = true; proxy = "localhost:9050"; }; }
        { services.unbeholden-lnurl = { enable = true; tor.proxy = true; settings.outbound_proxy = "socks5://localhost:9050"; }; }
        # BTCPay Server with the Tor client, while Tor doesn't listen on its SOCKS
        # address. bitcoind doesn't use Tor's SOCKS port here.
        { imports = [ ../modules/presets/enable-tor.nix ];
          services.btcpayserver.enable = true;
          services.bitcoind.tor.proxy = false;
          services.tor.client.socksListenAddress = { addr = "127.0.0.1"; port = 19150; unix = null; };
          services.tor.settings.SOCKSPort = lib.mkForce [ 19151 ];
        }
        # Mempool's SOCKS settings replaced as a whole don't use Tor's SOCKS port
        { services.mempool = { enable = true; tor.proxy = true;
          settings.SOCKS5PROXY = lib.mkForce { ENABLED = true; USE_ONION = true; HOST = "127.0.0.1"; PORT = 19150; }; }; }
        # Tor listens on its SOCKS address, but bitcoinix can't check an included
        # file, and Tor refuses port 0 next to it
        { imports = [ all ../modules/presets/enable-tor.nix ];
          services.tor.client.socksListenAddress.unix = null;
          services.tor.settings."%include" = "/etc/tor/socks.conf";
        }
        { imports = [ all ../modules/presets/enable-tor.nix ];
          services.tor.client.socksListenAddress.unix = null;
          services.tor.settings.SOCKSPort = [ 0 ];
        }
        # Tor refuses a value for SocksPortLines
        { imports = [ all ../modules/presets/enable-tor.nix ];
          services.tor.client.socksListenAddress.unix = null;
          services.tor.settings.SocksPortLines = "9150";
        }
        { services.barkd = { enable = true; tor.proxy = true; }; }
      ];
      expected = lib.replicate 5 { tor = true; ip = false; } ++ lib.replicate 2 { tor = false; ip = true; }
        ++ [ { tor = true; ip = false; } { tor = false; ip = false; } ] ++ lib.replicate 4 { tor = true; ip = false; };
    };
    # Before 0.2.1, group bitcoin could write the bitcoind data dir
    testVersioningBitcoindDataDir = {
      expr = map (hasNotice "bitcoind data dir (`services.bitcoind.dataDir`) is no longer") [
        { services.bitcoind.enable = true; }
        { services.clightning.enable = true; }
        { services.bitcoind.enable = false; }
      ];
      expected = [ true true false ];
    };
    # Before 0.2.1, the host forwarded traffic between all its interfaces with netns-isolation
    testVersioningNetnsForwarding = {
      expr = map (hasNotice "the host now forwards only the traffic of the") [
        netnsBitcoind
        { imports = [ netnsBitcoind ]; nix-bitcoin.netns-isolation.restrictForwarding = false; }
        { services.bitcoind.enable = true; }
      ];
      expected = [ true false false ];
    };
    # Before 0.2.1, a config could flush the nftables ruleset or replace a table
    # of iptables-nft. Its saved deletions still run once after the fix.
    testVersioningNetnsNftablesFlush = let
      hasFlushNotice = version: hasNoticeAt version "still runs the old deletions once";
    in {
      expr = {
        nftables = hasFlushNotice "0.2.0" netnsNftablesIptables;
        nftablesDisabled = hasFlushNotice "0.2.0" netnsBitcoind;
        iptablesLegacy = hasFlushNotice "0.2.0" netnsNftablesIptablesLegacy;
        iptablesOnFirewallPath = hasFlushNotice "0.2.0" {
          imports = [ netnsNftablesIptablesLegacy ];
          systemd.services.firewall.path = lib.mkBefore [ pkgs.iptables ];
        };
        noNetns = hasFlushNotice "0.2.0" {
          services.bitcoind.enable = true;
          networking.nftables.enable = true;
        };
        acknowledged = hasFlushNotice "0.2.1" {
          imports = [ netnsNftablesIptables ];
          nix-bitcoin.versioning.releasedVersion = "0.2.1";
        };
      };
      expected = {
        nftables = true;
        nftablesDisabled = true;
        iptablesLegacy = false;
        iptablesOnFirewallPath = true;
        noNetns = false;
        acknowledged = false;
      };
    };
    # systemd holds Tor's SOCKS port and a sandboxed relay passes connections to
    # Tor's Unix socket. Each case evaluates its config where it checks it, so
    # that the evaluation can be freed right after. The tests below cover the
    # copied settings, the network and the clients.
    testTorSocksProxy = {
      expr = {
        defaultStreams = torSocketStreams torEnforced;
        netnsStreams = torSocketStreams torEnforcedNetns;
        customStreams = torSocketStreams torCustomSocks;
        freeBind = (torSocketOf torEnforcedNetns).socketConfig.FreeBind;
        torUnix = torEnforced.services.tor.client.socksListenAddress.unix;
        torAddrPort = torEnforced.nix-bitcoin.torClientAddressWithPort;
        torNetnsAddrPort = torEnforcedNetns.nix-bitcoin.torClientAddressWithPort;
        # Without Tor's client nothing holds the TCP port, so clients get no endpoint
        relayWithoutClient = (builtins.tryEval (evaluate {
          services.tor = {
            enable = true;
            client.enable = false;
            client.socksListenAddress = { addr = "127.0.0.1"; port = 9050; unix = "/run/tor-socks/socks"; };
          };
        }).nix-bitcoin.torClientAddressWithPort).success;
        torBindPath = builtins.elem "/run/tor-socks" torEnforced.systemd.services.tor.serviceConfig.BindPaths;
        triggerLimit = (torSocketOf torEnforced).socketConfig.TriggerLimitIntervalSec;
        sandbox = with torEnforced.systemd.services.tor-socks-proxy.serviceConfig; [
          (lib.hasInfix "/systemd-socket-proxyd --connections-max=4096 /run/tor-socks/socks" ExecStart)
          LimitNOFILE RestrictAddressFamilies PrivateNetwork ReadOnlyPaths TemporaryFileSystem BindReadOnlyPaths
          InaccessiblePaths (lib.hasInfix "/mkdir -p -m 0700 \"${torEnforced.nix-bitcoin.secretsDir}\"" (toString ExecStartPre))
        ];
        # Secrets under /run, like sops-nix or agenix keep them
        runSecrets = with (withTor { nix-bitcoin.secretsDir = "/run/agenix"; }).systemd.services.tor-socks-proxy.serviceConfig;
          [ InaccessiblePaths ExecStartPre ];
        # systemd splits InaccessiblePaths at spaces and expands % specifiers
        spacedSecrets = with (withTor { nix-bitcoin.secretsDir = "/srv/bitcoin secrets%x"; }).systemd.services.tor-socks-proxy.serviceConfig; [
          InaccessiblePaths (lib.hasInfix "/mkdir -p -m 0700 \"/srv/bitcoin secrets%%x\"" (toString ExecStartPre))
        ];
        optOut = let cfg = withTor { services.tor.client.socksListenAddress.unix = null; }; in
          [ (builtins.attrNames (torSocketsOf cfg)) cfg.nix-bitcoin.torSocksUnits ];
        portsFail = map (port: failsWith "must be a fixed non-zero" (withTor { services.tor.client.socksListenAddress = { inherit port; }; }))
          [ "auto" 0 ];
        # Another socket, and the relay's as a path literal, which tor.nix would
        # copy to the store
        otherUnix = map (unix: let cfg = withTor { services.tor.client.socksListenAddress = { inherit unix; }; }; in
          [ (failsWith "unix` must be the string" cfg) (torSocketStreams cfg) ]) [ "/run/tor-other/socks" /run/tor-socks/socks ];
        defaultUnixFails = failsWith "unix` must be the string" torEnforced;
        relayLimits = with torEnforced.systemd.services.tor-socks-proxy; [ stopIfChanged startLimitIntervalSec ];
      };
      expected = {
        defaultStreams = [ "127.0.0.1:9050" ];
        netnsStreams = [ "169.254.7.10:9050" ];
        customStreams = [ "127.0.0.2:9150" ];
        freeBind = true;
        triggerLimit = 0;
        torUnix = "/run/tor-socks/socks";
        torAddrPort = "127.0.0.1:9050";
        torNetnsAddrPort = "169.254.7.10:9050";
        relayWithoutClient = false;
        torBindPath = true;
        # The read-only /run of `defaultHardening` would replace the proxy's
        # own. The masks fail closed. The proxy creates the secrets dir first.
        sandbox = [ true 32832 "AF_UNIX" true [ "/dev" ] "/run:ro,mode=0755" [ "/run/tor-socks" ]
          [ "/var/lib/tor" "\"${torEnforced.nix-bitcoin.secretsDir}\"" ] true ];
        # The proxy's own /run hides them, and a mask there would fail
        runSecrets = [ [ "/var/lib/tor" ] [] ];
        # Quoted and with % escaped, so that systemd reads the dir as one path
        spacedSecrets = [ [ "/var/lib/tor" "\"/srv/bitcoin secrets%%x\"" ] true ];
        optOut = [ [] [] ];
        portsFail = [ true true ];
        otherUnix = [ [ true [] ] [ true [] ] ];
        defaultUnixFails = false;
        relayLimits = [ false 0 ];
      };
    };
    # Like Tor's own listener, the socket gets tor.service's slice and network
    # filters, but not its bind restrictions. A switch replaces a socket unit
    # with a new name, but doesn't restart a changed one, which keeps its old
    # slice and filters. So the name changes with these settings.
    testTorSocksListeners = let
      nbLib = base.config.nix-bitcoin.lib;
      # The settings that the socket takes from tor.service, and one that it must not take
      listenerKeys = [ "Slice" "IPAddressAllow" "IPAddressDeny" "IPIngressFilterPath" "IPEgressFilterPath"
        "RestrictNetworkInterfaces" "BPFProgram" "NFTSet" "SocketBindDeny" ];
      socketFilters = cfg: let socket = (torSocketOf cfg).socketConfig; in
        map (key: socket.${key} or null) listenerKeys;
      withTorService = serviceConfig: withTor {
        services.bitcoind.enable = true;
        systemd.services.tor.serviceConfig = serviceConfig;
      };
      settings = unitSettings {
        # bitcoinix copies the settings line by line, so it refuses spellings
        # that systemd would read differently. A specifier would resolve to the
        # socket unit's name.
        unplain = [
          { BPFProgram = " ingress:/x"; } { BPFProgram = "\\ingress:/x"; } { BPFProgram = ":ingress:/x"; }
          { BPFProgram = [ "ingress:/x" false ]; } { BPFProgram = [ "ingress:/old" "" ]; }
          { Slice = "nb-tor.slice\\"; } { Slice = "net-%p.slice"; }
        ];
        plain = [ { BPFProgram = "ingress:/sys/fs/bpf/nb-in"; } ];
        # Each changes a setting of tor.service. The socket copies all but the
        # last. A path literal stays out of the store.
        renamed = [ {} { Slice = "nb-tor.slice"; } { IPAddressDeny = "10.0.0.0/8"; } { IPIngressFilterPath = /sys/fs/bpf/nb-in; } { Nice = 5; } ];
      };
      socketName = serviceConfig: nbLib.listenerHash "127.0.0.1:9050" (nbLib.listenerSettings serviceConfig);
    in {
      expr = {
        filters = let
          filtered = withTor {
            systemd.services.tor.serviceConfig = {
              Slice = "nb-custom.slice"; IPAddressAllow = "10.1.0.0/16"; IPAddressDeny = "any";
              IPIngressFilterPath = "/sys/fs/bpf/nb-in"; IPEgressFilterPath = "/sys/fs/bpf/nb-out";
              RestrictNetworkInterfaces = "lo"; SocketBindDeny = "any";
              BPFProgram = [ "ingress:/sys/fs/bpf/nb-prog" "bind4:/sys/fs/bpf/nb-bind" ];
              NFTSet = "cgroup:inet:nb:tor user:inet:nb:tor-user";
            };
            networking.nftables.enable = true;
          };
        # The socket waits for the nftables sets that it joins
        in map (cfg: [ (socketFilters cfg) (torSocketOf cfg).after ]) [ torEnforced filtered ];
        sliceSpecifierFails = failsWith "must not use" (withTor { systemd.services.tor.serviceConfig.Slice = "net-%p.slice"; });
        unplainFail = map (serviceConfig: !nbLib.listenerSettingsArePlain serviceConfig) settings.unplain;
        plainBpf = map (serviceConfig: [ (nbLib.listenerSettings serviceConfig).BPFProgram (nbLib.listenerSettingsArePlain serviceConfig) ])
          settings.plain;
        renamed = map (serviceConfig: socketName serviceConfig != socketName (lib.head settings.renamed)) (lib.tail settings.renamed);
        # The module names the socket so, and the clients bind to the new name
        renamedUnit = let
          from = withTorService {};
          to = withTorService { Slice = "nb-tor.slice"; };
        in [ (builtins.attrNames (torSocketsOf to) != builtins.attrNames (torSocketsOf from)) (torClientsOf to) ];
      };
      expected = {
        filters = [
          [ (lib.replicate 9 null) [] ]
          [ [ "nb-custom.slice" "10.1.0.0/16" "any" "/sys/fs/bpf/nb-in" "/sys/fs/bpf/nb-out" "lo"
              [ "ingress:/sys/fs/bpf/nb-prog" ] "cgroup:inet:nb:tor user:inet:nb:tor-user" null ]
            [ "nftables.service" ] ]
        ];
        sliceSpecifierFails = true;
        unplainFail = lib.replicate 7 true;
        plainBpf = [ [ [ "ingress:/sys/fs/bpf/nb-in" ] true ] ];
        renamed = [ true true true false ];
        renamedUnit = [ true [ "bitcoind" ] ];
      };
    };
    # Tor in a network namespace of its own must bind its port there itself,
    # because the socket would open the port in the host's network. bitcoinix
    # reads only a missing setting or one plain unset value of each network
    # setting, and refuses the rest. `spellings` checks how it reads them, the
    # other cases how the build fails or holds the port.
    testTorSocksNetwork = let
      nbLib = base.config.nix-bitcoin.lib;
      withTorService = serviceConfig: module: withTor {
        imports = [ module ];
        services.bitcoind.enable = true;
        systemd.services.tor.serviceConfig = serviceConfig;
      };
      holds = cfg: [
        (cfg.nix-bitcoin.torSocksUnits != []) cfg.services.tor.client.socksListenAddress.unix
        (cfg.systemd.services ? tor-socks-proxy) (torSocketStreams cfg) (failedAssertions cfg)
      ];
      unixOff = { services.tor.client.socksListenAddress.unix = null; };
      settings = unitSettings {
        ownNetns = [
          { NetworkNamespacePath = "/run/netns/tor"; }
          { PrivateNetwork = true; }
          { PrivateNetwork = "On"; }
          { PrivateNetwork = lib.mkIf true "y"; }
          # The last value counts
          { PrivateNetwork = [ "no" "1" ]; }
          # systemd strips whitespace and skips a value that it can't parse
          { PrivateNetwork = " yes "; }
          { PrivateNetwork = [ true "" ]; }
          { PrivateNetwork = [ "yes" "garbage" ]; }
          # A newline adds a unit line
          { PrivateNetwork = "no\nPrivateNetwork=yes"; }
          { PrivateNetwork = "0\nPrivateNetwork=1"; }
          { PrivateNetwork = "yes\n"; }
          # A line break also counts when a later value is false
          { PrivateNetwork = [ "no\rNetworkNamespacePath=/run/netns/tor" "no" ]; }
          { BindNetworkInterface = "wg0"; }
          { BindToDevice = "wg0"; }
          # bitcoinix reads only one plain value
          { PrivateNetwork = [ "yes" "no" ]; }
          { PrivateNetwork = " no "; }
          # A line continuation
          { PrivateNetwork = [ "yes" "\\" "no" ]; }
          { NetworkNamespacePath = [ "/run/netns/tor" "\\" "" ]; }
          { NetworkNamespacePath = "/run/netns/x\n\nx"; }
        ];
        hostNetns = [
          {}
          { PrivateNetwork = false; }
          { PrivateNetwork = "no"; }
          { PrivateNetwork = [ false ]; }
          { PrivateNetwork = lib.mkIf false true; }
          { NetworkNamespacePath = ""; }
          { PrivateNetwork = lib.mkMerge [ true (lib.mkForce false) ]; }
        ];
      };
    in {
      expr = {
        spellings = map (map nbLib.ownNetwork) [ settings.ownNetns settings.hostNetns ];
        # Each setting of tor.service fails the build
        ownNetnsFail = map (serviceConfig: failsWith "must not give tor.service" (withTorService serviceConfig {}))
          [ { NetworkNamespacePath = "/run/netns/tor"; } { PrivateNetwork = true; } { BindNetworkInterface = "wg0"; } ];
        # With `unix = null`, it builds without the socket and the relay
        ownNetnsOptOut = holds (withTorService { PrivateNetwork = true; } unixOff);
        hostNetns = holds (withTorService {} {});
        # The socket unit must stay in the host's network too
        socketNetnsFail = map (socketConfig: failsWith "must not give tor.service" (withTor ({ config, ... }: {
          systemd.sockets.${lib.removeSuffix ".socket" (lib.head config.nix-bitcoin.torSocksUnits)}
            = { inherit socketConfig; };
        }))) [ { PrivateNetwork = true; } { BindToDevice = "wg0"; } ];
        # BindNetworkInterface on the socket's slice or a parent slice fails,
        # and invalid Slice values on the service or socket are refused. A
        # one-element list counts as the name and `[]` as unset.
        sliceBindFail = [
          (failsWith "nb.slice" (withTorService { Slice = "nb-tor.slice"; } {
            systemd.slices.nb.sliceConfig.BindNetworkInterface = "eth0";
          }))
          (failsWith "nb.slice" (withTorService { Slice = [ "nb-tor.slice" ]; } {
            systemd.slices.nb.sliceConfig.BindNetworkInterface = "eth0";
          }))
          (failsWith "well-formed" (withTorService { Slice = []; } {}))
          (failsWith "nb.slice" (withTorService { Slice = "nb-tor.slice"; } (unixOff // {
            systemd.slices.nb.sliceConfig.BindNetworkInterface = "eth0";
          })))
          (failsWith "not a plain, well-formed slice name" (withTorService { Slice = "nb--tor.slice"; } {}))
          (failsWith "not a plain, well-formed slice name" (withTor ({ config, ... }: {
            systemd.sockets.${lib.removeSuffix ".socket" (lib.head config.nix-bitcoin.torSocksUnits)}
              = { socketConfig.Slice = "%p.slice"; };
          })))
        ];
        # A bind policy on the socket's slice or a parent slice fails. Tor's own
        # bind policy and `unix = null` pass. testWebProxyListeners checks how
        # bitcoinix reads these settings.
        bindPolicyFail = [
          (failsWith "bind policy on nb.slice." (withTorService { Slice = "nb-tor.slice"; } {
            systemd.slices.nb.sliceConfig.SocketBindDeny = "any";
          }))
          (failsWith "bind policy on nb-tor.slice." (withTorService { Slice = "nb-tor.slice"; } {
            systemd.slices.nb-tor.sliceConfig.BPFProgram = "bind6:/sys/fs/bpf/nb-bind";
          }))
          (failedAssertions (withTorService { Slice = "nb-tor.slice"; SocketBindDeny = "any"; } {}) == [])
          (failsWith "bind policy on nb.slice." (withTorService { Slice = "nb-tor.slice"; } (unixOff // {
            systemd.slices.nb.sliceConfig.SocketBindDeny = "any";
          })))
        ];
        # netns-isolation runs Tor in the host namespace on nb-br
        netnsUnits = torEnforcedNetns.nix-bitcoin.torSocksUnits != [];
      };
      expected = {
        spellings = [ (lib.replicate 19 true) (lib.replicate 7 false) ];
        ownNetnsFail = [ true true true ];
        ownNetnsOptOut = [ false null false [] [] ];
        hostNetns = [ true "/run/tor-socks/socks" true [ "127.0.0.1:9050" ] [] ];
        socketNetnsFail = [ true true ];
        sliceBindFail = [ true true false false true true ];
        bindPolicyFail = [ true true true false ];
        netnsUnits = true;
      };
    };
    # The services that connect to Tor's SOCKS port bind to the socket that holds
    # it, also with a proxy set without `tor.proxy`
    testTorSocksClients = let
      nbLib = base.config.nix-bitcoin.lib;
      proxyBinds = cfg: map (proxy: cfg.nix-bitcoin.lib.torSocksUnitsFor proxy != []);
    in {
      expr = {
        clients = map torClientsOf [
          torEnforced
          torEnforcedNetns
          # The other clients with Tor's preset. Orchard's mint uses lnd.
          (lnurlConfig "clightning" {
            imports = [ ../modules/presets/enable-tor.nix ];
            services.mempool.enable = true;
            services.orchard.enable = true;
            services.barkd.enable = true;
          })
          # trustedcoin uses the SOCKS port also when Core Lightning doesn't, and
          # BTCPay Server always does
          (withTor {
            services.bitcoind.tor.proxy = false;
            services.clightning = {
              enable = true;
              tor.proxy = false;
              plugins.trustedcoin = { enable = true; tor.proxy = true; };
            };
            services.btcpayserver.enable = true;
          })
          # A proxy set without `tor.proxy`
          (withTor { services.bitcoind = { enable = true; tor.proxy = false; proxy = "127.0.0.1:9050"; }; })
          # The SOCKS settings of Mempool and unbeholden-lnurl without `tor.proxy`,
          # Mempool with its default SOCKS address, Tor's address as IPv4-mapped
          # IPv6, lnd with its default proxy, and CLBOSS, whose torify uses the
          # SOCKS port also when Core Lightning's own proxy doesn't
          (lnurlConfig "clightning" {
            imports = [ ../modules/presets/enable-tor.nix ];
            services.bitcoind.tor.proxy = false;
            services.clightning = { proxy = null; always-use-proxy = false; plugins.clboss.enable = true; };
            services.lnd = { enable = true; port = 9736; };
            services.mempool = {
              enable = true;
              tor.proxy = false;
              settings.SOCKS5PROXY.ENABLED = true;
            };
            services.unbeholden-lnurl = {
              tor.proxy = false;
              settings.outbound_proxy = "socks5://nb:pw@[::ffff:7f00:1]:9050";
            };
          })
          # Proxies elsewhere: bitcoind's on another address, lnd's on another port
          # and Mempool's on IPv6, with a host that it takes without brackets
          (withTor {
            services.bitcoind = { enable = true; proxy = "127.0.0.2:9050"; };
            services.lnd = { enable = true; tor-socks = "127.0.0.1:19150"; };
            services.mempool = {
              enable = true;
              tor.proxy = false;
              settings.SOCKS5PROXY = { ENABLED = true; HOST = "::1"; };
            };
          })
        ];
        # bitcoind's extraConfig can point it at Tor's SOCKS or i2pd's SAM port,
        # also past a VPN proxy, without a proxy or from an included file. Only a
        # key counts, read like bitcoind reads it. Comments and values don't.
        extraConfigKeys = map nbLib.bitcoindConfigSetsPorts [
          "# mempool settings" "rpcworkqueue=64 # proxy" "uacomment=proxy" "[proxy]" "par=16"
          "onion=127.0.0.1:9050" "  main.onion = 127.0.0.1:9050  " "main.proxy=127.0.0.1:9050"
          "[main]\nproxy=127.0.0.1:9050" "proxy=127.0.0.1:9050" "proxy=127.0.0.1:9050\r" "noproxy=1"
          "proxy=127.0.0.1:7656" "i2psam=127.0.0.1:9050" "includeconf=/etc/bitcoin-extra.conf" "settings=extra.json"
        ];
        # bitcoind binds to the socket for such a key, also past a VPN proxy
        extraConfigBinds = map (extraConfig: torClientsOf (withTor {
          services.bitcoind = { enable = true; proxy = "10.64.0.1:1080"; inherit extraConfig; };
        })) [ "onion=127.0.0.1:9050" "par=16" ];
        # Only a proxy that is clearly another endpoint doesn't bind
        proxies = proxyBinds torEnforced [
          "127.0.0.1:19150" "127.0.0.2:9050" "[::1]:9050" "socks5h://u:p@127.0.0.1:19150"
          "localhost:9050" "0.0.0.0:9050" "[::ffff:127.0.0.1]:9050" "127.0.0.1" "0127.0.0.1:9050"
          "socks5://u:p@127.0.0.1:9050"
          # URL parsers connect to 127.0.0.1:9050, and a newline adds config lines
          "socks5://127.0.0.1:9050?@127.0.0.2:19150" "socks5://127.0.0.1:9050#@127.0.0.2:19150"
          "socks5://u\n[main]\nproxy=127.0.0.1:9050\n@127.0.0.2:19150" "127.0.0.2:19150\nproxy=127.0.0.1:9050"
          "socks5h://u%40x:p@127.0.0.2:19150"
        ];
        ipv6Proxies = proxyBinds (withTor { services.tor.client.socksListenAddress.addr = "[::1]"; })
          [ "[0:0:0:0:0:0:0:1]:9050" "127.0.0.1:9050" ];
        # Without the relay, clients don't read `torClient`, which fails here
        torClientUnused = let
          cfg = evaluate { services.tor.client.socksListenAddress.addr = "localhost"; };
        in (builtins.tryEval (cfg.nix-bitcoin.lib.torSocksUnitsFor "127.0.0.1:9050")).value;
      };
      expected = {
        # Services whose proxy is the SOCKS port, trustedcoin's clightning and
        # BTCPay Server
        clients = [
          [ "bitcoind" ]
          [ "bitcoind" "lnd" ]
          [ "barkd" "bitcoind" "clightning" "lnd" "mempool" "orchard" "unbeholden-lnurl" ]
          [ "btcpayserver" "clightning" ]
          [ "bitcoind" ]
          [ "clightning" "lnd" "mempool" "unbeholden-lnurl" ]
          []
        ];
        extraConfigKeys = lib.replicate 5 false ++ lib.replicate 11 true;
        extraConfigBinds = [ [ "bitcoind" ] [] ];
        proxies = [ false false false false true true true true true true true true true true false ];
        ipv6Proxies = [ true false ];
        torClientUnused = [];
      };
    };
    testTorSocksDefaults = let
      tor = module: evaluate { imports = [ ../modules/presets/enable-tor.nix module ]; };
      withSocks = socks: tor { services.tor.client.socksListenAddress = socks; };
      relay = cfg: let socks = cfg.services.tor.client.socksListenAddress; in [
        (cfg.nix-bitcoin.torSocksUnits != []) socks.unix
        (lib.concatMap (socket: socket.listenStreams) (lib.attrValues
          (lib.filterAttrs (name: _: lib.hasPrefix "tor-socks-proxy-" name) cfg.systemd.sockets)))
        socks.IsolateDestAddr (failedAssertions cfg)
      ];
      fails = cfg: builtins.any (lib.hasInfix "as an attribute set") (failedAssertions cfg);
      netns = tor ({ config, ... }: {
        nix-bitcoin.netns-isolation = { enable = true; addressblock = 7; };
        services.tor.client.socksListenAddress = lib.mkForce {
          addr = config.nix-bitcoin.netns-isolation.bridgeIp; port = 9150;
        };
      });
      clientOff = evaluate { services.tor = { enable = true; client.enable = false; }; };
    in {
      expr = {
        forced = relay (withSocks (lib.mkForce { port = 9150; }));
        default = relay (withSocks (lib.mkDefault { addr = "127.0.0.1"; port = 9150; }));
        forcedOptOut = relay (withSocks (lib.mkForce { port = 9150; unix = null; }));
        # A `mkDefault` on one setting wins over the relay's defaults
        settingDefault = relay (tor { services.tor.client.socksListenAddress.port = lib.mkDefault 9150; });
        settingDefaultOptOut = relay (tor { services.tor.client.socksListenAddress.unix = lib.mkDefault null; });
        barePortFails = map (socks: fails (withSocks socks)) [ 9050 (lib.mkForce 9050) ];
        netns = relay netns;
        clientOffUnix = clientOff.services.tor.client.socksListenAddress.unix;
      };
      expected = {
        forced = [ true "/run/tor-socks/socks" [ "127.0.0.1:9150" ] true [] ];
        default = [ true "/run/tor-socks/socks" [ "127.0.0.1:9150" ] true [] ];
        forcedOptOut = [ false null [] true [] ];
        settingDefault = [ true "/run/tor-socks/socks" [ "127.0.0.1:9150" ] true [] ];
        settingDefaultOptOut = [ false null [] true [] ];
        barePortFails = [ true true ];
        netns = [ true "/run/tor-socks/socks" [ "169.254.7.10:9150" ] true [] ];
        clientOffUnix = null;
      };
    };
    testI2pdSamSocket = let
      socketsOf = cfg: lib.filterAttrs (n: _: lib.hasPrefix "i2pd-sam-" n) cfg.systemd.sockets;
      socketInfo = cfg: let s = lib.head (lib.attrValues (socketsOf cfg)); in {
        inherit (s) listenStreams listenDatagrams;
        inherit (s.socketConfig) FreeBind BindIPv6Only TriggerLimitIntervalSec;
        inherit (cfg.systemd.services.i2pd) stopIfChanged startLimitIntervalSec;
        patched = builtins.elem ../pkgs/i2pd/sam-socket-activation.patch cfg.services.i2pd.package.patches;
      };
      i2p = module: evaluate {
        imports = [ module ];
        services.bitcoind = { enable = true; i2p = true; };
      };
      local = i2p {};
      # Without bitcoind, which needs the address and port
      i2pdOnly = sam: evaluate {
        services.i2pd = { enable = true; settings.sam = { enabled = true; } // sam; };
      };
      hasPatchWarning = cfg: builtins.any (lib.hasInfix "sam-socket-activation.patch") cfg.warnings;
      withI2pdService = serviceConfig: i2p { systemd.services.i2pd.serviceConfig = serviceConfig; };
    in {
      expr = {
        local = socketInfo local;
        # netns-isolation runs i2pd in the host namespace on nb-br
        netns = let cfg = i2p {
          nix-bitcoin.netns-isolation = { enable = true; addressblock = 7; };
          services.i2pd.settings.sam.port = 7657;
        }; in [ (socketInfo cfg).listenStreams (cfg.nix-bitcoin.i2pdSamUnits != []) ];
        disabled = builtins.attrNames (socketsOf bitcoin);
        # bitcoind and netns-isolation read the port too, so null isn't i2pd's default
        badPortsFail = map (port: failsWith "must be a TCP port" (i2p { services.i2pd.settings.sam.port = port; }))
          [ 0 65536 null { _secret = "/run/keys/sam-port"; } ];
        ipv6 = with socketInfo (i2p { services.i2pd.settings.sam.address = "::"; }); [ listenStreams BindIPv6Only ];
        badAddressesFail = map (failsWith "sam.address` must be an IP address") [
          (i2p { services.i2pd.settings.sam.address = null; })
          (i2pdOnly { address = null; })
          (i2pdOnly { address = { _secret = "/run/keys/sam-address"; }; })
        ];
        # i2pd enables SAM for each of these, and without the setting
        nonBoolsFail = map (failsWith "sam.enabled` must be `true` or `false`") (map (enabled: i2pdOnly { inherit enabled; }) [ "true" 1 null ] ++ [
          (evaluate { services.i2pd = { enable = true; settings.sam = lib.mkForce { port = 7656; }; }; })
          (evaluate { services.i2pd = { enable = true; settings.sam = lib.mkForce null; }; })
        ]);
        filters = map (cfg: let socket = (lib.head (lib.attrValues (socketsOf cfg))).socketConfig; in
          [ (socket.IPAddressDeny or null) (socket.Slice or null) ]) [
          local
          (withI2pdService { IPAddressDeny = "10.0.0.0/8"; Slice = "nb-custom.slice"; })
        ];
        warnings = map hasPatchWarning [
          local
          (i2p ({ pkgs, ... }: { services.i2pd.package = pkgs.i2pd; }))
          # A flake that refers to the patch by its store path
          (i2p ({ pkgs, ... }: {
            services.i2pd.package = pkgs.i2pd.overrideAttrs (old: {
              patches = (old.patches or []) ++ [ "${../pkgs/i2pd/sam-socket-activation.patch}" ];
            });
          }))
        ];
        # bitcoind binds to the socket and starts after it
        bitcoindBinds = let
          unit = "${lib.head (lib.attrNames (socketsOf local))}.socket";
          inherit (local.systemd.services) bitcoind;
        in [ (local.nix-bitcoin.i2pdSamUnits == [ unit ]) (builtins.elem unit bitcoind.bindsTo) (builtins.elem unit bitcoind.after) ];
        disabledUnits = [ bitcoin.nix-bitcoin.i2pdSamUnits bitcoin.systemd.services.bitcoind.bindsTo ];
        # i2pd with SAM must run in the host's network, and so must its socket
        # unit. testTorSocksNetwork checks how bitcoinix reads these settings.
        ownNetnsFail = map (failsWith "must not give i2pd.service") [
          (withI2pdService { NetworkNamespacePath = "/run/netns/i2p"; })
          (i2p ({ config, ... }: {
            systemd.sockets.${lib.removeSuffix ".socket" (lib.head config.nix-bitcoin.i2pdSamUnits)}
              = { socketConfig.BindToDevice = "wg0"; };
          }))
        ];
        sliceBindFail = [
          (failsWith "nb.slice" (i2p {
            systemd.services.i2pd.serviceConfig.Slice = "nb-i2p.slice";
            systemd.slices.nb.sliceConfig.BindNetworkInterface = "eth0";
          }))
          (failsWith "nb.slice" (i2p {
            systemd.services.i2pd.serviceConfig.Slice = [ "nb-i2p.slice" ];
            systemd.slices.nb.sliceConfig.BindNetworkInterface = "eth0";
          }))
          (failsWith "well-formed" (withI2pdService { Slice = []; }))
          (failsWith "not a plain, well-formed slice name" (withI2pdService { Slice = "nb--i2p.slice"; }))
          (failsWith "not a plain, well-formed slice name" (i2p ({ config, ... }: {
            systemd.sockets.${lib.removeSuffix ".socket" (lib.head config.nix-bitcoin.i2pdSamUnits)}
              = { socketConfig.Slice = "%p.slice"; };
          })))
        ];
        # A bind policy on the socket's slice or a parent slice fails, and
        # i2pd's own bind policy passes. testWebProxyListeners checks how
        # bitcoinix reads these settings.
        bindPolicyFail = [
          (failsWith "bind policy on nb.slice." (i2p {
            systemd.services.i2pd.serviceConfig.Slice = "nb-i2p.slice";
            systemd.slices.nb.sliceConfig.SocketBindDeny = "any";
          }))
          (failsWith "bind policy on nb-i2p.slice." (i2p {
            systemd.services.i2pd.serviceConfig.Slice = "nb-i2p.slice";
            systemd.slices.nb-i2p.sliceConfig.BPFProgram = "bind4:/sys/fs/bpf/nb-bind";
          }))
          (failedAssertions (withI2pdService { Slice = "nb-i2p.slice"; SocketBindDeny = "any"; }) == [])
        ];
        localAssertions = failedAssertions local;
        # bitcoind's I2P needs the SAM port that the socket holds
        samOffFails = failsWith "bitcoind's I2P uses i2pd's SAM port" (i2p { services.i2pd.settings.sam.enabled = lib.mkForce false; });
        # Without i2pd on this host, nothing holds a SAM port, and bitcoind uses
        # the SAM bridge in the settings, like one on another host
        remote = let
          remote = i2p { services.i2pd = { enable = lib.mkForce false; settings.sam.address = "192.0.2.7"; }; };
        in [
          (failedAssertions remote) remote.systemd.services.bitcoind.bindsTo
          (lib.hasInfix "\ni2psam=192.0.2.7:7656\n"
            (builtins.readFile (storePathIn "-bitcoin.conf" remote.systemd.services.bitcoind.preStart)))
        ];
        # A key in bitcoind's extraConfig that can point it at either port binds
        # it to both sockets, also past a VPN proxy and without `i2p`.
        # testTorSocksClients checks which keys do.
        extraConfigBindsBoth = let cfg = evaluate {
          imports = [ ../modules/presets/enable-tor.nix ];
          services.bitcoind = { enable = true; proxy = "10.64.0.1:1080"; extraConfig = "i2psam=127.0.0.1:9050"; };
          services.i2pd = { enable = true; settings.sam.enabled = true; };
        }; in with cfg.nix-bitcoin; torSocksUnits != [] && i2pdSamUnits != []
          && cfg.systemd.services.bitcoind.bindsTo == torSocksUnits ++ i2pdSamUnits;
        # A new slice renames the socket unit, so a switch replaces it, and
        # bitcoind binds to the new one. testTorSocksListeners checks which
        # settings rename it.
        renamed = let cfg = withI2pdService { Slice = "nb-i2p.slice"; }; in [
          (builtins.attrNames (socketsOf cfg) != builtins.attrNames (socketsOf local))
          (cfg.systemd.services.bitcoind.bindsTo == map (name: "${name}.socket") (builtins.attrNames (socketsOf cfg)))
        ];
      };
      expected = {
        local = {
          listenStreams = [ "127.0.0.1:7656" ];
          listenDatagrams = [];
          FreeBind = true;
          # Like i2pd's own listener, whatever `net.ipv6.bindv6only` says
          BindIPv6Only = "default";
          TriggerLimitIntervalSec = 0;
          stopIfChanged = false;
          startLimitIntervalSec = 0;
          patched = true;
        };
        netns = [ [ "169.254.7.10:7657" ] true ];
        disabled = [];
        badPortsFail = [ true true true true ];
        ipv6 = [ [ "[::]:7656" ] "default" ];
        badAddressesFail = [ true true true ];
        nonBoolsFail = lib.replicate 5 true;
        # Like i2pd's own listener, the socket gets i2pd.service's slice and IP filters
        filters = [ [ null null ] [ "10.0.0.0/8" "nb-custom.slice" ] ];
        warnings = [ false true false ];
        bitcoindBinds = [ true true true ];
        disabledUnits = [ [] [] ];
        ownNetnsFail = [ true true ];
        sliceBindFail = [ true true false true true ];
        bindPolicyFail = [ true true true ];
        localAssertions = [];
        samOffFails = true;
        remote = [ [] [] true ];
        extraConfigBindsBoth = true;
        renamed = [ true true ];
      };
    };
    testVersioningTorSocksAndI2pdSockets = let
      hasTorNotice = version: hasNoticeAt version "tor-socks-proxy-*.socket";
      hasI2pNotice = version: hasNoticeAt version "i2pd-sam-*.socket";
    in {
      expr = {
        torEnabled = hasTorNotice "0.2.1" { imports = [ ../modules/presets/enable-tor.nix ]; };
        torOptOut = hasTorNotice "0.2.1" {
          imports = [ ../modules/presets/enable-tor.nix ];
          services.tor.client.socksListenAddress.unix = null;
        };
        # A forced value keeps the relay's `unix`
        torForced = hasTorNotice "0.2.1" {
          imports = [ ../modules/presets/enable-tor.nix ];
          services.tor.client.socksListenAddress = lib.mkForce { port = 9050; };
        };
        torDisabled = hasTorNotice "0.2.1" { services.bitcoind.enable = true; };
        torAck = hasTorNotice "0.2.2" {
          imports = [ ../modules/presets/enable-tor.nix ];
          nix-bitcoin.versioning.releasedVersion = "0.2.2";
        };
        i2pEnabled = hasI2pNotice "0.2.1" { services.bitcoind = { enable = true; i2p = true; }; };
        i2pDisabled = hasI2pNotice "0.2.1" { services.bitcoind.enable = true; };
        i2pAck = hasI2pNotice "0.2.2" {
          services.bitcoind = { enable = true; i2p = true; };
          nix-bitcoin.versioning.releasedVersion = "0.2.2";
        };
      };
      expected = {
        torEnabled = true;
        torOptOut = false;
        torForced = true;
        torDisabled = false;
        torAck = false;
        i2pEnabled = true;
        i2pDisabled = false;
        i2pAck = false;
      };
    };
    testHistoricalNetworkMigrationPaths = {
      expr = map (case: let
        notices = (evaluate {
          services.bitcoind = case.settings;
          services.electrs.enable = true;
          nix-bitcoin.configVersion = "0.1.1";
        }).nix-bitcoin.versioning.incompatibleChanges;
      in {
        cookie = lib.any (lib.hasInfix
          "/var/lib/bitcoind/${case.cookiePath}") notices;
        index = lib.any (lib.hasInfix
          "rm -r /var/lib/electrs/${case.indexDir}") notices;
      }) [
        { settings = {}; cookiePath = ".cookie"; indexDir = "bitcoin"; }
        { settings.regtest = false; cookiePath = ".cookie"; indexDir = "bitcoin"; }
        { settings.regtest = true; cookiePath = "regtest/.cookie"; indexDir = "regtest"; }
        { settings.network = "mainnet"; cookiePath = ".cookie"; indexDir = "bitcoin"; }
        { settings.network = "regtest"; cookiePath = "regtest/.cookie"; indexDir = "regtest"; }
        { settings.network = "signet"; cookiePath = "signet/.cookie"; indexDir = "signet"; }
        { settings.network = "testnet4"; cookiePath = "testnet4/.cookie"; indexDir = "testnet4"; }
      ];
      expected = lib.replicate 7 { cookie = true; index = true; };
    };
    testNetworkNameOverrides = {
      expr = map (config: let
        inherit (config.nix-bitcoin.lib) networkName;
      in [
        (networkName {})
        (networkName { mainnet = "bitcoin"; })
        (networkName { mainnet = "Main"; regtest = "RegTest"; })
      ]) [ bitcoin regtest ];
      expected = [
        [ "mainnet" "bitcoin" "Main" ]
        [ "regtest" "regtest" "RegTest" ]
      ];
    };
    testNetworkServiceIntegration = {
      expr = map (network: let
        config = evaluate {
          services.bitcoind.network = network;
          services.clightning.enable = true;
          services.lnd.enable = true;
        };
      in {
        network = config.services.bitcoind.network;
        clnNetworkDir = config.services.clightning.networkDir;
        lndNetworkDir = config.services.lnd.networkDir;
      }) [ "mainnet" "regtest" ];
      expected = [
        {
          network = "mainnet";
          clnNetworkDir = "/var/lib/clightning/bitcoin";
          lndNetworkDir = "/var/lib/lnd/chain/bitcoin/mainnet";
        }
        {
          network = "regtest";
          clnNetworkDir = "/var/lib/clightning/regtest";
          lndNetworkDir = "/var/lib/lnd/chain/bitcoin/regtest";
        }
      ];
    };
    testElectrsEnablesBitcoinREST = {
      expr = with electrs.services.bitcoind; [ enable rest.enable ];
      expected = [ true true ];
    };
    testElectrsUnpruned = { expr = failedAssertions electrs; expected = []; };
    testElectrsRejectsPruning = {
      expr = failedAssertions prunedElectrs;
      expected = [ "electrs does not support bitcoind pruning." ];
    };
    testElectrumServersRejectPortCollision = {
      expr = map (lib.hasInfix "Fulcrum and Electrs can't both bind to TCP RPC port 50001.")
        (failedAssertions electrsAndFulcrum);
      expected = [ true ];
    };
    # rbitcoin syncs the deployment's network, and so does mempool on it.
    # Every network bitcoind accepts, so a new one fails here until rbitcoin's
    # module supports it.
    testRbitcoinFollowsDeploymentNetwork = let
      networks = base.options.services.bitcoind.network.type.functor.payload.values;
      onRbitcoin = network: let
        config = evaluate {
          services.bitcoind.network = network;
          services.mempool = { enable = true; electrumServer = "rbitcoin"; };
        };
      in {
        inherit (config.services.rbitcoin) network port;
        rpcPort = config.services.rbitcoin.rpc.port;
        mempool = config.services.mempool.settings.MEMPOOL.NETWORK;
        failedAssertions = failedAssertions config;
      };
    in {
      expr = map onRbitcoin networks;
      expected = map (network: {
        inherit network;
        port = { mainnet = 8333; regtest = 18444; signet = 38333; testnet4 = 48333; }.${network};
        rpcPort = { mainnet = 8332; regtest = 18443; signet = 38332; testnet4 = 48332; }.${network};
        mempool = network;
        failedAssertions = [];
      }) networks;
    };
    testMempoolRejectsRbitcoinOnAnotherNetwork = {
      expr = failedAssertions (evaluate {
        services.bitcoind.network = "signet";
        services.mempool = { enable = true; electrumServer = "rbitcoin"; };
        services.rbitcoin.network = "mainnet";
      });
      expected = [ ''
        services.mempool with electrumServer = "rbitcoin" shows rbitcoin's chain as
        services.bitcoind.network (signet), but services.rbitcoin.network
        is mainnet. Unset services.rbitcoin.network, which defaults to
        services.bitcoind.network.
      '' ];
    };
    # Listeners collide by address family and value, not spelling. The IPv6
    # wildcard also takes IPv4 addresses, the IPv4 wildcard no IPv6 ones.
    testRbitcoinCollisionComparesAddresses = let
      collides = mine: bitcoind: lib.any (lib.hasInfix "collides\nwith services.bitcoind.rpc.port")
        (failedAssertions (evaluate {
          services.bitcoind = { enable = true; rpc.address = bitcoind; };
          services.rbitcoin = { enable = true; rpc = { enable = true; address = mine; port = 8332; }; };
        }));
    in {
      expr = map (c: collides (lib.elemAt c 0) (lib.elemAt c 1)) [
        [ "::1" "0:0:0:0:0:0:0:1" ]
        [ "2001:DB8::1" "2001:db8:0:0:0:0:0:1" ]
        [ "::ffff:127.0.0.1" "127.0.0.1" ]
        [ "::" "127.0.0.1" ]
        [ "0:0::0" "::1" ]
        [ "0.0.0.0" "127.0.0.1" ]
        [ "0.0.0.0" "::1" ]
        [ "127.0.0.1" "::1" ]
        [ "127.0.0.2" "127.0.0.1" ]
        [ "::2" "::1" ]
      ];
      expected = [ true true true true true true false false false false ];
    };
    # A ZMQ endpoint with a name binds one IPv4 address: `lo` and `localhost`
    # 127.0.0.1, any other name an address only a wildcard surely takes. So
    # rbitcoin on another loopback address or on IPv6 doesn't collide (both
    # daemons bind then, as a regtest VM with `tcp://lo:28332` showed).
    testRbitcoinZmqNamesCollide = let
      collides = zmqHost: mine: lib.any (lib.hasInfix "collides\nwith services.bitcoind.zmqpubrawblock")
        (failedAssertions (evaluate {
          services.bitcoind = { enable = true; network = "regtest"; zmqpubrawblock = "tcp://${zmqHost}:28332"; };
          services.rbitcoin = { enable = true; address = mine; port = 28332; };
        }));
    in {
      expr = map (c: collides (lib.elemAt c 0) (lib.elemAt c 1)) [
        [ "lo" "0.0.0.0" ]
        [ "lo" "127.0.0.1" ]
        [ "lo" "::ffff:127.0.0.1" ]
        [ "localhost" "127.0.0.1" ]
        [ "LocalHost" "127.0.0.1" ]
        [ "eth0" "0.0.0.0" ]
        [ "eth0" "::" ]
        [ "lo" "127.0.0.2" ]
        [ "lo" "::1" ]
        [ "localhost" "::1" ]
        [ "eth0" "127.0.0.1" ]
        [ "eth0" "::1" ]
      ];
      expected = [ true true true true true true true false false false false false ];
    };
    # Every listener of rbitcoin's against every other of rbitcoin's and of
    # bitcoind, electrs and fulcrum, whatever the protocols
    testRbitcoinCollidesAcrossProtocols = let
      collisions = module: builtins.filter (lib.hasInfix "collides")
        (failedAssertions (evaluate module));
      bitcoind = extra: { enable = true; network = "regtest"; } // extra;
    in {
      expr = map collisions [
        # Core's RPC and rbitcoin's P2P port
        {
          services.bitcoind = bitcoind { rpc.port = 18454; };
          services.rbitcoin = { enable = true; port = 18454; };
        }
        # rbitcoin's own RPC and Electrum ports
        { services.rbitcoin = { enable = true; rpc = { enable = true; port = 50001; }; electrum.enable = true; }; }
        # electrs's monitoring port
        {
          services.electrs = { enable = true; monitoringPort = 50003; };
          services.rbitcoin = { enable = true; port = 50003; };
        }
        # ZMQ, where `*` is every IPv4 address
        {
          services.bitcoind = bitcoind { zmqpubrawblock = "tcp://*:28332"; zmqpubrawtx = "tcp://[::1]:28333"; };
          services.rbitcoin = { enable = true; port = 28332; rpc = { enable = true; address = "::1"; port = 28333; }; };
        }
        # A ZMQ interface name binds one IPv4 address, which the IPv4
        # wildcard takes
        {
          services.bitcoind = bitcoind { zmqpubrawblock = "tcp://lo:28332"; };
          services.rbitcoin = { enable = true; address = "0.0.0.0"; port = 28332; };
        }
        # Different ports
        {
          services.bitcoind = bitcoind { rpc.port = 18455; zmqpubrawblock = "tcp://127.0.0.1:28332"; };
          services.rbitcoin = { enable = true; port = 18454; };
        }
      ];
      expected = [
        [ ''
          services.rbitcoin.port (127.0.0.1:18454) collides
          with services.bitcoind.rpc.port (127.0.0.1:18454). Set a different port.
        '' ]
        [ ''
          services.rbitcoin.rpc.port (127.0.0.1:50001) collides
          with services.rbitcoin.electrum.port (127.0.0.1:50001). Set a different port.
        '' ]
        [ ''
          services.rbitcoin.port (127.0.0.1:50003) collides
          with services.electrs.monitoringPort (127.0.0.1:50003). Set a different port.
        '' ]
        [
          ''
            services.rbitcoin.port (127.0.0.1:28332) collides
            with services.bitcoind.zmqpubrawblock (0.0.0.0:28332). Set a different port.
          ''
          ''
            services.rbitcoin.rpc.port ([::1]:28333) collides
            with services.bitcoind.zmqpubrawtx ([::1]:28333). Set a different port.
          ''
        ]
        [ ''
          services.rbitcoin.port (0.0.0.0:28332) collides
          with services.bitcoind.zmqpubrawblock (lo:28332). Set a different port.
        '' ]
        [ ]
      ];
    };
    # rbitcoin's Esplora listener, which RTL's default port would take
    testRbitcoinEsploraCollides = let
      collisions = module: builtins.filter (lib.hasInfix "collides")
        (failedAssertions (evaluate module));
    in {
      expr = map collisions [
        {
          services.rtl.enable = true;
          services.rbitcoin = { enable = true; esplora = { enable = true; port = 3000; }; };
        }
        { services.rbitcoin = { enable = true; rpc.enable = true; esplora = { enable = true; port = 8332; }; }; }
        {
          nix-bitcoin.netns-isolation.enable = true;
          services.rtl.enable = true;
          services.rbitcoin = { enable = true; esplora = { enable = true; port = 3000; }; };
        }
        { services.rtl.enable = true; services.rbitcoin = { enable = true; esplora.enable = true; }; }
      ];
      expected = [
        [ ''
          services.rbitcoin.esplora.port (127.0.0.1:3000) collides
          with services.rtl.port (127.0.0.1:3000). Set a different port.
        '' ]
        [ ''
          services.rbitcoin.rpc.port (127.0.0.1:8332) collides
          with services.rbitcoin.esplora.port (127.0.0.1:8332). Set a different port.
        '' ]
        [ ]
        [ ]
      ];
    };
    # Listeners in different network namespaces don't collide, and the
    # bitcoind-remote preset's addresses are the remote node's
    testRbitcoinCollisionsOnlyBetweenLocalListeners = let
      collides = module: lib.any (lib.hasInfix "collides") (failedAssertions (evaluate module));
      wildcardP2P = {
        services.bitcoind = { enable = true; listen = true; };
        # netns-isolation sets the namespace's address
        services.rbitcoin = { enable = true; address = lib.mkForce "0.0.0.0"; port = 8333; };
      };
      wildcardRpc = {
        services.bitcoind.rpc.address = "192.0.2.10";
        services.rbitcoin = { enable = true; rpc = { enable = true; address = "0.0.0.0"; port = 8332; }; };
      };
    in {
      expr = map collides [
        wildcardP2P
        { imports = [ wildcardP2P ]; nix-bitcoin.netns-isolation.enable = true; }
        { imports = [ wildcardRpc ]; services.bitcoind.enable = true; }
        { imports = [ wildcardRpc ../modules/presets/bitcoind-remote.nix ]; services.bitcoind.enable = true; }
      ];
      expected = [ true false true false ];
    };
    # The IPv6 wildcard takes IPv4 addresses unless the host sets
    # net.ipv6.bindv6only, which a network namespace doesn't inherit
    testRbitcoinCollisionFollowsBindv6only = let
      collides = module: lib.any (lib.hasInfix "collides") (failedAssertions (evaluate {
        imports = [ module ];
        services.bitcoind = { enable = true; listen = true; address = "127.0.0.1"; };
        services.rbitcoin = { enable = true; address = "::"; port = 8333; };
      }));
      bindv6only = value: { boot.kernel.sysctl."net.ipv6.bindv6only" = value; };
    in {
      expr = map collides [ {} (bindv6only 0) (bindv6only 1) (bindv6only true) ];
      expected = [ true true false false ];
    };
    # The port check counts the listeners that can take a client's
    # connection to rbitcoin's address, as `ss` prints them, whatever the
    # spelling of the configured address. The awk program is run on `ss`
    # lines in the build below, see `rbitcoinPortCheckCases`.
    testRbitcoinPortCheckCanonicalizesAddresses = let
      target = address: (evaluate {
        services.rbitcoin = { enable = true; rpc = { enable = true; inherit address; port = 8332; }; };
      }).services.rbitcoin.rpc.portOwnedBy.target;
    in {
      expr = map target [ "0:0:0:0:0:0:0:1" "2001:DB8:0::0001" "0:0::0" "::ffff:127.0.0.1" "[::1]" "0.0.0.0" ];
      expected = [
        { destination = "::1"; family = "6"; }
        { destination = "2001:db8::1"; family = "6"; }
        { destination = "::1"; family = "6"; }
        { destination = "127.0.0.1"; family = "4"; }
        { destination = "::1"; family = "6"; }
        { destination = "127.0.0.1"; family = "4"; }
      ];
    };
    # Data directories are compared after normalizing their text, and `/` is
    # refused, before tmpfiles takes ownership of them
    testRbitcoinRejectsSharedDataDirs = let
      failures = rbitcoin: builtins.filter (m: lib.hasInfix "services.rbitcoin.dataDir and coldDataDir must not" m)
        (failedAssertions (evaluate {
          services.bitcoind = { enable = true; dataDir = "/srv/bitcoin"; };
          services.rbitcoin = { enable = true; } // rbitcoin;
        }));
      rejected = rbitcoin: failures rbitcoin != [];
    in {
      expr = map rejected [
        { dataDir = "/srv/./bitcoin"; }
        { dataDir = "/srv//bitcoin/"; }
        { dataDir = "/srv/rbitcoin/../bitcoin/blocks"; }
        { coldDataDir = "/srv/x/../"; }
        { dataDir = "/"; }
        { coldDataDir = "/."; }
        { coldDataDir = "/mnt"; }
        { dataDir = "/var/lib/rbitcoin/.."; }
        { coldDataDir = "/var/run/."; }
        { coldDataDir = "/mnt/rbitcoin"; }
        { dataDir = "/srv/rbitcoin"; coldDataDir = "/srv/./rbitcoin-cold"; }
      ];
      expected = (lib.replicate 9 true) ++ [ false false ];
    };
    # rbitcoin exits when the cold directory is the data directory, also when
    # only the normalized paths are equal
    testRbitcoinRejectsColdDirEqualToDataDir = let
      rejected = rbitcoin: lib.any (lib.hasInfix "services.rbitcoin.coldDataDir must differ")
        (failedAssertions (evaluate { services.rbitcoin = { enable = true; } // rbitcoin; }));
    in {
      expr = map rejected [
        { dataDir = "/srv/rbitcoin"; coldDataDir = "/srv/rbitcoin"; }
        { dataDir = "/srv/rbitcoin"; coldDataDir = "/srv/cold/../rbitcoin"; }
        { dataDir = "/srv//rbitcoin/"; coldDataDir = "/srv/./rbitcoin"; }
        { coldDataDir = "/var/lib/rbitcoin"; }
        { dataDir = "/srv/rbitcoin"; coldDataDir = "/srv/cold"; }
        { dataDir = "/srv/rbitcoin"; }
      ];
      expected = [ true true true true false false ];
    };
    testRbitcoinNormalizesDataDirs = let
      config = evaluate {
        services.rbitcoin = { enable = true; dataDir = /srv/./rbitcoin; coldDataDir = "/srv/a/../cold"; };
      };
    in {
      expr = lib.filter (lib.hasInfix "rbitcoin") config.systemd.tmpfiles.rules;
      expected = [
        ''d "/srv/rbitcoin" 0750 rbitcoin rbitcoin - -''
        ''d "/srv/cold" 0750 rbitcoin rbitcoin - -''
        "d /run/rbitcoin-rpc-socket 2750 rbitcoin rbitcoinrpc - -"
      ];
    };
    # tmpfiles reads a quoted field with C escapes and expands `%`
    # specifiers. The build below creates these directories with
    # systemd-tmpfiles, see `rbitcoinTmpfiles`.
    testRbitcoinQuotesTmpfilesPaths = {
      expr = lib.filter (lib.hasPrefix "d \"/srv/") rbitcoinOddPaths.systemd.tmpfiles.rules;
      expected = [
        ''d "/srv/Explorer's store %%m" 0700 rbitcoin-space rbitcoin-space - -''
        ''d "/srv/Node's archive" 0750 rbitcoin rbitcoin - -''
        ''d "/srv/Bitcoin Archive %%m \\ \"x\"" 0750 rbitcoin rbitcoin - -''
      ];
    };
    # systemd splits unquoted paths at spaces
    testRbitcoinQuotesUnitPaths = let
      config = evaluate {
        services.rbitcoin = { enable = true; coldDataDir = "/srv/Bitcoin Archive"; };
      };
      lines = lib.filter (line: lib.hasPrefix "RequiresMountsFor=" line || lib.hasPrefix "ReadWritePaths=" line)
        (lib.splitString "\n" config.systemd.units."rbitcoin.service".text);
    in {
      expr = lines;
      expected = [
        ''RequiresMountsFor="/var/lib/rbitcoin"''
        ''RequiresMountsFor="/srv/Bitcoin Archive"''
        ''ReadWritePaths="/var/lib/rbitcoin"''
        ''ReadWritePaths="/srv/Bitcoin Archive"''
        "ReadWritePaths=/run/rbitcoin-rpc-socket"
      ];
    };
    # Each network keeps its own store: the default data directory follows
    # `services.rbitcoin.network`
    testRbitcoinDataDirFollowsNetwork = let
      dataDir = module: (evaluate module).services.rbitcoin.dataDir;
    in {
      expr = map dataDir [
        { }
        { services.bitcoind.network = "mainnet"; }
        { services.rbitcoin.network = "testnet"; }
        { services.bitcoind.network = "testnet4"; }
        { services.bitcoind.network = "signet"; }
        { services.bitcoind.network = "regtest"; }
        { services.rbitcoin.dataDir = "/srv/rbitcoin"; services.bitcoind.network = "signet"; }
      ];
      expected = [
        "/var/lib/rbitcoin"
        "/var/lib/rbitcoin"
        "/var/lib/rbitcoin-testnet"
        "/var/lib/rbitcoin-testnet4"
        "/var/lib/rbitcoin-signet"
        "/var/lib/rbitcoin-regtest"
        "/srv/rbitcoin"
      ];
    };
    # With `tor.proxy`, rbitcoin dials Tor's SOCKS port at the shared client
    # address, binds to the socket unit that holds the port and starts after
    # it, so it stops when the port is released.
    testRbitcoinBindsToTorSocket = let
      rbitcoin = proxy: withTor { services.rbitcoin = { enable = true; tor.proxy = proxy; }; };
      proxied = rbitcoin true;
      direct = rbitcoin false;
      execStart = cfg: cfg.systemd.services.rbitcoin.serviceConfig.ExecStart;
    in {
      expr = {
        proxiedBinds = builtins.elem "rbitcoin" (torClientsOf proxied);
        directBinds = builtins.elem "rbitcoin" (torClientsOf direct);
        proxyFlags = map (flag: lib.hasInfix "${flag}=${proxied.nix-bitcoin.torClientAddressWithPort}" (execStart proxied))
          [ "--proxy" "--onion" ];
        directFlags = lib.hasInfix "--proxy" (execStart direct);
      };
      expected = { proxiedBinds = true; directBinds = false; proxyFlags = [ true true ]; directFlags = false; };
    };
    # The explorer's data directory, like rbitcoin's
    testRbitcoinSpaceDedicatedDataDir = let
      rejected = dataDir: lib.any (lib.hasInfix "services.rbitcoin-space.dataDir must be")
        (failedAssertions (evaluate {
          services.rbitcoin-space = { enable = true; inherit dataDir; };
          services.rbitcoin.dataDir = "/srv/node/hot";
          services.rbitcoin.coldDataDir = "/srv/archive";
          services.bitcoind.dataDir = "/srv/core";
        }));
    in {
      expr = map rejected [
        "/mnt/sub/.." "/srv/node" "/srv/./node/hot" "/srv/archive/db" "/srv/core" /srv/node-explorer
      ];
      expected = [ true true true true true false ];
    };
    testRbitcoinSpaceQuotesUnitPaths = {
      expr = rbitcoinOddPaths.systemd.services.rbitcoin-space.serviceConfig.ReadWritePaths;
      expected = [ ''"/srv/Explorer's store %%m"'' ];
    };
    # Tor refuses local and private peers, see `torRefuses` in the module
    testRbitcoinRejectsLocalPeersThroughTor = let
      refused = proxy: peer: lib.any (lib.hasInfix "services.rbitcoin.connect has local or private peers")
        (failedAssertions (evaluate {
          services.rbitcoin = { enable = true; tor.proxy = proxy; connect = [ peer ]; };
        }));
      peers = [
        "127.0.0.1:8333" "10.1.2.3:8333" "172.31.0.1:8333" "192.168.1.1:8333" "169.254.1.12:8333"
        "100.64.0.1:8333" "0.1.2.3:8333" "[::1]:8333" "[::]:8333" "[fd00::1]:8333" "[fe80::1]:8333"
        "[::ffff:127.0.0.1]:8333" "localhost:8333" "Node.LOCAL:8333"
        "1.2.3.4:8333" "172.32.0.1:8333" "[2001:db8::1]:8333" "[::ffff:1.2.3.4]:8333"
        "example.com:8333" "abcdefghijklmnop.onion:8333"
      ];
    in {
      expr = map (refused true) peers ++ map (refused false) peers;
      expected = lib.genList (_: true) 14 ++ lib.genList (_: false) 6 ++ lib.genList (_: false) 20;
    };
    # The explorer's listener keeps a wildcard address, while its connections
    # to rbitcoin's wildcard listeners go to loopback. RPC goes to rbitcoin's
    # unix socket, whatever its TCP address.
    testRbitcoinSpaceListenAddress = let
      env = address: (evaluate {
        services.rbitcoin-space = { enable = true; inherit address; };
        services.rbitcoin = {
          rpc.address = address;
          electrum.address = address;
          esplora.address = address;
        };
      }).systemd.services.rbitcoin-space.environment;
      addresses = address: with env address; {
        inherit LISTEN_ADDR MAINNET_RPC_HOST MAINNET_ELECTRUM_ADDR MAINNET_ESPLORA_URL;
      };
    in {
      expr = map addresses [ "0.0.0.0" "::" "10.0.0.2" ];
      expected = [
        {
          LISTEN_ADDR = "0.0.0.0:60847";
          MAINNET_RPC_HOST = "/run/rbitcoin-rpc-socket/rpc.sock";
          MAINNET_ELECTRUM_ADDR = "127.0.0.1:50001";
          MAINNET_ESPLORA_URL = "http://127.0.0.1:3002";
        }
        {
          LISTEN_ADDR = "[::]:60847";
          MAINNET_RPC_HOST = "/run/rbitcoin-rpc-socket/rpc.sock";
          MAINNET_ELECTRUM_ADDR = "[::1]:50001";
          MAINNET_ESPLORA_URL = "http://[::1]:3002";
        }
        {
          LISTEN_ADDR = "10.0.0.2:60847";
          MAINNET_RPC_HOST = "/run/rbitcoin-rpc-socket/rpc.sock";
          MAINNET_ELECTRUM_ADDR = "10.0.0.2:50001";
          MAINNET_ESPLORA_URL = "http://10.0.0.2:3002";
        }
      ];
    };
    # The explorer serves the network rbitcoin syncs, the deployment's by
    # default. It has no testnet3, which only an explicit rbitcoin network sets.
    testRbitcoinSpaceFollowsDeploymentNetwork = let
      explorer = module: let
        config = evaluate {
          imports = [ module ];
          services.rbitcoin-space.enable = true;
        };
        env = config.systemd.services.rbitcoin-space.environment;
      in {
        inherit (config.services.rbitcoin) network;
        rpcPorts = lib.filterAttrs (name: _: lib.hasSuffix "_RPC_PORT" name) env;
        failedAssertions = failedAssertions config;
      };
    in {
      expr = map explorer [
        { services.bitcoind.network = "signet"; }
        { services.bitcoind.network = "testnet4"; }
        { services.rbitcoin.network = "testnet"; }
      ];
      expected = [
        { network = "signet"; rpcPorts.SIGNET_RPC_PORT = "38332"; failedAssertions = []; }
        { network = "testnet4"; rpcPorts.TESTNET4_RPC_PORT = "48332"; failedAssertions = []; }
        {
          network = "testnet";
          rpcPorts.UNSUPPORTED_RPC_PORT = "18332";
          failedAssertions = [ ''
            services.rbitcoin-space supports services.rbitcoin.network mainnet, signet,
            testnet4 and regtest, not testnet.
          '' ];
        }
      ];
    };
    testRbitcoinSpaceRequiresRbitcoin0_10 = let
      withRbitcoin = version: failedAssertions (evaluate {
        services.rbitcoin-space.enable = true;
        services.rbitcoin.package = lib.mkIf (version != null)
          (pkgs.rbitcoin.overrideAttrs {
            inherit version;
            __intentionallyOverridingVersion = true;
          });
      });
    in {
      expr = map withRbitcoin [ null "0.10.0" "0.10.1" "0.9.2" ];
      expected = [ [] [] [] [ ''
        services.rbitcoin-space requires rbitcoin 0.10.0 or later, but
        services.rbitcoin.package is 0.9.2.
        Use nixpkgs' rbitcoin 0.10.0 or later (the default).
      '' ] ];
    };
    testLightningRejectsPortCollision = {
      expr = map (lib.hasInfix "LND and clightning can't both bind")
        (failedAssertions conflictingLightning);
      expected = [ true ];
    };
    testLightningSeparatePorts = { expr = failedAssertions localLightning; expected = []; };
    testLndRpcEndpoint = let
      endpoint = rpcAddress: let
        lnd = (evaluate {
          services.lnd = { enable = true; inherit rpcAddress; rpcPort = 10010; };
        }).services.lnd;
      in {
        inherit (lnd) rpcEndpoint;
        inherit (lnd.certificate) extraIPs extraDomains;
      };
    in {
      expr = map endpoint [ "127.0.0.1" "::" "[::1]" "0.0.0.0" "lnd.example.com" "lnd.example.com." "localhost" "localhost." ];
      expected = [
        { rpcEndpoint = "127.0.0.1:10010"; extraIPs = []; extraDomains = []; }
        { rpcEndpoint = "[::]:10010"; extraIPs = [ "::" ]; extraDomains = []; }
        { rpcEndpoint = "[::1]:10010"; extraIPs = [ "::1" ]; extraDomains = []; }
        { rpcEndpoint = "0.0.0.0:10010"; extraIPs = [ "0.0.0.0" ]; extraDomains = []; }
        { rpcEndpoint = "lnd.example.com:10010"; extraIPs = []; extraDomains = [ "lnd.example.com" ]; }
        { rpcEndpoint = "lnd.example.com.:10010"; extraIPs = []; extraDomains = [ "lnd.example.com" ]; }
        { rpcEndpoint = "localhost:10010"; extraIPs = []; extraDomains = []; }
        { rpcEndpoint = "localhost.:10010"; extraIPs = []; extraDomains = []; }
      ];
    };
    # A switch restarts a unit only when the unit changes. setup-secrets'
    # restart writes the new cert. lnd reads its cert only at start, so it
    # must restart too, and wait for setup-secrets.
    testCertChangeRestartsLnd = let
      old = { extraDomains = [ "a.example.com" ]; };
      config = lndWithCert old;
      changed = map lndWithCert
        [ { extraDomains = [ "*.example.com" ]; } (old // { extraIPs = [ "10.0.0.1" ]; }) ];
      unitChanges = name: map (evaluated:
        evaluated.systemd.units.${name}.text != config.systemd.units.${name}.text) changed;
      inherit (config.systemd) services units;
      target = "nix-bitcoin-secrets.target";
      setupSecrets = services.setup-secrets or { requiredBy = []; before = []; };
    in {
      expr = {
        setupSecretsUnitChanges = unitChanges "setup-secrets.service";
        lndUnitChanges = unitChanges "lnd.service";
        targetExists = units ? ${target};
        targetRequiresSetupSecrets = lib.elem target setupSecrets.requiredBy;
        setupSecretsBeforeTarget = lib.elem target setupSecrets.before;
        lndWantsTarget = lib.elem target services.lnd.wants;
        lndAfterTarget = lib.elem target services.lnd.after;
      };
      expected = {
        setupSecretsUnitChanges = [ true true ];
        lndUnitChanges = [ true true ];
        targetExists = true;
        targetRequiresSetupSecrets = true;
        setupSecretsBeforeTarget = true;
        lndWantsTarget = true;
        lndAfterTarget = true;
      };
    };
    # Every service TCP port option rejects 0 and accepts 1..65535.
    testPortOptionsRejectZero = let
      portPaths = [
        [ "services" "bitcoind" "port" ]
        [ "services" "bitcoind" "onionPort" ]
        [ "services" "bitcoind" "whitelistedPort" ]
        [ "services" "bitcoind" "rpc" "port" ]
        [ "services" "btcpayserver" "port" ]
        [ "services" "nbxplorer" "port" ]
        [ "services" "cdk-mintd" "port" ]
        [ "services" "clightning" "port" ]
        [ "services" "clightning" "plugins" "clnrest" "port" ]
        [ "services" "clightning" "replication" "sshfs" "port" ]
        [ "services" "electrs" "port" ]
        [ "services" "electrs" "monitoringPort" ]
        [ "services" "fulcrum" "port" ]
        [ "services" "lnd" "port" ]
        [ "services" "lnd" "rpcPort" ]
        [ "services" "lnd" "restPort" ]
        [ "services" "mempool" "port" ]
        [ "services" "mempool" "frontend" "port" ]
        [ "services" "orchard" "port" ]
        [ "services" "orchard" "mintRpcPort" ]
        [ "services" "rtl" "port" ]
        [ "services" "unbeholden-lnurl" "port" ]
        [ "services" "unbeholden-wallet" "port" ]
        [ "nix-bitcoin" "onionServices" "bitcoind" "externalPort" ]
      ];
      probe = value: evaluate {
        imports = map (path: lib.setAttrByPath path value) portPaths;
      };
      zero = probe 0;
      one = probe 1;
      accepted = cfg: path: (builtins.tryEval (lib.getAttrFromPath path cfg)).success;
    in {
      expr = {
        rejectsZero = builtins.filter (accepted zero) portPaths;
        acceptsOne = builtins.filter (path: !(accepted one path)) portPaths;
      };
      expected = { rejectsZero = []; acceptsOne = []; };
    };
    testTorClient = let
      evalTor = listen: let
        cfg = evaluate {
          services.tor = { enable = true; client.enable = true; client.socksListenAddress = lib.mkForce listen; };
          services.mempool = { enable = true; tor.proxy = true; };
        };
        res = {
          endpoint = cfg.nix-bitcoin.torClientAddressWithPort;
          mempoolHost = cfg.services.mempool.settings.SOCKS5PROXY.HOST;
          mempoolPort = cfg.services.mempool.settings.SOCKS5PROXY.PORT;
          torify = (builtins.tryEval (builtins.deepSeq cfg.nix-bitcoin.torify.content true)).success;
        };
      in builtins.tryEval (builtins.deepSeq res res);
    in {
      expr = {
        ipv4 = (evalTor { addr = "127.0.0.2"; port = 9150; }).value;
        intPort = (evalTor 9150).value;
        ipv6 = (evalTor { addr = "[::1]"; port = 9150; }).value;
        ipv6Any = (evalTor { addr = "[::]"; port = 9150; }).value;
        rejected = map (listen: (evalTor listen).success) [
          { addr = "::1"; port = 9050; }
          { addr = "localhost"; port = 9050; }
          { addr = "[127.0.0.1]"; port = 9050; }
          { addr = "127.0.0.1"; port = 0; }
          { unix = "/run/tor/socks"; }
        ];
      };
      expected = {
        ipv4 = { endpoint = "127.0.0.2:9150"; mempoolHost = "127.0.0.2"; mempoolPort = 9150; torify = true; };
        intPort = { endpoint = "127.0.0.1:9150"; mempoolHost = "127.0.0.1"; mempoolPort = 9150; torify = true; };
        ipv6 = { endpoint = "[::1]:9150"; mempoolHost = "::1"; mempoolPort = 9150; torify = false; };
        ipv6Any = { endpoint = "[::1]:9150"; mempoolHost = "::1"; mempoolPort = 9150; torify = false; };
        rejected = [ false false false false false ];
      };
    };
    # Services only use Tor's SOCKS port while the Tor client is enabled
    testTorClientRequired = let
      tor = { imports = [ ../modules/presets/enable-tor.nix ]; };
      btcpaySocks = module: let
        cfg = evaluate { imports = [ module ]; services.btcpayserver.enable = true; };
        lines = lib.splitString "\n" (builtins.readFile
          (storePathIn "btcpayserver-config" cfg.systemd.services.btcpayserver.serviceConfig.ExecStart));
      in builtins.filter (lib.hasPrefix "socksendpoint=") lines;
      succeeds = module: path: (builtins.tryEval (builtins.deepSeq
        (lib.getAttrFromPath path (evaluate module)) true)).success;
      proxies = [
        [ { services.bitcoind = { enable = true; tor.proxy = true; }; } [ "services" "bitcoind" "proxy" ] ]
        [ { services.clightning = { enable = true; tor.proxy = true; }; } [ "services" "clightning" "proxy" ] ]
        [ { services.lnd = { enable = true; tor.proxy = true; }; } [ "services" "lnd" "tor-socks" ] ]
        [ { services.mempool = { enable = true; tor.proxy = true; }; } [ "services" "mempool" "settings" ] ]
        [ { services.orchard = { enable = true; tor.proxy = true; }; } [ "systemd" "services" "orchard" "environment" ] ]
        [ { services.unbeholden-lnurl = { enable = true; tor.proxy = true; }; } [ "services" "unbeholden-lnurl" "settings" "outbound_proxy" ] ]
        [ { services.rbitcoin = { enable = true; tor.proxy = true; }; } [ "systemd" "services" "rbitcoin" "serviceConfig" "ExecStart" ] ]
      ];
      withProxies = extra: map (entry: succeeds { imports = [ (lib.head entry) extra ]; } (lib.last entry)) proxies;
      # The client address `addr` on port 19150, with Tor binding it itself, and a
      # forced SOCKSPort entry `listen` (null: the same) on that port
      direct = addr: listen: {
        services.tor.client.socksListenAddress = lib.mkForce { inherit addr; port = 19150; unix = null; };
        services.tor.settings.SOCKSPort = lib.mkForce [ { addr = if listen == null then addr else listen; port = 19150; } ];
      };
      # The client port `port` on 127.0.0.1, with SOCKSPort forced empty and
      # SocksPort lines from other keys of `settings`
      freeform = port: settings: {
        services.tor.client.socksListenAddress.port = port;
        services.tor.settings = { SOCKSPort = lib.mkForce []; } // settings;
      };
      # A socket next to the client's SOCKSPort entry, with these flags
      unixFlags = flags: { services.tor.settings.SOCKSPort = [ { unix = "/run/tor/socks-extra"; inherit flags; } ]; };
    in {
      expr = {
        btcpayWithoutClient = btcpaySocks {};
        btcpayTorServiceOnly = btcpaySocks { services.tor.enable = true; };
        btcpay = btcpaySocks tor;
        btcpayNetns = btcpaySocks { imports = [ tor ]; nix-bitcoin.netns-isolation.enable = true; };
        btcpayNetnsWithoutClient = btcpaySocks { nix-bitcoin.netns-isolation.enable = true; };
        withoutClient = withProxies {};
        torServiceOnly = withProxies { services.tor.enable = true; };
        clientOnly = withProxies { services.tor.client.enable = true; };
        withClient = withProxies tor;
        # A proxy set explicitly doesn't need the Tor client
        explicit = [
          (succeeds { services.bitcoind = { enable = true; tor.proxy = true; proxy = "127.0.0.1:9150"; }; }
            [ "services" "bitcoind" "proxy" ])
          (succeeds { services.clightning = { enable = true; tor.proxy = true; proxy = "127.0.0.1:9150"; }; }
            [ "services" "clightning" "proxy" ])
          (succeeds { services.lnd = { enable = true; tor.proxy = true; tor-socks = "127.0.0.1:9150"; }; }
            [ "services" "lnd" "tor-socks" ])
          (succeeds {
            services.unbeholden-lnurl = { enable = true; tor.proxy = true; settings.outbound_proxy = "socks5://127.0.0.1:9150"; };
          } [ "services" "unbeholden-lnurl" "settings" "outbound_proxy" ])
          # Without `tor.proxy`, as the upgrade notes describe for Mempool and Orchard
          (succeeds {
            services.mempool = { enable = true; settings.SOCKS5PROXY = { ENABLED = true; HOST = "127.0.0.1"; PORT = 9150; }; };
          } [ "services" "mempool" "settings" ])
          (succeeds {
            services.orchard.enable = true;
            systemd.services.orchard.environment.TOR_PROXY_SERVER = "socks5h://127.0.0.1:9150";
          } [ "systemd" "services" "orchard" "environment" ])
        ];
        # CLBOSS's torify uses Core Lightning's proxy, with or without the Tor client
        clbossTorify = map (extra: let
          cfg = evaluate {
            imports = [ extra ];
            services.clightning = { enable = true; tor.proxy = true; proxy = "127.0.0.2:9150"; plugins.clboss.enable = true; };
          };
        in lib.hasInfix "--address 127.0.0.2 --port 9150" cfg.services.clightning.plugins.clboss.torify.content)
          [ {} tor ];
        # lnd with `tor.proxy` and no `tor-socks` uses localhost:9050, also when
        # Tor listens elsewhere: on another port or, with netns-isolation, on nb-br
        lndDefaultSocks = map (extra: lib.any (lib.hasInfix "services.lnd.tor-socks is null")
          (failedAssertions (evaluate {
            imports = [ extra ];
            services.lnd = { enable = true; tor.proxy = true; tor-socks = null; };
          }))) [
            {}
            tor
            { imports = [ tor ]; services.tor.client.socksListenAddress.port = 19150; }
            { imports = [ tor ]; nix-bitcoin.netns-isolation.enable = true; }
          ];
        clbossIPv6Proxy = succeeds {
          services.clightning = { enable = true; tor.proxy = true; proxy = "[::1]:9150"; plugins.clboss.enable = true; };
        } [ "services" "clightning" "plugins" "clboss" "torify" "drvPath" ];
        # With bitcoinix's relay, the check-tor-socks-torrc build check covers Tor's listener
        relay = map (module: succeeds { imports = [ tor module ]; services.bitcoind.enable = true; }
          [ "services" "bitcoind" "proxy" ]) [ {} { nix-bitcoin.netns-isolation.enable = true; } ];
        # Binding its TCP port itself, Tor must listen on `socksListenAddress`
        listeners = map (module: succeeds {
          imports = [ tor module ];
          services.bitcoind.enable = true;
          services.tor.client.socksListenAddress.unix = null;
        } [ "services" "bitcoind" "proxy" ]) [
          { services.tor.settings.SOCKSPort = lib.mkForce [ { addr = "127.0.0.1"; port = 9150; } ]; }
          { services.tor.settings.SOCKSPort = lib.mkForce [ 0 ]; }
          { services.tor.settings.SOCKSPort = [ 9150 { unix = "/run/tor/socks"; } ]; }
          { services.tor.settings.SOCKSPort = lib.mkForce [ 9050 ]; }
          { services.tor.client.socksListenAddress = lib.mkForce 9150; }
          (direct "0.0.0.0" null)
          # Another spelling of the same address
          (direct "[::1]" "[0:0:0:0:0:0:0:1]")
          # The wildcard address of the client's family
          (direct "127.0.0.2" "0.0.0.0")
          (direct "[::1]" "[::]")
          # An IPv4-mapped IPv6 client address connects over IPv4
          (direct "[::ffff:127.0.0.1]" "127.0.0.1")
          (direct "[::ffff:7f00:1]" "127.0.0.1")
          (direct "[::ffff:127.0.0.1]" "0.0.0.0")
          # Tor fails to bind an IPv4-mapped address (EINVAL) and doesn't start
          (direct "[::ffff:127.0.0.1]" null)
          # A wildcard on another port, IPv6 wildcard for an IPv4 client, another address
          { services.tor.client.socksListenAddress = lib.mkForce { addr = "127.0.0.2"; port = 19150; unix = null; };
            services.tor.settings.SOCKSPort = lib.mkForce [ { addr = "0.0.0.0"; port = 19151; } ]; }
          (direct "127.0.0.1" "[::]")
          (direct "[::ffff:127.0.0.1]" "[::]")
          (direct "127.0.0.2" "127.0.0.1")
          # Without SOCKSPort entries, NixOS writes no SocksPort line, and Tor
          # listens on 127.0.0.1:9050 only
          { services.tor.settings.SOCKSPort = lib.mkForce []; }
          { services.tor.settings.SOCKSPort = lib.mkForce []; services.tor.client.socksListenAddress.port = 9150; }
          { services.tor.settings.SOCKSPort = lib.mkForce [];
            services.tor.client.socksListenAddress = lib.mkForce { addr = "[::1]"; port = 9050; unix = null; }; }
          # SocksPort lines from other keys, which Tor reads ignoring case and
          # as a prefix of the option name, also as the alias __SocksPort
          (freeform 9050 { SocksPort = "127.0.0.1:9150"; })
          (freeform 9150 { SocksPort = "127.0.0.1:9150"; })
          (freeform 9150 { socksport = " 9150 IsolateDestAddr"; })
          (freeform 9150 { SocksPor = [ "unix:/run/tor/socks" "0.0.0.0:9150" ]; })
          (freeform 9150 { __SocksPort = 9150; })
          (freeform 9150 { "+SocksPort" = "+09150"; })
          # Tor ends a value at `#`. bitcoinix doesn't read quoted values.
          (freeform 9150 { SocksPort = "9150 # comment"; })
          (freeform 9150 { SocksPort = "\"9150\""; })
          { imports = [ (freeform 9150 {}) ];
            services.tor.relay.onionServices.test = { path = "/var/lib/tor/onion/test"; settings.SocksPort = "9150"; }; }
          # A host name, which bitcoinix doesn't resolve, and a port that Tor picks
          (freeform 9150 { SocksPort = "localhost:9150"; })
          (freeform 9150 { SocksPort = "auto"; })
          # "/SocksPort" clears the line of "+SocksPort", which sorts before it.
          # Without a SocksPort line, Tor listens on 127.0.0.1:9050.
          (freeform 9150 { "+SocksPort" = "9150"; "/SocksPort" = "1"; })
          (freeform 9050 { "+SocksPort" = "9150"; "/SocksPort" = "1"; })
          # An empty list writes no line, so it clears nothing
          (freeform 9150 { "+SocksPort" = "9150"; "/SocksPort" = []; })
          # Tor takes "SocksP" as SocksPolicy, and an empty value isn't a line
          (freeform 9150 { SocksP = "9150"; })
          (freeform 9150 { SocksPort = [ "" ]; })
          (freeform 9050 { SocksPort = [ "" ]; })
          # bitcoinix can't check the SocksPort lines of an included file, which
          # Tor reads also with a leading `+`. An empty list writes no line.
          { services.tor.settings."%include" = "/etc/tor/socks.conf"; }
          { services.tor.settings."+%include" = "/etc/tor/socks.conf"; }
          { services.tor.relay.onionServices.test = {
              path = "/var/lib/tor/onion/test"; settings."%include" = "/etc/tor/socks.conf"; }; }
          { services.tor.settings."%include" = []; }
          # A value that bitcoinix can't read next to the client's line: Tor
          # refuses some of them, and resolves a host name
          { services.tor.settings.SocksPort = "127.0.0.1:90x50"; }
          { services.tor.settings.SocksPort = "localhost:9051"; }
          { services.tor.settings.SOCKSPort = [ { addr = "127.0.0.1"; port = 0; } ]; }
          (freeform 9050 { SocksPort = "UNIX:/run/tor/socks"; __SocksPort = 9050; })
          (freeform 9050 { SocksPort = "9050 \\\n"; })
          (freeform 9050 { SocksPort = "9050\nSocksPort 0"; })
          # Tor refuses port 0 next to a SocksPort that listens, also a socket,
          # unless a line starting with `/` cleared it
          { services.tor.settings.SOCKSPort = [ 0 ]; }
          { services.tor.settings.SocksPort = false; }
          (freeform 9050 { SocksPort = "0"; __SocksPort = "9050"; })
          (freeform 9050 { "+SocksPort" = "0"; "/SocksPort" = "1"; __SocksPort = "9050"; })
          # Sockets and ports that Tor picks listen next to the client's line
          (freeform 9150 { SocksPort = [ "unix:/run/tor@x/socks" "9150" ]; })
          (freeform 9050 { SocksPort = "127.0.0.1:auto"; __SocksPort = 9050; })
          # Tor only warns about flags it doesn't know, and a value ends at the
          # newline, without trailing whitespace
          (freeform 9050 { SocksPort = "9050 SessionGroup=+1 Foo-Bar.baz"; })
          (freeform 9050 { SocksPort = "9050 IsolateDestAddr\n"; })
          (freeform 9050 { SocksPort = "9050 IsolateDestAddr\r\n"; })
          # Flags that Tor refuses: an invalid or second SessionGroup, a flag for
          # sockets on a TCP port, IPv4 and IPv6 traffic off with DNS requests on,
          # and KeepAliveIsolateSOCKSAuth without IsolateSOCKSAuth
          (freeform 9050 { SocksPort = "9050 SessionGroup=x"; })
          (freeform 9050 { SocksPort = "9050 SessionGroup=1 sessiongroup=2"; })
          (freeform 9050 { SocksPort = "9050 GroupWritable"; })
          { services.tor.settings.SOCKSPort = [ { unix = "/run/tor/socks"; GroupWritable = true; } ]; }
          (freeform 9050 { SOCKSPort = lib.mkForce [ { port = 9050; GroupWritable = true; } ]; })
          (freeform 9050 { SocksPort = "9050 NoIPv4Traffic NoIPv6Traffic"; })
          (freeform 9050 { SocksPort = "9050 OnionTrafficOnly"; })
          (freeform 9050 { SocksPort = "9050 NoIsolateSOCKSAuths KeepAliveIsolateSOCKSAuth"; })
          (freeform 9050 { SocksPort = "9050 SessionGroup=2147483647 KeepAliveIsolateSOCKSAuth"; })
          # Quotes and backslashes after `#`, or quotes in a flag, which Tor doesn't know
          (freeform 9050 { SocksPort = "9050 IsolateDestAddr # listener for \"node 1\""; })
          (freeform 9050 { SocksPort = "9050 # node 1\\"; })
          (freeform 9050 { SocksPort = "9050 node\"1\""; })
          # NixOS joins a socket's flags with spaces, and Tor splits the line at
          # whitespace and ends it at `#`, so flags in one string or in several
          # write the same line
          (unixFlags [ "SessionGroup=1 IsolateDestAddr" ])
          (unixFlags [ "SessionGroup=1" "IsolateDestAddr" ])
          (unixFlags [ "NoIPv4Traffic NoIPv6Traffic" ])
          (unixFlags [ "NoIPv4Traffic" "NoIPv6Traffic" ])
          (unixFlags [ "#" "SessionGroup=x" ])
          # Tor refuses a value for SocksPortLines, also from another key, also
          # when a line clears SocksPort or SocksPortLines, and skips an empty one
          { services.tor.settings.SocksPortLines = "9150"; }
          { services.tor.settings.SocksPortL = [ "9050" ]; }
          { services.tor.relay.onionServices.test = {
              path = "/var/lib/tor/onion/test"; settings."+SocksPortLines" = "9150"; }; }
          { services.tor.settings = { "+SocksPortLines" = "9150"; "/SocksPort" = "1"; SocksPort = "9050"; }; }
          { services.tor.settings = { "+SocksPortLines" = "9150"; "/SocksPortLines" = "1"; SocksPort = "9050"; }; }
          { services.tor.settings.SocksPortLines = [ "" " " "# 9150" "\"\" # 9150" ]; }
          # "/SocksPortLines" clears SocksPort. Without a SocksPort line, Tor
          # listens on 127.0.0.1:9050.
          (freeform 9050 { "+SocksPort" = "9150"; "/SocksPortLines" = "1"; })
          (freeform 9150 { "+SocksPort" = "9150"; "/SocksPortLines" = "1"; })
          # Tor takes a backslash as it is unless it continues the line
          { services.tor.settings.SOCKSPort = [ { unix = "/run/tor/a\\b"; } ]; }
          (freeform 9050 { SocksPort = "9050 Foo\\Bar"; })
          (freeform 9050 { SocksPort = "9050 IsolateDestAddr \\"; })
          # Tor drops every CR before it reads the torrc, also in keys, so a
          # backslash before CRLF continues the line
          (freeform 9050 { SocksPort = [ "9150 \\\r" "9050\r" ]; })
          (freeform 9150 { SocksPort = "91\r50"; })
          (freeform 9150 { "Socks\rPort" = "9150"; })
          { services.tor.settings."%incl\rude" = "/etc/tor/socks.conf"; }
          # A continued line takes in the next line, whatever its key, also when
          # a later line clears it, unless a `#` comes before the backslash
          (freeform 9050 { "+SocksPort" = "0 \\"; "/SocksPort" = "1"; SocksPort = "9050\n"; })
          (freeform 9150 { "+ContactInfo" = "x \\"; "+SocksPort" = "9150"; })
          (freeform 9150 { "+ContactInfo" = "x # \\"; "+SocksPort" = "9150"; })
          { services.tor.relay.onionServices.test = { path = "/var/lib/tor/onion/test\\"; map = [ 80 ]; }; }
          # Each line of a value counts, and a value that NixOS writes from an
          # attribute set counts by its strings
          (freeform 9150 { "+ContactInfo" = "x # c\nContactInfo y \\"; "+SocksPort" = "9150"; })
          { services.tor.settings.ServerTransportPlugin = { transports = [ "obfs4" ]; exec = "/x \\"; }; }
          { services.tor.settings.ServerTransportPlugin = { transports = [ "obfs4" ]; exec = "/x"; }; }
          # NixOS writes no value for ServerTransportPlugin without transports
          # and doesn't read `exec` then
          { services.tor.settings.ServerTransportPlugin.transports = []; }
        ];
        btcpayWrongListener = (builtins.tryEval (builtins.deepSeq (btcpaySocks {
          imports = [ tor ];
          services.tor.client.socksListenAddress.unix = null;
          services.tor.settings.SOCKSPort = lib.mkForce [ 9150 ];
        }) true)).success;
        btcpayFreeformListener = btcpaySocks {
          imports = [ tor ];
          services.tor.client.socksListenAddress = { port = 9150; unix = null; };
          services.tor.settings = { SOCKSPort = lib.mkForce []; SocksPort = "127.0.0.1:9150"; };
        };
      };
      expected = {
        btcpayWithoutClient = [ "socksendpoint=127.0.0.1:1" ];
        btcpayTorServiceOnly = [ "socksendpoint=127.0.0.1:1" ];
        btcpay = [ "socksendpoint=127.0.0.1:9050" ];
        btcpayNetns = [ "socksendpoint=169.254.1.10:9050" ];
        btcpayNetnsWithoutClient = [ "socksendpoint=127.0.0.1:1" ];
        withoutClient = lib.replicate 7 false;
        torServiceOnly = lib.replicate 7 false;
        clientOnly = lib.replicate 7 false;
        withClient = lib.replicate 7 true;
        explicit = lib.replicate 6 true;
        clbossTorify = [ true true ];
        lndDefaultSocks = [ true true true true ];
        clbossIPv6Proxy = false;
        relay = [ true true ];
        listeners = [ false false true true true true true true true true true true false false false false false true false false
          false true true true true true true false true false false false true true false false true
          false false false true false false false false false false false false false true true true true true true
          false false false true false false true false true true true true
          true true false false true false false false false false true true false true true false
          false true true false false false true false false false true true ];
        btcpayWrongListener = false;
        btcpayFreeformListener = [ "socksendpoint=127.0.0.1:9150" ];
      };
    };
    testBitcoindNetworkOptions = let
      evalField = path: value: (builtins.tryEval (builtins.deepSeq
        (lib.getAttrFromPath path (evaluate (lib.setAttrByPath path value))) true)).success;
      allowip = evalField [ "services" "bitcoind" "rpc" "allowip" ];
      addnodes = evalField [ "services" "bitcoind" "addnodes" ];
      proxy = evalField [ "services" "bitcoind" "proxy" ];
    in {
      expr = {
        allowip = map allowip [
          [ "127.0.0.1" "192.0.2.0/24" "::1" "2001:db8::/64" ]
          [ "localhost" ]
          [ "192.0.2.0/255.255.255.0" ]
          [ "192.0.2.1 192.0.2.2" ]
        ];
        addnodes = map addnodes [
          [ "127.0.0.1" "127.0.0.1:8333" "::1" "[::1]" "[::1]:8333" "ecoc5q34tmbq54wl.onion" "node.example:8333" ]
          [ "1:2:3:4:5:6:7:8:8333" ]
          [ "bad host" ]
          [ "node.example:0" ]
        ];
        # bitcoind.proxy keeps upstream syntax support (e.g. unix sockets and =network)
        proxy = map proxy [ null "127.0.0.1:9050" "[::1]:9050" "unix:/run/tor/socks=onion" ];
      };
      expected = {
        allowip = [ true false false false ];
        addnodes = [ true false false false ];
        proxy = [ true true true true ];
      };
    };
    testBitcoindI2PPeers = let
      hash = lib.concatStrings (lib.replicate 51 "a");
      peer = "${hash}q.b32.i2p";
      values = [ peer "${peer}:0" "${lib.toUpper peer}:0" "${peer}:8333"
        "${hash}b.b32.i2p:0" "${hash}.b32.i2p:0" "${hash}qq.b32.i2p:0"
        "${hash}0.b32.i2p:0" "node.i2p:0" "node.example:0" "127.0.0.1:0" "[::1]:0" ];
      accepts = value: (builtins.tryEval (builtins.deepSeq
        (evaluate { services.bitcoind.addnodes = [ value ]; }).services.bitcoind.addnodes true)).success;
    in {
      expr = map accepts values;
      expected = [ true true true true false false false false false false false false ];
    };
    testUnbeholdenWalletNetworkOptions = let
      evalField = field: value: (builtins.tryEval (builtins.deepSeq
        (evaluate { services.unbeholden-wallet.${field} = value; }).services.unbeholden-wallet.${field}
        true)).success;
    in {
      expr = {
        allowedHosts = map (evalField "allowedHosts") [
          [ "wallet.example.com" "localhost" ]
          [ "wallet.example.com:8443" ]
          [ "127.0.0.1" ]
        ];
        allowedClients = map (evalField "allowedClients") [
          [ "192.0.2.10" "192.0.2.0/24" "2001:db8::/64" "any" "localhost" "link-local" "multicast" ]
          [ "192.0.2.1 192.0.2.2" ]
          [ "proxy.example.com" ]
        ];
      };
      expected = {
        allowedHosts = [ true false false ];
        allowedClients = [ true false false ];
      };
    };
    testIpv6Listeners = let
      cfg = ipv6Listeners;
      readStore = suffix: text: builtins.readFile (storePathIn suffix text);
      electrsExec = cfg.systemd.services.electrs.serviceConfig.ExecStart.text;
    in {
      expr = {
        bitcoind = lib.hasInfix "bind=[::1]:8333\n" (readStore "-bitcoin.conf" cfg.systemd.services.bitcoind.preStart)
          && lib.hasInfix "rpcbind=::1\n" (readStore "-bitcoin.conf" cfg.systemd.services.bitcoind.preStart)
          && lib.hasInfix "rpcconnect=::1\n" (readStore "-bitcoin.conf" cfg.systemd.services.bitcoind.preStart);
        electrs = lib.hasInfix ''"--electrum-rpc-addr=[::]:50001"'' electrsExec
          && lib.hasInfix ''"--monitoring-addr=[::]:4224"'' electrsExec
          && lib.hasInfix ''"--daemon-rpc-addr=[::1]:8332"'' electrsExec;
        fulcrum = lib.hasInfix "tcp = [::1]:50002\n" (readStore "-fulcrum.conf" cfg.systemd.services.fulcrum.preStart);
        mempoolFrontend = (lib.head cfg.services.nginx.virtualHosts.mempool.listen).addr;
        mempoolBackendHost = cfg.services.mempool.settings.CORE_RPC.HOST;
        mempoolBackendElectrum = cfg.services.mempool.settings.ELECTRUM.HOST;
        mempoolBackendListen = cfg.services.mempool.address;
        backupsAllow = cfg.systemd.services.bitcoind-wallet-backup.serviceConfig.IPAddressAllow;
      };
      expected = {
        bitcoind = true;
        electrs = true;
        fulcrum = true;
        mempoolFrontend = "[::1]";
        mempoolBackendHost = "::1";
        mempoolBackendElectrum = "::1";
        mempoolBackendListen = "::1";
        backupsAllow = [ "localhost" "::1" ];
      };
    };
    testIpv6Endpoints = let
      # clnrest needs the host in brackets, bash's /dev/tcp needs it without,
      # and Tor's target needs a connectable address in brackets
      clnrest = address: host: with (evaluate {
        services.clightning = {
          enable = true;
          plugins.clnrest = { enable = true; inherit address; lnconnect = { enable = true; onion = true; }; };
        };
      }); [
        (lib.hasInfix "clnrest-host=${host}\n" services.clightning.pluginsConfig)
        (lib.hasInfix "/dev/tcp/::1/3010;" systemd.services.clightning.postStart)
        ((lib.head services.tor.relay.onionServices.clnrest.map).target.addr == "[::1]")
      ];
      zmqRefused = bitcoind: lib.any (lib.hasPrefix "lnd's ZMQ client can't use an IPv6 address")
        (failedAssertions (evaluate { services.bitcoind = bitcoind; services.lnd.enable = true; }));
    in {
      expr = with ipv6; [
        (lib.hasInfix "server=https://[::1]:8080/;" (toString systemd.services.btcpayserver.serviceConfig.ExecStart))
        (lib.head services.tor.relay.onionServices.lnd.map).target.addr
      ] ++ clnrest "::1" "[::1]" ++ clnrest "[::1]" "[::1]" ++ clnrest "::" "[::]" ++ clnrest "[::]" "[::]"
        ++ map zmqRefused [
          {}
          { rpc.address = "0.0.0.0"; }
          { rpc.address = "::1"; zmqpubrawblock = "tcp://127.0.0.1:28332"; zmqpubrawtx = "tcp://127.0.0.1:28333"; }
          { rpc.address = "::1"; }
          { rpc.address = "[::]"; }
          { rpc.address = "fd00::2"; }
          { zmqpubrawblock = "tcp://[::1]:28332"; }
          { zmqpubrawtx = "tcp://::1:28333"; }
        ];
      expected = [ true "[::1]" ]
        ++ lib.concatLists (lib.replicate 4 [ true true true ])
        ++ [ false false false true true true true true ];
    };
    testAddressWithPort = {
      expr = map (address: base.config.nix-bitcoin.lib.addressWithPort address 3010)
        [ "::1" "127.0.0.1" "::" "0.0.0.0" "[::1]" "[::]" "0:0::0.0.0.0" "fe80::1%eth0" ];
      expected = [
        "[::1]:3010" "127.0.0.1:3010" "[::1]:3010" "127.0.0.1:3010" "[::1]:3010" "[::1]:3010" "[::1]:3010" "[fe80::1%eth0]:3010"
      ];
    };
    testLndRejectsMalformedRpcAddress = {
      expr = lib.all (rpcAddress: !(builtins.tryEval (evaluate {
        services.lnd = { enable = true; inherit rpcAddress; };
      }).services.lnd.rpcEndpoint).success) [
        "" "[" "]" "[]" "[::1" "::1]" "[[::1]]" "a[b]c"
        " " "[ ]" "127.0.0.1 " "\t::1" "a\nb" "a\rb"
        (builtins.fromJSON ''"\u00a0"'') (builtins.fromJSON ''"[\u2003]"'')
      ];
      expected = true;
    };
    testLndEmptyRpcHostNotice = let
      notice = enable: rpcAddress: hasNotice "An empty LND RPC host" {
        services.lnd = { inherit enable rpcAddress; };
      };
    in {
      expr = [ (notice true "") (notice true "[]") (notice true "::") (notice false "") ];
      expected = [ true true false false ];
    };
    testLndconnectKeepsLocalAddresses = {
      expr = getRestAddresses localLightning;
      expected = [ "127.0.0.1" "127.0.0.1" ];
    };
    testLndconnectKeepsCustomAddresses = {
      expr = getRestAddresses customLightning;
      expected = [ "10.0.0.2" "10.0.0.3" ];
    };
    testLndAnnouncesOnionPort = {
      expr = map lndAddressSuffix [
        { nix-bitcoin.onionServices.lnd.public = true; }
        { nix-bitcoin.onionServices.lnd = { public = true; externalPort = 9735; }; }
        # Another mapping before lnd's peer port
        {
          nix-bitcoin.onionServices.lnd.public = true;
          services.tor.relay.onionServices.lnd.map = lib.mkBefore [ { port = 8443; target.port = 8080; } ];
        }
        # A custom address may carry its own port
        { services.lnd.getPublicAddressCmd = "echo 203.0.113.10:19735"; }
      ];
      expected = [ ":9736" ":9735" ":9736" "" ];
    };
    # Another mapping before clightning's peer port
    testClightningAnnouncesPeerOnionPort = {
      expr = lib.hasInfix ''"announce-addr=$publicAddress:9999"'' (evaluate {
        services.clightning.enable = true;
        nix-bitcoin.onionServices.clightning = { public = true; externalPort = 9999; };
        services.tor.relay.onionServices.clightning.map = lib.mkBefore [ { port = 8443; target.port = 8080; } ];
      }).systemd.services.clightning.preStart;
      expected = true;
    };
    # Before 0.2.1, bitcoind, lnd and clightning used the output of a failed custom
    # command. Without their onion address, they already failed later.
    testVersioningPublicAddressCommandMustSucceed = let
      phrase = name: "${name} now fails to start when `services.${name}.getPublicAddressCmd` fails";
      custom = "echo 203.0.113.10";
      lndCustom = {
        services.lnd = { enable = true; getPublicAddressCmd = custom; };
      };
    in {
      expr = {
        # lnd also failed without its onion address before, after it opened the wallet
        lndOnion = hasNoticeAt "0.2.0" (phrase "lnd") {
          services.lnd.enable = true;
          nix-bitcoin.onionServices.lnd.public = true;
        };
        lndCustom = hasNoticeAt "0.2.0" (phrase "lnd") lndCustom;
        lndNoAddress = hasNoticeAt "0.2.0" (phrase "lnd") { services.lnd.enable = true; };
        bitcoindCustom = hasNoticeAt "0.2.0" (phrase "bitcoind") {
          services.bitcoind = { enable = true; getPublicAddressCmd = custom; };
        };
        bitcoindOnion = hasNoticeAt "0.2.0" (phrase "bitcoind") {
          services.bitcoind.enable = true;
          nix-bitcoin.onionServices.bitcoind.public = true;
        };
        clightningCustom = hasNoticeAt "0.2.0" (phrase "clightning") {
          services.clightning = { enable = true; getPublicAddressCmd = custom; };
        };
        clightningOnion = hasNoticeAt "0.2.0" (phrase "clightning") {
          services.clightning.enable = true;
          nix-bitcoin.onionServices.clightning.public = true;
        };
        # A custom command also replaces the onion command
        bitcoindOnionAndCustom = hasNoticeAt "0.2.0" (phrase "bitcoind") {
          services.bitcoind = { enable = true; getPublicAddressCmd = lib.mkForce custom; };
          nix-bitcoin.onionServices.bitcoind.public = true;
        };
        lndDisabled = hasNoticeAt "0.2.0" (phrase "lnd") {
          nix-bitcoin.onionServices.lnd.public = true;
        };
        acknowledged = hasNoticeAt "0.2.1" (phrase "lnd") {
          imports = [ lndCustom ];
          nix-bitcoin.versioning.releasedVersion = "0.2.1";
        };
      };
      expected = {
        lndOnion = false; lndCustom = true; lndNoAddress = false; bitcoindCustom = true;
        bitcoindOnion = false; clightningCustom = true; clightningOnion = false;
        bitcoindOnionAndCustom = true; lndDisabled = false; acknowledged = false;
      };
    };
    # The address is read before preStart builds and writes the config, see
    # `publicAddressRead` for what the read does
    testPublicAddressReadFirst = let
      cmd = "echo 203.0.113.10";
      readsFirst = name: let
        config = evaluate { services.${name} = { enable = true; getPublicAddressCmd = cmd; }; };
        parts = lib.splitString (config.nix-bitcoin.lib.readPublicAddress name cmd)
          config.systemd.services.${name}.preStart;
        before = lib.head parts;
      # Not inside `conf=$(...)`, where `set -e` doesn't catch a failure either
      in lib.length parts == 2 && !lib.hasInfix "$(" before && !lib.hasInfix "install " before
        && lib.hasInfix "$publicAddress" (lib.last parts);
    in {
      expr = map readsFirst [ "bitcoind" "lnd" "clightning" ];
      expected = [ true true true ];
    };
    testNetnsRESTAllowed = { expr = failedAssertions netns; expected = []; };
    testUnbeholdenWalletRejectsAllowedClientsWithNetns = {
      expr = map (lib.hasInfix "allowedClients` is not supported with netns-isolation")
        (failedAssertions (evaluate {
          services.unbeholden-wallet = { enable = true; allowedClients = [ "192.0.2.1" ]; };
          nix-bitcoin.netns-isolation.enable = true;
        }));
      expected = [ true ];
    };
    testBitcoindListenerHosts = let
      check = remote: settings: failedAssertions (evaluate {
        imports = lib.optional remote ../modules/presets/bitcoind-remote.nix;
        services.bitcoind = { enable = true; } // settings;
      });
      peerError = "services.bitcoind.address must be a numeric IP address when a local bitcoind listens for peers. Host names are supported with the bitcoind-remote.nix preset.";
      rpcError = "services.bitcoind.rpc.address must be a numeric IP address for a local bitcoind RPC listener. Host names are supported with the bitcoind-remote.nix preset.";
    in {
      expr = {
        peer = check false { listen = true; address = "localhost"; };
        whitebind = check false { listenWhitelisted = true; address = "localhost"; };
        rpc = check false { rpc.address = "localhost"; };
        unusedPeer = check false { address = "localhost"; };
        numeric = map (address: check false { listen = true; inherit address; rpc.address = address; })
          [ "127.0.0.1" "::1" "[::1]" ];
        remote = check true { listen = true; address = "peer.example"; rpc.address = "rpc.example"; };
      };
      expected = {
        peer = [ peerError ]; whitebind = [ peerError ]; rpc = [ rpcError ];
        unusedPeer = []; numeric = [ [] [] [] ]; remote = [];
      };
    };
    testBitcoindRemoteRejectsNetns = {
      expr = map (module: failedAssertions (evaluate {
        imports = [ ../modules/presets/bitcoind-remote.nix module ];
        services.bitcoind.enable = true;
      })) [ {} { nix-bitcoin.netns-isolation.enable = true; } ];
      expected = [ [] [ "The `bitcoind-remote.nix` preset is not compatible with `netns-isolation`." ] ];
    };
    testNetnsRejectsNftables = {
      expr = map (lib.hasInfix "uses the iptables backend") (failedAssertions netnsNftables);
      expected = [ true ];
    };
    testNetnsRejectsNftablesWithIptablesBackend = {
      expr = map (lib.hasInfix "uses the iptables backend") (failedAssertions netnsNftablesIptablesBackend);
      expected = [ true ];
    };
    testNetnsAllowsNftablesWithIptablesPackage = {
      expr = failedAssertions netnsNftablesIptablesPackage;
      expected = [];
    };
    testNetnsRejectsNftablesRuleset = {
      expr = map (lib.hasInfix "`networking.nftables.flushRuleset` deletes them")
        (failedAssertions netnsNftablesRuleset);
      expected = [ true ];
    };
    testNetnsRejectsNftablesOldStateVersion = {
      expr = map (lib.hasInfix "`networking.nftables.flushRuleset` deletes them")
        (failedAssertions netnsNftablesOldStateVersion);
      expected = [ true ];
    };
    testNetnsAllowsNftablesTables = {
      expr = failedAssertions netnsNftablesTables;
      expected = [];
    };
    # iptables-nft keeps the bridge's NAT rule in `ip nat`, the forwarding
    # rules in `ip filter` and the host firewall in `ip filter` and `ip6 filter`
    testNetnsRejectsNftablesIptablesTables = {
      expr = map (table:
        map (lib.hasInfix "`networking.nftables.tables` replaces ${table.family} ${table.name} whenever")
          (failedAssertions (netnsNftablesTable table))
      ) [
        { family = "ip"; name = "nat"; }
        { family = "ip"; name = "filter"; }
        { family = "ip6"; name = "filter"; }
        { family = "ip6"; name = "nat"; }
        { family = "inet"; name = "filter"; }
        { family = "ip"; name = "nat"; module = noFirewall; }
        { family = "ip6"; name = "filter"; module = noFirewall; }
        { family = "ip6"; name = "filter"; module = noIPv6; }
        { family = "ip"; name = "nat"; module = legacyFirewallPath; }
      ];
      expected = [ [ true ] [ true ] [ true ] [] [] [ true ] [] [] [ true ] ];
    };
    # nb-netns-forward keeps its rules in `ip filter` with the iptables of the
    # bridge, also when the host firewall is off or runs iptables-legacy
    testNetnsRejectsNftablesFilterTableForForwardRules = {
      expr = map (module:
        map (lib.hasInfix "`networking.nftables.tables` replaces ip filter whenever")
          (failedAssertions (netnsNftablesTable { family = "ip"; name = "filter"; inherit module; }))
      ) [
        noFirewall
        legacyFirewallPath
        noForwardRules
        { imports = [ noFirewall noForwardRules ]; }
        { imports = [ legacyFirewallPath noForwardRules ]; }
        { networking.firewall.package = lib.mkForce pkgs.iptables-legacy; }
        { imports = [ noFirewall ]; networking.firewall.package = lib.mkForce pkgs.iptables-legacy; }
      ];
      expected = [ [ true ] [ true ] [ true ] [] [] [] [] ];
    };
    # The host firewall keeps its reverse path check in `ip mangle` and
    # `ip6 mangle`, unless `checkReversePath` is false
    testNetnsRejectsNftablesMangleTables = {
      expr = map (table:
        map (lib.hasInfix "`networking.nftables.tables` replaces ${table.family} ${table.name} whenever")
          (failedAssertions (netnsNftablesTable table))
      ) [
        { family = "ip"; name = "mangle"; }
        { family = "ip6"; name = "mangle"; }
        { family = "ip"; name = "mangle"; module = strictReversePath; }
        { family = "ip"; name = "mangle"; module.networking.firewall.checkReversePath = true; }
        { family = "ip"; name = "mangle"; module = noReversePath; }
        { family = "ip6"; name = "mangle"; module = noReversePath; }
        { family = "ip6"; name = "mangle"; module = noIPv6; }
        { family = "ip"; name = "mangle"; module = noFirewall; }
        { family = "ip"; name = "mangle"; module = legacyFirewallPath; }
        { family = "ip"; name = "mangle"; module.networking.firewall.package = lib.mkForce pkgs.iptables-legacy; }
      ];
      expected = [ [ true ] [ true ] [ true ] [ true ] [] [] [] [] [] [] ];
    };
    # The message gives the commands that add the deleted rules again, in
    # their boot order. A reload replaces the rules in place.
    testNetnsNftablesRestoresRulesAfterFlush = {
      expr = map (config:
        map (message: lib.head (builtins.match ".* or run (.*), since the first reload .*" message))
          (failedAssertions config)
      ) [
        netnsNftablesRuleset
        (netnsNftablesTable { family = "ip"; name = "nat"; })
        (netnsNftablesTable { family = "ip"; name = "nat"; module = noFirewall; })
        (netnsNftablesTable { family = "ip"; name = "nat"; module = noForwardRules; })
        (netnsNftablesTable { family = "ip"; name = "nat"; module = { imports = [ noFirewall noForwardRules ]; }; })
      ];
      expected = let
        firewall = "`systemctl reload-or-restart firewall.service`";
        forward = "`systemctl reload-or-restart nb-netns-forward.service`";
        bridge = "`systemctl restart nb-netns-bridge.service`";
      in [
        [ "${firewall}, ${forward} and ${bridge} in this order" ]
        [ "${firewall}, ${forward} and ${bridge} in this order" ]
        [ "${forward} and ${bridge} in this order" ]
        [ "${firewall} and ${bridge} in this order" ]
        [ bridge ]
      ];
    };
    testNetnsAllowsNftablesRulesetWithIptablesLegacy = {
      expr = failedAssertions netnsNftablesIptablesLegacyRuleset;
      expected = [];
    };
    testNetnsAllowsNftablesIptablesTableWithIptablesLegacy = {
      expr = failedAssertions netnsNftablesIptablesLegacyTable;
      expected = [];
    };
    testNetnsRejectsNftablesRulesetWithIptablesOnFirewallPath = {
      expr = map (lib.hasInfix "`networking.nftables.flushRuleset` deletes them")
        (failedAssertions netnsNftablesIptablesOnFirewallPathRuleset);
      expected = [ true ];
    };
    testNetnsRejectsNftablesRulesetWithWrappedIptables = {
      expr = map (lib.hasInfix "`networking.nftables.flushRuleset` deletes them")
        (failedAssertions netnsNftablesWrappedIptablesRuleset);
      expected = [ true ];
    };
    # The bridge keeps its NAT rule in the ruleset, also when the host firewall
    # is off or runs iptables-legacy
    testNetnsRejectsNftablesRulesetForBridge = {
      expr = map (module:
        map (lib.hasInfix "`networking.nftables.flushRuleset` deletes them")
          (failedAssertions (evaluate {
            imports = [ netnsNftablesIptables module ];
            networking.nftables.ruleset = "table inet extra { }";
          }))
      ) [
        noFirewall
        legacyFirewallPath
        # A wrapper around iptables-nft
        {
          imports = [ legacyFirewallPath ];
          networking.firewall.package = lib.mkForce
            (pkgs.symlinkJoin { name = "fw-tools"; paths = [ pkgs.iptables ]; });
        }
      ];
      expected = [ [ true ] [ true ] [ true ] ];
    };
    # Every entry the modules define, enabled or not, has its own id. The
    # assertion only checks enabled entries, so this checks all of them.
    testNetnsIdsAreUnique = let
      inherit (netns.nix-bitcoin.netns-isolation) services;
    in {
      expr = lib.filterAttrs (_: names: lib.length names > 1)
        (lib.groupBy (name: toString services.${name}.id) (lib.attrNames services));
      expected = {};
    };
    # A node whose own entries have the ids of disabled module entries, as
    # existing nodes may when a new service takes an id, still evaluates
    testNetnsAllowsIdsOfDisabledEntries = let
      withIds = ids: failedAssertions (evaluate {
        imports = [ netnsBitcoind ];
        options.services.custom.enable = lib.mkEnableOption "a custom service";
        config = {
          services.custom.enable = true;
          nix-bitcoin.netns-isolation.services = {
            bitcoind.id = lib.mkForce ids.bitcoind;
            custom.id = ids.custom;
          };
        };
      });
    in {
      expr = map withIds disabledEntryIds;
      expected = map (_: []) disabledEntryIds;
    };
    testNetnsRejectsSharedIds = let
      sharedIds = module: builtins.filter (lib.hasInfix "must have unique ids")
        (failedAssertions (evaluate { imports = [ netnsBitcoind module ]; }));
    in {
      expr = map (c: sharedIds c.module) sharedIdCases;
      expected = map (c: [ "`nix-bitcoin.netns-isolation.services` entries must have unique ids. Shared ids: ${c.shared}. Give each entry its own `id`." ]) sharedIdCases;
    };
    testNetnsRejectsDeclaredForwarding = {
      expr = map netnsRejectsForwarding [
        {}
        { networking.nat.enable = true; }
        { services.tailscale = { enable = true; useRoutingFeatures = "server"; }; }
        { boot.kernel.sysctl."net.ipv4.conf.all.forwarding" = 1; }
        { boot.kernel.sysctl."net.ipv4.conf.all.forwarding" = "1"; }
        { boot.kernel.sysctl."net.ipv4.conf.all.forwarding" = 2; }
        { boot.kernel.sysctl."net.ipv4.conf.all.forwarding" = false; }
        { boot.kernel.sysctl."net.ipv4.conf.all.forwarding" = "0"; }
        {
          networking.nat.enable = true;
          nix-bitcoin.netns-isolation.restrictForwarding = false;
        }
      ];
      expected = [ false true true true true true false false false ];
    };
    # The forwarding rules have a unit of their own, which exists only with
    # `restrictForwarding`
    testNetnsForwardRules = {
      expr = map (module: let
        services = (evaluate { imports = [ module ]; }).systemd.services;
      in {
        drops = lib.hasInfix "-A nb-netns-forward -j DROP" (services.nb-netns-forward.script or "");
        bridge = services ? nb-netns-bridge;
      }) [
        netnsBitcoind
        { imports = [ netnsBitcoind ]; nix-bitcoin.netns-isolation.restrictForwarding = false; }
        { services.bitcoind.enable = true; }
      ];
      expected = [
        { drops = true; bridge = true; }
        { drops = false; bridge = true; }
        { drops = false; bridge = false; }
      ];
    };
    # Namespace teardown runs in ExecStopPost so a failed start still cleans up,
    # and the service restarts whenever either netns script changes
    testNetnsFailedStartCleanup = let
      unit = netns.systemd.services.netns-bitcoind;
      triggers = map toString netns.systemd.services.bitcoind.restartTriggers;
      execStart = map toString (lib.toList (unit.serviceConfig.ExecStart or []));
      execStop = map toString (lib.toList (unit.serviceConfig.ExecStop or []));
      execStopPost = map toString (lib.toList (unit.serviceConfig.ExecStopPost or []));
    in {
      expr = {
        hasPreStop = unit.preStop != "";
        hasExecStop = execStop != [];
        hasExecStopPost = execStopPost != [];
        triggersOnStart = execStart != [] && lib.all (cmd: builtins.elem cmd triggers) execStart;
        triggersOnStop = execStopPost != [] && lib.all (cmd: builtins.elem cmd triggers) execStopPost;
      };
      expected = {
        hasPreStop = false;
        hasExecStop = false;
        hasExecStopPost = true;
        triggersOnStart = true;
        triggersOnStop = true;
      };
    };
    testWireguardRejectsNftablesWithIptablesBackend = {
      expr = map (lib.hasInfix "need `iptables` on the firewall service's PATH")
        (failedAssertions wireguardNftablesIptablesBackend);
      expected = [ true ];
    };
    testWireguardAllowsNftablesWithIptablesPackage = {
      expr = failedAssertions wireguardNftablesIptablesPackage;
      expected = [];
    };
    testWireguardAllowsNftablesWithIptablesExtraPackage = {
      expr = failedAssertions wireguardNftablesIptablesExtraPackage;
      expected = [];
    };
    testWireguardRejectsNftablesRuleset = {
      expr = map (lib.hasInfix "`networking.nftables.flushRuleset` deletes them")
        (failedAssertions wireguardNftablesRuleset);
      expected = [ true ];
    };
    testWireguardRejectsNftablesOldStateVersion = {
      expr = map (lib.hasInfix "`networking.nftables.flushRuleset` deletes them")
        (failedAssertions wireguardNftablesOldStateVersion);
      expected = [ true ];
    };
    testWireguardAllowsNftablesTables = {
      expr = failedAssertions wireguardNftablesTables;
      expected = [];
    };
    testWireguardRejectsNftablesIptablesTable = {
      expr = map (lib.hasInfix "`networking.nftables.tables` replaces ip filter")
        (failedAssertions wireguardNftablesIptablesTable);
      expected = [ true ];
    };
    testWireguardAllowsNftablesRulesetWithIptablesLegacy = {
      expr = failedAssertions wireguardNftablesIptablesLegacyRuleset;
      expected = [];
    };
    testWireguardAllowsNftablesIptablesTableWithIptablesLegacy = {
      expr = failedAssertions wireguardNftablesIptablesLegacyTable;
      expected = [];
    };
    testWireguardAllowsNftablesRulesetWithIptablesLegacyExtraPackage = {
      expr = failedAssertions wireguardNftablesIptablesLegacyExtraPackageRuleset;
      expected = [];
    };
    testWireguardRejectsNftablesRulesetWithIptablesBeforeLegacy = {
      expr = map (lib.hasInfix "`networking.nftables.flushRuleset` deletes them")
        (failedAssertions wireguardNftablesIptablesBeforeLegacyRuleset);
      expected = [ true ];
    };
    testWireguardRejectsNftablesRulesetWithRenamedIptables = {
      expr = map (lib.hasInfix "`networking.nftables.flushRuleset` deletes them")
        (failedAssertions wireguardNftablesRenamedIptablesRuleset);
      expected = [ true ];
    };
    testWireguardAllowsNftablesRulesetWithIptablesAfterLegacy = {
      expr = failedAssertions wireguardNftablesIptablesAfterLegacyRuleset;
      expected = [];
    };
    testWireguardRejectsNftablesRulesetWithRenamedIptablesExtraPackage = {
      expr = map (lib.hasInfix "`networking.nftables.flushRuleset` deletes them")
        (failedAssertions wireguardNftablesRenamedIptablesExtraPackageRuleset);
      expected = [ true ];
    };
    testWireguardRejectsNftablesRulesetWithCustomIptables = {
      expr = map (lib.hasInfix "`networking.nftables.flushRuleset` deletes them")
        (failedAssertions wireguardNftablesCustomIptablesRuleset);
      expected = [ true ];
    };
    testWireguardRejectsNftablesRulesetWithWrappedIptables = {
      expr = map (lib.hasInfix "`networking.nftables.flushRuleset` deletes them")
        (failedAssertions wireguardNftablesWrappedIptablesRuleset);
      expected = [ true ];
    };
    testWireguardRejectsNftablesRulesetWithForcedPath = {
      expr = map (lib.hasInfix "`networking.nftables.flushRuleset` deletes them")
        (failedAssertions wireguardNftablesIptablesForcedPathRuleset);
      expected = [ true ];
    };
    testWireguardEvaluatesWithNullPath = {
      expr = failedAssertions wireguardNullPath;
      expected = [];
    };
    testWireguardRejectsNftablesRulesetWithIptablesOnServicePath = {
      expr = map (lib.hasInfix "`networking.nftables.flushRuleset` deletes them")
        (failedAssertions wireguardNftablesIptablesOnServicePathRuleset);
      expected = [ true ];
    };
    testNetnsRESTAddresses = {
      expr = getRestAddresses netns;
      expected = with netns.nix-bitcoin.netns-isolation.netns; [ lnd.address clightning.address ];
    };
    testNetnsConnectionOrder = let
      config = evaluate {
        services.charge-lnd.enable = true;
        services.electrs.enable = true;
        nix-bitcoin.netns-isolation = {
          enable = true;
          services.electrs.connections = lib.mkForce [ "lnd" "nginx" "bitcoind" "lnd" ];
          services.lnd.connections = [ "electrs" ];
        };
      };
    in {
      expr = config.nix-bitcoin.netns-isolation.netns.electrs.availableNetns;
      expected = [ "lnd" "bitcoind" "lnd" "charge-lnd" "lnd" ];
    };
    testMempoolWaitsForSecrets = {
      expr = with mempool.systemd.services.mempool;
        map (lib.elem "nix-bitcoin-secrets.target") [ wants after ];
      expected = [ true true ];
    };
    # A switch can start a service that is only ordered after the secrets target
    # while setup-secrets runs. The secrets dir is then mode 700, and the service
    # can't read its secrets. So each long-running service also wants the target.
    testServicesWantSecretsTarget = let
      target = "nix-bitcoin-secrets.target";
      # Enables every module that uses the target
      config = evaluate {
        imports = [ ../modules/presets/wireguard.nix ];
        nix-bitcoin = { generateSecrets = true; secretsSetupMethod = lib.mkForce "setup-secrets"; };
        # Ports that don't clash with clightning and electrs
        services.lnd = { enable = true; port = 9736; };
        services.fulcrum = { enable = true; port = 50002; };
        services.clightning = {
          enable = true;
          # Adds clightning-replication-mounts
          replication = { enable = true; encrypt = true; local.directory = "/var/backup/clightning"; };
        };
        services.electrs.enable = true;
        services.rtl = { enable = true; nodes = { lnd.enable = true; clightning.enable = true; }; };
        services.btcpayserver = { enable = true; lightningBackend = "lnd"; };
        services.mempool.enable = true;
        services.charge-lnd.enable = true;
        # Also enables cdk-mintd
        services.orchard.enable = true;
        # Reads the RPC password with the bitcoind chain source
        services.barkd = {
          enable = true; network = "mainnet"; chainSource = "bitcoind"; arkServer = "https://ark.example.com";
        };
        services.unbeholden-lnurl = {
          enable = true;
          settings.addresses.test = { description = "Bitcoinix test"; min_sendable = 1000; max_sendable = 1000000; };
        };
        # With cdk-mintd, adds cdk-mintd-backup
        services.backups.enable = true;
        # Adds tor-socks-proxy
        services.tor = { enable = true; client.enable = true; };
      };
      inherit (config.systemd) services;
      wanted = [
        "barkd" "bitcoind" "btcpayserver" "btcpayserver-admin" "cdk-mintd" "clightning"
        "clightning-replication-mounts" "electrs" "fulcrum" "lnd" "mempool" "nbxplorer" "orchard"
        "rtl" "unbeholden-lnurl" "wireguard-wg-nb" "wireguard-wg-nb-peer-peer0"
      ];
      # These read secrets as another user than root. krops stops setup-secrets, and so
      # the target, and the switch then restarts setup-secrets alone. So they also start
      # after setup-secrets.
      timerReaders = [ "cdk-mintd-backup" "charge-lnd" ];
      # The backup queues the mint's restart behind a long copy. krops can stop the
      # target in between, so the queued start also waits for setup-secrets.
      queuedReaders = [ "cdk-mintd" ];
      # Timers start these, also while krops has stopped setup-secrets in the activation.
      # With `wants`, a tick would start the old setup-secrets.
      timerUnits = timerReaders ++ [ "duplicity" ];
      # The socket proxies of the web interfaces and of Tor's SOCKS port read no
      # secrets. They only need the secrets dir to exist, so that they can mask it.
      proxies = map (name: "${name}-proxy") [ "btcpayserver" "orchard" "rtl" "tor-socks" ];
      listed = wanted ++ timerUnits ++ proxies;
      has = deps: name: lib.elem target services.${name}.${deps};
      usesTarget = name: lib.any (deps: has deps name) [ "after" "wants" "requires" "bindsTo" ];
      present = lib.filter (name: services ? ${name});
      failing = check: names: lib.filter check (present names);
    in {
      expr = {
        unknown = lib.filter (name: !(lib.elem name listed) && usesTarget name) (lib.attrNames services);
        stale = lib.filter (name: !(services ? ${name})) listed;
        notAfter = failing (name: !(has "after" name)) listed;
        notWanted = failing (name: !(has "wants" name)) wanted;
        timerWants = failing (has "wants") timerUnits;
        # Socket-activated, so a connection would start setup-secrets
        proxyWants = failing (has "wants") proxies;
        notAfterSetupSecrets = failing
          (name: !(lib.elem "setup-secrets.service" services.${name}.after))
          (timerReaders ++ queuedReaders);
        # These would restart the unit with the target
        requiresOrBindsTo = failing (name: has "requires" name || has "bindsTo" name) listed;
        # A switch restarts a changed setup-secrets after the reload, see ../modules/secrets/secrets.nix
        setupSecretsStopIfChanged = services.setup-secrets.stopIfChanged;
      };
      expected = {
        unknown = []; stale = []; notAfter = []; notWanted = []; timerWants = []; proxyWants = [];
        requiresOrBindsTo = []; notAfterSetupSecrets = []; setupSecretsStopIfChanged = false;
      };
    };
    # Before 0.2.2, charge-lnd started a stopped lnd
    testVersioningChargeLndStartsLnd = {
      expr = map (enable: hasNotice "charge-lnd no longer starts lnd" { services.charge-lnd.enable = enable; })
        [ true false ];
      expected = [ true false ];
    };
    testChargeLndCredentialMigration = {
      expr = map (case: !(hasNoticeAt case.version "charge-lnd now receives explicit" {
        services.charge-lnd = { inherit (case) enable; extraFlags = case.flags; };
      })) [
        { version = "0.1.6"; enable = true; flags = [ "--lnddir" "/custom/lnd" ]; }
        { version = "0.1.6"; enable = true; flags = [ "--lnddir=/custom/lnd" ]; }
        { version = "0.1.6"; enable = false; flags = [ "--lnddir=/custom/lnd" ]; }
        { version = "0.1.6"; enable = true; flags = []; }
        { version = "0.1.6"; enable = true; flags = [ "--tlscert" "/custom/cert" "--macaroon" "/custom/macaroon" ]; }
        { version = "0.1.6"; enable = true; flags = [ "--lnddir" "/custom/lnd" "--tlscert" "/custom/cert" ]; }
        { version = "0.1.6"; enable = true; flags = [ "--lnddir=/custom/lnd" "--macaroon=/custom/macaroon" ]; }
        { version = "0.1.6"; enable = true; flags = [ "--lnddir" "/custom/lnd" "--tlscert" "/custom/cert" "--macaroon" "/custom/macaroon" ]; }
        { version = "0.1.6"; enable = true; flags = [ "--lnddir=/custom/lnd" "--tlscert=/custom/cert" "--macaroon=/custom/macaroon" ]; }
        { version = "0.1.6"; enable = true; flags = [ "--lnddir=/custom/lnd" "--tlscert" "/custom/cert" "--macaroon=/custom/macaroon" ]; }
        { version = releasedVersion; enable = true; flags = [ "--lnddir=/custom/lnd" ]; }
      ];
      expected = [ false false true true true false false true true true changes020Released ];
    };
    testMempoolNetworks = {
      expr = map (network: let
        config = evaluate {
          services.bitcoind.network = network;
          services.mempool.enable = true;
        };
      in {
        network = config.services.mempool.settings.MEMPOOL.NETWORK;
        rpcPort = config.services.mempool.settings.CORE_RPC.PORT;
        frontend = config.services.mempool.frontend.settings;
        usesPackagedFrontend = config.services.mempool.frontend.staticContentRoot.drvPath
          == config.nix-bitcoin.pkgs.mempool-frontend.drvPath;
      }) ([ "mainnet" "regtest" ] ++ publicTestNetworks);
      expected = [
        {
          network = "mainnet";
          rpcPort = 8332;
          frontend = {};
          usesPackagedFrontend = true;
        }
        {
          network = "regtest";
          rpcPort = 18443;
          frontend = { MAINNET_ENABLED = false; REGTEST_ENABLED = true; ROOT_NETWORK = "regtest"; };
          usesPackagedFrontend = false;
        }
        {
          network = "signet";
          rpcPort = 38332;
          frontend = { MAINNET_ENABLED = false; SIGNET_ENABLED = true; ROOT_NETWORK = "signet"; };
          usesPackagedFrontend = false;
        }
        {
          network = "testnet4";
          rpcPort = 48332;
          frontend = { MAINNET_ENABLED = false; TESTNET4_ENABLED = true; ROOT_NETWORK = "testnet4"; };
          usesPackagedFrontend = false;
        }
      ];
    };
    testMempoolFrontendOverrides = {
      expr = (evaluate {
        services.bitcoind.network = "regtest";
        services.mempool = {
          enable = true;
          frontend.settings = { MAINNET_ENABLED = true; ROOT_NETWORK = ""; };
        };
      }).services.mempool.frontend.settings;
      expected = { MAINNET_ENABLED = true; REGTEST_ENABLED = true; ROOT_NETWORK = ""; };
    };
    testMempoolNetworkMigration = {
      expr = map (case: !(hasNoticeAt case.version "Mempool now uses regtest" {
        services.bitcoind.network = case.network;
        services.mempool.enable = case.enable;
      })) [
        { version = "0.1.6"; network = "regtest"; enable = true; }
        { version = "0.1.6"; network = "mainnet"; enable = true; }
        { version = "0.1.6"; network = "regtest"; enable = false; }
        { version = releasedVersion; network = "regtest"; enable = true; }
      ];
      expected = [ false true true changes020Released ];
    };
    testLegacyMempoolNetworkMigration = {
      expr = map (case: let
        notices = (evaluate {
          nix-bitcoin.configVersion = "0.1.6";
          services.bitcoind.regtest = case.regtest;
          services.mempool.enable = case.enable;
        }).nix-bitcoin.versioning.incompatibleChanges;
      in {
        network = lib.any (lib.hasInfix "services.bitcoind.regtest has been replaced") notices;
        mempool = lib.any (lib.hasInfix "Mempool now uses regtest") notices;
      }) [
        { regtest = true; enable = true; }
        { regtest = false; enable = true; }
        { regtest = true; enable = false; }
      ];
      expected = [
        { network = true; mempool = true; }
        { network = true; mempool = false; }
        { network = true; mempool = false; }
      ];
    };
    testMempoolDefaultRpcPassword = { expr = failedAssertions mempool; expected = []; };
    testMempoolRejectsRpcPassword = {
      expr = map (lib.hasInfix "settings.CORE_RPC.PASSWORD` would be copied")
        (failedAssertions mempoolRpcPassword);
      expected = [ true ];
    };
    testMempoolRpcPasswordMigration = let
      password.CORE_RPC.PASSWORD = lib.mkForce "literal-password";
    in {
      expr = map (case: passesVersionCheckAt case.version {
        services.mempool = { enable = true; inherit (case) settings; };
      }) [
        { version = "0.1.4"; settings = password; }
        { version = "0.1.4"; settings = {}; }
        { version = "0.1.5"; settings = password; }
        { version = "0.1.6"; settings = password; }
        { version = releasedVersion; settings = password; }
        { version = null; settings = password; }
      ];
      expected = [ false (!changes020Released) (!changes020Released) (!changes020Released) true true ];
    };
    # The 0.1.5 notices by their message. Once 0.2.0 is released, later notices block
    # every older config, so the version check tests above can't tell them apart.
    testMigrationNotices015 = let
      plugin = name: enable: { services.clightning = { enable = true; plugins.${name}.enable = enable; }; };
      mempool = settings: { services.mempool = { enable = true; inherit settings; }; };
      password.CORE_RPC.PASSWORD = lib.mkForce "literal-password";
      notice = phrase: module: map (version: hasNoticeAt version phrase module)
        [ "0.1.4" "0.1.5" releasedVersion ];
      currencyrate = "currencyrate plugin has been replaced";
      rebalance = "rebalance plugin now uses";
    in {
      expr = {
        currencyrate = notice currencyrate (plugin "currencyrate" true);
        currencyrateOff = notice currencyrate (plugin "currencyrate" false);
        rebalance = notice rebalance (plugin "rebalance" true);
        rebalanceOff = notice rebalance (plugin "rebalance" false);
        # The notice names the password file that mempool reads now
        mempool = notice "/bitcoin-rpcpassword-mempool`." (mempool password);
        mempoolOff = notice "CORE_RPC.PASSWORD` is no longer accepted" (mempool {});
      };
      expected = {
        currencyrate = [ true false false ]; currencyrateOff = [ false false false ];
        rebalance = [ true false false ]; rebalanceOff = [ false false false ];
        mempool = [ true false false ]; mempoolOff = [ false false false ];
      };
    };
    # Each method outside the public whitelist reaches only the user of the service
    # that calls it
    testRpcUsersWhitelists = {
      expr = lib.mapAttrs (_: user:
        map (method: lib.elem method user.rpcwhitelist) [ "getblockfrompeer" "gettxoutsetinfo" ]
      ) {
        inherit (rpcUsers.services.bitcoind.rpc.users) public clightning mempool btcpayserver;
        # trustedcoin replaces bcli, which calls `getblockfrompeer`
        trustedcoin = (evaluate {
          services.clightning = { enable = true; plugins.trustedcoin.enable = true; };
        }).services.bitcoind.rpc.users.clightning;
      };
      expected = {
        public = [ false false ];
        clightning = [ true false ];
        mempool = [ false true ];
        btcpayserver = [ true false ];
        trustedcoin = [ false false ];
      };
    };
    # An empty whitelist disables whitelisting, also for the clightning and mempool users
    testRpcUsersFollowEmptyPublicWhitelist = {
      expr = lib.mapAttrs (_: user: user.rpcwhitelist) {
        inherit ((evaluate {
          imports = [ rpcUsersServices ];
          services.bitcoind.rpc.users.public.rpcwhitelist = lib.mkForce [];
        }).services.bitcoind.rpc.users) public clightning mempool;
      };
      expected = { public = []; clightning = []; mempool = []; };
    };
    testRpcUsersConnect = {
      expr = with rpcUsers; {
        clightning = lib.hasInfix "/bitcoin-rpcpassword-clightning'" systemd.services.clightning.preStart;
        mempool = {
          user = services.mempool.settings.CORE_RPC.USERNAME;
          password = lib.hasInfix "/bitcoin-rpcpassword-mempool'" systemd.services.mempool.preStart;
        };
        # Neither service reads the password of `public`
        publicGroup = map (user: lib.elem "bitcoinrpc-public" users.users.${user}.extraGroups)
          [ "clightning" "mempool" ];
      };
      expected = {
        clightning = true;
        mempool = { user = "mempool"; password = true; };
        publicGroup = [ false false ];
      };
    };
    # Every config with one of the services gets the notice. Only generated secrets
    # need nothing else.
    testVersioningRpcUsers = {
      expr = {
        clightning = hasRpcUsersNotice { services.clightning.enable = true; };
        mempool = hasRpcUsersNotice { services.mempool.enable = true; };
        unaffected = hasRpcUsersNotice { services.electrs.enable = true; };
        nothingElse = map (generateSecrets: hasNotice "there's nothing else to do" {
          imports = [ rpcUsersServices ];
          nix-bitcoin = { inherit generateSecrets; };
        }) [ true false ];
        # The old config may have added both methods to a remote public user,
        # whatever the new one enables
        removesBoth = map (hasNotice "Remove `getblockfrompeer` and `gettxoutsetinfo` from") [
          { services.mempool.enable = true; }
          { services.clightning = { enable = true; plugins.trustedcoin.enable = true; }; }
        ];
        # A remote BTCPay user got `gettxoutsetinfo` through the public whitelist
        btcpayWhitelist = map (hasNotice "Set the whitelist of the BTCPay Server user") [
          rpcUsersServices
          { services.mempool.enable = true; }
        ];
        previous = hasNoticeAt "0.1.6" "now connect to bitcoind as their own RPC users"
          rpcUsersServices;
        # Once 0.2.0 is released, a config at 0.2.0 doesn't get the notice
        acknowledged = hasNoticeAt "0.2.0" "now connect to bitcoind as their own RPC users" {
          imports = [ rpcUsersServices ];
          nix-bitcoin.versioning.releasedVersion = "0.2.0";
        };
      };
      expected = {
        clightning = true; mempool = true; unaffected = false; nothingElse = [ true false ];
        removesBoth = [ true true ]; btcpayWhitelist = [ true false ]; previous = true;
        acknowledged = false;
      };
    };
    # Modules use the secrets dir unquoted in shell scripts and systemd settings
    testSecretsDirSafeCharacters = let
      inStore = failsWith "so that it names the dir on the node.";
      unsafe = failsWith "It must be an absolute";
      # Whether the messages for a path in the store and for unsafe characters show
      messages = secretsDir: let
        config = evaluate { _file = "secrets-dir.nix"; nix-bitcoin = { inherit secretsDir; }; };
      in [ (failsWith "so that it names the dir on the node. It's set in secrets-dir.nix." config) (unsafe config) ];
      # Safe text with store context
      withContext = "/srv/secrets" + builtins.substring 0 0 (toString pkgs.emptyDirectory);
      # Invalid UTF-8, which `builtins.toJSON` refuses
      invalidUtf8 = "/srv/" + builtins.substring 0 1 "é";
      # A path value that doesn't exist on this machine
      pathValue = (evaluate { nix-bitcoin.secretsDir = /nonexistent/nix-bitcoin-secrets; }).nix-bitcoin.secretsDir;
    in {
      expr = {
        default = [ (inStore modulesOnly) (unsafe modulesOnly) ];
        accepted = map messages [ "/var/src/secrets" "/srv/node-1/secrets_2.0+x" "/srv/.secrets" "/a" "/srv/..x" ];
        rejected = map messages [ "/srv/my secrets" "/srv/50%" "secrets" "" "/srv/a$b" "/srv/a\nb"
          "/srv/a\"b" "/srv/a'b" "/srv/a;b" "/srv/a\\b" "/srv/a\tb" invalidUtf8
          # Not normalized
          "//secrets/./" "/" "//secrets" "/srv/secrets/" "/srv/./secrets" "/srv/../secrets"
          "/srv/secrets/.." "/srv/secrets/." ];
        # A path value, strings with context, a derivation, a plain string in the
        # flake source and other strings in the store
        inStore = map messages [ /nonexistent/nix-bitcoin-secrets "${./configuration.nix}"
          (builtins.toFile "x" "") withContext pkgs.emptyDirectory (toString ./.) "/nix/store"
          "/nix/store/abc-secrets" ];
        withContext = builtins.hasContext withContext;
        # The plain path, not a copy in the store. A boolean, so that a failure
        # report doesn't copy a path value to the store.
        plainString = builtins.isString pathValue && pathValue == "/nonexistent/nix-bitcoin-secrets"
          && !builtins.hasContext pathValue;
      };
      expected = {
        default = [ false false ];
        accepted = lib.replicate 5 [ false false ];
        rejected = lib.replicate 20 [ false true ];
        inStore = lib.replicate 8 [ true false ];
        withContext = true;
        plainString = true;
      };
    };
    # A path value like `dataDir = /srv/data;`, without quotes, must stay a plain
    # path. In a string it would copy the dir into the store. This finds the path
    # options in ../modules, so it covers new ones too.
    testPathOptionsStayOutOfTheStore = let
      # The web root is public and usually a package. The socket is internal.
      exempt = [ "services.mempool.frontend.staticContentRoot" "services.lnd.restSocket" ];
      isPathType = type: type.name == "path"
        || type.name == "nullOr" && type.nestedTypes.elemType.name == "path";
      pathOptions = builtins.filter (option:
        lib.any (file: lib.hasPrefix "${toString ../modules}/" (toString file)) option.declarations
        && !(option.readOnly or false) && isPathType option.type
        && !(lib.elem (lib.showOption option.loc) exempt)
      ) (lib.collect lib.isOption base.options.services);
      # It doesn't exist on this machine, so a copy would fail
      config = evaluate {
        imports = map (option: lib.setAttrByPath option.loc /nonexistent/data) pathOptions;
      };
      # Booleans, so that a failure report doesn't copy a path value to the store
      isPlain = option: let value = lib.getAttrFromPath option.loc config; in
        builtins.isString value && value == "/nonexistent/data" && !builtins.hasContext value;
      names = map (option: lib.showOption option.loc) pathOptions;
    in {
      expr = {
        copied = map (option: lib.showOption option.loc) (builtins.filter (option: !isPlain option) pathOptions);
        finds = map (name: lib.elem name names) [
          "services.bitcoind.dataDir" "services.lnd.dataDir" "services.nbxplorer.dataDir"
          "services.clightning.replication.local.directory" ];
        # `toString null` would be an empty string
        unsetReplicaDir = modulesOnly.services.clightning.replication.local.directory;
      };
      expected = {
        copied = [];
        finds = [ true true true true ];
        unsetReplicaDir = null;
      };
    };
    # NixOps reads the secrets dir on the machine that deploys, so a path value
    # mustn't be copied into the store there
    testNixopsSecretsDir = let
      nixops = secretsDir: evaluate {
        _file = "nixops-secrets.nix";
        imports = [ ../modules/deployment/nixops.nix ];
        # NixOps declares this option
        options.deployment.keys = lib.mkOption { type = lib.types.attrsOf lib.types.attrs; };
        config.nix-bitcoin = {
          secretsSetupMethod = lib.mkForce "nixops";
          deployment = { inherit secretsDir; };
          secrets.test-secret = {};
        };
      };
      keyFile = secretsDir: (nixops secretsDir).deployment.keys.test-secret.keyFile;
      inStore = secretsDir: failsWith "must be a plain string of a dir outside the Nix store"
        (nixops secretsDir);
      # A path value that doesn't exist on this machine
      fromPathValue = keyFile /nonexistent/nixops-secrets;
      storePath = "${builtins.storeDir}/00000000000000000000000000000000-secrets";
    in {
      expr = {
        plainString = fromPathValue == "/nonexistent/nixops-secrets/test-secret"
          && !builtins.hasContext fromPathValue;
        string = keyFile "/srv/secrets" == "/srv/secrets/test-secret";
        relative = (builtins.tryEval (nixops "secrets").nix-bitcoin.deployment.secretsDir).success;
        # Dirs outside the store, one once `..` is resolved, and one with store
        # context, which NixOps still opens by its text
        accepted = map inStore [ "/srv/secrets" /nonexistent/nixops-secrets
          "/nix/store/../srv/secrets"
          ("/srv/secrets" + builtins.substring 0 0 (toString pkgs.emptyDirectory)) ];
        # Strings with context, a derivation, a path value and a plain string in
        # the flake source, and plain strings in the store, some not normalized
        refused = map inStore [ "${./configuration.nix}" (builtins.toFile "x" "")
          pkgs.emptyDirectory ./. (toString ./.) storePath "/srv/..${storePath}"
          builtins.storeDir "${builtins.storeDir}/abc-secrets" "/nix//store/abc-secrets" ];
        namesFile = failsWith "It's set in nixops-secrets.nix." (nixops storePath);
      };
      expected = {
        plainString = true;
        string = true;
        relative = false;
        accepted = [ false false false false ];
        refused = lib.replicate 10 true;
        namesFile = true;
      };
    };
    # mempool on rbitcoin has no bitcoind RPC user, so the notice leaves it out.
    # Before, its message read the missing user, and evaluating the notices
    # failed (`attribute 'mempool' missing`, which tryEval can't catch).
    testRpcUsersNoticeSkipsMempoolOnRbitcoin = let
      mempoolOnRbitcoin = { services.mempool = { enable = true; electrumServer = "rbitcoin"; }; };
      notices = module: lib.filter (lib.hasInfix "own RPC users")
        (evaluate { imports = [ module ]; nix-bitcoin.configVersion = "0.1.6"; })
          .nix-bitcoin.versioning.incompatibleChanges;
    in {
      expr = {
        alone = notices mempoolOnRbitcoin;
        withClightning = map (m: [ (lib.hasInfix "clightning as" m) (lib.hasInfix "mempool as" m) ])
          (notices { imports = [ mempoolOnRbitcoin ]; services.clightning.enable = true; });
        onElectrs = map (lib.hasInfix "mempool as") (notices { services.mempool.enable = true; });
      };
      expected = { alone = [ ]; withClightning = [ [ true false ] ]; onElectrs = [ true ]; };
    };
    testEmptySecretsMigration = {
      expr = map (case: !(hasNoticeAt case.version "setup-secrets now fails" {
        nix-bitcoin.setupSecrets = case.setupSecrets;
        services.lnd.enable = case.lnd;
      })) [
        { version = "0.1.5"; setupSecrets = true; lnd = false; }
        { version = "0.1.5"; setupSecrets = false; lnd = true; }
        { version = "0.1.5"; setupSecrets = false; lnd = false; }
        { version = "0.1.6"; setupSecrets = true; lnd = true; }
        { version = null; setupSecrets = true; lnd = true; }
      ];
      expected = [ false false true true true ];
    };
    testBackupsFollowPostgresqlCompression = let
      includes = compression: let
        list = builtins.readFile (backupsWithCompression compression).services.duplicity.includeFileList;
      in file: lib.hasInfix "/var/backup/postgresql/${file}\n" list;
    in {
      expr = {
        zstd = map (includes "zstd") [ "btcpaydb.sql.zstd" "nbxplorer.sql.zstd" "btcpaydb.sql.gz" ];
        none = map (includes "none") [ "btcpaydb.sql" "nbxplorer.sql" "btcpaydb.sql.gz" ];
      };
      expected = {
        zstd = [ true true false ];
        none = [ true true false ];
      };
    };
    # duplicity applies the first matching entry, so these exclusions also win over `extraFiles`
    testBackupsExcludeChannelDatabasesFirst = let
      # The first block of the filelist, before `extraFiles`
      exclusions = module: lib.filter (line: line != "") (lib.splitString "\n" (lib.head
        (lib.splitString "\n\n" (builtins.readFile (evaluate {
          imports = [ module ];
          services.backups = { enable = true; extraFiles = [ "/var/lib" ]; };
        }).services.duplicity.includeFileList))));
      cln = "/var/lib/clightning";
      sqlite = db: [ "- ${db}" "- ${db}-*" ];
      defaultDb = sqlite "${cln}/*/lightningd.sqlite3";
      mainnetDb = sqlite "${cln}/bitcoin/lightningd.sqlite3";
      replicaDir = "${cln}/replica";
      localReplicas = sqlite "${replicaDir}/lightningd.sqlite3"
        ++ sqlite "${replicaDir}/lightningd-signet.sqlite3" ++ sqlite "${replicaDir}/lightningd-testnet4.sqlite3";
      cipherDir = "- ${replicaDir}/lightningd-db";
      lndGraph = "- /var/lib/lnd/graph";
    in {
      expr = {
        default = exclusions {};
        # Relative paths start in the network dir. Like Core Lightning, split at the
        # first `:` only, so the replica name ends with `:`.
        customWallet = exclusions {
          services.clightning.wallet = "sqlite3://./main.sqlite3:../replica//copy.sqlite3:";
        };
        # An empty path names no file
        emptyReplica = exclusions { services.clightning.wallet = "sqlite3://main.sqlite3:"; };
        emptyWallet = exclusions { services.clightning.wallet = "sqlite3://"; };
        # duplicity reads each line as a glob
        globWallet = exclusions { services.clightning.wallet = "sqlite3://channel[1].sqlite3"; };
        localReplica = exclusions {
          services.clightning.replication = { enable = true; local.directory = replicaDir; };
        };
        encryptedReplica = exclusions {
          services.clightning.replication = {
            enable = true;
            encrypt = true;
            local.directory = "${replicaDir}/";
          };
        };
        sshfsReplica = exclusions {
          services.clightning.replication = {
            enable = true;
            encrypt = true;
            sshfs.destination = "user@host:dir";
          };
        };
        # duplicity fails on a selection outside its root
        backupRoot = exclusions {
          services.duplicity.root = "/var/lib";
          services.clightning.wallet = "sqlite3://${cln}/bitcoin/lightningd.sqlite3:/mnt/replica/lightningd.sqlite3";
        };
        # duplicity normalises its root
        backupRootDot = exclusions { services.duplicity.root = "/var/lib/."; };
      };
      expected = {
        default = defaultDb ++ [ lndGraph ];
        customWallet = defaultDb ++ sqlite "${cln}/*/main.sqlite3"
          ++ sqlite "${replicaDir}/copy.sqlite3:" ++ [ lndGraph ];
        emptyReplica = defaultDb ++ sqlite "${cln}/*/main.sqlite3" ++ [ lndGraph ];
        emptyWallet = defaultDb ++ [ lndGraph ];
        globWallet = defaultDb ++ sqlite "${cln}/*/channel[[]1].sqlite3" ++ [ lndGraph ];
        localReplica = defaultDb ++ mainnetDb ++ localReplicas ++ [ cipherDir lndGraph ];
        encryptedReplica = defaultDb ++ mainnetDb
          ++ sqlite "/var/cache/clightning-replication/plaintext/lightningd.sqlite3"
          ++ localReplicas ++ [ cipherDir "- /var/cache/clightning-replication" lndGraph ];
        sshfsReplica = defaultDb ++ mainnetDb
          ++ sqlite "/var/cache/clightning-replication/plaintext/lightningd.sqlite3"
          ++ [ "- /var/cache/clightning-replication" lndGraph ];
        backupRoot = defaultDb ++ mainnetDb ++ [ lndGraph ];
        backupRootDot = defaultDb ++ [ lndGraph ];
      };
    };
    # duplicity fails on a line that can't match its root, a parent of it or a path
    # in it. Evaluation warns about the data that a narrower root leaves out.
    testBackupsFollowDuplicityRoot = let
      clnDb = "- /var/lib/clightning/*/lightningd.sqlite3";
      blocks = "- /var/lib/bitcoind/blocks";
      clnDir = "/var/lib/clightning";
      dumps = map (db: "/var/backup/postgresql/${db}.sql.gz") [ "btcpaydb" "nbxplorer" ];
      backupsWith = module: root: let
        config = evaluate {
          imports = [ module ];
          services.btcpayserver.enable = true;
          services.backups.enable = true;
          services.duplicity.root = root;
        };
        lines = lib.splitString "\n" (builtins.readFile config.services.duplicity.includeFileList);
      in {
        lines = lib.filter (line: lib.elem line lines) ([ clnDb blocks clnDir ] ++ dumps ++ [ "- /" ]);
        warnings = lib.filter (lib.hasPrefix "services.backups:") config.warnings;
      };
      backups = backupsWith {};
      warned = module: root: lib.concatMap (warning: lib.splitString ", " (lib.last (lib.splitString ": " warning)))
        (backupsWith module root).warnings;
      clnNetwork = backups "/var/lib/clightning/bitcoin/";
    in {
      expr = {
        default = backups "/";
        varLib = backups "/var/lib";
        # The glob of a channel database can match a path in the root.
        # The root is in a data dir.
        clnNetwork = { inherit (clnNetwork) lines; warns = clnNetwork.warnings != []; };
        # Below the network dir, the glob can't match
        clnWallets = (backups "/var/lib/clightning/bitcoin/wallets").lines;
        # duplicity keeps `..` in its root, so the channel database globs wouldn't match
        parentRoot = lib.any (lib.hasPrefix "`services.duplicity.root` must not contain `..`")
          (failedAssertions (evaluate {
            services.backups.enable = true;
            services.duplicity.root = "/var/lib/lnd/graph/x/../../mainnet";
          }));
        # Data paths are normalised and escaped, so duplicity reads them literally
        globDataDir = let
          config = evaluate {
            services.backups.enable = true;
            services.lnd.dataDir = "/srv//lnd*[1]/";
            services.duplicity.root = "/srv";
          };
          lines = lib.splitString "\n" (builtins.readFile config.services.duplicity.includeFileList);
        in map (line: lib.elem line lines) [ "/srv/lnd[*][[]1]" "- /srv/lnd[*][[]1]/graph" ];
        # A path literal root, which the `..` assertion must not copy to the store
        # (the path doesn't exist, so a copy would fail), and a data dir at `/`,
        # which would give `//graph`
        pathRoot = let
          config = evaluate {
            services.backups.enable = true;
            services.duplicity.root = /srv/backups-test-root;
          };
        in failedAssertions config == [];
        # The file list with a path literal root that doesn't exist, so a copy to
        # the store would fail. NixOS's duplicity module copies such a root into
        # its unit, so the warnings can't be checked with one.
        pathRootLines = (backups /srv/backups-test-root).lines;
        rootDataDir = let
          config = evaluate {
            services.backups.enable = true;
            services.lnd.dataDir = "/";
          };
          lines = lib.splitString "\n" (builtins.readFile config.services.duplicity.includeFileList);
        in lib.elem "- /graph" lines;
        # The backup has only part of lnd's dir
        lndSubdir = map (path: lib.elem path (warned {} "/var/lib/lnd/subdir")) [ "/var/lib/lnd" clnDir ];
        # lnd is off, but the backup still has its dir with the seed
        lndOff = lib.elem "/var/lib/lnd" (warned {} clnDir);
        # lnd and Core Lightning share a dir. The warning names it once.
        sharedDir = lib.count (path: path == "/srv/lightning") (warned {
          services.lnd.dataDir = "/srv/lightning";
          services.clightning.dataDir = "/srv/lightning";
        } "/var/lib");
        # A path literal stays a plain path and isn't copied to the store
        pathDataDir = let
          config = evaluate {
            services.backups.enable = true;
            services.lnd.dataDir = /mnt/lnd;
            services.duplicity.root = "/mnt";
          };
          lines = lib.splitString "\n" (builtins.readFile config.services.duplicity.includeFileList);
        in map (line: lib.elem line lines) [ "/mnt/lnd" "- /mnt/lnd/graph" ];
      };
      expected = {
        default = { lines = [ clnDb blocks clnDir ] ++ dumps ++ [ "- /" ]; warnings = []; };
        varLib = {
          lines = [ clnDb blocks clnDir "- /" ];
          warnings = [ ("services.backups: `services.duplicity.root` leaves these paths out of the backup, "
            + "in full or in part: ${lib.concatStringsSep ", " dumps}") ];
        };
        clnNetwork = { lines = [ clnDb clnDir "- /" ]; warns = true; };
        clnWallets = [ clnDir "- /" ];
        parentRoot = true;
        globDataDir = [ true true ];
        pathRoot = true;
        pathRootLines = [ "- /" ];
        rootDataDir = true;
        lndSubdir = [ true true ];
        lndOff = true;
        sharedDir = 1;
        pathDataDir = [ true true ];
      };
    };
    # The wallets of a remote bitcoind live on the other node
    testBackupsCopyLocalWallets = let
      copiesWallets = module: let
        config = evaluate {
          imports = [ module ];
          services.backups.enable = true;
          services.bitcoind.enable = true;
        };
      in {
        unit = (config.systemd.services.bitcoind-wallet-backup or { enable = false; }).enable;
        started = lib.hasInfix "bitcoind-wallet-backup.service" config.systemd.services.duplicity.preStart;
      };
    in {
      expr = {
        local = copiesWallets {};
        remote = copiesWallets ../modules/presets/bitcoind-remote.nix;
        noWallet = copiesWallets { services.bitcoind.disablewallet = true; };
      };
      expected = {
        local = { unit = true; started = true; };
        remote = { unit = false; started = false; };
        noWallet = { unit = false; started = false; };
      };
    };
    testOrchardBackupStaging = let
      conflicts = services: lib.any (lib.hasInfix "reserved for backup staging") (failedAssertions (evaluate {
        services = lib.recursiveUpdate {
          orchard.enable = true;
          backups.enable = true;
        } services;
      }));
    in {
      expr = map conflicts [
        {}
        { orchard.dataDir = "/var/lib/orchard-backup"; }
        { orchard.setupKeyFile = "/var/lib/orchard-backup/current/setup"; }
        { orchard.dataDir = "/var/lib/cdk-mintd-backup/current"; }
        { orchard.dataDir = "/var/lib/barkd-backup/./data"; }
        { cdk-mintd.dataDir = "/var/lib/orchard-backup/mint"; }
        { barkd = { enable = true; dataDir = "/var/lib/orchard-backup/bark"; }; }
      ];
      expected = [ false true true true true true true ];
    };
    # The backup has the staged copy and never Orchard's data dir, also with `extraFiles`
    testBackupsCopyOrchardDatabase = let
      backupsWith = module: let
        config = evaluate {
          imports = [ module ];
          services.backups = { enable = true; extraFiles = [ "/srv" ]; };
        };
        unit = config.systemd.services.orchard-backup or null;
      in {
        lines = lib.filter (line: lib.hasInfix "rchard" line || line == "/srv")
          (map lib.strings.trim (lib.splitString "\n" (builtins.readFile config.services.duplicity.includeFileList)));
        started = lib.hasInfix "orchard-backup.service" config.systemd.services.duplicity.preStart;
        entersDataDir = unit != null && lib.hasInfix "cd -- '/srv/My Orchard[1] %c'" unit.script;
        readWritePaths = if unit == null then null else unit.serviceConfig.ReadWritePaths;
      };
    in {
      expr = {
        enabled = backupsWith { services.orchard = { enable = true; dataDir = "/srv//My Orchard[1] %c/"; }; };
        disabled = backupsWith {};
      };
      expected = {
        enabled = {
          lines = [
            "- /srv/My Orchard[[]1] %c"
            "/var/lib/orchard-backup/current"
            "- /var/lib/orchard-backup"
            "/srv"
          ];
          started = true;
          entersDataDir = true;
          readWritePaths = [ ''"/srv/My Orchard[1] %%c"'' ];
        };
        disabled = { lines = [ "/srv" ]; started = false; entersDataDir = false; readWritePaths = null; };
      };
    };
    testVersioningBackupsIncludeOrchard = {
      expr = map (hasNotice "Backups now include Orchard's data.") [
        { services.orchard.enable = true; services.backups.enable = true; }
        { services.orchard.enable = true; }
        { services.backups.enable = true; }
      ];
      expected = [ true false false ];
    };
    # Before 0.2.0, the backups included the Lightning channel databases and no
    # consistent wallet copies
    testVersioningBackupsContent = {
      expr = map (hasNotice "no longer includes the Lightning channel databases") [
        { services.backups.enable = true; }
        { services.lnd.enable = true; }
      ];
      expected = [ true false ];
    };
    # PostgreSQL 14 is removed. The notice must show although the package throws.
    # A config fails only through the default for 22.05 through 23.05, or
    # through a package of its own.
    testVersioningPostgresql14Removed = let
      btcpay = extra: { imports = [ extra ]; services.btcpayserver.enable = true; };
      stateVersion = v: btcpay { system.stateVersion = lib.mkForce v; };
      package = p: btcpay { services.postgresql.package = p; };
      notice = config: {
        default = hasNotice "NixOS selects by default for" config;
        set = hasNotice "If it selects PostgreSQL 14" config;
      };
    in {
      expr = map notice [
        (stateVersion "22.05")
        (stateVersion "23.05")
        (stateVersion "23.11")
        (stateVersion "21.11")
        (package pkgs.postgresql_14)
        (package (assert false; pkgs.postgresql_17))
        (btcpay {})
        (btcpay { system.stateVersion = lib.mkForce "22.05"; services.postgresql.package = pkgs.postgresql_17; })
      ];
      expected = [
        { default = true; set = false; }
        { default = true; set = false; }
        { default = false; set = false; }
        { default = false; set = false; }
        { default = false; set = true; }
        { default = false; set = true; }
        { default = false; set = false; }
        { default = false; set = false; }
      ];
    };
    # The unversioned pkgs.postgresql moves from 17 to 18
    testVersioningPostgresql18 = {
      expr = map (hasNotice "`pkgs.postgresql` has moved from PostgreSQL 17 to 18") [
        { services.postgresql.enable = true; services.postgresql.package = pkgs.postgresql; }
        { services.postgresql.enable = true; services.postgresql.package = pkgs.postgresql_18; }
        { services.postgresql.enable = true; services.postgresql.package = pkgs.postgresql_17; }
        { services.postgresql.enable = true; }
        { services.postgresql.enable = true; system.stateVersion = lib.mkForce "26.11"; }
        { services.postgresql.package = pkgs.postgresql; }
      ];
      expected = [ true true false false false false ];
    };
    # The hardened-extended preset's default accept_ra now applies. dhcpcd and
    # networkd skip interfaces in too many ways to tell which configs depend on
    # it, so every config with the preset and IPv6 is notified.
    testVersioningHardenedExtendedAcceptRa = let
      node = extra: {
        imports = [ extra ];
        boot.isContainer = lib.mkForce false;
        fileSystems."/" = { device = "/dev/null"; fsType = "ext4"; };
        boot.loader.grub.enable = false;
      };
      preset = ../modules/presets/hardened-extended.nix;
      hardened = extra: node { imports = [ preset extra ]; };
    in {
      expr = map (hasNotice "It now sets `net.ipv6.conf.default.accept_ra = 0`") [
        (hardened {})
        (hardened { networking.useDHCP = true; networking.interfaces.vlan10.useDHCP = false; })
        (hardened { networking.useNetworkd = true; })
        (hardened { boot.kernel.sysctl."net.ipv6.conf.default.accept_ra" = lib.mkForce "1"; })
        (hardened { networking.enableIPv6 = false; })
        (hardened { boot.isContainer = lib.mkOverride 0 true; })
        # The preset imported as a module value
        (node {
          imports = [ (import preset) ];
          networking.useDHCP = true;
          networking.interfaces.vlan10.useDHCP = false;
        })
        # Without the preset
        (node { boot.kernel.sysctl."net.ipv6.conf.default.accept_ra" = "0"; })
        (node {})
      ];
      expected = [ true true true false false false true false false ];
    };
    testLndconnectWithoutOperator = {
      expr = {
        failed = failedAssertions lndconnectNoOperator;
        users = getOnionAccessUsers lndconnectNoOperator;
      };
      expected = { failed = []; users = [ lndconnectNoOperator.services.lnd.user ]; };
    };
    testLndconnectWithOperator = {
      expr = getOnionAccessUsers lndconnectWithOperator;
      expected = with lndconnectWithOperator;
        lib.sort lib.lessThan [ services.lnd.user nix-bitcoin.operator.name ];
    };
    testLnconnectOnionWithoutOperator = {
      expr = {
        failed = failedAssertions lnconnectNoOperator;
        users = getOnionAccessUsers lnconnectNoOperator;
      };
      expected = { failed = []; users = [ lnconnectNoOperator.services.clightning.user ]; };
    };
    testOperatorAccountGetsNoAutomaticAccess = {
      expr = {
        failed = failedAssertions operatorAccountRoleDisabled;
        users = getOnionAccessUsers operatorAccountRoleDisabled;
      };
      expected = {
        failed = [];
        # The service users get their own copies
        users = with operatorAccountRoleDisabled.services;
          lib.sort lib.lessThan [ clightning.user lnd.user ];
      };
    };
    testOperatorAccountExplicitAccess = {
      expr = with operatorAccountExplicitAccess; {
        failed = failedAssertions operatorAccountExplicitAccess;
        alice = nix-bitcoin.onionAddresses.access.alice;
      };
      expected = { failed = []; alice = [ "clnrest" ]; };
    };
    testOperatorSudoRs = {
      expr = lib.hasInfix "operator ALL=(lnd) NOPASSWD: ALL" (evaluate {
        services.lnd.enable = true;
        nix-bitcoin.operator.enable = true;
        security.sudo.enable = false;
        security.sudo-rs.enable = true;
      }).security.sudo-rs.extraConfig;
      expected = true;
    };
    # A `mkForce` on `NODE_OPTIONS` must not drop RTL's preload unnoticed
    testRtlNodeOptions = let
      fails = env: lib.any (lib.hasInfix "NODE_OPTIONS` must contain")
        (failedAssertions (evaluate {
          services.rtl = { enable = true; nodes.lnd.enable = true; };
          systemd.services.rtl.environment = env;
        }));
    in {
      expr = {
        default = fails {};
        forced = fails { NODE_OPTIONS = lib.mkForce "--max-old-space-size=512"; };
      };
      expected = { default = false; forced = true; };
    };
    testRtlServerUrlOverride = let
      fails = extraConfig: lib.any (lib.hasInfix "Remove `Settings.lnServerUrl`")
        (failedAssertions (evaluate {
          services.rtl = { enable = true; nodes.lnd = { enable = true; inherit extraConfig; }; };
        }));
    in {
      expr = {
        default = fails {};
        other = fails { Settings.themeColor = "TEAL"; };
        override = fails { Settings.lnServerUrl = "http://127.0.0.1:18080"; };
        # RTL treats an empty `lnImplementation` as LND and sends the macaroon
        otherBackend = fails {
          lnImplementation = "";
          Settings.lnServerUrl = "https://127.0.0.1:3010";
        };
      };
      expected = { default = false; other = false; override = true; otherBackend = true; };
    };
    # A socket unit holds RTL's address and port, except with netns-isolation
    testRtlProxySocket = let
      rtl = module: evaluate {
        imports = [ module ];
        services.rtl = { enable = true; nodes.lnd.enable = true; };
      };
      sockets = module: lib.filterAttrs (name: _: lib.hasPrefix "rtl-proxy-" name)
        (rtl module).systemd.sockets;
      listen = module: lib.concatMap (socket: socket.listenStreams)
        (lib.attrValues (sockets module));
      unset = module: (rtl module).systemd.services.rtl.serviceConfig.UnsetEnvironment or null;
      portRejected = port: module:
        !(builtins.tryEval (rtl { imports = [ module ]; services.rtl.port = port; }).services.rtl.port).success;
      notice = hasNotice "systemd holds `services.rtl.address`";
      rtlOnly = { services.rtl = { enable = true; nodes.lnd.enable = true; }; };
    in {
      expr = {
        default = listen {};
        ipv6 = listen { services.rtl.address = "::1"; };
        # Like RTL's own listener before, whatever `net.ipv6.bindv6only` says
        dualStack = map (socket: socket.socketConfig.BindIPv6Only or null)
          (lib.attrValues (sockets { services.rtl.address = "::"; }));
        netns = listen { nix-bitcoin.netns-isolation.enable = true; };
        # A switch replaces the unit, as it doesn't restart a changed one
        renamed = lib.attrNames (sockets {}) != lib.attrNames (sockets { services.rtl.port = 3001; });
        # They would move RTL off its unix socket, also from an `EnvironmentFile`
        unset = unset {};
        unsetNetns = unset { nix-bitcoin.netns-isolation.enable = true; };
        # `nonZeroPort` rejects port 0 with or without netns-isolation.
        portZero = portRejected 0 {};
        portOne = portRejected 1 {};
        portZeroNetns = portRejected 0 { nix-bitcoin.netns-isolation.enable = true; };
        notice = notice rtlOnly;
        noticeNetns = notice { imports = [ rtlOnly ]; nix-bitcoin.netns-isolation.enable = true; };
      };
      expected = {
        default = [ "127.0.0.1:3000" ];
        ipv6 = [ "[::1]:3000" ];
        dualStack = [ "both" ];
        netns = [];
        renamed = true;
        unset = [ "PORT" "HOST" ];
        unsetNetns = null;
        portZero = true;
        portOne = false;
        portZeroNetns = true;
        notice = true;
        noticeNetns = false;
      };
    };
    # The socket unit has RTL's IP filter, which enforces Tor
    testRtlProxySocketIPFilter = let
      filters = enforce: let
        config = evaluate {
          services.rtl = { enable = true; nodes.lnd.enable = true; tor.enforce = enforce; };
        };
        socket = lib.head (lib.attrValues (lib.filterAttrs (name: _: lib.hasPrefix "rtl-proxy-" name)
          config.systemd.sockets));
        filter = unit: { allow = unit.IPAddressAllow or null; deny = unit.IPAddressDeny or null; };
      in {
        socket = filter socket.socketConfig;
        rtl = filter config.systemd.services.rtl.serviceConfig;
      };
      local = { allow = [ "127.0.0.1/32" "::1/128" ]; deny = "any"; };
      open = { allow = "any"; deny = "any"; };
    in {
      expr = { enforce = filters true; noEnforce = filters false; };
      expected = {
        enforce = { socket = local; rtl = local; };
        noEnforce = { socket = open; rtl = open; };
      };
    };
    # A dashboard can use the proxy without a data directory or either IP filter.
    testWebProxyOptionalSettings = let
      inspect = dashboard: filters: let
        config = evaluate {
          imports = [ (import ../modules/web-interface-proxy.nix {
            name = "dashboard"; socketPath = "/run/dashboard/ui.sock"; user = "dashboard";
          }) ];
          options.services.dashboard = lib.mkOption {
            default = { enable = true; address = "127.0.0.1"; port = 8088; } // dashboard;
          };
          config.systemd.services.dashboard.serviceConfig = filters;
        };
        sockets = lib.filterAttrs (name: _: lib.hasPrefix "dashboard-proxy-" name) config.systemd.sockets;
        socket = (lib.head (lib.attrValues sockets)).socketConfig;
        masks = config.systemd.services.dashboard-proxy.serviceConfig.InaccessiblePaths;
      in [ (socket.IPAddressAllow or null) (socket.IPAddressDeny or null)
           (masks == config.nix-bitcoin.lib.localResolverPaths ++ [ config.nix-bitcoin.secretsDir ]) ];
    in {
      expr = [
        (inspect {} {})
        (inspect { dataDir = null; } { IPAddressAllow = "localhost"; })
        (inspect { dataDir = ""; } { IPAddressDeny = "any"; })
      ];
      expected = [ [ null null true ] [ "localhost" null true ] [ null "any" true ] ];
    };
    # Dashboard proxy sockets copy the dashboard's slice and network filters,
    # exclude hooks that block binding, order after nftables when needed, reject
    # non-plain spellings, and rename the socket when copied settings change.
    testWebProxyListeners = let
      listenerKeys = [ "Slice" "IPAddressAllow" "IPAddressDeny" "IPIngressFilterPath" "IPEgressFilterPath"
        "RestrictNetworkInterfaces" "BPFProgram" "NFTSet" "SocketBindAllow" "SocketBindDeny" ];
      socketsOf = prefix: cfg: lib.filterAttrs (name: _: lib.hasPrefix prefix name) cfg.systemd.sockets;
      socketOf = prefix: cfg: lib.head (lib.attrValues (socketsOf prefix cfg));
      socketNameOf = prefix: cfg: lib.head (lib.attrNames (socketsOf prefix cfg));
      rtl = extra: evaluate {
        imports = [ extra ];
        services.rtl = { enable = true; nodes.lnd.enable = true; };
      };
      btcpay = extra: evaluate { imports = [ extra ]; services.btcpayserver.enable = true; };
      orchard = extra: evaluate { imports = [ extra ]; services.orchard.enable = true; };
      filteredConfig = {
        Slice = "nb-dash.slice";
        IPAddressAllow = lib.mkForce "10.1.0.0/16";
        IPAddressDeny = lib.mkForce "any";
        IPIngressFilterPath = "/sys/fs/bpf/nb-in";
        IPEgressFilterPath = "/sys/fs/bpf/nb-out";
        RestrictNetworkInterfaces = "lo";
        SocketBindAllow = "ipv4:tcp:3000";
        SocketBindDeny = "any";
        BPFProgram = [ "ingress:/sys/fs/bpf/nb-in" "egress:/sys/fs/bpf/nb-out" "bind4:/sys/fs/bpf/nb-bind" ];
        NFTSet = "cgroup:inet:nb:dash";
      };
      dashFilters = prefix: cfg: let s = socketOf prefix cfg; in
        [ (map (key: s.socketConfig.${key} or null) listenerKeys) s.after ];
    in {
      expr = {
        # Default RTL socket has no nftables ordering and only RTL's IP allow/deny
        defaultAfter = (socketOf "rtl-proxy-" (rtl {})).after;
        # Copied settings, dropped bind4/SocketBindDeny, and nftables ordering
        rtlFiltered = dashFilters "rtl-proxy-" (rtl {
          systemd.services.rtl.serviceConfig = filteredConfig;
          networking.nftables.enable = true;
        });
        # Without nftables enabled, NFTSet doesn't add nftables.service to `after`
        nftablesOff = (socketOf "rtl-proxy-" (rtl {
          systemd.services.rtl.serviceConfig.NFTSet = "cgroup:inet:nb:dash";
          networking.nftables.enable = false;
        })).after;
        # With nftables enabled and no NFTSet, the socket doesn't order after nftables.service
        nftablesNoSet = (socketOf "rtl-proxy-" (rtl {
          networking.nftables.enable = true;
        })).after;
        # SocketBindAllow and SocketBindDeny stay on the dashboard service and don't rename the socket
        socketBindDropped = let
          baseName = socketNameOf "rtl-proxy-" (rtl {});
          cfg = rtl {
            systemd.services.rtl.serviceConfig = {
              SocketBindAllow = "ipv4:tcp:3000";
              SocketBindDeny = "any";
            };
          };
          sc = (socketOf "rtl-proxy-" cfg).socketConfig;
        in [ (sc.SocketBindAllow or null) (sc.SocketBindDeny or null)
             (socketNameOf "rtl-proxy-" cfg == baseName) ];
        # Plain non-IP BPF hooks pass the assertion, are omitted from the socket,
        # and don't rename the socket unit.
        bindOnlyBpf = let
          baseName = socketNameOf "rtl-proxy-" (rtl {});
          cfg = rtl {
            systemd.services.rtl.serviceConfig.BPFProgram = "bind4:/sys/fs/bpf/nb-bind";
          };
        in [ (failedAssertions cfg) ((socketOf "rtl-proxy-" cfg).socketConfig.BPFProgram or null)
             (socketNameOf "rtl-proxy-" cfg == baseName) ];
        # All three dashboards copy their slice and network filters to their proxy socket
        btcpayAndOrchard = let
          b = btcpay { systemd.services.btcpayserver.serviceConfig = { Slice = "nb-btc.slice"; RestrictNetworkInterfaces = "lo"; }; };
          o = orchard { systemd.services.orchard.serviceConfig = { Slice = "nb-orc.slice"; RestrictNetworkInterfaces = "lo"; }; };
        in [
          (socketOf "btcpayserver-proxy-" b).socketConfig.Slice
          (socketOf "btcpayserver-proxy-" b).socketConfig.RestrictNetworkInterfaces
          (socketOf "orchard-proxy-" o).socketConfig.Slice
          (socketOf "orchard-proxy-" o).socketConfig.RestrictNetworkInterfaces
        ];
        # Non-plain spellings fail the assertion on every dashboard, but not under netns-isolation
        unplainFail = [
          (failsWith "must not use % specifiers" (rtl { systemd.services.rtl.serviceConfig.Slice = "net-%p.slice"; }))
          (failsWith "must not use % specifiers" (rtl { systemd.services.rtl.serviceConfig.Slice = "nb.slice\\"; }))
          (failsWith "must not use % specifiers" (rtl { systemd.services.rtl.serviceConfig.BPFProgram = " ingress:/x"; }))
          (failsWith "must not use % specifiers" (btcpay { systemd.services.btcpayserver.serviceConfig.Slice = "net-%p.slice"; }))
          (failsWith "must not use % specifiers" (orchard { systemd.services.orchard.serviceConfig.Slice = "net-%p.slice"; }))
          (failsWith "must not use % specifiers" (rtl {
            nix-bitcoin.netns-isolation.enable = true;
            systemd.services.rtl.serviceConfig.Slice = "net-%p.slice";
          }))
        ];
        # Giving the dashboard or its socket unit a network of their own fails without netns-isolation
        ownNetnsFail = let
          baseName = socketNameOf "rtl-proxy-" (rtl {});
        in [
          (failsWith "breaks reaching the port" (rtl { systemd.services.rtl.serviceConfig.PrivateNetwork = true; }))
          (failsWith "breaks reaching the port" (rtl { systemd.services.rtl.serviceConfig.NetworkNamespacePath = "/run/netns/rtl"; }))
          (failsWith "breaks reaching the port" (rtl { systemd.services.rtl.serviceConfig.BindNetworkInterface = "wg0"; }))
          (failsWith "breaks reaching the port" (rtl { systemd.sockets.${baseName}.socketConfig.PrivateNetwork = true; }))
          (failsWith "breaks reaching the port" (rtl { systemd.sockets.${baseName}.socketConfig.BindToDevice = "wg0"; }))
          (failsWith "breaks reaching the port" (rtl { systemd.services.rtl.serviceConfig.PrivateNetwork = lib.mkForce false; }))
          (failsWith "breaks reaching the port" (rtl {
            nix-bitcoin.netns-isolation.enable = true;
            systemd.services.rtl.serviceConfig.BindNetworkInterface = "wg0";
          }))
        ];
        # BindNetworkInterface on the socket's slice, its dash-prefix drop-ins,
        # or any parent slice fails and names that unit (including slices
        # matched via `name` or `aliases`, and non-plain spellings such as
        # `[ "eth0" "" ]`); an unrelated bound slice, plain "" or
        # netns-isolation passes.
        sliceBindFail = [
          (failsWith "nb.slice" (rtl {
            systemd.services.rtl.serviceConfig.Slice = "nb-dash.slice";
            systemd.slices.nb.sliceConfig.BindNetworkInterface = "eth0";
          }))
          (failsWith "nb.slice" (rtl {
            systemd.services.rtl.serviceConfig.Slice = "nb-dash.slice";
            systemd.slices.alias = {
              name = lib.mkForce "nb.slice";
              sliceConfig.BindNetworkInterface = "eth0";
            };
          }))
          (failsWith "nb-.slice" (rtl {
            systemd.services.rtl.serviceConfig.Slice = "nb-dash.slice";
            systemd.slices."nb-" = {
              overrideStrategy = "asDropin";
              sliceConfig.BindNetworkInterface = "eth0";
            };
          }))
          (failsWith "nb.slice" (rtl {
            systemd.services.rtl.serviceConfig.Slice = "nb.slice";
            systemd.slices.real = {
              aliases = [ "nb.slice" ];
              sliceConfig.BindNetworkInterface = "eth0";
            };
          }))
          (failsWith "one plain" (rtl {
            systemd.services.rtl.serviceConfig.Slice = "nb-dash.slice";
            systemd.slices.nb.sliceConfig.BindNetworkInterface = [ "eth0" "" ];
          }))
          (failsWith "system.slice" (rtl {
            systemd.slices.system.sliceConfig.BindNetworkInterface = "eth0";
          }))
          (failsWith "-.slice" (rtl {
            systemd.services.rtl.serviceConfig.Slice = "nb-dash.slice";
            systemd.slices."-".sliceConfig.BindNetworkInterface = "eth0";
          }))
          (failsWith "nb.slice" (rtl {
            systemd.services.rtl.serviceConfig.Slice = "nb-dash.slice";
            systemd.slices.nb.sliceConfig.BindNetworkInterface = "";
          }))
          (failedAssertions (rtl {
            systemd.services.rtl.serviceConfig.Slice = "nb-dash.slice";
            systemd.slices.other.sliceConfig.BindNetworkInterface = "eth0";
          }) == [])
          (failsWith "nb.slice" (rtl {
            nix-bitcoin.netns-isolation.enable = true;
            systemd.services.rtl.serviceConfig.Slice = "nb-dash.slice";
            systemd.slices.nb.sliceConfig.BindNetworkInterface = "eth0";
          }))
        ];
        # `SocketBindDeny` or a BPF hook that runs when a socket is created,
        # configured or bound, on the socket's slice, its dash-prefix drop-ins
        # or a parent slice, can block the socket's own bind. Only the entries
        # after the last "" count, and an entry with a line continuation counts
        # anywhere. The service's own bind policy and other BPF hooks on the
        # slice pass. With BindNetworkInterface on the same slice, only that
        # message shows.
        bindPolicyFail = let
          dash = module: rtl {
            imports = [ module ];
            systemd.services.rtl.serviceConfig.Slice = "nb-dash.slice";
          };
          blocks = slice: failsWith "bind policy on ${slice}.";
          denyOn = slice: SocketBindDeny: dash { systemd.slices.${slice}.sliceConfig = { inherit SocketBindDeny; }; };
          bpfOn = slice: BPFProgram: dash { systemd.slices.${slice}.sliceConfig = { inherit BPFProgram; }; };
          bothOnNb = dash {
            systemd.slices.nb.sliceConfig = { BindNetworkInterface = "eth0"; SocketBindDeny = "any"; };
          };
        in [
          (blocks "nb.slice" (denyOn "nb" "any"))
          (blocks "nb-dash.slice" (denyOn "nb-dash" "any"))
          (blocks "nb-.slice" (dash {
            systemd.slices."nb-" = {
              overrideStrategy = "asDropin";
              sliceConfig.SocketBindDeny = "any";
            };
          }))
          (blocks "system.slice" (rtl { systemd.slices.system.sliceConfig.SocketBindDeny = "ipv4:tcp:3000"; }))
          (blocks "nb-dash.slice" (denyOn "nb-dash" [ "" "any" ]))
          (blocks "nb-dash.slice" (denyOn "nb-dash" [ "any" "\\" "" ]))
          (blocks "nb-dash.slice" (bpfOn "nb-dash" "bind4:/sys/fs/bpf/nb-bind"))
          (blocks "nb.slice" (bpfOn "nb" [ "ingress:/sys/fs/bpf/nb-in" "post_bind6:/sys/fs/bpf/nb-bind" ]))
          (blocks "nb-dash.slice" (bpfOn "nb-dash" "setsockopt:/sys/fs/bpf/nb-opt"))
          (blocks "nb-dash.slice" (bpfOn "nb-dash" "sock_create:/sys/fs/bpf/nb-create"))
          (failedAssertions (bpfOn "nb-dash" [ "ingress:/sys/fs/bpf/nb-in" "egress:/sys/fs/bpf/nb-out" ]) == [])
          (failedAssertions (bpfOn "nb-dash" "connect4:/sys/fs/bpf/nb-connect") == [])
          (failedAssertions (bpfOn "nb-dash" "sendmsg6:/sys/fs/bpf/nb-send") == [])
          (failedAssertions (bpfOn "nb-dash" [ "bind4:/sys/fs/bpf/nb-bind" "" ]) == [])
          (failedAssertions (denyOn "nb-dash" "") == [])
          (failedAssertions (denyOn "nb-dash" []) == [])
          (failedAssertions (denyOn "nb-dash" [ "any" "" ]) == [])
          (failedAssertions (dash { systemd.services.rtl.serviceConfig.SocketBindDeny = "any"; }) == [])
          (failedAssertions (dash { systemd.slices.other.sliceConfig.SocketBindDeny = "any"; }) == [])
          (blocks "nb.slice" (rtl {
            nix-bitcoin.netns-isolation.enable = true;
            systemd.services.rtl.serviceConfig.Slice = "nb-dash.slice";
            systemd.slices.nb.sliceConfig.SocketBindDeny = "any";
          }))
          (failsWith "nb.slice binds the held socket" bothOnNb)
          (blocks "nb.slice" bothOnNb)
        ];
        # NixOS writes a one-element list like its string and no `Slice=` line
        # for an empty list, so these count as the name and as unset
        sliceListForms = [
          (failsWith "nb.slice" (rtl {
            systemd.services.rtl.serviceConfig.Slice = [ "nb-dash.slice" ];
            systemd.slices.nb.sliceConfig.BindNetworkInterface = "eth0";
          }))
          (failedAssertions (rtl { systemd.services.rtl.serviceConfig.Slice = [ "nb-dash.slice" ]; }) == [])
          (failsWith "system.slice binds the held socket" (rtl {
            systemd.services.rtl.serviceConfig.Slice = [];
            systemd.slices.system.sliceConfig.BindNetworkInterface = "eth0";
          }))
          (failedAssertions (rtl { systemd.services.rtl.serviceConfig.Slice = lib.optional false "nb-dash.slice"; }) == [])
          (failedAssertions (rtl { systemd.services.rtl.serviceConfig.Slice = lib.optional true "nb-dash.slice"; }) == [])
        ];
        # Invalid, multi-element list, or socket-level specifier Slice values
        # are refused
        invalidSliceFail = let
          baseName = socketNameOf "rtl-proxy-" (rtl {});
        in [
          (failsWith "not a plain, well-formed slice name" (rtl { systemd.services.rtl.serviceConfig.Slice = "nb dash.slice"; }))
          (failsWith "not a plain, well-formed slice name" (rtl { systemd.services.rtl.serviceConfig.Slice = "nb@dash.slice"; }))
          (failsWith "not a plain, well-formed slice name" (rtl { systemd.services.rtl.serviceConfig.Slice = "nb--tor.slice"; }))
          (failsWith "not a plain, well-formed slice name" (rtl { systemd.services.rtl.serviceConfig.Slice = "nb-tor"; }))
          (failsWith "not a plain, well-formed slice name" (rtl { systemd.services.rtl.serviceConfig.Slice = [ "nb-a.slice" "nb-b.slice" ]; }))
          (failsWith "not a plain, well-formed slice name" (rtl { systemd.sockets.${baseName}.socketConfig.Slice = "%p.slice"; }))
        ];
        # Copied settings rename the socket and update the proxy's unit deps;
        # unrelated settings like Nice don't.
        renamed = let
          baseName = socketNameOf "rtl-proxy-" (rtl {});
          sliceCfg = rtl { systemd.services.rtl.serviceConfig.Slice = "nb-rtl.slice"; };
          sliceName = socketNameOf "rtl-proxy-" sliceCfg;
          bpfPathName = socketNameOf "rtl-proxy-" (rtl { systemd.services.rtl.serviceConfig.IPIngressFilterPath = "/sys/fs/bpf/nb-in"; });
          enforceName = socketNameOf "rtl-proxy-" (rtl { services.rtl.tor.enforce = true; });
          niceName = socketNameOf "rtl-proxy-" (rtl { systemd.services.rtl.serviceConfig.Nice = 5; });
        in [
          (sliceName != baseName)
          (bpfPathName != baseName)
          (enforceName != baseName)
          (niceName == baseName)
          (sliceCfg.systemd.services.rtl-proxy.requires == [ "${sliceName}.socket" ])
          (builtins.elem "${sliceName}.socket" sliceCfg.systemd.services.rtl-proxy.after)
        ];
      };
      expected = {
        defaultAfter = [];
        rtlFiltered = [
          [ "nb-dash.slice" "10.1.0.0/16" "any" "/sys/fs/bpf/nb-in" "/sys/fs/bpf/nb-out" "lo"
            [ "ingress:/sys/fs/bpf/nb-in" "egress:/sys/fs/bpf/nb-out" ] "cgroup:inet:nb:dash" null null ]
          [ "nftables.service" ]
        ];
        nftablesOff = [];
        nftablesNoSet = [];
        socketBindDropped = [ null null true ];
        bindOnlyBpf = [ [] null true ];
        btcpayAndOrchard = [ "nb-btc.slice" "lo" "nb-orc.slice" "lo" ];
        unplainFail = [ true true true true true false ];
        ownNetnsFail = [ true true true true true false false ];
        sliceBindFail = [ true true true true true true true false true false ];
        bindPolicyFail = lib.replicate 19 true ++ [ false true false ];
        sliceListForms = [ true true true true true ];
        invalidSliceFail = [ true true true true true true ];
        renamed = [ true true true true true true ];
      };
    };
    # Before 0.2.3, the RTL, Orchard and BTCPay Server proxy sockets hashed only the
    # address and copied only IPAddressAllow/Deny
    testVersioningDashboardProxySocketFilters = let
      # From released 0.2.2, so a notice left in 0.2.2 doesn't count
      upgrade = phrase: module: hasNoticeAt "0.2.2" phrase {
        imports = [ module ];
        nix-bitcoin.versioning.releasedVersion = "0.2.2";
      };
      rtlOnly = { services.rtl = { enable = true; nodes.lnd.enable = true; }; };
      orchardOnly = { services.orchard.enable = true; };
    in {
      expr = {
        rtl = upgrade "The socket unit `rtl-proxy-*.socket` now takes" rtlOnly;
        orchard = upgrade "The socket unit `orchard-proxy-*.socket` now takes" orchardOnly;
        both = upgrade "The socket units `rtl-proxy-*.socket` and `orchard-proxy-*.socket` now take"
          { imports = [ rtlOnly orchardOnly ]; };
        netns = upgrade "now takes the `Slice`"
          { imports = [ rtlOnly ]; nix-bitcoin.netns-isolation.enable = true; };
        btcpayOnly = upgrade "now takes the `Slice`" { services.btcpayserver.enable = true; };
        acknowledged = hasNoticeAt "0.2.3" "The socket unit `rtl-proxy-*.socket` now takes" {
          imports = [ rtlOnly ];
          nix-bitcoin.versioning.releasedVersion = "0.2.3";
        };
      };
      expected = {
        rtl = true;
        orchard = true;
        both = true;
        netns = false;
        btcpayOnly = true;
        acknowledged = false;
      };
    };
    # Before 0.2.3, the Tor and i2pd socket units hashed a `BPFProgram` without
    # `ingress` or `egress` entries as an empty list
    testVersioningHeldSocketsSkipOtherBpfHooks = let
      # From released 0.2.2, so a notice left in 0.2.2 doesn't count
      upgrade = phrase: module: hasNoticeAt "0.2.2" phrase {
        imports = [ module ];
        nix-bitcoin.versioning.releasedVersion = "0.2.2";
      };
      phrase = "no longer copy a";
      tor = bpf: { imports = [ ../modules/presets/enable-tor.nix ]; systemd.services.tor.serviceConfig.BPFProgram = bpf; };
      i2p = bpf: { services.bitcoind = { enable = true; i2p = true; }; systemd.services.i2pd.serviceConfig.BPFProgram = bpf; };
    in {
      expr = {
        tor = upgrade phrase (tor [ "bind4:/sys/fs/bpf/nb-bind" ]);
        torIngress = upgrade phrase (tor [ "ingress:/sys/fs/bpf/nb-in" "bind4:/sys/fs/bpf/nb-bind" ]);
        torUnset = upgrade phrase { imports = [ ../modules/presets/enable-tor.nix ]; };
        i2pd = upgrade phrase (i2p [ "bind4:/sys/fs/bpf/nb-bind" ]);
        acknowledged = hasNoticeAt "0.2.3" phrase {
          imports = [ (tor [ "bind4:/sys/fs/bpf/nb-bind" ]) ];
          nix-bitcoin.versioning.releasedVersion = "0.2.3";
        };
      };
      expected = { tor = true; torIngress = false; torUnset = false; i2pd = true; acknowledged = false; };
    };
    # The proxy runs as RTL's user, which alone can reach RTL's socket. It has no
    # network of its own and can't see RTL's files, the secrets or the local resolvers.
    testRtlProxySandbox = let
      config = evaluate { services.rtl = { enable = true; nodes.lnd.enable = true; }; };
      proxy = config.systemd.services.rtl-proxy.serviceConfig;
    in {
      expr = {
        user = proxy.User or null;
        privateNetwork = proxy.PrivateNetwork or null;
        addressFamilies = proxy.RestrictAddressFamilies or null;
        # All masks fail closed, without a `-` prefix
        visible = lib.subtractLists (proxy.InaccessiblePaths or [])
          (config.nix-bitcoin.lib.localResolverPaths
           ++ [ config.services.rtl.dataDir config.nix-bitcoin.secretsDir ]);
      };
      expected = {
        user = "rtl";
        privateNetwork = true;
        addressFamilies = "AF_UNIX";
        visible = [];
      };
    };
    # BTCPay Server gets RTL's relay, which can't open IP sockets, and the patched package
    testBtcpayserverProxySandbox = let
      config = evaluate { services.btcpayserver.enable = true; };
    in {
      expr = with config.systemd.services.btcpayserver-proxy.serviceConfig;
        [ (lib.hasInfix "/systemd-socket-proxyd --connections-max=4096 " ExecStart) LimitNOFILE
          RestrictAddressFamilies PrivateNetwork
          (lib.elem ../pkgs/btcpayserver/client-address.patch config.services.btcpayserver.package.patches) ];
      expected = [ true 32832 "AF_UNIX" true true ];
    };
    # Earlier versions copied the admin credentials of both backends to RTL.
    # RTL's start removes the copy of a backend that RTL doesn't use, as the rtl
    # user, who owns the macaroon dir also without lnd.
    testRtlUnusedCredentials = let
      removed = nodes: let
        config = evaluate { services.rtl = { enable = true; inherit nodes; }; };
        commands = config.systemd.services.rtl.serviceConfig.ExecStartPre;
      in map (copy: lib.any (command: lib.hasInfix "/bin/rm -f " command
                                      && lib.hasInfix "/var/lib/rtl/${copy}" command) commands)
        [ "macaroons/admin.macaroon" "clightning-admin-rune" ]
        ++ [ (lib.elem "d '/var/lib/rtl/macaroons' 0770 rtl rtl - -" config.systemd.tmpfiles.rules) ];
    in {
      expr = {
        both = removed { lnd.enable = true; clightning.enable = true; };
        lnd = removed { lnd.enable = true; };
        clightning = removed { clightning.enable = true; };
      };
      expected = {
        both = [ false false true ];
        lnd = [ false true true ];
        clightning = [ true false true ];
      };
    };
    # Before 0.2.0, RTL copied the admin credentials of its backends
    testVersioningRtlCredentials = let
      notices = nodes: map (phrase: hasNotice phrase { services.rtl = { enable = true; inherit nodes; }; })
        [ "RTL now gets its own lnd macaroon" "lnd restarts once" ];
    in {
      expr = {
        lnd = notices { lnd.enable = true; };
        clightning = notices { clightning.enable = true; };
        withoutRtl = hasNotice "RTL now gets its own lnd macaroon" { services.lnd.enable = true; };
        # Once 0.2.0 is released, a config at 0.2.0 doesn't get the notice
        acknowledged = hasNoticeAt "0.2.0" "RTL now gets its own lnd macaroon" {
          services.rtl = { enable = true; nodes.lnd.enable = true; };
          nix-bitcoin.versioning.releasedVersion = "0.2.0";
        };
      };
      expected = {
        lnd = [ true true ]; clightning = [ true false ]; withoutRtl = false; acknowledged = false;
      };
    };
    # lndconnect reads the lnd user's copy, so only the clnrest access is checked
    testVersioningOperatorAccess = {
      expr = {
        clnrest = hasOperatorAccessNotice operatorAccountOnion;
        lndOnly = hasOperatorAccessNotice {
          imports = [ lndconnectOnion ];
          users.users.alice.isNormalUser = true;
          nix-bitcoin.operator.name = "alice";
        };
        explicitAccess = hasOperatorAccessNotice operatorAccountGrant;
        # An operator account from outside `users.users`, for example via LDAP
        externalOperator = hasOperatorAccessNotice {
          imports = [ lndconnectOnion ];
          nix-bitcoin.operator.name = "alice";
          services.clightning = {
            enable = true;
            port = 9736;
            plugins.clnrest = { enable = true; lnconnect = { enable = true; onion = true; }; };
          };
        };
      };
      expected = {
        clnrest = true; lndOnly = false; explicitAccess = false; externalOperator = true;
      };
    };
    # Before 0.2.0, nix-bitcoin-wg-connect looked up the public IP when it got no host
    testVersioningWireguardConnectHost = {
      expr = {
        preset = hasWgConnectNotice wireguardLndconnect;
        noPreset = hasWgConnectNotice { services.lnd = { enable = true; lndconnect.enable = true; }; };
        before = hasNoticeAt "0.1.6" "`nix-bitcoin-wg-connect` from the WireGuard preset now needs"
          wireguardLndconnect;
        # Once 0.2.0 is released, a config at 0.2.0 doesn't get the notice
        acknowledged = hasNoticeAt "0.2.0" "`nix-bitcoin-wg-connect` from the WireGuard preset now needs" {
          imports = [ wireguardLndconnect ];
          nix-bitcoin.versioning.releasedVersion = "0.2.0";
        };
      };
      expected = { preset = true; noPreset = false; before = true; acknowledged = false; };
    };
    # Before 0.2.1, root ran bitcoin-cli and lightning-cli as root
    testVersioningCliRunsAsServiceUser = let
      bitcoinCli = "When root runs `bitcoin-cli`, it now runs as user";
      # Only configs with clightning get the sentences about its commands
      phrasesIn = module: map (phrase: hasNoticeAt "0.1.6" phrase module) [
        bitcoinCli
        "When root runs `lightning-cli` or `lnconnect-clnrest`, they run as user"
        "`lnconnect-clnrest` reads the admin rune and clnrest's cert only"
      ];
    in {
      expr = {
        bitcoind = phrasesIn { services.bitcoind.enable = true; };
        clightning = phrasesIn { services.clightning.enable = true; };
        noBitcoind = hasNoticeAt "0.1.6" bitcoinCli { };
        acknowledged = hasNoticeAt "0.2.1" bitcoinCli {
          services.bitcoind.enable = true;
          nix-bitcoin.versioning.releasedVersion = "0.2.1";
        };
      };
      expected = {
        bitcoind = [ true false false ];
        clightning = [ true true true ];
        noBitcoind = false;
        acknowledged = false;
      };
    };
    # Before 0.2.1, an empty `--host` with `--localhost` or `--localip` gave a local URL in onion mode
    testVersioningLndconnectNeedsOnionAddress = let
      phrase = subject: "With `onion`, ${subject} when the onion address file is missing";
      clnrestOnion = {
        services.clightning = {
          enable = true;
          plugins.clnrest = { enable = true; lnconnect = { enable = true; onion = true; }; };
        };
      };
    in {
      expr = {
        lnd = hasNoticeAt "0.2.0" (phrase "`lndconnect` now fails") lndconnectOnion;
        clnrest = hasNoticeAt "0.2.0" (phrase "`lnconnect-clnrest` now fails") clnrestOnion;
        both = hasNoticeAt "0.2.0" (phrase "`lndconnect` and `lnconnect-clnrest` now fail") {
          imports = [ lndconnectOnion clnrestOnion ];
          services.clightning.port = 9736;
        };
        noOnion = hasNoticeAt "0.2.0" "when the onion address file is missing" {
          services.lnd = { enable = true; lndconnect.enable = true; };
        };
        acknowledged = hasNoticeAt "0.2.1" (phrase "`lndconnect` now fails") {
          imports = [ lndconnectOnion ];
          nix-bitcoin.versioning.releasedVersion = "0.2.1";
        };
        # Without the module that defines the wrapper options
        disabledModule = hasNoticeAt "0.2.0" "when the onion address file is missing" {
          disabledModules = [ ../modules/lndconnect.nix ];
          services.lnd.enable = true;
          services.clightning = { enable = true; plugins.clnrest.enable = true; port = 9736; };
        };
      };
      expected = {
        lnd = true; clnrest = true; both = true; noOnion = false; acknowledged = false; disabledModule = false;
      };
    };
    # Core Lightning 26.12.1 upgrades its database and changes clnrest's websocket runes
    testVersioningClightning26121 = let
      database = "which upgrades its database on the first";
      rune = "clnrest's websocket notification stream needs";
      phrasesAt = version: module: map (phrase: hasNoticeAt version phrase module) [ database rune ];
      phrasesIn = phrasesAt "0.2.2";
    in {
      expr = {
        clightning = phrasesIn { services.clightning.enable = true; };
        clnrest = phrasesIn { services.clightning = { enable = true; plugins.clnrest.enable = true; }; };
        noClightning = phrasesIn { services.bitcoind.enable = true; };
        acknowledged = phrasesAt "0.2.3" {
          services.clightning = { enable = true; plugins.clnrest.enable = true; };
          nix-bitcoin.versioning.releasedVersion = "0.2.3";
        };
      };
      expected = {
        clightning = [ true false ];
        clnrest = [ true true ];
        noClightning = [ false false ];
        acknowledged = [ false false ];
      };
    };
    testOnionAccessRejectsUnknownUser = {
      expr = map (lib.hasInfix "no-such-user") (failedAssertions onionAccessUnknownUser);
      expected = [ true ];
    };
    testOnionAccessAcceptsLoginName = {
      expr = failedAssertions onionAccessRenamedUser;
      expected = [ ];
    };
    testOnionAccessRejectsDisabledUser = {
      expr = map (lib.hasInfix "disabled-user") (failedAssertions onionAccessDisabledUser);
      expected = [ true ];
    };
    # The hostname is read from the dir of the onion service, or from Tor's
    # default dir for a name without a `relay.onionServices` entry
    testOnionAddressesReadServiceDir = let
      script = (evaluate {
        nix-bitcoin.onionAddresses.access.alice = [ "custom" "keyed" "external" ];
        services.tor.relay.onionServices = {
          custom.path = "/var/lib/tor/custom onion";
          keyed.secretKey = "/run/keys/onion-key";
        };
      }).systemd.services.onion-addresses.script;
    in {
      expr = map (line: lib.hasInfix "writeOnionAddress ${line} " script)
        [ "'custom' '/var/lib/tor/custom onion'/hostname" "'keyed' /run/tor/onion/keyed/hostname"
          "'external' /var/lib/tor/onion/external/hostname" ];
      expected = [ true true true ];
    };
    # Only the hostname files are waited for, not Tor's state file
    testOnionAddressesNoStateWait = let
      script = (evaluate {
        nix-bitcoin.onionAddresses.access.alice = [ "custom" ];
        services.tor.settings.DataDirectory = "/var/lib/tor/site state";
      }).systemd.services.onion-addresses.script;
    in {
      expr = lib.hasInfix "/state" script;
      expected = false;
    };
    # Before 0.1.6, the access could name users that aren't defined or enabled in `users.users`
    testVersioningOnionAccessUndefinedUser = {
      expr = {
        undefined = hasAccessUsersNotice onionAccessExternalUser;
        current = passesVersionCheckAt releasedVersion onionAccessExternalUser;
        currentFails = map (lib.hasInfix "external-user")
          (failedAssertions (evaluate {
            imports = [ onionAccessExternalUser ];
            nix-bitcoin.configVersion = releasedVersion;
          }));
        defined = hasAccessUsersNotice onionAccessLoginName;
        disabled = hasAccessUsersNotice {
          users.users.disabled-user = { isNormalUser = true; enable = false; };
          nix-bitcoin.onionAddresses.access."disabled-user" = [ "bitcoind" ];
        };
      };
      expected = {
        undefined = true; current = true; currentFails = [ true ]; defined = false; disabled = true;
      };
    };
    testTorEnforceAllowsOnlyLocalhost = {
      expr = getNetworkRestriction torEnforced "electrs";
      expected = {
        allow = [ "127.0.0.1/32" "::1/128" ];
        inaccessible = [ "/run/nscd" "/run/systemd/resolve" "/run/dbus" ];
      };
    };
    testTorEnforceAllowsOnlyNetnsAddresses = {
      expr = map (getNetworkRestriction torEnforcedNetns) [ "electrs" "charge-lnd" ];
      expected = lib.replicate 2 {
        allow = [ "127.0.0.1/32" "::1/128" "169.254.7.0/24" ];
        inaccessible = [ "/run/nscd" "/run/systemd/resolve" "/run/dbus" ];
      };
    };
    testTorEnforceMasksAvahiWhenEnabled = {
      expr = (getNetworkRestriction torEnforcedAvahi "electrs").inaccessible;
      expected = [ "/run/nscd" "/run/systemd/resolve" "/run/dbus" "/run/avahi-daemon" ];
    };
    testNoTorEnforceKeepsNetwork = {
      expr = getNetworkRestriction bitcoin "bitcoind";
      expected = { allow = "any"; inaccessible = []; };
    };
    testResolverDirsCreated = {
      # The fail-closed masks have no `-` prefix, so each directory must exist or
      # the unit won't start; they're created independently of their resolver,
      # also without `tor.enforce`, for custom units with the restriction.
      expr = map (config: map (rule: builtins.elem rule config.systemd.tmpfiles.rules) [
        "d /run/nscd 0755 nscd nscd -"
        "d /run/systemd/resolve 0755 root root -"
        "d /run/dbus 0755 root root -"
      ]) [ torEnforced bitcoin modulesOnly ];
      expected = lib.replicate 3 [ true true true ];
    };
    testResolverDirCreatedForResolved = {
      # With resolved enabled the resolve dir is created under resolved's user
      expr = builtins.elem "d /run/systemd/resolve 0755 systemd-resolve systemd-resolve -"
        (evaluate {
          imports = [ ../modules/presets/enable-tor.nix ];
          services.electrs.enable = true;
          services.resolved.enable = true;
        }).systemd.tmpfiles.rules;
      expected = true;
    };
    testNscdKeepsRuntimeDirectory = {
      # Also without `tor.enforce`, for custom units with the restriction
      expr = map (config: config.systemd.services.nscd.serviceConfig.RuntimeDirectoryPreserve or null)
        [ torEnforced bitcoin modulesOnly ];
      expected = [ true true true ];
    };
    testNscdStalePidRemovedForGlibc = {
      # Only glibc's nscd keeps a pid file in the preserved directory
      expr = map (enableNsncd: lib.any (lib.hasInfix "rm -f /run/nscd/nscd.pid") (lib.toList
        ((evaluate { services.nscd.enableNsncd = enableNsncd; })
          .systemd.services.nscd.serviceConfig.ExecStartPre or [])))
        [ true false ];
      expected = [ false true ];
    };
    testNetnsRejectsMetadataAddressblock = {
      expr = map (block: builtins.any (lib.hasInfix "must not be 169 or 170") (failedAssertions (evaluate {
        services.bitcoind.enable = true;
        nix-bitcoin.netns-isolation = { enable = true; addressblock = block; };
      }))) [ 1 169 170 ];
      expected = [ false true true ];
    };
    testTorEnforceMigration = {
      expr = map (module: !(hasNotice "Services with `tor.enforce`" module)) [
        { services.bitcoind.enable = true; }
        { services.charge-lnd.enable = true; }
        { imports = [ ../modules/presets/enable-tor.nix ]; services.bitcoind.enable = true; }
        # Only nbxplorer enforces Tor. Its unit is created by btcpayserver.enable,
        # even when the internal nbxplorer.enable is false.
        {
          imports = [ ../modules/presets/enable-tor.nix ];
          services.bitcoind.tor.enforce = false;
          services.btcpayserver.enable = true;
          services.nbxplorer.enable = lib.mkForce false;
        }
      ];
      expected = [ true false false false ];
    };
    testSecureNodeSshKeysOnly = {
      expr = {
        preset = getSshPasswordLogin (secureNodeSsh {});
        explicit = getSshPasswordLogin (secureNodeSsh sshPasswordLogin);
        withoutPreset = getSshPasswordLogin { services.openssh.enable = true; };
      };
      expected = {
        preset = lib.genAttrs sshPasswordOptions (_: false);
        explicit = sshPasswordLogin;
        withoutPreset = sshPasswordLogin;
      };
    };
    # Before 0.2.0, the preset kept the NixOS defaults, which allow passwords
    testVersioningSecureNodeSshPasswords = {
      expr = {
        presetAndSshd = hasSshPasswordNotice (secureNodeSsh {});
        sshdDisabled = hasSshPasswordNotice {
          imports = [ (secureNodeSsh {}) ];
          services.openssh.enable = lib.mkForce false;
        };
        withoutPreset = hasSshPasswordNotice { services.openssh.enable = true; };
        # Once 0.2.0 is released, a config at 0.2.0 doesn't get the notice
        acknowledged = hasNoticeAt "0.2.0" "so sshd accepts only keys" {
          imports = [ (secureNodeSsh {}) ];
          nix-bitcoin.versioning.releasedVersion = "0.2.0";
        };
      };
      expected = { presetAndSshd = true; sshdDisabled = false; withoutPreset = false; acknowledged = false; };
    };
    testMempoolCustomUser = {
      expr = with customMempoolUser; {
        service = systemd.services.mempool.serviceConfig.User;
        database = services.mempool.settings.DATABASE.USERNAME or null;
        mysql = map (user: user.name) services.mysql.ensureUsers;
      };
      expected = {
        service = "mempool-custom";
        database = "mempool-custom";
        mysql = [ "mempool-custom" ];
      };
    };
    testFeeadjusterFollowsClightningUser = {
      expr = with customClightningUser.systemd.services.clightning-feeadjuster.serviceConfig; {
        user = User;
        quotedDataDir = lib.hasInfix "--lightning-dir '/var/lib/cln custom' feeadjust" ExecStart;
      };
      expected = { user = "cln-custom"; quotedDataDir = true; };
    };
    testBtcpayserverJoinsClightningGroup = {
      expr = lib.elem "cln-rpc" btcpayserverCustomClightningGroup.users.users.btcpayserver.extraGroups;
      expected = true;
    };
    # setup-secrets fails for every secret when an owner doesn't exist
    testBtcpayserverAdminPasswordOwner = {
      expr = with btcpayserverCustomUser; {
        inherit (nix-bitcoin.secrets.btcpayserver-admin-password) user group;
        userExists = users.users ? btcpay-custom;
        groupExists = users.groups ? payments;
      };
      expected = { user = "btcpay-custom"; group = "payments"; userExists = true; groupExists = true; };
    };
    testBtcpayserverAdminRootpath = {
      expr = map btcpayserverAdminHealthUrl [ null "/" "btcpay" "/btcpay" "btcpay/" ];
      expected = [
        "http://127.0.0.1:23000/api/v1/health"
        "http://127.0.0.1:23000/api/v1/health"
        "http://127.0.0.1:23000/btcpay/api/v1/health"
        "http://127.0.0.1:23000/btcpay/api/v1/health"
        "http://127.0.0.1:23000/btcpay/api/v1/health"
      ];
    };
    # Before 0.2.0, group clightning could write the clightning data dir
    testVersioningClightningDataDir = {
      expr = map (hasNotice "Core Lightning data dir (`services.clightning.dataDir`) is no longer") [
        { services.clightning.enable = true; }
        { services.btcpayserver = { enable = true; lightningBackend = "clightning"; }; }
        { services.lnd.enable = true; }
      ];
      expected = [ true true false ];
    };
    # Before 0.2.0, bitcoind had a sysperms option, which Bitcoin Core ignores,
    # and dataDirReadableByGroup followed a blocks dir symlink
    testVersioningBitcoindGroupRead = {
      expr = {
        sysperms = map (hasNotice "`services.bitcoind.sysperms` has been removed") [
          { services.bitcoind.sysperms = true; }
          { services.bitcoind.enable = true; }
        ];
        removed = lib.any (lib.hasInfix "services.bitcoind.sysperms")
          (failedAssertions (evaluate { services.bitcoind.sysperms = false; }));
        symlink = map (hasNotice "of a blocks dir that is a symlink") [
          { services.bitcoind = { enable = true; dataDirReadableByGroup = true; }; }
          { services.bitcoind = { enable = true; dataDirReadableByGroup = true; network = "regtest"; }; }
          { services.bitcoind.enable = true; }
        ];
      };
      expected = { sysperms = [ true false ]; removed = true; symlink = [ true false false ]; };
    };
    testBitcoindGroupReadWaitsForNetworkMount = {
      expr = map (network: (evaluate {
        services.bitcoind = {
          inherit network;
          enable = true;
          dataDirReadableByGroup = true;
          dataDir = "/srv/bitcoin data";
        };
      }).systemd.services.bitcoind-group-read.unitConfig.RequiresMountsFor)
        [ "mainnet" "regtest" "signet" "testnet4" ];
      expected = [
        [ ''"/srv/bitcoin data/blocks/index"'' ]
        [ ''"/srv/bitcoin data/regtest/blocks/index"'' ]
        [ ''"/srv/bitcoin data/signet/blocks/index"'' ]
        [ ''"/srv/bitcoin data/testnet4/blocks/index"'' ]
      ];
    };
    testLndMacaroonRootKeyIds = let
      info = ''{"entity":"info","action":"read"}'';
      onchain = ''{"entity":"onchain","action":"read"}'';
      listUnspent = ''{"entity":"uri","action":"/walletrpc.WalletKit/ListUnspent"}'';
      id = lndMacaroonId "app" "app" "${info},${onchain}";
      idWithOptional = permissions: optionalPermissions: (lndMacaroon "app" {
        user = "app"; inherit permissions optionalPermissions;
      }).services.lnd.macaroons.app.rootKeyId;
    in {
      expr = {
        equivalent = map (permissions: lndMacaroonId "app" "app" permissions == id) [
          " ${onchain} ,\n${info}"
          "${info},${onchain},${info}"
          ''{"action":"read","entity":"info"},${onchain}''
        ] ++ [ (idWithOptional "${info},${onchain}" "" == id) ];
        changed = map (other: other != id) [
          (lndMacaroonId "app2" "app" "${info},${onchain}")
          (lndMacaroonId "app" "app2" "${info},${onchain}")
          (lndMacaroonId "app" "app" info)
          (lndMacaroonId "app" "app" ''${info},{"entity":"onchain","action":"write"}'')
          (idWithOptional "${info},${onchain}" listUnspent)
        ];
        # A permission that becomes optional gives a new ID too
        moved = idWithOptional "${info},${onchain}" listUnspent
          != idWithOptional "${info},${onchain},${listUnspent}" "";
        # The ID from before optional permissions, which deployed macaroons use
        unchanged = id == "7954054930408256540";
        # 0x6e62000000000000 to 0x6e62ffffffffffff
        inRange = builtins.stringLength id == 19
          && id >= "7953919891889717248" && id <= "7954201366866427903";
      };
      expected = {
        equivalent = [ true true true true ];
        changed = [ true true true true true ];
        moved = true;
        unchanged = true;
        inRange = true;
      };
    };
    testLndMacaroonRejectsInvalidPermissions = {
      expr = map (permissions:
        map (lib.hasInfix "services.lnd.macaroons.app.permissions must be")
          (failedAssertions (lndMacaroon "app" { user = "app"; inherit permissions; }))
      ) [
        ""
        ''"info:read"''
        ''{"entity":"info"}''
        ''{"entity":"info","action":1}''
        ''{"entity":"info","action":"read","caveat":"x"}''
        ''{"entity":"uri","action":"/a:b"}''
      ];
      expected = [ [ true ] [ true ] [ true ] [ true ] [ true ] [ true ] ];
    };
    # Only `uri` permissions can be optional
    testLndMacaroonRejectsInvalidOptionalPermissions = {
      expr = map (optionalPermissions:
        map (lib.hasInfix "services.lnd.macaroons.app.optionalPermissions must be")
          (failedAssertions (lndMacaroon "app" {
            user = "app";
            permissions = ''{"entity":"info","action":"read"}'';
            inherit optionalPermissions;
          }))
      ) [
        ""
        ''{"entity":"uri","action":"/walletrpc.WalletKit/ListUnspent"}''
        ''{"entity":"info","action":"read"}''
        ''"uri:/walletrpc.WalletKit/ListUnspent"''
        ''{"entity":"uri","action":"/a:b"}''
        ''{"entity":"uri","action":""}''
      ];
      expected = [ [] [] [ true ] [ true ] [ true ] [ true ] ];
    };
    testLndMacaroonRejectsUnsafeNames = let
      # `<name>.macaroon` must fit the 255 byte limit for file names
      nameOfLength = length: lib.concatStrings (lib.genList (_: "a") length);
    in {
      expr = map (name:
        map (lib.hasInfix "may only contain letters")
          (failedAssertions (lndMacaroon name { user = "app"; permissions = ''{"entity":"info","action":"read"}''; }))
      ) [ "../lnd/app" "a/b" ".app" "my app" "app.v2" (nameOfLength 246) (nameOfLength 247) ];
      expected = [ [ true ] [ true ] [ true ] [ true ] [] [] [ true ] ];
    };
    testReplicationWarnsWithoutHostKeyCheck = {
      expr = map (replication: builtins.length (replicationHostKeyWarnings replication)) [
        { sshfs.destination = "user@host:dir"; }
        { sshfs = { destination = "user@host:dir"; sshOptions = [ "StrictHostKeyChecking = No" ]; }; }
        { sshfs = { destination = "user@host:dir"; sshOptions = [ "reconnect,stricthostkeychecking=off" ]; }; }
        { local.directory = "/var/backup/cln"; sshfs.sshOptions = [ "StrictHostKeyChecking=no" ]; }
      ];
      expected = [ 0 1 1 0 ];
    };
    # Before 0.2.1, group clightning could write the replication dirs
    testVersioningClightningReplicationDirs = let
      phrase = "can no longer write the Core Lightning replication";
      dirsNotice = dirs: hasNotice "dirs ${dirs}. Only clightning writes there.";
      local = "`services.clightning.replication.local.directory`";
      cache = "`/var/cache/clightning-replication`";
      localDir.local.directory = "/var/backup/clightning";
    in {
      expr = {
        local = dirsNotice local (clightningReplication localDir);
        localEncrypted = dirsNotice "${local} and ${cache}"
          (clightningReplication (localDir // { encrypt = true; }));
        sshfs = dirsNotice cache (clightningReplication { sshfs.destination = "user@host:dir"; });
        noSetup = hasNotice phrase
          (clightningReplication { local = localDir.local // { setupDirectory = false; }; });
        replicationOff = hasNotice phrase { services.clightning.enable = true; };
      };
      expected = { local = true; localEncrypted = true; sshfs = true; noSetup = false; replicationOff = false; };
    };
    # Each rule gives the device to the group and takes the `uaccess` tag away,
    # which would give it to the active local session too
    # The Ledger rules match every product of vendor 2c97 and the HW.1 IDs of
    # vendor 2581, as systemd's hwdb does
    testHardwareWalletRulesUseOnlyTheGroup = {
      expr = map (lines: {
        count = builtins.length lines;
        groupOnly = lib.all (line: lib.hasInfix ''GROUP="hardware-wallets"'' line
          && lib.hasInfix ''TAG-="uaccess"'' line && !lib.hasInfix ''TAG+="uaccess"'' line) lines;
        ledgerVendorWide = lib.any (line: lib.hasInfix ''"2c97"'' line && !lib.hasInfix "idProduct" line) lines;
        ledgerHw1 = lib.any (line: lib.hasInfix ''"2581"'' line && lib.hasInfix "1b7c|2b7c|3b7c|4b7c" line) lines;
      }) hardwareWalletRules;
      expected = [
        { count = 2; groupOnly = true; ledgerVendorWide = true; ledgerHw1 = true; }
        { count = 5; groupOnly = true; ledgerVendorWide = false; ledgerHw1 = false; }
      ];
    };
    testTrezorBridgeIsOptIn = let
      # The bridge enabled directly, which our rules keep from the device
      # unless trezord gets the group some other way
      trezord = module: { imports = [ trezor module ]; services.trezord.enable = true; };
      group = "hardware-wallets";
    in {
      expr = map trezorBridge [
        trezor
        trezorWithBridge
        { services.hardware-wallets.trezorBridge = true; }
        (trezord {})
        (trezord { users.users.trezord.extraGroups = [ group ]; })
        (trezord { users.groups.${group}.members = [ "trezord" ]; })
        (trezord { systemd.services.trezord.serviceConfig.Group = group; })
        (trezord { systemd.services.trezord.serviceConfig.SupplementaryGroups = group; })
        (trezord { systemd.services.trezord.serviceConfig.SupplementaryGroups = "audio ${group}"; })
        (trezord { services.hardware-wallets.group = "trezord"; })
        # The nixpkgs rules alone give the device to trezord
        { services.trezord.enable = true; }
      ];
      expected = [
        { enable = false; groups = null; warnings = 0; }
        { enable = true; groups = [ group ]; warnings = 0; }
        { enable = false; groups = null; warnings = 0; }
        { enable = true; groups = null; warnings = 1; }
        { enable = true; groups = null; warnings = 0; }
        { enable = true; groups = null; warnings = 0; }
        { enable = true; groups = null; warnings = 0; }
        { enable = true; groups = group; warnings = 0; }
        { enable = true; groups = "audio ${group}"; warnings = 0; }
        { enable = true; groups = null; warnings = 0; }
        { enable = true; groups = null; warnings = 0; }
      ];
    };
    testVersioningHardwareWalletAccess = {
      expr = map (module: map (phrase: hasNotice phrase module) [
        "are now available only to members of group"
        "The Trezor Bridge (trezord) no longer runs"
      ]) [
        trezor
        trezorWithBridge
        # The bridge enabled directly keeps running, and a warning covers it
        { imports = [ trezor ]; services.trezord.enable = true; }
        { services.hardware-wallets.ledger = true; }
        { services.trezord.enable = true; }
      ];
      expected = [ [ true true ] [ true false ] [ true false ] [ true false ] [ false false ] ];
    };
    # Without its disk, a local replica would land on the disk below the mount point
    testReplicationRequiresLocalMounts = {
      expr = map replicationRequiredMounts [
        { local.directory = "/mnt/replica"; }
        { local.directory = "/mnt/replica"; encrypt = true; }
        { sshfs.destination = "user@host:dir"; encrypt = true; }
      ];
      expected = [
        { clightning = [ ''"/mnt/replica"'' ]; clightning-replication-mounts = null; }
        { clightning = [ ''"/mnt/replica"'' ]; clightning-replication-mounts = [ ''"/mnt/replica"'' ]; }
        { clightning = null; clightning-replication-mounts = null; }
      ];
    };
    # systemd splits these paths at whitespace and expands `%` specifiers, and `$`
    # in commands
    testReplicationQuotesLocalDirectory = let
      inherit (replicationUnits { local.directory = ''/mnt/backup disk/"a" \b %c $d''; }) clightning;
      quoted = ''"/mnt/backup disk/\"a\" \\b %%c $d"'';
      # Runs first, without `$` expansion
      localDirMode = builtins.head clightning.serviceConfig.ExecStartPre;
    in {
      expr = {
        requiresMountsFor = clightning.unitConfig.RequiresMountsFor;
        readWritePaths = lib.elem quoted clightning.serviceConfig.ReadWritePaths;
        localDirMode = lib.hasPrefix "-:" localDirMode && lib.hasSuffix "/bin/chmod ug-s,go-w ${quoted}" localDirMode;
      };
      expected = { requiresMountsFor = [ quoted ]; readWritePaths = true; localDirMode = true; };
    };
    # Like testReplicationQuotesLocalDirectory, for barkd and its backup unit.
    # With the bitcoind chain source, a switch runs setup-secrets before barkd,
    # which reads its RPC password.
    # barkd's tmpfiles rule takes over its data dir, so it must not be a shared one
    testBarkdRejectsSharedDataDir = {
      expr = map (dataDir: failsWith "must be a directory of barkd's own" (evaluate {
        services.barkd = { enable = true; inherit dataDir; };
      })) [ "/" "/var/lib" "//var//lib/." "/var/lib/barkd/.." "/var/lib/barkd" "/var/lib/barkd/./" ];
      expected = [ true true true true false false ];
    };
    testBarkdQuotesDataDir = let
      config = evaluate {
        services.bitcoind.network = "regtest";
        services.barkd = {
          enable = true;
          network = "regtest";
          chainSource = "bitcoind";
          arkServer = "http://127.0.0.1:3535";
          dataDir = ''/var/lib/Bark Wallet's "a" \b %c $d'';
        };
        services.backups.enable = true;
      };
      inherit (config.systemd.services) barkd barkd-backup;
      quoted = ''"/var/lib/Bark Wallet's \"a\" \\b %%c $d"'';
    in {
      expr = {
        execStart = lib.hasInfix ''--datadir "/var/lib/Bark Wallet's \"a\" \\b %%c $$d" \'' barkd.serviceConfig.ExecStart;
        readWritePaths = map (unit: lib.elem quoted unit.serviceConfig.ReadWritePaths) [ barkd barkd-backup ];
        tmpfiles = lib.elem "d ${quoted} 0700 barkd barkd - -" config.systemd.tmpfiles.rules;
        startsAfterSecrets = map (builtins.elem "nix-bitcoin-secrets.target") [ barkd.wants barkd.after ];
      };
      expected = { execStart = true; readWritePaths = [ true true ]; tmpfiles = true; startsAfterSecrets = [ true true ]; };
    };
    # Before 0.2.0, clightning started without the mount of its local replica
    testVersioningReplicationLocalMounts = let
      onDisk = replicationToLocalMounts "/mnt/replica" [ "/mnt/replica" ];
    in {
      expr = {
        onDisk = hasReplicationMountNotice onDisk;
        onRoot = hasReplicationMountNotice (replicationToLocalMounts "/var/backup/clightning" [ ]);
        sshfs = hasReplicationMountNotice (clightningReplication { sshfs.destination = "user@host:dir"; });
        previous = hasNoticeAt "0.1.6" "clightning now requires the mounts for" onDisk;
        # Once 0.2.0 is released, a config at 0.2.0 doesn't get the notice
        acknowledged = hasNoticeAt "0.2.0" "clightning now requires the mounts for" {
          imports = [ onDisk ];
          nix-bitcoin.versioning.releasedVersion = "0.2.0";
        };
      };
      expected = { onDisk = true; onRoot = true; sshfs = false; previous = true; acknowledged = false; };
    };
  };
  failures = lib.debug.runTests tests;
in
if failures != [] then
  throw "Configuration tests failed: ${builtins.toJSON failures}"
else
  pkgs.runCommand "nix-bitcoin-configuration-tests" {
    passthru.testCount = builtins.length (builtins.attrNames tests);
  } ''
    ${pkgs.python3}/bin/python ${./torify-test.py} \
      ${customTorClient.nix-bitcoin.torify}/bin/torify ${pkgs.curl}/bin/curl

    mkdir secrets run
    echo secret > secrets/bitcoin-rpcpassword-privileged
    sed -e "s|@secretsDir@|$PWD/secrets|g; s|/run/bitcoind/|$PWD/run/|g" ${remotePresetPreStart} > prestart.sh
    USER=bitcoin bash -eu prestart.sh
    if [[ $(< run/.cookie) != ${lib.escapeShellArg "${remoteRpcUser}:secret"} ]]; then
      echo "bitcoind-remote preset doesn't write the RPC credentials to the cookie file:" >&2
      cat run/.cookie >&2
      exit 1
    fi
    if [[ $(stat -c %a run/.cookie) != 640 ]]; then
      echo "bitcoind-remote preset gives the cookie file mode $(stat -c %a run/.cookie)" >&2
      exit 1
    fi
    rm secrets/bitcoin-rpcpassword-privileged
    if USER=bitcoin bash -eu prestart.sh 2>/dev/null; then
      echo "bitcoind-remote preset doesn't fail without the RPC password" >&2
      exit 1
    fi
    # The preset runs no local bitcoind, so it has no key of bitcoind's onion service
    if grep -qF onion_v3_private_key ${onionKeyWarning remoteBitcoind}; then
      echo "bitcoind-remote preset warns about bitcoind's onion service key" >&2
      exit 1
    fi

    # rbitcoin's tmpfiles rules create its data directories under their
    # literal names (no unescaping, no `%m` for the machine id)
    (
      fail() { echo "rbitcoin tmpfiles: $*" >&2; exit 1; }
      sed 's/ rbitcoin rbitcoin / - - /; s/ rbitcoin-space rbitcoin-space / - - /' ${rbitcoinTmpfiles} \
        > rbitcoin-tmpfiles.conf
      mkdir tmpfiles-root
      ${pkgs.systemd}/bin/systemd-tmpfiles --create --root="$PWD/tmpfiles-root" "$PWD/rbitcoin-tmpfiles.conf" \
        || fail "systemd-tmpfiles rejected the rules"
      [[ -d "tmpfiles-root/srv/Node's archive" ]] || fail "no dataDir"
      [[ -d 'tmpfiles-root/srv/Bitcoin Archive %m \ "x"' ]] || fail "no coldDataDir"
      [[ -d "tmpfiles-root/srv/Explorer's store %m" ]] || fail "no rbitcoin-space dataDir"
      [[ $(find tmpfiles-root -mindepth 2 | wc -l) == 3 ]] || fail "other paths: $(find tmpfiles-root)"
    )

    # The port check's awk program on `ss` lines
    ${lib.concatImapStrings (i: c: ''
      if printf '%s\n' ${lib.escapeShellArgs c.lines} | sed '/^$/d' \
          | ${pkgs.gawk}/bin/awk -v mine=" 1 " ${lib.escapeShellArg c.program}; then
        owned=true
      else
        owned=false
      fi
      if [[ $owned != ${lib.boolToString c.owned} ]]; then
        echo "rbitcoin port check case ${toString i}: owned=$owned" ${lib.escapeShellArgs c.lines} >&2
        exit 1
      fi
    '') rbitcoinPortCheckCases}

    # The replication SSH key is created when it's absent. An empty key, or a
    # symlink to a missing file, fails and is kept. A missing, empty or wrong
    # `.pub` is rebuilt from an unencrypted key.
    mkdir gen
    (
      cd gen
      key=clightning-replication-ssh-key
      fail() { echo "Replication SSH key: $*" >&2; exit 1; }
      ${replicationGenerator}
      [[ -z $(find . -name "$key.??????") ]] || fail "a temp file or dir was left behind"
      pub=$(< $key.pub)
      for breakPub in "rm $key.pub" ": > $key.pub" "echo ssh-ed25519 wrong > $key.pub"; do
        eval "$breakPub"
        ${replicationGenerator}
        [[ $(< $key.pub) == "$pub" ]] || fail "'$breakPub' wasn't repaired"
      done
      : > $key
      if ${replicationGenerator} 2> err; then fail "an empty key was accepted"; fi
      grep -q "Key file '$key' is empty" err || fail "unexpected error: $(< err)"
      [[ ! -s $key ]] || fail "an empty key was replaced"
      rm $key && ln -s missing $key
      if ${replicationGenerator} 2> /dev/null; then fail "a symlink to a missing key was accepted"; fi
      [[ -L $key ]] || fail "a symlink to a missing key was replaced"
      # Identities whose private key can't be read here keep their `.pub`: an
      # encrypted key, and a public key whose private key is in an SSH agent
      rm $key && ${pkgs.openssh}/bin/ssh-keygen -t ed25519 -q -N secret -C "" -f $key
      publicKey=$(< $key.pub)
      for identity in encrypted public-only; do
        if [[ $identity == public-only ]]; then echo "$publicKey" > $key; fi
        echo kept > $key.pub
        ${replicationGenerator} || fail "the $identity identity failed"
        [[ $(< $key.pub) == kept ]] || fail "the .pub of the $identity identity was changed"
      done
    )

    # Other alt names make a new cert from the same key, also when the new
    # ones, read as a pattern, match the old ones
    mkdir cert
    (
      cd cert
      ${lndCertGenerator "a.example.com"}
      keyPub=$(${pkgs.openssl}/bin/openssl pkey -in lnd-key -pubout)
      ${lndCertGenerator "*.example.com"}
      ${pkgs.openssl}/bin/openssl x509 -noout -ext subjectAltName -in lnd-cert | grep -qF 'DNS:*.example.com' \
        || { echo "makeCert kept the cert with the old alt names" >&2; exit 1; }
      [[ $(${pkgs.openssl}/bin/openssl x509 -in lnd-cert -noout -pubkey) == "$keyPub" ]] \
        || { echo "makeCert made the new cert with another key" >&2; exit 1; }
      [[ $(< lnd-cert-alt-names) == ',DNS:*.example.com' ]] \
        || { echo "makeCert left lnd-cert-alt-names at '$(< lnd-cert-alt-names)'" >&2; exit 1; }
    )

    # The public address read stops the script when the command fails, also after
    # it printed an address, and when it prints nothing
    (
      fail() { echo "Public address read: $*" >&2; exit 1; }
      [[ $(bash ${publicAddressRead "echo 203.0.113.10 # comment"}) == "address: 203.0.113.10" ]] \
        || fail "a working command didn't give its address"
      if bash ${publicAddressRead "echo 203.0.113.10; false"} > read.out; then fail "a failing command was accepted"; fi
      [[ ! -s read.out ]] || fail "a failing command went on: $(< read.out)"
      if bash ${publicAddressRead "true"} > read.out 2> read.err; then fail "an empty address was accepted"; fi
      [[ ! -s read.out ]] || fail "an empty address went on: $(< read.out)"
      grep -qx "Error: services.lnd.getPublicAddressCmd printed no address" read.err \
        || fail "unexpected error: $(< read.err)"
    )

    # udevd sorts its rule files by name. On NixOS it reads them from
    # /etc/udev/rules.d, which also holds copies of systemd's own rules. The
    # hardware wallet rules must run after the nixpkgs Trezor rules and systemd's
    # uaccess rules, and before the rules that apply the uaccess tag.
    (
      rules=${hardwareWalletSystem.environment.etc."udev/rules.d".source}
      systemd=${hardwareWalletSystem.systemd.package}
      fail() { echo "Hardware wallet udev rules: $*" >&2; exit 1; }
      order=$(ls "$rules" | LC_ALL=C sort \
        | grep -E '^(51-trezor|70-uaccess|71-hardware-wallets-[a-z]+|73-seat-late)\.rules$' | tr '\n' ' ')
      expected="51-trezor.rules 70-uaccess.rules 71-hardware-wallets-ledger.rules 71-hardware-wallets-trezor.rules 73-seat-late.rules "
      [[ $order == "$expected" ]] || fail "unexpected order: $order"
      grep -qF 'ENV{ID_HARDWARE_WALLET}=="1", TAG+="uaccess"' "$rules/70-uaccess.rules" \
        || fail "70-uaccess.rules no longer tags hardware wallets, recheck our rules"
      grep -qF 'TAG=="uaccess' "$rules/73-seat-late.rules" \
        || fail "73-seat-late.rules no longer applies the uaccess tag, recheck our rules"
      $systemd/bin/udevadm verify --resolve-names=never "$rules"/71-hardware-wallets-*.rules \
        || fail "udevadm verify failed"
    )

    # The torrc check refuses each line that Tor reads as SocksPolicy or
    # %include or that assigns a value to SocksPortLines, and SOCKS ports that
    # bind the port that systemd holds or leave out the relay's socket, and
    # accepts the default torrc. The address check refuses an IPv4-mapped
    # address and accepts IPv4 and IPv6.
    (
      fail() { echo "Tor torrc check: $*" >&2; exit 1; }
      for result in ${toString (torrcRefused ++ [ torrcUnreadable ] ++ torrcAccepted
        ++ [ torAddressRefused ] ++ torAddressAccepted)}; do [[ -e $result ]]; done
      log=${torrcPortLinesMixed}/testBuildFailure.log
      grep -qF "torrc line 'SOCKSPort 127.0.0.1:9050' makes Tor bind" "$log" \
        && grep -qF "Tor refuses a value for SocksPortLines" "$log" \
        || fail "unexpected torrc check log: $(< "$log")"
      ! grep -qF "socksListenAddress.unix = null" "$log" \
        || fail "the torrc check offers unix = null for SocksPortLines: $(< "$log")"
    )

    # lnd reaches an IPv6 bitcoind RPC address and listens on one in brackets
    lndConf=${storePathIn "-lnd.conf" ipv6.systemd.services.lnd.preStart}
    grep -qxF 'bitcoind.rpchost=[::1]:8332' "$lndConf"
    grep -qxF 'listen=[::]:9735' "$lndConf"
    grep -qxF 'restlisten=[::]:8080' "$lndConf"

    # Bare IPv6 listeners are bracketed in generated service configs
    clnConf=${storePathIn "-config" ipv6Listeners.systemd.services.clightning.preStart}
    grep -qxF 'bind-addr=[::1]:9735' "$clnConf"
    grep -qxF 'bitcoin-rpcconnect=::1' "$clnConf"
    lnurlConf=${storePathIn "-unbeholden-lnurl.yaml" ipv6Listeners.systemd.services.unbeholden-lnurl.serviceConfig.ExecStart}
    grep -qE '^listen: .*\[::1\]:8081' "$lnurlConf"

    # `nix-bitcoin.torify` targets the TCP address and port that systemd holds,
    # while Tor itself binds the relay's Unix socket
    grep -qF -- '--address 127.0.0.1' ${torEnforced.nix-bitcoin.torify}/bin/torify
    grep -qF -- '--port 9050' ${torEnforced.nix-bitcoin.torify}/bin/torify
    grep -qF -- '--address 169.254.7.10' ${torEnforcedNetns.nix-bitcoin.torify}/bin/torify
    grep -qF -- '--port 9050' ${torEnforcedNetns.nix-bitcoin.torify}/bin/torify
    grep -qF -- '--address 127.0.0.2' ${torCustomSocks.nix-bitcoin.torify}/bin/torify
    grep -qF -- '--port 9150' ${torCustomSocks.nix-bitcoin.torify}/bin/torify

    echo '${toString (builtins.length (builtins.attrNames tests))} configuration tests passed' > "$out"
  ''
