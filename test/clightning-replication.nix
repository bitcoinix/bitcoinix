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

    replicationRemoteShortTimeout = {
      imports = [ nodes.replicationRemote ];
      services.clightning.replication.sshfs.retryTimeout = 10;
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

      with subtest("remote replication retries when sshd is unreachable for ~30 s"):
          import time
          client.succeed("systemctl stop clightning-replication-mounts")
          server.succeed("systemctl stop sshd.service")
          since = client.succeed("date +%s").strip()
          client.succeed("systemctl start --no-block clightning.service")
          client.wait_until_succeeds(
              "test $(systemctl show -P ActiveState clightning-replication-mounts) = activating"
              " && systemctl list-jobs --no-legend clightning.service | grep -q 'clightning\.service.*start'",
              timeout=30,
          )
          client.fail("systemctl is-active clightning.service")
          time.sleep(30)
          client.succeed("test $(systemctl show -P ActiveState clightning-replication-mounts) = activating")
          client.succeed(f"journalctl -u clightning-replication-mounts --since @{since} | grep -q 'SSHFS mount failed, retrying'")
          # Once sshd comes back, the next retry mounts SSHFS and the queued clightning start runs
          server.succeed("systemctl start sshd.service")
          server.wait_for_unit("sshd.service")
          client.wait_for_unit("clightning-replication-mounts.service", timeout=90)
          client.wait_for_unit("clightning.service", timeout=60)
          client.succeed("runuser -u clightning -- lightning-cli getinfo")
          client.succeed("findmnt --mountpoint /var/cache/clightning-replication/sshfs")

      with subtest("remote replication cancels queued clightning start on stop during retry"):
          client.succeed("systemctl stop clightning-replication-mounts")
          server.succeed("systemctl stop sshd.service")
          client.succeed("systemctl start --no-block clightning.service")
          client.wait_until_succeeds(
              "test $(systemctl show -P ActiveState clightning-replication-mounts) = activating"
              " && systemctl list-jobs --no-legend clightning.service | grep -q 'clightning\.service.*start'",
              timeout=30,
          )
          client.succeed("systemctl stop clightning.service")
          client.succeed("test -z \"$(systemctl list-jobs --no-legend clightning.service)\"")
          server.succeed("systemctl start sshd.service")
          server.wait_for_unit("sshd.service")
          client.wait_for_unit("clightning-replication-mounts.service", timeout=60)
          client.succeed("test $(systemctl show -P ActiveState clightning) = inactive")
          client.succeed("test -z \"$(systemctl list-jobs --no-legend clightning.service)\"")
          client.succeed("systemctl start clightning.service")
          client.wait_for_unit("clightning.service", timeout=60)

      with subtest("remote replication mount restart keeps a stopped clightning down"):
          client.succeed("systemctl stop clightning.service")
          client.succeed("systemctl restart clightning-replication-mounts.service")
          client.wait_for_unit("clightning-replication-mounts.service", timeout=60)
          client.succeed("test $(systemctl show -P ActiveState clightning) = inactive")
          client.succeed("systemctl start clightning.service")
          client.wait_for_unit("clightning.service", timeout=60)

      with subtest("remote replication mount restart keeps clightning down after lightning-cli stop"):
          client.succeed("runuser -u clightning -- lightning-cli stop")
          client.wait_until_succeeds(
              "test $(systemctl show -P ActiveState clightning) = inactive",
              timeout=30,
          )
          client.succeed("systemctl restart clightning-replication-mounts.service")
          client.wait_for_unit("clightning-replication-mounts.service", timeout=60)
          client.succeed("test $(systemctl show -P ActiveState clightning) = inactive")
          client.succeed("systemctl start clightning.service")
          client.wait_for_unit("clightning.service", timeout=60)

      with subtest("remote replication cleans up a dead FUSE mount on restart"):
          client.succeed("systemctl stop clightning.service")
          client.succeed("systemctl kill --signal=SIGKILL clightning-replication-mounts.service")
          client.wait_until_succeeds("! pgrep -u clightning sshfs", timeout=15)
          client.succeed("findmnt --nocanonicalize --mountpoint /var/cache/clightning-replication/sshfs")
          rc, out = client.execute("runuser -u clightning -- ls /var/cache/clightning-replication/sshfs 2>&1")
          client.log(f"dead FUSE mount ls (rc={rc}): {out.strip()}")
          assert rc != 0 and "Transport endpoint is not connected" in out, (rc, out)
          client.succeed("systemctl restart clightning-replication-mounts.service")
          client.succeed("runuser -u clightning -- ls /var/cache/clightning-replication/sshfs/lightningd.sqlite3")
          client.succeed("systemctl start clightning.service")
          client.wait_for_unit("clightning.service", timeout=60)

      switch_to_system("replicationRemoteShortTimeout")
      with subtest("remote replication fails clightning on dependency after retryTimeout"):
          import json
          import time
          retry_timeout = 10
          attempt_timeout = 60
          client.succeed("systemctl stop clightning-replication-mounts")
          server.succeed("systemctl stop sshd.service")
          cursor = client.succeed(
              "journalctl -u clightning-replication-mounts -n 1 --show-cursor -q"
              " | sed -n 's/^-- cursor: //p'"
          ).strip()
          since = client.succeed("date +%s").strip()
          start = time.monotonic()
          status, _ = client.execute("systemctl start clightning.service")
          elapsed = time.monotonic() - start
          assert status != 0
          assert elapsed >= retry_timeout - 1, f"failed too early: {elapsed:.2f}s"
          assert elapsed < retry_timeout + attempt_timeout + 15, f"failed too late: {elapsed:.2f}s"
          journal_cmd = "journalctl -u clightning-replication-mounts -o json"
          if cursor:
              journal_cmd += f" --after-cursor '{cursor}'"
          else:
              journal_cmd += f" --since @{since}"
          entries = [
              json.loads(line)
              for line in client.succeed(journal_cmd).splitlines()
              if line.strip()
          ]
          attempt_times = [
              int(e["__MONOTONIC_TIMESTAMP"]) / 1e6
              for e in entries
              if isinstance(e.get("MESSAGE"), str)
              and e["MESSAGE"].startswith("SSHFS mount attempt ")
          ]
          assert len(attempt_times) >= 2, f"expected retries in journal, got {len(attempt_times)} attempts"
          first_attempt = attempt_times[0]
          for idx, ts in enumerate(attempt_times, start=1):
              offset = ts - first_attempt
              assert offset <= retry_timeout, (
                  f"attempt {idx} started after retryTimeout ({offset:.3f}s > {retry_timeout}s)"
              )
          assert attempt_times[-1] - first_attempt >= 5, (
              f"retries finished too quickly: {attempt_times[-1] - first_attempt:.3f}s"
          )
          assert any(
              isinstance(e.get("MESSAGE"), str)
              and f"SSHFS mount did not succeed within {retry_timeout}s" in e["MESSAGE"]
              for e in entries
          ), "expected timeout error in mount unit journal"
          client.succeed(f"journalctl -u clightning.service --since @{since} | grep -q 'Dependency failed'")
          client.succeed("test $(systemctl show -P ActiveState clightning) = inactive")
          client.succeed("test $(systemctl show -P ActiveState clightning-replication-mounts) = failed")
          server.succeed("systemctl start sshd.service")
          server.wait_for_unit("sshd.service")
          client.succeed("systemctl reset-failed clightning-replication-mounts clightning")
          client.succeed("systemctl start clightning.service")
          client.wait_for_unit("clightning.service", timeout=60)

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
