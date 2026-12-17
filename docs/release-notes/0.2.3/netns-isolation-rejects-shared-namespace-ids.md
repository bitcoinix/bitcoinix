#### netns-isolation rejects shared namespace ids

Evaluation now fails when two enabled entries of `nix-bitcoin.netns-isolation.services`
have the same `id`. Before, both namespaces got the same address and interface names.
The error lists the shared ids and the entries using them. Entries of disabled services
don't count, so an entry of your own may keep an id that a new service's entry also has,
as long as that service stays disabled. This matters only if you add or change entries
yourself.
