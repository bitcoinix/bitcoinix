# You can run this test via `run-tests.sh -s unbeholden-lnurl-key-switch`

makeTestVM: pkgs:
with pkgs.lib;
let
  baseConfig = {
    imports = [ ../modules/modules.nix ];
    system.switch.enable = true;
    nixpkgs.pkgs = pkgs;
    nix-bitcoin.generateSecrets = true;
    services.bitcoind.network = "regtest";
    services.unbeholden-lnurl = {
      enable = true;
      settings.addresses.test = {
        description = "Bitcoinix test";
        min_sendable = 1000;
        max_sendable = 1000000;
      };
    };
  };
in
makeTestVM {
  name = "unbeholden-lnurl-key-switch";

  nodes = let nodes = {
    machine = baseConfig;

    # The setting leads to the default file through a symlink, so bitcoinix
    # doesn't declare it, and setup-secrets makes it readable only by root
    linkedKey = {
      imports = [ baseConfig ];
      services.unbeholden-lnurl.settings.verify_key_file = "/run/lnurl-verify";
    };
  }; in nodes;

  testScript = { nodes, ... }: let
    systems = builtins.concatStringsSep ", "
      (mapAttrsToList (name: node: ''"${name}": "${node.system.build.toplevel}"'') nodes);
    cfg = nodes.machine.services.unbeholden-lnurl;
    key = "${nodes.machine.nix-bitcoin.secretsDir}/unbeholden-lnurl-verify";
  in ''
    systems = { ${systems} }

    def switch_to_system(system):
        return machine.execute(f"{systems[system]}/bin/switch-to-configuration test >&2")[0]

    def assert_lnurl_serves():
        machine.wait_for_unit("unbeholden-lnurl")
        machine.wait_until_succeeds("curl -fsS http://${cfg.address}:${toString cfg.port}/health")

    if not "is_interactive" in vars():
      machine.start()

      with subtest("the service reads its default key"):
          assert_lnurl_serves()
          machine.succeed("ln -s ${key} /run/lnurl-verify")

      with subtest("a link to the default key breaks the service"):
          switch_to_system("linkedKey")
          assert machine.succeed("stat -c %U ${key}").strip() == "root"
          # The switch may start the service first, so restart it to be sure
          since = machine.succeed("date +%s.%N").strip()
          machine.succeed("systemctl restart unbeholden-lnurl")
          machine.wait_until_succeeds(
              f"journalctl -u unbeholden-lnurl --since @{since}"
              " | grep -F 'open /run/lnurl-verify: permission denied'",
              timeout=30,
          )

      with subtest("removing the setting again recovers in one switch"):
          # A slow setup-secrets, so that the service fails if it starts first
          machine.succeed(
              "mkdir -p /run/systemd/system/setup-secrets.service.d",
              "printf '[Service]\\nExecStartPre=${pkgs.coreutils}/bin/sleep 3\\n'"
              " > /run/systemd/system/setup-secrets.service.d/slow-start.conf",
              "systemctl daemon-reload",
          )
          try:
              status = switch_to_system("machine")
          finally:
              machine.succeed("rm -r /run/systemd/system/setup-secrets.service.d", "systemctl daemon-reload")
          assert status == 0, status
          machine.succeed("systemctl is-active unbeholden-lnurl")
          assert machine.succeed("stat -c %U ${key}").strip() == "unbeholden-lnurl"
          assert_lnurl_serves()
          # After the health check, so that a late failure counts as a restart
          assert machine.succeed("systemctl show -P NRestarts unbeholden-lnurl").strip() == "0"

      with subtest("starting the service starts setup-secrets"):
          machine.succeed("systemctl stop unbeholden-lnurl setup-secrets")
          machine.succeed("systemctl start unbeholden-lnurl")
          machine.succeed("systemctl is-active setup-secrets")
  '';
}
