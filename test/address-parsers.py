"""Compare Nix address predicates with Python ipaddress and libc inet_pton."""

import ipaddress
import json
import socket
import sys


def ip(text, version):
    try:
        address = ipaddress.ip_address(text)
    except ValueError:
        return False
    # Python accepts scope IDs; bitcoinix deliberately takes bare addresses.
    return address.version == version and "%" not in text


def libc_ip(text, version):
    try:
        socket.inet_pton(socket.AF_INET if version == 4 else socket.AF_INET6, text)
        return True
    except OSError:
        return False


def libc_canonical(text):
    """The spelling that `ss` prints, from glibc's inet_ntop."""
    for family in (socket.AF_INET, socket.AF_INET6):
        try:
            return socket.inet_ntop(family, socket.inet_pton(family, text))
        except OSError:
            pass
    return None


def ip_range(text):
    if "/" not in text:
        return ip(text, 4) or ip(text, 6)
    address, prefix = text.rsplit("/", 1)
    # Our range type accepts decimal CIDR lengths without leading zeros,
    # whereas ip_network also accepts dotted masks and padded prefix lengths.
    if not prefix.isascii() or not prefix.isdecimal() or str(int(prefix)) != prefix:
        return False
    if not (ip(address, 4) or ip(address, 6)):
        return False
    try:
        ipaddress.ip_network(text, strict=False)
        return True
    except ValueError:
        return False


def endpoint(text):
    host, sep, port = text.rpartition(":")
    if not sep or not port.isascii() or not port.isdecimal():
        return False
    if str(int(port)) != port or not 1 <= int(port) <= 65535:
        return False
    if host.startswith("[") and host.endswith("]"):
        return ip(host[1:-1], 6)
    return ip(host, 4)


with open(sys.argv[1]) as source:
    cases = json.load(source)
for case in cases:
    text = case["text"]
    for version in (4, 6):
        expected = ip(text, version)
        assert libc_ip(text, version) == expected, ("reference parsers disagree", text, version)
        assert case[f"ipv{version}"] == expected, ("IP mismatch", text, version, case)
    assert case["range"] == ip_range(text), ("CIDR mismatch", case)
    assert case["endpoint"] == endpoint(text), ("endpoint mismatch", case)
    assert case["canonical"] == libc_canonical(text), ("canonical spelling mismatch", case)
print(f"{len(cases)} generated and boundary cases matched the reference parsers")
