# 0018. Delegated authorization for agents with OPA

Status: Proposed (2026-12). To be built in phases 12 and 13; see the
[AI platform roadmap](../plans/ai-platform-roadmap.md).

## Context

An agent acts on someone's behalf. Every tool call it makes raises one
question: may this agent, acting for this user under this role, call this
tool with these parameters, and what may it see in the result? Tool
governance, data governance and human approval are all answers to parts of
it. Answering it well is the main portfolio piece of the AI platform.

The pieces available:

- LiteLLM is the gateway for models and MCP tools
  ([ADR 0015](0015-litellm-as-the-ai-gateway.md)). It authenticates callers
  by virtual key, ties keys to users and teams, and runs custom Python
  guardrails before and after each tool call. Its own MCP permissions
  (servers, tools and parameter names per key or team) are static lists.
- Hermes Agent can send a fixed identity header per MCP server, or its
  profile name, but not the messaging user it's talking to.
- Some MCP servers are third-party (read-only Kubernetes, VictoriaMetrics,
  GitHub) and can't be changed. One, the data service, is written here.
- The data to govern: live homelab operations data, and synthetic clinical
  records (Synthea) that exercise purpose-of-use, de-identification and
  consent rules.

## Decision

- **Identity comes from the credential.** Each persona is its own Hermes
  with its own LiteLLM key. From the key, the gateway derives the subject
  (the user and their groups) and the actor (the agent). The role is
  requested per persona in a header and accepted only if the user may assume
  it. Nothing the model writes can change who it acts for.
- **Effective permission = user ∩ role ∩ agent.** Each is a set of
  grants; a call is allowed only if all three allow it, so the agent never
  exceeds the user, and a role or agent ceiling narrows further. Roles carry
  a purpose of use.
- **OPA decides, with obligations.** Policies return `allow` or `deny`,
  reasons, and obligations the enforcement point must apply: column masks,
  row filters, `require_approval`, and the result's classification label.
  Denials are explained to the agent and logged.
- **Two enforcement points.** The gateway plugin makes coarse decisions
  (tool, server, argument rules, risk tier) and is the only control for
  third-party servers. The data service makes fine-grained decisions against
  its own OPA, with the exact dataset and columns, and generates row filters
  from OPA's partial evaluation. It trusts only calls carrying a
  short-lived identity token signed by the gateway, and a NetworkPolicy lets
  only LiteLLM reach it.
- **Policy, data catalog and tool registry are one versioned bundle.** Rego
  policies, the catalog (datasets, columns, tags, owners, classification,
  purposes) and the tool registry (risk tiers, argument rules) are in Git,
  tested with `opa test` in CI, and published to GHCR as an OCI bundle that
  every OPA instance pulls.
- **Classification labels are context.** Prompt labels, result labels and a
  session label that only goes up are inputs to the same policies, which
  also decide model routing by trust zone and deny tools that can send data
  out once a session has seen restricted data.
- **Every decision is logged** through OPA's decision log to VictoriaLogs.

## Alternatives

- **LiteLLM's built-in MCP permissions only.** Per-key and per-team lists of
  servers, tools and parameter names. They can't express "this role, for
  this purpose, may read these columns of rows this user owns", and they
  carry no obligations. Kept as the first, coarse layer.
- **Policy in Python inside the plugin and the data service.** Fewer moving
  parts, but policy mixed with plumbing, duplicated across two enforcement
  points, and testable only as code.
- **Cedar** (with Amazon Verified Permissions or the open-source engine).
  Typed, analyzable, and fast to learn; a strong choice for application
  authorization. OPA handles arbitrary JSON input like tool arguments
  naturally, has partial evaluation for row filters, and is the common
  choice for infrastructure and gateway policy.
- **OpenFGA or SpiceDB** (relationship-based, Zanzibar-style). Excellent for
  "who can see this document" across large object graphs. The questions here
  are mostly attributes and arguments, not relationships; a relationship
  store could later feed OPA for patient panels or shared datasets.
- **A full data catalog (OpenMetadata, DataHub).** Lineage and discovery
  that a YAML file can't give, at several GB of memory this platform can't
  spare. The YAML catalog is shaped so it could be exported from one later.
- **Identity per chat user through the agent.** Would let one Hermes serve
  several people, but the agent would assert who it acts for, which is the
  claim the design must not trust. Token exchange through an identity
  provider (RFC 8693) is the production answer, and a possible extension.

## Consequences

- The same request from two personas gets different, explained outcomes,
  which is the demonstration the platform is built around.
- Two OPA instances and a data service to run, about 0.2GB more memory.
- Every new tool needs a registry entry, and every new dataset a catalog
  entry, before any role can use it. Unregistered means denied.
- The data service's structured tools limit what the agent can ask; a raw
  SQL tool needs SQL parsing (`sqlglot`) before OPA can judge it.
- Third-party MCP servers are governed only as far as their arguments
  reveal intent. Results are still labelled and scanned after the call.
- One Hermes per persona costs memory; demo personas can be scaled to zero
  outside demos.
- The gateway has to pass a signed identity to MCP servers. If LiteLLM
  doesn't forward plugin-added headers, the data service checks the caller's
  LiteLLM key through LiteLLM's key info API instead.
- The clinical data is synthetic: the patterns (purpose of use, minimum
  necessary, de-identification, consent) are demonstrated, not compliance
  with any regulation.
