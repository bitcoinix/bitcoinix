# Upgrades a regtest node with real state from the last release to this checkout.
# You can run this test via `run-tests.sh -s upgrade` (new system at the next boot,
# like `nixos-rebuild boot`) and `run-tests.sh -s upgrade-switch` (`nixos-rebuild switch`).

{ flake, pkgs, makeTestVM, method }:
let
  inherit (pkgs.stdenv.hostPlatform) system;

  lastRelease = import ./last-release.nix;
  # Locked by `narHash`, so this is pure. It uses the release's own flake.lock. Not a
  # flake input, which would add the release and its nixpkgs to the lock file of every
  # user. Only evaluating this test fetches it.
  release = builtins.getFlake
    "github:bitcoinix/bitcoinix/${lastRelease.rev}?narHash=${lastRelease.narHash}";
  releasePkgs = release.inputs.nixpkgs.legacyPackages.${system};

  # The user's config, which stays the same across the upgrade
  userConfig = {
    nix-bitcoin = {
      generateSecrets = true;
      # The dir that the test suite's helpers use
      secretsDir = "/secrets";
      operator.enable = true;
      # The default is the commit of the flake. With a fixed value, commits with the same
      # files have the same test derivation.
      revision = "0123456789abcdef0123456789abcdef01234567";
      onionServices = {
        bitcoind.enable = true;
        btcpayserver.enable = true;
        clightning = { enable = true; public = true; };
        lnd = { enable = true; public = true; };
      };
    };
    services = {
      bitcoind = { enable = true; network = "regtest"; };
      lnd.enable = true;
      clightning = {
        enable = true;
        # Don't conflict with the lnd p2p port
        port = 9736;
        # Look for new blocks every second instead of every 30 s. `developer` also
        # disables deprecated APIs, which stay enabled on a user's node.
        extraConfig = ''
          developer
          dev-bitcoind-poll=1
          allow-deprecated-apis=true
        '';
      };
      btcpayserver = { enable = true; lightningBackend = "lnd"; };
    };
    system.stateVersion = "26.05";
    system.switch.enable = true;
    # The VM has no boot loader, but `switch` would install one
    boot.loader.grub.enable = false;
    # The test driver's shell, which must survive the switch that it runs
    systemd.services.backdoor.restartIfChanged = false;
    virtualisation = { memorySize = 4096; cores = 3; diskSize = 4096; };
  };

  # A user sets the config version of a release when upgrading to it
  mkNode = flake: pkgs: configVersion: {
    imports = [ flake.nixosModules.default userConfig ];
    nixpkgs.pkgs = pkgs;
    nix-bitcoin = { inherit configVersion; };
    # Used by the test script
    environment.systemPackages = with pkgs; [ curl jq ];
  };

  # Evaluate the new system with the test framework of its own nixpkgs, too
  new = (makeTestVM {
    name = "upgrade-new-system";
    nodes.machine = mkNode flake pkgs (import ../version.nix);
    testScript = "";
  }).nodes.machine;

  # The packages of the services by unit name
  packages = config: {
    inherit (config.nix-bitcoin.pkgs) bitcoind lnd clightning nbxplorer btcpayserver;
    tor = config.services.tor.package;
    postgresql = config.services.postgresql.package;
    btcpayserver-proxy = config.systemd.package;
  };
in
assert import "${release}/version.nix" == lastRelease.version;
import ./lib/make-test-vm.nix releasePkgs {
  name = "upgrade-${method}";

  nodes.machine = mkNode release releasePkgs lastRelease.version;

  testScript = { nodes, ... }: let
    data = {
      inherit method;
      packages = { old = packages nodes.machine; new = packages new; };
      new_system = new.system.build.toplevel;
      new_vm = "${new.system.build.vm}/bin/run-machine-vm";
      # Makes `wait_for_lnd_server` wait for the chain sync
      num_blocks = 110;
    };
  in ''
    # helpers.py imports modules for the whole test suite
    # ruff: noqa: F401
    import itertools
    import json

    with open("${pkgs.writeText "upgrade-test-data" (builtins.toJSON data)}") as f:
        test_data = json.load(f)
    enabled_tests: set = set()

    ${builtins.readFile ./suite/helpers.py}

    ${builtins.readFile ./upgrade-state.py}

    ${builtins.readFile ./upgrade.py}
    if not "is_interactive" in vars():
        test_upgrade()
  '';
}
