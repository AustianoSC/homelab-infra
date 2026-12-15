# 0016. Arize Phoenix for LLM tracing

Status: Proposed (2026-12). To be built in phase 9; see the
[AI platform roadmap](../plans/ai-platform-roadmap.md).

## Context

Metrics and logs already go to VictoriaMetrics and VictoriaLogs
([ADR 0012](0012-victoriametrics-for-observability.md)). LLM work also needs
traces: each agent turn as a tree of model calls, tool calls and guardrail
checks, with prompts, responses, token counts, latency and the guardrail
verdicts, to debug the agent and to show the governance layer working. Memory
is the constraint: the platform services share `k3s-worker-1` (12GB) with
Palworld.

## Decision

Run Arize Phoenix as a single Deployment with its SQLite database on a
`local-path` volume, behind Traefik at `phoenix.internal`. LiteLLM sends
traces through its Phoenix (OpenTelemetry) callback; the custom guardrails and
services add their own spans with OpenTelemetry, using the OpenInference
conventions Phoenix understands. Traces are kept for a fixed period, and the
data governance rules decide which prompt bodies are recorded at all.

## Alternatives

- **Langfuse.** The better-known open-source LLM observability tool, with
  prompt management and evaluations. Version 3 needs ClickHouse, Redis and
  object storage besides Postgres, about 3 to 4GB, close to all the headroom
  left on `k3s-worker-1`. Worth revisiting if the host gets 64GB.
- **OpenTelemetry into the Victoria stack only** (VictoriaTraces, viewed in
  Grafana). The fewest new tools, but Grafana shows generic spans, not
  conversations, prompts and tool calls, and it still means running a new
  trace store.
- **No tracing; LiteLLM's spend logs only.** They show who called which model
  and at what cost, not what happened inside an agent turn.

## Consequences

- Agent turns can be inspected step by step, which is the main debugging tool
  for prompts, tool calls and guardrail decisions, and good material for
  portfolio write-ups.
- About 0.5GB of memory and a small volume. SQLite means one replica.
- Phoenix is source-available (Elastic License 2.0), not OSI open source.
  That's fine for self-hosting; it matters only if this were offered as a
  service.
- Traces hold prompts and responses, so Phoenix is a data store under the
  data governance rules: retention, redaction, and LAN or `admin` WireGuard
  access only.
- Because the spans are standard OpenTelemetry, moving to Langfuse or another
  backend later means changing the exporter, not the instrumentation.
