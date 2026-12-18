#### Secrets dir must be a path of safe characters

`nix-bitcoin.secretsDir` must now be a plain string, not a Nix path value, an interpolated
path or a path in the Nix store. It must be an absolute path of only the characters `A-Z`,
`a-z`, `0-9`, `.`, `_`, `/`, `+` and `-`, without `.` or `..` parts, `//` or a trailing `/`.
For any other value, an assertion fails evaluation. Modules use the dir unquoted in shell
scripts and systemd settings. Before, a space in it broke services like bitcoind and lnd,
and a `%` changed the path in systemd settings. A plain string names the dir on the node.
An interpolated path, like `"${./secrets}"`, copies the dir into the world-readable Nix
store when the config is evaluated, and a path inside a flake is in the store already. See
[Upgrading to config version 0.2.3](../../upgrading/0.2.3/secrets-dir-safe-characters.md).
