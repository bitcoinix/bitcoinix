{ config, ... }:

{
  condition = config.services.charge-lnd.enable;
  message = ''
    charge-lnd no longer starts lnd, so that a run during a deployment can't
    start lnd with its old config. While lnd is stopped, a run from
    `charge-lnd.timer` or `systemctl start charge-lnd` now fails, and charge-lnd
    runs again at the next tick of the timer. To apply the policies sooner,
    start lnd first, then run `systemctl start charge-lnd`.
  '';
}
