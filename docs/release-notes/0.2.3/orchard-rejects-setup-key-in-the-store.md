#### Orchard rejects a setup key in the Nix store or through environment.etc

`services.orchard.setupKeyFile` must now be the path of a runtime file, as a string.
A string with store context like `"${./setup-key}"`, a path in the store, also below a
NixOS link like `/run/current-system`, and a path through an `environment.etc` entry fail
evaluation. Every local user could read a setup key in the store, and while Orchard has
no account, create the first admin account with it. See
[Upgrading to config version 0.2.3](../../upgrading/0.2.3/orchard-rejects-setup-key-in-the-store.md).
