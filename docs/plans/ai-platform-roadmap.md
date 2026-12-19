# AI platform roadmap (phases 7 to 14)

**Status: proposed (2026-12).** This is the design for the next stretch of
work. Each phase gets its own runbook in this folder when it starts, in the
same style as phases 1 to 6; this page is the map they hang off. Decisions
that matter get an ADR.

Goal: a self-hosted LLM platform on the homelab that does two jobs. It's my
day-to-day assistant (Hermes Agent, reachable from my phone), so I stop
depending on hosted assistants for personal work. And it's a set of portfolio
pieces for AI/ML engineering and architecture work: an LLM gateway,
guardrails, and above all **agent authorization**: policy, in OPA, that
decides whether an agent, acting for a user under a role it has assumed, may
call a tool with given parameters and see the data behind it. Tool
governance, data governance and human-in-the-loop approval are all parts of
that one question. Each piece runs for real, observable, evaluated and
documented.

"Done" for the whole roadmap means: I talk to Hermes from Telegram, it answers
from a local model on the GPUs, every model call and every tool call it makes
passes through the governance layer (keys, budgets, guardrails, policy,
approvals, audit), it cannot reach anything that skips that layer, the same
request from two personas gets different, explained outcomes, and each
portfolio piece has a write-up with evals and dashboards.

## Constraints

**The GPUs are Pascal.** The Titan X (Pascal, 12GB, compute capability 6.1)
and GTX 1080 (8GB, 6.1) give 20GB of VRAM, but:

- vLLM, SGLang and TensorRT-LLM need compute capability 7.0 (Volta) or newer,
  so the serving engine is `llama.cpp` ([ADR 0014](../adr/0014-llama-cpp-for-inference.md)).
- CUDA 13 removed Maxwell, Pascal and Volta, and the 580 driver branch is the
  last that supports them. The driver is pinned to 580 and images stay on
  CUDA 12.x ([ADR 0013](../adr/0013-gpu-passthrough-to-a-k3s-node.md)).
- No tensor cores and slow FP16. Token generation is fine (bandwidth bound:
  expect roughly 25-35 tokens/s for a 14B model at Q4 on the Titan X), but
  prompt processing is slow, which matters because agent system prompts are
  large. `llama.cpp`'s prompt cache hides most of it after the first turn.

**Memory is allocated generously, not used.** The three nodes are given 27GB
of the host's 32GB, but on 2026-12-04 the whole cluster used about 7.9GB
(Palworld 1.3GB, peaking at 1.55GB; monitoring 1.9GB). What blocked new
workloads was Palworld's 10Gi request, not its use. So the GPU node is paid
for by right-sizing, not by giving anything up: Palworld's request drops to
2.5Gi (limit 6Gi), `k3s-worker-1` goes from 16GB to 12GB, `k3s-worker-2` from
8GB to 6GB, and a 6GB GPU node fits in the same 27GB. The monitoring history
was only a day old when this was measured, so these numbers get re-checked
after a weekend of Palworld sessions, before phase 9 adds the platform
services. 64GB of RAM is a nice-to-have (Langfuse, bigger experiments), not a
requirement.

| VM | Today | Phases 7-13 | Used on 2026-12-04 |
| --- | --- | --- | --- |
| `k3s-cp-1` | 3GB | 3GB | 2.2GB |
| `k3s-worker-1` | 16GB | 12GB (Palworld and the AI platform services) | 2.2GB |
| `k3s-worker-2` | 8GB | 6GB (monitoring) | 3.5GB |
| `k3s-gpu-1` | none | 6GB (inference only) | |
| Total | 27GB | 27GB | 7.9GB |

The GPU node stays separate from `k3s-worker-1` even though merging would save
about 1GB (one guest OS and k3s agent): GPU work means reboots for drivers and
the occasional GPU hang, and on a shared node each of those would disconnect
Palworld players. With full GPU offload, each `llama-server` needs only 1-2GB
of system RAM, so 6GB is enough for inference.

Rough requests for what joins Palworld on `k3s-worker-1` (12GB). These are
estimates to be replaced with `kubectl top` numbers as each phase lands:

| Workload | Memory (estimate) |
| --- | --- |
| LiteLLM proxy | 1-1.5GB |
| Postgres (CloudNativePG, one instance; also holds the governed datasets) | 0.5-1GB |
| Guardrail service (Presidio, prompt-injection classifier on CPU) | 1-1.5GB |
| Hermes Agent (one Deployment per persona) | 0.5-1GB each |
| OPA (gateway and data service), approval service, ntfy | 0.3GB |
| Data service and third-party MCP servers | 0.5GB |
| Arize Phoenix | 0.5GB |
| Total | about 5-7.5GB, plus Palworld's 2.5Gi request (6Gi limit) |

That is tight on 12GB once a second persona's Hermes runs. If the measured
numbers say so, persona Deployments other than mine can be scaled to zero
outside demos, or `k3s-worker-2`'s headroom used for the stateless services.

## Architecture

```mermaid
flowchart TB
  me["Me and test personas: phone or laptop<br/>LAN or admin WireGuard peer"]
  me -->|"Telegram"| hermes

  subgraph k3s["k3s cluster"]
    subgraph agents["namespace agents: egress only to the gateway (and Telegram)"]
      hermes["Hermes Agent, one per persona<br/>own LiteLLM key and requested role"]
    end

    subgraph gateway["namespace ai-gateway"]
      litellm["LiteLLM proxy<br/>models: virtual keys, budgets, aliases, routing<br/>MCP: server registry, per-key tool access, pinned tool lists"]
      plugins["Custom guardrails inside LiteLLM<br/>coarse policy checks, approvals, labels,<br/>signed identity for MCP servers"]
      guard["Guardrail service<br/>PII (Presidio), prompt injection,<br/>guard model, prompt classification"]
      opa["OPA<br/>policies and data catalog as a bundle from GHCR"]
      approvals["Approval service<br/>ntfy or Telegram, deny on timeout"]
    end

    subgraph gpu["k3s-gpu-1: Titan X and GTX 1080 passed through"]
      agentmodel["llama-server on Titan X<br/>agent model, about 14B"]
      helpers["llama-server on GTX 1080<br/>embeddings, reranker, guard model"]
    end

    subgraph data["Governed tools and data"]
      dataservice["Data service (MCP, written here)<br/>fine-grained checks with its own OPA:<br/>column masks, row filters, purpose of use"]
      clinical[("Synthetic clinical records<br/>(Synthea) in Postgres")]
      mcp["Third-party MCP servers<br/>read-only Kubernetes, VictoriaMetrics, GitHub, fetch"]
      homelab["Live homelab data<br/>cluster state, metrics, logs, Renovate PRs"]
    end

    pg[("Postgres<br/>LiteLLM keys and spend, approvals, session labels, pgvector")]
    phoenix["Arize Phoenix<br/>LLM traces"]
    obs["VictoriaMetrics, VictoriaLogs, Grafana<br/>(phase 6), plus OPA decision logs"]
  end

  desktop["Desktop RTX 4090 (24GB), when it's on<br/>large model, preferred for the agent alias"]
  cloud["Cloud models<br/>only for data classified as allowed to leave"]

  hermes -->|"OpenAI API"| litellm
  hermes -->|"MCP"| litellm
  litellm --- plugins
  plugins --> guard
  plugins --> opa
  plugins --> approvals
  guard --> helpers
  litellm --> agentmodel
  litellm --> helpers
  litellm -.->|"first choice when healthy"| desktop
  litellm -.-> cloud
  litellm -->|"signed identity"| dataservice
  litellm --> mcp
  dataservice --> clinical
  dataservice --> opa
  mcp --> homelab
  litellm --> pg
  approvals --> pg
  litellm --> phoenix
  gpu --> obs
  gateway --> obs
  data --> obs
```

The principle the whole design rests on: **governance only counts if the
agent can't go around it.** Hermes runs with a NetworkPolicy (k3s enforces
them out of the box) that allows egress only to LiteLLM, plus Telegram's
published address ranges for its messaging gateway. Hermes' own web and
browser toolsets are turned off; the same capabilities come from MCP servers
behind the gateway. So every model call and every tool call passes through
LiteLLM, and LiteLLM is where keys, budgets, guardrails, policy, approvals and
audit happen. The agent framework is replaceable; the controls don't move.

### One gateway for models and tools

LiteLLM is both the model gateway and the MCP gateway
([ADR 0015](../adr/0015-litellm-as-the-ai-gateway.md)). Off the shelf it gives
virtual keys, budgets and rate limits per key, model aliases and fallbacks for
model calls; for MCP it gives a server registry, per-key and per-team server
access, `allowed_tools` and `allowed_params` per server, pinned tool lists
(against tool poisoning), and guardrail hooks before and after each tool call.

What it doesn't do is decide based on who the agent is acting for, under
which role, with which arguments, against which data. That is the custom
part, kept small and written as LiteLLM custom guardrails that ask OPA
([ADR 0018](../adr/0018-delegated-authorization-for-agents-with-opa.md)).

### Agent authorization

The question every tool call has to answer: **may this agent, acting for
this user under this role, call this tool with these parameters, and what
may it see?**

**Identity comes from credentials, not from what the agent claims.** Each
persona (me, plus one or two test personas such as a guest and a
researcher) is its own Hermes Deployment with its own LiteLLM virtual key,
and LiteLLM ties each key to a user and a team. The gateway plugin derives:

- **Subject:** the user the agent acts for, and their groups, from the key.
- **Actor:** the agent (`hermes`) from the key's metadata, with a ceiling on
  what any agent may do whoever it acts for.
- **Role:** requested by the persona's configuration in a header (Hermes can
  send a fixed per-server identity header). OPA checks the user may assume
  it, like an AWS role's trust policy. Roles carry a purpose of use
  (`operations`, `research`, `care`).

**Effective permission is the intersection of user, role and agent.** The
agent never gets more than the user has, and gets less when the role or the
agent ceiling says so: the same shape as AWS session policies, or OAuth token
exchange's "acting on behalf of" claim (RFC 8693).

**Decisions carry obligations, not just allow or deny.** OPA returns `allow`
with obligations the enforcing component must carry out: mask these columns,
filter these rows, require human approval, label the result with this
classification. A denial carries reasons that go back to the agent and into
the logs.

**Two enforcement points:**

1. **The gateway makes coarse decisions** (`pre_mcp_call`): may this
   subject, actor and role call this tool on this server, with these
   arguments? For third-party MCP servers that can't be changed, this is the
   only control, so argument rules live here: namespaces a role may read,
   repositories it may touch, a tool's risk tier (`read`, `write`,
   `destructive`) from a registry in Git. The plugin then forwards the
   verified identity to the MCP server as a short-lived token signed by the
   gateway.
2. **The data service makes fine-grained decisions.** It's an MCP server
   written for this platform (FastMCP), in front of Postgres. It accepts only
   calls with a valid gateway token (and a NetworkPolicy lets only LiteLLM
   reach it), asks its own OPA about the exact dataset and columns, and
   applies the obligations: column masks, and row filters generated by OPA's
   partial evaluation (the Compile API turns the policy into a SQL `WHERE`
   clause). Its tools are structured (`list_datasets`, `describe_dataset`,
   `query_dataset(dataset, columns, filters, limit)`), because structured
   parameters are what make a call governable. A raw SQL tool, with
   `sqlglot` extracting tables and columns for OPA, is a later stretch.

Coarse checks at the gateway and fine-grained checks at the resource is the
usual production split: a confused or compromised agent can't skip the data
service's own checks.

**What's governed:**

- **Live homelab operations data** (`internal`): cluster state, metrics and
  logs, Argo CD and Renovate activity, through third-party read-only MCP
  servers. Real data with real sensitivities: Secrets are never readable,
  WireGuard peer names and Palworld player logs name friends, and a guest
  role sees service health but not those.
- **Synthetic clinical records** (`restricted`): patients, encounters,
  conditions and medications generated by Synthea, loaded into Postgres by a
  Job, served by the data service. They exercise purpose-of-use rules
  (`research` sees de-identified records of consenting patients only:
  identifiers masked, birth dates reduced to the year, rows filtered on a
  consent flag; `care` sees identified records for its own patient panel),
  minimum-necessary column sets, and approval for bulk exports. The data is
  synthetic, so the public repo and demos are safe; it demonstrates
  patterns, not compliance with any regulation.

**The data catalog is YAML in Git**: datasets, columns, tags (`pii`, `phi`,
`identifier`), owners, classification and allowed purposes, next to the
tool registry and the Rego policies. CI runs `opa test`, builds them into one
OPA bundle and pushes it to GHCR as an OCI artifact, which every OPA
instance pulls. A policy or catalog change is a reviewed, tested PR.

**Every decision is logged.** OPA's decision log goes to stdout, VictoriaLogs
collects it with no extra setup, and Grafana shows decisions by persona,
role, tool and reason.

### Classification and session labels

Content classification feeds the same policies as context:

- **Prompt labels.** The guardrail service labels what the user typed
  (`public`, `internal`, `confidential`, `restricted`; rules first, a
  classifier later) and redacts PII before anything goes to a cloud model.
- **Result labels.** `post_mcp_call` labels every tool result with its
  classification from the catalog, and the guardrail service scans results
  for PII and prompt injection before the model sees them.
- **Session labels only go up.** A session's label is the highest it has
  seen, kept in Postgres by session. Once a session has read restricted data,
  model routing keeps it on the homelab backends (not the desktop's trust
  zone, not the cloud), and tools that can send data out (fetch, GitHub
  writes) are denied for the rest of the session. This is taint tracking,
  and it's the answer to the combination of prompt injection, private data
  and a way to send data out.
- **Retention.** Traces and prompts in Phoenix and LiteLLM's logs are kept for
  a fixed period, and prompt bodies at `restricted` aren't stored at all.

## Phases

| Phase | Goal | Done means |
| --- | --- | --- |
| [7. GPU node](phase-7-gpu-node.md) | Right-size Palworld and the workers, install the Titan X, pass both GPUs through to a new `k3s-gpu-1` VM with the 580 driver and the NVIDIA container toolkit, NVIDIA device plugin, GPU metrics | A pod on `k3s-gpu-1` runs `nvidia-smi` and sees both GPUs; GPU utilization, memory and temperature are in Grafana |
| 8. Inference | `llama-server` per GPU, model files on a PVC fetched by a Job pinned to a Hugging Face revision, a benchmark and a tool-calling smoke test | `/v1/chat/completions` with tools works on both servers; tokens per second recorded in the plan |
| 8b. Desktop GPU (optional) | `desktop/`: a Docker Compose file with a `llamacpp` profile (`llama-server`) on the desktop's RTX 4090 (Docker Desktop, WSL2 backend), `make llm-up` and `make llm-down`, the firewall rule, `desktop.internal`; added to LiteLLM in phase 9 ([ADR 0017](../adr/0017-desktop-gpu-as-an-opportunistic-backend.md)) | From a k3s node, `curl http://desktop.internal:8000/v1/models` with the key lists `agent-desktop`, and without the key or from another LAN device it fails; after phase 9, `agent` answers from the 4090 when it's up and from the Titan X when it's down, with no client change |
| 8c. vLLM on the desktop (optional, any time after 8b) | A `vllm` profile in `desktop/compose.yaml`, serving the same model name on the same port, and a benchmark against `llama-server` with the same model: single-user latency, throughput at 1, 4 and 16 concurrent requests, FP8 against 4-bit quality on the phase 8 tool-calling eval | `make llm-up ENGINE=vllm` serves `agent-desktop` with no LiteLLM change; the benchmark results are written up, and decide which engine is the desktop's default |
| 9. Gateway | CloudNativePG, LiteLLM with aliases (`agent`, `fast`, `embed`, `rerank`, `frontier`), virtual keys, budgets, Phoenix tracing ([ADR 0016](../adr/0016-phoenix-for-llm-tracing.md)), `llm.internal` | Each consumer has its own key; spend, latency and full traces are visible |
| 10. Hermes Agent | Hermes as a Deployment with a PVC, Telegram gateway, MCP via LiteLLM, terminal tool confined to its pod, egress NetworkPolicy | I use it daily from my phone; `curl` to the internet from its pod fails |
| 11. Guardrails and content classification | Guardrail service (Presidio, prompt-injection classifier, guard model), prompt labels, redaction before cloud models, trace retention, red-team evals in CI | PII in a test prompt is redacted before the cloud alias sees it, and `restricted` prompts never reach it; red-team results recorded |
| 12. Agent authorization with OPA | Personas (one Hermes and key each), role assumption, the data catalog and tool registry in Git, the OPA bundle built in CI and pulled from GHCR, the gateway's coarse checks with argument rules for the homelab MCP servers, the data service with Synthea data, signed identity, obligations (masks, row filters from partial evaluation), decision logs and a Grafana dashboard ([ADR 0018](../adr/0018-delegated-authorization-for-agents-with-opa.md)) | The same request from two personas is allowed, masked or denied with stated reasons; the data service rejects calls without a valid gateway token; every decision is in Grafana; `opa test` runs in CI |
| 13. Approvals and session labels | Approval as an obligation (approval service, ntfy or Telegram, deny on timeout), session labels that only go up, routing by trust zone (homelab, desktop, cloud), no tools that send data out after a restricted read | A bulk export or destructive call pings my phone and is denied on timeout; after a session reads clinical data, it can't use the desktop or cloud models or the fetch tool |
| 14. Portfolio packaging | Threat model, write-ups, dashboards, eval numbers, a demo recording | Each piece has a page I can link from a résumé |

Model choices for phase 8, to re-check against what's current then:

- **Titan X (12GB), agent model:** Hermes 4 14B (trained for tool calling,
  pairs with Hermes Agent) or Qwen3 14B, Q4_K_M or Q5_K_M, with a quantized KV
  cache for 16-32k context.
- **GTX 1080 (8GB), helpers:** an embedding model (Qwen3-Embedding-0.6B or
  bge-m3), a reranker, and a guard model (Llama Guard 3 1B or Qwen3Guard),
  with room for a small fast model.
- **Later experiment:** one larger model split across both cards (20GB), such
  as a 30B mixture-of-experts model. LiteLLM aliases make that a config
  change for every client.

## The desktop's RTX 4090 as an extra backend

The Windows desktop (RTX 4090 24GB, Ryzen 9 9950X3D2, 64GB DDR5, WSL2) is
for gaming and model training, but when it's switched on to serve, its GPU can run a much
larger model than the homelab can: about 30B dense fully in VRAM, or a larger
mixture-of-experts model with its experts offloaded to system RAM
(`llama.cpp`'s `--n-cpu-moe`). The 4090 is Ada (compute capability 8.9), so
vLLM, FP8 and current CUDA all work there, unlike on the Pascal cards. The
design is in [ADR 0017](../adr/0017-desktop-gpu-as-an-opportunistic-backend.md):

- **LiteLLM prefers it and falls back without the client noticing.** The
  `agent` alias has two deployments: the desktop with `order: 1` and the
  Titan X with `order: 2`. A short per-deployment `allowed_fails` and
  `cooldown_time` take an offline desktop out of rotation after one failure,
  and background health checks bring it back. Pinned aliases
  (`agent-desktop`, `agent-homelab`) stay available for evals and anything
  that needs a known model.
- **Docker Desktop and one compose file.** Docker Desktop's WSL2 backend runs
  the containers in its own WSL distro and passes the 4090 through using the
  Windows NVIDIA driver, so the main WSL distro, where this repo and its
  tooling live, only needs the `docker` CLI (Docker Desktop's WSL
  integration). `desktop/compose.yaml` starts with one engine, `llamacpp`
  (`llama-server`): the same engine, model format, chat templates and metrics
  as the homelab, which keeps the `agent` fallback predictable, and the only
  option that offloads mixture-of-experts experts to the 64GB of RAM, so it
  can run models bigger than 24GB of VRAM. Its parallel slots (`-np`) cover a
  handful of concurrent agent requests. Each engine is a compose profile that
  publishes port 8000 and serves the model as `agent-desktop`, so a second
  engine can be added later without touching LiteLLM.
- **vLLM comes later, as an experiment** (phase 8c). It's the production
  standard and the 4090 is the only card here that runs it, so it's worth a
  `vllm` profile and a benchmark against `llama-server` with the same model.
  It isn't the starting point: the model must fit in VRAM, it reserves most
  of the VRAM up front, it takes minutes to start, and its continuous
  batching only pays off with many concurrent requests.
- **No Ollama.** It wraps `llama.cpp` and adds nothing here, while working
  against the design: no API key, on-demand model loading (the mid-game VRAM
  grab this design rules out), and its own model names.
- **Gaming wins.** A model server that loads 20GB into VRAM mid-game is the
  failure to avoid, so there's no load-on-demand and no `restart:` policy:
  after a reboot nothing is serving until it's switched on. The switch is
  `make llm-up` (`ENGINE=llamacpp` by default, `vllm` from phase 8c) and `make llm-down`
  from the main WSL distro, wrapping `op run -- docker compose --profile ...
  up -d` and `docker compose --profile "*" down`, plus PowerShell scripts
  for desktop shortcuts. A stopped server refuses connections, so LiteLLM
  falls back at once. Training runs use the same switch.
- **Models live in Docker volumes,** on WSL's ext4 disk. Bind-mounting a
  Windows folder goes through WSL's file-sharing layer, which would make a
  20GB model take minutes to load. `.wslconfig` raises WSL's memory limit
  from half of RAM (32GB) to about 48GB, for expert offload to RAM; the
  limit applies to every distro.
- **Reachable only from the cluster.** Docker Desktop publishes ports on the
  Windows host's own addresses, so no WSL networking changes are needed.
  A DHCP reservation and `desktop.internal` on the router give the desktop a
  fixed name; a Windows firewall rule allows TCP 8000 only from the k3s node
  addresses (pod traffic leaves the cluster from its node's IP). Any broad
  "allow" rule Windows created for Docker Desktop's backend when it first
  asked must go, since firewall allow rules add up and a program-wide rule
  would open the port to the whole LAN. The model server requires an API key
  (`--api-key`, for `llama-server` and later vLLM), from 1Password: `op run`
  injects it on the desktop, and LiteLLM reads the same item through an
  `ExternalSecret`.
- **A separate trust zone.** The desktop runs a browser, games and anti-cheat
  drivers, so it's less controlled than the cluster. Deployments carry a
  trust zone tag, and the routing policy decides what may go there from the
  session's label (phase 13): a session that has read `restricted` data stays
  on the homelab.
- **Observed like the rest.** `llama-server` (with `--metrics`) and vLLM
  expose `/metrics`, scraped through `desktop.internal` by a
  `VMStaticScrape` (a down target is normal there, not an alert). Calls to
  it appear in Phoenix like any other deployment.
- **Versions are pinned and tracked.** Image tags in `desktop/compose.yaml`
  are pinned; Renovate's `docker-compose` manager opens PRs for them, which
  apply on the next `make llm-up`.
- **Gotchas specific to WSL.** Don't install a Linux NVIDIA driver inside
  WSL; the Windows driver provides CUDA to WSL and to Docker Desktop. vLLM
  (phase 8c) turns off pinned memory when it detects WSL, which costs a
  little throughput.
- **Routing gotchas.** The two deployments behind `agent` have different context
  windows, so Hermes' context limit is set to the smaller one (or LiteLLM's
  context-window fallbacks handle overflow). A conversation that switches
  backends loses its prompt cache; LiteLLM's session affinity can pin a
  conversation to one deployment while it's healthy. When the desktop is off
  rather than just not serving, connections time out instead of being
  refused, so the deployment's connect timeout must be short.

## Hardware options later

- **The Maxwell Titan X (2015, 12GB).** It would fit the remaining chipset
  slot (x4), but needs a bigger PSU (three cards are about 680W rated, about
  980W peak with the CPU) and a case with 8 expansion slots for the bottom
  slot. It adds no new software constraint (driver 580 and CUDA 12 still
  support compute capability 5.2; `llama.cpp` needs `sm_52` in its build),
  but it's the slowest of the cards and lacks `dp4a` for quantized kernels.
  It would bring VRAM to 32GB: either a 30B-class model split across three
  cards, or a home for the guard and embedding models so the GTX 1080 can
  serve a second chat model.
- **One newer 24GB card instead,** such as a used RTX 3090, paid for partly
  by selling the Maxwell card. It would outperform all three old cards,
  run vLLM, and end the 580 driver pin. It also needs a bigger PSU.
- **Decide after phase 8's benchmarks:** if VRAM is the limit, the third card
  helps; if tool-calling quality or prompt processing speed is, the newer
  card does. The PSU upgrade is needed either way.

## Repositories

This repo stays the deployment repo: manifests, values and runbooks, synced by
Argo CD, plus `desktop/` for the desktop's model server (compose file,
`.env.tpl`, on/off scripts, firewall rule), applied by hand with `make`. Code I write lives in a separate public repo, `agent-governance`,
with its own CI and tests:

```
litellm_plugins/   custom guardrails: OPA client, identity tokens, approvals, labels
policies/          Rego policies and opa test suites
catalog/           data catalog and tool registry (YAML), bundled with policies/
data-service/      FastMCP: governed access to Postgres datasets, its own OPA checks
seed/              Synthea configuration and the load Job's script
guardrail-service/ FastAPI: Presidio, prompt-injection and guard-model checks
approval-service/  FastAPI: approval requests, notifications, decisions, audit
evals/             red-team suites (promptfoo or garak), tool-calling and policy evals
```

CI there runs `opa test` and the service tests, then builds images to GHCR
(LiteLLM with the plugins baked in, the data service and the two other
services) and the OPA bundle as an OCI artifact. Renovate here opens a PR when a new tag appears, so a release of
the governance code deploys the same way a chart update does: a reviewed
`deploys-on-merge` PR. That's the "deploy flow for personal projects" from the
README's nice-to-have list.

## Risks and open questions

- **Tool calling quality on a 14B local model.** Expect it to be worse than
  frontier models. The `frontier` alias, gated by classification, covers hard
  tasks that aren't sensitive. Phase 8's tool-calling eval decides the default
  model.
- **Approval waits vs. MCP client timeouts.** Holding a tool call open while I
  decide only works if Hermes' MCP timeout is longer than the approval window.
  If it isn't, the fallback is to deny with an approval ID and grant a
  short-lived, argument-bound permission on retry. Spike this early in phase 13.
- **Identity per persona, not per chat user.** Hermes sends a fixed identity
  header per MCP server (or its profile name), not the messaging user it's
  talking to, so each persona is its own Hermes and key. That's also the more
  trustworthy design: identity comes from the key the gateway issued.
- **The gateway's identity token.** The plugin needs LiteLLM to forward a
  header it adds to the MCP server. Confirm LiteLLM passes plugin-added
  headers through to MCP servers in phase 12; if not, the data service
  verifies the LiteLLM key with LiteLLM's key info API instead.
- **Written from scratch.** The code, policies, catalog and naming here are
  generic and contain nothing from any employer.
- **LiteLLM's open-source vs. enterprise split.** The design uses virtual
  keys, budgets, MCP permissions and custom guardrails. Check each one is in
  the open-source build before depending on it in phase 9.
- **Hermes' built-in tools.** Anything Hermes does without MCP (its terminal,
  file tools) runs inside its own pod, so the pod's security context, volume
  and egress policy are the controls there, not the gateway.
- **Driver 580's end of life.** NVIDIA will eventually stop shipping fixes for
  the branch. The GPU node is LAN-only behind WireGuard, which limits the
  exposure; a GPU upgrade is the real fix.
