#### clnrest websocket runes

Core Lightning 26.12.1 changes which runes clnrest accepts for its websocket notification
stream. A rune must allow the method `clnrest-notifications`, previously
`listclnrest-notifications`, and clnrest no longer accepts `readonly` runes. Notifications
can include sensitive data, so give such a rune only to clients you trust with it.

If a client of yours connects to clnrest's websocket, create a rune for it after the
deployment:

```shell
lightning-cli createrune restrictions='[["method=clnrest-notifications"]]'
```

RTL needs no changes: bitcoinix updates RTL's rune, and RTL's next start revokes the old
rune and creates a new one.
