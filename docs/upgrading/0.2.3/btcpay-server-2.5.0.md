#### BTCPay Server 2.5.0

BTCPay Server 2.5.0 removes features and changes how invoices settle. Before you deploy,
check whether your stores use them:

- On-chain payments need at least one confirmation before an invoice settles, also in
  stores that accepted unconfirmed payments.
- Payjoin sending and receiving is removed, including its settings and API options.
- The Amazon S3, Azure Blob Storage and Google Cloud Storage backends are removed. BTCPay
  Server stores uploads locally. Move the files from cloud storage to local storage.
- Checkout no longer bundles non-English translations, and the checkout page has no
  language selector. Download the language packs that merchants need under
  **Server Settings > Translations** before you set the storefront language in the store
  settings, which accept only installed languages. Update installed packs after the
  upgrade.
- Lightning connection strings ignore `certfilepath` and `allowinsecure`. A store that
  connects to an external lnd over HTTPS with a self-signed certificate must pin it with
  `certthumbprint`, the certificate's SHA-256 fingerprint. Only a server admin can set it.
  BTCPay Server doesn't accept `certthumbprint` for onion addresses and checks their
  certificates as usual, so it can't connect to an lnd at an onion address that uses a
  self-signed certificate.

bitcoinix pins the certificate of the node's own lnd for `lightningBackend = "lnd"`, so
this connection needs no changes. BTCPay Server restarts when lnd starts with another
certificate. The deployment restarts lnd once.
