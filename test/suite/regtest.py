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
