# Impure: Stops electrs
# Stop electrs from spamming the test log with 'waiting for 0 blocks to download' messages
@test("stop-electrs")
def test_stop_electrs():
    succeed("systemctl stop electrs")


# Impure: stops, starts and restarts bitcoind and its dependents
@test("restart-bitcoind")
def test_restart_bitcoind():
    # lnd, electrs and clightning `require` bitcoind and are `wantedBy` it.
    # A deploy that changes the bitcoind unit stops bitcoind and starts it
    # again. The stop propagates to the dependents. The start must bring them
    # back. An explicit stop must keep everything down.
    # unbeholden-lnurl `requires` its backend, which starts it again.
    dependents = [
        unit for unit in ["lnd", "clightning", "electrs", "unbeholden-lnurl", "cdk-mintd"] if unit in enabled_tests
    ]
    # barkd only depends on bitcoind when it is its chain source
    if "barkd" in enabled_tests and test_data["barkd"]["chainSource"] == "bitcoind":
        dependents.append("barkd")

    def state(unit):
        return succeed(f"systemctl show -P ActiveState {unit}").strip()

    def inactive_since(unit):
        return succeed(f"systemctl show -P InactiveEnterTimestampMonotonic {unit}").strip()

    def wait_for_bitcoind():
        machine.wait_until_succeeds("runuser -u operator -- bitcoin-cli getnetworkinfo")

    def wait_for_lnd():
        # A stop of bitcoind also stops lnd. Step 0 doesn't start lnd when
        # test `lnd` is off, so start it here.
        if test_data["restart-bitcoind"]["lnd"]:
            succeed("systemctl start lnd")
            wait_for_lnd_server()

    # 0. 'backups' and 'stop-electrs' may have left units down. Start each one
    # explicitly so that only the steps below rely on `wantedBy`.
    succeed("systemctl start bitcoind")
    wait_for_bitcoind()
    for unit in dependents:
        succeed(f"systemctl start {unit}")
        machine.wait_for_unit(unit)

    # A dependent can end up `failed` instead of `inactive` when it hits its
    # stop timeout (clightning with clboss has TimeoutStopSec=500ms here).
    # Either way it's down, and a stop job never triggers Restart=.
    stopped = "inactive|failed"

    # 1. An explicit stop propagates and sticks.
    wait_for_lnd()
    succeed("systemctl stop bitcoind")
    for unit in dependents:
        machine.wait_until_succeeds(f"[[ $(systemctl show -P ActiveState {unit}) =~ ^({stopped})$ ]]")
    stopped_at = {unit: inactive_since(unit) for unit in ["bitcoind"] + dependents}
    # Longer than every dependent's RestartSec (10s), so a restart that pulled
    # bitcoind back up would show here.
    machine.sleep(25)
    for unit, since in stopped_at.items():
        assert re.fullmatch(stopped, state(unit)), f"{unit} came back after an explicit stop"
        assert inactive_since(unit) == since, f"{unit} was restarted after an explicit stop"

    # 2. The start half of a deploy brings the dependents back.
    # `wait_for_unit` raises on `failed` even with a start job queued, so clear
    # that state first. `inactive` with no job queued still raises.
    succeed(f"systemctl reset-failed {' '.join(dependents)}")
    succeed("systemctl start bitcoind")
    wait_for_bitcoind()
    for unit in dependents:
        machine.wait_for_unit(unit)
    # Give them time to connect, then check they are still up.
    machine.sleep(15)
    for unit in dependents:
        machine.wait_for_unit(unit)

    # bitcoind before 0.2.2 stored the key of its own onion service here, and
    # each start warns while it exists. The start above had none.
    data = test_data["restart-bitcoind"]
    onion_key = f"{data['networkDir']}/onion_v3_private_key"
    onion_key_warning = "onion_v3_private_key exists"
    machine.fail(current_run_log_has_string("bitcoind", onion_key_warning))
    succeed(f"runuser -u {data['user']} -- touch {shlex.quote(onion_key)}")

    # 3. A plain restart propagates and everything is up afterwards.
    wait_for_lnd()
    succeed("systemctl restart bitcoind")
    wait_for_bitcoind()
    # The warning doesn't fail the start
    machine.wait_until_succeeds(current_run_log_has_string("bitcoind", onion_key_warning))
    succeed(f"rm {shlex.quote(onion_key)}")
    for unit in dependents:
        machine.wait_for_unit(unit)


# Impure: restarts services
@test("config-replace")
def test_config_replace():
    # Services write their config at start, and the config dirs are writable by
    # the service user.
    # Test that symlinks to files and directories are replaced by regular files
    # with the expected owner and mode, without changing the symlink targets.
    units = [data["unit"] for data in test_data["config-replace"]]
    for data in test_data["config-replace"]:
        unit, file, user, planter = data["unit"], data["file"], data["user"], data["planter"]
        # lnd requires bitcoind, so a stop of bitcoind also stops lnd
        stops_lnd = unit == "lnd" or (unit == "bitcoind" and "lnd" in units)
        with machine.nested(f"config file: {file}"):
            # The unit might still be restarting after the preceding 'restart-bitcoind' test
            succeed(f"systemctl start {unit}")
            orig = f"{file}.orig"
            # The target must be inside the config dir, which is the only path the
            # service can write (ProtectSystem, ProtectHome, PrivateTmp)
            target = f"{os.path.dirname(file)}/config-replace-target"
            for target_type in ("file", "directory"):
                with machine.nested(f"symlink to {target_type}"):
                    if stops_lnd:
                        # The wait needs a running lnd, which may be down or
                        # still starting here
                        succeed("systemctl start lnd")
                        wait_for_lnd_server()
                    # A started unit may still be reading its config. Stop it
                    # before planting the symlink for the next start.
                    succeed(f"systemctl stop {unit}")
                    if target_type == "file":
                        # Identical content also covers services that skip an
                        # update when the content is unchanged.
                        succeed(
                            f"cat {file} > {target}",
                            f"chown {planter} {target}",
                            f"chmod 666 {target}",
                        )
                        contents = f"cat {target}"
                    else:
                        # Without install -T, install writes inside this writable
                        # directory and leaves the config symlink in place.
                        succeed(f"install -d -o {user} -m 700 {target}")
                        contents = f"find {target} -mindepth 1 -print"
                    metadata = f"stat -c '%i %U %G %a %s %y %z' {target}"
                    before_contents = succeed(contents)
                    before_metadata = succeed(metadata)
                    succeed(
                        f"runuser -u {planter} -- sh -c 'mv {file} {orig} && ln -s {target} {file}'",
                        f"systemctl start {unit}",
                    )
                    machine.wait_for_unit(unit)
                    assert_file_metadata(file, owner=user, mode=data["mode"], file_type="regular file")
                    assert_full_match(contents, re.escape(before_contents))
                    assert_full_match(metadata, re.escape(before_metadata))
                    succeed(f"rm {orig}", f"{'rm' if target_type == 'file' else 'rmdir'} {target}")


# Impure: restarts clightning
@test("clnrest-admin-rune")
def test_clnrest_admin_rune():
    # Earlier versions installed an empty or `null` admin rune when `createrune`
    # failed, and later starts kept that file. A start must replace such a file,
    # but never a valid rune.
    data = test_data["clnrest-admin-rune"]
    rune_file = data["file"]
    rtl_file = data["rtlFile"]
    getinfo = f"https://{ip('clightning')}:{data['port']}/v1/getinfo"

    def clnrest_accepts(rune):
        status, _ = machine.execute(
            f"curl -fsS --max-time 5 --insecure --header 'rune: {rune}' -X POST {getinfo}"
        )
        return status == 0

    def start_with(contents):
        """Start clightning with `contents` in the rune file, return the rune afterwards"""
        succeed("systemctl stop clightning")
        if contents is not None:
            succeed(f"printf %s {shlex.quote(contents)} > {rune_file}")
        # The preceding tests use up the start limits of clightning and of RTL,
        # which clightning's start starts
        succeed("systemctl reset-failed clightning" + (" rtl" if rtl_file else ""))
        # Returns after `postStart`, which creates the rune
        succeed("systemctl start clightning")
        rune = succeed(f"cat {rune_file}").rstrip("\n")
        assert_file_metadata(rune_file, owner=data["user"], mode="640", file_type="regular file")
        succeed(f"! test -e {rune_file}.tmp")
        assert clnrest_accepts(rune), f"clnrest rejects the rune in {rune_file}: {rune!r}"
        return rune

    # The unit might still be restarting after the preceding tests
    succeed("systemctl start clightning")
    machine.wait_for_unit("clightning")
    # Otherwise, `clnrest_accepts` wouldn't check the rune
    assert not clnrest_accepts("null"), "clnrest accepts the rune 'null'"
    rtl_rune = None
    if rtl_file:
        # RTL's start installs its rune. On a fresh VM, the start waits for lnd.
        succeed("systemctl reset-failed rtl", "systemctl start rtl")
        rtl_rune = succeed(f"cat {rtl_file}")

    rune = succeed(f"cat {rune_file}").rstrip("\n")
    assert start_with(None) == rune, f"A start replaced the valid rune in {rune_file}"
    # The files that earlier versions installed when `createrune` failed
    for contents in ("\n", "null\n"):
        with machine.nested(f"rune file contents: {contents!r}"):
            rune = start_with(contents)

    if rtl_file:
        # RTL stopped with clightning, and clightning's start started it again.
        # RTL has a rune of its own, which it keeps.
        machine.wait_for_unit("rtl")
        assert succeed(f"cat {rtl_file}") == rtl_rune, f"RTL's rune in {rtl_file} changed"


# Impure: restarts lnd on a new data dir, then on the original one
@test("lnd-wallet-init")
def test_lnd_wallet_init():
    # lnd creates its seed and wallet while there's no wallet.db. On a new data
    # dir, check that an empty seed fails and is kept, and that a failed wallet
    # creation doesn't block a later one with the same seed.
    data = test_data["lnd-wallet-init"]
    data_dir, network_dir, user = data["dataDir"], data["networkDir"], data["user"]
    seed = f"{data_dir}/lnd-seed-mnemonic"
    no_wallet_tmp = f"! ls -A {network_dir} | grep -q wallet-init"
    password = "/secrets/lnd-wallet-password"
    # Run the preStart script directly: a failed lnd unit would fail later checks
    # that lnd never failed
    pre_start = f"runuser -u {user} -- {data['preStart']}"
    # A charge-lnd tick needs a running lnd (`requisite`). While lnd stops, a tick
    # would cancel the stop, see docs/service/lnd.md
    timers = ["charge-lnd.timer"] if "charge-lnd" in enabled_tests else []

    def start_lnd():
        succeed("systemctl start lnd")
        wait_for_lnd_server()

    # lnd might still be restarting after the preceding tests
    start_lnd()
    succeed(*[f"systemctl stop {unit}" for unit in timers + ["lnd"]])
    succeed(
        f"mv {data_dir} {data_dir}.orig",
        f"install -d -o {user} -g {data['group']} -m 770 {data_dir}",
    )

    # A wallet.db that is a symlink to a missing file fails before a seed is
    # created, with or without a seed, and nothing is replaced
    wallet = f"{network_dir}/wallet.db"
    succeed(f"runuser -u {user} -- sh -c 'umask 077 && mkdir -p {network_dir} && ln -s missing {wallet}'")
    state = f"ls -A {network_dir}; stat -c '%N %s' {wallet} {seed} 2>&1 || true"
    for make_seed in ["true", f"runuser -u {user} -- sh -c 'echo seed-words > {seed}'"]:
        succeed(make_seed)
        before = succeed(state)
        status, out = machine.execute(f"{pre_start} 2>&1")
        assert status != 0 and "wallet.db' isn't a regular file" in out, out
        assert succeed(state) == before
    succeed(f"rm {wallet} {seed}")

    # An empty seed, left by a failed `lndinit gen-seed` of an earlier version
    succeed(f"runuser -u {user} -- install -m 400 /dev/null {seed}")
    status, out = machine.execute(f"{pre_start} 2>&1")
    assert status != 0 and "lnd-seed-mnemonic' is empty" in out, out
    succeed(f"[[ ! -s {seed} ]]")

    # Without the seed file, a new seed is created. Then lndinit creates
    # wallet.db in a temp dir and fails on the empty password. No wallet.db
    # and no temp dir may be left.
    succeed(
        f"rm {seed}",
        f"cp {password} /root/lnd-wallet-password.orig",
        f"truncate -s 0 {password}",
    )
    machine.fail(pre_start)
    succeed(f"[[ -s {seed} && ! -e {network_dir}/wallet.db ]]", no_wallet_tmp)
    assert_file_metadata(seed, owner=user, mode="400", file_type="regular file")
    seed_hash = succeed(f"sha256sum {seed}")

    # The next start keeps the seed and creates the wallet
    succeed(
        f"cat /root/lnd-wallet-password.orig > {password}",
        "rm /root/lnd-wallet-password.orig",
    )
    start_lnd()
    assert succeed(f"sha256sum {seed}") == seed_hash
    succeed(f"[[ -s {network_dir}/wallet.db ]]", no_wallet_tmp)

    succeed("systemctl stop lnd", f"rm -rf {data_dir}", f"mv {data_dir}.orig {data_dir}")
    start_lnd()
    succeed(*[f"systemctl start {unit}" for unit in timers])


# Impure: stops, starts and terminates lnd and clightning
@test("rtl-stops-with-backend")
def test_rtl_stops_with_backend():
    # RTL sends its lnd macaroon and its clightning rune to its backends.
    # So it must stop with a backend's unit, and start again only
    # after the backend's start finished.
    data = test_data["rtl-credentials"]
    backends = [unit for unit in ("lnd", "clightning") if data[unit]]
    # RestartSec of lnd, clightning and RTL
    restart_sec = 10
    # See `restart-bitcoind` for why a stopped unit can be `failed`
    stopped = "inactive|failed"

    def show(unit, prop):
        return succeed(f"systemctl show -P {prop} {unit}").strip()

    def assert_rtl_started_after(backend):
        machine.wait_for_unit(backend)
        machine.wait_for_unit("rtl")
        rtl_start = int(show("rtl", "ExecMainStartTimestampMonotonic"))
        backend_ready = int(show(backend, "ActiveEnterTimestampMonotonic"))
        assert rtl_start >= backend_ready, f"RTL started before {backend} was ready"

    # A charge-lnd tick needs a running lnd (`requisite`). While lnd stops, a tick
    # would cancel the stop, see docs/service/lnd.md
    timers = ["charge-lnd.timer"] if "charge-lnd" in enabled_tests else []
    for unit in timers:
        succeed(f"systemctl stop {unit}")
    # The preceding tests may have left units down
    succeed(f"systemctl start {' '.join(backends)} rtl")
    if "lnd" in backends:
        wait_for_lnd_server()

    for backend in backends:
        with machine.nested(f"backend: {backend}"):
            # 1. An explicit stop stops RTL first, and RTL stays down.
            succeed(f"systemctl stop {backend}")
            assert show("rtl", "ActiveState") == "inactive", f"RTL runs without {backend}"
            # Longer than RestartSec, so a restart of RTL would show here
            machine.sleep(restart_sec + 5)
            assert re.fullmatch(stopped, show(backend, "ActiveState")), f"{backend} came back"
            assert show("rtl", "ActiveState") == "inactive", f"RTL came back without {backend}"

            # 2. Starting the backend starts RTL, after the backend is ready.
            succeed(f"systemctl start {backend}")
            assert_rtl_started_after(backend)

            # 3. When the backend exits by itself, with no stop job, RTL stops
            # with it. lnd exits cleanly on SIGTERM, so the later
            # `assert_no_failure` checks of lnd still pass. clightning's exit
            # can fail, see below. No later test checks clightning for failures.
            backend_before = show(backend, "InvocationID")
            rtl_before = show("rtl", "InvocationID")
            if backend == "lnd":
                wait_for_lnd_server()
            succeed(f"systemctl kill -s TERM {backend}")
            if backend == "lnd":
                # `Restart = "always"` brings lnd back, and lnd starts RTL once it's ready
                machine.wait_until_succeeds(
                    f"[[ $(systemctl show -P InvocationID {backend}) != '{backend_before}' ]]"
                )
            else:
                # clightning only restarts on failure. With clboss, a torified
                # `dig` ignores SIGTERM, so the exit can hit the stop timeout and
                # fail. Then clightning goes from `failed` to `activating` in one
                # step and restarts after RestartSec, so polling `ActiveState`
                # alone can miss the stop. Wait for either outcome.
                machine.wait_until_succeeds(
                    f"[[ $(systemctl show -P InvocationID {backend}) != '{backend_before}' ]] || "
                    f"[[ $(systemctl show -P ActiveState {backend}) =~ ^({stopped})$ ]]"
                )
                # Also fine during or after clightning's own restart
                succeed(f"systemctl start {backend}")
            assert_rtl_started_after(backend)
            assert show("rtl", "InvocationID") != rtl_before, "RTL was not restarted"
            if backend == "lnd":
                # Nothing that RTL adds may start lnd before its RestartSec.
                # `wantedBy = [ "lnd.service" ]` on RTL did, because lnd sends
                # STOPPING=1 as it shuts down.
                restart_delay = (int(show(backend, "ExecMainStartTimestampMonotonic"))
                                 - int(show(backend, "InactiveEnterTimestampMonotonic")))
                assert restart_delay >= (restart_sec - 1) * 1_000_000, \
                    f"lnd restarted {restart_delay / 1_000_000:.1f} s after it exited"
            # RTL must stop when the backend exits, not after a restart delay.
            # Half of RestartSec leaves time for RTL's own stop.
            delay = (int(show("rtl", "InactiveEnterTimestampMonotonic"))
                     - int(show(backend, "InactiveEnterTimestampMonotonic")))
            assert delay < restart_sec * 1_000_000 / 2, f"RTL kept running without {backend}"

    if len(backends) == 2:
        # 4. While one backend is stopped, the other's start doesn't start it or
        # RTL: the hook doesn't pull in RTL's backends, and systemd refuses to
        # start RTL while a backend that it's bound to is down.
        since = succeed("date +%s").strip()
        succeed("systemctl stop clightning")
        wait_for_lnd_server()
        succeed("systemctl restart lnd")
        # lnd's start queued a start of RTL, which systemd refused
        machine.wait_until_succeeds(
            f"journalctl -u rtl --since @{since} --grep"
            " 'Bound to unit clightning.service, but unit isn'"
        )
        assert re.fullmatch(stopped, show("clightning", "ActiveState")), "lnd's start started clightning"
        assert show("rtl", "ActiveState") == "inactive", "RTL runs without clightning"
        succeed("systemctl start clightning")
        assert_rtl_started_after("clightning")

    for unit in timers:
        succeed(f"systemctl start {unit}")


# Impure: stops and starts tor, and the SOCKS socket with its clients
@test("tor-socks-proxy")
def test_tor_socks_proxy():
    # systemd holds Tor's SOCKS port from boot and tor-socks-proxy relays
    # connections to Tor's Unix socket in /run/tor-socks (0700 tor:tor).
    data = test_data["tor-socks-proxy"]
    addr, port = data["addr"], data["port"]
    netns = data["netns"]
    netns_prefix = f"ip netns exec {shlex.quote(netns)} " if netns else ""
    machine.log(f"tor-socks-proxy: connecting from {netns or 'the host'}")
    socket, clients, spec = data["socket"], data["clients"], data["specialisation"]

    def socks5_handshake(prefix=""):
        return machine.execute(
            f"printf '\\x05\\x01\\x00' | {prefix}nc -w 3 {shlex.quote(addr)} {port} | od -An -tx1"
        )

    def wait_for_socks5():
        machine.wait_until_succeeds(
            f"printf '\\x05\\x01\\x00' | {netns_prefix}nc -w 3 {shlex.quote(addr)} {port}"
            " | od -An -tx1 | grep -q '05 00'"
        )

    def active_services():
        return set(succeed(
            "systemctl list-units --type=service --state=active --plain --no-legend | cut -d' ' -f1"
        ).split())

    def start_again(before):
        # Later tests expect a normal system
        down = sorted(before - active_services())
        if down:
            units = " ".join(map(shlex.quote, down))
            succeed(f"systemctl reset-failed {units}", f"systemctl start {units}")
            for unit in down:
                machine.wait_for_unit(unit)

    def wait_for_lnd():
        # A stop before lnd's server started can make lnd panic
        if "lnd" in clients:
            succeed("systemctl start lnd")
            wait_for_lnd_server()

    assert_running("tor")
    assert_file_metadata("/run/tor-socks", owner="tor", group="tor", mode="700", file_type="directory")
    assert_file_metadata("/run/tor-socks/socks", owner="tor", group="tor", mode="600", file_type="socket")
    machine.fail("runuser -u nobody -- test -r /run/tor-socks/socks")
    machine.fail("runuser -u operator -- test -r /run/tor-socks/socks")

    # systemd holds the port, and Tor itself doesn't listen on it. Tor binds
    # any other SOCKS port itself.
    held = f"[{addr}]:{port}" if ":" in addr else f"{addr}:{port}"
    listeners = f"ss -Htlnp src {shlex.quote(held)}"
    assert_matches(listeners, r'\("systemd",pid=1,')
    machine.fail(f'{listeners} | grep -F "pid=$(systemctl show -P MainPID tor),"')
    # SOCKS5 handshake works through the proxy (and from a service namespace with netns)
    status, out = socks5_handshake(netns_prefix)
    assert status == 0 and "05 00" in out, f"SOCKS5 handshake failed: status={status} out={out!r}"
    assert_running("tor-socks-proxy")

    # Stop Tor: systemd keeps holding the TCP port so no local user can bind it
    succeed("systemctl stop tor")
    machine.wait_until_succeeds("[[ $(systemctl show -P ActiveState tor) == inactive ]]")
    status, out = machine.execute(
        f"runuser -u nobody -- timeout 3 nc -l {shlex.quote(addr)} {port} 2>&1"
    )
    assert status != 0 and "Address already in use" in out, (
        f"An unprivileged user took Tor's SOCKS port (status={status}): {out!r}"
    )
    assert_matches(f"ss -Htlnp 'sport = :{port}'", r'\("systemd",pid=1,')
    # While Tor is down, a SOCKS5 greeting does not get a Tor reply
    _, out = socks5_handshake(netns_prefix)
    assert "05 00" not in out, f"Unexpected SOCKS5 reply while Tor is stopped: {out!r}"

    # Start Tor again and verify the proxy relays connections cleanly
    succeed("systemctl start tor")
    assert_running("tor")
    machine.wait_until_succeeds("test -S /run/tor-socks/socks")
    wait_for_socks5()

    # The relay has a read-only /run of its own that holds only Tor's socket
    # dir. The host's /run stays hidden, like /run/tor and files added later.
    marker = "/run/nb-tor-socks-marker"
    succeed(f"touch {marker}", "test -d /run/tor")
    try:
        machine.wait_until_succeeds("systemctl is-active tor-socks-proxy")
        pid = succeed("systemctl show -P MainPID tor-socks-proxy").strip()
        root = f"/proc/{pid}/root"
        succeed(f"test ! -e {root}{marker}", f"test ! -e {root}/run/tor", f"test -S {root}/run/tor-socks/socks")
        assert_matches(f"findmnt -N {pid} -n -o FSTYPE,OPTIONS --mountpoint /run", r"^tmpfs +ro(,|$)")
        relay_run = succeed(f"stat -c %d:%i {root}/run")
        assert relay_run != succeed("stat -c %d:%i /run"), "tor-socks-proxy sees the host's /run"
    finally:
        succeed(f"rm {marker}")

    # A connection can start the proxy before setup-secrets created the secrets
    # dir. The proxy creates the dir first, so its mask still applies. A
    # secrets dir under /run gets no mask, because the proxy's own /run hides it.
    secrets = data["secretsDir"]
    if data["masksSecrets"]:
        succeed("systemctl stop tor-socks-proxy")
        succeed(f"mv {shlex.quote(secrets)} {shlex.quote(secrets + '.away')}")
        try:
            socks5_handshake(netns_prefix)
            machine.wait_until_succeeds("systemctl is-active tor-socks-proxy")
            pid = succeed("systemctl show -P MainPID tor-socks-proxy").strip()
            succeed(f"test -d {shlex.quote(secrets)}")
            # mountinfo escapes a space in the path, findmnt doesn't
            assert_matches(f"findmnt -N {pid} -n -o OPTIONS --mountpoint {shlex.quote(secrets)}", r"^ro(,|$)")
        finally:
            succeed("systemctl stop tor-socks-proxy")
            # One rename over the empty dir. A connection can start the proxy again
            # right after the stop, and its mkdir must not land between an rmdir
            # and a mv, which would move the secrets into the new dir. mv -T fails
            # if the dir isn't empty.
            succeed(f"mv -T {shlex.quote(secrets + '.away')} {shlex.quote(secrets)}")
    else:
        machine.log(f"tor-socks-proxy: skipped the secrets mask check, the relay's /run hides {secrets}")

    if machine.execute("systemctl is-enabled --quiet onion-addresses 2>/dev/null")[0] == 0:
        machine.wait_for_unit("onion-addresses")

    # A new slice for Tor renames the socket unit, so a switch replaces it, and
    # the new socket listens in the new slice's cgroup
    if spec:
        new, original = spec["socket"], succeed("readlink -f /run/current-system").strip()
        wait_for_lnd()
        before = active_services()
        try:
            succeed(f"{spec['toplevel']}/bin/switch-to-configuration test >&2")
            assert_full_match(f"systemctl show -P LoadState {socket}; systemctl is-active {socket} {new} || :",
                              "not-found\ninactive\nactive\n")
            assert_matches(f"ss -Htlne 'sport = :{port}'",
                           rf"cgroup:\S*/{re.escape(spec['slice'])}/{re.escape(new)}\s")
            wait_for_socks5()
            wait_for_lnd()
        finally:
            succeed(f"{original}/bin/switch-to-configuration test >&2")
        assert_full_match(f"systemctl is-active {socket}", "active\n")
        start_again(before)

    # The clients bind to the socket. They stop with it, and they don't start
    # while it can't, because another local user could then take the port.
    # This runs last and starts every unit that stopped, so later tests see a
    # normal system.
    if not clients:
        machine.log(f"tor-socks-proxy: skipped the client checks, no service binds to {socket}")
        return
    # See `restart-bitcoind` for why a stopped unit can be `failed`
    stopped = "inactive|failed"
    wait_for_lnd()
    before = active_services()
    dropin = f"/run/systemd/system/{socket}.d/nb-fail.conf"
    try:
        succeed(
            f"mkdir -p {os.path.dirname(dropin)}",
            f"printf '[Unit]\\nAssertPathExists=/nonexistent\\n' > {dropin}",
            "systemctl daemon-reload",
        )
        machine.fail(f"systemctl restart {socket}")
        # The clients stop before the socket, so they're down once the restart returns
        for unit in clients:
            state = succeed(f"systemctl show -P ActiveState {unit}").strip()
            assert re.fullmatch(stopped, state), f"{unit} is {state} without {socket}"
            machine.fail(f"systemctl start {unit}")
    finally:
        # The failed starts above can hit the socket's start limit
        succeed(f"rm -f {dropin}", "systemctl daemon-reload", f"systemctl reset-failed {socket}",
                f"systemctl start {socket}")
    start_again(before)
    if "lnd" in clients:
        wait_for_lnd_server()


# Impure: crashes i2pd
@test("i2pd-sam-socket")
def test_i2pd_sam_socket():
    # systemd holds the SAM port from boot. It stays held while i2pd crashes
    # and restarts, also past systemd's default start limit of 5 starts in 10 s.
    sam = test_data["i2pd"]
    addr, port = shlex.quote(sam["address"]), sam["port"]
    socket = succeed(
        "systemctl list-units --all --plain --no-legend 'i2pd-sam-*.socket' | cut -d' ' -f1"
    ).strip()

    def next_i2pd(previous):
        # Print the PID from the same check, so it can't be 0
        return succeed(
            "for _ in $(seq 300); do pid=$(systemctl show -P MainPID i2pd);"
            f" if [[ $pid != 0 && $pid != {previous} ]]; then echo $pid; exit; fi; sleep 0.1; done;"
            " echo 'i2pd did not start again' >&2; exit 1"
        ).strip()

    # Six crashes in a row. Without the fix, systemd refuses the sixth restart.
    pid = next_i2pd(0)
    for _ in range(6):
        succeed(f"kill -SEGV {pid}")
        pid = next_i2pd(pid)
    assert_full_match(f"systemctl is-active {socket}", "active\n")
    assert_matches(f"ss -Htlnp 'sport = :{port}'", r'\("systemd",pid=1,')
    status, out = machine.execute(f"runuser -u nobody -- timeout 3 nc -l {addr} {port} 2>&1")
    assert status != 0 and "Address already in use" in out, (
        f"An unprivileged user took i2pd's SAM port (status={status}): {out!r}"
    )
    # The crashes logged failures, so wait for i2pd instead of `assert_running`
    machine.wait_for_unit("i2pd")
    namespace = "ip netns exec nb-bitcoind " if sam["netns"] else ""
    machine.wait_until_succeeds(
        "printf 'HELLO VERSION MIN=3.1 MAX=3.1\\n' | "
        f"{namespace}nc -w 3 {addr} {port} | grep -F 'HELLO REPLY RESULT=OK VERSION=3.1'"
    )


# Impure: restarts lnd. Runs after `regtest`, so lnd is synced.
@test("lnd-restart-on-clean-exit")
def test_lnd_restart_on_clean_exit():
    # `lncli stop` shuts lnd down cleanly (exit status 0), like lnd's chain
    # backend health check does when bitcoind stays unreachable. lnd must come
    # back on its own (`Restart = "always"`).
    #
    # Pause the charge-lnd timer first. A tick needs a running lnd (`requisite`),
    # so it fails if its requisite check runs while lnd's unit is deactivating.
    # RTL is bound to lnd and stops with it. Only lnd's own start starts RTL
    # again, so RTL never starts lnd here.
    timers = ["charge-lnd.timer"] if "charge-lnd" in enabled_tests else []
    for unit in timers:
        succeed(f"systemctl stop {unit}")
    assert_running("lnd")
    before = succeed("systemctl show -P InvocationID lnd").strip()
    # lnd starts shutting down before it sends the reply to `lncli stop` and
    # can close the connection before lncli has read the reply. lncli then
    # fails with "code = Unavailable desc = error reading from server: EOF".
    # Accept only that error. The restart and the clean exit are checked below.
    status, output = machine.execute("runuser -u operator -- lncli stop 2>&1")
    assert status == 0 or "code = Unavailable desc = error reading from server: EOF" in output, output
    # Right after `lncli stop`, lnd may still be active (shutting down).
    # Poll for a new invocation instead of polling `is-active`.
    machine.wait_until_succeeds(f"[[ $(systemctl show -P InvocationID lnd) != '{before}' ]]")
    machine.wait_for_unit("lnd")
    # The stopped invocation exited with status 0. A failed exit would log
    # "Failed with result" before systemd started the new invocation.
    assert_no_failure("lnd")
    machine.wait_until_succeeds("runuser -u operator -- lncli getinfo")
    for unit in timers:
        succeed(f"systemctl start {unit}")


def cert_fingerprint(cert):
    out = succeed(f"openssl x509 -noout -fingerprint -sha256 -in {cert}").strip()
    return out.split("=", 1)[1]


def wait_for_btcpayserver_pin(expected):
    """Wait until BTCPay runs with the pin `expected` and its Lightning connection works"""
    pin = ("tr '\\0' '\\n' </proc/$(systemctl show -P MainPID btcpayserver)/environ"
           " | sed -n 's/^BTCPAY_BTCLIGHTNING=.*;certthumbprint=//p'")
    machine.wait_until_succeeds(f"[[ $({pin}) == '{expected}' ]]")
    machine.wait_until_succeeds(current_run_log_has_string("btcpayserver", "Now listening on"))
    api = f"http://{ip('btcpayserver')}:23000/api/v1"
    machine.wait_until_succeeds(
        f'curl -fsS -u "{btcpayserver_admin()}" {api}/server/lightning/BTC/info'
    )


# Impure: replaces lnd's cert, restarts lnd twice and restores the cert.
# Runs after `regtest`, so lnd is synced and BTCPay's Greenfield API is up.
@test("btcpayserver-lnd-cert")
def test_btcpayserver_lnd_cert():
    # BTCPay pins lnd's cert at its start. setup-secrets replaces a missing cert
    # from the same key without changing its alt names. It then restarts lnd,
    # which serves the new cert, and BTCPay must pin it too.
    cert = "/secrets/lnd-cert"
    orig = "/root/btcpayserver-lnd-cert-orig"

    def lnd_invocation():
        return succeed("systemctl show -P InvocationID lnd").strip()

    def wait_for_lnd_restart(previous):
        machine.wait_until_succeeds(f"[[ $(systemctl show -P InvocationID lnd) != '{previous}' ]]")
        # lncli checks lnd against the cert file, so lnd serves that cert
        wait_for_lnd_server()

    # A tick of the charge-lnd timer fails while lnd's unit is deactivating
    timers = ["charge-lnd.timer"] if "charge-lnd" in enabled_tests else []
    for unit in timers:
        succeed(f"systemctl stop {unit}")
    old = cert_fingerprint(cert)
    wait_for_btcpayserver_pin(old)
    # A stop or SIGTERM before lnd's server has started can make lnd panic
    wait_for_lnd_server()
    lnd = lnd_invocation()

    # setup-secrets restarts lnd when it replaces the cert
    succeed(f"cp -p {cert} {orig}", f"rm {cert}", "systemctl restart setup-secrets")
    new = cert_fingerprint(cert)
    assert new != old, "setup-secrets kept the cert"
    machine.wait_until_succeeds(current_run_log_has_string("setup-secrets", "Restart lnd"))
    wait_for_lnd_restart(lnd)
    wait_for_btcpayserver_pin(new)

    # `Restart=` starts lnd again after a clean exit. Put the old cert back
    # without setup-secrets, so that lnd starts with a cert that BTCPay
    # hasn't pinned.
    lnd = lnd_invocation()
    succeed(f"mv {orig} {cert}", "systemctl kill -s TERM lnd")
    wait_for_lnd_restart(lnd)
    wait_for_btcpayserver_pin(old)

    # setup-secrets leaves lnd running when the cert is the one lnd started with
    lnd = lnd_invocation()
    btcpay = succeed("systemctl show -P InvocationID btcpayserver").strip()
    succeed("systemctl restart setup-secrets")
    # A queued restart shows as a job, a finished one as another invocation
    succeed("! systemctl list-jobs --no-legend | grep -E '(lnd|btcpayserver)\\.service'")
    assert_full_match("systemctl show -P InvocationID lnd", f"{lnd}\n")
    assert_full_match("systemctl show -P InvocationID btcpayserver", f"{btcpay}\n")

    assert_no_failure("lnd")
    assert_no_failure("btcpayserver")
    for unit in timers:
        succeed(f"systemctl start {unit}")


# Impure: replaces clnrest's certs and restarts clightning twice.
# Runs after `regtest`, so BTCPay's Greenfield API is up.
@test("btcpayserver-clnrest-cert")
def test_btcpayserver_clnrest_cert():
    # BTCPay pins clnrest's cert at its start. clnrest creates new certs when one
    # is missing, and clightning's start then restarts BTCPay to pin the new cert.
    cln = test_data["btcpayserver"]["clightning"]
    cert = clnrest_cert_file(cln, "server.pem")
    old = cert_fingerprint(cert)
    wait_for_btcpayserver_pin(old)

    succeed(f"runuser -u {cln['user']} -- rm {cert} {clnrest_cert_file(cln, 'server-key.pem')}",
            "systemctl restart clightning")
    new = cert_fingerprint(cert)
    assert new != old, "clnrest kept its cert"
    machine.wait_until_succeeds(
        current_run_log_has_string("clightning", "cert differs from the cert that BTCPay Server pinned"), timeout=30)
    wait_for_btcpayserver_pin(new)

    # clightning's start leaves BTCPay running when clnrest's cert is the pinned one
    btcpay = succeed("systemctl show -P InvocationID btcpayserver").strip()
    succeed("systemctl restart clightning")
    # A queued restart shows as a job, a finished one as another invocation
    succeed("! systemctl list-jobs --no-legend | grep -F btcpayserver.service")
    assert_full_match("systemctl show -P InvocationID btcpayserver", f"{btcpay}\n")

    # At BTCPay's first start while clightning is down, the copies of the rune and
    # cert don't exist yet. While a copy is missing, BTCPay starts without its
    # Lightning node, and clightning's next start restarts it with the copies.
    # Invalid copies count as missing.
    data_dir = test_data["btcpayserver"]["dataDir"]
    rune_copy = f"{data_dir}/clightning-rune"
    cert_copy = f"{data_dir}/clnrest-cert.pem"
    as_btcpay = "runuser -u btcpayserver --"
    environ = "tr '\\0' '\\n' </proc/$(systemctl show -P MainPID btcpayserver)/environ"
    cases = {
        "both copies missing": f"rm {rune_copy} {cert_copy}",
        "rune copy missing": f"rm {rune_copy}",
        "cert copy missing": f"rm {cert_copy}",
        "blank rune copy": f"echo | {as_btcpay} tee {rune_copy} >/dev/null",
        "malformed rune copy": f"echo YWJj | {as_btcpay} tee {rune_copy} >/dev/null",
        "invalid cert copy": f"echo invalid | {as_btcpay} tee {cert_copy} >/dev/null",
    }
    for case, change_copies in cases.items():
        with machine.nested(case):
            # This test starts BTCPay more often than its start limit may allow
            succeed("systemctl reset-failed btcpayserver", "systemctl stop clightning", change_copies,
                    # Otherwise BTCPay's `wants` would start clightning too
                    "systemctl restart --job-mode=ignore-requirements btcpayserver")
            machine.wait_until_succeeds(current_run_log_has_string("btcpayserver", "Now listening on"))
            machine.wait_until_succeeds(
                current_run_log_has_string("btcpayserver", "Start BTCPay Server without its Lightning node"), timeout=30)
            succeed(f"! {environ} | grep -q ^BTCPAY_BTCLIGHTNING=")
            assert_full_match("systemctl is-active clightning || true", "inactive\n")
            succeed("systemctl start clightning")
            machine.wait_until_succeeds(
                current_run_log_has_string("clightning", "BTCPay Server runs without its Lightning node"), timeout=30)
            wait_for_btcpayserver_pin(new)
            succeed(f"cmp {rune_copy} {cln['networkDir']}/btcpayserver-rune", f"openssl x509 -noout -in {cert_copy}")

    # A rune copy of the right shape that differs from the stored rune, here a
    # truncated one, gets pinned. clightning's next start then restarts BTCPay,
    # which rewrites the copy.
    stored_rune = f"{cln['networkDir']}/btcpayserver-rune"
    succeed("systemctl stop clightning",
            f"head -c -4 {stored_rune} | {as_btcpay} tee {rune_copy} >/dev/null",
            "systemctl restart --job-mode=ignore-requirements btcpayserver")
    # Its Lightning connection fails, so check only the pin
    machine.wait_until_succeeds(current_run_log_has_string("btcpayserver", "Now listening on"))
    succeed(f"{environ} | grep -qx 'BTCPAY_BTCLIGHTNING=.*;certthumbprint={new}'")
    machine.fail(f"cmp {rune_copy} {stored_rune}")
    succeed("systemctl start clightning")
    machine.wait_until_succeeds(
        current_run_log_has_string("clightning", "rune copy differs from Core Lightning"), timeout=30)
    machine.wait_until_succeeds(f"cmp {rune_copy} {stored_rune}")
    wait_for_btcpayserver_pin(new)

    # The btcpayserver user can replace the copy with a FIFO and stop the reader
    # that blocks on it. This must not hold clightning's start, whose timeout is
    # 10 minutes. BTCPay's restart replaces the FIFO with a copy.
    stopper = "btcpayserver-test-stop-readers"
    succeed(f"{as_btcpay} rm {rune_copy}", f"{as_btcpay} mkfifo {rune_copy}",
            # `head` is a link to the `coreutils` binary, so match the command line.
            # `[d]` keeps the pattern from matching the loop's own command line.
            f"systemd-run --unit={stopper} --uid=btcpayserver $(command -v sh) -c"
            " \"while :; do $(command -v pkill) -e -STOP -u btcpayserver -f 'hea[d] -c 65536';"
            " $(command -v sleep) 0.1; done\"",
            "timeout 120 systemctl restart clightning",
            f"systemctl stop {stopper}")
    # It stopped a reader, which clightning's unit no longer holds
    machine.wait_until_succeeds(f"journalctl -u {stopper} --grep 'killed \\(pid'", timeout=30)
    users = unit_users("clightning")
    assert users == {cln["user"]}, users
    machine.wait_until_succeeds(
        current_run_log_has_string("clightning", "rune copy differs from Core Lightning"), timeout=30)
    # `cmp` would block on the FIFO
    machine.wait_until_succeeds(f"test -f {rune_copy} && cmp {rune_copy} {stored_rune}")
    wait_for_btcpayserver_pin(new)

    # Earlier tests make clightning fail on purpose, so check only the current units
    succeed("systemctl is-active clightning", "systemctl is-active btcpayserver")


# Impure: restarts lnd and deletes the root key of a configured macaroon
@test("lnd-macaroon-revocation")
def test_lnd_macaroon_revocation():
    # Custom macaroons have their own root keys, with IDs in a reserved range.
    # Each time lnd starts, lnd-create-macaroons deletes every root key in this
    # range that no configured macaroon uses, which revokes all their copies.
    # Then it restarts lnd once, which closes the streams opened with them.
    data = test_data["lnd-macaroons"]
    configured = data["rootKeyIds"]
    first, last = 0x6E62 << 48, (0x6E63 << 48) - 1
    lncli = "runuser -u operator -- lncli"
    # Readable by the lncli wrapper, which runs as the lnd user
    copies = "/run/lnd-macaroon-revocation-test"
    restart_message = "Restart lnd to close the connections of deleted macaroons"
    # lnd's server logs this as it starts. A SIGTERM after lnd's chain sync and
    # before this line makes lnd panic.
    notifier_message = "ChannelNotifier starting"
    # The restart runs in a unit of its own, so search the whole journal
    count_timeouts = "journalctl -b -q -o cat | grep -cF \"lnd's server didn't start in\" || true"

    def count_logs(message):
        return f"journalctl -b -q -o cat -u lnd | grep -cF '{message}' || true"

    def call(macaroon):
        # This --macaroonpath overrides the admin macaroon of the lncli wrapper
        status, output = machine.execute(f"{lncli} --macaroonpath {macaroon} getinfo 2>&1")
        return status == 0, output

    def assert_valid(macaroon):
        valid, output = call(macaroon)
        assert valid, (macaroon, output)

    def assert_revoked(macaroon, error):
        valid, output = call(macaroon)
        assert not valid and error in output, (macaroon, output)

    def copy_configured(name):
        copy = f"{copies}/{name}.macaroon"
        succeed(f"install -m 400 -o {data['user']} /run/lnd/{name}.macaroon {copy}")
        info = succeed_json(f"{lncli} printmacaroon --macaroon_file {copy}")
        assert info["root_key_id"] == configured[name], (name, info)
        # getinfo, which checks the macaroons, needs info:read or its `uri` permission
        if not {"info:read", "uri:/lnrpc.Lightning/GetInfo"} & set(info["permissions"]):
            return None
        assert_valid(copy)
        return copy

    def bake(root_key_id):
        path = f"{copies}/{root_key_id}.macaroon"
        succeed(f"{lncli} bakemacaroon --root_key_id {root_key_id} --save_to {path} info:read")
        return path

    succeed("systemctl start lnd")
    wait_for_lnd_server()
    succeed(f"install -d -m 700 -o {data['user']} {copies}")
    saved = {name: copy_configured(name) for name in configured}
    stale = {root_key_id: bake(root_key_id) for root_key_id in (first, last)}
    outside = [first - 1, last + 1, 1]
    kept = [bake(root_key_id) for root_key_id in outside]
    # Revoke a configured macaroon by hand. charge-lnd reads its macaroon on
    # each run, so no running service keeps the revoked copy.
    rebaked = "charge-lnd" if saved.get("charge-lnd") else None
    if rebaked:
        succeed(f"{lncli} deletemacaroonid {configured[rebaked]}")

    restarts = int(succeed(count_logs(restart_message)))
    failures = int(succeed(count_logs("Failed with result")))
    notifiers = int(succeed(count_logs(notifier_message)))
    timeouts = int(succeed(count_timeouts))
    runtime_dir = succeed("stat -c %i /run/lnd")
    succeed("systemctl restart lnd")
    # Deleting the stale root keys restarted lnd once more. That start found
    # nothing stale, so it didn't restart lnd again.
    machine.wait_until_succeeds(
        f"! {current_run_log_has_string('lnd', restart_message)}"
        " && systemctl is-active lnd && [[ -z $(systemctl list-jobs --no-legend lnd.service) ]]"
    )
    assert int(succeed(count_logs(restart_message))) == restarts + 1, "lnd wasn't restarted"
    assert int(succeed(count_logs("Failed with result"))) == failures, "lnd failed"
    # Services may read the macaroons while lnd restarts
    assert succeed("stat -c %i /run/lnd") == runtime_dir, "/run/lnd was removed"
    wait_for_lnd_server()
    # The restart waited for the server of the first start. In the VM, lnd's chain
    # syncs only on regtest. Elsewhere, the restart waited until the timeout.
    if test_data.get("num_blocks"):
        assert int(succeed(count_logs(notifier_message))) == notifiers + 2, "lnd was restarted too early"
        assert int(succeed(count_timeouts)) == timeouts, "The restart didn't see lnd's server"
    else:
        assert int(succeed(count_timeouts)) == timeouts + 1, "The restart didn't wait for lnd's server"

    root_key_ids = succeed_json(f"{lncli} listmacaroonids")["root_key_ids"]
    for root_key_id, macaroon in stale.items():
        assert str(root_key_id) not in root_key_ids, root_key_ids
        assert_revoked(macaroon, f"root key with id {root_key_id} doesn't exist")
    # Root key 0 belongs to the admin macaroon used by lncli above
    for root_key_id in [0, *outside, *configured.values()]:
        assert str(root_key_id) in root_key_ids, (root_key_id, root_key_ids)
    for macaroon in kept:
        assert_valid(macaroon)
    for name, macaroon in saved.items():
        if name == rebaked:
            # lnd baked a new root key for the same ID
            assert_revoked(macaroon, "signature mismatch after caveat verification")
            copy_configured(name)
        elif macaroon:
            # Copies survive a restart that doesn't change the macaroon
            assert_valid(macaroon)

    for root_key_id in outside:
        succeed(f"{lncli} deletemacaroonid {root_key_id}")
    succeed(f"rm -r {copies}")

    # The restart after deleting root keys must not undo a stop that came
    # first. A stop keeps the macaroons.
    # A charge-lnd tick would cancel that stop, see docs/service/lnd.md. So pause
    # its timer.
    timers = ["charge-lnd.timer"] if "charge-lnd" in enabled_tests else []
    script = succeed(
        "systemctl show lnd -p ExecStartPost --value"
        " | grep -oE '/nix/store/[^ ]+-lnd-create-macaroons' | head -1"
    ).strip()
    restart_lnd = succeed(
        f"grep -oE '/nix/store/[^ ]+-lnd-restart-after-macaroon-cleanup' {script} | head -1"
    ).strip()
    succeed(*[f"systemctl stop {unit}" for unit in timers], "systemctl stop lnd",
            *[f"test -f /run/lnd/{name}.macaroon" for name in configured])
    succeed(restart_lnd)
    assert_full_match("systemctl show -P ActiveState lnd", "inactive\n")
    # A stop of lnd waits while a unit that runs after lnd stops. If the
    # restart can't run then, it stops lnd and fails.
    succeed("systemctl start lnd")
    wait_for_lnd_server()
    succeed(
        "systemd-run --unit=lnd-test-slow-stop --remain-after-exit"
        " -p After=lnd.service -p Requires=lnd.service"
        " -p 'ExecStop=/run/current-system/sw/bin/sleep 5' /run/current-system/sw/bin/true",
        "systemctl stop --no-block lnd",
    )
    machine.wait_until_succeeds("systemctl list-jobs --no-legend lnd.service | grep -w stop")
    status, output = machine.execute(f"{restart_lnd} 2>&1")
    assert status != 0, output
    # If lnd was already stopping, the script exits without waiting for it
    machine.wait_until_succeeds("[[ $(systemctl show -P ActiveState lnd) == inactive ]]")
    succeed("systemctl start lnd", *[f"systemctl start {unit}" for unit in timers])
    machine.wait_until_succeeds(f"{lncli} getinfo")


# Impure: restarts and stops nb-netns-bridge, which restarts and stops every
# namespaced service
@test("netns-bridge-restart")
def test_netns_bridge_restart():
    services = test_data["netns-bridge-restart"]

    def nat_rules():
        return succeed("iptables -w -t nat -S POSTROUTING")

    def wait_for_lnd():
        # lnd restarts and stops with its namespace. Let its start finish first.
        if services["lnd"]:
            machine.wait_for_unit("lnd")
            wait_for_lnd_server()

    # The timer would start the bridge again through charge-lnd's namespace
    if services["charge-lnd"]:
        succeed("systemctl stop charge-lnd.timer")
    # Earlier tests may have left these stopped
    succeed("systemctl start nb-netns-bridge",
            *[f"systemctl start {unit}" for unit in ("bitcoind", "lnd") if services[unit]])

    rules = nat_rules()
    [masquerade] = [rule for rule in rules.splitlines() if rule.endswith("-j MASQUERADE")]

    # `flush ruleset` in nftables deletes the rule while the bridge is up.
    # The restart must still work and add the rule again.
    succeed("iptables -w -t nat " + masquerade.replace("-A ", "-D ", 1))
    wait_for_lnd()
    succeed("systemctl restart nb-netns-bridge")
    assert_no_failure("nb-netns-bridge")
    assert nat_rules() == rules
    if services["bitcoind"]:
        machine.wait_until_succeeds("runuser -u operator -- bitcoin-cli getnetworkinfo")

    # A stop leaves neither the rule nor the bridge behind
    wait_for_lnd()
    succeed("systemctl stop nb-netns-bridge")
    assert masquerade not in nat_rules().splitlines()
    machine.fail("ip link show nb-br")

    # Reloading nb-netns-forward restores both the chain and a flushed FORWARD jump
    if services["restrict-forwarding"]:
        forward_rules = succeed("iptables -w -S FORWARD && iptables -w -S nb-netns-forward")
        succeed("iptables -w -D FORWARD -j nb-netns-forward",
                "iptables -w -F nb-netns-forward",
                "iptables -w -X nb-netns-forward",
                "systemctl reload-or-restart nb-netns-forward")
        assert_no_failure("nb-netns-forward")
        assert succeed("iptables -w -S FORWARD && iptables -w -S nb-netns-forward") == forward_rules

    # A start deletes the bridge that a failed stop left behind with its address
    # and an IPv6 link-local address
    bridge_address = f"{test_data['netns-bridge-ip']}/24"
    succeed("ip link add name nb-br type bridge",
            "ip link set nb-br up",
            f"ip addr add {bridge_address} dev nb-br",
            "ip addr add fe80::1/64 dev nb-br nodad",
            "systemctl start nb-netns-bridge")
    assert nat_rules() == rules

    # A start fails and leaves another link named nb-br alone
    succeed("systemctl stop nb-netns-bridge")
    for kind, addresses in (
        ("dummy", [bridge_address]),
        ("bridge", []),
        ("bridge", [bridge_address, "192.0.2.1/24"]),
    ):
        succeed(f"ip link add name nb-br type {kind}")
        for address in addresses:
            succeed(f"ip addr add {address} dev nb-br")
        succeed("systemctl reset-failed nb-netns-bridge || true")
        machine.fail("systemctl start nb-netns-bridge")
        machine.wait_until_succeeds(current_run_log_has_string("nb-netns-bridge", "Link nb-br exists, but it"))
        assert_matches("ip -d link show nb-br", rf"\n\s+{kind} ")
        shown_addresses = succeed("ip -o -4 addr show dev nb-br")
        for address in addresses:
            assert f" inet {address} " in shown_addresses
        succeed("ip link del nb-br")
    succeed("systemctl reset-failed nb-netns-bridge", "systemctl start nb-netns-bridge")
    assert nat_rules() == rules

    # A failed netns-<service> start cleans up its namespace and veth pair, so
    # that the next start works
    if services["bitcoind"]:
        bitcoind_netns = test_data["netns"]["bitcoind"]
        netns_name = bitcoind_netns["netnsName"]
        veth_id = bitcoind_netns["id"]
        veth = f"nb-veth-{veth_id}"
        peer = f"nb-veth-br-{veth_id}"

        # Hide nb-br while nb-netns-bridge stays active so netns-bitcoind fails
        # after creating the namespace and veth pair (`ip link set ... master nb-br`).
        succeed("ip link set nb-br down", "ip link set nb-br name nb-br-tmp")
        try:
            machine.fail("systemctl start bitcoind")
            assert_full_match("systemctl show -P ActiveState netns-bitcoind", "failed\n")
            assert_full_match("systemctl show -P ActiveState bitcoind", "inactive\n")
            machine.wait_until_succeeds(current_run_log_has_string("netns-bitcoind", "nb-br"))
            machine.fail(f"test -e /run/netns/{netns_name}")
            machine.fail(f"ip link show {peer}")
            machine.fail(f"ip link show {veth}")
        finally:
            succeed("ip link set nb-br-tmp name nb-br", "ip link set nb-br up")

        # The next start works without manual cleanup and sets up the firewall.
        succeed("systemctl start bitcoind")
        assert_full_match("systemctl show -P ActiveState netns-bitcoind", "active\n")
        machine.wait_until_succeeds("runuser -u operator -- bitcoin-cli getnetworkinfo")
        assert_matches(f"ip netns exec {netns_name} iptables -w -S INPUT", r"(?m)^-P INPUT DROP$")

        # A normal stop still cleans up. Leave only the bridge running, as before.
        wait_for_lnd()
        succeed("systemctl stop nb-netns-bridge")
        machine.fail(f"test -e /run/netns/{netns_name}")
        machine.fail(f"ip link show {peer}")
        succeed("systemctl start nb-netns-bridge")
