#### Core Lightning 26.12.1

Core Lightning 26.12 upgrades its database on the first start, and Core Lightning 26.06
refuses to start with the upgraded database. After the deployment, a rollback to a system
generation with Core Lightning 26.06 leaves clightning down until you downgrade the
database. Before you roll back, downgrade it with `lightning-downgrade` from 26.12.1, as
root:

```shell
systemctl stop clightning
# Replace this if you set services.clightning.dataDir
dataDir=/var/lib/clightning
lightningd=$(systemctl show -P ExecStart clightning | grep -o '/nix/store/[^ ;]*/bin/lightningd' | head -n1)
user=$(systemctl show -P User clightning)
network=$(sed -n 's/^network=//p' "$dataDir/config" | tail -n1)
# lightning-downgrade reads the wallet only from --wallet, not from the config
wallet=$(sed -n 's/^wallet=//p' "$dataDir/config" | tail -n1)
# lightningd keeps its PID file when systemd stops it, and lightning-downgrade
# refuses to run while the file exists. Remove it only once clightning has stopped.
state=$(systemctl show -P ActiveState clightning)
if [[ $state == inactive || $state == failed ]]; then
  # lightningd opens a relative wallet path from the network dir
  (cd "$dataDir/$network" &&
    rm -f "$dataDir"/lightningd-*.pid &&
    runuser -u "$user" -- "$(dirname "$lightningd")/lightning-downgrade" \
      --lightning-dir="$dataDir" ${wallet:+"--wallet=$wallet"})
else
  echo "clightning is still $state" >&2
fi
```

The steps take `wallet=` only from `$dataDir/config`, which bitcoinix writes from
`services.clightning.wallet`. If you set `wallet=` in a file that this config includes, or
in the network dir's `config`, set `wallet` to that value before the `if`.
