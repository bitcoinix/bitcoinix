@test("regtest")
def test_regtest():
    def enabled(unit):
        if unit in enabled_tests:
            # The preceding tests may have restarted the unit. This only waits
            # for systemd; each check below must also wait for service readiness.
            machine.wait_for_unit(unit)
            return True
        else:
            return False

    def get_block_height(ip, port):
        return (
            """echo '{"method": "blockchain.headers.subscribe", "id": 0}'"""
            f" | nc {ip} {port} | head -1 | jq -M .result.height"
        )

    num_blocks = test_data["num_blocks"]

    if enabled("electrs"):
        machine.wait_until_succeeds(current_run_log_has_string("electrs", "serving Electrum RPC"))
        # electrs serves requests while it is still indexing
        machine.wait_until_succeeds(
            f"[[ $({get_block_height(ip('electrs'), 50001)}) == {num_blocks} ]]"
        )
        # The history of the address that mined the blocks is in the index
        block = succeed_json("bitcoin-cli getblock $(bitcoin-cli getblockhash 1) 2")
        script = block["tx"][0]["vout"][0]["scriptPubKey"]["hex"]
        scripthash = hashlib.sha256(bytes.fromhex(script)).digest()[::-1].hex()
        history = succeed_json(
            f"""echo '{{"method": "blockchain.scripthash.get_history", "params": ["{scripthash}"], "id": 0}}'"""
            f" | nc {ip('electrs')} 50001 | head -1"
        )
        assert history["result"], f"electrs returned no history for {scripthash}: {history}"

    if enabled("fulcrum"):
        machine.wait_until_succeeds(current_run_log_has_string("fulcrum", "listening for connections"))
        assert_full_match(get_block_height(ip('fulcrum'), 50002), f"{num_blocks}\n")

    if enabled("rbitcoin"):
        # rbitcoin syncs bitcoind's chain (its only peer) and agrees on the tip
        machine.wait_until_succeeds(
            f"[[ $(runuser -u operator -- rbitcoin-cli getblockcount) == {num_blocks} ]]"
        )
        best = succeed("runuser -u operator -- rbitcoin-cli getbestblockhash").strip().strip('"')
        assert best == succeed("bitcoin-cli getbestblockhash").strip(), best
        if test_data["rbitcoin"]["electrum"]:
            wait_for_open_port(ip("rbitcoin"), 50003)
            assert_full_match(get_block_height(ip('rbitcoin'), 50003), f"{num_blocks}\n")

    if enabled("clightning"):
        machine.wait_until_succeeds(
            f"[[ $(runuser -u operator -- lightning-cli getinfo | jq -M .blockheight) == {num_blocks} ]]"
        )

    if enabled("lnd"):
        machine.wait_until_succeeds(
            f"[[ $(runuser -u operator -- lncli getinfo | jq -M .block_height) == {num_blocks} ]]"
        )

    if enabled("btcpayserver"):
        machine.wait_until_succeeds(log_has_string("nbxplorer", f"At height: {num_blocks}"))
        # BTCPay 2.4.5 blocks outbound requests to private addresses by default
        # and the internal lnd REST API is one. The `btcpayserver` test curls lnd
        # itself, so only a Greenfield request exercises BTCPay's own HTTP client.
        api = f"http://{ip('btcpayserver')}:23000/api/v1"
        info = succeed_json(f'curl -fsS -u "{btcpayserver_admin()}" {api}/server/lightning/BTC/info')
        assert info["blockHeight"] == num_blocks, info
        machine.wait_until_succeeds(f"[[ $(curl -fsS {api}/health | jq -M .synchronized) == true ]]")

    if enabled("mempool"):
        assert_running("nginx")
        machine.wait_until_succeeds(
            f"[[ $(curl -fsS http://{ip('nginx')}:60845/api/v1/blocks/tip/height) == {num_blocks} ]]"
        )
        # Exercise the API path used by the frontend's ROOT_NETWORK setting.
        genesis = succeed("bitcoin-cli getblockhash 0").strip()
        assert_full_match(
            f"curl -fsS http://{ip('nginx')}:60845/api/block-height/0", genesis
        )


# Impure: mines a block. Runs after `regtest`, which checks the block count.
@test("rbitcoin-mempool")
def test_rbitcoin_mempool():
    api = f"http://{ip('nginx')}:60845/api/v1"
    num_blocks = test_data["num_blocks"]

    # mempool authenticates with rbitcoin's cookie, so it gets no bitcoind RPC user
    succeed("! test -e /secrets/bitcoin-rpcpassword-mempool")

    # Address data comes from rbitcoin's Electrum server, not its RPC.
    # Query by scripthash: mempool decodes addresses as mainnet, so a regtest
    # address would fail before reaching Electrum.
    script = succeed(
        "bitcoin-cli getblock $(bitcoin-cli getblockhash 1) 2"
        " | jq -r '.tx[0].vout[0].scriptPubKey.hex'"
    ).strip()
    scripthash = succeed(
        f"printf \"$(echo {script} | sed 's/../\\\\x&/g')\" | sha256sum | cut -d' ' -f1"
    ).strip()
    machine.wait_until_succeeds(
        f"[[ $(curl -fsS {api}/scripthash/{scripthash} | jq .chain_stats.tx_count) -ge 1 ]]"
    )

    # mempool keeps the cookie it has read, so it must stop once the publisher
    # withdraws it, or it would send it to whoever listens on the port next.
    # Close rbitcoin's RPC listener while its process keeps running, as an
    # accept error or a shutdown that is still flushing leaves it.
    ns = "ip netns exec nb-rbitcoin " if "netns-isolation" in enabled_tests else ""
    since = succeed("date +%s").strip()
    succeed(f"{ns}ss -K -tl 'sport = :18453'")
    machine.wait_until_succeeds(f"journalctl -u mempool --since=@{since} --grep '^Stopped mempool'")
    succeed("test ! -e /run/rbitcoin-rpc/rpc.cookie", "systemctl is-active rbitcoin")

    def mempool_waits():
        # mempool runs its start script, which waits for the cookie, and not
        # its backend, so it sends RPC nowhere
        machine.wait_until_succeeds(
            f"journalctl -u mempool --since=@{since} --grep \"Waiting for rbitcoin's RPC cookie\""
        )
        succeed(
            "systemctl is-active mempool",
            "readlink /proc/$(systemctl show -P MainPID mempool)/exe | grep -q '/bin/bash$'",
            "test ! -e /run/rbitcoin-rpc/rpc.cookie",
        )

    # The publisher restarts and waits for the port. It wants mempool, which
    # starts again and waits in its start script
    mempool_waits()
    # BindsTo stops mempool only when the publisher exits, not while it waits
    waiting = succeed("date +%s").strip()
    machine.sleep(15)
    mempool_waits()
    machine.fail(f"journalctl -u mempool --since=@{waiting} --grep '^Stopped mempool'")

    # Nothing on the boot path waits for the cookie, which after a restart
    # comes only once rbitcoin has caught up: multi-user.target and mempool
    # start at once
    succeed(
        "systemctl stop mempool",
        "timeout 30 systemctl start mempool",
        "systemctl stop mempool",
        "timeout 30 systemctl start multi-user.target",
        "systemctl is-active multi-user.target",
    )
    mempool_waits()

    # rbitcoin opens a closed listener again only when it restarts. It writes
    # a new RPC cookie on every start, and mempool, started again by the
    # publisher, must keep following the chain with it.
    succeed("systemctl restart rbitcoin")
    succeed(
        "bitcoin-cli -rpcwallet=test generatetoaddress 1"
        " $(bitcoin-cli -rpcwallet=test getnewaddress)"
    )
    machine.wait_until_succeeds(
        f"[[ $(curl -fsS {api}/blocks/tip/height) == {num_blocks + 1} ]]"
    )


# Impure: mines blocks, restarts and kills rbitcoin, and restores the
# explorer's store. Runs after `regtest`, which checks the block count.
@test("rbitcoin-space-follows-node")
def test_rbitcoin_space_follows_node():
    base = f"http://{ip('rbitcoin-space')}:60847"

    def mine_and_follow():
        # The explorer's block table (`/api/v1/blocks`, written by its
        # `follow` task from Esplora) must reach a block mined just now, not
        # only the node (`/api/blocks/tip/height` passes the node's answer on)
        succeed(
            "bitcoin-cli -rpcwallet=test generatetoaddress 1"
            " $(bitcoin-cli -rpcwallet=test getnewaddress)"
        )
        height = succeed("bitcoin-cli getblockcount").strip()
        machine.wait_until_succeeds(
            f"[[ $(curl -fsS {base}/regtest/api/v1/blocks | jq '.[0].height') == {height} ]]"
        )

    mine_and_follow()

    def main_pid():
        return succeed("systemctl show -p MainPID --value rbitcoin-space").strip()

    def expect_new_cookie_accepted(old_pid):
        # rbitcoin wrote a new cookie on start. The explorer reads it only at its
        # own start, so it must have been restarted with rbitcoin.
        machine.wait_until_succeeds(
            f"[[ $(systemctl show -p MainPID --value rbitcoin-space) != {old_pid} ]]"
            " && systemctl is-active rbitcoin-space"
        )
        rbitcoin_space_wait_ready()

    # An explicit restart is repeated to the explorer (PartOf)
    pid = main_pid()
    succeed("systemctl restart rbitcoin")
    expect_new_cookie_accepted(pid)
    mine_and_follow()

    # A crash stops the explorer (BindsTo). rbitcoin's automatic restart
    # starts it again (WantedBy rbitcoin).
    pid = main_pid()
    succeed("systemctl kill -s KILL rbitcoin")
    expect_new_cookie_accepted(pid)
    # Not `assert_running`: the kill above logged "Failed with result 'signal'"
    machine.wait_for_unit("rbitcoin")
    mine_and_follow()

    # A manual stop sticks while rbitcoin keeps running
    succeed("systemctl stop rbitcoin-space")
    machine.sleep(15)
    machine.fail("systemctl is-active rbitcoin-space")
    succeed("systemctl start rbitcoin-space")
    rbitcoin_space_wait_ready()

    def explorer_waits(since):
        # The explorer runs its start script, which waits for rbitcoin's
        # ports, and not the explorer, so it connects nowhere
        machine.wait_until_succeeds(
            f"journalctl -u rbitcoin-space --since=@{since} --grep \"Waiting for rbitcoin's\""
        )
        succeed(
            "systemctl is-active rbitcoin-space",
            "readlink /proc/$(systemctl show -P MainPID rbitcoin-space)/exe | grep -q '/bin/bash$'",
        )
        machine.fail(f"curl -sS {base}/readyz")

    # Starting only the explorer, as a switch that adds it to a running
    # rbitcoin does, starts the units that watch rbitcoin's ports (BindsTo),
    # and the explorer once they have seen them
    rbitcoin_pid = succeed("systemctl show -P MainPID rbitcoin").strip()
    succeed("systemctl stop rbitcoin-space rbitcoin-space-servers")
    succeed("test ! -e /run/rbitcoin-space-servers/owned")
    succeed("timeout 30 systemctl start rbitcoin-space")
    # The explorer starts while the watcher is still activating, and BindsTo
    # leaves it running
    machine.wait_until_succeeds("systemctl is-active rbitcoin-space-servers")
    machine.wait_until_succeeds("test -e /run/rbitcoin-space-servers/owned")
    succeed("systemctl is-active rbitcoin-space")
    rbitcoin_space_wait_ready()
    assert_full_match("systemctl show -P MainPID rbitcoin", f"{rbitcoin_pid}\n")

    # The explorer stops when rbitcoin loses its Esplora port while its process
    # keeps running, as after a `stop` over RPC, which closes the listeners
    # first and then flushes for minutes, or an accept error. Close the
    # listener, and without netns isolation take the port as another user.
    ns = "ip netns exec nb-rbitcoin " if "netns-isolation" in enabled_tests else ""
    since = succeed("date +%s").strip()
    squatter_log = "/tmp/rbitcoin-esplora-squatter.log"
    succeed(f"{ns}ss -K -tl 'sport = :3003'")
    if not ns:
        succeed(
            f"install -o nobody -m 600 /dev/null {squatter_log}",
            "systemd-run --uid=nobody --unit=rbitcoin-esplora-squatter"
            " \"$(readlink -f \"$(command -v socat)\")\""
            f" TCP-LISTEN:3003,bind=127.0.0.1,reuseaddr,fork SYSTEM:'echo connected >> {squatter_log}'"
        )
        wait_for_open_port("127.0.0.1", 3003)
    machine.wait_until_succeeds(
        f"journalctl -u rbitcoin-space --since=@{since} --grep '^Stopped rbitcoin.space block explorer'"
    )
    # Until the watcher sees the port change hands (it checks every 5 s), the
    # running explorer can still connect to the squatter, which netns
    # isolation prevents. From here on, it must not.
    if not ns:
        connections = succeed(f"wc -l < {squatter_log}")
    succeed("test ! -e /run/rbitcoin-space-servers/owned", "systemctl is-active rbitcoin")
    assert_full_match("systemctl show -P MainPID rbitcoin", f"{rbitcoin_pid}\n")
    # The watcher restarts and waits for the ports. It wants the explorer,
    # which starts again and waits in its start script
    explorer_waits(since)
    # BindsTo stops the explorer only when a watcher exits, not while it waits
    waiting = succeed("date +%s").strip()
    machine.sleep(15)
    explorer_waits(since)
    machine.fail(f"journalctl -u rbitcoin-space --since=@{waiting} --grep '^Stopped rbitcoin.space block explorer'")

    # Nothing on the boot path waits for the ports, which after a restart
    # rbitcoin opens only once it has caught up: multi-user.target and the
    # explorer start at once
    since = succeed("date +%s").strip()
    succeed(
        "systemctl stop rbitcoin-space",
        "timeout 30 systemctl start rbitcoin-space",
        "systemctl stop rbitcoin-space",
        "timeout 30 systemctl start multi-user.target",
        "systemctl is-active multi-user.target",
    )
    explorer_waits(since)
    if not ns:
        assert_full_match(f"wc -l < {squatter_log}", connections)
        succeed("systemctl stop rbitcoin-esplora-squatter")
    # rbitcoin opens a closed listener again only when it restarts
    succeed("systemctl restart rbitcoin")
    rbitcoin_space_wait_ready()
    mine_and_follow()

    # Back up and restore the store as docs/service/rbitcoin-space.md says,
    # as the explorer's user, while a compromised explorer plants links in
    # its dataDir
    store = "/var/lib/rbitcoin-space/regtest.sqlite"
    backup = "/var/backup/rbitcoin-space/regtest.sqlite"
    as_user = 'env -i PATH="$PATH" runuser -u rbitcoin-space --'
    succeed(
        "install -d -m 700 -o rbitcoin-space -g rbitcoin-space /var/backup/rbitcoin-space",
        f"{as_user} sqlite3 -readonly {store} '.backup {backup}'",
    )
    # The explorer could read root's environment in /proc
    assert_full_match(f"ROOT_ONLY=1 {as_user} env | grep -c ROOT_ONLY || true", "0\n")

    succeed("systemctl stop rbitcoin-space")
    # The store, a link to a SQLite file that only root can read: the backup
    # fails and copies nothing
    secret = "/var/lib/rbitcoin-space-secret.sqlite"
    leaked = "/var/backup/rbitcoin-space/leaked.sqlite"
    succeed(
        f"sqlite3 {secret} \"create table s(v); insert into s values('root-only')\"",
        f"chmod 600 {secret}",
        f"{as_user} ln -sfT {secret} {store}",
    )
    machine.fail(f"{as_user} sqlite3 -readonly {store} '.backup {leaked}'")
    succeed(f"! grep -qs root-only {leaked}")

    # A link planted after the restore removed the store: the copy fails and
    # leaves the file it points to alone
    victim = "/etc/rbitcoin-space-victim"
    succeed(
        f"echo victim > {victim}",
        f"{as_user} rm -f {store} {store}-wal {store}-shm",
        f"{as_user} ln -sT {victim} {store}",
    )
    machine.fail(f"{as_user} cp {backup} {store}")
    assert_full_match(f"cat {victim}", "victim\n")

    # Without a link, the restore puts the backup in place
    succeed(
        f"{as_user} rm -f {store} {store}-wal {store}-shm",
        f"{as_user} cp {backup} {store}",
        "systemctl start rbitcoin-space",
    )
    assert_full_match(f"stat -c '%F %U' {store}", "regular file rbitcoin-space\n")
    rbitcoin_space_wait_ready()
    mine_and_follow()


@test("trustedcoin")
def test_trustedcoin():
    def expect_clightning_log(str):
        machine.wait_until_succeeds(log_has_string("clightning", str))

    expect_clightning_log(r"plugin-trustedcoin\b.*?\bbitcoind RPC working")
    # The startup line names the RPC user but must not show the password
    expect_clightning_log(r"plugin-trustedcoin\b.*?\bbitcoind RPC settings: .*password: <redacted>")
    status, _ = machine.execute(
        "journalctl -b --output=cat -u clightning | "
        "grep -Ff /secrets/bitcoin-rpcpassword-clightning >/dev/null"
    )
    assert status == 1, f"Expected no RPC password in the clightning journal (grep exited {status})"
    if "regtest" in enabled_tests:
        num_blocks = test_data["num_blocks"]
        expect_clightning_log(rf"plugin-trustedcoin\b.*?\breturning block {num_blocks}")
