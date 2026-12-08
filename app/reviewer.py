"""Model adapters receive only the projection constructed by the service."""

import json
import os
import subprocess
from threading import BoundedSemaphore


class ModelUnavailable(Exception):
    pass


SYSTEM = (
    "Select the one fact to lead a customer-support case summary. "
    "Choose status when waiting for documents or closed, priority when high, "
    "and otherwise queue. Reply with exactly one word: status, priority, or queue."
)


def fixture_review(facts):
    if facts["status"] != "open":
        return "status"
    return "priority" if facts["priority"] == "high" else "queue"


class BedrockReviewer:
    def __init__(self, region, model_id):
        self.region = region
        self.model_id = model_id
        self.slot = BoundedSemaphore(1)

    def __call__(self, facts):
        if not self.slot.acquire(blocking=False):
            raise ModelUnavailable()
        try:
            return self._converse(facts)
        finally:
            self.slot.release()

    def _converse(self, facts):
        payload = {
            "modelId": self.model_id,
            "system": [{"text": SYSTEM}],
            "messages": [{"role": "user", "content": [{"text": json.dumps(facts)}]}],
            "inferenceConfig": {"maxTokens": 16, "temperature": 0},
        }
        # AL2023 supplies the AWS CLI. Credentials come from IMDSv2. The body
        # crosses stdin so prompts never appear in process arguments.
        command = [
            "aws", "--region", self.region, "--no-cli-pager", "--no-cli-auto-prompt",
            "--output", "json", "--cli-connect-timeout", "3", "--cli-read-timeout", "15",
            "bedrock-runtime", "converse", "--cli-input-json", "file:///dev/stdin",
        ]
        try:
            result = subprocess.run(
                command, input=json.dumps(payload), text=True, capture_output=True,
                check=True, timeout=22,
                env={**os.environ, "AWS_MAX_ATTEMPTS": "1", "AWS_CONFIG_FILE": "/dev/null",
                     "AWS_SHARED_CREDENTIALS_FILE": "/dev/null"},
            )
            reply = json.loads(result.stdout)
            blocks = reply["output"]["message"]["content"]
            if reply["stopReason"] != "end_turn" or not isinstance(blocks, list) or len(blocks) != 1:
                raise ModelUnavailable()
            block = blocks[0]
            if not isinstance(block, dict) or set(block) != {"text"} or not isinstance(block["text"], str):
                raise ModelUnavailable()
            return block["text"].strip()
        except (subprocess.SubprocessError, OSError, ValueError, KeyError, TypeError) as error:
            raise ModelUnavailable() from error
