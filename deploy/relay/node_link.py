"""Create a private PendingNet node link with an IP address and TLS public key."""
import argparse
import base64
import ipaddress
import os
import plistlib
from pathlib import Path
from urllib.parse import urlsplit, urlunsplit


def write_link(source, public_key, address, name, output, http2_port):
    payloads = plistlib.loads(source.read_bytes())["PayloadContent"]
    if len(payloads) != 1 or len(payloads[0]["Relays"]) != 1:
        raise ValueError("expected a single node")
    relay = payloads[0]["Relays"][0]
    host = f"[{address}]" if address.version == 6 else str(address)
    node = {}
    for key in ("HTTP2RelayURL", "HTTP3RelayURL"):
        if key not in relay or (http2_port is not None and key != "HTTP2RelayURL"):
            continue
        url = urlsplit(relay[key])
        if url.scheme != "https" or url.username or url.password or url.query or url.fragment:
            raise ValueError("invalid Relay endpoint")
        port = http2_port or url.port or 443
        node[key] = urlunsplit(("https", f"{host}:{port}", url.path, "", ""))
    if not node:
        raise ValueError("missing Relay endpoint")
    node["RawPublicKeys"] = [public_key.read_bytes()]
    if "AdditionalHTTPHeaderFields" in relay:
        node["AdditionalHTTPHeaderFields"] = relay["AdditionalHTTPHeaderFields"]
    profile = {
        "PayloadType": "Configuration",
        "PayloadDisplayName": name,
        "PayloadContent": [{"PayloadType": "com.apple.relay.managed", "Relays": [node]}],
    }
    data = plistlib.dumps(profile, fmt=plistlib.FMT_BINARY)
    token = base64.urlsafe_b64encode(data).decode("ascii").rstrip("=")
    if len(token) > 32_768:
        raise ValueError("node link is too large")
    fd = os.open(output, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w", encoding="ascii") as handle:
        handle.write(f"pendingnet://relay?config={token}\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--profile", required=True, type=Path)
    parser.add_argument("--public-key", required=True, type=Path)
    parser.add_argument("--ip", required=True, type=ipaddress.ip_address)
    parser.add_argument("--name", required=True)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--http2-port", type=int, help="emit only the HTTP/2 endpoint at this port")
    args = parser.parse_args()
    if args.http2_port is not None and not 1 <= args.http2_port <= 65535:
        parser.error("HTTP/2 port must be between 1 and 65535")
    try:
        write_link(args.profile, args.public_key, args.ip, args.name, args.output, args.http2_port)
    except (OSError, ValueError, KeyError, TypeError):
        parser.exit(1, "Could not create the private node link. Check the input and output files.\n")


if __name__ == "__main__":
    main()
