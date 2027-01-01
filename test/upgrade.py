# Upgrade test, see upgrade.nix. It uses ./suite/helpers.py and ./upgrade-state.py.
# Create state on the old system, record it, upgrade, compare it and use it again.

btcpay_api = "http://127.0.0.1:23000/api/v1"
nbxplorer_status = ("curl -fsS -u $(cat /var/lib/nbxplorer/RegTest/.cookie)"
                    " http://127.0.0.1:24444/v1/cryptos/BTC/status")


## Shorthands

def bitcoin_wallet(cmd):
    return f"bitcoin-cli -rpcwallet=test {cmd}"

def pay_with_lnd(bolt11):
    succeed(f"lncli payinvoice --force {bolt11}")

def pay_with_clightning(bolt11):
    succeed(f"lightning-cli -N none xpay {bolt11}")

def lnd_invoice(amount):
    return succeed_json(f"lncli addinvoice --amt {amount}")["payment_request"]

def clightning_invoice(amount, label):
    return succeed_json(f"lightning-cli -J invoice {amount}sat {label} upgrade-test")["bolt11"]

def btcpay(path, body=None, method="POST", auth=None):
    auth = auth or f"-H 'Authorization: token {credentials['btcpay_api_key']}'"
    data = (f"-X {method} -H 'Content-Type: application/json' -d {shlex.quote(json.dumps(body))}"
            if body is not None else "")
    return succeed_json(f"curl -fsS {auth} {data} {btcpay_api}{path}")

def lnd_rest(path, macaroon):
    """Returns the HTTP status"""
    return succeed(f"curl -sS -o /dev/null -w '%{{http_code}}' --cacert /secrets/lnd-cert "
                   f"-H 'Grpc-Metadata-macaroon: {macaroon}' https://127.0.0.1:8080/v1/{path}")

def mine(blocks):
    succeed(bitcoin_wallet(f"-generate {blocks}"))
    wait_for_chain_sync()

def wait_for_chain_sync():
    height = succeed("bitcoin-cli getblockcount").strip()
    wait_until(f"lncli getinfo | jq -e '.synced_to_chain and .block_height == {height}'",
               timeout=120, debug_units=("lnd", "bitcoind"))
    wait_until(f"lightning-cli getinfo | jq -e '.blockheight == {height}'",
               timeout=120, debug_units=("clightning", "bitcoind"))
    wait_until(f"{nbxplorer_status} | jq -e '.isFullySynched and .syncHeight == {height}'",
               timeout=120, debug_units=("nbxplorer", "bitcoind"))
    wait_until(f"curl -fsS {btcpay_api}/health | jq -e .synchronized",
               timeout=120, debug_units=("btcpayserver", "nbxplorer"))

def wait_for_channel():
    """Wait until both nodes can use the channel and no payment is in flight"""
    wait_until("lncli listchannels | jq -e '.channels | any(.active and .pending_htlcs == [])'",
               timeout=180, debug_units=("lnd", "clightning"))
    wait_until("lightning-cli listpeerchannels | jq -e '.channels"
               " | any(.state == \"CHANNELD_NORMAL\" and .peer_connected and .htlcs == [])'",
               timeout=180, debug_units=("lnd", "clightning"))


# How the services and systemd mark errors in the logs. PostgreSQL adds its PID.
error_line = r"Failed with result|\[(ERR|CRT|err|error)\]|BROKEN|^(fail|crit):|^(\[\d+\] )?(ERROR|FATAL|PANIC): |\bError: |panic:"
# These use no other service, so their errors during a switch are always real
independent_services = {"postgresql.service"}
expected_errors = (
    # The VM is offline
    "Unable to retrieve initial bootstrap peers",
    # `check_credentials` uses the macaroon for an RPC that it doesn't allow
    r"\[/lnrpc.Lightning/WalletBalance\]: permission denied",
    # lnd logs both when a client like BTCPay Server closes its subscription, for example to restart
    r"\[ERR\] RPCS: error reading message: websocket: close 1006 \(abnormal closure\): unexpected EOF$",
    r"\[ERR\] RPCS: WS: error writing message to upstream http server: io: read/write on closed pipe$",
)

# Made on the old system and used on the new one
credentials = {}
open_invoices = {}


## Steps

def wait_for_units():
    for unit in ["multi-user.target", *units]:
        machine.wait_for_unit(unit, timeout=300)
    wait_for_open_port("127.0.0.1", 23000)

def assert_packages(system):
    """Check that the services run the packages of `system`, and not still older ones"""
    for unit, package in test_data["packages"][system].items():
        # The mapped files include the assemblies of .NET apps, whose executable is `dotnet`
        succeed(f"grep -qF {package}/ /proc/$(systemctl show -P MainPID {unit})/maps")

def active_services():
    """The invocation IDs of all services except systemd's own, some of which run only once"""
    lines = succeed("systemctl list-units --type=service --state=active --plain --no-legend").splitlines()
    names = [line.split()[0] for line in lines if not line.startswith("systemd-")]
    info = succeed(f"systemctl show -p Id -p InvocationID {shlex.join(names)}")
    # This skips services without an ID, which have ended in the meantime
    return dict(re.findall(r"^Id=(.+)\nInvocationID=(.+)$", info, re.MULTILINE))

def open_channel():
    for address in [succeed_json("lncli newaddress p2tr")["address"],
                    succeed_json("lightning-cli newaddr p2tr")["p2tr"]]:
        succeed(bitcoin_wallet(f"-named sendtoaddress address={address} amount=0.1 fee_rate=2"))
    mine(6)
    peer = succeed_json("lightning-cli getinfo")["id"]
    succeed(f"lncli connect {peer}@127.0.0.1:9736",
            f"lncli openchannel --node_key={peer} --local_amt=5000000 --push_amt=2000000 --sat_per_vbyte=2")
    mine(6)
    wait_for_channel()

def reconnect_nodes():
    """After a restart of only Core Lightning, lnd tries its onion address, but the VM is offline"""
    peer = succeed_json("lncli getinfo")["identity_pubkey"]
    # Retry, because this fails if lnd connects at the same time
    wait_until(f"lightning-cli connect {peer} 127.0.0.1 9735", debug_units=("clightning", "lnd"))

def create_credentials():
    credentials["macaroon"] = succeed("lncli bakemacaroon info:read").strip()
    credentials["rune"] = succeed_json(
        """lightning-cli createrune restrictions='[["method=getinfo"]]'""")["rune"]
    credentials["btcpay_api_key"] = btcpay(
        "/api-keys", {"label": "upgrade", "permissions": ["unrestricted"]},
        auth=f'-u "{btcpayserver_admin()}"',
    )["apiKey"]

def create_store():
    store = f"/stores/{btcpay('/stores', {'name': 'upgrade test'})['id']}"
    btcpay(f"{store}/payment-methods/BTC-CHAIN/wallet/generate", {"savePrivateKeys": True})
    btcpay(f"{store}/payment-methods/BTC-LN",
           {"enabled": True, "config": {"connectionString": "Internal Node"}}, method="PUT")

def btcpay_invoice(amount):
    """Returns the invoice's API path and its payment destinations"""
    store = btcpay("/stores")[0]["id"]
    invoice = btcpay(f"/stores/{store}/invoices", {
        "amount": str(amount), "currency": "SATS", "checkout": {"expirationMinutes": 1440},
    })
    path = f"/stores/{store}/invoices/{invoice['id']}"
    methods = btcpay(f"{path}/payment-methods")
    return path, {m["paymentMethodId"]: m["destination"] for m in methods}

def settle_btcpay_invoice(invoice, method):
    path, destinations = invoice
    if method == "BTC-LN":
        pay_with_clightning(destinations[method])
    else:
        amount = int(btcpay(path)["amount"]) / 1e8
        succeed(bitcoin_wallet(f"-named sendtoaddress address={destinations[method]} amount={amount:.8f} fee_rate=2"))
        mine(1)
    wait_until(f"curl -fsS -H 'Authorization: token {credentials['btcpay_api_key']}' {btcpay_api}{path}"
               " | jq -e '.status == \"Settled\"'",
               timeout=60, debug_units=("btcpayserver", "nbxplorer"))

def spend_from_btcpay():
    """This needs the private key of the store's wallet"""
    store = btcpay("/stores")[0]["id"]
    address = succeed(bitcoin_wallet("getnewaddress")).strip()
    tx = btcpay(f"/stores/{store}/payment-methods/BTC-CHAIN/wallet/transactions",
                {"destinations": [{"destination": address, "amount": "0.00001"}], "feeRate": 2})
    mine(1)
    assert succeed_json(bitcoin_wallet(f"gettransaction {tx['transactionHash']}"))["confirmations"] == 1

def use_node(label):
    """New payments in both directions, new BTCPay invoices and a BTCPay withdrawal"""
    pay_with_clightning(lnd_invoice(1000))
    pay_with_lnd(clightning_invoice(2000, label))
    for method in ["BTC-LN", "BTC-CHAIN"]:
        settle_btcpay_invoice(btcpay_invoice(3000), method)
    spend_from_btcpay()

def create_state():
    succeed("bitcoin-cli -named createwallet wallet_name=test load_on_startup=true")
    mine(test_data["num_blocks"])
    open_channel()
    create_credentials()
    create_store()
    use_node("before-upgrade")
    open_invoices.update({
        "lnd": lnd_invoice(1500),
        "clightning": clightning_invoice(2500, "open"),
        "BTC-LN": btcpay_invoice(3500),
        "BTC-CHAIN": btcpay_invoice(4500),
    })
    wait_for_channel()

def assert_payments_succeeded():
    payments = succeed_json("lncli listpayments")["payments"]
    assert [p["status"] for p in payments] == ["SUCCEEDED"], payments
    # The invoices of lnd and of BTCPay
    pays = succeed_json("lightning-cli listpays")["pays"]
    assert [p["status"] for p in pays] == ["complete"] * 2, pays

def read_state():
    return {name: state() for name, state in services.items()}

def upgrade():
    if test_data["method"] == "switch":
        succeed(f"{test_data['new_system']}/bin/switch-to-configuration switch >&2")
    else:
        # Boot the new system from the disk of the old one. A VM made by `create_machine`
        # would keep the driver from exiting.
        machine.shutdown()
        machine.start_command = type(machine.start_command)(test_data["new_vm"])
        machine.start()
    assert succeed("readlink -f /run/current-system").strip() == test_data["new_system"]

def assert_same_state(old, new):
    changes = [f"{name}, {key}: {value} -> {new[name].get(key)}"
               for name, state in old.items() for key, value in state.items()
               if new[name].get(key) != value]
    assert not changes, "The upgrade changed:\n" + "\n".join(changes)

def check_credentials():
    assert lnd_rest("getinfo", credentials["macaroon"]) == "200"
    assert lnd_rest("balance/blockchain", credentials["macaroon"]) != "200"
    checkrune = f"lightning-cli checkrune rune={credentials['rune']}"
    assert succeed_json(f"{checkrune} method=getinfo")["valid"]
    machine.fail(f"{checkrune} method=pay")
    # The old password. The state checks use the old API key.
    btcpay("/users/me", auth=f'-u "{btcpayserver_admin()}"')

def check_open_invoices():
    pay_with_clightning(open_invoices["lnd"])
    pay_with_lnd(open_invoices["clightning"])
    for method in ["BTC-LN", "BTC-CHAIN"]:
        settle_btcpay_invoice(open_invoices[method], method)

def check_onion_targets():
    for _, target in itertools.chain(*onion_services().values()):
        host, _, port = target.rpartition(":")
        address = ["-U", port] if host == "unix" else [host.strip("[]"), port]
        succeed(f"runuser -u tor -- nc -z -w5 {shlex.join(address)}")

def unexpected_errors(log):
    log = re.sub(r"\x1b\[[\d;]*m", "", log)  # .NET colours its log levels
    return [line for line in log.splitlines()
            if re.search(error_line, line) and not re.search("|".join(expected_errors), line)]

def assert_no_stopped_services(old_services):
    for service in old_services.keys() - active_services().keys():
        info = succeed(f"systemctl show -p LoadState -p ConditionResult {shlex.quote(service)}")
        # The new system doesn't have the service, or it isn't needed, like after the first boot
        assert "LoadState=not-found" in info or "ConditionResult=no" in info, f"{service} has stopped"

def journal_cursor():
    return succeed("journalctl -n 0 --show-cursor").split("-- cursor: ")[1].strip()

def logged_services(cursor):
    """All services except systemd's own that have logged since `cursor`, also if they have ended"""
    units = succeed(f"journalctl -o json --after-cursor='{cursor}' | jq -r '.UNIT // ._SYSTEMD_UNIT // empty' | sort -u")
    return {unit for unit in units.splitlines() if unit.endswith(".service") and not unit.startswith("systemd-")}

def service_log(service, cursor, skip_invocation=None):
    return succeed(
        f"journalctl -a -o json --after-cursor='{cursor}' -u {shlex.quote(service)}"
        # systemd's own messages about the service have an `INVOCATION_ID`
        f" | jq -r 'select((.INVOCATION_ID // ._SYSTEMD_INVOCATION_ID) != \"{skip_invocation}\") | .MESSAGE"
        # Messages with colours are byte arrays
        " | if type == \"array\" then implode else . end'"
    )

def check_services(before, after):
    """The arguments are the services and the journal cursor before and after the upgrade"""
    failed = succeed("systemctl list-units --failed --plain --no-legend")
    assert failed == "", failed
    (old, start), (new, end) = before, after
    active = active_services()
    for service in active:
        restarts = succeed(f"systemctl show -P NRestarts {shlex.quote(service)}").strip()
        assert restarts == "0", f"{service} restarted {restarts} times"
    for service in active.keys() | logged_services(start):
        if old.get(service, "") != new.get(service):
            log = service_log(service, start, skip_invocation=old.get(service))
        else:
            # A switch keeps unchanged services running. Their errors during the switch
            # only show that a service they use restarted.
            log = service_log(service, start if service in independent_services else end)
        errors = unexpected_errors(log)
        assert not errors, f"{service}: unexpected errors:\n" + "\n".join(errors)


def test_upgrade():
    with subtest("create state on the last release"):
        machine.start()
        wait_for_units()
        create_state()
        assert_packages("old")
        assert_payments_succeeded()
        old_state = read_state()
        before = active_services(), journal_cursor()

    with subtest("upgrade"):
        upgrade()
        wait_for_units()
        wait_for_lnd_server()
        wait_for_chain_sync()
        assert_packages("new")
        after = active_services(), journal_cursor()

    with subtest("the state is unchanged"):
        assert_same_state(old_state, read_state())

    with subtest("old credentials and open invoices still work"):
        reconnect_nodes()
        wait_for_channel()
        check_credentials()
        check_open_invoices()

    with subtest("the upgraded node works"):
        use_node("after-upgrade")
        assert_no_stopped_services(before[0])
        check_services(before, after)
        # Last, because lnd logs an error when a client disconnects at once
        check_onion_targets()
