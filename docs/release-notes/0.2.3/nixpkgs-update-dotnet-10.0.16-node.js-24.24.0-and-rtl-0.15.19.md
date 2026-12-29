#### nixpkgs update: .NET 10.0.16, Node.js 24.24.0 and RTL 0.15.19

The pinned nixpkgs (nixos-unstable) is updated from `23bf3288` (2026-12-16) to `cdaea047`
(2026-12-24).

BTCPay Server and NBXplorer now run on ASP.NET Core
[10.0.16](https://github.com/dotnet/core/blob/main/release-notes/10.0/10.0.16/10.0.16.md),
updated from 10.0.15. It fixes 23 CVEs. Among those that apply to Linux are denial of service
issues in MVC model binding, JSON deserialization and ASP.NET Core Identity, and an issue in
TLS certificate authentication. BTCPay Server stays at 2.5.0.

RTL, the mempool backend and Orchard now run on Node.js
[24.24.0](https://github.com/nodejs/node/releases/tag/v24.24.0), updated from 24.22.3. It
fixes 4 high, 11 medium and 1 low severity CVEs, mostly in TLS and HTTP/2.

`services.rtl` is updated from 0.15.18 to
[0.15.19](https://github.com/Ride-The-Lightning/RTL/releases/tag/v0.15.19). RTL now
keeps following an lnd invoice through the states between open and settled, so it shows the
payment once it is settled. It has a new Offers tab for lnd 0.22, see
[lnd 0.22.0](lnd-0.22.0.md).

GnuTLS no longer links unbound's library. The CVE scan reported nine CVEs in unbound 1.26.2,
which nodes had only through GnuTLS. bitcoinix doesn't run an unbound daemon.

Systems that take nixpkgs from bitcoinix (`nixpkgs.follows = "bitcoinix/nixpkgs"`, as in the
[flakes example](https://github.com/bitcoinix/bitcoinix/blob/master/examples/flakes/flake.nix)) also get
OpenSSL 3.5.10, curl 8.24.0 and Linux 6.18.71 as the default kernel.
