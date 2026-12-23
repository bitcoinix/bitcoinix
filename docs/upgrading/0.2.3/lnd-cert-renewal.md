#### LND certificate renewal

With `nix-bitcoin.generateSecrets` or the krops deployment shell, a deployment
can now renew `lnd-cert` up to 30 days before expiry and restart lnd. If you
supply a CA-signed certificate to the generator, replace it before this window
or the generator will issue a self-signed one.

After renewal, update your own clients, such as wallets on other devices, that pin
the certificate or its fingerprint with the new `lnd-cert` from the node's secrets
directory. The bitcoinix services on the node need no change, and public key pins
stay valid. See [LND TLS certificate renewal](../../service/lnd.md#tls-certificate-renewal).
