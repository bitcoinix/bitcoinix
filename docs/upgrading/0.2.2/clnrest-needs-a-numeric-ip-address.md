#### clnrest needs a numeric IP address

A host name in `services.clightning.plugins.clnrest.address`, like `localhost`, now fails
evaluation. The error names the option and warns that the admin rune may have leaked. Set a
numeric IP address without a zone ID, like `127.0.0.1`, the default. An IPv6 address can
stay in brackets, like `[::1]`.

If clnrest's address was a host name while clnrest had an onion service
(`services.clightning.plugins.clnrest.lnconnect.onion` or `nix-bitcoin.onionServices.clnrest`),
whoever could listen where Tor sent the onion service's connections may have received
clnrest's admin rune from a wallet that connected. With `localhost`, that's any other user or
compromised service on the node that listened on `127.0.0.1`. With another host name, it's
also whoever controls the address that Tor resolved it to. netns-isolation sets a numeric
address, unless your config overrode it, for example with `mkForce`. The admin rune gives
full control of Core Lightning, including its funds and plugins, so blacklisting it
afterwards doesn't undo what it allowed. If that may have happened, treat the node as
compromised and move its funds to a new node with a new seed.
