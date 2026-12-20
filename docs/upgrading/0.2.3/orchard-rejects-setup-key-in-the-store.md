#### Orchard rejects a setup key in the Nix store or through environment.etc

`services.orchard.setupKeyFile` must now be the path of a runtime file, as a string. A
string with store context like `"${./setup-key}"`, a path in the store, also below a NixOS
link like `/run/current-system`, `/run/booted-system`, `/etc/static` or a profile or GC
root in `/nix/var/nix`, and a path through an `environment.etc` entry, whatever its source
or `mode`, now fail evaluation. An entry with a `text`, a Nix path or a store source keeps
the key in the store.

Every local user could read a setup key in the store. It stays there until you delete
the system generations that use it and collect the garbage. While Orchard has no account,
the key lets anyone who reaches its web interface, also every local user, create the first
admin account. That account can change the mint's metadata and fees and rotate its
keysets. Once an account exists, Orchard refuses the key, until its user database is
empty again, for example if you start over with an empty
`services.orchard.dataDir`.

If the key was in the store, use a new key unless you trust every local user. In the
change that moves the key, remove every `environment.etc` entry that reads or holds it,
since an entry with a Nix path as its source copies its file into the store at each
evaluation. Leave an entry that makes the secrets dir or a dir above it, like
`environment.etc."nix-bitcoin-secrets"`, since other services read their secrets there
too, and move the key to its own file, as below.

If no `environment.etc` entry makes the default file or a dir above it, you can remove
`setupKeyFile` to use that file, `orchard-setup-key` in the [secrets dir](../../configuration.md#secrets-dir).
bitcoinix generates a key there if it generates your other secrets and the file doesn't
exist yet. It keeps a key that's already in that file, so if you copied the key from
there, write a new key to it first. Without secret generation, write a new key to that
file yourself, as for your other secrets.

If an `environment.etc` entry made the default file itself, like
`environment.etc."nix-bitcoin-secrets/orchard-setup-key"`, don't use the default file.
Removing the entry leaves the units unchanged, so the switch deletes the file, but it
doesn't run setup-secrets or restart Orchard, and without secret generation setup-secrets
then fails. Install a new key in a new persistent file instead, as below, and remove the
entry. bitcoinix then no longer needs the default file.

To install a key in a new persistent file outside `/etc`, `/run`, the store and
`nix-bitcoin.secretsDir` that only the service user can read, run this, set
`setupKeyFile` to the file's path, as a string, and remove the `environment.etc` entry,
unless it makes the secrets dir or a dir above it:

```bash
install -o orchard -g orchard -m 400 <key> <file>
```

If you changed `services.orchard.user` or `group`, use these instead. The new path makes
the switch restart Orchard. Orchard reads the key at each start, so a file in `/run` works
only if a secrets tool like agenix makes it at each boot. After you replace the key in the
file that `setupKeyFile` names, restart Orchard with `systemctl restart orchard`. If a
secrets tool makes the file, put the new key in the tool's source, or the tool brings back
the old one. Keep the file out of dirs that the service's sandbox hides, like `/home`,
`/root`, `/run/user` and `/tmp`, where the service can't read it. If `readlink -f <file>`
prints a path in `/nix/store`, the key is in the store too, so move it the same way.

If an account that you didn't make exists, someone may have used the key. Then keep the
new key outside `services.orchard.dataDir`. Once the new key is in place, stop the mint and
Orchard with `systemctl stop cdk-mintd`, empty `services.orchard.dataDir`, start them with
`systemctl start cdk-mintd`, make your account with the new key right away, and check that
it's the only one. Orchard stops with the mint, and the mint starts Orchard again, so
stopping only Orchard isn't enough.
