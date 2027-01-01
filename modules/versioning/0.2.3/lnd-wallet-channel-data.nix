{ config, ... }:

{
  # The data dir can't be inspected at evaluation time, so notify all lnd users
  condition = config.services.lnd.enable;
  message = ''
    lnd no longer creates a new seed and wallet when both are missing, but its data dir
    still has a channel.db, channel.sqlite or channel.backup. It stops with an error
    instead. A node with its wallet.db isn't affected. Otherwise, follow
    the upgrade notes before you restore a seed, or you can lose funds.
  '';
}
