"""Call a tool on a server from ~/.agents/mcp.json, right now.

One call:
    python mcp-call.py filesystem list_allowed_directories
    python mcp-call.py playwright browser_navigate '{"url": "https://example.com"}'

Several calls in one session (the browser keeps its page between them):
    python mcp-call.py --script steps.json

steps.json:  [{"tool": "browser_navigate", "arguments": {"url": "https://example.com"}},
              {"tool": "browser_take_screenshot", "arguments": {"filename": "shot.png"}}]
Add "server": "filesystem" in a step to use the other server.

Prints the text each tool returns. Exit code 0 when every call succeeded.
"""
import json
import os
import subprocess
import sys
import time

CONFIG = os.path.join(os.path.expanduser("~"), ".agents", "mcp.json")


class Session:
    def __init__(self, cmd):
        self.p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  stderr=subprocess.DEVNULL, text=True, encoding="utf-8",
                                  errors="replace", bufsize=1)
        self.next_id = 0

    def send(self, obj):
        self.p.stdin.write(json.dumps(obj) + "\n")
        self.p.stdin.flush()

    def wait_id(self, want, timeout=240):
        end = time.time() + timeout
        while time.time() < end:
            line = self.p.stdout.readline()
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

    def initialize(self):
        self.next_id += 1
        self.send({"jsonrpc": "2.0", "id": self.next_id, "method": "initialize",
                   "params": {"protocolVersion": "2024-11-05", "capabilities": {},
                              "clientInfo": {"name": "mcp-call", "version": "1"}}})
        reply = self.wait_id(self.next_id)
        self.send({"jsonrpc": "2.0", "method": "notifications/initialized", "params": {}})
        return reply is not None and "result" in reply

    def call(self, tool, args):
        self.next_id += 1
        self.send({"jsonrpc": "2.0", "id": self.next_id, "method": "tools/call",
                   "params": {"name": tool, "arguments": args}})
        return self.wait_id(self.next_id)

    def close(self):
        try:
            self.p.terminate()
        except Exception:
            pass


def load_servers():
    with open(CONFIG, encoding="utf-8") as f:
        cfg = json.load(f)
    out = {}
    for name, srv in cfg["mcpServers"].items():
        out[name] = [srv["command"]] + srv["args"]
    return out


def print_result(reply, tool):
    if not reply:
        print("FAIL %s: no reply" % tool)
        return False
    if "error" in reply:
        print("FAIL %s: %s" % (tool, reply["error"].get("message", "error")))
        return False
    result = reply.get("result", {})
    if result.get("isError"):
        text = " ".join(c.get("text", "") for c in result.get("content", []))
        print("FAIL %s: %s" % (tool, text[:300]))
        return False
    for item in result.get("content", []):
        if item.get("type") == "text":
            print(item.get("text", ""))
        elif item.get("type") == "image":
            print("[image %s, %s bytes]" % (item.get("mimeType"), len(item.get("data", ""))))
    return True


def main(argv):
    servers = load_servers()

    if argv and argv[0] == "--script":
        steps = json.load(open(argv[1], encoding="utf-8"))
        ok = True
        sessions = {}
        for step in steps:
            name = step.get("server", "playwright")
            if name not in servers:
                print("FAIL unknown server %s" % name)
                return 1
            if name not in sessions:
                sessions[name] = Session(servers[name])
                if not sessions[name].initialize():
                    print("FAIL %s did not start" % name)
                    return 1
            print("== %s %s" % (name, step["tool"]))
            ok = print_result(sessions[name].call(step["tool"], step.get("arguments", {})), step["tool"]) and ok
        for s in sessions.values():
            s.close()
        return 0 if ok else 1

    if len(argv) < 2:
        print(__doc__)
        return 2
    name, tool = argv[0], argv[1]
    args = json.loads(argv[2]) if len(argv) > 2 else {}
    if name not in servers:
        print("FAIL unknown server %s (have: %s)" % (name, ", ".join(servers)))
        return 2
    s = Session(servers[name])
    if not s.initialize():
        print("FAIL %s did not start" % name)
        return 1
    ok = print_result(s.call(tool, args), tool)
    s.close()
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
