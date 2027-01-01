{ config, ... }:

let
  inherit (config.services) btcpayserver clightning;
in
{
  condition = btcpayserver.enable && btcpayserver.lightningBackend == "clightning"
    && clightning.enable && clightning.plugins.clnrest.enable;
  message = ''
    BTCPay Server now connects to Core Lightning through clnrest, with its own
    rune that allows only the methods that BTCPay Server calls. It's no longer in
    group `${clightning.group}`. So a BTCPay plugin or script that runs as user
    `${btcpayserver.user}` and uses lightningd's RPC socket or reads Core
    Lightning's files now fails. clnrest now runs and listens on
    `services.clightning.plugins.clnrest.address` and `port` (127.0.0.1:3010 by
    default). See docs/service/btcpayserver.md, "Lightning backend".
  '';
}
