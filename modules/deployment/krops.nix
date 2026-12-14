{ lib, ... }:
{
  nix-bitcoin = {
    secretsDir = "/var/src/secrets";
    setupSecrets = true;
  };
  environment.variables.NIX_PATH = lib.mkForce "/var/src";

  # The file syncing step in krops resets the secrets file permissions.
  # So force `setup-secrets.service` to restart on deployment.
  # Stop it at activation start so that it gets restarted at the end.
  system.activationScripts.nixBitcoinStopSetupSecrets = ''
    ${/* Skip this step if systemd is not running, i.e. when booting or in nixos-install */ ""}
    if [[ -e /run/systemd/system ]]; then
      if ! output=$(/run/current-system/systemd/bin/systemctl stop setup-secrets.service --no-block 2>&1); then
        # Ignore if the unit is not loaded, which can happen on the first deployment
        if [[ $output != *setup-secrets.service\ not\ loaded* ]]; then
          echo "$output"
          false
        fi
      fi
    fi
  '';

  # TODO-EXTERNAL:
  # Remove when populate creates /var/src/.populate private to its owner.
  # populate, the file syncing step, creates its state directory /var/src/.populate
  # with the umask of the SSH session. Every user could then read its run records
  # and take a shared lock on its `lock` file, which makes every deployment wait
  # until they release it. bitcoinix's populate (pkgs/krops) creates the directory
  # private and restricts an existing one, but a node may be deployed with another
  # populate. So also restrict the directory to its owner on activation.
  # Keep the lock: a process may hold a shared lock on it while it reads
  # /var/src, and bitcoinix's populate waits for it before it replaces a lock
  # that isn't private.
  system.activationScripts.nixBitcoinRestrictPopulateState = ''
    if [[ $(find /var/src/.populate -maxdepth 0 -type d -perm /077 2>/dev/null) ]]; then
      chmod go= /var/src/.populate
    fi
  '';
}
