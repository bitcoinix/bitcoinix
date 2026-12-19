#### NixOps no longer copies the local secrets dir into the store

Before, a Nix path value like `../secrets` in `nix-bitcoin.deployment.secretsDir` copied
the whole dir into the world-readable Nix store of the machine that deploys. Now the
option uses a path value as a plain string, and NixOps reads the secret files from the dir
itself. An assertion now fails evaluation when the dir is in the Nix store. An
interpolated path, like `"${./secrets}"`, copies the dir into the store when the config is
evaluated, before the assertion can fail, and a path inside a flake is in the store
already. Set the option to a plain string of a dir outside the store, and remove the
secrets from the flake source too, so that no evaluation copies them again. Copies from
earlier evaluations stay in that store until garbage collection removes them. Every local
user of that machine could read them, so unless you trust every local user, treat those
secrets as known to them.
