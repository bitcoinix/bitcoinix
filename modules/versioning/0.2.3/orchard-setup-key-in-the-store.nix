{ config, lib, ... }:

with lib;
let
  cfg = config.services.orchard;
  nbLib = config.nix-bitcoin.lib;
  file = cfg.setupKeyFile;
  # As in ../../orchard.nix
  stored = hasContext file || nbLib.storeOrEtcPath file;
in
{
  condition = cfg.enable && stored;
  message = ''
    Orchard now rejects a `setupKeyFile` in the Nix store or through an
    `environment.etc` entry: a string with store context like
    "''${./key}", a path in the store, also below a NixOS link like
    `/run/current-system`, or a path through an entry. An entry with a
    `text`, a Nix path or a store source keeps the key in the store too.
    Every local user could read the key there, and it stays there until
    garbage collection. While Orchard has no account, the key lets anyone
    who reaches its web interface, also every local user, create the first
    admin account, and then change the mint's metadata and fees and rotate
    its keysets. Orchard refuses the key once an account exists, until its
    user database is empty again. If the key was in the store, use a new
    one unless you trust every local user. In the change that moves the
    key, remove every `environment.etc` entry that reads or holds it,
    since a Nix path as its source copies the key into the store.
    Leave an entry that makes the secrets dir or a dir above it, like
    `environment.etc."nix-bitcoin-secrets"`, since other services read their
    secrets there too, and move the key to its own file.
    Unless an `environment.etc` entry makes the default file or a dir
    above it, you can remove `setupKeyFile` to use that file,
    `orchard-setup-key` in `nix-bitcoin.secretsDir`. bitcoinix generates a
    new key there if it generates your other secrets and the file doesn't
    exist yet. It keeps a key that's already in that file, so if you
    copied the key from there, write a new key to it first. Or install a
    key with `install -o ${cfg.user} -g ${cfg.group} -m 400 <key> <file>`
    in a new persistent file outside /etc, /run, the store and
    `nix-bitcoin.secretsDir`, and set `setupKeyFile` to that path, as a
    string. Orchard reads the key at each start, so a file in /run works
    only if a secrets tool like agenix makes it at each boot. Then put the
    new key in the tool's source. If an account that you didn't make
    exists, someone may have used the key. Then keep the new key outside
    `services.orchard.dataDir`. Once it's in place, stop the mint and Orchard
    with `systemctl stop cdk-mintd`, empty `services.orchard.dataDir`, start
    them with `systemctl start cdk-mintd`, make your account with the new key
    right away, and check that it's the only one. Orchard stops with the
    mint, and the mint starts Orchard again.
  '';
}
