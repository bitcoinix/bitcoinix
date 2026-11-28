#### dhcpcd 10.5.2

The nixpkgs update brings dhcpcd 10.5.2, the default DHCP client of NixOS, which
fixes CVE-2026-56113, CVE-2026-56114, CVE-2026-56116 and CVE-2026-56117. Nodes
whose system uses bitcoinix's nixpkgs, like the deployment examples, get it with
this release; other nodes get it once their own nixpkgs has it.
See [Upgrading to config version 0.2.1](../../upgrading/0.2.1/dhcpcd-control-socket.md).
