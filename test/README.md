The [`run-tests.sh`](./run-tests.sh) command is the most convenient and versatile way to run tests.\
It leaves no traces (outside of `/nix/store`) on the host system.

`run-tests.sh` requires Nix with [Flakes](https://wiki.nixos.org/wiki/Flakes).

### Summary
```bash
./run-tests.sh [--scenario|-s <scenario>] [build|vm|debug|container]
```

See the top of [run-tests.sh](../test/run-tests.sh) for complete documentation.\
Test scenarios are defined in [tests.nix](./tests.nix). The Python runner and
execution plan are in [tests.py](./tests.py); test bodies and shared helpers are
in [suite/](./suite/).

### Execution phases

Each scenario shares one machine across its enabled tests. `TEST_PHASES` in
[tests.py](./tests.py) defines the order explicitly, independently of where the
test functions live. The split into files preserves the original execution order.

| Phase | Contract |
| --- | --- |
| `services` | Check services, credentials, and connection URLs. Checks that temporarily alter files or restart services restore them before returning. The existing `stop-electrs` exception leaves electrs stopped to silence mainnet logs. |
| `network-and-hardening` | Check namespace reachability and running services' mounts before the disruptive phase stops bitcoind and its dependents. `netns-forwarding` adds and deletes its own network namespaces, and reloads and restarts `nb-netns-forward` without restarting the namespaced services. `tor-enforce` restarts D-Bus, systemd-resolved and Avahi only in the `torEnforceResolvers` scenario. That scenario runs the `bitcoind` test and then `tor-enforce`, and no test may run after `tor-enforce`, because of the D-Bus restart. |
| `disruptive` | `bitcoind-group-read` restarts bitcoind many times and changes ACLs in its data dir, so it runs only in the `bitcoindGroupRead` scenario, without services that depend on bitcoind. `backups` stops bitcoind and its dependents. `restart-bitcoind` explicitly starts the units it exercises, and removes the onion service key that it adds to bitcoind's network dir; `config-replace` starts each unit before testing its generated config; `clnrest-admin-rune` starts clightning before restarting it with broken admin rune files. `lndconnect-onion-lnd-restart` starts lnd, stops the mount of its socket dir, which stops lnd and tor, leaves a stale REST socket, starts tor without the socket dir and starts tor and lnd again. `lnd-wallet-init` starts lnd on a new data dir, then on the restored original one. `rtl-stops-with-backend` starts RTL and its backends before it stops and terminates each backend, and leaves them running. |
| `post-restart` | `regtest` waits for service readiness and synchronization after the restart checks. `lnd-restart-on-clean-exit` follows synchronization; `lnd-macaroon-revocation` restarts lnd and deletes macaroon root keys; `trustedcoin` checks the plugin's logs. CDK's Lightning and on-chain tests then mine blocks, mint ecash and verify payouts, after the fixture-height checks. The LND scenarios use a Core Lightning peer for ordinary and explicit-route MPP melts, including under netns isolation. |
| `secrets` | Restart `setup-secrets` and check supplied-secret failures after all service checks, because each run temporarily restricts access to the secrets directory. |
| `recovery` | Exercise CDK snapshot restoration and shutdown races after the secrets checks. These tests are enabled by `cdk-mintd-onchain`, which supplies the required secrets and pause wrappers. Recovery deliberately fails `setup-secrets` with a missing seed, then restarts that service to restore access before starting the secrets target. |
| `teardown` | `netns-bridge-restart` restarts and stops `nb-netns-bridge`, which restarts and stops every namespaced service, so it runs after all other built-in tests and leaves those services stopped. |
| `extra` | Tests registered by `test.extraTestScript` run last, in registration order, as before. They must account for the preceding service stops and restarts. |

To add a built-in test, define a descriptive function with `@test("name")` in
the appropriate suite file, add its name to `TEST_PHASES`, and enable it with
`tests.name` in Nix. A missing body, unplanned built-in test, or duplicate name
fails before tests run. Adding a new suite file also requires adding it to
[lib/test-script.nix](./lib/test-script.nix).

Phases order enabled tests; they do not enable prerequisites automatically.
Scenarios must enable the checks they depend on. `run_test("name")` in the
debug REPL runs only that test, leaving prerequisites to the caller.

The suite files are assembled in the NixOS driver's shared Python namespace,
so they can use `machine`, `retry`, `enabled_tests`, `test_data`, and the shared
helpers directly. The driver's lint and type checks still see the entire suite.
Use `succeed_json` for JSON responses and `assert_file_metadata` for ownership,
mode, and file-type checks. Shell predicates remain useful with
`machine.wait_until_succeeds` when polling for readiness. Call
`wait_for_lnd_server` before a test stops, restarts or terminates lnd, or stops
bitcoind while lnd runs. On regtest, lnd can panic when it stops before its
server has started.

### Checks without a VM

On a Mac, use the [macOS build guide](../dev/macos.md) to run builds in an
OrbStack Linux machine (preferred when `orb` is installed) or Docker. Use
`aarch64-linux` instead of `x86_64-linux` in the commands below for an ARM guest.
Evaluation alone can run on macOS with Nix; building Linux outputs needs a Linux
builder. VM scenarios additionally require usable KVM in that environment.

From the repository root:

```bash
# Evaluate configuration contracts without building packages, including on macOS.
nix eval .#checks.x86_64-linux.module-config.testCount

# Build the lightweight checks on Linux (or using a Linux builder).
nix build --no-link .#checks.x86_64-linux.module-config .#checks.x86_64-linux.test-runner \
  .#checks.x86_64-linux.lnd-macaroon-filters

# Compare generated IP/CIDR/endpoint cases with Python and libc parsers.
nix build --no-link .#checks.x86_64-linux.address-parsers

# Check the docs site builder and build the module option list of docs/options.md.
nix build --no-link .#checks.x86_64-linux.docs-tools .#checks.x86_64-linux.docs-options

# Check CVE scan/report behavior without network access or GitHub writes.
nix build --no-link .#checks.x86_64-linux.cve-tools
# Run the same fixtures on any host with Nix, including macOS.
nix shell --inputs-from . nixpkgs#python3 -c python3 test/ci/cve-tests.py test/ci

# Run all linters of lint.nix, or a single one (actionlint, deadnix, shellcheck, statix, zizmor).
./test/run-tests.sh lint
nix build --no-link -L .#checks.x86_64-linux.statix

# Check example pins, release notes, migration notices and tag signing in local repositories.
nix shell --inputs-from . nixpkgs#{bash,cmark,coreutils,git,gnugrep,gnused,gnutar,mdbook,openssh,python3} \
  -c ./test/make-release-test.sh

# Evaluate the flake and run checks for the current supported system.
nix flake check --all-systems
```

[configuration.nix](./configuration.nix) uses `lib.debug.runTests` to check
defaults, module integration, and rejected configurations. Failures report the
case name, expected value, and actual value. These fixtures are independent of
VM scenarios. The REST allowlist cases also run here, rather than waiting for
a VM to report evaluation failures. Migration cases check released errors,
unreleased warnings, rejection of future config versions, and the null opt-out.
They override the internal released-version option to test both sides of release
finalization even after `version.nix` advances.
To check the migration guidance Nix prints for an empty LND RPC host, run
`./test/ci/check-lnd-rpc-error.sh`. CI runs this alongside the module checks
because `builtins.tryEval` discards the error text.

[runner-tests.py](./runner-tests.py) loads the assembled suite and checks test
selection, ordering, registration errors, and interactive dispatch using a
machine stub. Both checks are exposed for `x86_64-linux` and `aarch64-linux`,
and the existing CI `check_flake` job runs them through `nix flake check`.
[lnd-macaroon-filters-tests.py](./lnd-macaroon-filters-tests.py), exposed as the
`lnd-macaroon-filters` check, runs the jq filters of `lnd-create-macaroons` on
valid and malformed `lncli` output.
[ci/cve-tests.py](./ci/cve-tests.py), exposed as the `cve-tools` check, exercises
[ci/cve.py](./ci/cve.py) with local nix and gh stubs: scan failures, whitelist
filtering, and issue reporting.
The same CI job evaluates [ci/scan-node.nix](./ci/scan-node.nix) without building
the node or fetching NVD feeds. The scheduled CVE workflow builds and scans it.
The `deployment_examples` job runs [ci/deployment-examples.sh](./ci/deployment-examples.sh)
(also `./run-tests.sh deploymentExamples`). It builds every deployment example in
[../examples](../examples) with its own tool against the checkout, one step per example:
`examples/flakes` with `nixos-rebuild build --flake` and `examples/colmena` with
`colmena build`. For krops, it checks that `examples/krops/sources.nix` excludes every
symlink in the pinned nixpkgs and in bitcoinix's tracked files, builds the deploy script
of `examples/krops/deploy.nix` and runs [../examples/deploy-krops.sh](../examples/deploy-krops.sh),
which deploys a node to a QEMU VM twice and requires KVM. The examples pin a release and its
`configVersion`; the script locks them to the checkout and uses root `version.nix` for
`configVersion`, retaining unreleased migration warnings.
The `lint` matrix runs one job per linter of [lint.nix](./lint.nix), reported as
`lint (<linter>)`, so a failing linter is visible without opening the logs.
The `ci-workflows` check requires the matrix to list exactly the linters of
`lint.nix`. `nix flake check` runs the linters too. The `lint` and `nixos_search`
jobs run independently, so linting and fast checks can finish while package and
option extraction is still running.
The required `ci_gate` waits for all jobs and validates both successes and expected
skips (see [CI scheduling and caching](#ci-scheduling-and-caching)).
[ci/workflow-tests.py](./ci/workflow-tests.py), exposed as `ci-workflows`, checks
gate failures and driver caching without network access.
Permissions, secrets, namespace isolation, backups, and service restarts still
need the VM tests.

The `signet` and `testnet4` scenarios start the services offline and check the
Bitcoin genesis hash, Core Lightning network, BTCPay credentials and served
Mempool frontend. Run either with `./run-tests.sh -s signet` or
`./run-tests.sh -s testnet4`.

The `i2pLocal` and `i2p` VM scenarios check the I2P SAM handshake on localhost
and from Bitcoin's network namespace. The latter uses a custom bridge address
and SAM port. Both scenarios run in CI and in `./run-tests.sh buildable`.

### Upgrade tests

`./run-tests.sh -s upgrade` and `-s upgrade-switch` start a regtest node on the last release,
upgrade it to the checkout and check that it lost nothing and still works. Before the upgrade,
the node gets a channel between lnd and Core Lightning, payments, open invoices, a BTCPay store
with an on-chain wallet, and API credentials. Afterwards, the secrets, the lnd seed, onion
addresses, node IDs, balances, channels and invoices must be the same. The channel
backups of both Lightning nodes must cover their channels. The old credentials must work, the open
invoices and new ones can be paid, BTCPay can spend from its wallet, and the targets of the onion
services accept connections. All services must run the new packages, keep running and log no
unexpected errors.

- `upgrade` boots the new system from the old system's disk, like `nixos-rebuild boot` and a
  reboot. `upgrade-switch` activates it on the running node, like `nixos-rebuild switch`.
- [last-release.nix](./last-release.nix) pins the release. [upgrade.nix](./upgrade.nix) evaluates
  it with its own modules, packages and nixpkgs, and both systems with the same user config.
- The steps are in [upgrade.py](./upgrade.py), the table of services and their state in
  [upgrade-state.py](./upgrade-state.py). To cover another service, enable it in `upgrade.nix`
  and add its state to the table.
- A change that a release documents, such as a replaced credential, needs an exception in
  `upgrade.py` next to a link to its upgrade note.

In CI, job `upgrade_test` runs both tests on pushes to master and on PRs that change `modules/`,
`pkgs/`, the flake, the release version or the files that these tests use.

### Tutorial
#### Running tests
```bash
# Run the basic set of tests. These tests are also run on the GitHub CI server.
./run-tests.sh

# Run the test for scenario `regtest`.
# The test is run via the Nix build system. Successful runs are cached.
./run-tests.sh -s regtest build
./run-tests.sh -s regtest # Shorthand, equivalent

# To test a single service, use its name as a scenario.
./run-tests.sh -s clightning

# When no scenario is specified, scenario `default` is used.
./run-tests.sh build
```

`-s cdk-mintd` selects the `cdk-mintd-lnd` regtest fixture, including its
Lightning peer and payment tests. Use `cdk-mintd-cln` or `cdk-mintd-onchain`
for the other mint configurations.

#### Debugging
```bash
# Start a shell inside a test VM. No tests are executed.
./run-tests.sh -s bitcoind vm
systemctl status bitcoind

# Run a Python NixOS test shell inside a VM.
# See https://nixos.org/manual/nixos/stable/#ssec-machine-objects for available commands.
./run-tests.sh debug
print(succeed("systemctl status bitcoind"))
run_test("bitcoind")

# Start a shell in a container node. Requires systemd and root privileges.
./run-tests.sh container

# In the container shell: Run command in container (with prefix `c`)
c systemctl status bitcoind

# Explore a single feature
./run-tests.sh -s electrs container

# Run a command in a container.
# The container is deleted afterwards.
./run-tests.sh -s clightning container --run c lightning-cli getinfo

# Define a custom scenario
./run-tests.sh --scenario '{
  services.clightning.enable = true;
  nix-bitcoin.nodeinfo.enable = true;
}' container --run c nodeinfo
```

# Running tests with Flakes

Tests can also be accessed via the bitcoinix flake:

```bash
# Build test
nix build --no-link ..#tests.default

# Run a node in a VM. No tests are executed.
nix run ..#tests.default.vm

# Run a Python test shell inside a VM node
nix run ..#tests.default.run -- --debug

# Run a node in a container. Requires extra-container, systemd and root privileges
nix run ..#tests.default.container
nix run ..#tests.default.containerLegacy # For NixOS with `system.stateVersion` <22.05

# Run a command in a container
nix run ..#tests.default.container -- --run c nodeinfo
nix run ..#tests.default.containerLegacy -- --run c nodeinfo # For NixOS with `system.stateVersion` <22.05
```

## nixos-search CI check

The `nixos_search` job runs [`nixos-search/ci-test.sh`](./nixos-search/ci-test.sh)
to check that `flake-info` can extract the repository's packages and NixOS options.
Both the job and the standalone script configure two binary caches:

- `bitcoinix.cachix.org` provides our `flake-info` build with the offline patches.
- `nixos-search.cachix.org` provides upstream dependencies, including its patched
  Nix, so a missing bitcoinix build does not require compiling Nix and running its
  test suites when those dependencies are cached upstream.

The separate `cache_flake_info` job builds `flake-info` and uploads its closure to
the bitcoinix cache. It runs only on pushes to `master` and is the only job of the
two that has the signing key. It never runs `flake-info`: the binary runs outside
the Nix build sandbox in `nixos_search`, and a secret that any step of a job uses
stays in the runner process for the whole job, so the two must not share a job.
Pull requests read the caches without uploading.

After changing `nixos-search/flake.lock` or the offline patches, the first run may
need to build `flake-info`. A successful master upload lets subsequent runs fetch
that build. To verify the cache after an upload, rerun `nixos_search` on a fresh CI
runner and check that it downloads `flake-info` instead of compiling it.

## CI scheduling and caching

PRs that change only `docs/`, `theme/`, `assets/`, `README.md`, `dev/README.md`
or `book.toml` skip VM scenarios, deployment examples and nixos-search extraction.
Fast checks, including generated-version checks, still run. Changes to any other
path and all pushes to master run the full test workflow. The required `ci_gate`
checks that jobs succeed or are skipped for the expected reason. The
[upgrade tests](#upgrade-tests) run only on master and on PRs that change the paths of
filter `upgrade` in the `changes` job.

The `changes` job uses a commit-pinned `dorny/paths-filter` action with job-scoped
`pull-requests: read` permission. It reads changed paths from the PR files API,
including both sides of renames, without checking out the repository. Empty lists
and lists reaching the API's 3000-file limit conservatively run the full checks.

New commits cancel older test and docs runs for the same PR. Master test runs and
docs deployments are preserved. Docs PRs build their own documentation; the site of
all releases is built for deployment and, with the PR's tooling and without uploading
or deploying, on PRs that change `.github/workflows/docs.yml` or `helper/docs/`.

The VM preparation job evaluates scenarios and checks Cachix for successful test
results. It builds and uploads shared drivers only when a Cachix signing key is
available. Without a key (for example, on fork PRs), each scenario builds its own
dependencies immediately after evaluation, avoiding an unshared prerequisite build.
