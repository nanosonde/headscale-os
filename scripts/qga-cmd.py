#!/usr/bin/env python3
"""Send one command to a QEMU guest agent over its host-side UNIX socket.

    qga-cmd.py <socket> <command> [json-arguments]

Prints the JSON reply ({"return": ...} or {"error": ...}) and exits 0 on
"return", 1 on "error", 2 on timeout / connection problems. Used by
qemu-smoketest.sh.
"""
import json
import random
import socket
import sys
import time


def main():
    if len(sys.argv) not in (3, 4):
        print(__doc__.strip(), file=sys.stderr)
        return 2
    path, cmd = sys.argv[1], sys.argv[2]
    args = json.loads(sys.argv[3]) if len(sys.argv) == 4 else None

    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(10)
    try:
        s.connect(path)
        f = s.makefile("rwb", buffering=0)

        # guest-sync discards stale data in the channel and confirms the agent listens
        sync_id = random.randint(1, 2**31)
        f.write(json.dumps({"execute": "guest-sync", "arguments": {"id": sync_id}}).encode() + b"\n")
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            line = f.readline()
            if not line:
                return 2
            try:
                if json.loads(line).get("return") == sync_id:
                    break
            except ValueError:
                continue
        else:
            return 2

        req = {"execute": cmd}
        if args is not None:
            req["arguments"] = args
        f.write(json.dumps(req).encode() + b"\n")
        if cmd == "guest-shutdown":
            # no reply on success: the guest goes down
            print("{}")
            return 0
        reply = json.loads(f.readline())
    except (OSError, ValueError) as e:
        print(f"qga: {e}", file=sys.stderr)
        return 2
    print(json.dumps(reply))
    return 0 if "return" in reply else 1


if __name__ == "__main__":
    sys.exit(main())
