#### Operator commands with sudo-rs

With `security.sudo-rs.enable`, the operator user can now run commands as the users in
`nix-bitcoin.operator.allowRunAsUsers`, like with sudo and doas. Before, the rule went
only to sudo and doas, so `lncli` and `lndconnect`, which switch to the lnd user with
`sudo -u`, failed for the operator.
