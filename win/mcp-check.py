"""Start a server from ~/.agents/mcp.json and prove it answers.

Usage: python mcp-check.py filesystem|playwright
Exit code 0 and the word PASS when the server starts and answers.
"""
import json
import os
import subprocess
import sys
import time

CONFIG = os.path.join(os.path.expanduser("~"), ".agents", "mcp.json")


def talk(cmd, calls, timeout=180):
    p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                         stderr=subprocess.DEVNULL, text=True, encoding="utf-8",
                         errors="replace", bufsize=1)

    def send(obj):
        p.stdin.write(json.dumps(obj) + "\n")
        p.stdin.flush()

    def wait_for(want, limit):
        end = time.time() + limit
        while time.time() < end:
            line = p.stdout.readline()
            if not line:
                return None
            s = line.strip()
            if not s.startswith("{"):
                continue
            try:
                msg = json.loads(s)
            except Exception:
                continue
            if msg.get("id") == want:
                return msg
        return None

    send({"jsonrpc": "2.0", "id": 1, "method": "initialize",
          "params": {"protocolVersion": "2024-11-05", "capabilities": {},
                     "clientInfo": {"name": "selftest", "version": "1"}}})
    init = wait_for(1, timeout)
    if not init or "result" not in init:
        p.terminate()
        return False, "no answer to initialize"
    send({"jsonrpc": "2.0", "method": "notifications/initialized", "params": {}})
    server = init["result"].get("serverInfo", {}).get("name", "?")
    detail = "server=%s" % server
    for i, (name, args) in enumerate(calls, start=2):
        send({"jsonrpc": "2.0", "id": i, "method": "tools/call",
              "params": {"name": name, "arguments": args}})
        res = wait_for(i, timeout)
        if not res or "result" not in res:
            p.terminate()
            return False, detail + " / %s failed" % name
        if res["result"].get("isError"):
            p.terminate()
            return False, detail + " / %s error" % name
        detail += " / %s ok" % name
    p.terminate()
    return True, detail


def main():
    which = (sys.argv[1] if len(sys.argv) > 1 else "filesystem").lower()
    with open(CONFIG, encoding="utf-8") as f:
        cfg = json.load(f)
    if which not in cfg["mcpServers"]:
        print("FAIL server '%s' not in %s" % (which, CONFIG))
        return 1
    srv = cfg["mcpServers"][which]
    cmd = [srv["command"]] + srv["args"]

    if which == "filesystem":
        calls = [("list_allowed_directories", {})]
    elif which == "playwright":
        calls = [("browser_navigate", {"url": "https://example.com"}),
                 ("browser_snapshot", {})]
    else:
        calls = []

    ok, detail = talk(cmd, calls)
    print(("PASS " if ok else "FAIL ") + which + " " + detail)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
