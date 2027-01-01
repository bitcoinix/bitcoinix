# Deterministic generated cases, checked at build time against independent
# parsers. Generate in Nix so evaluating our predicates needs no IFD or daemon
# inside the build sandbox. The Python oracle does not share the Nix grammar.
{ pkgs }:
let
  inherit (pkgs) lib;
  inherit (lib) concatMap concatStringsSep genList substring stringLength;
  addressTypes = import ../pkgs/address-types.nix lib;
  generate = i: let
    seed = builtins.hashString "sha256" "bitcoinix-address-corpus-${toString i}";
    octets = genList (n: lib.fromHexString (substring (2 * n) 2 seed)) 4;
    groups = genList (n: substring (4 * n) 4 seed) 8;
    v4 = concatStringsSep "." (map toString octets);
    v6 = concatStringsSep ":" groups;
    compressed = "${concatStringsSep ":" (lib.take 3 groups)}::${lib.last groups}";
    embedded = "::ffff:${v4}";
    addresses = [ v4 v6 (lib.toUpper v6) compressed "::${lib.last groups}" "${lib.head groups}::" embedded ];
    ranges = concatMap (addr: map (prefix: "${addr}/${prefix}")
      (if addr == v4 then [ "0" "32" "33" "024" (toString (lib.mod i 33)) ]
       else [ "0" "128" "129" "064" (toString (lib.mod i 129)) ]))
      [ v4 v6 compressed embedded ];
    endpoints = concatMap (host: map (port: "${host}:${port}")
      [ "0" "1" "65535" "65536" "080" (toString (1 + lib.mod (lib.head octets * 256 + lib.last octets) 65535)) ])
      [ v4 "[${v6}]" "[${compressed}]" "[${embedded}]" ];
    mutate = text: let
      pos = lib.mod (lib.head octets + i) (stringLength text);
      alphabet = "0123456789abcdefABCDEF.:/%[] xyz+-";
      char = substring (lib.mod (lib.last octets + i) (stringLength alphabet)) 1 alphabet;
      before = substring 0 pos text;
      after = substring (pos + 1) (stringLength text) text;
    in [ text "${before}${after}" "${before}${char}${after}" "${before}${char}${substring pos (stringLength text) text}" ];
  in concatMap mutate (addresses ++ ranges ++ endpoints);
  # Cover every IPv6 group-count split (with and without `::`, hex-only and
  # embedded IPv4) so off-by-one regressions in any RFC 3986 alternative fail.
  ipv6GroupBoundaries = let
    hextets = n: concatStringsSep ":" (genList (i: toString (i + 1)) n);
    rightHex = left: right: concatStringsSep ":" (genList (i: toString (left + i + 1)) right);
    rightV4 = left: right:
      (lib.optionalString (right > 0) "${rightHex left right}:") + "1.2.3.4";
  in
    genList (n: hextets (n + 1)) 9
    ++ genList (n: "${hextets (n + 1)}:1.2.3.4") 7
    ++ concatMap (left: concatMap (right:
      lib.optional (left + right <= 9) "${hextets left}::${rightHex left right}"
    ) (genList lib.id 9)) (genList lib.id 9)
    ++ concatMap (left: concatMap (right:
      lib.optional (left + right <= 7) "${hextets left}::${rightV4 left right}"
    ) (genList lib.id 7)) (genList lib.id 8);
  candidates = concatMap generate (genList lib.id 64) ++ ipv6GroupBoundaries ++ [
    "" "::" "::1" "::ffff:127.0.0.1" "0.0.0.0" "255.255.255.255"
    "256.0.0.1" "010.0.0.1" "fe80::1%lo" "[fe80::1%lo]:80"
    "::/0" "::/128" "::/129" "127.0.0.1/32" "127.0.0.1/33"
    "127.0.0.1/255.255.255.0" "localhost" "localhost:80" "[::1]:00080"
    "127.0.0.1\n" " ::1" "1::2::3" "[::1]" "::ffff:01.2.3.4"
    # Spellings that `ss` prints differently: zero runs, ties between them,
    # leading zeros, upper case and embedded IPv4
    "0:0:0:0:0:0:0:1" "0000::0001" "0:0:0:0:0:0:0:0" "2001:DB8:0:0:0:0:0:1" "2001:0db8::0001"
    "1:0:0:2:0:0:3:4" "1:0:2:0:0:0:3:4" "1:0:0:0:2:0:0:0" "1:0:0:0:0:0:0:0" "0:1:2:3:4:5:6:7"
    "1:2:3:4:5:6:0:0" "1:0:2:3:4:5:6:7" "fe80:0:0:0:0:0:0:1" "::0.0.1.2" "::1.2.3.4"
    "::ffff:0:1" "0:0:0:0:0:ffff:7f00:1" "::ffff:0.0.0.0" "::fffe:1.2.3.4" "1::1.2.3.4"
    "0:0:0:0:1:ffff:1.2.3.4" "::0:ffff:1.2.3.4"
  ];
  cases = map (text: {
    inherit text;
    ipv4 = addressTypes.isIPv4 text;
    ipv6 = addressTypes.isIPv6 text;
    range = addressTypes.types.ipAddressOrRange.check text;
    endpoint = addressTypes.types.ipAddressWithPort.check text;
    canonical = if addressTypes.isIPAddress text then addressTypes.canonicalIPAddress text else null;
  }) candidates;
in pkgs.runCommand "bitcoinix-address-parsers" {} ''
  ${pkgs.python3}/bin/python ${./address-parsers.py} \
    ${pkgs.writeText "address-parser-cases.json" (builtins.toJSON cases)} > "$out"
''
