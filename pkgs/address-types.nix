# Numeric IP addresses: predicates and option types. They don't depend on
# `config` or `pkgs`, so tests can import this file with `lib` alone.
# `nix-bitcoin.lib` includes them.
lib:

with lib;
let
  # No leading zero, which some parsers read as octal
  octet = "(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])";
  ipv4 = "${octet}([.]${octet}){3}";

  # `IPv6address` of RFC 3986, section 3.2.2, the text forms of RFC 4291,
  # section 2.2. `::` stands for one or more groups of zeros.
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

  # `builtins.match` matches the whole string
  matches = regex: value: isString value && builtins.match regex value != null;

  isIPv4 = matches ipv4;
  isIPv6 = matches ipv6;
  isIPAddress = value: isIPv4 value || isIPv6 value;

  # An address type, with notes in parentheses after its description, which the
  # type error shows. `mergeTypes` merges two types of the same name through the
  # functor: `binOp` joins their notes, and `type` rebuilds the type with them.
  addressType = { name, description, check }: let
    # Sorted and unique, so a type merged with itself keeps its description
    withNotes = rawNotes: let notes = sort lessThan (unique rawNotes); in mkOptionType {
      inherit name check;
      description = description + concatMapStrings (note: " (${note})") notes;
      merge = mergeEqualOption;
      functor = defaultFunctor name // {
        type = payload: withNotes payload.notes;
        payload = { inherit notes; };
        binOp = a: b: { notes = a.notes ++ b.notes; };
      };
    };
  in withNotes [];
in {
  inherit isIPv4 isIPv6 isIPAddress;

  types = {
    ipAddress = addressType {
      name = "ipAddress";
      description = "numeric IP address without a zone ID, like 127.0.0.1 or ::1, not a host name like localhost";
      check = isIPAddress;
    };
    # For a setting that joins the address and a port as `host:port`
    ipAddressOrBracketedIPv6 = addressType {
      name = "ipAddressOrBracketedIPv6";
      description = "numeric IP address without a zone ID, like 127.0.0.1, ::1 or [::1], not a host name like localhost";
      check = value: isIPAddress value || matches "\\[${ipv6}]" value;
    };
    # An address type with one more note
    withNote = note: type: type.functor.type { notes = type.functor.payload.notes ++ [ note ]; };
  };
}
