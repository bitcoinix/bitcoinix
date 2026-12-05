# Pure option-type and predicate tests for `pkgs/address-types.nix`.
{ lib, base }:
let
  addressTypes = import ../pkgs/address-types.nix lib;
  nbTypes = base.config.nix-bitcoin.lib.types;

  ipv4Addresses = [ "127.0.0.1" "0.0.0.0" "255.255.255.255" "169.254.1.29" ];
  ipv6Addresses = [
    "::1" "::" "::1:9050" "::ffff:127.0.0.1" "fe80::1" "2001:DB8::8:800:200C:417A" "1:2:3:4:5:6:7:8"
    "1:2:3:4:5:6:1.2.3.4" "1::" "1:2:3:4:5::6:7" "1:2:3:4:5::1.2.3.4" "1:2:3:4:5:6:7::" "::2:3:4:5:6:7:8"
  ];
  ipAddresses = ipv4Addresses ++ ipv6Addresses;
  bracketedIPv6Addresses = [ "[::1]" "[::]" "[::ffff:127.0.0.1]" ];

  ipv4Ranges = [ "0.0.0.0/0" "127.0.0.1/32" "192.0.2.0/24" "10.0.0.0/8" ];
  ipv6Ranges = [ "::/0" "::1/128" "2001:db8::/64" "::ffff:127.0.0.0/104" ];
  ipRanges = ipv4Ranges ++ ipv6Ranges;

  ipv4Prefixes24 = [ "1.2.3" "10.10.0" "0.0.0" "192.168.1" "255.255.255" ];
  ipWithPorts = [
    "127.0.0.1:9050" "0.0.0.0:1" "192.0.2.1:65535"
    "[::1]:9050" "[::]:80" "[::ffff:127.0.0.1]:443" "[2001:db8::1]:8333"
  ];
  socks5Urls = (map (ep: "socks5://${ep}") ipWithPorts) ++ [
    "socks5://isolation-user:isolation-pass@127.0.0.1:9050"
    "socks5://user:p%40ss%2Fword@[::1]:9050"
    "socks5://user@127.0.0.1:9050"
  ];

  label63 = lib.concatStrings (lib.replicate 63 "a");
  label64 = "${label63}a";
  host253 = "${label63}.${label63}.${label63}.${lib.substring 0 61 label63}";
  host254 = "${host253}a";
  hostnames = [
    "localhost" "example.com" "example.com." "a-b.c1.example.org"
    "123.example.com" "ecoc5q34tmbq54wl.onion" "1a" "a" label63 host253 "${host253}."
  ];
  hostnamesWithPorts = [
    "localhost:8332" "example.com:443" "example.com.:1"
    "ecoc5q34tmbq54wl.onion:8333" "a:65535"
  ];

  alwaysInvalid = [
    "" "." ".." " " " 127.0.0.1" "127.0.0.1\n" "/run/rtl/frontend.sock" "@rtl-ui"
    "fe80::1%lo" "[fe80::1%lo]" "fe80::1%lo/64"
    "1.2" "1.2.3.4.5" "256.0.0.1" "010.0.0.1" "::ffff:01.2.3.4" "1:2:3:4:5:6:7:1.2.3.4"
    ":::" "1::2::3" "12345::" "g::1" "1:2:3:4:5:6:7" "1:2:3:4:5:6:7:8:9" "1:2:3:4:5:6:7:8::"
    "::1:2:3:4:5:6:7:8" "1::2:3:4:5:6:7:8" "1:2::3:4:5:6:7:8" "1:2:3::4:5:6:7:8"
    "1:2:3:4::5:6:7:8" "1:2:3:4:5::6:7:8" "1:2:3:4:5:6::7:8" "1:2:3:4:5:6:7::8"
    "::1:2:3:4:5:6:1.2.3.4" "1:2:3:4:5::6:1.2.3.4" "1:2:3:4:5:6::1.2.3.4"
    "[127.0.0.1]" "[::1" "::1]" "[[::1]]" "[]"
    "192.0.2.0/33" "192.0.2.0/024" "192.0.2.0/-1" "192.0.2.0/" "/24"
    "2001:db8::/129" "2001:db8::/064" "[::1]/128" "192.0.2.0/255.255.255.0"
    "127.0.0.1:0" "127.0.0.1:080" "127.0.0.1:65536" "127.0.0.1:" ":9050"
    "1:2:3:4:5:6:7:8:9050" "[127.0.0.1]:9050" "[example.com]:80" "example.com:0" "example.com:65536"
    "socks5://localhost:9050" "socks5://::1:9050" "socks5://127.0.0.1:0"
    "socks5://user:pass@127.0.0.1:0" "socks5://user:pass@localhost:9050"
    "socks5://user:bad%escape@127.0.0.1:9050" "socks5://user:bad%2@127.0.0.1:9050"
    "socks5://user:raw@pass@127.0.0.1:9050" "socks5://user:raw/pass@127.0.0.1:9050"
    "socks5://user:raw?pass@127.0.0.1:9050" "socks5://user:raw#pass@127.0.0.1:9050"
    "socks5://user:raw pass@127.0.0.1:9050"
    "socks5://127.0.0.1:9050/" "http://127.0.0.1:80" "https://[::1]:443"
    "-bad" "bad-" "a..b" ".example.com" "example.com.." "256.0.0.1." "bad_host.example"
    label64 host254 2130706433
  ];

  allCandidates =
    [ null ] ++ ipAddresses ++ bracketedIPv6Addresses ++ ipRanges ++ ipv4Prefixes24
    ++ ipWithPorts ++ socks5Urls ++ hostnames ++ hostnamesWithPorts
    ++ alwaysInvalid;

  coreCases = {
    ipAddress = ipAddresses ++ bracketedIPv6Addresses;
    ipAddressOrRange = ipAddresses ++ ipRanges;
    ipAddressWithPort = ipWithPorts;
    hostname = hostnames;
    host = ipAddresses ++ bracketedIPv6Addresses ++ hostnames;
    hostWithPort = ipWithPorts ++ hostnamesWithPorts;
  };
in {
  # Report the type and value for each unexpected acceptance or rejection.
  testAddressTypes = let
    wireguard = base.extendModules { modules = [ ../modules/presets/wireguard.nix ]; };
    lnurlSettings = base.options.services.unbeholden-lnurl.settings.type.getSubOptions [];
    typesUnderTest = nbTypes // {
      wireguardSubnet = wireguard.options.nix-bitcoin.wireguard.subnet.type;
      lnurlProxy = lnurlSettings.outbound_proxy.type;
    };
    accepted = coreCases // {
      wireguardSubnet = ipv4Prefixes24;
      lnurlProxy = [ null ] ++ socks5Urls;
    };
  in {
    expr = lib.mapAttrs (name: valid: builtins.filter
      (v: typesUnderTest.${name}.check v != builtins.elem v valid) allCandidates
    ) accepted;
    expected = lib.mapAttrs (_: _: []) accepted;
  };

  # Bare IP predicates reject brackets, while `ipAddress`/`host` accept and normalize them.
  testBareIPPredicates = let
    misjudged = check: valid:
      builtins.filter (v: check v != builtins.elem v valid) allCandidates;
  in {
    expr = {
      isIPv4 = misjudged addressTypes.isIPv4 ipv4Addresses;
      isIPv6 = misjudged addressTypes.isIPv6 ipv6Addresses;
      isIPAddress = misjudged addressTypes.isIPAddress ipAddresses;
    };
    expected = { isIPv4 = []; isIPv6 = []; isIPAddress = []; };
  };

  # Bracketed IPv6 normalizes to bare on merge for `ipAddress`, `host`, lists, and `either`.
  testBracketNormalization = let
    eval = modules: (lib.evalModules {
      modules = [{
        options = {
          ip = lib.mkOption { type = nbTypes.ipAddress; default = "127.0.0.1"; };
          host = lib.mkOption { type = nbTypes.host; default = "127.0.0.1"; };
          ips = lib.mkOption { type = lib.types.listOf nbTypes.ipAddress; default = []; };
          peer = lib.mkOption { type = lib.types.either nbTypes.host nbTypes.hostWithPort; default = "127.0.0.1"; };
        };
      }] ++ modules;
    }).config;
  in {
    expr = {
      single = (eval [{ ip = "[::1]"; host = "[::]"; }]).ip;
      hostBare = (eval [{ host = "[::]"; }]).host;
      mergedConflictFree = (eval [{ ip = "[::1]"; } { ip = "::1"; }]).ip;
      listNormalized = (eval [{ ips = [ "[::1]" "127.0.0.1" "::" ]; }]).ips;
      peerNoPort = (eval [{ peer = "[::1]"; }]).peer;
      peerWithPort = (eval [{ peer = "[::1]:8333"; }]).peer;
    };
    expected = {
      single = "::1";
      hostBare = "::";
      mergedConflictFree = "::1";
      listNormalized = [ "::1" "127.0.0.1" "::" ];
      peerNoPort = "::1";
      peerWithPort = "[::1]:8333";
    };
  };

  # `mergeTypes` merges address types of the same name, as for an option
  # declared twice, and keeps every note in either order.
  testAddressTypesMerge = let
    inherit (nbTypes) ipAddress host withNote;
    clnrest = base.options.services.clightning.plugins.clnrest.address.type;
    lndRpc = base.options.services.lnd.rpcAddress.type;
    merged = a: b: (lib.types.mergeTypes a b).description;
    noteA = withNote "a" ipAddress;
    noteB = withNote "b" ipAddress;
    # Chained notes, out of order and repeated
    chained = withNote "a" (withNote "b" (withNote "a" ipAddress));
    twoNotes = "${ipAddress.description} (a) (b)";
    allNamed = [ clnrest lndRpc ] ++ map (name: nbTypes.${name}) (builtins.attrNames coreCases);
    declaration = { options.addr = lib.mkOption { type = ipAddress; }; };
    evalAddr = addr: (lib.evalModules {
      modules = [ declaration declaration { inherit addr; } ];
    }).config.addr;
  in {
    expr = {
      self = lib.all (type: merged type type == type.description) allNamed;
      clnrestNote = lib.hasSuffix "admin rune, see the 0.2.2 upgrade notes)" clnrest.description;
      lndRpcNote = lib.hasInfix "docs/upgrading/0.2.1.md#empty-lnd-rpc-host)" lndRpc.description;
      baseAndNoted = merged ipAddress noteA;
      notedAndBase = merged noteA ipAddress;
      twoNotes = merged noteA noteB;
      twoNotesSwapped = merged noteB noteA;
      chained = [ chained.description (merged chained chained) ];
      otherName = (lib.types.mergeTypes ipAddress host)._type;
      duplicateDeclarationNormalizes = evalAddr "[::1]";
    };
    expected = {
      self = true;
      clnrestNote = true;
      lndRpcNote = true;
      baseAndNoted = noteA.description;
      notedAndBase = noteA.description;
      inherit twoNotes;
      twoNotesSwapped = twoNotes;
      chained = [ twoNotes twoNotes ];
      otherName = "merge-error";
      duplicateDeclarationNormalizes = "::1";
    };
  };

  # `nix-bitcoin.lib.types` extends `lib.types` for code under `with nbLib;`
  testLibTypes = let names = builtins.attrNames coreCases; in {
    expr = with base.config.nix-bitcoin.lib; {
      defined = builtins.attrNames (removeAttrs addressTypes.types [ "withNote" "nonZeroPort" ]);
      module = map (name: types.${name}.name) names;
      port = types.port.name;
    };
    expected = { defined = names; module = names; port = lib.types.port.name; };
  };

  testNonZeroPort = let
    inputs = [ null "1" false (-1) 0 1 65535 65536 ];
    valid = [ false false false false false true true false ];
  in {
    expr = map nbTypes.nonZeroPort.check inputs;
    expected = valid;
  };
}
