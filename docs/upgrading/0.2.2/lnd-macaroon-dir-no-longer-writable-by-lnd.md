#### lnd macaroon dir no longer writable by lnd

`/run/lnd` holds the macaroons of `services.lnd.macaroons`. It's no longer lnd's
`RuntimeDirectory`. It now belongs to root with mode `0711`, so the lnd user can't
create, replace or delete files there.

The deployment gives `/run/lnd` to root before lnd starts again. Each start of lnd
first removes the entries there that aren't regular files, like symlinks and dirs that
lnd could put there before. This runs before lnd itself. Then each macaroon is replaced.
A deployment normally restarts lnd.
If yours doesn't, for example with `systemd.services.lnd.restartIfChanged = false`, run
`systemctl restart lnd` once after it. Until then, a symlink that lnd put there stays.

lnd no longer sets `$RUNTIME_DIRECTORY`, so a path like `$RUNTIME_DIRECTORY/file` is now
`/file`. A custom `preStart`, `postStart` or `ExecStartPost` command of lnd that wrote to
`/run/lnd` or `$RUNTIME_DIRECTORY` must change, and so must a script that wrote to
`/run/lnd` as the lnd user. Let it write to another dir, see
[Write to /run or /dev/shm from a service hook](../../configuration.md#write-to-run-or-devshm-from-a-service-hook).
