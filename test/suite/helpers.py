# Shared imports for the assembled driver script.
from urllib.parse import parse_qs, unquote, urlparse
import base64
import datetime
import hashlib
import hmac
import ipaddress
import json
import os
import re
import shlex
import time


def succeed(*cmds):
    """Returns the concatenated output of all cmds"""
    return machine.succeed(*cmds)

def succeed_json(cmd):
    return json.loads(succeed(cmd))

def assert_file_metadata(path, *, owner=None, group=None, mode=None, file_type=None):
    """Check only the requested fields, without following symlinks."""
    output = succeed(f"stat -c '%U %G %a %F' -- {shlex.quote(path)}").rstrip("\n")
    actual = dict(zip(("owner", "group", "mode", "file_type"), output.split(" ", 3)))
    expected = {"owner": owner, "group": group, "mode": mode, "file_type": file_type}
    for field, value in expected.items():
        if value is not None:
            assert actual[field] == value, f"{path}: expected {field}={value!r}, got {actual[field]!r}"

def assert_matches(cmd, regexp):
    assert_str_matches(succeed(cmd), regexp)

def assert_str_matches(str, regexp):
    if not re.search(regexp, str):
        raise Exception(f"Pattern '{regexp}' not found in '{str}'")

def assert_full_match(cmd, regexp):
    out = succeed(cmd)
    if not re.fullmatch(regexp, out):
        raise Exception(f"Pattern '{regexp}' doesn't match '{out}'")

def btcpayserver_admin():
    """Returns curl's `-u` value for the admin that btcpayserver-admin creates"""
    # BTCPay accepts Basic auth for the Greenfield API only in an account's first
    # five minutes, unless its user turns it on. Restart that period.
    assert_full_match(
        "runuser -u btcpayserver -- psql -d btcpaydb -c "
        """'UPDATE "AspNetUsers" SET "Created" = now() WHERE "NormalizedUserName" = $$ADMIN@LOCALHOST$$'""",
        "UPDATE 1\n",
    )
    return "admin@localhost:$(cat /secrets/btcpayserver-admin-password)"

def log_has_string(unit, str):
    return f"journalctl -b --output=cat -u {unit} --grep='{str}'"

def current_run_log_has_string(unit, str):
    """Like log_has_string, but ignores runs of the unit before its last (re)start"""
    invocation = f"$(systemctl show -p InvocationID --value {unit})"
    return f"journalctl -b --output=cat _SYSTEMD_INVOCATION_ID={invocation} --grep='{str}'"

def unit_users(unit):
    """The users that run the processes in the unit's cgroup"""
    cgroup = succeed(f"systemctl show -P ControlGroup {unit}").strip()
    return set(succeed(f"ps -o user:32= -p $(paste -sd, /sys/fs/cgroup{cgroup}/cgroup.procs)").split())

def assert_no_failure(unit):
    """Unit should not have failed since the system is running"""
    machine.fail(log_has_string(unit, "Failed with result"))

def assert_running(unit):
    with machine.nested(f"waiting for unit: {unit}"):
        machine.wait_for_unit(unit)
    assert_no_failure(unit)

def wait_for_lnd_server():
    """Wait until lnd's server has started. lnd answers RPCs before that, and a
    stop or SIGTERM in between can make lnd panic. That exit would fail later
    `assert_no_failure("lnd")` checks. Start lnd first, or this waits until the
    driver's timeout.
    lnd starts its server once its chain has synced. In the test VM, that only
    happens with the blocks that the regtest fixture mines. Elsewhere, lnd never
    starts its server and can't panic this way. Ask the fixture, not
    `enabled_tests`, which changes when a run selects a subset of the tests.
    lnd counts its chain as synced only while the tip is less than two hours
    old, so in an older debug VM, this waits until the timeout after a restart."""
    if test_data.get("num_blocks"):
        machine.wait_until_succeeds("runuser -u operator -- lncli state | grep -q SERVER_ACTIVE")
    else:
        machine.wait_until_succeeds("runuser -u operator -- lncli getinfo")

def lnd_check_permissions(lnd, macaroon, rpc):
    """lnd checks the macaroon for the RPC's permissions. The admin macaroon
    authenticates the check."""
    body = (f"base64 -w0 {macaroon} | jq -Rs --arg rpc {rpc} "
            "'{macaroon: ., fullMethod: $rpc, check_default_perms_from_full_method: true}'")
    curl = ("curl -sS --max-time 30 --cacert /secrets/lnd-cert "
            "-H @<(printf 'Grpc-Metadata-macaroon: %s\\n' "
            f"\"$(xxd -ps -c 99999 {lnd['networkDir']}/admin.macaroon)\") --data-binary @- "
            f"https://{ip('lnd')}:{lnd['restPort']}/v1/macaroon/checkpermissions")
    return succeed_json(f"{body} | runuser -u {lnd['user']} -- bash -c {shlex.quote(curl)}")

def wait_for_open_port(address, port):
    def is_port_open(_):
        status, _ = machine.execute(f"nc -z {address} {port}")
        return status == 0

    with machine.nested(f"Waiting for TCP port {address}:{port}"):
        retry(is_port_open)


def _print_unit_diagnostics(units):
    quoted = " ".join(shlex.quote(unit) for unit in units)
    commands = [
        "systemctl list-jobs --no-legend",
        f"systemctl show -p ActiveState -p SubState -p Result -p Job {quoted}",
    ] + [f"journalctl -u {shlex.quote(unit)} -n 50 --no-pager" for unit in units]
    for command in commands:
        _, out = machine.execute(command, timeout=datetime.timedelta(seconds=10))
        print(f"--- {command} ---\n{out}")


def wait_until(cmd, *, timeout=30, interval=0.2, active_unit=None, debug_units=()):
    """Poll `cmd` until it succeeds, with bounded timeout, fast polling, and optional
    fail-fast unit monitoring. Unlike `machine.wait_until_succeeds`, which polls once
    per second and defaults to a 15-minute timeout, this fails quickly with diagnostics
    if `active_unit` stops/fails with no queued job or when `timeout` elapses."""
    deadline = time.monotonic() + timeout
    units = tuple(debug_units) if debug_units else ((active_unit,) if active_unit is not None else ())
    with machine.nested(f"waiting for success: {cmd}"):
        while True:
            remaining = max(1.0, deadline - time.monotonic())
            status, output = machine.execute(cmd, timeout=datetime.timedelta(seconds=remaining))
            if status == 0:
                return output
            if active_unit is not None:
                state_status, state_out = machine.execute(
                    f"systemctl show -P ActiveState -P Job {shlex.quote(active_unit)}",
                    timeout=datetime.timedelta(seconds=10),
                )
                if state_status == 0:
                    lines = state_out.splitlines()
                    active_state = lines[0].strip() if lines else ""
                    job = lines[1].strip() if len(lines) > 1 else ""
                    if active_state in ("inactive", "failed") and job in ("", "0"):
                        # Recheck once in case `cmd` became true right as the unit exited.
                        status, output = machine.execute(cmd, timeout=datetime.timedelta(seconds=10))
                        if status == 0:
                            return output
                        _print_unit_diagnostics(units)
                        raise AssertionError(
                            f"{active_unit} became {active_state!r} with no queued job while waiting for: {cmd}"
                        )
            if time.monotonic() >= deadline:
                if units:
                    _print_unit_diagnostics(units)
                raise AssertionError(f"timed out after {timeout}s waiting for: {cmd}")
            time.sleep(min(interval, max(0.0, deadline - time.monotonic())))


def ip(name):
    if "netns-isolation" in enabled_tests:
        return test_data["netns"][name]["address"]
    return "127.0.0.1"
