#### clboss no longer blocks Core Lightning's RPC while offline

The clboss package reads Core Lightning's messages in a thread of its own.
Before, while the node couldn't reach the Internet, for example while Tor couldn't
build circuits, clboss's connectivity checks could hold every Core Lightning RPC
command for about two minutes at a time, including those of `lightning-cli`, RTL
and clnrest.
