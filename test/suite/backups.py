# Impure: stops bitcoind (and dependent services)
@test("backups")
def test_backups():
    # For testing that bitcoind wallets are backed up
    succeed("bitcoin-cli -named createwallet wallet_name=test blank=true >/dev/null")
    run_duplicity = "export $(cat /secrets/backup-encryption-env); duplicity"

    def backup_files():
        return succeed(f"{run_duplicity} list-current-files file:///var/lib/localBackups")

    # duplicity fails on a line that can't match its root
    narrow_test_dir = f"{test_data['clightning']['dataDir']}/backups-test"
    succeed(f"mkdir -p {narrow_test_dir}/root")
    for root, file_list in test_data["backups"]["narrowRootFileLists"].items():
        succeed(f"duplicity full --dry-run --no-encryption --archive-dir /tmp/narrow-cache "
                f"--include-filelist {file_list} {root} file:///tmp/narrow-backup",
                "rm -rf /tmp/narrow-cache /tmp/narrow-backup")
    succeed(f"rm -r {narrow_test_dir}")

    # Leave a database, a recovery file and a block on an inactive network.
    inactive = next(net for net in ("signet", "testnet4") if net != test_data["bitcoinNetwork"])
    old_cln = f"{test_data['clightning']['dataDir'].lstrip('/')}/{inactive}"
    old_blocks = f"{test_data['backups']['bitcoindDir'].lstrip('/')}/{inactive}/blocks"
    old_db = f"{old_cln}/lightningd.sqlite3"
    old_secret = f"{old_cln}/hsm_secret"
    old_block = f"{old_blocks}/backup-test-block"
    succeed(f"mkdir -p /{old_cln} /{old_blocks}",
            f"touch /{old_db} /{old_db}-wal /{old_secret} /{old_block}")

    # Restoring a copy of a channel database can lose all funds in its channels.
    # Each entry has a database that exists and the path the backup must leave out.
    channel_dbs = [
        ("lnd", "var/lib/lnd/graph/mainnet/channel.db", "var/lib/lnd/graph"),
        ("clightning", "var/lib/clightning/bitcoin/lightningd.sqlite3",
         "var/lib/clightning/bitcoin/lightningd.sqlite3"),
    ]

    def assert_no_channel_dbs(backup):
        for test, file, excluded in channel_dbs:
            if test in enabled_tests:
                succeed(f"test -e /{file}")
                if excluded in backup:
                    raise Exception(f"Backup includes '{excluded}'.")

    wallet_copies = "var/lib/bitcoind/wallet-backups"

    def copy_name(wallet):
        return f"wallet-{hashlib.sha256(wallet.encode()).hexdigest()}.dat"

    wallet_copy = f"{wallet_copies}/{copy_name('test')}"

    def assert_wallet_copy(backup):
        if wallet_copy not in backup:
            raise Exception("Backup has no copy of the loaded bitcoind wallet 'test'.")
        # The index maps each copy to its wallet name
        index = succeed_json(f"cat /{wallet_copies}/wallet-names.json")
        assert index == {copy_name("test"): "test"}, index

    # While bitcoind and the Lightning daemons run, the backup has a consistent copy
    # of each loaded wallet and no channel database
    succeed("systemctl start duplicity")
    live_files = backup_files()
    assert_wallet_copy(live_files)
    assert_no_channel_dbs(live_files)
    assert old_db not in live_files, old_db  # Also matches its WAL
    assert old_secret in live_files, old_secret
    assert (old_block in live_files) == test_data["backups"]["with-bulk-data"], old_block

    # The next backup replaces the copy and keeps no copy from an earlier backup.
    # It keeps other files, like those of a wallet named `wallet-backups`.
    stale_copy = f"{wallet_copies}/{copy_name('gone')}"
    other_files = [f"/{wallet_copies}/{name}" for name in ["wallet.dat", "notes.txt"]]
    for file in [f"/{stale_copy}", *other_files]:
        succeed(f"install -o bitcoin -g bitcoin -m 600 /dev/null {file}")
    succeed("systemctl start duplicity")
    live_files = backup_files()
    assert_wallet_copy(live_files)
    for file in [stale_copy, f"{wallet_copy}.tmp"]:
        if file in live_files:
            raise Exception(f"Backup includes '{file}'.")
    succeed(*[f"test -f {file}" for file in other_files])
    succeed(*[f"rm {file}" for file in other_files])

    succeed("systemctl stop bitcoind")
    assert_matches("systemctl show -p ExecMainStatus --value bitcoind", "^0$")
    # lnd writes its static channel backup only once it's synced to the chain, which
    # a test node without blocks never is. Add a stand-in to check that it's backed up.
    lnd_scb = "/var/lib/lnd/chain/bitcoin/mainnet/channel.backup"
    add_scb_stand_in = "lnd" in enabled_tests and machine.execute(f"test -e {lnd_scb}")[0] != 0
    if add_scb_stand_in:
        succeed(f"install -o lnd -g lnd -m 600 /dev/null {lnd_scb}")
    succeed("systemctl start duplicity")
    machine.wait_until_succeeds(log_has_string("duplicity", "duplicity.service: Deactivated successfully."))
    # Files in backup and /var/lib should be identical
    assert_matches(
        f"{run_duplicity} verify --archive-dir /var/lib/duplicity file:///var/lib/localBackups /var/lib",
        "no sync needed",
    )
    # Backup should include important files
    files = [
        ("bitcoind", "var/lib/bitcoind/test/wallet.dat"),
        ("clightning", "var/lib/clightning/bitcoin/hsm_secret"),
        ("clightning", "var/lib/clightning/bitcoin/emergency.recover"),
        ("lnd", "var/lib/lnd/lnd-seed-mnemonic"),
        ("lnd", "var/lib/lnd/chain/bitcoin/mainnet/channel.backup"),
        ("btcpayserver", "var/backup/postgresql/btcpaydb.sql.gz"),
        # Holds the private keys of BTCPay hot wallets
        ("btcpayserver", "var/backup/postgresql/nbxplorer.sql.gz"),
        # Holds RTL's 2FA secret
        ("rtl", "var/lib/rtl/RTL-Config.json"),
        # The test wallet has no mnemonic, see the barkd test
        ("barkd", "var/lib/barkd/auth_token"),
    ]
    actual_files = backup_files()

    def assert_file_exists(file):
        if file not in actual_files:
            raise Exception(f"Backup file '{file}' is missing.")

    for test, file in files:
        if test in enabled_tests:
            assert_file_exists(file)

    assert_no_channel_dbs(actual_files)
    # A stopped bitcoind writes no wallet, so the backup has only the wallet files
    if wallet_copy in actual_files:
        raise Exception("Backup has a wallet copy although bitcoind was stopped.")

    if add_scb_stand_in:
        succeed(f"rm {lnd_scb}")

    if "btcpayserver" in enabled_tests:
        # The dump includes the table where NBXplorer stores hot wallet keys
        succeed("zgrep -q 'CREATE TABLE public.nbxv1_metadata' /var/backup/postgresql/nbxplorer.sql.gz")

    assert_file_exists("secrets/lnd-wallet-password")

    if "btcpayserver" in enabled_tests:
        # A failed database dump fails the backup, but all other files are still backed up
        psql = "runuser -u postgres -- psql -c"
        succeed(f"{psql} 'ALTER DATABASE btcpaydb WITH ALLOW_CONNECTIONS false'")
        machine.fail("systemctl start duplicity")
        succeed(f"{psql} 'ALTER DATABASE btcpaydb WITH ALLOW_CONNECTIONS true'")
        succeed(log_has_string("duplicity", "postgresqlBackup-btcpaydb.service"))
        actual_files = backup_files()
        if "var/backup/postgresql/btcpaydb.sql.gz" in actual_files:
            raise Exception("Backup includes a btcpaydb dump although the dump failed.")
        assert_file_exists("secrets/lnd-wallet-password")

        # The next backup includes the database again
        succeed("systemctl start duplicity")
        actual_files = backup_files()
        assert_file_exists("var/backup/postgresql/btcpaydb.sql.gz")

    if "barkd" in enabled_tests:
        check_barkd_backup(backup_files, run_duplicity)

    check_linked_backup_paths(backup_files)


def check_barkd_backup(backup_files, run_duplicity):
    """barkd writes its SQLite database while the backup runs. The backup has a
    consistent copy instead, together with the mnemonic that belongs to it, and
    never the live database, its journal or the live mnemonic."""
    data = test_data["barkd"]
    data_dir = data["dataDir"]
    db = f"{data_dir}/db.sqlite"
    db_q, journal_q = shlex.quote(db), shlex.quote(f"{db}-journal")
    mnemonic = shlex.quote(f"{data_dir}/mnemonic")
    current = "/var/lib/barkd-backup/current"
    copy, mnemonic_copy = f"{current}/db.sqlite", f"{current}/mnemonic"
    as_barkd = f"runuser -u {data['user']} --"
    # The test VMs have no Ark server, so barkd has no wallet. Stand in for it with
    # the BIP39 test mnemonic and a database with Bark's table of wallet properties.
    words = " ".join(["abandon"] * 11 + ["about"])
    succeed(f"printf %s '{words}' | {as_barkd} tee {mnemonic} > /dev/null")
    fingerprint = succeed(f"{data['fingerprintTool']} < {mnemonic}").strip()
    # The key at m/350' of the test mnemonic, see `fingerprintTool` in modules/barkd.nix
    assert fingerprint == "53bdf6b1", fingerprint
    properties = f"INSERT INTO bark_properties VALUES (1, '{fingerprint}')"
    succeed(f"""{as_barkd} sqlite3 {db_q} "CREATE TABLE bark_properties(id, fingerprint)" "{properties}" """)
    # A writer that dies inside a transaction leaves a hot journal behind
    status, _ = machine.execute(
        f"{as_barkd} sqlite3 {db_q} 'PRAGMA cache_size=1' 'BEGIN' 'CREATE TABLE big(x)'"
        " 'WITH RECURSIVE c(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM c WHERE i<5000)"
        " INSERT INTO big SELECT randomblob(500) FROM c' '.shell kill -9 $PPID'"
    )
    assert status != 0
    succeed(f"test -e {journal_q}")
    # Left by a wallet creation that barkd moved into place, see modules/barkd.nix
    staged = shlex.quote(f"{data_dir}/wallet-create.done")
    succeed(f"{as_barkd} mkdir {staged}", f"{as_barkd} touch {staged}/test-file")
    # NWC connections, which can belong to another wallet than the copy, and the
    # temp file of an atomic write of them
    nwc, nwc_temp = f"{data_dir}/nwc.json", f"{data_dir}/.nwc.json.temp.1.0.tmp"
    succeed(f"{as_barkd} touch {shlex.quote(nwc)} {shlex.quote(nwc_temp)}")

    succeed("systemctl start duplicity")
    files = backup_files()
    for path in [db, f"{db}-journal", f"{data_dir}/mnemonic", f"{data_dir}/wallet-create.done", nwc, nwc_temp]:
        if path.lstrip("/") in files:
            raise Exception(f"Backup includes '{path}'.")
    for path in [copy, mnemonic_copy]:
        if path.lstrip("/") not in files:
            raise Exception(f"Backup has no '{path}': {files}")
    for path in [copy, mnemonic_copy]:
        assert_file_metadata(path, owner=data["user"], mode="600")
    succeed(f"cmp {mnemonic} {mnemonic_copy}")
    # The copy has only the committed data
    assert_full_match(f"sqlite3 {copy} 'SELECT name FROM sqlite_master'", "bark_properties\n")

    # The wallet changes after the copy, before duplicity reads the files: the backup
    # keeps the pair of the copy. The drop-in runs after the module's preStart, which
    # starts barkd-backup.
    other_words = " ".join(["zoo"] * 11 + ["wrong"])
    swap = "/run/barkd-backup-test-swap"
    swap_script = "\n".join([
        "#!/bin/sh",
        "set -e",
        # The unit's PATH has neither runuser nor sqlite3
        "PATH=/run/current-system/sw/bin",
        f"{as_barkd} cp {swap}.mnemonic {mnemonic}",
        f"{as_barkd} sqlite3 {db_q} \"UPDATE bark_properties SET fingerprint = 'swapped'\"",
    ]) + "\n"
    drop_in = f"[Service]\nExecStartPre=+{swap}\n"
    succeed(
        f"printf %s '{other_words}' > {swap}.mnemonic",
        f"printf %s {shlex.quote(swap_script)} > {swap}",
        f"chmod +x {swap}",
        "mkdir -p /run/systemd/system/duplicity.service.d",
        f"printf %s {shlex.quote(drop_in)} > /run/systemd/system/duplicity.service.d/barkd-swap.conf",
        "systemctl daemon-reload",
        "systemctl start duplicity",
        "rm -r /run/systemd/system/duplicity.service.d",
        "systemctl daemon-reload",
    )
    succeed(f"cmp {swap}.mnemonic {mnemonic}")
    restored = "/tmp/barkd-backup-restored"
    for name in ["mnemonic", "db.sqlite"]:
        succeed(f"{run_duplicity} restore --path-to-restore {current.lstrip('/')}/{name}"
                f" file:///var/lib/localBackups {restored}-{name}")
    assert_full_match(f"cat {restored}-mnemonic", re.escape(words))
    assert_full_match(f"sqlite3 {restored}-db.sqlite 'SELECT fingerprint FROM bark_properties'", f"{fingerprint}\n")
    succeed(
        f"rm -r {swap} {swap}.mnemonic {restored}-mnemonic {restored}-db.sqlite {shlex.quote(nwc)} {shlex.quote(nwc_temp)}",
        f"printf %s '{words}' | {as_barkd} tee {mnemonic} > /dev/null",
        f"""{as_barkd} sqlite3 {db_q} "UPDATE bark_properties SET fingerprint = '{fingerprint}'" """,
    )

    def assert_backup_fails(error):
        machine.fail("systemctl start duplicity")
        assert_full_match("systemctl show -P Result barkd-backup", "exit-code\n")
        succeed(f"journalctl -u barkd-backup -g {shlex.quote(error)}")
        # A failed backup leaves no copy behind
        machine.fail(f"test -e {current} || test -e /var/lib/barkd-backup/.next")

    # A data dir that barkd can't search hides the wallet from the checks, unlike an
    # empty one (see below)
    data_dir_q = shlex.quote(data_dir)
    succeed(f"chmod 600 {data_dir_q}")
    try:
        assert_backup_fails("barkd can't access its data dir")
    finally:
        succeed(f"chmod 700 {data_dir_q}")
    # A database without wallet properties, e.g. one that Bark created for a mnemonic alone
    succeed(f"{as_barkd} sqlite3 {db_q} 'DELETE FROM bark_properties'")
    assert_backup_fails("has no wallet properties")
    # A database of another wallet, e.g. while a restore replaces the wallet
    succeed(f"""{as_barkd} sqlite3 {db_q} "INSERT INTO bark_properties VALUES (1, 'deadbeef')" """)
    assert_backup_fails("doesn't belong to the database")
    succeed(f"{as_barkd} sqlite3 {db_q} 'DELETE FROM bark_properties' \"{properties}\"")
    # barkd stopped between moving a new wallet's database and its mnemonic into place
    succeed(f"mv {mnemonic} {staged}/mnemonic")
    assert_backup_fails("hasn't finished moving a new Bark wallet")
    # A database without a mnemonic, or with an empty one
    succeed(f"rm -r {staged}")
    assert_backup_fails("has a database, but no readable mnemonic")
    succeed(f"{as_barkd} touch {mnemonic}")
    assert_backup_fails("has a database, but no readable mnemonic")
    # Without a wallet, the backup has no copy
    succeed(f"rm -f {mnemonic} {db_q} {journal_q}", "systemctl start duplicity")
    if any(path.lstrip("/") in backup_files() for path in [copy, mnemonic_copy]):
        raise Exception("Backup has a barkd wallet copy although there is no wallet.")
    # A mnemonic without its database
    succeed(f"{as_barkd} touch {mnemonic}")
    assert_backup_fails("has a mnemonic, but no database")
    succeed(f"rm {mnemonic}", "systemctl start duplicity")


def check_linked_backup_paths(backup_files):
    """duplicity stores a symlink as a link. A data dir that is a symlink, or
    that has one in its path, must fail the backup. A real dir must pass, and
    a link inside the dir must not fail it."""
    data_dir = test_data["backups"]["bitcoindDir"]
    real_dir = f"{data_dir}.real"
    inside = f"{data_dir}/blocks-on-another-disk"

    def invocation_id():
        return succeed("systemctl show -P InvocationID duplicity").strip()

    def fail_backup(path, link):
        previous = invocation_id()
        # These backups fail fast, so their starts would hit systemd's start limit
        succeed("systemctl reset-failed duplicity")
        machine.fail("systemctl start duplicity")
        invocation = invocation_id()
        assert invocation != previous, "The backup didn't run"
        journal = f"journalctl -b -o cat _SYSTEMD_INVOCATION_ID={invocation}"
        error = (
            f"The backup path {path} is a symlink or has a symlink in its path: {link}."
        )
        advice = "Set the matching option to the real path, or replace the symlink with that path."
        succeed(f"{journal} | grep -F {shlex.quote(error)}")
        succeed(f"{journal} | grep -F {shlex.quote(advice)}")

    # The data dir itself is a symlink
    succeed(f"mv {shlex.quote(data_dir)} {shlex.quote(real_dir)}",
            f"ln -s {shlex.quote(real_dir)} {shlex.quote(data_dir)}")
    try:
        fail_backup(data_dir, data_dir)
    finally:
        succeed(f"rm {shlex.quote(data_dir)}",
                f"mv {shlex.quote(real_dir)} {shlex.quote(data_dir)}")

    # The wallet copies are a staged directory inside the data dir.
    wallet_dir = f"{data_dir}/wallet-backups"
    if machine.execute(f"test -d {shlex.quote(wallet_dir)}")[0] == 0:
        succeed(f"mv {shlex.quote(wallet_dir)} {shlex.quote(wallet_dir)}.real",
                f"ln -s {shlex.quote(wallet_dir)}.real {shlex.quote(wallet_dir)}")
        try:
            fail_backup(wallet_dir, wallet_dir)
        finally:
            succeed(f"rm {shlex.quote(wallet_dir)}",
                    f"mv {shlex.quote(wallet_dir)}.real {shlex.quote(wallet_dir)}")

    # A parent of a dump path is a symlink. The dump file itself stays a real file.
    dump_parent = "/var/backup"
    dumps = [
        "/var/backup/postgresql/btcpaydb.sql.gz",
        "/var/backup/postgresql/nbxplorer.sql.gz",
    ]
    if "btcpayserver" in enabled_tests and machine.execute(f"test -e {dump_parent}/postgresql")[0] == 0:
        succeed(f"mv {dump_parent} {dump_parent}.real",
                f"ln -s {dump_parent}.real {dump_parent}")
        try:
            fail_backup(dumps[0], dump_parent)
        finally:
            succeed(f"rm {dump_parent}",
                    f"mv {dump_parent}.real {dump_parent}")

        # A first backup has no dump yet. The dump service creates it after the
        # early check, so the check before duplicity must see the linked parent.
        succeed(*[f"rm -f {shlex.quote(dump)}" for dump in dumps])
        succeed(f"mv {dump_parent} {dump_parent}.real",
                f"ln -s {dump_parent}.real {dump_parent}")
        try:
            fail_backup(dumps[0], dump_parent)
        finally:
            succeed(f"rm {dump_parent}",
                    f"mv {dump_parent}.real {dump_parent}")

    # A link inside the data dir does not fail the backup
    succeed(f"ln -s blocks {shlex.quote(inside)}")
    try:
        succeed("systemctl reset-failed duplicity", "systemctl start duplicity")
        files = backup_files()
        if data_dir.lstrip("/") not in files:
            raise Exception(f"Backup has no '{data_dir}': {files}")
    finally:
        succeed(f"rm {shlex.quote(inside)}")
