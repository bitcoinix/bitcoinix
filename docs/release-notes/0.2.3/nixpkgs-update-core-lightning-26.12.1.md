#### nixpkgs update: Core Lightning 26.12.1

The pinned nixpkgs (nixos-unstable) is updated from `0e38b80e` (2026-12-15) to `23bf3288`
(2026-12-16).

`services.clightning` is updated from 26.06.10 to
[26.12.1](https://github.com/ElementsProject/lightning/releases/tag/v26.12.1). It carries the
security fixes of
[26.06.11](https://github.com/ElementsProject/lightning/releases/tag/v26.06.11), which Core
Lightning strongly recommends: fixes in runes and clnrest, splicing, dual funding and the
funder plugin, LSPS2 JIT channels, BOLT12 offers, xpay, onchaind HTLC resolution, connectd
and the watchtower penalty transaction, plus remote-crash and hardening fixes. 26.12.1 also
fixes a lightningd memory and CPU blowup after a restart while a closed channel was still
being resolved on chain.

Core Lightning 26.12 also changes behaviour for operators:

- clnrest's websocket notification stream needs a rune that allows the method
  `clnrest-notifications`, previously `listclnrest-notifications`, and no longer accepts
  `readonly` runes. bitcoinix updates RTL's rune, and RTL's next start replaces the old one.
  Create new runes for your own websocket clients, see
  [Upgrading to config version 0.2.3](../../upgrading/0.2.3/clnrest-websocket-rune.md).
- Plugin notifications no longer include the legacy `payload` object or flat fields, only
  the object named after the notification. `services.clightning.plugins.zmq` publishes the
  notifications as its pyln-client library passes them on, which adds `payload` back while
  `allow-deprecated-apis` is on (the default). So ZeroMQ subscribers no longer get the
  flat fields: read the object named after the notification.
- A peer can have at most three channels that it opened to us waiting for their funding
  transaction to confirm.
- `listpeers` no longer accepts `level=io`; io logs are only in the log file.
- `getroutes` answers with the codes 215 and 220 when the channels of the source or of the
  destination hold less than the amount. bitcoinix patches clboss 0.17.3 to read them as
  "no route at this amount", like code 205. Without the patch, clboss would open no
  channels to candidates whose channels hold less than the channel size it probes.

Core Lightning 26.12 upgrades its database on the first start, and Core Lightning 26.06
refuses to start with the upgraded database. Before you roll back to a system generation with
Core Lightning 26.06, downgrade the database with `lightning-downgrade` from 26.12.1, as root:

```shell
systemctl stop clightning
lightningd=$(systemctl show -P ExecStart clightning | grep -o '/nix/store/[^ ;]*/bin/lightningd' | head -n1)
user=$(systemctl show -P User clightning)
# lightning-downgrade reads the wallet only from --wallet, not from the config
wallet=$(sed -n 's/^wallet=//p' /var/lib/clightning/config | tail -n1)
# lightningd keeps its PID file when systemd stops it, and lightning-downgrade
# refuses to run while the file exists. Remove it only once clightning has stopped.
state=$(systemctl show -P ActiveState clightning)
if [[ $state == inactive || $state == failed ]]; then
  rm -f /var/lib/clightning/lightningd-*.pid &&
  runuser -u "$user" -- "$(dirname "$lightningd")/lightning-downgrade" \
    --lightning-dir=/var/lib/clightning ${wallet:+"--wallet=$wallet"}
else
  echo "clightning is still $state" >&2
fi
```

Replace `/var/lib/clightning` if you set `services.clightning.dataDir`.

`clnrest` and `currencyrate`, which bitcoinix builds from Core Lightning's source, are
updated with it.

The deployment shell (`helper/makeShell.nix`) gets
[extra-container 1.1.0](https://github.com/extra-container/extra-container/releases/tag/v1.1.0),
which fixes root SSH logins of another local user to containers with `extra.enableSSH`.
The flake input `extra-container`, which provides `packages.extra-container`, the test
containers and `examples/container`, stays at 1.0.1. bitcoinix doesn't enable SSH in
containers.
