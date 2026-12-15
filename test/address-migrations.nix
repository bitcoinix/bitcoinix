{ lib, base }:
let
  migration = import ../modules/versioning/0.2.2/ip-option-types.nix;
  check = module: let
    system = base.extendModules { modules = [ module ]; };
  in (migration { inherit lib; inherit (system) config options; }).condition;
  valid = {
    services = {
      bitcoind = {
        enable = true;
        addnodes = [ "${lib.concatStrings (lib.replicate 52 "a")}.b32.i2p:0" ];
        rpc.allowip = [ "192.0.2.0/24" "::1" ];
      };
      clightning = { enable = true; plugins.clnrest.enable = true; };
      lnd = { enable = true; port = 9736; rpcAddress = lib.mkDefault "localhost"; };
      mempool.enable = true;
      unbeholden-lnurl = {
        enable = true;
        settings.outbound_proxy = "socks5://user:pass@127.0.0.1:9050";
      };
      unbeholden-wallet.enable = true;
      orchard.enable = true;
      rtl = { enable = true; nodes.lnd.enable = true; };
      btcpayserver.enable = true;
    };
  };
  # The settings that derive from Tor's SOCKS port and that this migration checks
  torClientUsers = {
    services = {
      bitcoind = { enable = true; tor.proxy = true; };
      clightning = { enable = true; tor.proxy = true; plugins.clboss.enable = true; };
      lnd = { enable = true; tor.proxy = true; port = 9736; };
      mempool = { enable = true; tor.proxy = true; };
      unbeholden-lnurl = { enable = true; tor.proxy = true; };
    };
  };
  mask = { services.bitcoind = { enable = true; rpc.allowip = [ "192.0.2.0/255.255.255.0" ]; }; };
  phrase = "Network option validation now rejects";
in {
  testAddressMigrationAffectedSettings = {
    expr = map check [
      mask
      { services.bitcoind = { enable = true; listen = true; address = "localhost"; }; }
      { services.bitcoind = { enable = true; listenWhitelisted = true; address = "localhost"; }; }
      { services.bitcoind = { enable = true; rpc.address = "localhost"; }; }
      { services.clightning = { enable = true; proxy = "localhost:9050"; }; }
      { services.electrs = { enable = true; address = "localhost"; }; }
      { services.lnd = { enable = true; certificate.extraIPs = [ "example.com" ]; }; }
      { services.mempool = { enable = true; frontend.port = 0; }; }
      { services.unbeholden-wallet = { enable = true; allowedClients = [ "proxy.example" ]; }; }
      { services.unbeholden-lnurl = {
          enable = true;
          settings.payments.clients.shop = { token_file = "/run/shop"; allowed_ips = [ "::1%lo" ]; };
        };
      }
      { services.clightning = { enable = true; plugins.clnrest = { enable = true; port = 0; }; }; }
      { services.clightning = {
          enable = true;
          replication = { enable = true; sshfs = { destination = "user@server:backup"; port = 0; }; };
        };
      }
      { imports = [ ../modules/presets/wireguard.nix ]; nix-bitcoin.wireguard.subnet = "10.256.0"; }
      { services.bitcoind.enable = true; nix-bitcoin.onionServices.bitcoind = { enable = true; externalPort = 0; }; }
      { services.mempool = { enable = true; tor.proxy = true; };
        services.tor = { enable = true; client.enable = true; client.socksListenAddress = lib.mkForce { unix = "/run/tor/socks"; }; };
      }
      { services.clightning = { enable = true; tor.proxy = true; plugins.clboss.enable = true; };
        services.tor = { enable = true; client.enable = true; client.socksListenAddress = lib.mkForce { addr = "[::1]"; port = 9050; }; };
      }
      # Explicit proxies without the Tor client
      { services.clightning = { enable = true; tor.proxy = true; proxy = "localhost:9050"; }; }
      { services.unbeholden-lnurl = { enable = true; tor.proxy = true; settings.outbound_proxy = "socks5://localhost:9050"; }; }
    ];
    expected = lib.replicate 18 true;
  };
  testAddressMigrationUnaffected = {
    expr = map check [
      {}
      valid
      { services.bitcoind = { enable = true; address = "localhost"; }; }
      { imports = [ ../modules/presets/bitcoind-remote.nix ];
        services.bitcoind = { enable = true; listen = true; address = "peer.example"; rpc.address = "rpc.example"; };
      }
      { imports = [ valid ]; nix-bitcoin.netns-isolation.enable = true; }
      # Invalid settings of disabled services are unused.
      { services.electrs.address = "localhost"; }
      # Only winning definitions count.
      { imports = [ mask ]; services.bitcoind.rpc.allowip = lib.mkForce [ "192.0.2.0/24" ]; }
      { services.bitcoind = { enable = true; rpc.allowip = lib.mkIf false [ "invalid" ]; }; }
      { services.mempool = { enable = true; tor.proxy = true; };
        services.tor = { enable = true; client.enable = true; client.socksListenAddress = lib.mkForce { addr = "[::1]"; port = 9150; }; };
      }
      # tor-proxy-needs-the-tor-client.nix reports these: Tor doesn't listen on
      # its SOCKS port, without the Tor client or without a matching SOCKSPort
      torClientUsers
      { imports = [ torClientUsers ../modules/presets/enable-tor.nix ];
        services.tor.client.socksListenAddress = { addr = "127.0.0.1"; port = 19150; unix = null; };
        services.tor.settings.SOCKSPort = lib.mkForce [ 19151 ];
      }
    ];
    expected = lib.replicate 11 false;
  };
  testAddressMigrationReleaseTransition = let
    eval = configVersion: releasedVersion: base.extendModules { modules = [ mask {
      nix-bitcoin = {
        inherit configVersion;
        versioning.releasedVersion = releasedVersion;
      };
    } ]; };
    draft = eval "0.2.1" "0.2.1";
    released = eval "0.2.1" "0.2.2";
    # Other modules' warnings and assertion messages can force invalid values.
    # Inspect versioning's output independently of those consumers.
    versioning = system: (import ../modules/versioning.nix {
      inherit lib;
      inherit (system) config options;
    }).config;
    blocks = system: lib.any (a: !a.assertion && lib.hasInfix phrase a.message)
      (versioning system).assertions;
  in {
    expr = {
      draftNotice = lib.any (lib.hasInfix phrase) (versioning draft).warnings;
      draftBlocks = blocks draft;
      releasedBlocks = blocks released;
      acknowledged = (eval "0.2.2" "0.2.2").config.nix-bitcoin.versioning.incompatibleChanges;
      unset = (eval null "0.2.1").config.nix-bitcoin.versioning.incompatibleChanges;
    };
    expected = { draftNotice = true; draftBlocks = false; releasedBlocks = true; acknowledged = []; unset = []; };
  };
}
