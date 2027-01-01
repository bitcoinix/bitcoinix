# The peer keeps the chain, the other side of each channel and the test miner.
import json
import re
import shlex
from datetime import timedelta
from decimal import Decimal

btc = "bitcoin-cli -rpcwallet=savings"
miner = "bitcoin-cli -rpcwallet=miner"
cln = "lightning-cli -J"
mint = "http://127.0.0.1:8085"
customer = f"{wallet_cli} --work-dir /tmp/customer --unit sat --non-interactive"
secrets = "/etc/nix-bitcoin-secrets"
api = "http://127.0.0.1:23000/api/v1"


def run(vm, *commands, timeout=150):
    return vm.succeed(*commands, timeout=timedelta(seconds=timeout))


def read_json(vm, cmd):
    return json.loads(run(vm, cmd), parse_float=Decimal)


def wait(vm, cmd, timeout=180):
    try:
        return vm.wait_until_succeeds(cmd, timeout=timedelta(seconds=timeout))
    except Exception as e:
        raise AssertionError(f"{vm.name} did not satisfy {cmd!r} within {timeout}s") from e


def sync_chain(node):
    height = int(run(peer, "bitcoin-cli getblockcount"))
    for vm in (node, peer):
        wait(vm, f"lncli getinfo | jq -e '.synced_to_chain and .block_height == {height}'")
        wait(vm, "lncli state | grep SERVER_ACTIVE")
    wait(node, f"{cln} getinfo | jq -e '.blockheight == {height}'")


def mine(node, blocks):
    run(peer, f"{miner} -generate {blocks} >/dev/null")
    sync_chain(node)


def fund_wallets():
    addresses = [
        (run(old, f"{btc} getnewaddress").strip(), "0.025"),
        (read_json(old, "lncli newaddress p2wkh")["address"], "0.1"),
        (read_json(old, f"{cln} newaddr bech32")["bech32"], "0.1"),
    ]
    for address, amount in addresses:
        run(peer, f"{miner} -named sendtoaddress address={address} amount={amount} fee_rate=2")
    mine(old, 6)
    wait(old, "lncli walletbalance | jq -e '.confirmed_balance == \"10000000\"'")
    wait(old, f"{cln} listfunds | jq -e '.outputs[0].amount_msat == 10000000000'")


def open_channels(peer_id):
    run(old, f"lncli connect {peer_id}@{peer_ip}:9735",
        f"lncli openchannel --node_key={peer_id} --local_amt=3000000 --push_amt=500000 --sat_per_vbyte=2",
        f"{cln} connect {peer_id} {peer_ip} 9735",
        f"{cln} -k fundchannel id={peer_id} amount=4000000 push_msat=500000000 feerate=2000perkw")
    wait(peer, "bitcoin-cli getrawmempool | jq -e 'length == 2'")
    mine(old, 6)
    wait(old, "lncli listchannels | jq -e '.channels[0].active'")
    wait(old, f"{cln} listpeerchannels | jq -e '.channels[0].state == \"CHANNELD_NORMAL\"'")
    wait(peer, "lncli listchannels | jq -e '.channels | length == 2 and all(.active)'")


def claim_voucher():
    wait(old, "curl -fsS http://127.0.0.1:8081/health")
    voucher, = read_json(old, "unbeholden-lnurl-vouchers")
    assert voucher["ID"] == "coffee" and voucher["Amount"] == 1_000_000, voucher
    url = voucher["URL"].replace("https://example.org/", "http://127.0.0.1:8081/")
    challenge = read_json(old, f"curl -fsS {url}")
    invoice = read_json(peer, "lncli addinvoice --amt 1000")
    result = read_json(old, f"curl -fsS '{url}/claim?k1={challenge['k1']}&pr={invoice['payment_request']}'")
    assert result["status"] == "OK", result
    paid = read_json(peer, f"lncli lookupinvoice {invoice['r_hash']}")
    assert paid["state"] == "SETTLED" and int(paid["amt_paid_sat"]) == 1000, paid
    return url


def mint_ecash():
    # The customer pays the quote from the independent Lightning node.
    log = "/tmp/customer.log"
    run(old, "systemd-run --unit=customer -p RuntimeMaxSec=360 -p StandardOutput=file:" + log +
        f" {customer} mint --wait-duration 240 {mint} 100000")
    request = wait(old, f"grep -m1 '^Please pay: lnbcrt' {log}").split()[-1]
    run(peer, f"lncli payinvoice --force {request}")
    wait(old, f"grep 'Minted 100000 sat' {log}")
    # Only this bearer token survives, in the hands of the customer.
    output = run(old, f"{customer} send --mint-url {mint} --amount 50000")
    token = re.search(r"^cashuB\S+", output, re.MULTILINE)
    assert token, output
    return token.group()


def orchard(vm, initialize=False):
    args = 'name: "admin", password: "test-password-long"'
    if initialize:
        key = run(vm, f"cat {secrets}/orchard-setup-key").strip()
        args = "key: " + json.dumps(key) + ", " + args
    action = "initialize" if initialize else "authentication"
    query = f"mutation {{ auth_{action}({action}: {{{args}}}) {{ access_token }} }}"
    url = "http://127.0.0.1:3321"
    wait(vm, f"curl -fsS {url}/config.json")
    data = read_json(vm, f"curl -fsS --json {shlex.quote(json.dumps({'query': query}))} {url}/api")
    assert data["data"][f"auth_{action}"]["access_token"], data


def create_store():
    wait(old, f"curl -fsS {api}/health")
    user = f'admin@localhost:$(cat {secrets}/btcpayserver-admin-password)'
    key = read_json(old, f'curl -fsS -u "{user}" --json '
                    """'{"label":"restore","permissions":["unrestricted"]}' """ + api + "/api-keys")["apiKey"]
    store = read_json(old, f"curl -fsS -H 'Authorization: token {key}' --json "
                      """'{"name":"Restore test"}' """ + api + "/stores")
    return key, store["id"]


def documented(heading, page=restore_doc, block=0):
    """Run the Bash examples with regtest directories and a pre-deposit height."""
    with open(page) as f:
        section = f.read().split(heading + "\n", 1)[1].split("\n## ", 1)[0]
    scripts = re.findall(r"^ *```(?:bash|shell)\n(.*?)^ *```", section, re.M | re.S)
    script = scripts[block].replace("/bitcoin/mainnet/", "/bitcoin/regtest/")
    script = script.replace("/clightning/bitcoin", "/clightning/regtest")
    script = script.replace("height=850000", "height=100")
    return run(new, "bash -eo pipefail -c " + shlex.quote(script), timeout=360)


def restore_mint():
    recovery = "### Restore a snapshot"
    # Interruptions can leave nonempty, incomplete staging directories.
    run(new, "install -d -m 700 /root/{cdk,orchard}-restore/snapshot",
        "touch /root/{cdk,orchard}-restore/snapshot/partial")
    documented(recovery, mint_doc, 1)
    snapshot = "/root/cdk-restore/snapshot"
    manifest = read_json(new, f"cat {snapshot}/manifest.json")
    assert manifest == dict(format=1, dataDir="/var/lib/cdk-mintd",
                            seedFile=f"{secrets}/cdk-mintd-seed", mnemonicFile=None), manifest
    documented(recovery, mint_doc, 2)
    run(new, f"install -o cdk-mintd -g cdk-mintd -m 440 {snapshot}/seed {secrets}/cdk-mintd-seed")
    documented(recovery, mint_doc, 3)
    run(new, "rm -f /run/systemd/system.control/cdk-mintd.service",
        "systemctl daemon-reload", "systemctl start cdk-mintd")
    wait(new, f"curl -fsS {mint}/v1/info")
    documented("## Orchard", backup_doc)
    run(new, "test ! -e /root/cdk-restore/snapshot/partial && test ! -e /root/orchard-restore/snapshot/partial")
    output = documented("## Orchard", backup_doc, 1)
    orchard(new)
    old_dir, = re.findall(r"/root/orchard-old\.[A-Za-z0-9]+", output)
    return old_dir


def restore_channels(balances, cln_channel, cln_id):
    lnd_point, lnd_amount = balances["lnd"]
    cln_point, cln_amount = balances["cln"]
    scb = "/var/lib/lnd-restore/channel.backup"
    assert read_json(new, f"lncli verifychanbackup --multi_file {scb}")["chan_points"] == [lnd_point]
    assert read_json(new, f"{cln} getemergencyrecoverdata")["backed_up_channel_ids"] == [cln_channel]
    restored = json.loads(documented("## Channel payouts"))
    assert restored["num_restored"] == 1, restored
    # The reconnect can last only milliseconds. Record its start on the peer.
    cursor = read_json(peer, "journalctl -u lnd -n1 -o json")["__CURSOR"]
    result = json.loads(documented("## Channel payouts", block=1))
    assert result["stubs"] == [cln_channel], result
    wait(peer, f"journalctl -u lnd --after-cursor={shlex.quote(cursor)} -o cat | "
         f"grep -F 'Finalizing connection to {cln_id}@'")

    # lnd reacts to the restored peer automatically. With CLN the peer may
    # need its operator to close the channel after the reestablish error.
    wait(peer, "lncli pendingchannels | jq -e '.waiting_close_channels | "
         f"any(.channel.channel_point == \"{lnd_point}\")'")
    txid, index = cln_point.split(":")
    if any(c["channel_point"] == cln_point for c in read_json(peer, "lncli listchannels")["channels"]):
        # A concurrent automatic close is fine only if the commitment appears below.
        status, output = peer.execute(f"lncli closechannel --force --funding_txid={txid} --output_index={index}",
                                      timeout=timedelta(seconds=150))
        if status:
            print(f"Checking for a concurrent peer close after lncli returned {status}: {output}")
    pending = wait(peer, "lncli pendingchannels | jq -e '.waiting_close_channels | "
                   "select(length == 2 and all(.closing_txid != \"\"))'")
    closes = {c["channel"]["channel_point"]: c["closing_txid"] for c in json.loads(pending)}

    # Identify the output for our side on each peer commitment before mining it.
    def payout(point, amount):
        wait(peer, f"bitcoin-cli getmempoolentry {closes[point]}")
        tx = read_json(peer, f"bitcoin-cli getrawtransaction {closes[point]} true")
        assert [f"{i['txid']}:{i['vout']}" for i in tx["vin"]] == [point], tx
        outputs = [o["n"] for o in tx["vout"] if o["value"] * 100_000_000 == amount]
        assert len(outputs) == 1, (point, amount, tx)
        return outputs[0]

    vout = payout(lnd_point, lnd_amount)
    cln_vout = payout(cln_point, cln_amount)
    mine(new, 3)
    wait(new, f"{cln} listfunds | jq -e '.outputs | any(.txid == \"{closes[cln_point]}\" "
         f"and .output == {cln_vout} and .amount_msat == {cln_amount * 1000} and .status == \"confirmed\")'")
    # lnd schedules the sweep after three confirmations. Its sweeper runs
    # on the next block, which we must supply on this isolated chain.
    wait(new, "lncli wallet pendingsweeps | jq -e '.pending_sweeps | "
         f"any(.outpoint == \"{closes[lnd_point]}:{vout}\" and .amount_sat == {lnd_amount})'")
    mine(new, 1)
    outpoint = json.dumps([dict(txid=closes[lnd_point], vout=vout)])
    sweep = wait(peer, f"bitcoin-cli gettxspendingprevout '{outpoint}' | jq -er '.[0].spendingtxid'").strip()
    entry = read_json(peer, f"bitcoin-cli getmempoolentry {sweep}")
    fee = entry["fees"]["base"] * 100_000_000
    mine(new, 6)
    utxos = read_json(new, "lncli listunspent")["utxos"]
    recovered = sum(int(u["amount_sat"]) for u in utxos if u["outpoint"].startswith(sweep + ":"))
    # The sweep may include our 330 sat anchor.
    assert recovered + fee in (lnd_amount, lnd_amount + 330), (lnd_amount, fee, recovered, utxos)
    print(f"Confirmed channel payouts in sat: CLN {cln_amount}, lnd {recovered} after {fee:.0f} sweep fee")


def spend_wallets():
    # Each Lightning withdrawal exceeds both its change and its channel
    # payout alone. Both have to be spendable.
    payments = {}
    for cmd, sats in [(f"{btc} -named sendtoaddress address={{}} amount=0.01 fee_rate=2", 1000000),
                      ("lncli sendcoins --addr={} --amt=8000000 --sat_per_vbyte=2", 8000000),
                      (f"{cln} withdraw {{}} 7000000sat 2000perkw", 7000000)]:
        address = run(peer, f"{miner} getnewaddress").strip()
        run(new, cmd.format(address))
        payments[address] = sats
    for address, sats in payments.items():
        wait(peer, f"{miner} getreceivedbyaddress {address} 0 | grep -Fx {sats / 1e8:.8f}")
    mine(new, 1)
    for address, sats in payments.items():
        received = read_json(peer, f"{miner} getreceivedbyaddress {address} 1")
        assert received * 100_000_000 == sats, (address, received, sats)


def redeem(peer_id, token):
    # The restored channels are closed. Supply fresh outgoing liquidity.
    if not read_json(new, "lncli listpeers")["peers"]:
        run(new, f"lncli connect {peer_id}@{peer_ip}:9735")
    funding = read_json(new, f"lncli openchannel --node_key={peer_id} --local_amt=1000000 --sat_per_vbyte=2")
    wait(peer, f"bitcoin-cli getmempoolentry {funding['funding_txid']}")
    mine(new, 6)
    wait(new, "lncli listchannels | jq -e '.channels | any(.active)'")
    run(new, f"{customer} receive --allow-untrusted {token}")
    assert "Total balance across all wallets: 50000 sat" in run(new, f"{customer} balance")
    invoice = read_json(peer, "lncli addinvoice --amt 20000")
    result = run(new, f"{customer} melt --method bolt11 --mint-url {mint} "
                 f"--invoice {invoice['payment_request']}")
    paid = read_json(peer, f"lncli lookupinvoice {invoice['r_hash']}")
    assert paid["state"] == "SETTLED" and int(paid["amt_paid_sat"]) == 20000, (result, paid)
    print("The peer received 20000 sat from redemption of the pre-backup token")


def wallet_state(vm):
    descriptors = read_json(vm, f"{btc} listdescriptors")["descriptors"]
    outputs = read_json(vm, f"{cln} listfunds")["outputs"]
    return {
        "btc_keys": sorted(d["desc"] for d in descriptors),
        "btc_balance": read_json(vm, f"{btc} getbalance"),
        "lnd_id": read_json(vm, "lncli getinfo")["identity_pubkey"],
        "lnd_sats": int(read_json(vm, "lncli walletbalance")["confirmed_balance"]),
        "cln_id": read_json(vm, f"{cln} getinfo")["id"],
        "cln_msats": {f"{o['txid']}:{o['output']}": o["amount_msat"]
                      for o in outputs if o["status"] == "confirmed"},
    }


def fingerprints(vm, paths):
    lines = run(vm, f"sha256sum {paths}").splitlines()
    assert lines, paths
    return {path: digest for digest, path in (line.split() for line in lines)}


def check_secrets(expected, paths):
    actual = fingerprints(new, paths)
    changed = [p for p in expected.keys() | actual.keys() if expected.get(p) != actual.get(p)]
    assert not changed, f"Missing or regenerated secrets: {changed}"


def test_restore():
    with subtest("Fund three wallets and two channels on an isolated chain"):
        old.start()
        peer.start()
        for vm in (peer, old):
            vm.wait_for_unit("bitcoind", timeout=timedelta(seconds=240))
        run(peer, "bitcoin-cli createwallet miner", f"{miner} -generate 110 >/dev/null")
        run(old, f"bitcoin-cli addnode {peer_ip}:18444 onetry", "bitcoin-cli createwallet savings")
        sync_chain(old)
        peer_id = read_json(peer, "lncli getinfo")["identity_pubkey"]
        fund_wallets()
        open_channels(peer_id)
        # Make the deposits older than CLN's default scan depth.
        mine(old, 35)
        before = wallet_state(old)
        assert before["btc_keys"] and before["btc_balance"] == Decimal("0.025"), before
        assert 6_900_000 < before["lnd_sats"] < 7_000_000, before
        assert 5_900_000_000 < sum(before["cln_msats"].values()) < 6_000_000_000, before
        cln_channel = read_json(old, f"{cln} listpeerchannels")["channels"][0]["channel_id"]

    with subtest("Back up real ecash, an Orchard account and a BTCPay store"):
        key, store_id = create_store()
        orchard(old, initialize=True)
        voucher_url = claim_voucher()
        token = mint_ecash()
        keys = read_json(old, f"curl -fsS {mint}/v1/keys")["keysets"]
        assert keys
        generated = fingerprints(old, f"{secrets}/*")
        onion = "/var/lib/tor/onion/bitcoind"
        wait(old, f"test -s {onion}/hostname")
        identity_files = ("/var/lib/lnd/lnd-seed-mnemonic /var/lib/clightning/regtest/hsm_secret "
                          f"/var/lib/orchard/crypto.key {onion}/hs_ed25519_secret_key {onion}/hostname")
        identities = fingerprints(old, identity_files)
        run(old, "systemctl start duplicity", timeout=360)

    with subtest("Settle another payment on each channel, then lose the original disk"):
        for cmd in ("lncli payinvoice --force", f"{cln} -N none pay"):
            invoice = read_json(peer, "lncli addinvoice --amt 10000")
            run(old, f"{cmd} {invoice['payment_request']}")
        wait(peer, "lncli listchannels | jq -e '.channels | length == 2 and all(.pending_htlcs == [])'")
        balances = {}
        for c in read_json(peer, "lncli listchannels")["channels"]:
            name = {before["lnd_id"]: "lnd", before["cln_id"]: "cln"}[c["remote_pubkey"]]
            # Two 330 sat anchors each. lnd received 100000 for the mint and paid 1000 for coffee.
            amount = int(c["remote_balance"])
            assert amount + int(c["commit_fee"]) + 660 == {"lnd": 2589000, "cln": 3490000}[name], c
            balances[name] = c["channel_point"], amount
        run(old, "umask 077; cp -r /var/lib/localBackups /tmp/shared",
            f"cp {secrets}/backup-encryption-password /tmp/shared")
        # Like old.crash(), with a deadline for QEMU to exit.
        old.send_monitor_command("quit")
        old.wait_for_shutdown(timeout=timedelta(seconds=180))

    with subtest("Recover secrets before the first bitcoinix deployment"):
        new.start()
        new.wait_for_unit("multi-user.target", timeout=timedelta(seconds=240))
        run(new, "test ! -e /var/lib/lnd && test ! -e /var/lib/clightning",
            "cp -r /tmp/shared/localBackups /var/lib",
            "install -m 400 /tmp/shared/backup-encryption-password /root")
        systems = run(new, "readlink -f /run/current-system/specialisation").strip()
        documented("## Restore secrets and sync bitcoind")
        src = "/root/restore/backup/var/lib"
        run(new, f"test ! -e {src}/lnd/graph",
            f"test ! -e {src}/clightning/regtest/lightningd.sqlite3",
            f"{systems}/chain/bin/switch-to-configuration test >&2", timeout=360)
        tor_client = "systemctl is-active --quiet tor.service && test -S /run/tor-socks/socks"
        wait(new, tor_client)
        run(new, f"test ! -e {onion}")
        documented("## Restore secrets and sync bitcoind", block=1)
        run(new, f"test $(stat -c %U:%G:%a {onion}) = tor:tor:700",
            f"test $(stat -c %U:%G:%a {onion}/hs_ed25519_secret_key) = tor:tor:600")
        tip = run(peer, "bitcoin-cli getbestblockhash").strip()
        synced = ("bitcoin-cli getblockchaininfo | jq -e '.blocks == .headers and "
                  f".bestblockhash == \"{tip}\" and (.initialblockdownload or .pruned | not)'")
        run(new, f"bitcoin-cli addnode {peer_ip}:18444 onetry",
            "for unit in lnd clightning cdk-mintd duplicity unbeholden-lnurl; do "
            "test $(systemctl show -P LoadState $unit) = not-found || exit 1; done")
        wait(new, synced)
        check_secrets(generated, f"{secrets}/*")

    with subtest("Hold starts and install the mint guard before enabling other services"):
        documented("## Hold services")
        documented("## Hold services")
        documented("## Hold services", block=1)
        run(new, "test -f /var/lib/nixos/cdk-mintd/initialized",
            f"{systems}/full/bin/switch-to-configuration test >&2", timeout=360)
        run(new, "for unit in duplicity duplicity.timer cdk-mintd-backup cdk-mintd orchard orchard-backup "
            "lnd clightning nbxplorer btcpayserver btcpayserver-admin unbeholden-lnurl barkd barkd-backup "
            "rtl; do test $(systemctl show -P LoadState $unit) = masked || exit 1; done",
            tor_client,
            "test ! -e /var/lib/lnd/graph && test ! -e /var/lib/lnd/chain/bitcoin/regtest/wallet.db",
            "test ! -e /var/lib/clightning/regtest/lightningd.sqlite3",
            f"bitcoin-cli addnode {peer_ip}:18444 onetry")
        check_secrets(generated, f"{secrets}/*")
        wait(new, synced)

    with subtest("Recover the wallets without a channel database"):
        documented("## Bitcoin wallets")
        documented("## Bitcoin wallets")
        documented("## Restore an lnd wallet", lnd_doc)
        wait(new, "lncli getrecoveryinfo | jq -e .recovery_finished", 360)
        wait(new, "lncli getinfo | jq -e .synced_to_chain")
        wait(new, "lncli state | grep SERVER_ACTIVE")
        assert int(read_json(new, "lncli walletbalance")["confirmed_balance"]) == before["lnd_sats"]
        documented("## Restore an lnd wallet", lnd_doc, 1)
        documented("## Restore a Core Lightning wallet", cln_doc)
        sync_chain(new)
        run(new, "grep -Fx rescan=-100 /var/lib/clightning/config")
        documented("## Restore a Core Lightning wallet", cln_doc, 1)
        sync_chain(new)
        run(new, "! grep -q '^rescan=' /var/lib/clightning/config")
        after = wallet_state(new)
        assert after == before, (before, after)
        print(f"Restored {before['btc_balance']} BTC, {before['lnd_sats']} lnd sat "
              f"and {sum(before['cln_msats'].values()) // 1000} CLN sat with the same keys")

    with subtest("Recover the latest settled balances from both peer commitments"):
        run(new, tor_client)
        restore_channels(balances, cln_channel, before["cln_id"])
        spend_wallets()

    with subtest("Check BTCPay, Orchard and redemption by the original customer"):
        documented("## Restore BTCPay Server", btcpay_doc)
        wait(new, f"curl -fsS {api}/health")
        stores = read_json(new, f"curl -fsS -H 'Authorization: token {key}' {api}/stores")
        assert [(s["id"], s["name"]) for s in stores] == [(store_id, "Restore test")], stores
        documented("## Restore BTCPay Server", btcpay_doc, 1)
        databases = run(new, "runuser -u postgres -- psql -XAt -d postgres -c 'SELECT datname FROM pg_database'")
        assert {"btcpaydb_empty", "nbxplorer_empty"}.isdisjoint(databases.splitlines()), databases
        documented("## Restore Unbeholden LNURL", lnurl_doc)
        assert not read_json(new, "unbeholden-lnurl-vouchers")
        documented("## Restore Unbeholden LNURL", lnurl_doc, 1)
        wait(new, "curl -fsS http://127.0.0.1:8081/health")
        response = read_json(new, f"curl -fsS {voucher_url}")
        assert response["status"] == "ERROR" and "already been claimed" in response["reason"], response
        print("Unbeholden LNURL still marks the original coffee voucher as claimed")
        orchard_old = restore_mint()
        check_secrets(generated, f"{secrets}/*")
        check_secrets(identities, identity_files)
        print(f"All {len(generated)} generated secrets and {len(identities)} identity files match")
        assert read_json(new, f"curl -fsS {mint}/v1/keys")["keysets"] == keys
        redeem(peer_id, token)

    with subtest("Resume backups only after verification"):
        run(new, "test $(systemctl show -P LoadState duplicity.timer) = masked",
            "test $(systemctl show -P LoadState duplicity.service) = masked")
        manifests = "cd /var/lib/localBackups{} && sha256sum duplicity-full.*.manifest*"
        original = run(new, manifests.format(""))
        assert original
        # A reboot followed by reapplying the masks holds this unit again.
        run(new, "ln -sfn /dev/null /run/systemd/system.control/orchard-backup.service",
            "systemctl daemon-reload")
        documented("## Finish")
        assert run(new, manifests.format(".original")) == original
        assert run(new, manifests.format("")) != original
        print("Fresh full backup created and the original manifest is unchanged")
        run(new, "test $(systemctl show -P Result duplicity) = success",
            "test $(systemctl show -P LoadState duplicity.timer) = masked")
        documented("## Finish", block=1)
        new.wait_for_unit("duplicity.timer", timeout=timedelta(seconds=180))
        run(new, tor_client)
        assert not run(new, "find /run/systemd/system.control -maxdepth 1 -lname /dev/null -print").strip()
        documented("## Finish", block=2)
        run(new, f"rmdir {orchard_old}",
            "for path in /root/{restore,cdk-restore,orchard-restore,backup-encryption-password} "
            "/var/lib/lnd-restore; do test ! -e $path || exit 1; done")
