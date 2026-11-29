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
        # Test `tor-socks-proxy` restarts BTCPay with Tor's SOCKS socket
        machine.wait_until_succeeds(current_run_log_has_string("btcpayserver", "Now listening on"))
        wait_for_open_port(ip("btcpayserver"), 23000)
        # BTCPay 2.4.5 blocks outbound requests to private addresses by default
        # and the internal lnd REST API is one. The `btcpayserver` test curls lnd
        # itself, so only a Greenfield request exercises BTCPay's own HTTP client.
        api = f"http://{ip('btcpayserver')}:23000/api/v1"
        admin = btcpayserver_admin()
        info = succeed_json(f'curl -fsS -u "{admin}" {api}/server/lightning/BTC/info')
        assert info["blockHeight"] == num_blocks, info
        # Create an invoice through BTCPay's Lightning client and read it back.
        # The Lightning node must have it, so BTCPay writes to this node.
        invoice = succeed_json(
            f'curl -fsS -u "{admin}" -X POST {api}/server/lightning/BTC/invoices '
            "-H 'Content-Type: application/json' "
            """-d '{"amount": "1000", "description": "bitcoinix test", "expiry": 600}'"""
        )
        assert invoice["status"] == "Unpaid" and invoice["amount"] == "1000", invoice
        assert re.fullmatch("[0-9a-f]{64}", invoice["paymentHash"]), invoice
        lookup = succeed_json(f'curl -fsS -u "{admin}" {api}/server/lightning/BTC/invoices/{invoice["id"]}')
        assert lookup["BOLT11"] == invoice["BOLT11"], (invoice, lookup)
        payment_hash = invoice["paymentHash"]
        backend = test_data["btcpayserver"]["lightningBackend"]
        if backend == "clightning":
            invoices = succeed_json(
                f"runuser -u operator -- lightning-cli listinvoices -k payment_hash={payment_hash}"
            )["invoices"]
            assert [(i["bolt11"], int(i["amount_msat"])) for i in invoices] == [(invoice["BOLT11"], 1000)], invoices
        elif backend == "lnd":
            node_invoice = succeed_json(f"runuser -u operator -- lncli lookupinvoice {payment_hash}")
            assert node_invoice["payment_request"] == invoice["BOLT11"], node_invoice
            assert int(node_invoice["value_msat"]) == 1000, node_invoice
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

    # mempool uses rbitcoin's RPC socket, so it gets no bitcoind RPC user, and
    # holds no RPC credential
    succeed("! test -e /secrets/bitcoin-rpcpassword-mempool")
    assert_full_match(
        "jq -c '.CORE_RPC' /var/cache/mempool/config.json",
        '{"SOCKET":"/run/rbitcoin-rpc-socket/rpc.sock","USERNAME":""}\n',
    )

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

    tip = num_blocks

    def mine_and_follow():
        nonlocal tip
        succeed(
            "bitcoin-cli -rpcwallet=test generatetoaddress 1"
            " $(bitcoin-cli -rpcwallet=test getnewaddress)"
        )
        tip += 1
        machine.wait_until_succeeds(f"[[ $(curl -fsS {api}/blocks/tip/height) == {tip} ]]")

    # mempool calls rbitcoin through its unix socket, never the TCP RPC port.
    # Without netns isolation, any local user can listen on that port while
    # rbitcoin doesn't hold it, and a client of the port would send its
    # requests there. Close rbitcoin's RPC listener while its process keeps
    # running, as an accept error or a shutdown that is still flushing leaves
    # it, and listen on the port as another user, who records every
    # connection.
    if test_data["rbitcoin"]["rpc"] and "netns-isolation" not in enabled_tests:
        connections = "/tmp/rbitcoin-mempool-squatter.log"
        succeed(
            f"install -o nobody -m 600 /dev/null {connections}",
            "printf '%s\\n' '#!/bin/sh'"
            f" 'echo connection >> {connections}'"
            f" 'timeout 1 cat >> {connections}'"
            " 'printf \"HTTP/1.1 401 Unauthorized\\r\\nContent-Length: 0\\r\\n\\r\\n\"'"
            " > /tmp/rbitcoin-mempool-squatter",
            "chmod 755 /tmp/rbitcoin-mempool-squatter",
        )
        since = succeed(
            "ss -K -tl 'sport = :18453' >/dev/null"
            " && systemd-run --uid=nobody --unit=rbitcoin-mempool-squatter"
            " --setenv=PATH=/run/current-system/sw/bin"
            " \"$(readlink -f \"$(command -v socat)\")\""
            " TCP-LISTEN:18453,bind=127.0.0.1,reuseaddr,fork EXEC:/tmp/rbitcoin-mempool-squatter"
            " >/dev/null && date +%s"
        ).strip()
        count = f"grep -c '^connection$' {connections} || true"
        # The squatter records the test driver's check of the port
        wait_for_open_port("127.0.0.1", 18453)
        succeed("systemctl is-active rbitcoin")
        # and a client of the port
        before = int(succeed(count))
        succeed("curl -s -o /dev/null http://127.0.0.1:18453/ || true")
        seen = int(succeed(count))
        assert seen == before + 1, f"the squatter recorded {seen - before} connections of curl"
        # mempool keeps following the chain, and polls rbitcoin every 2 s,
        # while the squatter records no more connections
        mine_and_follow()
        machine.sleep(10)
        assert_full_match(count, f"{seen}\n")
        # mempool doesn't depend on the cookie publisher, which exits now
        machine.wait_until_succeeds("test ! -e /run/rbitcoin-rpc/rpc.cookie")
        machine.fail(f"journalctl -u mempool --since=@{since} --grep '^Stopped mempool'")
        succeed("systemctl stop rbitcoin-mempool-squatter")

    # rbitcoin opens the socket only once it has caught up (after a restart,
    # when it has its address index). mempool doesn't wait for it in a start
    # job or its start script: it runs without the socket, and follows the
    # chain once it is there.
    sock = "/run/rbitcoin-rpc-socket/rpc.sock"
    since = succeed("date +%s").strip()
    succeed(f"mv {sock} {sock}.away", "timeout 30 systemctl restart mempool")
    machine.sleep(20)
    succeed("systemctl is-active mempool")
    machine.fail(f"journalctl -u mempool --since=@{since} --grep 'Scheduled restart job|Failed with result'")
    succeed(f"mv {sock}.away {sock}")
    mine_and_follow()

    # rbitcoin replaces the socket on every start (here also reopening the
    # TCP listener closed above), and mempool keeps following the chain
    # through the new one
    succeed("systemctl restart rbitcoin")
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
