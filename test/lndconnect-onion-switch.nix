# You can run this test via `run-tests.sh -s lndconnect-onion-switch`

makeTestVM: pkgs:
with pkgs.lib;
let
  baseConfig = {
    imports = [ ../modules/modules.nix ];

    system.switch.enable = true;

    nixpkgs.pkgs = pkgs;

    nix-bitcoin.generateSecrets = true;

    services.bitcoind.network = "regtest";
    # Tor keeps running without the onion service
    services.tor.enable = true;
    services.lnd = {
      enable = true;
      lndconnect.enable = true;
    };
  };
in
makeTestVM {
  name = "lndconnect-onion-switch";

  nodes = let nodes = {
    machine = {
      imports = [ baseConfig ];
      services.lnd.lndconnect.onion = true;
    };

    noOnion = baseConfig;
  }; in nodes;

  testScript = { nodes, ... }: let
    systems = builtins.concatStringsSep ", "
      (mapAttrsToList (name: node: ''"${name}": "${node.system.build.toplevel}"'') nodes);
  in ''
    systems = { ${systems} }

    socket_dir = "/run/lnd-rest"
    mount = r"run-lnd\x2drest.mount"

    def switch_to_system(system):
        machine.succeed(f"{systems[system]}/bin/switch-to-configuration test >&2")

    def assert_no_failed_units():
        failed = machine.succeed("systemctl list-units --failed --plain --no-legend").strip()
        assert failed == "", failed

    def wait_for_lnd_socket():
        machine.wait_for_unit("lnd")
        machine.wait_until_succeeds(f"[[ -S {socket_dir}/rest.sock ]]")

    def assert_tor_reaches_lnd():
        machine.wait_for_unit("tor")
        pid = machine.succeed("systemctl show -P MainPID tor").strip()
        mountinfo = machine.succeed(f"cat /proc/{pid}/mountinfo").splitlines()
        options = [line.split(" ")[5].split(",") for line in mountinfo if line.split(" ")[4] == socket_dir]
        assert options and {"ro", "nosymfollow"} <= set(options[-1]), options
        curl = machine.succeed("readlink -f $(command -v curl)").strip()
        machine.succeed(
            f"nsenter -t {pid} -m -S $(id -u tor) -G $(id -g tor) -- "
            f"{curl} -sSfk --max-time 10 --unix-socket {socket_dir}/rest.sock https://localhost/v1/state"
        )

    if not "is_interactive" in vars():
      machine.start()

      with subtest("lnd started after the mount"):
          wait_for_lnd_socket()
          machine.succeed(f"systemctl is-active '{mount}'")
          # lnd's onion service isn't public, so lnd's own `after` is its only
          # order to the mount
          mount_start, lnd_start = (
              int(machine.succeed(f"systemctl show -P {prop} '{unit}'"))
              for unit, prop in ((mount, "ActiveEnterTimestampMonotonic"),
                                 ("lnd", "ExecMainStartTimestampMonotonic"))
          )
          assert 0 < mount_start <= lnd_start, (mount_start, lnd_start)
          # lnd's mount namespace gets a copy of the mount, which lnd's
          # bound socket keeps busy
          machine.succeed("systemctl restart lnd")
          wait_for_lnd_socket()
          assert_tor_reaches_lnd()

      with subtest("a restart of the mount restarts lnd and tor"):
          # Like a switch that changes the mount unit
          lnd_pid = machine.succeed("systemctl show -P MainPID lnd").strip()
          tor_invocation = machine.succeed("systemctl show -P InvocationID tor").strip()
          machine.succeed(f"systemctl restart '{mount}'")
          wait_for_lnd_socket()
          assert machine.succeed("systemctl show -P MainPID lnd").strip() != lnd_pid
          machine.wait_for_unit("tor")
          assert machine.succeed("systemctl show -P InvocationID tor").strip() not in ("", tor_invocation)
          assert_tor_reaches_lnd()
          assert_no_failed_units()

      with subtest("a switch turns off the onion service"):
          # Like an lnd with many channels, which takes a while to stop. Until
          # then, its socket keeps the mount busy.
          machine.succeed(
              "mkdir -p /run/systemd/system/lnd.service.d",
              "printf '[Service]\\nExecStop=${pkgs.coreutils}/bin/sleep 3\\n'"
              " > /run/systemd/system/lnd.service.d/slow-stop.conf",
              "systemctl daemon-reload",
          )
          try:
              switch_to_system("noOnion")
          finally:
              machine.succeed("rm -r /run/systemd/system/lnd.service.d", "systemctl daemon-reload")
          machine.fail(f"mountpoint -q {socket_dir}")
          assert machine.succeed(f"systemctl show -P ActiveState '{mount}'").strip() == "inactive"
          # With several units, `is-active` succeeds if any of them is active
          machine.succeed("systemctl is-active lnd", "systemctl is-active tor")
          assert_no_failed_units()

      with subtest("a switch turns on the onion service"):
          # The dir is left from boot. The switch must create it before the mount
          # asserts it.
          machine.succeed(f"rmdir {socket_dir}")
          switch_to_system("machine")
          wait_for_lnd_socket()
          machine.succeed(f"systemctl is-active '{mount}'")
          assert_tor_reaches_lnd()
          assert_no_failed_units()
  '';
}
