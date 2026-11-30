#### Core Lightning wallet setting is world-readable

bitcoinix writes `services.clightning.wallet` into clightning's config file in the Nix
store, which every local user can read. The option's description now says so. If your
setting holds a PostgreSQL connection string with a password, change that password and
use a connection that doesn't put it in the setting.
