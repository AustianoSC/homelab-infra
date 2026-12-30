# 0013. GPUs passed through to a dedicated k3s node, driver pinned to 580

Status: Proposed (2026-12). To be built in phase 7; see
[the plan](../plans/phase-7-gpu-node.md) and the
[AI platform roadmap](../plans/ai-platform-roadmap.md).

## Context

The homelab is getting a Titan X (Pascal, 12GB) next to the GTX 1080 (8GB),
to serve open models for a self-hosted agent and for portfolio work on LLM
gateways and governance. Everything else on the cluster is deployed by Argo CD
from this repo, with secrets from 1Password and metrics in VictoriaMetrics.

Both cards are Pascal (compute capability 6.1). CUDA 13 removed support for
Maxwell, Pascal and Volta, and NVIDIA's 580 driver branch is the last one
that supports them.

The host has 32GB and the three nodes are given 27GB, but use far less: on
2026-12-04 the whole cluster used about 7.9GB, Palworld 1.3GB (peak 1.55GB)
against a 10Gi request, and `k3s-worker-2` 3.5GB of its 8GB.

## Decision

- **Pass both GPUs through to one new k3s agent VM, `k3s-gpu-1`**, created by
  OpenTofu like the other nodes, with a `q35` machine and OVMF firmware.
  The cards are referenced through Proxmox PCI resource mappings, so the
  unprivileged `tofu@pve` user can attach them.
- **Install the driver on the node with Ansible**: Ubuntu's
  `nvidia-driver-580-server`, held, and the NVIDIA container toolkit. k3s
  picks up the `nvidia` runtime by itself, and NVIDIA's device plugin
  advertises `nvidia.com/gpu`.
- **Taint the node**, so only pods that tolerate it and request a GPU run
  there.
- **Give it 10GB, paid for by right-sizing.** Based on a month of Grafana
  metrics, Palworld's memory request drops from 10Gi to 1Gi (limit 6Gi),
  `k3s-worker-1` goes from 16GB to 10GB, and `k3s-worker-2` from 8GB to 4GB,
  giving `k3s-gpu-1` 10GB while keeping the cluster total at 27GB. Inference
  with full GPU offload needs only a couple gigabytes of RAM, so 10GB leaves
  comfortable headroom for model loading, KV/prompt caches, and future
  experiments.

## Alternatives

- **A standalone VM with Docker Compose for inference.** Simpler on day one
  and no device plugin, but it would be a second way to deploy and configure
  things, outside Argo CD, External Secrets and the monitoring stack.
- **The GPUs on `k3s-worker-1`,** so the platform services, Palworld and the
  models share one node. Saves a VM's overhead (about 1GB) and one node to
  manage. Co-location gains no speed: calls between VMs on one Proxmox bridge
  take well under a millisecond, and model responses take seconds. The cost
  is the blast radius: driver installs, firmware changes and GPU hangs mean
  node reboots, and each would disconnect Palworld players. A tainted GPU
  node is also the pattern larger clusters use.
- **An LXC container sharing the host's driver.** Lighter, but the host would
  run the NVIDIA driver, and [ADR 0002](0002-vms-over-lxc.md) already chose
  VMs for isolation.
- **The NVIDIA GPU Operator.** It manages the driver, toolkit, device plugin
  and DCGM as one unit, which is the standard on bigger clusters. Its driver
  containers track current branches, which no longer support Pascal, and
  DCGM's Pascal support is limited. With the driver pinned on the node, only
  the device plugin is left, and its own chart is smaller.
- **Parking Palworld or buying RAM first.** Neither is needed: the
  allocations were sized by guesswork before monitoring existed, and measured
  use leaves plenty of room inside the current 27GB.

## Consequences

- GPU workloads are ordinary Kubernetes workloads: Argo CD Applications,
  `ExternalSecret`s, `VMServiceScrape`s, with `runtimeClassName: nvidia`, a
  toleration and an `nvidia.com/gpu` limit.
- The driver branch can't move. Renovate doesn't track it, and a newer branch
  means new GPUs. Container images must be CUDA 12.x and include kernels for
  compute capability 6.1.
- The Proxmox host needs a one-time VFIO setup (in `docs/bootstrap.md`), which
  `make rebuild` doesn't reproduce, like the API user.
- `k3s-gpu-1`'s 10GB is pinned for DMA and can't be ballooned or overcommitted.
- Palworld keeps running, with a 6Gi limit instead of 14Gi. Its memory grows
  with players and uptime, so the limit is checked against a few weekends of
  metrics; an OOM kill shows in Grafana.
- `k3s-worker-1` (10GB) hosts both Palworld and, from phase 9, the platform
  services, so its use is re-checked before each phase adds to it.
