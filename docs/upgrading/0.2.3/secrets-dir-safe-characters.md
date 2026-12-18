#### Secrets dir must be a path of safe characters

`nix-bitcoin.secretsDir` must now be a plain string, not a Nix path value, an interpolated
path or a path in the Nix store. It must be an absolute path of only the characters `A-Z`,
`a-z`, `0-9`, `.`, `_`, `/`, `+` and `-`, without `.` or `..` parts, `//` or a trailing `/`.
For any other value, an assertion fails evaluation. Modules use the dir unquoted in shell
scripts and systemd settings, where a space or `%`, for example, changes the path. The
default, `/etc/nix-bitcoin-secrets`, and `/var/src/secrets` of the krops deployment are
valid.

First check whether your dir only needs another spelling. If it differs from an allowed
path only by `.` parts, `//` or a trailing `/`, write the same dir without them, and keep a
symlink that a tool manages, like `/run/agenix`, in the path. Set `nix-bitcoin.secretsDir`
to that spelling, and change the options that name a file under the old spelling, as in
step 3 below. Then deploy. It's the same dir, so don't copy or delete anything. A path with
`..` parts can name different dirs for different programs after a symlink: the shell and
`cp` resolve `..` from the symlink's target, while lnd drops the part before `..`. Move
such a dir as below, and copy the dir that holds the files the services actually use.

Otherwise move your secrets to a new valid path, like `/var/lib/nix-bitcoin-secrets`:

1. As root, copy the dir to a path that doesn't exist yet and is outside the old dir, with
   `cp -aLT -- '<old dir>' /var/lib/nix-bitcoin-secrets`. This keeps the owners and modes of
   the files, and `-L` copies the files that symlinks point to, also when the old dir itself
   is a symlink. Put the old dir in single quotes, with each `'` in it written as `'\''`.
   Into an existing dir, `cp` would overwrite its files.
2. Check that the secret files, like `lnd-wallet-password`, are directly in
   `/var/lib/nix-bitcoin-secrets`.
3. Set `nix-bitcoin.secretsDir = "/var/lib/nix-bitcoin-secrets";`. Options that you set to
   a file in the old dir, like `services.cdk-mintd.seedFile` or
   `services.unbeholden-lnurl.settings.verify_key_file`, must name the file in the new dir.
   Then deploy.
4. Once the services run with the new dir, delete the old dir if it holds nothing else.

Copy the secrets before you deploy the new path. Otherwise, with
`nix-bitcoin.generateSecrets`, `setup-secrets` makes new secrets in the new dir. A new lnd
wallet password, for example, doesn't unlock the existing wallet.

NixOps sends the secrets that bitcoinix declares to the new path. With NixOps, step 1 is
needed only for other files that you keep in the old dir, like a file that
`services.cdk-mintd.onchain.mnemonicFile` names, and the options that name them must change
too.

Set the option as a plain string, so that it names the dir on the node. A Nix path value,
like `nix-bitcoin.secretsDir = /var/lib/nix-bitcoin-secrets;`, now fails evaluation. An
interpolated path, like `"${./secrets}"`, copies the dir into the world-readable Nix store
when the config is evaluated, and a path inside a flake is in the store already.

With a Nix path value or an interpolated path, earlier versions copied the dir into the Nix
store, and the services on the node read that copy. Its store path is in the services'
config, for example in the `tlscertpath` line of `lnd.conf` in lnd's data dir. Copy that
copy, not the original, which may have changed since the deploy, as root with
`cp -rLT -- <store path> <new dir>`. In the store, everyone can read the files. So set them
as `setup-secrets` does: the dir `root:root` with mode `0751`, each declared file with the
owner, group and mode that `nix-bitcoin.secrets` declares, and every other file `root:root`
with mode `0440`. With `nix-bitcoin.setupSecrets`, `setup-secrets` does this for you. Once
the services run with the new dir, remove the old system generations, reboot, and run
`nix-collect-garbage -d`, on the node and on the machine that evaluates the config. Remove
the secrets from the files of your config too, so that no build copies them again. Every
local user could read the copies, so unless you trust every local user, treat those
secrets as known to them.
