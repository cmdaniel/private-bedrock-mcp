"""Authorization, field projection, and bounded tool composition."""

import hashlib
import hmac
import json
import re
from pathlib import Path

from app.reviewer import ModelUnavailable

DATA = Path(__file__).parent
TOKEN = re.compile(r"[A-Za-z0-9_-]{43}")
CASE_ID = r"CASE-[0-9]{4}"
PLAN_COMMAND = re.compile(r'(status|summarize)\("(CASE-[0-9]{4})"\)')
PLAN_TOOLS = {"status": "get_case_status", "summarize": "summarize_case"}
MAX_STEPS = 4
MAX_PLAN_BYTES = 256
FACT_VALUES = {
    "status": {"open", "waiting_documents", "closed"},
    "priority": {"normal", "high"},
    "queue": {"intake", "review", "archive"},
}
CASE_INPUT = {
    "type": "object",
    "properties": {"case_id": {"type": "string", "pattern": f"^{CASE_ID}$"}},
    "required": ["case_id"],
    "additionalProperties": False,
}
TOOL_DEFINITIONS = [
    ("get_case_status", "Read approved status fields for one assigned case.", CASE_INPUT),
    ("summarize_case", "Summarize an assigned case from approved status fields.", CASE_INPUT),
    ("execute_case_plan",
     'Run up to four case calls, one per line: status("CASE-1001") or summarize("CASE-1001").',
     {
         "type": "object",
         "properties": {"program": {"type": "string", "maxLength": MAX_PLAN_BYTES}},
         "required": ["program"],
         "additionalProperties": False,
     }),
]
TOOLS = {
    name: {"name": name, "description": description, "inputSchema": schema,
           "annotations": {"readOnlyHint": True, "openWorldHint": False}}
    for name, description, schema in TOOL_DEFINITIONS
}


class ToolError(Exception):
    def __init__(self, outcome, message):
        self.outcome = outcome
        super().__init__(message)


def token_hash(token):
    return hashlib.sha256(token.encode("ascii")).hexdigest()


def project_case(record):
    facts = {}
    for field, allowed in FACT_VALUES.items():
        value = record.get(field)
        if type(value) is not str or value not in allowed:
            raise ToolError("invalid_record", "Case data unavailable")
        facts[field] = value
    return facts


def parse_program(program):
    if type(program) is not str or len(program) > MAX_PLAN_BYTES:
        raise ToolError("invalid_arguments", "Invalid case program")
    commands = program.split("\n")
    matches = [PLAN_COMMAND.fullmatch(command) for command in commands]
    if len(matches) > MAX_STEPS or not all(matches):
        raise ToolError("invalid_arguments", "Invalid case program")
    steps = [(PLAN_TOOLS[match[1]], match[2]) for match in matches]
    if sum(tool == "summarize_case" for tool, _ in steps) > 1:
        raise ToolError("invalid_arguments", "A program supports one summary")
    return steps


class CaseService:
    def __init__(self, digests, reviewer):
        self.cases = json.loads((DATA / "cases.json").read_text())
        self.policy = json.loads((DATA / "policy.json").read_text())
        if (not isinstance(digests, dict) or not digests or digests.keys() - self.policy.keys()
                or not all(isinstance(digest, str) and re.fullmatch(r"[a-f0-9]{64}", digest)
                           for digest in digests.values())
                or len(set(digests.values())) != len(digests)):
            raise ValueError("Invalid principal token digests")
        self.digests = digests
        self.reviewer = reviewer

    def authenticate(self, header):
        scheme, _, token = header.partition(" ")
        if scheme.lower() != "bearer" or not TOKEN.fullmatch(token):
            return None
        digest = token_hash(token)
        return next((name for name, expected in self.digests.items()
                     if hmac.compare_digest(digest, expected)), None)

    def list_tools(self, principal):
        return [TOOLS[name] for name in self.policy[principal]["tools"]]

    def call(self, principal, tool, arguments, audit):
        grant = self.policy[principal]
        self.require_tool(grant, tool)
        if type(arguments) is not dict:
            raise ToolError("invalid_arguments", "Invalid tool arguments")
        if tool == "execute_case_plan":
            if arguments.keys() != {"program"}:
                raise ToolError("invalid_arguments", "Invalid tool arguments")
            steps = parse_program(arguments["program"])
            # Authorize and project every call before any model invocation.
            authorized = [(name, self.authorize_case(grant, name, case_id)) for name, case_id in steps]
            return {"results": [self.run(name, facts, audit) for name, facts in authorized]}
        if arguments.keys() != {"case_id"}:
            raise ToolError("invalid_arguments", "Invalid tool arguments")
        return self.run(tool, self.authorize_case(grant, tool, arguments["case_id"]), audit)

    @staticmethod
    def require_tool(grant, tool):
        if tool not in grant["tools"]:
            raise ToolError("tool_denied", "Tool unavailable")

    def authorize_case(self, grant, tool, case_id):
        self.require_tool(grant, tool)
        if type(case_id) is not str or not re.fullmatch(CASE_ID, case_id):
            raise ToolError("invalid_arguments", "Invalid case identifier")
        record = self.cases.get(case_id)
        if case_id not in grant["case_ids"] or record is None or record["tenant"] != grant["tenant"]:
            raise ToolError("record_denied", "Case unavailable")
        return project_case(record)

    def run(self, tool, facts, audit):
        if tool == "get_case_status":
            audit(tool, "allowed")
            return facts
        try:
            focus = self.reviewer(facts.copy())
        except ModelUnavailable:
            audit(tool, "model_unavailable")
            raise ToolError("model_unavailable", "Summary unavailable") from None
        if type(focus) is not str or focus not in FACT_VALUES:
            audit(tool, "model_output_rejected")
            raise ToolError("model_output_rejected", "Summary unavailable")
        ordered = [focus, *(field for field in FACT_VALUES if field != focus)]
        parts = [f"{field.capitalize()}: {facts[field].replace('_', ' ')}" for field in ordered]
        audit(tool, "allowed")
        return {"summary": ". ".join(parts) + "."}
