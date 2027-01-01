# The state that the upgrade test compares, see upgrade.py.
# New keys, like a new secret, are allowed.

def file_hashes(dir):
    lines = succeed(f"cd {dir} && find . -type f -exec sha256sum {{}} +").splitlines()
    assert lines, dir
    return {path: hash for hash, path in (line.split(maxsplit=1) for line in lines)}

def secrets_state():
    return file_hashes("/secrets")

def onion_services():
    """Returns the ports and targets of each address that the running Tor serves"""
    torrc = succeed("grep -aoE '/nix/store/[^[:cntrl:]]+-torrc' /proc/$(systemctl show -P MainPID tor)/cmdline")
    ports: dict[str, list[list[str]]] = {}
    address = ""
    for line in succeed(f"cat {torrc}").splitlines():
        key, _, value = line.partition(" ")
        if key == "HiddenServiceDir":
            address = succeed(f"cat {value}/hostname").strip()
            ports[address] = []
        elif key == "HiddenServicePort":
            ports[address].append(value.split())
    assert ports
    return ports

def onion_state():
    # An upgrade may change the targets, see `check_onion_targets`
    ports = {address: [port for port, _ in ports] for address, ports in onion_services().items()}
    return {**ports, **file_hashes("/var/lib/tor/onion")}

def bitcoind_state():
    # A hash, because the test prints changes and these descriptors have private keys
    descriptors = json.dumps(succeed_json(bitcoin_wallet("listdescriptors true"))["descriptors"], sort_keys=True)
    return {
        "balances": succeed_json(bitcoin_wallet("getbalances"))["mine"],
        "descriptors": hashlib.sha256(descriptors.encode()).hexdigest(),
        "best block": succeed("bitcoin-cli getbestblockhash"),
    }

def lnd_state():
    info = succeed_json("lncli getinfo")
    channels = succeed_json("lncli listchannels")["channels"]
    invoices = succeed_json("lncli listinvoices")["invoices"]
    seed = "/var/lib/lnd/lnd-seed-mnemonic"
    # The file can be rewritten, but it must always cover all channels
    backup = succeed_json("lncli verifychanbackup --multi_file /var/lib/lnd/chain/bitcoin/regtest/channel.backup")
    assert sorted(backup["chan_points"]) == sorted(c["channel_point"] for c in channels) != [], backup
    return {
        # lnd runs without this file, but the user needs it to restore the wallet
        "seed": succeed(f"test -s {seed} && sha256sum {seed}"),
        "node": [info["identity_pubkey"], info["uris"]],
        "wallet": succeed_json("lncli walletbalance")["confirmed_balance"],
        # lnd pays the commitment fee, which it may adjust at any time
        "channels": [[c["channel_point"], int(c["local_balance"]) + int(c["commit_fee"]), c["remote_balance"]]
                     for c in channels],
        "invoices": [[i["payment_request"], i["state"]] for i in invoices],
        "payments": [[p["payment_hash"], p["status"], p["value_msat"], p["fee_msat"], p["payment_preimage"]]
                     for p in succeed_json("lncli listpayments")["payments"]],
    }

def clightning_state():
    info = succeed_json("lightning-cli getinfo")
    funds = succeed_json("lightning-cli listfunds")
    invoices = succeed_json("lightning-cli listinvoices")["invoices"]
    # This reads and decrypts the file `emergency.recover`
    backup = succeed_json("lightning-cli getemergencyrecoverdata | jq .backed_up_channel_ids")
    channels = succeed_json("lightning-cli listpeerchannels")["channels"]
    assert sorted(backup) == sorted(c["channel_id"] for c in channels) != [], backup
    return {
        "node": [info["id"], info["address"]],
        "wallet": [[o["txid"], o["output"], o["amount_msat"], o["status"]] for o in funds["outputs"]],
        "channels": [[c["funding_txid"], c["our_amount_msat"], c["amount_msat"]] for c in funds["channels"]],
        "invoices": [[i["bolt11"], i["status"]] for i in invoices],
        # The fee is the difference of the amounts
        "payments": [[p["payment_hash"], p["status"], p["amount_msat"], p["amount_sent_msat"], p["preimage"]]
                     for p in succeed_json("lightning-cli listpays")["pays"]],
    }

def btcpayserver_state():
    store = btcpay("/stores")[0]
    return {
        "store": [store["id"], store["name"]],
        "wallet": btcpay(f"/stores/{store['id']}/payment-methods/BTC-CHAIN/wallet")["confirmedBalance"],
        "invoices": [[i["id"], i["amount"], i["status"]] for i in btcpay(f"/stores/{store['id']}/invoices")],
    }


# To cover another service, enable it in upgrade.nix, add its state here and give it
# something to keep in `create_state` and to do in `use_node`.
services = {
    "setup-secrets": secrets_state,
    "tor": onion_state,
    "bitcoind": bitcoind_state,
    "lnd": lnd_state,
    "clightning": clightning_state,
    "btcpayserver": btcpayserver_state,
}
units = [*services, "nbxplorer", "postgresql"]
