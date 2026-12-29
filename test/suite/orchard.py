@test("orchard")
def test_orchard():
    data = test_data["orchard"]
    url = f"http://{ip('orchard')}:{data['port']}"
    mint_url = f"{data['mintApi']}/v1"
    assert_running("orchard")
    machine.wait_until_succeeds(f"curl -fsS {url}/config.json")
    runtime = succeed_json(f"curl -fsS {url}/config.json")
    assert runtime["mint"]["enabled"]
    assert not runtime["mode"]["dev_auth_bypass"]
    assert "<html" in succeed(f"curl -fsS {url}/")

    def graphql(query, token=None):
        auth = f"-H 'Authorization: Bearer {token}'" if token else ""
        return succeed_json(
            f"curl -fsS -H 'Content-Type: application/json' {auth} "
            f"--data {shlex.quote(json.dumps({'query': query}))} {url}/api"
        )

    def query_ok(query, token=None):
        result = graphql(query, token)
        assert not result.get("errors"), result
        return result["data"]

    def login():
        return query_ok('mutation { auth_authentication(authentication: {name: "admin", password: "test-password-long"}) { access_token } }')["auth_authentication"]["access_token"]

    # Public setup status is allowed; mint data and changes require login.
    assert "errors" in graphql('{ mint_info_rpc { name } }')
    assert "errors" in graphql('mutation { auth_initialize(initialize: {key: "wrong", name: "admin", password: "test-password-long"}) { access_token } }')
    setup_key = succeed(f"cat {data['setupKeyFile']}").strip()
    token = query_ok(
        'mutation { auth_initialize(initialize: {key: ' + json.dumps(setup_key)
        + ', name: "admin", password: "test-password-long"}) { access_token } }'
    )["auth_initialize"]["access_token"]
    result = query_ok('{ mint_info { name } mint_info_rpc { name } mint_balances { keyset balance } mint_keysets { id } }', token)
    assert result["mint_info"]["name"] == "Bitcoinix test mint", result
    assert result["mint_info_rpc"]["name"] == "Bitcoinix test mint", result
    assert result["mint_balances"] == [], result
    assert result["mint_keysets"], result
    if "socksAddress" in data:
        wait_for_open_port(data["socksAddress"], data["socksPort"])
        # These names cannot resolve locally. The fixture accepts only these
        # hosts, so the successful mint queries above also check local bypass.
        for host in ["orchard-proxy.invalid", "orchard-proxy.local", "orchard-proxy.lan", "orchard-proxy.internal", "orchard-proxy"]:
            image = query_ok('{ public_image(url: "http://' + host + '/icon") { data type } }', token)["public_image"]
            assert image["type"] == "application/json", image
            assert image["data"] == "data:application/json;base64," + base64.b64encode(b'{"via":"socks"}').decode(), image
        urls = query_ok('{ public_urls(urls: ["http://orchard-proxy.invalid/v1/info", "http://orchard-proxy.onion/v1/info", "http://orchard-proxy.local/v1/info"]) { status has_data } }', token)["public_urls"]
        assert urls == [{"status": 200, "has_data": True}] * 3, urls
        ports = query_ok('{ public_ports(targets: [{host: "orchard-proxy.invalid", port: 443}, {host: "orchard-proxy.onion", port: 443}]) { reachable } }', token)["public_ports"]
        assert ports == [{"reachable": True}] * 2, ports
        # A Tor lookup resolving to a private IP is still blocked. Failed Tor
        # lookups must not fall back to local DNS or a direct connection either.
        urls = query_ok('{ public_urls(urls: ["http://orchard-private.invalid/", "http://orchard-fail.invalid/"]) { status } }', token)["public_urls"]
        assert urls == [{"status": None}] * 2, urls
        ports = query_ok('{ public_ports(targets: [{host: "orchard-private.invalid", port: 80}, {host: "orchard-fail.invalid", port: 80}]) { reachable error } }', token)["public_ports"]
        assert all(not port["reachable"] for port in ports), ports
        assert "private/reserved" in ports[0]["error"], ports
        machine.fail("test -e /tmp/orchard-dns-leak")
        machine.fail("test -e /tmp/orchard-bad-connect")
    query_ok('mutation { mint_name_update(name: "Orchard test mint") { name } }', token)
    machine.wait_until_succeeds(f"curl -fsS {mint_url}/info | jq -e '.name == \"Orchard test mint\"'")

    # The service's supplementary group grants only read access to the live
    # mint DB/WAL/SHM. Neither signing secrets nor the mint directory are shared.
    as_orchard = f"setpriv --reuid={data['user']} --regid={data['group']} --groups=orchard-mint --"
    database = f"{data['mintDataDir']}/cdk-mintd.sqlite"
    for suffix in ["", "-wal", "-shm"]:
        succeed(f"{as_orchard} test -r {database}{suffix}")
        machine.fail(f"{as_orchard} test -w {database}{suffix}")
    backend_secret = (
        "/run/cdk-mintd/lnd.macaroon"
        if data["mintBackend"] == "lnd"
        else f"{data['clnNetworkDir']}/lightning-rpc"
    )
    for path in [data["seedFile"], f"{data['rpcTlsDir']}/server/server.key", backend_secret]:
        succeed(f"test -e {path}")
        machine.fail(f"{as_orchard} test -r {path}")
    machine.fail(f"find {data['rpcTlsDir']} -name 'ca.key' | grep .")
    machine.fail(f"{as_orchard} test -w {data['mintDataDir']}")
    machine.fail(f"runuser -u nobody -- cat {data['setupKeyFile']}")
    # Check the same RPC with and without credentials, so proto parsing or an
    # unavailable listener cannot make the authentication test pass spuriously.
    rpc = (f"grpcurl -H 'x-cdk-protocol-version: 1.0.0' -connect-timeout 3 -max-time 5 -cacert {data['rpcTlsDir']}/client/ca.pem "
           f"-import-path {os.path.dirname(data['proto'])} -proto {os.path.basename(data['proto'])}")
    method = f"{data['rpcAddress']}:{data['mintRpcPort']} cdk_mint_management_v1.CdkMint/GetInfo"
    rpc_info = succeed_json(
        f"{rpc} -cert {data['rpcTlsDir']}/client/client.pem "
        f"-key {data['rpcTlsDir']}/client/client.key {method}"
    )
    assert rpc_info["name"] == "Orchard test mint", rpc_info
    machine.fail(f"{rpc} {method}")
    crypto_key = succeed(f"sha256sum {data['dataDir']}/crypto.key")
    succeed("systemctl stop cdk-mintd")
    machine.wait_until_succeeds("test $(systemctl is-active orchard) = inactive")
    # Mint maintenance must not let another user replace the login/setup page.
    status, out = machine.execute(
        f"runuser -u nobody -- timeout 3 nc -l {ip('orchard')} {data['port']} 2>&1"
    )
    assert re.search("Address already in use|Cannot assign requested address", out), \
        f"An unprivileged user took Orchard's port (status {status}): {out!r}"
    machine.fail(f"curl -sS --max-time 3 {url}/")
    if "netns-isolation" not in enabled_tests:
        assert_matches(f"ss -Htlnp 'sport = :{data['port']}'", r'\("systemd",pid=1,')
        machine.fail("test -e /run/orchard/orchard.sock")
    succeed("systemctl start cdk-mintd")
    machine.wait_for_unit("orchard")
    machine.wait_until_succeeds(f"curl -fsS {url}/config.json")
    assert succeed(f"sha256sum {data['dataDir']}/crypto.key") == crypto_key
    # Accounts persist but JWTs deliberately don't survive an Orchard restart.
    token = login()
    result = query_ok('{ mint_info_rpc { name } mint_balances { keyset balance } mint_keysets { id } }', token)
    assert result["mint_info_rpc"]["name"] == "Orchard test mint", result
    assert result["mint_balances"] == [], result
    assert result["mint_keysets"], result
    query_ok('mutation { mint_name_update(name: "Bitcoinix test mint") { name } }', token)

    # A live tmpfiles run must preserve access without restarting either service
    # or invalidating the login session. Repeat to catch an existing masked ACL.
    mint_invocation = succeed("systemctl show -P InvocationID cdk-mintd")
    orchard_invocation = succeed("systemctl show -P InvocationID orchard")
    mint_directory_rule = next(
        line for line in succeed("systemd-tmpfiles --cat-config").splitlines()
        if line.startswith("d ") and shlex.split(line)[1] == data["mintDataDir"]
    )
    for _ in range(2):
        # Run the actual directory rule alone to observe the interval before
        # tmpfiles reaches its glob-capable rules (including the ACL repair).
        succeed(f"printf '%s\\n' {shlex.quote(mint_directory_rule)} | systemd-tmpfiles --create -")
        assert query_ok('{ mint_keysets { id } }', token)["mint_keysets"]
        succeed(f"systemd-tmpfiles --create --prefix={data['mintDataDir']}")
        assert query_ok('{ mint_keysets { id } }', token)["mint_keysets"]
        assert succeed("systemctl show -P InvocationID cdk-mintd") == mint_invocation
        assert succeed("systemctl show -P InvocationID orchard") == orchard_invocation
        succeed(f"{as_orchard} test -x {data['mintDataDir']}")
        machine.fail(f"{as_orchard} test -r {data['mintDataDir']}")
        machine.fail(f"{as_orchard} test -w {data['mintDataDir']}")
        for suffix in ["", "-wal", "-shm"]:
            succeed(f"{as_orchard} test -r {database}{suffix}")
            machine.fail(f"{as_orchard} test -w {database}{suffix}")

    # Dormant ACL entries must not regain read or write access. Check both
    # startup and tmpfiles, which must replace rather than merge access ACLs.
    database_files = [f"{database}{suffix}" for suffix in ["", "-wal", "-shm"]]
    files = " ".join(database_files)
    as_nobody = "runuser -u nobody --"
    original_acls = succeed(f"getfacl -p {data['mintDataDir']} {files}")
    succeed("systemctl stop orchard")
    succeed(f"setfacl -m u:nobody:rwx,m::--- {data['mintDataDir']}")
    succeed(f"setfacl -m u:nobody:rw-,m::--- {files}")
    try:
        for _ in range(2):
            succeed("systemctl restart orchard")
            machine.wait_until_succeeds(f"curl -fsS {url}/config.json")
            token = login()
            assert query_ok('{ mint_keysets { id } }', token)["mint_keysets"]
            assert_matches(f"getfacl -cp {data['mintDataDir']}", r"(?m)^mask::--x$")
            machine.fail(f"{as_nobody} test -x {data['mintDataDir']}")
            machine.fail(f"{as_nobody} test -r {data['mintDataDir']}")
            machine.fail(f"{as_nobody} test -w {data['mintDataDir']}")
            for path in database_files:
                assert_matches(f"getfacl -cp {path}", r"(?m)^mask::r--$")
                # Check removal on the files too, independently of traversal.
                assert "user:nobody:" not in succeed(f"getfacl -cp {path}")
                machine.fail(f"{as_nobody} test -r {path}")
                machine.fail(f"{as_nobody} test -w {path}")
            assert succeed("systemctl show -P InvocationID cdk-mintd") == mint_invocation
            # Reintroduce a masked directory entry while Orchard is running.
            # Tmpfiles must not revive it while restoring Orchard's access.
            succeed(f"setfacl -m u:nobody:rwx,m::--- {data['mintDataDir']}")
            succeed(f"systemd-tmpfiles --create --prefix={data['mintDataDir']}")
            machine.fail(f"{as_nobody} test -x {data['mintDataDir']}")
            assert "user:nobody:" not in succeed(f"getfacl -cp {data['mintDataDir']}")
            for path in database_files:
                machine.fail(f"{as_nobody} test -r {path}")
            assert query_ok('{ mint_keysets { id } }', token)["mint_keysets"]
    finally:
        succeed(f"printf '%s' {shlex.quote(original_acls)} | setfacl --restore=-")

    # Force setfacl to fail by changing ownership of the live DB. This also
    # checks that the grant runs as the mint user, without root's override.
    # The mint keeps its open database handles throughout the Orchard failure.
    succeed("systemctl stop orchard")
    database_owner = succeed(f"stat -c '%u:%g' {database}").strip()
    try:
        # setfacl skips writes for an ACL that already matches.
        succeed(f"setfacl -b {database}")
        succeed(f"chown root:root {database}")
        machine.fail("systemctl start orchard")
        succeed("systemctl stop orchard")  # Cancel the automatic retry.
        assert_running("cdk-mintd")
        assert succeed("systemctl show -P InvocationID cdk-mintd") == mint_invocation
        assert succeed_json(f"curl -fsS {mint_url}/info")["name"] == "Bitcoinix test mint"
    finally:
        succeed(f"chown {database_owner} {database}")
    succeed("systemctl start orchard")
    machine.wait_until_succeeds(f"curl -fsS {url}/config.json")
    assert query_ok('{ mint_keysets { id } }', login())["mint_keysets"]

    if data["backups"]:
        check_orchard_backup(data, url)
        # The account is in the restored database
        assert query_ok('{ mint_keysets { id } }', login())["mint_keysets"]


def check_orchard_backup(data, url):
    """The backup has a consistent copy of Orchard's database and key, and nothing from
    its data dir. Orchard runs again after a restore."""
    data_dir, user = data["dataDir"], data["user"]
    database, key = f"{data_dir}/orchard.db", f"{data_dir}/crypto.key"
    stage = "/var/lib/orchard-backup"
    copy, key_copy = f"{stage}/current/orchard.db", f"{stage}/current/crypto.key"
    duplicity = "export $(cat /secrets/backup-encryption-env); duplicity"
    destination = "file:///var/lib/localBackups"
    as_user = f"runuser -u {user} --"
    marker = "/var/lib/nixos/orchard-backup-other"

    def backup_files():
        listing = succeed(f"{duplicity} list-current-files {destination}").splitlines()
        return {f"/{line.split()[-1]}" for line in listing if line.strip()}

    # Make a live snapshot. Only the backup unit may access it as Orchard's user.
    succeed("systemctl reset-failed orchard", "systemctl start orchard-backup", f"{as_user} test -r {copy}",
            f"cmp {key} {key_copy}")
    assert_full_match(f"{as_user} sqlite3 {copy} 'PRAGMA integrity_check'", "ok\n")
    for unit in ["orchard"] + ([] if "netns-isolation" in enabled_tests else ["orchard-proxy"]):
        pid = succeed(f"systemctl show -P MainPID {unit}").strip()
        assert int(pid) > 0
        succeed(f"nsenter -t {pid} -m -- test ! -e {stage}/current")
        # The /proc check below relies on this
        assert_full_match(f"systemctl show -P PrivateUsers {unit}", "yes\n")

    # Keep Orchard stopped so it cannot remove the rollback journal or reopen a FIFO.
    succeed("systemctl stop cdk-mintd",
            f"{as_user} sqlite3 {database} 'PRAGMA journal_mode=PERSIST; BEGIN; CREATE TABLE journal_test(x); ROLLBACK;'",
            f"test -s {database}-journal", "systemctl start duplicity", f"test -s {database}-journal")
    files = backup_files()
    assert {copy, key_copy} <= files, files
    assert not [path for path in files if path.startswith(data_dir + "/")]
    for path in (copy, key_copy):
        assert_file_metadata(path, owner=user, mode="600")
    key_hash = succeed(f"sha256sum < {key}")
    # As in the documented restore
    restored = "/root/orchard-restore/snapshot"
    restore = data["restore"]
    succeed("install -d -m 700 /root/orchard-restore",
            f"{duplicity} restore --path-to-restore {stage.lstrip('/')}/current {destination} {restored}")

    # Missing one or both files must fail
    for path in (database, key):
        succeed(f"mv {path} {path}.saved")
        machine.fail("systemctl start orchard-backup")
        machine.fail(f"test -e {stage}/current")
        succeed("systemctl reset-failed orchard-backup", f"mv {path}.saved {path}")
    succeed(f"mv {database} {database}.saved", f"mv {key} {key}.saved")
    machine.fail("systemctl start orchard-backup")
    machine.fail(f"test -e {database}")
    machine.fail(f"test -e {stage}/current")
    succeed(f"mv {key}.saved {key}", f"{as_user} mkfifo -m 400 {database}", f"touch {marker}")
    machine.fail("systemctl start duplicity")
    succeed("systemctl is-failed orchard-backup", current_run_log_has_string("orchard-backup", "Expected a regular file"))
    files = backup_files()
    assert marker in files and copy not in files and key_copy not in files
    succeed(f"rm {marker}", f"mv -T {database}.saved {database}", "systemctl reset-failed orchard-backup duplicity")

    # A huge sparse key must fail at once instead of filling the backup
    succeed(f"mv {key} {key}.saved", f"{as_user} truncate -s 1T {key}")
    machine.fail("timeout 30 systemctl start orchard-backup")
    machine.fail(f"test -e {stage}/current")
    succeed(f"mv -T {key}.saved {key}", "systemctl reset-failed orchard-backup")

    # systemd ends a stopped copy, here at a shorter deadline. The lock keeps the
    # copy waiting until the test has stopped it.
    assert_full_match("systemctl show -P TimeoutStartUSec orchard-backup", "2min\n")
    dropin = "/run/systemd/system/orchard-backup.service.d"
    succeed(f"mkdir -p {dropin}",
            f"""cat > {dropin}/timeout.conf <<'EOF'
[Service]
TimeoutStartSec=15s
EOF""", "systemctl daemon-reload",
            f"systemd-run --unit orchard-lock $(type -P sqlite3) {database} '.timeout 5000' 'BEGIN EXCLUSIVE' \".shell $(type -P sleep) 60\"")
    copy_process = f"-u {user} -x sqlite3"
    try:
        machine.wait_until_succeeds(f"({as_user} sqlite3 {database} 'BEGIN IMMEDIATE' 2>&1 || true) | grep -q locked", timeout=10)
        succeed("systemctl start --no-block orchard-backup")
        machine.wait_until_succeeds(f"pkill -STOP {copy_process}", timeout=8)
        # Orchard runs as the same user. Only PrivateUsers keeps it from reaching the
        # staging directory through the copy's root directory.
        root = f"/proc/{succeed(f'pgrep {copy_process}').strip()}/root{stage}"
        probe = f"systemd-run --wait --pipe -p User={user} -p PrivateUsers=true $(type -P ls) {root} 2>&1"
        succeed(f"ls {root}")
        output = machine.fail(probe)
        assert "Permission denied" in output, output
        machine.wait_until_succeeds("systemctl is-failed orchard-backup", timeout=20)
        assert_full_match("systemctl show -P Result orchard-backup", "timeout\n")
        machine.fail(f"pgrep {copy_process}")
        for name in ("current", ".next"):
            machine.fail(f"test -e {stage}/{name}")
    finally:
        succeed("systemctl stop orchard-lock || true", f"rm {dropin}/timeout.conf", "systemctl daemon-reload",
                "systemctl reset-failed orchard-backup || true")

    succeed("systemctl start cdk-mintd")
    machine.wait_until_succeeds(f"curl -fsS {url}/config.json")
    # The documented restore must reject source links before stopping Orchard.
    for source, kind in ((f"{restored}/orchard.db", "regular file"), (f"{restored}/crypto.key", "regular file"),
                         (restored, "directory")):
        succeed(f"mv {source} {source}.saved", f"ln -s {source}.saved {source}")
        assert f"Expected a {kind} at {source}" in machine.fail(f"{restore} 2>&1")
        succeed("systemctl is-active orchard", f"rm {source}", f"mv {source}.saved {source}")

    # Restore over changed files, and masks and leftovers from a previous attempt.
    succeed("systemctl stop orchard", f"{as_user} sqlite3 {database} 'CREATE TABLE restore_test(x)'",
            f"head -c 32 /dev/urandom > {key}", f"chmod 777 {data_dir}")
    assert succeed(f"sha256sum < {key}") != key_hash
    # Orchard writes config.json at startup, through the link if it is still there.
    succeed(f"ln -sf crypto.key {data_dir}/config.json", f"ln -s missing {database}-shm",
            "mkdir -p /run/systemd/system.control")
    for unit in ("orchard", "orchard-backup"):
        succeed(f"ln -s /dev/null /run/systemd/system.control/{unit}.service")
    succeed("systemctl daemon-reload", restore)
    machine.wait_until_succeeds(f"curl -fsS {url}/config.json")
    succeed(f"test ! -L {database}-shm", "test -L /root/orchard-old.*/orchard.db-shm", "rm -r /root/orchard-restore")
    assert_file_metadata(data_dir, owner=user, mode="700")
    assert_full_match(f"{as_user} sqlite3 {database} 'PRAGMA integrity_check'", "ok\n")
    assert_full_match(f"{as_user} sqlite3 {database} \"SELECT count(*) FROM sqlite_master WHERE name = 'restore_test'\"", "0\n")
    assert succeed(f"sha256sum < {key}") == key_hash

    # A masked dump must not archive the previous or a partial snapshot.
    succeed("systemctl start orchard-backup", f"test -f {copy}",
            f"mkdir {stage}/.next", f"touch {stage}/.next/partial {marker}")
    mask = "/run/systemd/system.control/orchard-backup.service"
    succeed("mkdir -p /run/systemd/system.control", f"ln -s /dev/null {mask}", "systemctl daemon-reload")
    try:
        assert_full_match("systemctl show -P LoadState orchard-backup", "masked\n")
        machine.fail("systemctl start duplicity")
        machine.fail(f"test -e {stage}/current")
        files = backup_files()
        assert copy not in files and key_copy not in files and f"{stage}/.next/partial" not in files
        assert marker in files
    finally:
        succeed(f"rm {mask} {marker}", f"rm -r {stage}/.next", "systemctl daemon-reload", "systemctl reset-failed duplicity")
    machine.wait_until_succeeds(f"curl -fsS {url}/config.json")
