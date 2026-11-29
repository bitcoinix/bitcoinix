# Numeric IP addresses, CIDR ranges, endpoints, host names and ports:
# predicates and option types. They don't depend on `config` or `pkgs`,
# so tests can import this file with `lib` alone. `nix-bitcoin.lib` exposes them.
lib:

with lib;
let
  # Decimal 0..255 with no leading zero, which some parsers read as octal
  octet = "(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])";
  ipv4 = "${octet}([.]${octet}){3}";
  # CIDR prefix length 0..32, no leading zeros
  ipv4PrefixLen = "(3[0-2]|[12][0-9]|[0-9])";

  # `IPv6address` of RFC 3986, section 3.2.2, the text forms of RFC 4291,
  # section 2.2. `::` stands for one or more groups of zeros. Zone IDs are
  # refused throughout.
  h16 = "[0-9a-fA-F]{1,4}";
  ls32 = "(${h16}:${h16}|${ipv4})";
  # [ *n( h16 ":" ) h16 ]
  upTo = n: "((${h16}:){0,${toString n}}${h16})?";
  ipv6 = "(${concatStringsSep "|" [
    "(${h16}:){6}${ls32}"
    "::(${h16}:){5}${ls32}"
    "(${h16})?::(${h16}:){4}${ls32}"
    "${upTo 1}::(${h16}:){3}${ls32}"
    "${upTo 2}::(${h16}:){2}${ls32}"
    "${upTo 3}::${h16}:${ls32}"
    "${upTo 4}::${ls32}"
    "${upTo 5}::${h16}"
    "${upTo 6}::"
  ]})";
  bracketedIPv6 = "\\[${ipv6}]";
  # CIDR prefix length 0..128, no leading zeros
  ipv6PrefixLen = "(12[0-8]|1[01][0-9]|[1-9][0-9]|[0-9])";

  # RFC 1123 host name label (1..63 ASCII alphanumerics and interior hyphens)
  hostLabel = "[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?";
  hostnamePattern = "${hostLabel}([.]${hostLabel})*";

  # `builtins.match` matches the whole string
  matches = regex: value: isString value && builtins.match regex value != null;

  # Bare numeric addresses (no brackets)
  isIPv4 = matches ipv4;
  isIPv6 = matches ipv6;
  isIPAddress = value: isIPv4 value || isIPv6 value;
  isBracketedIPv6 = matches bracketedIPv6;
  unbracketIPv6 = addr: removePrefix "[" (removeSuffix "]" addr);

  # Network-order bits for an already validated, bare IP literal. Keep the
  # family width so callers can distinguish IPv4 from IPv4-mapped IPv6.
  ipAddressBits = addr:
    assert assertMsg (isIPAddress addr) "ipAddressBits requires a bare numeric IP address";
    let
      bits = width: n: fixedWidthString width "0" (concatMapStrings toString (toBaseDigits 2 n));
      ipv4Bits = v4: concatMapStrings (octet: bits 8 (toInt octet)) (splitString "." v4);
      side = part: concatMapStrings
        (group: if hasInfix "." group then ipv4Bits group else bits 16 (fromHexString group))
        (filter (group: group != "") (splitString ":" part));
      halves = splitString "::" addr;
      left = side (head halves);
    in if !hasInfix ":" addr then ipv4Bits addr
       else if length halves == 1 then left
       else left + fixedWidthString (128 - stringLength left) "0" (side (last halves));

  # The spelling that glibc's `inet_ntop` gives a bare IP literal, and so the
  # one that `ss` and the kernel's other tools print: IPv6 in lowercase
  # without leading zeros, the first longest run of two or more zero groups
  # as `::`, and IPv4 after `::` or `::ffff:` in dotted form.
  canonicalIPAddress = addr: let
    bits = ipAddressBits addr;
    fromBits = foldl (n: bit: 2 * n + (if bit == "1" then 1 else 0)) 0;
    groups = genList (i: fromBits (stringToCharacters (substring (16 * i) 16 bits))) 8;
    group = elemAt groups;
    zerosFrom = i: if i < 8 && group i == 0 then 1 + zerosFrom (i + 1) else 0;
    # The first longest run wins
    run = foldl (best: i: let len = zerosFrom i; in if len > best.len then { base = i; inherit len; } else best)
      { base = 0; len = 0; } (genList id 8);
    hex = list: concatMapStringsSep ":" (n: toLower (toHexString n)) list;
    ipv4 = concatMapStringsSep "." (i: toString (fromBits (stringToCharacters (substring (96 + 8 * i) 8 bits)))) (genList id 4);
  in
    if !hasInfix ":" addr then addr
    else if run.base == 0 && run.len == 6 then "::${ipv4}"
    else if run.base == 0 && run.len == 5 && group 5 == 65535 then "::ffff:${ipv4}"
    else if run.len < 2 then hex groups
    else "${hex (sublist 0 run.base groups)}::${hex (sublist (run.base + run.len) 8 groups)}";

  # Bare numeric IP or CIDR range
  isIPAddressOrRange = value:
    isIPAddress value || matches "${ipv4}/${ipv4PrefixLen}" value || matches "${ipv6}/${ipv6PrefixLen}" value;

  # A fixed TCP port is an integer from 1 to 65535.
  nonZeroPort = lib.types.ints.between 1 65535;
  isPort = value: matches "[1-9][0-9]{0,4}" value && nonZeroPort.check (toInt value);
  withPort = checkHost: value: let
    # Colons in the host are only allowed inside IPv6 brackets.
    parts = if isString value then builtins.match "(\\[[^]]+]|[^:]+):([0-9]+)" value else null;
  in parts != null && isPort (last parts) && checkHost (head parts);

  # RFC 1123 / RFC 3696 host name. Refusing an all-digit final label keeps
  # malformed dotted-quads like `256.0.0.1` or `1.2.3` from matching.
  isHostname = value: let name = removeSuffix "." value; in
    isString value && stringLength name <= 253 && matches hostnamePattern name
    && builtins.match "[0-9]+" (last (splitString "." name)) == null;

  # An address type, with notes in parentheses after its description, which the
  # type error shows. `mergeTypes` merges two types of the same name through the
  # functor: `binOp` joins their notes, and `type` rebuilds the type with them.
  # Optional `normalize` canonicalizes accepted spellings before merging.
  mkAddressType = name: { description, check, normalize ? id }: let
    # Sorted and unique, so a type merged with itself keeps its description
    withNotes = rawNotes: let notes = sort lessThan (unique rawNotes); in mkOptionType {
      inherit name check;
      description = description + concatMapStrings (note: " (${note})") notes;
      merge = loc: defs:
        mergeEqualOption loc (map (def: def // { value = normalize def.value; }) defs);
      functor = defaultFunctor name // {
        type = payload: withNotes payload.notes;
        payload = { inherit notes; };
        binOp = a: b: { notes = a.notes ++ b.notes; };
      };
    };
  in withNotes [];

in {
  inherit mkAddressType ipAddressBits canonicalIPAddress isIPv4 isIPv6 isIPAddress;

  types = mapAttrs mkAddressType {
    # Accepts bare IPv4/IPv6 or bracketed IPv6 and normalizes to bare on merge.
    ipAddress = {
      description = "numeric IP address without a zone ID, like 127.0.0.1, ::1 or [::1], not a host name like localhost";
      check = value: isIPAddress value || isBracketedIPv6 value;
      normalize = unbracketIPv6;
    };
    ipAddressOrRange = {
      description = "numeric IP address or CIDR range without a zone ID, like 192.0.2.1, 192.0.2.0/24 or 2001:db8::/64";
      check = isIPAddressOrRange;
    };
    ipAddressWithPort = {
      description = "numeric IP address and port without a zone ID, like 127.0.0.1:9050 or [::1]:9050, not a host name";
      check = withPort (value: isIPv4 value || isBracketedIPv6 value);
    };
    hostname = {
      description = "host name without a port, like example.com or localhost";
      check = isHostname;
    };
    # Accepts IPv4, bare or bracketed IPv6, or host name; normalizes bracketed IPv6 to bare.
    host = {
      description = "numeric IP address without a zone ID or host name, like 127.0.0.1, ::1, [::1] or example.com";
      check = value: isIPAddress value || isBracketedIPv6 value || isHostname value;
      normalize = unbracketIPv6;
    };
    hostWithPort = {
      description = "host and port without a zone ID, like 127.0.0.1:10009, [::1]:10009 or example.com:10009";
      check = withPort (value: isIPv4 value || isBracketedIPv6 value || isHostname value);
    };
  } // {
    inherit nonZeroPort;
    # An address type with one more note
    withNote = note: type: type.functor.type { notes = type.functor.payload.notes ++ [ note ]; };
  };
}
