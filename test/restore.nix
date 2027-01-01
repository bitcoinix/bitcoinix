# Run with ./test/run-tests.sh -s restore
{ flake, pkgs, makeTestVM }:
let
  base = {
    nixpkgs.pkgs = pkgs;
    system.stateVersion = "26.05";
    environment.systemPackages = with pkgs; [ jq curl ];
    virtualisation = { cores = 3; memorySize = 4096; diskSize = 4096; };
  };
  bitcoin = {
    imports = [ flake.nixosModules.default ];
    nix-bitcoin = {
      generateSecrets = true;
      revision = "0123456789abcdef0123456789abcdef01234567";
    };
    services.bitcoind = { enable = true; network = "regtest"; prune = 0; };
  };
  torClient = { lib, ... }: {
    services.tor.enable = true;
    services.tor.client.enable = true;
    nix-bitcoin.onionServices = lib.mkForce {};
    services.tor.relay.onionServices = lib.mkForce {};
    nix-bitcoin.onionAddresses.access = lib.mkForce {};
    nix-bitcoin.onionAddresses.services = lib.mkForce [];
  };
  node = {
    imports = [ bitcoin ];
    nix-bitcoin.onionServices.bitcoind.enable = true;
    services = {
      backups = { enable = true; frequency = "weekly"; };
      lnd.enable = true;
      btcpayserver = { enable = true; lightningBackend = "lnd"; };
      unbeholden-lnurl = {
        enable = true;
        settings.withdraw = [
          { id = "coffee"; domain = "example.org"; description = "Coffee"; amount = 1000000; }
        ];
      };
      cdk-mintd.enable = true;
      orchard.enable = true;
      clightning = {
        enable = true;
        port = 9736;
        extraConfig = ''
          disable-dns
          developer
          dev-bitcoind-poll=1
          allow-deprecated-apis=true
        '';
      };
    };
  };
in
makeTestVM {
  name = "restore";
  nodes = {
    old.imports = [ base node ];
    peer = {
      imports = [ base bitcoin ];
      virtualisation.memorySize = pkgs.lib.mkForce 1536;
      networking.firewall.allowedTCPPorts = [ 18444 9735 ];
      services.bitcoind = { listen = true; address = "0.0.0.0"; };
      services.lnd = { enable = true; address = "0.0.0.0"; };
    };
    # Deploy bitcoind and the Tor client first. Both configurations
    # use the same new disk, which starts without any bitcoinix services.
    new = {
      imports = [ base ];
      environment.systemPackages = [ pkgs.duplicity ];
      system.switch.enable = true;
      boot.loader.grub.enable = false;
      systemd.services.backdoor.restartIfChanged = false;
      specialisation.chain.configuration.imports = [ bitcoin torClient ];
      specialisation.full.configuration.imports = [ node torClient ];
    };
  };
  testScript = { nodes, ... }: ''
    wallet_cli = "${nodes.old.services.cdk-mintd.package}/bin/cdk-cli"
    peer_ip = "${nodes.peer.networking.primaryIPAddress}"
    restore_doc = "${../docs/service/restore.md}"
    lnd_doc = "${../docs/service/lnd.md}"
    cln_doc = "${../docs/service/clightning.md}"
    mint_doc = "${../docs/service/cdk-mint.md}"
    backup_doc = "${../docs/service/backups.md}"
    btcpay_doc = "${../docs/service/btcpayserver.md}"
    lnurl_doc = "${../docs/service/unbeholden-lnurl.md}"
    ${builtins.readFile ./restore.py}
    if "is_interactive" not in vars():
        test_restore()
  '';
}
