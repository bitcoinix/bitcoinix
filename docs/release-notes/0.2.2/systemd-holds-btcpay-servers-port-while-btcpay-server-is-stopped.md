#### systemd holds BTCPay Server's port while BTCPay Server is stopped

Without netns-isolation, any local user could take BTCPay Server's port while it was
stopped and collect the admin password with a fake login page. Now systemd holds
`services.btcpayserver.address` and `port` with a socket unit,
`btcpayserver-proxy-*.socket`, and relays each connection to BTCPay Server's unix socket.
So all direct clients share BTCPay Server's rate limits as `127.0.0.1`, unless a reverse
proxy sends `X-Forwarded-For`. bitcoinix patches BTCPay Server for this, so without
bitcoinix's binary cache, the build compiles it. The address must be a numeric IP address
without a zone ID. The first switch to this version leaves the port free for a moment. See
[Upgrading to config version 0.2.2](../../upgrading/0.2.2/systemd-holds-btcpay-servers-port-while-btcpay-server-is-stopped.md).
