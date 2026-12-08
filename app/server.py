"""Stateless MCP Streamable HTTP on IPv4 loopback."""

import argparse
import json
import logging
import re
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import BoundedSemaphore
from uuid import uuid4

from app.reviewer import BedrockReviewer, fixture_review
from app.service import TOOLS, CaseService, ToolError

PROTOCOL_VERSION = "2025-06-18"
MAX_BODY = 4096
AUDIT = logging.getLogger("mcp.audit")


def _unique_object(pairs):
    result = {}
    for name, value in pairs:
        if name in result:
            raise ValueError("Duplicate JSON member")
        result[name] = value
    return result


def _invalid_constant(_):
    raise ValueError("Invalid JSON constant")


class Server(ThreadingHTTPServer):
    request_queue_size = 16

    def __init__(self, port, service):
        self.service = service
        self.slots = BoundedSemaphore(12)
        super().__init__(("127.0.0.1", port), Handler)

    def process_request(self, request, address):
        if not self.slots.acquire(blocking=False):
            self.shutdown_request(request)
            return
        try:
            super().process_request(request, address)
        except Exception:
            self.slots.release()
            raise

    def process_request_thread(self, request, address):
        try:
            super().process_request_thread(request, address)
        finally:
            self.slots.release()

    def handle_error(self, request, client_address):
        AUDIT.warning("outcome=transport_error")


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "private-bedrock-mcp"
    sys_version = ""
    timeout = 8

    def log_message(self, *_):
        pass

    def send_error(self, code, message=None, explain=None):
        self.reply(code, {"error": "Request rejected"})

    def handle_expect_100(self):
        self.send_error(417)
        return False

    def reply(self, code, payload=None):
        data = json.dumps(payload).encode() if payload is not None else b""
        self.send_response(code)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Connection", "close")
        if data:
            self.send_header("Content-Type", "application/json")
        if code == 401:
            self.send_header("WWW-Authenticate", "Bearer")
        if code == 405:
            self.send_header("Allow", "POST")
        self.end_headers()
        self.close_connection = True
        if self.command != "HEAD" and data:
            self.wfile.write(data)

    def guard(self):
        if self.path != "/mcp":
            self.send_error(404)
            return None
        hosts = self.headers.get_all("Host", [])
        if (len(hosts) != 1 or not re.fullmatch(r"(127\.0\.0\.1|localhost)(:[0-9]{1,5})?", hosts[0])
                or self.headers.get_all("Origin")):
            self.send_error(403)
            return None
        credentials = self.headers.get_all("Authorization", [])
        principal = self.server.service.authenticate(credentials[0]) if len(credentials) == 1 else None
        if not principal:
            AUDIT.info("outcome=authentication_denied")
            self.send_error(401)
        return principal

    def do_GET(self):
        if self.guard():
            self.send_error(405)

    do_DELETE = do_GET
    do_OPTIONS = do_GET
    do_HEAD = do_GET

    def do_POST(self):
        principal = self.guard()
        if not principal:
            return
        versions = self.headers.get_all("MCP-Protocol-Version", [])
        if versions and versions != [PROTOCOL_VERSION]:
            self.send_error(400)
            return
        accept = {value.strip() for value in self.headers.get("Accept", "").split(",")}
        if not {"application/json", "text/event-stream"}.issubset(accept):
            self.send_error(406)
            return
        if self.headers.get_content_type() != "application/json":
            self.send_error(415)
            return
        lengths = self.headers.get_all("Content-Length", [])
        if self.headers.get_all("Transfer-Encoding") or len(lengths) != 1:
            self.send_error(400)
            return
        if not re.fullmatch(r"[0-9]{1,10}", lengths[0]):
            self.send_error(400)
            return
        size = int(lengths[0])
        if not 0 < size <= MAX_BODY:
            self.send_error(413)
            return
        try:
            request = json.loads(self.rfile.read(size), object_pairs_hook=_unique_object,
                                 parse_constant=_invalid_constant)
        except (ValueError, RecursionError):
            self.rpc_error(None, -32700, "Parse error", status=400)
            return
        self.dispatch(principal, request)

    def rpc_error(self, request_id, code, message, status=200):
        self.reply(status, {"jsonrpc": "2.0", "id": request_id,
                            "error": {"code": code, "message": message}})

    def dispatch(self, principal, request):
        if (type(request) is not dict or request.get("jsonrpc") != "2.0"
                or type(request.get("method")) is not str or type(request.get("params", {})) is not dict):
            self.rpc_error(None, -32600, "Invalid request", status=400)
            return
        if "id" not in request:
            self.reply(202)
            return
        request_id = request["id"]
        if not ((type(request_id) is int and abs(request_id) <= (2 ** 53 - 1))
                or (type(request_id) is str and re.fullmatch(r"[A-Za-z0-9_-]{1,64}", request_id))):
            self.rpc_error(None, -32600, "Invalid request ID", status=400)
            return
        method = request["method"]
        params = request.get("params", {})
        if method == "initialize":
            result = {"protocolVersion": PROTOCOL_VERSION,
                      "serverInfo": {"name": "private-bedrock-mcp", "version": "0.1.0"},
                      "capabilities": {"tools": {"listChanged": False}}}
        elif method == "ping":
            result = {}
        elif method == "tools/list":
            result = {"tools": self.server.service.list_tools(principal)}
        elif method == "tools/call":
            result = self.call_tool(principal, params)
        else:
            self.rpc_error(request_id, -32601, "Method not found")
            return
        self.reply(200, {"jsonrpc": "2.0", "id": request_id, "result": result})

    def call_tool(self, principal, params):
        name = params.get("name")
        if not isinstance(name, str) or name not in TOOLS:
            name = "unknown_tool"
        trace = uuid4().hex

        def audit(tool, outcome):
            AUDIT.info("trace=%s principal=%s tool=%s outcome=%s", trace, principal, tool, outcome)

        try:
            result = self.server.service.call(principal, name, params.get("arguments"), audit)
        except ToolError as error:
            audit(name, error.outcome)
            return {"isError": True, "content": [{"type": "text", "text": str(error)}]}
        if name == "execute_case_plan":
            audit(name, "allowed")
        return {"content": [{"type": "text", "text": json.dumps(result)}], "structuredContent": result}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--digests", type=Path, required=True)
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--backend", choices=("fixture", "bedrock"), default="fixture")
    parser.add_argument("--region")
    parser.add_argument("--model-id")
    args = parser.parse_args()
    if args.backend == "bedrock" and not (args.region and args.model_id):
        parser.error("Bedrock requires --region and --model-id")
    reviewer = BedrockReviewer(args.region, args.model_id) if args.backend == "bedrock" else fixture_review
    service = CaseService(json.loads(args.digests.read_text()), reviewer)
    logging.basicConfig(level=logging.INFO, format="%(message)s")
    with Server(args.port, service) as server:
        print(f"MCP listening on 127.0.0.1:{server.server_port} (backend={args.backend})", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
