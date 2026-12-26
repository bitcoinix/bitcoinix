# You can run this test via `run-tests.sh -s clightning-replication`

makeTestVM: pkgs:
with pkgs.lib;
let
  keyDir = pkgs.path + "/nixos/tests/initrd-network-ssh";
  keys = {
    server = keyDir + "/ssh_host_ed25519_key";
    client = keyDir + "/id_ed25519";
    serverPub = readFile (keys.server + ".pub");
    clientPub = readFile (keys.client + ".pub");
  };

  clientBaseConfig = {
    imports = [ ../modules/modules.nix ];

    system.switch.enable = true;

    nixpkgs.pkgs = pkgs;

    nix-bitcoin.generateSecrets = true;
    # A member of group clightning
    nix-bitcoin.operator.enable = true;

    services.clightning = {
      enable = true;
      replication.enable = true;

      # TODO-EXTERNAL:
      # When WAN is disabled, DNS bootstrapping slows down service startup by ~15 s.
      extraConfig = ''
        disable-dns
      '';
    };
  };
in
makeTestVM {
  name = "clightning-replication";

  nodes = let nodes = {
    replicationLocal = {
      imports = [ clientBaseConfig ];
      services.clightning.replication.local.directory = "/var/backup/clightning";
    };

    replicationLocalSignet = {
      imports = [ nodes.replicationLocal ];
      services.bitcoind.network = "signet";
    };

    replicationLocalTestnet4 = {
      imports = [ nodes.replicationLocal ];
      services.bitcoind.network = "testnet4";
    };

    replicationLocalEncrypted = {
      imports = [ nodes.replicationLocal ];
      services.clightning.replication.encrypt = true;
    };

    # The replica's disk is declared, but missing. The space in the path checks
    # that systemd reads it as one path.
    replicationLocalMissingDisk = {
      imports = [ clientBaseConfig ];
      services.clightning.replication.local.directory = "/mnt/replica disk";
      # Test VMs ignore `fileSystems`
      virtualisation.fileSystems."/mnt/replica disk" = {
        device = "/dev/disk/by-label/missing-replica";
        fsType = "ext4";
        options = [ "nofail" "x-systemd.device-timeout=1s" ];
      };
    };

    replicationRemote = {
      imports = [ clientBaseConfig ];
      nix-bitcoin.generateSecretsCmds.clightning-replication-ssh-key = mkForce ''
        install -m 600 ${keys.client} clightning-replication-ssh-key
      '';
      programs.ssh.knownHosts."server".publicKey = keys.serverPub;
      services.clightning.replication.sshfs.destination = "nb-replication@server:writable";
    };

    # Without `reconnect`, sshfs unmounts when its connection drops
    replicationRemoteNoReconnect = {
      imports = [ nodes.replicationRemote ];
      services.clightning.replication.sshfs.sshOptions = [ "ServerAliveInterval=5" ];
    };

    replicationRemoteEncrypted = {
      imports = [ nodes.replicationRemote ];
      services.clightning.replication.encrypt = true;
    };

    server = {
      nixpkgs.pkgs = pkgs;

      environment.etc."ssh-host-key" = {
        source = keys.server;
        mode = "400";
      };

      services.openssh = {
        enable = true;
        extraConfig = ''
          Match user nb-replication
            ChrootDirectory /var/backup/nb-replication
            AllowTcpForwarding no
            AllowAgentForwarding no
            ForceCommand internal-sftp
            PasswordAuthentication no
            X11Forwarding no
        '';
        hostKeys = mkForce [
          {
            path = "/etc/ssh-host-key";
            type = "ed25519";
          }
        ];
      };

      users.users.nb-replication = {
        isSystemUser = true;
        group = "nb-replication";
        shell = "${pkgs.coreutils}/bin/false";
        openssh.authorizedKeys.keys = [ keys.clientPub ];
      };
      users.groups.nb-replication = {};

      systemd.tmpfiles.rules = [
        # Because this directory is chrooted by sshd, it must only be writable by user/group root
        "d /var/backup/nb-replication 0755 root root - -"
        "d /var/backup/nb-replication/writable 0700 nb-replication - - -"
      ];
    };
  }; in nodes;

  testScript =  { nodes, ... }: let
    systems = builtins.concatStringsSep ", "
      (mapAttrsToList (name: node: ''"${name}": "${node.system.build.toplevel}"'') nodes);
  in ''
    systems = { ${systems} }

    def switch_to_system(system):
        cmd = f"{systems[system]}/bin/switch-to-configuration test >&2"
        client.succeed(cmd)

    # Only clightning writes the replication dirs. Group members, like the
    # operator, can read them and use lightning-cli.
    def check_dir_modes(*dirs):
        for dir in dirs:
            metadata = client.succeed(f"stat -c '%U %G %a' {dir}").strip()
            assert metadata == "clightning clightning 750", f"{dir}: {metadata}"
            client.succeed(f"runuser -u operator -- ls {dir}")
            client.fail(f"runuser -u operator -- touch {dir}/group-write-probe")

    def check_mount_lifecycle(*mountpoints):
        with subtest("the mounts stop cleanly and stop clightning"):
            client.succeed("systemctl stop clightning-replication-mounts")
            for unit in ["clightning", "clightning-replication-mounts"]:
                client.succeed(f"test $(systemctl show -P ActiveState {unit}) = inactive")
            for mountpoint in mountpoints:
                client.fail(f"findmnt --mountpoint {mountpoint}")
            # tmpfiles sets the mode of the mount points' dir while the mounts are stopped
            client.succeed(
                "chmod 770 /var/cache/clightning-replication",
                "systemctl restart systemd-tmpfiles-resetup",
            )
            check_dir_modes("/var/cache/clightning-replication")
            client.succeed("systemctl start clightning")
            client.wait_for_unit("clightning.service")
            client.succeed("runuser -u clightning -- lightning-cli getinfo")
            for mountpoint in mountpoints:
                client.succeed(f"findmnt --mountpoint {mountpoint}")

        with subtest("clightning restarts after a crash"):
            old_pid = int(client.succeed("systemctl show -P MainPID clightning"))
            assert old_pid > 0
            # Kill only lightningd, leaving its plugins to exit as after a crash.
            client.succeed("systemctl kill --kill-whom=main --signal=SIGKILL clightning")
            client.wait_until_succeeds(
                "pid=$(systemctl show -P MainPID clightning); "
                f"test $pid -gt 0 && test $pid -ne {old_pid}",
                timeout=60,
            )
            client.wait_for_unit("clightning.service")
            client.succeed("runuser -u clightning -- lightning-cli getinfo")
            client.succeed("systemctl is-active clightning-replication-mounts")
            for mountpoint in mountpoints:
                client.succeed(f"findmnt --mountpoint {mountpoint}")

    client = replicationLocal

    if not "is_interactive" in vars():
      client.start()
      server.start()

      with subtest("local replication"):
          client.wait_for_unit("clightning.service")
          client.wait_until_succeeds("runuser -u clightning -- ls /var/backup/clightning/lightningd.sqlite3")
          # No other user should be able to read the backup directory
          client.fail("runuser -u bitcoin -- ls /var/backup/clightning")
          client.succeed("runuser -u operator -- lightning-cli getinfo")
          check_dir_modes("/var/backup/clightning")
          # clightning sets the dir's mode again when it starts, after the dir's mount,
          # also for a setgid dir, which its sandbox can't keep setgid
          client.succeed("chmod 2770 /var/backup/clightning", "systemctl restart clightning")
          client.wait_for_unit("clightning.service")
          check_dir_modes("/var/backup/clightning")

      with subtest("switching networks preserves earlier replicas"):
          replica_dir = "/var/backup/clightning"
          for network, system in [("signet", "replicationLocalSignet"), ("testnet4", "replicationLocalTestnet4")]:
              # Let SQLite finish writing before recording the existing replicas.
              client.succeed("systemctl stop clightning",
                             f"cd {replica_dir} && sha256sum *.sqlite3 > /tmp/replica-checksums")
              switch_to_system(system)
              client.succeed("systemctl start clightning",
                             f"test -s {replica_dir}/lightningd-{network}.sqlite3",
                             f"cd {replica_dir} && sha256sum -c /tmp/replica-checksums")

      # If `switch_to_system` succeeds then all services, including clightning,
      # have started successfully
      switch_to_system("replicationLocalEncrypted")
      with subtest("local replication encrypted"):
          replica_db = "/var/cache/clightning-replication/plaintext/lightningd.sqlite3"
          client.wait_until_succeeds(f"runuser -u clightning -- ls {replica_db}")
          # No other user should be able to read the unencrypted files
          client.fail(f"runuser -u bitcoin -- ls {replica_db}")
          # A gocryptfs has been created
          client.succeed("ls /var/backup/clightning/lightningd-db/gocryptfs.conf")
          check_dir_modes("/var/backup/clightning", "/var/cache/clightning-replication")
          # With `encrypt`, clightning-replication-mounts sets the dir's mode again
          client.succeed(
              "systemctl stop clightning-replication-mounts",
              "chmod 2770 /var/backup/clightning",
              "systemctl start clightning",
          )
          client.wait_for_unit("clightning.service")
          check_dir_modes("/var/backup/clightning")
          check_mount_lifecycle("/var/cache/clightning-replication/plaintext")

      with subtest("a missing main database leaves the encrypted replica intact"):
          main_db = "/var/lib/clightning/bitcoin/lightningd.sqlite3"
          replica_db = "/var/cache/clightning-replication/plaintext/lightningd.sqlite3"
          checksum = f"runuser -u clightning -- sha256sum {replica_db}"
          client.succeed("systemctl stop clightning")
          before = client.succeed(checksum)
          # The guard must run after gocryptfs mounts, as the mounting user.
          client.succeed("systemctl stop clightning-replication-mounts", f"rm {main_db}")
          client.fail("systemctl start clightning")
          # An interrupted first start can leave an empty main database
          client.succeed("systemctl stop clightning", f"runuser -u clightning -- touch {main_db}")
          client.fail("systemctl start clightning")
          client.succeed(f"test ! -s {main_db}", f"rm {main_db}")
          # The data can be in a journal, next to an empty replica
          client.succeed(
              "systemctl stop clightning",
              f"runuser -u clightning -- mv {replica_db} {replica_db}-wal",
          )
          client.fail("systemctl start clightning")
          client.succeed(
              "systemctl stop clightning",
              f"test ! -e {main_db}",
              f"runuser -u clightning -- mv {replica_db}-wal {replica_db}",
          )
          # Cancel automatic restarts while restoring.
          client.succeed(
              "systemctl stop clightning",
              f"journalctl -u clightning -b | grep -F 'Starting would overwrite {replica_db}'",
              f"test ! -e {main_db}",
          )
          assert client.succeed(checksum) == before
          client.succeed(
              f"runuser -u clightning -- install -m 600 {replica_db} {main_db}",
              "systemctl start clightning",
              "runuser -u clightning -- lightning-cli getinfo",
          )

      switch_to_system("replicationRemote")
      server.wait_for_unit("sshd.service")
      with subtest("remote replication"):
          replica_db = "/var/cache/clightning-replication/sshfs/lightningd.sqlite3"
          client.wait_until_succeeds(f"runuser -u clightning -- ls {replica_db}")
          # No other user should be able to read the unencrypted files
          client.fail(f"runuser -u bitcoin -- ls {replica_db}")
          # A clighting db exists on the server
          server.succeed("ls /var/backup/nb-replication/writable/lightningd.sqlite3")
          check_dir_modes("/var/cache/clightning-replication")
          check_mount_lifecycle("/var/cache/clightning-replication/sshfs")

      switch_to_system("replicationRemoteNoReconnect")
      with subtest("a dropped SSHFS connection leaves the remote replica intact"):
          mountpoint = "/var/cache/clightning-replication/sshfs"
          main_db = "/var/lib/clightning/bitcoin/lightningd.sqlite3"
          checksum = "sha256sum /var/backup/nb-replication/writable/lightningd.sqlite3"
          client.succeed("systemctl stop clightning")
          before = server.succeed(checksum)
          client.succeed(f"mv {main_db} /tmp/main-db", f"findmnt --mountpoint {mountpoint}")
          server.succeed("pkill -KILL -u nb-replication")
          client.wait_until_fails(f"findmnt --mountpoint {mountpoint}")
          client.succeed("systemctl is-active clightning-replication-mounts")
          client.fail("systemctl start clightning")
          client.succeed(
              "systemctl stop clightning",
              f"test ! -e {main_db}",
          )
          client.wait_until_succeeds(
              f"journalctl -u clightning -b | grep -F \"the replica isn't mounted at {mountpoint}\"",
              timeout=60,
          )
          # With the mount back, the guard sees the replica
          client.succeed("systemctl restart clightning-replication-mounts", f"findmnt --mountpoint {mountpoint}")
          client.fail("systemctl start clightning")
          client.succeed("systemctl stop clightning", f"test ! -e {main_db}")
          client.wait_until_succeeds(
              f"journalctl -u clightning -b | grep -F 'Starting would overwrite {mountpoint}/lightningd.sqlite3'",
              timeout=60,
          )
          assert server.succeed(checksum) == before
          client.succeed(f"mv /tmp/main-db {main_db}", "systemctl start clightning")

      switch_to_system("replicationRemoteEncrypted")
      with subtest("remote replication encrypted"):
          replica_db = "/var/cache/clightning-replication/plaintext/lightningd.sqlite3"
          client.wait_until_succeeds(f"runuser -u clightning -- ls {replica_db}")
          # No other user should be able to read the unencrypted files
          client.fail(f"runuser -u bitcoin -- ls {replica_db}")
          # A gocryptfs has been created on the server
          server.succeed("ls /var/backup/nb-replication/writable/lightningd-db/gocryptfs.conf")
          check_mount_lifecycle(
              "/var/cache/clightning-replication/plaintext",
              "/var/cache/clightning-replication/sshfs",
          )

      # Runs last, because the switch fails and leaves clightning stopped
      with subtest("local replication requires its mount"):
          replica_dir = "/mnt/replica disk"
          since = client.succeed("date +%s").strip()
          client.execute(f"{systems['replicationLocalMissingDisk']}/bin/switch-to-configuration test >&2")
          client.succeed(f"journalctl -u clightning.service --since @{since} | grep -q 'Dependency failed'")
          client.fail("systemctl is-active clightning.service")
          client.fail(f"ls '{replica_dir}/lightningd.sqlite3'")
          # `systemctl show` quotes each path that contains a space
          for setting in ["RequiresMountsFor", "ReadWritePaths"]:
              paths = client.succeed(f"systemctl show -p {setting} --value clightning.service")
              assert f'"{replica_dir}"' in paths, f"{setting}={paths}"
  '';
}
