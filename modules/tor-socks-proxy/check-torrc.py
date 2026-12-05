# Fails for each line of the torrc that tor.service reads that Tor takes as
# SocksPolicy or %include. Tor sees every client of bitcoinix's SOCKS relay as
# the relay, so a SocksPolicy can't filter clients, and bitcoinix can't check
# included files for one. Checking the generated torrc also covers lines that a
# newline in any setting, path or flag adds.
#
# Like Tor 0.4.9, it reads the torrc up to the first NUL and drops every CR
# (read_file_to_str in src/lib/fs/files.c). The parser follows
# parse_config_line_from_str_verbose and config_get_lines_aux
# (src/lib/encoding/confline.c) and unescape_string (src/lib/encoding/cstring.c).
# So a `#` on a continued line comments out the rest of that line, and the
# value goes on with the next line.
#
# Usage: execStart=<tor.service's ExecStart> python3 check-torrc.py
import os
import sys

# TOR_ISSPACE
SPACE = " \t\n\v\f\r"
BLANK = " \t"
OCTAL = "01234567"
HEX = "0123456789abcdefABCDEF"
# The shortest key that Tor takes as SocksPolicy. Tor takes the option whose
# name matches the key, ignoring case, or else the first option, in
# case-insensitive order, whose name starts with the key (config_mgr_find_var
# in src/lib/confmgt/confmgt.c). SocksPolicy sorts before SocksPort, and
# "Socks" selects Socks4Proxy.
SOCKS_POLICY = "sockspolicy"
SOCKS_POLICY_MIN = len("socksp")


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


def quoted_end(text, pos):
    """Return the position after the quoted value at `pos`, like unescape_string."""
    pos += 1
    while True:
        char = char_at(text, pos)
        if char in ("", "\n"):
            raise ParseError("a quoted value has no closing quote")
        if char == '"':
            return pos + 1
        if char != "\\":
            pos += 1
            continue
        escaped = char_at(text, pos + 1)
        if escaped in ("x", "X"):
            if not (one_of(char_at(text, pos + 2), HEX) and one_of(char_at(text, pos + 3), HEX)):
                raise ParseError("a quoted value has an invalid escape")
            pos += 4
        elif one_of(escaped, OCTAL):
            pos += 2
            for _ in range(2):
                if one_of(char_at(text, pos), OCTAL):
                    pos += 1
        elif one_of(escaped, "nrt\"\\'"):
            pos += 2
        else:
            raise ParseError("a quoted value has an invalid escape")


def value_end(text, pos):
    """Return the position after the unquoted value at `pos`, with its continuations."""
    continuation = False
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
    return pos + 1 if char_at(text, pos) == "\n" else pos


def entries(text):
    """Yield the key and the text of each line that Tor reads from `text`."""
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
            pos = skip(text, quoted_end(text, pos), BLANK)
            if char_at(text, pos) not in ("", "#", "\n"):
                raise ParseError(f"line {text[start:pos]!r} has data after a quoted value")
        else:
            pos = value_end(text, pos)
        yield key, text[start:pos].rstrip(SPACE)
        if char_at(text, pos) == "#":
            pos = skip_to_newline(text, pos)


def refusal(key):
    # In a torrc, a leading `+` appends to an option and a `/` clears it
    if key[:1] in ("+", "/"):
        key = key[1:]
    if key == "%include":
        return "%include"
    lower = key.lower()
    if len(lower) >= SOCKS_POLICY_MIN and SOCKS_POLICY.startswith(lower):
        return "SocksPolicy"
    return None


def torrc_path(exec_start):
    words = exec_start.split()
    if len(words) != 3 or words[1] != "-f":
        sys.exit("Error: bitcoinix can't check Tor's configuration, because tor.service's "
                 f"ExecStart isn't `<tor> -f <torrc>`: {exec_start!r}")
    return words[2]


def main():
    path = torrc_path(os.environ["execStart"])
    with open(path, "rb") as torrc:
        # Tor reads the torrc as a C string and drops every CR
        text = torrc.read().split(b"\0", 1)[0].replace(b"\r", b"").decode("latin-1")
    try:
        errors = [f"Error: torrc line {line!r} is a {kind}"
                  for key, line in entries(text) if (kind := refusal(key))]
    except ParseError as error:
        sys.exit(f"Error: Tor can't read {path}: {error}")
    if errors:
        print("\n".join(errors), file=sys.stderr)
        sys.exit(
            "A SocksPolicy can't filter clients when bitcoinix holds Tor's SOCKS port with a "
            "systemd socket, because Tor sees every client as the relay, and bitcoinix can't "
            "check included files for one. Remove these lines from the Tor settings, where a "
            "newline in a value also starts a line, or set "
            "`services.tor.client.socksListenAddress.unix = null;` to let Tor bind its TCP "
            "port directly.")


main()
