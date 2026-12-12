#### Unbeholden LNURL manages only the default key files

bitcoinix now declares the default file of an Unbeholden LNURL key in
`nix-bitcoin.secretsDir` as a secret only while the key's setting names that file. The
settings are `services.unbeholden-lnurl.settings.verify_key_file`, `withdraw_secret_file`
and `nostr.private_key_file`, and their default files are `unbeholden-lnurl-verify`,
`unbeholden-lnurl-withdraw` and `unbeholden-lnurl-nostr`. bitcoinix 0.2.1 declared these
files even when the setting named another file. Now setup-secrets makes such a default
file readable only by root, or NixOps stops sending it. With
`nix-bitcoin.secretsSetupMethod = "manual"`, nothing changes for you.

Evaluation lists each setting that names another file. bitcoinix can't see where a path
leads on the node, so check each listed setting there against each of the three default
files. `-ef` also finds a hard link, which `readlink -f` misses.

```bash
cd <dataDir> && test <path> -ef <secretsDir>/unbeholden-lnurl-verify && echo same
```

`<dataDir>` is `services.unbeholden-lnurl.dataDir`, `/var/lib/unbeholden-lnurl` by
default. The service opens a relative path from there. `<secretsDir>` is
`nix-bitcoin.secretsDir`, `/etc/nix-bitcoin-secrets` by default and `/var/src/secrets`
with krops. Run the check also with `unbeholden-lnurl-withdraw` and
`unbeholden-lnurl-nostr`.

If the path leads to the default file of its own key, through a symlink or a hard link,
remove the setting before you deploy. If `nostr.private_key_file` was your only setting
under `nostr`, keep `services.unbeholden-lnurl.settings.nostr = {};`. Keep the file, and
don't delete or rotate the key. bitcoinix then manages the file again, and the service
reads the same key. With krops, the default file is also in the `secrets/` directory in
your deployment directory, and with NixOps in `nix-bitcoin.deployment.secretsDir`. Keep
it there too. If you keep the setting, the service can't read its key. If you already
deployed, remove the setting and deploy again. The file still holds the key.

If the path leads to the default file of another key, copy that file before you deploy,
and set the setting to the path of the copy. Put the copy in a persistent file outside
`/run`, the store and `nix-bitcoin.secretsDir`, and let only the service user read it.

```bash
install -o unbeholden-lnurl -g unbeholden-lnurl -m 400 <default file> <file>
```

If you changed `services.unbeholden-lnurl.user` or `group`, use these instead.

If `cd <dataDir> && readlink -f <path>` prints a path in `/nix/store`, the secret is
exposed. Make a new secret, as
[Unbeholden LNURL rejects secret files in the Nix store](unbeholden-lnurl-rejects-secret-files-in-the-nix-store.md)
says.

If the path leads to any other file, you don't need to change anything. Once no setting
leads to a default file, the service no longer reads it, and you can delete it. With krops,
also delete it in the local `secrets/` directory, or the next deployment copies it back.
With NixOps, also delete it in `nix-bitcoin.deployment.secretsDir`.
