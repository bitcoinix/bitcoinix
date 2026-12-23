{ config, ... }:

{
  # The krops deployment shell runs the generator locally before deploying
  # (helper/makeShell.nix), even with generateSecrets off on the node.
  condition = config.services.lnd.enable && (config.nix-bitcoin.generateSecrets
    || config.system.activationScripts ? nixBitcoinStopSetupSecrets);
  message = ''
    Secret generation now renews lnd's TLS certificate when it expires within
    30 days or has already expired. It keeps `lnd-key` and writes a new
    self-signed `lnd-cert`. A running lnd restarts. After renewal, update
    clients that pin the whole certificate or its fingerprint.
  '';
}
