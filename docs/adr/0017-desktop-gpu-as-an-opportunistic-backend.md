# 0017. The desktop's RTX 4090 as an opportunistic backend behind LiteLLM

Status: Proposed (2026-12). To be built in phases 8b and 9; see the
[AI platform roadmap](../plans/ai-platform-roadmap.md).

## Context

The homelab's GPUs (Titan X 12GB and GTX 1080 8GB, both Pascal) limit the
agent to about a 14B model, with slow prompt processing. The Windows desktop
has an RTX 4090 (24GB, Ada), a Ryzen 9 9950X3D2 and 64GB of DDR5, and its
main WSL2 distro is where this repo's tooling runs. It's used for gaming and
model training, so it's available some of the time and must never be slowed
down by the homelab when it's in use. It isn't a cluster node.

## Decision

- **Serve a large model from Docker Desktop with one compose file.** Docker
  Desktop's WSL2 backend runs containers in its own WSL distro, with the 4090
  passed through by the Windows NVIDIA driver.
- **Start with `llama-server` only.** It's the homelab's engine
  ([ADR 0014](0014-llama-cpp-for-inference.md)), so both backends behind
  `agent` share a model format, chat templates, tool-calling behaviour and
  metrics. It's the only engine that offloads mixture-of-experts experts to
  system RAM, which lets the 4090 and 64GB run models larger than 24GB of
  VRAM. It starts in seconds, and its parallel slots cover a handful of
  concurrent agent requests.
- **Add vLLM later as a second profile** (phase 8c), with a benchmark
  against `llama-server` on the same model. Each engine is a compose profile
  that publishes port 8000 and serves the model as `agent-desktop`, so
  adding or switching engines doesn't touch LiteLLM. The benchmark decides
  the default.
- **An explicit on/off switch, not load-on-demand.** `make llm-up` (with
  `ENGINE=llamacpp` as the default) and `make llm-down`, run from the main WSL distro through
  Docker Desktop's WSL integration, with PowerShell scripts for desktop
  shortcuts. No `restart:` policy, so it's off after every reboot. Stopping
  frees the VRAM and makes the port refuse connections.
- **Put it behind the same alias as the homelab model.** In LiteLLM, the
  `agent` model name has the desktop deployment at `order: 1` and the Titan X
  at `order: 2`, with a short per-deployment `allowed_fails` and
  `cooldown_time` on the desktop and a short connect timeout. Clients ask for
  `agent` and get the best model available. `agent-desktop` and
  `agent-homelab` name each one explicitly.
- **Reachable only from the cluster:** Docker Desktop publishes the port on
  the Windows host; a DHCP reservation and `desktop.internal` give it a
  fixed name; a Windows firewall rule allows TCP 8000 only from the k3s node
  addresses; the model server requires an API key from 1Password,
  injected with `op run` on the desktop and read by LiteLLM through an
  `ExternalSecret`.
- **Models in Docker volumes**, on WSL's ext4 disk, not in Windows folders.
- **Treated as a separate trust zone** by the routing policy
  ([ADR 0018](0018-delegated-authorization-for-agents-with-opa.md)): a
  session that has read `restricted` data stays on the homelab.

## Alternatives

- **A dedicated WSL distro with Docker Engine and the NVIDIA container
  toolkit.** No Docker Desktop, and the same compose file would work. But a
  separate distro isolates packages, not resources: every WSL2 distro shares
  one VM, kernel, memory limit and networking mode. Its services sit behind
  WSL's NAT, so reaching them from the LAN needs mirrored networking (a
  global setting that changes the main distro too) or `netsh` port
  forwarding. Docker Desktop does both GPU and port publishing out of the
  box, and is free for personal use.
- **Native Windows binaries** (`llama.cpp`'s CUDA build). The fewest layers,
  but no path to vLLM, and the setup and versions would live outside the
  compose file that Renovate can track.
- **vLLM from the start.** The production standard, with continuous batching,
  prefix caching and FP8 on Ada. But the model must fit in VRAM (about 30B at
  4-bit with a modest context on 24GB), it reserves most of the VRAM up
  front, it takes minutes to start, it's slightly slower under WSL, and its
  batching only pays off with many concurrent requests. Worth adding and
  measuring, not worth starting with.
- **Ollama.** The easiest first run, but it wraps `llama.cpp` and adds nothing
  here, while working against the design: no API key, on-demand loading by
  default, and its own model names instead of `agent-desktop`.
- **Other engines.** SGLang overlaps with vLLM; ExLlamaV2/V3 (TabbyAPI) is
  fast for one user but has its own quant formats and a smaller ecosystem;
  TensorRT-LLM is the fastest on NVIDIA but heavy to build for one card; LM
  Studio is GUI-first and doesn't fit a compose file.
- **Join the desktop to k3s as a GPU node.** Kubernetes-native, but a
  Windows gaming machine that sleeps, reboots for updates and runs anti-cheat
  makes a poor node: workloads would be evicted constantly, and Kubernetes
  would treat its absence as a failure rather than normal.
- **Load on demand** (Ollama's behaviour, or a model swapper in front of
  `llama-server`). A request
  mid-game would load a model into VRAM and wreck the game. Unloading after
  an idle timeout doesn't stop the load.
- **A separate alias only** (`large`), with no shared alias. Clearer about
  which model answers, but every client would need its own fallback logic,
  which is what the gateway is for.
- **Wake-on-LAN from the gateway.** Would make the desktop available on
  demand, but waking a machine someone may be about to game on is the wrong
  default. Possible later for night-time batch jobs.

## Consequences

- The agent gets a much better model whenever the desktop is serving, with
  no client changes, and keeps working when it isn't.
- Answers vary in quality depending on which backend served them, and the
  two have different context windows. Hermes' context limit is set to the
  smaller window, and evals use the pinned aliases.
- A conversation that moves between backends loses its prompt cache. Session
  affinity in LiteLLM keeps a conversation on one deployment while it's
  healthy.
- Docker Desktop becomes a dependency on the desktop. If it isn't running,
  neither is the model server, which is the same as "off".
- Windows firewall allow rules add up, so a program-wide rule for Docker
  Desktop's backend (created if its first-run prompt was accepted) would
  open the port to the whole LAN. The runbook checks for and removes it.
- One engine to learn and debug at first. When vLLM is added, it turns off
  pinned memory under WSL, costing a little throughput, and its model files
  (Hugging Face safetensors) are separate from the GGUF files, so the
  desktop's Docker volumes hold two copies of anything served by both.
- The desktop's setup lives in `desktop/` in this repo and is applied by
  hand with `make`, not by Argo CD or Ansible. Image tags are pinned and
  Renovate's `docker-compose` manager proposes updates.
- Sessions that have seen `restricted` data don't go to the desktop, so
  deployments carry a trust zone the routing policy can read, which is also
  a good demonstration of session labels.
