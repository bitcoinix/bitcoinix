# Checks the torrc that tor.service reads the way Tor reads it, and fails for
# each line that breaks bitcoinix's SOCKS relay:
# - A line that Tor takes as SocksPolicy or %include. Tor sees every client of
#   the relay as the relay, so a SocksPolicy can't filter clients, and bitcoinix
#   can't check included files for one.
# - Tor's SOCKS ports. Tor must listen on the relay's Unix socket and must not
#   bind the TCP address and port that systemd holds. Tor can't bind them while
#   systemd holds them, and then fails, so SOCKS fails too.
# - A line that assigns a value to SocksPortLines. Tor refuses it, also when a
#   later line clears SocksPort, and then doesn't start, so SOCKS fails too.
# Checking the generated torrc also covers lines that a newline in any setting,
# path or flag adds.
#
# Like Tor 0.4.9, it reads the torrc up to the first NUL and drops every CR
# (read_file_to_str in src/lib/fs/files.c). The parser follows
# parse_config_line_from_str_verbose and config_get_lines_aux
# (src/lib/encoding/confline.c) and unescape_string (src/lib/encoding/cstring.c).
# So a `#` on a continued line comments out the rest of that line, and the
# value goes on with the next line. The SOCKS ports follow config_assign_line
# (src/lib/confmgt/confmgt.c) and port_parse_config (src/app/config/config.c).
#
# Usage: execStart=<tor.service's ExecStart> relaySocket=<path>
#        socksAddress=<IP address> socksPort=<port> python3 check-torrc.py
import ipaddress
import os
import re
import sys

# TOR_ISSPACE
SPACE = " \t\n\v\f\r"
BLANK = " \t"
OCTAL = "01234567"
HEX = "0123456789abcdefABCDEF"
ESCAPES = {"n": "\n", "r": "\r", "t": "\t", '"': '"', "\\": "\\", "'": "'"}
# The options checked here, with the shortest key that Tor takes for each. Tor
# takes the option whose name matches the key, ignoring case, or else the first
# option, in case-insensitive order, whose name starts with the key
# (config_mgr_find_var in src/lib/confmgt/confmgt.c). "Socks" selects
# Socks4Proxy, SocksPolicy sorts before SocksPort and "__S" selects __SbwsExit.
# Each port option also has the alias __SocksPort, and the virtual option
# SocksPortLines, which a torrc can only clear (VPORT in src/app/config/config.c).
# Tor refuses a value for it ("Cannot assign directly to virtual option",
# linelist_kv_virt_noparse in src/lib/confmgt/type_defs.c), and skips an empty
# value (config_assign_line).
OPTIONS = [("SocksPolicy", "SocksP"), ("SocksPort", "SocksPor"),
           ("SocksPortLines", "SocksPortL"), ("__SocksPort", "__So")]
SOCKS_PORT = ("SocksPort", "SocksPortLines", "__SocksPort")
# Tor's SocksPort without a line in the torrc, and the address of a bare port
DEFAULT_ADDRESS = "127.0.0.1"
DEFAULT_PORT = 9050


class ParseError(Exception):
    pass


def char_at(text, pos):
    return text[pos] if pos < len(text) else ""


def one_of(char, chars):
    return char != "" and char in chars


def skip(text, pos, chars):
    while one_of(char_at(text, pos), chars):
        pos += 1
    return pos


def skip_to_newline(text, pos):
    while char_at(text, pos) not in ("", "\n"):
        pos += 1
    return pos


def unquote(text, pos):
    """Return the quoted value at `pos` and the position after it, like unescape_string."""
    value, pos = [], pos + 1
    while (char := char_at(text, pos)) != '"':
        if char in ("", "\n"):
            raise ParseError("a quoted value has no closing quote")
        escaped = char_at(text, pos + 1) if char == "\\" else ""
        if char != "\\":
            value.append(char)
            pos += 1
        elif escaped in ("x", "X") and all(one_of(char_at(text, pos + i), HEX) for i in (2, 3)):
            value.append(chr(int(text[pos + 2:pos + 4], 16)))
            pos += 4
        elif one_of(escaped, OCTAL):
            end = skip(text, pos + 1, OCTAL)
            end = min(end, pos + 4)
            if int(text[pos + 1:end], 8) > 255:
                raise ParseError("a quoted value has an invalid escape")
            value.append(chr(int(text[pos + 1:end], 8)))
            pos = end
        elif escaped in ESCAPES:
            value.append(ESCAPES[escaped])
            pos += 2
        else:
            raise ParseError("a quoted value has an invalid escape")
    return "".join(value), pos + 1


def unquoted(text, pos):
    """Return the unquoted value at `pos`, with its continuations, and the position after its line."""
    start, continuation = pos, False
    while char_at(text, pos) not in ("", "\n") and (char_at(text, pos) != "#" or continuation):
        if text.startswith("\\\n", pos):
            continuation = True
            pos += 2
        elif char_at(text, pos) == "#":
            pos = skip_to_newline(text, pos + 1)
            if char_at(text, pos) == "\n":
                pos += 1
        else:
            pos += 1
    value = text[start:pos].rstrip(SPACE)
    if continuation:
        value = re.sub(r"#[^\n]*\n?|\\\n", "", value)
    return value, pos + 1 if char_at(text, pos) == "\n" else pos


def entries(text):
    """Yield the key, the text and the value of each line that Tor reads from `text`."""
    pos = 0
    while True:
        # Skip whitespace and comments
        while True:
            pos = skip(text, pos, SPACE)
            if char_at(text, pos) != "#":
                break
            pos = skip_to_newline(text, pos)
        if pos >= len(text):
            return
        start = pos
        while (char_at(text, pos) not in ("", "#") and not one_of(char_at(text, pos), SPACE)
               and not text.startswith("\\\n", pos)):
            pos += 1
        key = text[start:pos]
        pos = skip(text, pos, BLANK)
        if char_at(text, pos) == '"':
            # Tor's check for a CRLF here never applies to a torrc without CRs
            value, pos = unquote(text, pos)
            pos = skip(text, pos, BLANK)
            if char_at(text, pos) not in ("", "#", "\n"):
                raise ParseError(f"line {text[start:pos]!r} has data after a quoted value")
            # Tor keeps the value as a C string
            value = value.split("\0", 1)[0]
        else:
            value, pos = unquoted(text, pos)
        yield key, text[start:pos].rstrip(SPACE), value
        if char_at(text, pos) == "#":
            pos = skip_to_newline(text, pos)


def option(key):
    """Return whether `key` clears its option, and the option checked here that Tor takes it for."""
    # In a torrc, a leading `+` appends to an option and a `/` clears it
    clears = key[:1] == "/"
    if key[:1] in ("+", "/"):
        key = key[1:]
    if key == "%include":
        return clears, "%include"
    lower = key.lower()
    for name, shortest in OPTIONS:
        if len(lower) >= len(shortest) and name.lower().startswith(lower):
            return clears, name
    return clears, None


def c_long(text, low, high):
    """Parse `text` like tor_parse_long in base 10, or return None."""
    number = re.fullmatch(r"[ \t\n\v\f\r]*([+-]?[0-9]+)", text)
    if number is None or not low <= int(number[1]) <= high:
        return None
    return int(number[1])


def eat_whitespace(text, pos):
    """Skip blanks, newlines and comments, like eat_whitespace in src/lib/string/util_string.c."""
    while char_at(text, pos) == "#" or one_of(char_at(text, pos), " \t\n\r"):
        pos = skip_to_newline(text, pos) if char_at(text, pos) == "#" else pos + 1
    return pos


def listener(value):
    """Return what a SocksPort value makes Tor listen on, like port_parse_config: ("unix", path),
    ("tcp", address or None for a host name, port), or None for a disabled or automatic port."""
    pos = eat_whitespace(value, 0)
    if value.startswith('unix:"', pos):
        path, _ = unquote(value, pos + len("unix:"))
        if "\0" in path:
            raise ParseError(f"SocksPort {value!r} has a NUL in its path")
        return ("unix", path)
    unix = value.startswith("unix:", pos)
    pos += len("unix:") if unix else 0
    # Up to find_whitespace
    addrport = re.match(r"[^# \t\r\n]*", value[pos:])[0]
    if unix:
        return ("unix", addrport)
    if addrport.lower() == "auto" or addrport.lower().endswith(":auto"):
        return None
    port = c_long(addrport, 0, 65535)
    if port is not None:
        return ("tcp", ip(DEFAULT_ADDRESS), port) if port else None
    host, _, port = addrport.rpartition(":")
    port = c_long(port, 1, 65535)
    if not host or port is None:
        raise ParseError(f"SocksPort {value!r} has no valid port")
    return ("tcp", numeric(host), port)


def ip(text):
    """Return an IP address, an IPv4-mapped one as the IPv4 address that it reaches."""
    address = ipaddress.ip_address(text)
    return address.ipv4_mapped or address if address.version == 6 else address


def numeric(host):
    """Return a numeric SocksPort host, IPv6 in brackets, as an address, or None for a name."""
    bracketed = host.startswith("[") and host.endswith("]")
    text = host[1:-1] if bracketed else host
    try:
        valid = ipaddress.ip_address(text).version == (6 if bracketed else 4)
    except ValueError:
        valid = False
    return ip(text) if valid else None


def binds(endpoint, held):
    """Whether Tor listening on `endpoint` takes `held`, the address and port that systemd holds."""
    if endpoint is None or endpoint[0] != "tcp" or endpoint[2] != held[1]:
        return False
    host, address = endpoint[1], held[0]
    # Tor resolves a host name, which can give the held address
    return (host is None or host == address
            or host.version == address.version and (host.is_unspecified or address.is_unspecified))


def socks_errors(socks_lines, relay, held):
    """Return an error for each problem with the SocksPort lines that Tor uses."""
    address, port = held
    shown = f"[{address}]:{port}" if address.version == 6 else f"{address}:{port}"
    errors = [f"Error: torrc line {line!r} makes Tor bind {shown}, which systemd holds"
              for line, value in socks_lines if binds(listener(value), held)]
    if not socks_lines and binds(("tcp", ip(DEFAULT_ADDRESS), DEFAULT_PORT), held):
        errors.append(f"Error: the torrc has no SocksPort, so Tor binds {DEFAULT_ADDRESS}:"
                      f"{DEFAULT_PORT}, which systemd holds")
    if ("unix", relay) not in [listener(value) for _, value in socks_lines]:
        errors.append(f"Error: no SocksPort in the torrc listens on the relay's socket unix:{relay}")
    return errors


def check(text, relay, held):
    """Return the errors for the policy lines, for the values of SocksPortLines and for the SOCKS
    ports of `text`."""
    policy, port_lines, socks_lines = [], [], []
    for key, line, value in entries(text):
        clears, name = option(key)
        if name in ("SocksPolicy", "%include"):
            policy.append(f"Error: torrc line {line!r} is a {name}")
        elif name in SOCKS_PORT and clears:
            socks_lines = []
        # Tor skips an empty value
        elif name == "SocksPortLines" and value:
            port_lines.append(f"Error: torrc line {line!r} assigns a value to SocksPortLines")
        elif name in SOCKS_PORT and value:
            socks_lines.append((line, value))
    return policy, port_lines, socks_errors(socks_lines, relay, held)


def torrc_path(exec_start):
    words = exec_start.split()
    if len(words) != 3 or words[1] != "-f":
        sys.exit("Error: bitcoinix can't check Tor's configuration, because tor.service's "
                 f"ExecStart isn't `<tor> -f <torrc>`: {exec_start!r}")
    return words[2]


def main():
    path = torrc_path(os.environ["execStart"])
    relay, address = os.environ["relaySocket"], os.environ["socksAddress"]
    with open(path, "rb") as torrc:
        # Tor reads the torrc as a C string and drops every CR
        text = torrc.read().split(b"\0", 1)[0].replace(b"\r", b"").decode("latin-1")
    try:
        policy, port_lines, socks = check(text, relay, (ip(address), int(os.environ["socksPort"])))
    except ParseError as error:
        sys.exit(f"Error: Tor can't read {path}: {error}")
    if policy or port_lines or socks:
        print("\n".join(policy + port_lines + socks), file=sys.stderr)
    reasons = []
    if policy:
        reasons.append(
            "A SocksPolicy can't filter clients when bitcoinix holds Tor's SOCKS port with a "
            "systemd socket, because Tor sees every client as the relay, and bitcoinix can't "
            "check included files for one. Remove these lines from the Tor settings, where a "
            "newline in a value also starts a line.")
    if socks:
        reasons.append(
            "bitcoinix holds services.tor.client.socksListenAddress with a systemd socket and "
            f"relays it to Tor's Unix socket {relay}. So Tor must listen on that socket and must "
            "not bind the TCP address and port itself, which fails while systemd holds them. "
            "Keep the SocksPort that bitcoinix sets in services.tor.settings.SOCKSPort.")
    # Tor refuses a value for SocksPortLines in both modes, so this alternative
    # wouldn't let it start
    if reasons and not port_lines:
        reasons.append("Or set `services.tor.client.socksListenAddress.unix = null;` to let Tor "
                       "bind its TCP port directly.")
    if port_lines:
        reasons.append(
            "Tor refuses a value for SocksPortLines, so Tor doesn't start. Remove these lines from "
            "the Tor settings, where a newline in a value also starts a line, and set Tor's "
            "SocksPort lines with `services.tor.settings.SOCKSPort`.")
    if reasons:
        sys.exit(" ".join(reasons))


main()
