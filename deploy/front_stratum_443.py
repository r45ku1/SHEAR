#!/usr/bin/env python3
"""Move public nginx :443 to loopback :8443 so stream preread can own :443.

The edge (nginx-stratum-edge.conf) sends the PROXY protocol header, so every
8443 listen line also takes `proxy_protocol` (Q1, c1120 round 4).
Dry-run prints the rewritten listen lines. --apply is for the pool host.
"""
import os
import re
import sys

SKIP_DIRS = {"bak", "backup"}

# A listen line read as tokens (PE-84: never a substring): the address, its parameters, then the
# semicolon and anything after it.
LISTEN = re.compile(r"^(\s*listen\s+)([^\s;]+)((?:\s+[^\s;]+)*)(\s*;.*)$")
PUBLIC_443 = {"443": "127.0.0.1:8443", "[::]:443": "[::1]:8443"}


def port_of(addr):
    """The port of a listen address: `443`, `127.0.0.1:443`, `[::]:443`."""
    if addr.startswith("["):
        tail = addr.rsplit("]:", 1)[1] if "]:" in addr else ""
    else:
        tail = addr.rsplit(":", 1)[-1]
    return tail if tail.isdigit() else ""


def with_proxy_protocol(params):
    """Add proxy_protocol after `ssl` (or first) in a listen line's parameter tokens."""
    if "proxy_protocol" in params:
        return params
    at = params.index("ssl") + 1 if "ssl" in params else 0
    return params[:at] + ["proxy_protocol"] + params[at:]


def rewrite_listen_line(line):
    """Only port 443 on the public addresses moves to 8443, and only a port-8443 line takes
    proxy_protocol. Any other listen line, a comment, or another port is left as it was."""
    body = line
    nl = ""
    if body.endswith("\n"):
        nl = "\n"
        body = body[:-1]
    m = LISTEN.match(body)
    if not m:
        return line
    head, addr, rest, tail = m.groups()
    params = rest.split()
    port = port_of(addr)
    if port == "8443":
        moved = addr
    elif port == "443" and addr in PUBLIC_443:
        moved = PUBLIC_443[addr]
    else:
        return line
    nxt = with_proxy_protocol(params)
    if moved == addr and nxt == params:
        return line
    return head + " ".join([moved] + nxt) + tail + nl


def rewrite_text(text):
    return "".join(rewrite_listen_line(line) for line in text.splitlines(keepends=True))


def main(argv):
    if "--self-test" in argv:
        sample = "    listen 443 ssl; # managed by Certbot\n    listen [::]:443 ssl ipv6only=on;\n    listen 80;\n"
        out = rewrite_text(sample)
        assert "listen 127.0.0.1:8443 ssl proxy_protocol;" in out, out
        assert "listen [::1]:8443 ssl proxy_protocol ipv6only=on;" in out, out
        assert "listen 80;" in out, out
        moved = rewrite_text("    listen 127.0.0.1:8443 ssl;\n")
        assert moved == "    listen 127.0.0.1:8443 ssl proxy_protocol;\n", moved
        again = rewrite_text(out)
        assert again == out
        for kept in ("    listen 4433 ssl;\n", "    listen [::]:4433;\n", "    listen 18443 ssl;\n"):
            assert rewrite_text(kept) == kept, kept
        print("REWRITE_OK")
        return 0
    root = argv[1] if len(argv) > 1 else "/etc/nginx/sites-enabled"
    apply = "--apply" in argv
    changed = 0
    for name in sorted(os.listdir(root)):
        path = os.path.join(root, name)
        if not os.path.isfile(path):
            continue
        raw = open(path, encoding="utf-8", errors="replace").read()
        nxt = rewrite_text(raw)
        if nxt == raw:
            continue
        changed += 1
        print("REWRITE", name)
        if apply:
            with open(path, "w", encoding="utf-8", newline="\n") as f:
                f.write(nxt)
    print("CHANGED", changed, "APPLY" if apply else "DRY")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
