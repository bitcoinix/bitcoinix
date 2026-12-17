#### systemd holds BTCPay Server's port while BTCPay Server is stopped

Without netns-isolation, systemd now holds `services.btcpayserver.address` and `port`
with a socket unit, `btcpayserver-proxy-*.socket`. The address must be a numeric IP
address without a zone ID. A host name like `localhost` now fails evaluation. In
the SSH tunnel, use the address and port that systemd holds, by default `127.0.0.1:23000`.

The first switch to this version stops BTCPay Server before it starts the socket unit, so
another local user could take the port in between. To avoid this, deploy with
`nixos-rebuild boot` and reboot. Then check that
`systemctl list-units --all 'btcpayserver-proxy-*.socket'` shows the socket unit active.

With krops, `deploy` always switches. To deploy with `boot`, add `operation = "boot";` to
the `writeDeploy` arguments in `krops/deploy.nix`, deploy, reboot the node, and run the check
above. Then remove the line again, so that later deployments switch.
