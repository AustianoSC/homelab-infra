# Architecture decision records

Short records of the decisions that shaped this repo: what was chosen, what it
was chosen over, and what it costs. Newer records can supersede older ones;
they are never rewritten to hide a change of mind.

| # | Decision | Status |
| --- | --- | --- |
| [0001](0001-k3s-over-talos.md) | k3s on Ubuntu VMs, not Talos | Accepted |
| [0002](0002-vms-over-lxc.md) | Full VMs, not LXC containers, for the nodes | Accepted |
| [0003](0003-one-control-plane.md) | One control plane and two workers | Accepted |
| [0004](0004-encrypted-state-in-s3.md) | OpenTofu state in S3, encrypted client-side | Superseded by 0019 |
| [0005](0005-metallb-over-servicelb.md) | MetalLB instead of k3s' servicelb | Accepted |
| [0006](0006-local-path-over-longhorn.md) | local-path storage instead of Longhorn | Accepted |
| [0007](0007-pull-based-gitops.md) | Pull-based GitOps with Argo CD | Accepted |
| [0008](0008-external-secrets-for-1password.md) | External Secrets Operator for 1Password secrets | Accepted |
| [0009](0009-router-config-as-code.md) | Router WireGuard peers and firewall rules as code, with Ansible and `uci` | Accepted |
| [0010](0010-dns-names-in-dnsmasq.md) | Internal DNS names in dnsmasq, with AdGuard forwarding to it | Accepted |
| [0011](0011-renovate-for-dependency-updates.md) | Dependency updates with the hosted Renovate GitHub App | Accepted |
| [0012](0012-victoriametrics-for-observability.md) | VictoriaMetrics, VictoriaLogs and Grafana for observability | Accepted |
| [0013](0013-gpu-passthrough-to-a-k3s-node.md) | GPUs passed through to a dedicated k3s node, driver pinned to 580 | Proposed |
| [0014](0014-llama-cpp-for-inference.md) | llama.cpp's llama-server for model serving | Proposed |
| [0015](0015-litellm-as-the-ai-gateway.md) | LiteLLM as the gateway for models and MCP tools, with OPA and approvals as plugins | Proposed |
| [0016](0016-phoenix-for-llm-tracing.md) | Arize Phoenix for LLM tracing | Proposed |
| [0017](0017-desktop-gpu-as-an-opportunistic-backend.md) | The desktop's RTX 4090 as an opportunistic backend behind LiteLLM | Proposed |
| [0018](0018-delegated-authorization-for-agents-with-opa.md) | Delegated authorization for agents with OPA | Proposed |
| [0019](0019-encrypted-state-in-cloudflare-r2.md) | OpenTofu state in Cloudflare R2, encrypted client-side | Accepted |
