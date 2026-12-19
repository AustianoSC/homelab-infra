# 0015. LiteLLM as the gateway for models and MCP tools, with OPA and approvals as plugins

Status: Proposed (2026-12). To be built in phases 9 to 13; see the
[AI platform roadmap](../plans/ai-platform-roadmap.md).

## Context

Hermes Agent, Open WebUI and portfolio demos all need models, local and
sometimes cloud, and the agent needs tools through MCP. The aim is to show
governance: per-consumer keys and budgets, guardrails on prompts and
responses, authorization of what an agent may do and see on behalf of a
user, a human approving risky calls, and an audit trail of all of it. The aim is also to
use existing tools where they do the job, and write code only where they
don't.

LiteLLM's proxy covers the model side, and also has an MCP gateway: a server
registry, per-key, per-team and per-access-group server permissions,
`allowed_tools`, `disallowed_tools` and `allowed_params` per server, pinned
tool lists that hide tools whose upstream description changes, and guardrail
hooks that run before and after model calls and before and after MCP tool
calls (`pre_mcp_call`, `post_mcp_call`). Custom guardrails are Python
classes loaded into the proxy.

## Decision

- **LiteLLM is the single gateway** for model calls and MCP tool calls.
  Clients get model aliases (`agent`, `fast`, `embed`, `rerank`, `frontier`),
  never provider model names, and one virtual key each, with a budget and
  rate limits. MCP servers are registered in LiteLLM; keys get access to
  servers and tools through teams and access groups, and servers' tool lists
  are pinned.
- **Authorization is OPA, called from custom guardrails**, with the model in
  [ADR 0018](0018-delegated-authorization-for-agents-with-opa.md). The
  `pre_mcp_call` plugin is the coarse enforcement point: it derives the user,
  agent and role from the key, asks OPA whether that combination may call
  the tool with those arguments, carries out the obligations OPA returns, and
  forwards a signed identity to the MCP server for its own fine-grained
  checks. `post_mcp_call` labels results, and `pre_call` routes models by the
  session's label.
- **Human approval is an obligation, handled by a small service** the plugin
  calls. It notifies my phone (ntfy or Telegram), waits for a decision, and
  denies on timeout. Decisions are stored in Postgres.
- **Guardrails on content are a separate service** called from `pre_call`,
  `post_call` and `post_mcp_call` hooks: PII detection and redaction
  (Presidio), prompt-injection detection, a guard model on the GTX 1080, and
  prompt classification, whose labels are inputs to the OPA policies.
- **The agent can't bypass the gateway.** Its namespace allows egress only to
  LiteLLM (and its chat platform), enforced by a NetworkPolicy.
- The plugins, policies and services live in their own repo
  (`agent-governance`), built to images in CI; this repo deploys them.

## Alternatives

- **A dedicated MCP gateway** (agentgateway, IBM ContextForge, Docker's MCP
  gateway). agentgateway has built-in authorization policies (CEL) and
  OpenTelemetry; ContextForge has a registry and an admin UI. Either works,
  but means a second gateway with its own keys, identities and logs next to
  LiteLLM, while LiteLLM already identifies the caller for both models and
  tools. Worth revisiting if LiteLLM's MCP support falls short, for example on
  transports or OAuth flows.
- **Writing the whole MCP gateway from scratch** (a FastMCP proxy). Full
  control, and visibly hand-built, but it reimplements the registry,
  permissions, auth and transports that LiteLLM already has. The part worth
  writing is the policy and the approval flow, and those plug in.
- **Policy in Python inside the plugin, without OPA.** Fewer moving parts,
  but the policy would be mixed with the plumbing and testable only as code.
  OPA keeps policy declarative, separately tested and reviewable, which is
  how larger organizations run it.
- **Relying on Hermes' own command approval.** It covers its terminal
  commands only, and only for Hermes. Approval in the gateway applies to any
  agent and any MCP tool.

## Consequences

- One place for keys, budgets, spend, traces, tool permissions and audit, for
  every client.
- LiteLLM becomes the single point of failure for the agent. It runs with a
  readiness probe and Postgres; with one user, one replica is acceptable.
- The plugins depend on LiteLLM's custom guardrail interface, which changes
  between releases. Pin the image, and test the plugins against the pinned
  version in the `agent-governance` CI before Renovate's bump merges.
- Some LiteLLM features are enterprise-only. Check that virtual keys, budgets,
  MCP permissions and custom guardrails are in the open-source build before
  relying on each one.
- Approval waits must fit within the MCP client's timeout. If they can't, the
  fallback is to deny with an approval ID and allow a short-lived,
  argument-bound grant on retry.
