{ config, ... }:

let
  inherit (config.services) lnd;
in
{
  condition = lnd.enable;
  message = ''
    `/run/lnd`, which holds the macaroons of `services.lnd.macaroons`, now
    belongs to root and is no longer writable by user `${lnd.user}`. lnd no
    longer sets `$RUNTIME_DIRECTORY`. Change a custom lnd hook or a script that
    wrote there to write to another dir. If your deployment doesn't restart lnd,
    run `systemctl restart lnd` once after it. Each start of lnd first removes
    the symlinks and dirs that lnd could put there earlier, before lnd runs.
    Then each macaroon is replaced.
  '';
}
