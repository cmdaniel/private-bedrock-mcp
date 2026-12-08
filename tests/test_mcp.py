import http.client
import json
import secrets
import threading
import unittest
from unittest.mock import patch

from app.reviewer import BedrockReviewer
from app.server import Server
from app.service import CaseService, token_hash
from scripts.demo import MCP


class MCPBoundaryTests(unittest.TestCase):
    def setUp(self):
        self.tokens = {principal: secrets.token_urlsafe(32)
                       for principal in ("north-viewer", "north-reviewer", "south-reviewer")}
        self.model_inputs = []
        self.model_response = "status"

        def review(facts):
            self.model_inputs.append(facts)
            return self.model_response

        self.service = CaseService({principal: token_hash(token) for principal, token in self.tokens.items()}, review)
        self.server = Server(0, self.service)
        self.thread = threading.Thread(target=self.server.serve_forever, kwargs={"poll_interval": 0.01}, daemon=True)
        self.thread.start()
        self.addCleanup(self.close)

    def close(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join()

    def client(self, principal="north-reviewer"):
        return MCP(self.server.server_port, self.tokens.get(principal))

    def test_authentication_required_for_initialize_and_discovery(self):
        anonymous = self.client("anonymous")
        self.assertEqual(anonymous.post("initialize")[0], 401)
        self.assertEqual(anonymous.post("tools/list")[0], 401)

    def test_lean_mcp_lifecycle(self):
        client = self.client()
        client.initialize()
        self.assertEqual(client.result("ping"), {})
        self.assertEqual(len(client.result("tools/list")["tools"]), 3)

    def test_service_binds_only_loopback_and_rejects_browser_origin_and_other_hosts(self):
        self.assertEqual(self.server.server_address[0], "127.0.0.1")
        client = self.client()
        client.headers["Origin"] = "https://example.invalid"
        self.assertEqual(client.post("ping")[0], 403)
        del client.headers["Origin"]
        client.headers["Host"] = "example.invalid"
        self.assertEqual(client.post("ping")[0], 403)

    def test_request_size_and_protocol_are_bounded(self):
        client = self.client()
        client.headers["MCP-Protocol-Version"] = "wrong"
        self.assertEqual(client.post("ping")[0], 400)
        del client.headers["MCP-Protocol-Version"]
        self.assertEqual(client.post("ping", {"oversize": "A" * 4100})[0], 413)

    def test_ambiguous_json_member_is_rejected(self):
        client = self.client()
        conn = http.client.HTTPConnection("127.0.0.1", client.port)
        try:
            conn.request("POST", "/mcp", '{"jsonrpc":"2.0","method":"ping","method":"tools/call","id":1}',
                         client.headers)
            self.assertEqual(conn.getresponse().status, 400)
        finally:
            conn.close()

    def test_tool_and_tenant_scopes_apply_at_execution(self):
        viewer = self.client("north-viewer")
        for tool in ("summarize_case", "send_email", "delete_case"):
            self.assertTrue(viewer.call(tool, case_id="CASE-1001")["isError"])
        self.assertEqual(viewer.call("get_case_status", case_id="CASE-1002"),
                         viewer.call("get_case_status", case_id="CASE-9999"))
        self.assertEqual(self.client().call("get_case_status", case_id="CASE-2001"),
                         self.client().call("get_case_status", case_id="CASE-9999"))
        self.assertEqual(self.model_inputs, [])

    def test_tenant_check_is_independent_of_row_assignment(self):
        self.service.policy["north-reviewer"]["case_ids"].append("CASE-2001")
        self.assertTrue(self.client().call("get_case_status", case_id="CASE-2001")["isError"])

    def test_model_and_client_receive_only_projected_fields(self):
        result = self.client().call("summarize_case", case_id="CASE-1001")
        self.assertEqual(self.model_inputs, [
            {"status": "waiting_documents", "priority": "high", "queue": "intake"}
        ])
        self.assertIn("Status: waiting documents", result["structuredContent"]["summary"])
        for blocked in ("person-a", "+44", "Fictional", "CASE-1001", "north"):
            self.assertNotIn(blocked, json.dumps(result))

    def test_projection_rejects_unapproved_enum_values(self):
        self.service.cases["CASE-1001"]["status"] = "raw-text-marker"
        result = self.client().call("summarize_case", case_id="CASE-1001")
        self.assertTrue(result["isError"])
        self.assertNotIn("raw-text-marker", json.dumps(result))
        self.assertEqual(self.model_inputs, [])

    def test_model_output_rejected_and_unlogged(self):
        self.model_response = "https://example.invalid/marker"
        with self.assertLogs("mcp.audit", level="INFO") as audit:
            result = self.client().call("summarize_case", case_id="CASE-1001")
        self.assertTrue(result["isError"])
        self.assertNotIn("marker", json.dumps(result) + str(audit.output))
        self.assertIn("model_output_rejected", str(audit.output))

    def test_plan_validates_every_step_before_calling_model(self):
        client = self.client()
        result = client.call("execute_case_plan", program='summarize("CASE-1001")\nstatus("CASE-2001")')
        self.assertTrue(result["isError"])
        self.assertEqual(self.model_inputs, [])
        for program in ('getenv()', 'status("CASE-1001")\n', 'status("CASE-1001")\n' * 5,
                        'summarize("CASE-1001")\nsummarize("CASE-1002")'):
            self.assertTrue(client.call("execute_case_plan", program=program)["isError"])

    def test_plan_cannot_grant_underlying_tool_scopes(self):
        self.service.policy["north-viewer"]["tools"].append("execute_case_plan")
        client = self.client("north-viewer")
        self.assertTrue(client.call("execute_case_plan", program='summarize("CASE-1001")')["isError"])
        self.assertEqual(self.model_inputs, [])

    def test_plan_composes_allowed_calls(self):
        result = self.client().call("execute_case_plan", program='status("CASE-1002")\nsummarize("CASE-1001")')
        self.assertEqual(len(result["structuredContent"]["results"]), 2)
        self.assertEqual(self.model_inputs[0]["priority"], "high")


class BedrockAdapterTests(unittest.TestCase):
    @patch("app.reviewer.subprocess.run")
    def test_one_non_streaming_converse_with_structured_facts(self, invoke):
        invoke.return_value.stdout = json.dumps({
            "output": {"message": {"content": [{"text": "status"}]}}, "stopReason": "end_turn",
        })
        reviewer = BedrockReviewer("eu-west-2", "anthropic.claude-sonnet-4-6")
        facts = {"status": "open", "priority": "normal", "queue": "review"}
        self.assertEqual(reviewer(facts), "status")
        inputs = invoke.call_args.kwargs
        payload = json.loads(inputs["input"])
        self.assertEqual(json.loads(payload["messages"][0]["content"][0]["text"]), facts)
        self.assertEqual(payload["inferenceConfig"]["maxTokens"], 16)
        self.assertNotIn("toolConfig", payload)
        self.assertIn("converse", invoke.call_args.args[0])
        self.assertNotIn("open", invoke.call_args.args[0])


if __name__ == "__main__":
    unittest.main()
