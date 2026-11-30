#### Other package updates

The nixpkgs update also brings these updates to nodes whose system uses bitcoinix's
nixpkgs. nginx 1.30.8 fixes CVE-2026-132779, excessive CPU use with the `ssl_early_data`
directive. bitcoinix doesn't set it; check your own nginx configuration. rsync 3.5.2
fixes CVE-2026-119741, a denial of service against an rsync sender, such as a public
rsync daemon. The security fix of OpenSSH 10.6p2 concerns only systems with musl and
without PAM, not NixOS.
