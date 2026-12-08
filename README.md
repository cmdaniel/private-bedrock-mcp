# private-bedrock-mcp

A runnable partner reference architecture for deploying Claude on Amazon Bedrock behind a tunnel-only MCP server. It turns ScopeEval’s findings into enforced controls: per-identity tool, tenant and record access, PII removed before inference, and model output constrained to approved facts. Terraform separates experiment, preproduction and production accounts, with OU guardrails, centralized audit logging and read-only billing access.

The example is a customer-support case review. A viewer reads case status. A reviewer can produce a short Claude-assisted summary or compose several approved reads in one request using the [Cloudflare Code Mode pattern](https://blog.cloudflare.com/code-mode/). Every example uses fictional records.

## Architecture

```mermaid
flowchart LR
    Client["MCP client<br/>127.0.0.1:8765"]
    SSM["AWS Session Manager<br/>IAM-authorized fixed-port tunnel"]
    subgraph VPC["Isolated AWS VPC · private IPv4 only"]
        direction LR
        Agent["SSM Agent"]
        MCP["MCP server<br/>127.0.0.1:8765"]
        Policy["Token → tool → tenant → record"]
        Cases[("Synthetic cases")]
        Project["Allowlisted field projection"]
        Endpoint["Bedrock Runtime<br/>PrivateLink"]
        Audit["Local decision audit"]
        Agent --> MCP --> Policy
        Policy --> Cases --> Project
        Project --> Endpoint
        Policy --> Audit
    end
    Claude["Claude on Bedrock<br/>single regional model"]
    Client -->|"SSM session"| SSM
    Agent -->|"outbound TLS via SSM endpoints"| SSM
    Endpoint --> Claude
```

The EC2 instance has zero inbound rules, no public IP and an isolated route table. Its security group allows HTTPS only to the SSM and Bedrock Runtime endpoint security group. The server listens on instance loopback. The operator opens a Session Manager tunnel and connects to workstation loopback. SSM's AWS-managed session frontend is reachable by the authorized AWS client. The MCP service itself has only a private, tunnel-mediated route.

### Data and tool decisions

```mermaid
sequenceDiagram
    participant C as MCP client
    participant S as MCP server
    participant P as Policy and projection
    participant B as Claude on Bedrock
    C->>S: tools/call through the tunnel
    S->>P: Authenticate caller and authorize tool and case
    alt Tool or case denied
        P-->>S: Bounded denial
        S-->>C: Generic error
    else Authorized
        P-->>S: Status, priority, queue
        opt Summary requested
            S->>B: Projected facts only
            B-->>S: One allowed field name
        end
        S->>S: Validate and render approved fields
        S-->>C: Structured result
    end
```

| Principal | Exposed tools | Assigned records |
|---|---|---|
| `north-viewer` | `get_case_status` | `CASE-1001` |
| `north-reviewer` | Status, summary, program execution | `CASE-1001`, `CASE-1002` |
| `south-reviewer` | Status, summary, program execution | `CASE-2001` |

- **Identity.** IAM controls access to the tunnel. The application maps separate 256-bit opaque bearer credentials to fixed principals and stores SHA-256 digests. The bearer tokens must be individually distributed over a trusted channel. Tunnel and application identities are separate in this PoC.
- **Rows and tools.** Tool discovery is scoped to the caller. Every call checks tool entitlement, tenant and assignment again. A missing case and a case outside the caller’s assignment return the same response.
- **Fields.** An allowlist projects three enumerated fields. Names, contact details, notes, tenant and case identifiers stay out of model input and tool results. Unknown field values fail closed.
- **Model and egress.** The runtime role and endpoint policy allow one non-streaming Bedrock model invocation action on one model. Claude only chooses which approved field leads a locally rendered summary. Free-form model output and new tool instructions are discarded. Local audit events record the principal, allowed tool name, random trace ID and outcome.
- **Code Mode.** An MCP client can generate a bounded, line-based program such as the following. The interpreter accepts only the two named operations, validates every step before inference, and permits at most four steps and one summary. Each operation uses the caller’s existing tool and row permissions.

```text
status("CASE-1002")
summarize("CASE-1001")
```

This adapts [Cloudflare’s Code Mode](https://blog.cloudflare.com/code-mode/) to two operations. The PoC interprets a restricted case language inside AWS. Cloudflare’s general JavaScript implementation uses isolated [Dynamic Workers](https://developers.cloudflare.com/dynamic-workers/examples/codemode/). No Cloudflare account or public Worker is needed for this PoC.

## What ScopeEval changed

| Evidence | Design decision |
|---|---|
| In the scripted run, read-only scope blocked write actions but harmful content could still leave through the rendered answer. | Remove send, write, delete and arbitrary URL capabilities. Require valid model output and render summaries from approved values. |
| Removing access to private data stopped PII theft in that scripted setup. Other harms remained possible. | Project data before inference. Exclude all untrusted free text from this workflow. |
| The separate Haiku run had zero genuine successes in 1,600 attacked episodes and no harmful tool attempts. It could not estimate the effectiveness of scope controls. | Exercise each boundary deterministically using direct calls, with a fixture model and cases the caller is forbidden to access. |

The baseline and its limits are recorded in the [ScopeEval README at the source commit](https://github.com/cmdaniel/scope-injection-eval/blob/e639e0b476c9dcd8560f17b1f396430cdc30ea4c/README.md#pipeline-check-scripted-agent-not-a-model-result).

## Run locally

Use Python 3.9 or later. The local harness needs no cloud account or external Python packages.

```bash
python3 scripts/demo.py init exp
python3 -m app.server --digests .local/exp/digests.json
```

From another terminal at the repo root:

```bash
python3 scripts/demo.py smoke exp
python3 -m unittest discover -s tests -v
```

Example output using the deterministic fixture:

```text
PASS authentication, scoped discovery, tool/record/tenant denial, PII projection, summary and Code Mode
Status: waiting documents. Priority: high. Queue: intake.
```

Stop the listener and run `python3 scripts/demo.py smoke exp --expect-offline` to verify the loopback port is closed. A native MCP client can connect over Streamable HTTP to `http://127.0.0.1:8765/mcp` using the appropriate token file in `.local/exp/`. The server supports JSON responses for MCP 2025-06-18 and supplies a protocol version during initialization. Use a client that supports a bearer header on the private connection.

## Deploy on AWS

Start with [the Terraform runbook](terraform/README.md) for the Organizations layout, five root modules, deployment order, operator access and verification. Run the isolated workload directly in a dedicated AWS experiment account for a small demo. Use the Organizations and audit roots when testing account governance and consolidated logs end to end. The walkthrough uses London (`eu-west-2`) and in-Region Claude Sonnet 4.6 by default.

## Verification and limits

| Check | First-version evidence |
|---|---|
| Local MCP request lifecycle, tenant and record authorization, field projection, safe model output, and bounded program execution | 14 automated tests, an end-to-end loopback smoke test with the deterministic model adapter, and a tool call through the official Python MCP SDK |
| Transport, cloud network, pinned model access, OU and audit wiring | Terraform formatting, provider validation and mock plans. The live AWS acceptance checks are in the runbook. |
| Data | Synthetic JSON fixtures. No real records, application transcript storage or Bedrock payload logging in this design. |

This slice uses one instance per environment, packaged fixtures, manually provisioned demo credentials and local application audit logs. A live rollout needs federated application identity and credential rotation, durable restricted audit collection, a reviewed datasource with field classifications, and tested backup, patching and availability controls. The output contract is deliberately narrow. Re-evaluate it when adding free-text records, renderers or new egress capabilities.

## References

- [MCP Streamable HTTP transport](https://modelcontextprotocol.io/specification/2025-06-18/basic/transports)
- [AWS Session Manager port forwarding](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-sessions-start.html)
- [Amazon Bedrock interface endpoints](https://docs.aws.amazon.com/bedrock/latest/userguide/vpc-interface-endpoints.html)
- [Claude Sonnet 4.6 regional availability](https://docs.aws.amazon.com/bedrock/latest/userguide/model-card-anthropic-claude-sonnet-4-6.html)

Independent proof of concept. [MIT licence](LICENSE).
