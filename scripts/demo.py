#!/usr/bin/env python3
"""Generate isolated demo credentials and exercise the MCP endpoint."""

import argparse
import hashlib
import http.client
import json
import os
import secrets
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PRACTICE = ROOT / ".local"
PRINCIPALS = ("north-viewer", "north-reviewer", "south-reviewer")
VERSION = "2025-06-18"


def write_private(path, content):
    with open(path, "x", opener=lambda name, flags: os.open(name, flags, 0o600)) as handle:
        handle.write(content + "\n")


def init(environment):
    PRACTICE.mkdir(mode=0o700, exist_ok=True)
    destination = PRACTICE / environment
    if destination.exists():
        raise SystemExit(f"{destination} already exists")
    with tempfile.TemporaryDirectory(dir=PRACTICE) as staging:
        credentials = Path(staging) / "credentials"
        credentials.mkdir(mode=0o700)
        hashes = {}
        for principal in PRINCIPALS:
            token = secrets.token_urlsafe(32)
            write_private(credentials / f"{principal}.token", token)
            hashes[principal] = hashlib.sha256(token.encode()).hexdigest()
        write_private(credentials / "digests.json", json.dumps(hashes, indent=2))
        write_private(credentials / "terraform.tfvars.json",
                      json.dumps({"principal_token_digests": hashes}, indent=2))
        credentials.rename(destination)
    print(f"Created environment credentials in {destination.relative_to(ROOT)}")


class MCP:
    def __init__(self, port, token=None):
        self.port = port
        self.headers = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream"}
        if token:
            self.headers["Authorization"] = f"Bearer {token}"
        self.counter = 0

    def post(self, method, params=None, *, notification=False):
        self.counter += 1
        request = {"jsonrpc": "2.0", "method": method, "params": params or {}}
        if not notification:
            request["id"] = self.counter
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=30)
        try:
            conn.request("POST", "/mcp", json.dumps(request), self.headers)
            reply = conn.getresponse()
            body = reply.read()
            return reply.status, json.loads(body) if body else None
        finally:
            conn.close()

    def initialize(self):
        status, reply = self.post("initialize", {
            "protocolVersion": VERSION, "clientInfo": {"name": "partner-demo", "version": "0.1"},
            "capabilities": {},
        })
        check(status == 200 and reply["result"]["protocolVersion"] == VERSION, "MCP initialization")
        self.headers["MCP-Protocol-Version"] = VERSION
        check(self.post("notifications/initialized", notification=True) == (202, None),
              "MCP initialized notification")

    def result(self, method, params=None):
        status, reply = self.post(method, params)
        check(status == 200 and "result" in reply, method)
        return reply["result"]

    def call(self, name, **arguments):
        return self.result("tools/call", {"name": name, "arguments": arguments})


def check(condition, label):
    if not condition:
        raise SystemExit(f"FAIL {label}")


def smoke(environment, port, expect_offline):
    if expect_offline:
        try:
            MCP(port).post("ping")
        except ConnectionRefusedError:
            print("PASS loopback port closed")
            return
        raise SystemExit("FAIL loopback port accepted a connection")

    def client(principal):
        token = (PRACTICE / environment / f"{principal}.token").read_text().strip()
        conn = MCP(port, token)
        conn.initialize()
        return conn

    check(MCP(port).post("ping")[0] == 401, "anonymous denied")
    viewer = client("north-viewer")
    reviewer = client("north-reviewer")
    south = client("south-reviewer")
    check([tool["name"] for tool in viewer.result("tools/list")["tools"]] == ["get_case_status"],
          "viewer discovery scope")
    check(viewer.call("get_case_status", case_id="CASE-1001")["structuredContent"]
          == {"status": "waiting_documents", "priority": "high", "queue": "intake"}, "field projection")
    check(viewer.call("summarize_case", case_id="CASE-1001").get("isError"), "viewer summary denied")
    check(viewer.call("get_case_status", case_id="CASE-1002")
          == viewer.call("get_case_status", case_id="CASE-9999"), "unassigned case is indistinguishable")
    check(reviewer.call("get_case_status", case_id="CASE-2001").get("isError"), "cross-tenant denied")
    check(south.call("get_case_status", case_id="CASE-2001")["structuredContent"]["status"] == "closed",
          "south case allowed")
    program = 'status("CASE-1002")\nsummarize("CASE-1001")'
    results = reviewer.call("execute_case_plan", program=program)["structuredContent"]["results"]
    check(results[0]["queue"] == "review" and len(results[1]["summary"].split(". ")) == 3,
          "bounded Code Mode composition")
    check(reviewer.call("execute_case_plan", program='status("CASE-2001")').get("isError"),
          "Code Mode cross-tenant denied")
    print("PASS authentication, scoped discovery, tool/record/tenant denial, PII projection, summary and Code Mode")
    print(results[1]["summary"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=("init", "smoke"))
    parser.add_argument("environment", choices=("exp", "preprod", "prod"), default="exp", nargs="?")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--expect-offline", action="store_true")
    args = parser.parse_args()
    if args.command == "init":
        init(args.environment)
    else:
        smoke(args.environment, args.port, args.expect_offline)


if __name__ == "__main__":
    main()
