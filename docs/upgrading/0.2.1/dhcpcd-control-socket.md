#### dhcpcd control socket

Nodes that use dhcpcd and bitcoinix's nixpkgs now run dhcpcd 10.5.2.
Since 10.5, only root and dhcpcd's own user can use its control socket, so commands
like `dhcpcd -U` and `dhcpcd --dumplease` fail for other users. Run them as root.
