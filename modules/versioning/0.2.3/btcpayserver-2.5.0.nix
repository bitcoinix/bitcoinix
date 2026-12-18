{ config, ... }:

{
  condition = config.services.btcpayserver.enable;
  message = ''
    BTCPay Server is updated to 2.5.0. On-chain payments need one confirmation
    before an invoice settles, also in stores that accepted unconfirmed payments.
    Payjoin and the S3, Azure and Google Cloud storage backends are removed: move
    files in cloud storage to local storage. Lightning connection strings ignore
    `certfilepath` and `allowinsecure`: a store that connects to an external lnd
    over HTTPS with a self-signed certificate must pin it with `certthumbprint`.
    An lnd at an onion address needs a certificate that BTCPay Server trusts. The
    node's own lnd needs no changes.
  '';
}
