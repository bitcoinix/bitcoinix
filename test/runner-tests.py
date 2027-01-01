"""Exercise the assembled suite's runner without starting a VM."""

from contextlib import nullcontext, redirect_stdout
import io
from pathlib import Path
import re
import sys
import unittest


suite_path = Path(sys.argv.pop(1))
suite = compile(suite_path.read_text(), str(suite_path), "exec")
upgrade_test = Path(sys.argv.pop(1)).read_text()


class MachineStub:
    def __init__(self):
        self.connected = False
        self.execute_handler = None
        self.executed = []

    def connect(self):
        self.connected = True

    def nested(self, message):
        return nullcontext()

    def execute(self, command, timeout=None):
        self.executed.append((command, timeout))
        if self.execute_handler is None:
            raise AssertionError(f"Unexpected execute call: {command}")
        return self.execute_handler(command, timeout)


class UpgradeTests(unittest.TestCase):
    def test_log_errors(self):
        context = {"re": re}
        exec(upgrade_test, context)
        errors = [
            "[3277] ERROR:  relation \"wallets\" does not exist at character 25",
            "Dec 29 16:15:18.532 [err] Reading config failed--see warnings above.",
            "2026-12-29T16:15:18Z [error] Failed to write the block index",
            "2026-12-29T16:15:18Z Error: Unable to bind to 127.0.0.1:18443",
            "2026-12-29 16:15:18.532 [ERR] LNWL: unable to query estimator",
            "2026-12-29T16:15:18.532Z **BROKEN** lightningd: a bug",
            "fail: NBXplorer.Indexer.BTC: Unhandled exception in the indexer",
            "crit: PayServer: a bug",
            "fail: PayServer:      BTC: NBXplorer error `Internal Server Error`",
            "[ERR] RPCS: [/lnrpc.Lightning/OpenChannel]: rpc error: code = Unavailable desc = transport is closing",
            "lnd.service: Failed with result 'exit-code'.",
        ]
        others = [
            "[3277] LOG:  database system is ready to accept connections",
            "Dec 29 16:15:18.532 [notice] Bootstrapped 0% (starting): Starting",
            "2026-12-29 16:15:18.532 [ERR] SRVR: Unable to retrieve initial bootstrap peers: no addresses found",
            "[ERR] RPCS: error reading message: websocket: close 1006 (abnormal closure): unexpected EOF",
            "[ERR] RPCS: WS: error writing message to upstream http server: io: read/write on closed pipe",
        ]
        self.assertEqual(context["unexpected_errors"]("\n".join(errors + others)), errors)
        # The colours of .NET
        coloured = "\x1b[41m\x1b[30mfail\x1b[39m\x1b[22m\x1b[49m: A[0]\n\x1b[41m\x1b[1m\x1b[37mcrit\x1b[0m: B[0]"
        self.assertEqual(context["unexpected_errors"](coloured), ["fail: A[0]", "crit: B[0]"])


class RunnerTests(unittest.TestCase):
    def setUp(self):
        self.machine = MachineStub()
        self.context = {
            "machine": self.machine,
            "enabled_tests": set(),
            "test_data": {},
        }
        exec(suite, self.context)
        self.calls = []
        # Reverse registration order to ensure file order cannot reorder tests.
        self.context["tests"] = {
            name: lambda name=name: self.calls.append(name)
            for name in reversed(self.context["tests"])
        }

    def test_phase_order_preserves_service_dependencies(self):
        expected = [
            "electrs", "stop-electrs", "netns-isolation", "tor-enforce", "hardening-ro-paths",
            "backups", "restart-bitcoind", "config-replace", "clnrest-admin-rune", "tor-socks-proxy",
            "regtest", "lnd-restart-on-clean-exit", "lnd-macaroon-revocation",
            "trustedcoin", "cdk-mintd-lightning", "cdk-mintd-onchain", "setup-secrets",
            "setup-secrets-supplied", "cdk-mintd-backup", "cdk-mintd-backup-shutdown",
            "netns-bridge-restart",
        ]
        self.context["enabled_tests"] = set(expected)
        self.context["nb_run_tests"]()
        self.assertTrue(self.machine.connected)
        self.assertEqual(self.calls, expected)

    def test_unknown_test_fails_before_connecting(self):
        self.context["enabled_tests"] = {"unknown"}
        with self.assertRaisesRegex(RuntimeError, "enabled but not defined.*unknown"):
            self.context["nb_run_tests"]()
        self.assertFalse(self.machine.connected)
        self.assertEqual(self.calls, [])

    def test_selection_skips_disabled_tests(self):
        self.context["enabled_tests"] = {"bitcoind"}
        self.context["nb_run_tests"]()
        self.assertEqual(self.calls, ["bitcoind"])

    def test_custom_tests_follow_builtins_in_registration_order(self):
        for name in ["custom-z", "custom-a", "custom-disabled"]:
            self.context["test"](name)(lambda name=name: self.calls.append(name))
        self.context["enabled_tests"] = {"custom-z", "custom-a", "backups"}
        self.context["nb_run_tests"]()
        self.assertEqual(self.calls, ["backups", "custom-z", "custom-a"])

    def test_duplicate_registration_is_rejected(self):
        with self.assertRaisesRegex(RuntimeError, "Duplicate test: bitcoind"):
            self.context["test"]("bitcoind")(lambda: None)

    def test_missing_body_is_rejected_even_when_disabled(self):
        del self.context["tests"]["backups"]
        with self.assertRaisesRegex(RuntimeError, "undefined=\\['backups'\\]"):
            self.context["validate_test_plan"]()

    def test_new_builtin_requires_a_place_in_the_plan(self):
        self.context["test"]("new-builtin")(lambda: None)
        with self.assertRaisesRegex(RuntimeError, "unplanned=\\['new-builtin'\\]"):
            self.context["validate_test_plan"]()

    def test_duplicate_plan_entry_is_rejected(self):
        self.context["TEST_PHASES"] += (("duplicate", ("bitcoind",)),)
        with self.assertRaisesRegex(RuntimeError, "Duplicate test in TEST_PHASES"):
            self.context["validate_test_plan"]()

    def test_interactive_run_can_select_a_disabled_test(self):
        self.context["run_test"]("bitcoind")
        self.assertEqual(self.calls, ["bitcoind"])

    def test_wait_until_returns_output_on_success(self):
        attempts = iter([(1, ""), (1, ""), (0, "ready\n")])
        self.machine.execute_handler = lambda cmd, timeout: next(attempts)
        out = self.context["wait_until"]("check-ready", timeout=5, interval=0)
        self.assertEqual(out, "ready\n")
        self.assertEqual(len(self.machine.executed), 3)

    def test_wait_until_fails_fast_when_active_unit_stops(self):
        def handler(cmd, timeout):
            if cmd == "test -d /stage/.next":
                return (1, "")
            if cmd == "systemctl show -P ActiveState -P Job cdk-mintd-backup":
                return (0, "failed\n\n")
            return (0, f"diag:{cmd}\n")

        self.machine.execute_handler = handler
        buf = io.StringIO()
        with redirect_stdout(buf):
            with self.assertRaisesRegex(AssertionError, "cdk-mintd-backup became 'failed' with no queued job"):
                self.context["wait_until"](
                    "test -d /stage/.next",
                    timeout=60,
                    interval=0,
                    active_unit="cdk-mintd-backup",
                    debug_units=("cdk-mintd-backup", "cdk-mintd"),
                )
        self.assertIn("journalctl -u cdk-mintd-backup", buf.getvalue())
        self.assertIn("journalctl -u cdk-mintd", buf.getvalue())

    def test_wait_until_rechecks_when_active_unit_exits(self):
        checks = iter([(1, ""), (0, "ok\n")])

        def handler(cmd, timeout):
            if cmd == "test -d /stage/.next":
                return next(checks)
            if cmd == "systemctl show -P ActiveState -P Job cdk-mintd-backup":
                return (0, "inactive\n0\n")
            raise AssertionError(f"Unexpected command: {cmd}")

        self.machine.execute_handler = handler
        out = self.context["wait_until"](
            "test -d /stage/.next",
            timeout=5,
            interval=0,
            active_unit="cdk-mintd-backup",
        )
        self.assertEqual(out, "ok\n")

    def test_wait_until_waits_while_active_unit_has_queued_job(self):
        checks = iter([(1, ""), (0, "done\n")])

        def handler(cmd, timeout):
            if cmd == "test -d /stage/.next":
                return next(checks)
            if cmd == "systemctl show -P ActiveState -P Job cdk-mintd-backup":
                return (0, "inactive\n42\n")
            raise AssertionError(f"Unexpected command: {cmd}")

        self.machine.execute_handler = handler
        out = self.context["wait_until"](
            "test -d /stage/.next",
            timeout=5,
            interval=0,
            active_unit="cdk-mintd-backup",
        )
        self.assertEqual(out, "done\n")

    def test_wait_until_times_out_with_diagnostics(self):
        def handler(cmd, timeout):
            if cmd == "never-ready":
                return (1, "")
            return (0, f"diag:{cmd}\n")

        self.machine.execute_handler = handler
        buf = io.StringIO()
        with redirect_stdout(buf):
            with self.assertRaisesRegex(AssertionError, "timed out after 0s waiting for: never-ready"):
                self.context["wait_until"](
                    "never-ready",
                    timeout=0,
                    interval=0,
                    debug_units=("cdk-mintd",),
                )
        self.assertIn("systemctl list-jobs --no-legend", buf.getvalue())
        self.assertIn("journalctl -u cdk-mintd", buf.getvalue())


if __name__ == "__main__":
    unittest.main()
