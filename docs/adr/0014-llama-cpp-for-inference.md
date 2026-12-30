# 0014. llama.cpp's llama-server for model serving

Status: Proposed (2026-12). To be built in phase 8; see
[the plan](../plans/phase-8-inference.md) and the
[AI platform roadmap](../plans/ai-platform-roadmap.md).

## Context

The models run on two Pascal GPUs: a Titan X (12GB) and a GTX 1080 (8GB),
both compute capability 6.1, with no tensor cores and slow FP16. Clients
(LiteLLM, and through it Hermes Agent) expect an OpenAI-compatible API with
tool calling, embeddings and reranking. The models that fit are about 14B
parameters at 4 to 5-bit quantization per card, or about 30B split across
both.

## Decision

Serve every model with `llama.cpp`'s `llama-server`, one Deployment per GPU:

- the Titan X serves the agent model;
- the GTX 1080 serves the helpers: embeddings, a reranker and the guard model
  the guardrails use.

GGUF model files live on a `local-path` volume on `k3s-gpu-1`'s data disk,
downloaded by a Job pinned to a Hugging Face revision, so a rebuild fetches
the same bytes. Images are CUDA 12.x builds that include `sm_61` kernels:
the published `llama.cpp` CUDA images if they still do, otherwise a build
from source in CI, pushed to GHCR.

## Alternatives

- **vLLM or SGLang.** The standard for production serving, with continuous
  batching and paged attention. Both need compute capability 7.0 or newer, so
  neither runs on these cards.
- **Ollama.** Built on `llama.cpp` and the easiest to start with. It hides the
  settings that matter on small cards (KV cache quantization, context size,
  GPU split, chat templates for tool calling), and loads and unloads models on
  demand, which makes memory use harder to reason about. `llama-server`
  exposes all of it directly.
- **One model split across both cards.** Allows a 30B-class model, but leaves
  nowhere to run the embedding and guard models the guardrails need. Kept as
  an experiment: the LiteLLM aliases make the switch a configuration change.
- **ExLlamaV2 / TabbyAPI.** Fast on newer cards, but depends on FP16 throughput
  Pascal doesn't have.

## Consequences

- One OpenAI-compatible API for chat, tool calls, embeddings and reranking,
  so LiteLLM treats the local models like any provider.
- No continuous batching to speak of. That's fine for one user and a few
  agents, and the wrong choice for serving many users.
- Prompt processing is slow on Pascal, so the first turn of an agent session,
  with its large system prompt, takes seconds. The prompt cache makes later
  turns fast.
- Each Deployment owns a whole GPU (`nvidia.com/gpu: 1`); there's no sharing
  and no spare card for a rollout, so the strategy is `Recreate`.
- Model files are big (5 to 15GB each). The 100GB data disk holds a handful;
  old ones must be cleaned up by hand.
