#### lnd macaroon dir no longer writable by lnd

`/run/lnd`, which holds the macaroons of `services.lnd.macaroons`, now belongs to root.
Before, it was lnd's runtime dir and belonged to the lnd user, who could replace a
macaroon with a symlink to another file. A service that read the macaroon then sent this
file to lnd. The macaroons now also stay in `/run/lnd` when lnd stops. See
[Upgrading to config version 0.2.2](../../upgrading/0.2.2/lnd-macaroon-dir-no-longer-writable-by-lnd.md).
