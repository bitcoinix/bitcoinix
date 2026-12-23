#### LND certificate renewal

Secret generation now renews lnd's TLS certificate in the last 30 days of its
validity or after expiry, keeping the key. Before, lnd tried to replace the
expired certificate and key on startup and failed because it can't write to
the secrets directory. See
[Upgrading to config version 0.2.3](../../upgrading/0.2.3/lnd-cert-renewal.md).
