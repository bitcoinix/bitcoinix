{ config, ... }:

let
  cfg = config.services.unbeholden-lnurl;
in
{
  condition = cfg.enable && cfg.settings.notifications.ntfy != null && cfg.settings.withdraw != [];
  message = ''
    Unbeholden LNURL 0.7.0 titles the ntfy message for a voucher payout
    "Payment sent" instead of "Voucher claimed", and also sends one when a
    payment fails. Update any ntfy filter or subscription rule that matches the
    old title.
  '';
}
