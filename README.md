<p align="center">
  <a href="https://bitcoinix.net">
    <img
      width="480"
      src="assets/logo-text.png"
      alt="bitcoinix logo">
  </a>
</p>
<br/>
<p align="center">
  <a href="https://github.com/bitcoinix/bitcoinix/actions/workflows/test.yml?query=branch%3Amaster+event%3Apush"><img src="https://img.shields.io/github/actions/workflow/status/bitcoinix/bitcoinix/test.yml?branch=master&amp;event=push&amp;label=tests" alt="Tests on master"></a>
  <a href="https://github.com/bitcoinix/bitcoinix/tags"><img src="https://img.shields.io/github/v/tag/bitcoinix/bitcoinix?filter=v*&amp;sort=semver&amp;label=release" alt="Latest release"></a>
  <a href="https://docs.bitcoinix.net"><img src="https://img.shields.io/badge/docs-docs.bitcoinix.net-blue" alt="Documentation"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/bitcoinix/bitcoinix" alt="License: MIT"></a>
  <img src="https://img.shields.io/badge/platform-x86__64--linux%20%7C%20aarch64--linux-lightgrey" alt="Platforms: x86_64-linux, aarch64-linux">
</p>
<br/>

**bitcoinix** is a collection of Nix packages and NixOS modules for easily installing
**full-featured Bitcoin nodes** with an emphasis on **security**.

It is a community fork of [nix-bitcoin](https://github.com/fort-nix/nix-bitcoin), which was
archived in August 2026. bitcoinix is a community initiative to keep the project maintained
and to continue its development.

* **Original project:** [fort-nix/nix-bitcoin](https://github.com/fort-nix/nix-bitcoin)
* **Historical documentation and releases up to v0.0.139:** see the archived
  [fort-nix/nix-bitcoin](https://github.com/fort-nix/nix-bitcoin) repository.
  The state of the original repository at the time of forking is tagged `forked` in this repository.

Overview
---
bitcoinix can be used for personal or merchant wallets, public infrastructure or
for Bitcoin application backends. In all cases, the aim is to provide security and
privacy by default. bitcoinix is used in production today.

bitcoinix nodes can be deployed on dedicated hardware, virtual machines or containers.
The Nix packages and NixOS modules can be used independently and combined freely.

bitcoinix is built on top of Nix and [NixOS](https://nixos.org/) which provide powerful abstractions to keep it highly customizable and
maintainable. Testament to this are its robust security features and its potent test framework. However,
running bitcoinix does not require any previous experience with the Nix ecosystem.

> [!WARNING]
> Note that the NixOS option namespace is still `nix-bitcoin.*` (e.g. `nix-bitcoin.configVersion`).
> It is kept to not break existing configurations.

Project direction
---
* **Upstream first:** Most packages should move upstream to [nixpkgs](https://github.com/NixOS/nixpkgs).
  Ideally, bitcoinix serves solely as a collection of securely cooperating service modules
  (see [issue #7](https://github.com/bitcoinix/bitcoinix/issues/7)).
* **New services:** To request support for a new project or package, please open an issue or PR
  so that its addition can be discussed.
* **No inactive projects:** Projects with a long-term lack of activity, maintenance or development
  are not added. Existing unmaintained projects are removed or migrated to active forks
  (e.g. [PR #1](https://github.com/bitcoinix/bitcoinix/pull/1)).
* **`master` is unstable (for now):** `master` sees a faster pace of changes for a while, so treat it as
  *bitcoinix unstable*. All tests pass before a change is merged, but not every issue may be caught.
  Please report bugs, patches are always welcome.
* **Package base:** The single `nixpkgs` input tracks `nixos-unstable`. Flake deployments use
  bitcoinix's locked unstable packages by default. See
  [Unstable NixOS base](docs/upgrading/0.2.0.md#unstable-nixos-base) for the system input and
  [Service package selection](docs/upgrading/0.2.0.md#service-package-selection) for caller-controlled pins.
* **Deployment examples:** [`examples/flakes`](examples/flakes/flake.nix) (`nixos-rebuild`) and
  [`examples/colmena`](examples/colmena/README.md) show how to deploy a node. CI builds them on code-changing
  pull requests and pushes to `master`; documentation-only PRs skip these builds.
  Contributions for other tools are welcome.

Get started
---
- See the [examples](examples/README.md) for an overview of all features.
- To set up a new node from scratch, see the [installation instructions](https://docs.bitcoinix.net/install.html).
- To add bitcoinix to an existing NixOS configuration, see [importable-configuration.nix](examples/importable-configuration.nix)
  and the [Flake example](examples/flakes/flake.nix).

Raw service configuration (`extraConfig`)
---
Prefer the dedicated NixOS options provided by bitcoinix. User-supplied settings in
`extraConfig` are **unsupported**, and you take full responsibility for their
correctness, security and compatibility with bitcoinix. They may override managed
settings or bypass security checks; successful evaluation does not mean they are safe.
This also applies to configuration files loaded through raw settings such as
Bitcoin Core's `includeconf`.

bitcoinix emits an evaluation warning for non-empty `extraConfig` on enabled
services. Built-in presets and plugins can also populate these options; the
responsibility notice applies to settings you supply yourself.
See [customizing your configuration](docs/configuration.md#raw-service-configuration-extraconfig).

Docs
---
The documentation at [docs.bitcoinix.net](https://docs.bitcoinix.net) describes the latest release.
For changes on `master`, see [docs/](docs/).

<!-- TODO-EXTERNAL: -->
<!-- Change query to `nix-bitcoin` when upstream search has been fixed -->
* [NixOS options search](https://search.nixos.org/flakes?channel=unstable&sort=relevance&type=options&query=bitcoin)
* [Hardware requirements](https://docs.bitcoinix.net/hardware.html)
* [Installation](https://docs.bitcoinix.net/install.html)
* [Configuration and maintenance](https://docs.bitcoinix.net/configuration.html)
* [Upgrading](https://docs.bitcoinix.net/upgrading.html)
* [Release notes](docs/release-notes.md) (includes upcoming changes)
* [Using services](https://docs.bitcoinix.net/services.html)
* [FAQ](https://docs.bitcoinix.net/faq.html)

Features
---
A [configuration preset](modules/presets/secure-node.nix) for setting up a secure node
* All applications use Tor for outbound connections and support accepting inbound connections via onion services.

NixOS modules ([src](modules/modules.nix))
* Application services
  * [Bitcoin Core](https://github.com/bitcoin/bitcoin) (`services.bitcoind`)
  * [Core Lightning (CLN)](https://github.com/ElementsProject/lightning) with support for announcing an onion service
    (`services.clightning`) and [database replication](docs/service/clightning.md#core-lightning-database-replication).\
    Available plugins:
    * [CLBOSS](https://github.com/ksedgwic/clboss): automated Core Lightning node manager
    * [clnrest](https://docs.corelightning.org/docs/rest): REST API and WebSocket notifications for Core Lightning
    * [currencyrate](https://github.com/ElementsProject/lightning/tree/master/plugins/currencyrate-plugin): currency converter
    * [feeadjuster](https://github.com/lightningd/plugins/tree/master/feeadjuster): automatically adjusts channel fees to keep channels balanced
    * [monitor](https://github.com/lightningd/plugins/tree/master/monitor): helps you analyze the health of your peers and channels
    * [rebalance](https://github.com/lightningd/plugins/tree/master/rebalance): keeps your channels balanced
    * [trustedcoin](https://github.com/nbd-wtf/trustedcoin) ([experimental](docs/service/clightning.md#trustedcoin)): replaces bitcoind with trusted public explorers
    * [zmq](https://github.com/lightningd/plugins/tree/master/cl-zmq): publishes notifications via ZeroMQ to configured endpoints
  * [LND](https://github.com/lightningnetwork/lnd) with support for announcing an onion service and [static channel backups](https://github.com/lightningnetwork/lnd/blob/master/docs/recovery.md)
    * [charge-lnd](https://github.com/accumulator/charge-lnd): policy-based channel fee manager
  * [lndconnect](https://github.com/LN-Zap/lndconnect): connect your wallet to LND or
    Core Lightning [via WireGuard](./docs/service/zeus.md#connect-via-wireguard) or
    [Tor](./docs/service/zeus.md#connect-via-tor)
  * [Ride The Lightning (RTL)](https://github.com/Ride-The-Lightning/RTL): web interface for LND and Core Lightning
  * [mempool](https://github.com/mempool/mempool): Bitcoin visualizer, explorer, and API service
  * [CDK Mintd](https://github.com/cashubtc/cdk): Cashu mint with LND or Core Lightning and optional on-chain payments
  * [Orchard](https://orchard.space): web dashboard and management for the local Cashu mint
  * [Unbeholden LNURL](https://github.com/unbeholdendev/unbeholden-lnurl): Lightning Addresses, vouchers, a payments API, notifications, webhooks and Nostr zaps for LND or Core Lightning
  * [Unbeholden Wallet](https://github.com/unbeholdendev/unbeholden-wallet): watch-only wallet in the browser that signs on an air-gapped device
  * [electrs](https://github.com/romanz/electrs): Electrum server
  * [Fulcrum](https://github.com/cculianu/Fulcrum): Electrum server (see [the module](modules/fulcrum.nix) for a comparison with electrs)
  * [rbitcoin](https://github.com/rbitcoin-org/rbitcoin) ([experimental](docs/service/rbitcoin.md)): Bitcoin full node in Rust with a built-in Electrum server, usable as mempool's node instead of bitcoind
  * [rbitcoin.space](https://github.com/smolcars/rbitcoin-space) ([experimental](docs/service/rbitcoin-space.md)): block explorer for rbitcoin with a live mempool, mining pages and an Esplora-compatible API
  * [BTCPay Server](https://github.com/btcpayserver/btcpayserver)
  * [Bark](https://gitlab.com/ark-bitcoin/bark): wallet daemon with a REST API for [Ark](https://docs.second.tech), off-chain payments with a unilateral on-chain exit ([docs](docs/service/barkd.md))
  * [Bitcoin Hardware Wallet Interface (HWI)](https://github.com/bitcoin-core/HWI)
* Helper
  * [netns-isolation](modules/netns-isolation.nix): isolates applications at the network level via network namespaces
  * [nodeinfo](modules/nodeinfo.nix): script which prints info about the node's services
  * [backups](modules/backups.nix): duplicity backups of selected node data, with configurable extra files
  * [operator](modules/operator.nix): configures a non-root user who has access to client tools (e.g. `bitcoin-cli`, `lightning-cli`)

Security
---
bitcoinix aims to achieve a high degree of security by building on the following principles:

* **Simplicity:** Only services enabled in `configuration.nix` and their dependencies are installed, support for [doas](https://github.com/Duncaen/OpenDoas) ([sudo alternative](https://lobste.rs/s/efsvqu/heap_based_buffer_overflow_sudo_cve_2021#c_c6fcfa)), code is continuously reviewed and refined.
* **Integrity:** The Nix package manager guarantees that all dependencies are exactly specified, packages can be built from source to reduce reliance on binary caches, release tags are signed with maintainer SSH keys and verified by `helper/fetch-release.sh` (see [SECURITY.md](SECURITY.md)), upstream packages are cryptographically verified where possible, we use this software ourselves.
* **Principle of Least Privilege:** Services operate with the minimum necessary privileges; they each have their own user and are restricted further with [systemd features](pkgs/lib.nix), [RPC whitelisting](modules/bitcoind-rpc-public-whitelist.nix) and [netns-isolation](modules/netns-isolation.nix). There's a non-root user *operator* to interact with the various services.
* **Defense-in-depth:** bitcoinix provides an optional [kernel and system hardening preset](modules/presets/hardened-extended.nix), services are confined through discretionary access control, Linux namespaces, [D-Bus firewall](modules/security.nix) and seccomp-bpf with continuous improvements.

Note that if the machine you're deploying *from* is insecure, there is nothing bitcoinix can do to protect itself.

There is no security fund. The project relies on responsible vulnerability reports and on the
good faith of the community.
See [SECURITY.md](SECURITY.md) for how to report a vulnerability and for past reports.

Developing
---
See [dev/README](./dev/README.md), including
[building Linux targets from macOS with OrbStack or Docker](./dev/macos.md).

Troubleshooting
---
If you are having problems with bitcoinix, check the [FAQ](https://docs.bitcoinix.net/faq.html) or
[submit an issue](https://github.com/bitcoinix/bitcoinix/issues).\
We are always happy to help.
