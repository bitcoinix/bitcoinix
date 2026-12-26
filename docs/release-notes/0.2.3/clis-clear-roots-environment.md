#### Command-line tools no longer pass root's environment to the service user

With the secure-node preset or `security.doas.enable`, `lncli`, `lndconnect` and
`barkd-cli` passed all of root's environment variables to the `lnd` or `barkd` user when
root ran them. `unbeholden-lnurl-vouchers` did the same on every node. A compromised
service could read the variables while the command ran. When root runs these tools,
they now pass on only `PATH` and `TERM`, like `bitcoin-cli` and
`lightning-cli`. To set an option of `lncli` as root, use its flag instead of an
environment variable.
