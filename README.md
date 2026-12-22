# qwen-local

Local Qwen coding stack for Windows. One PowerShell script detects your GPU and RAM, picks models that fit your hardware, installs Ollama and three coding clients, and configures them together.

It moves routine coding tasks (refactors, boilerplate, tests, docs, commit messages) off metered cloud APIs and onto your local GPU.

## Quick start

```powershell
git clone https://github.com/CodedK/qwen-local.git $env:USERPROFILE\qwen-local
cd $env:USERPROFILE\qwen-local

# One-time, on a fresh machine: allow local scripts to run and clear the
# "downloaded from the internet" flag Windows puts on cloned files.
Set-ExecutionPolicy -Scope CurrentUser RemoteSigned -Force
Get-ChildItem -Recurse *.ps1 | Unblock-File

.\scripts\install.ps1 -All
```

The installer is idempotent, so you can re-run it at any time. Passing `-All` also pulls the large uncensored dense model. Omit `-All` for a smaller install. Without the two one-time PowerShell commands above, Windows blocks cloned `.ps1` scripts with a security error.

To preview hardware detection without changing anything:

```powershell
.\scripts\detect-hardware.ps1
```

## What you get

| Layer | Component | Why |
|---|---|---|
| Runtime | [Ollama](https://ollama.com) | Model management + OpenAI-compatible API on `:11434` |
| Terminal agent | [Qwen Code CLI](https://github.com/QwenLM/qwen-code) | Terminal agent similar to Claude Code: reads/edits files and runs commands |
| IDE agent | [Cline](https://marketplace.visualstudio.com/items?itemName=saoudrizwan.claude-dev) | Plan/act modes with diff approval inside VS Code |
| Autocomplete | [Continue.dev](https://continue.dev) | Inline tab-completion from a small FIM model |

It also creates short, tuned model aliases so you do not have to type long Hugging Face references:

| Alias | Backing model | Role |
|---|---|---|
| `qwen-coder` | Qwen3-Coder 30B-A3B | Agentic file editing and tool use |
| `qwen-coder-next` | Qwen3-Coder-Next 80B-A3B | Strongest local agent (needs >= 64 GB RAM, pull separately) |
| `qwen38-9b` | Qwen3.8 9B (uncensored) | Fast general chat, fits fully in VRAM |
| `qwen38-27b` | Qwen3.8 27B (uncensored) | Harder reasoning, slow without enough VRAM |
| `qwen-fim` | Qwen2.5-Coder 3B base | Tab autocomplete, context pinned low to save VRAM |

Only aliases whose backing model is installed get built.

## Dense vs MoE

Model choice in this repo comes down to one architectural split.

A **dense** model activates every parameter on every token. A **Mixture-of-Experts (MoE)** model activates a small subset. Qwen3-Coder-30B is "A3B", meaning **3B active parameters** out of 30B total.

Token generation speed is bound by memory bandwidth:

```
tok/s  ~  usable_RAM_bandwidth  /  GB_of_weights_read_per_token
```

When a model spills from VRAM into system RAM, MoE runs much faster. Measured on the reference machine (RTX 2060 SUPER 8 GB, DDR4-2133, ~25.6 GB/s):

| Model | Size on disk | GPU/CPU split | **tok/s** |
|---|---|---|---|
| Qwen3-Coder 30B **MoE** | 18 GB | 69% CPU / 31% GPU | **13.5** |
| Qwen3.8 27B **dense** | 16 GB | 65% CPU / 35% GPU | **1.39** |

At almost the same CPU split, the larger MoE model runs **~10x faster** than the dense model. Both speeds are measured on that hardware.

> **Rule:** if a model does not fit in VRAM, pick MoE.

## Hardware tiers

`detect-hardware.ps1` estimates usable VRAM (total VRAM minus ~1.5 GB desktop reserve) and selects a tier:

| Usable VRAM | Agent model | Uncensored model |
|---|---|---|
| < 1 GB (no GPU) | `qwen3.5:4b` | Qwen3.8-9B Q4_K_S |
| <= 6 GB | Qwen3-Coder 30B (hybrid) | Qwen3.8-9B IQ4_XS |
| <= 10 GB | Qwen3-Coder 30B (hybrid) | Qwen3.8-9B Q4_K_M |
| <= 14 GB | Qwen3-Coder 30B | Qwen3.8-27B IQ2_M |
| <= 20 GB | Qwen3-Coder 30B | Qwen3.8-27B IQ4_XS |
| <= 32 GB | Qwen3-Coder 30B | Qwen3.8-27B Q4_K_M |
| <= 64 GB | Qwen3-Coder-Next 80B-A3B | Qwen3.8-27B Q6_K |
| > 64 GB | Qwen3-Coder-Next Q8_0 | Qwen3.8-27B Q8_0 |

System RAM gates the top tiers: Qwen3-Coder-Next requires >= 64 GB RAM and falls back to a lower tier automatically if the machine has less.

## Daily use

Terminal agent (Qwen Code CLI):

```powershell
cd C:\path\to\your\project
qwen                      # starts with the default model
```

Inside the CLI, `/model` switches between aliases at runtime.

In VS Code, open the Cline sidebar for agent tasks or press Tab for Continue autocomplete.

Direct chat:

```powershell
ollama run qwen38-9b
```

Check which model is loaded and its GPU/CPU split:

```powershell
ollama ps
```

Re-measure speed after any config change:

```powershell
.\scripts\benchmark.ps1
```

## Delegating work from Claude Code

Local models are slower than cloud APIs, and they are free to run. The practical workflow is to let Claude Code offload bulk mechanical tasks to Qwen (docstring passes, test scaffolds, changelog drafts, log summaries) where you review the output and latency stays out of your way.

The simplest primitive prints Qwen's answer on stdout so Claude can review and apply any edits:

```powershell
.\scripts\ask-qwen.ps1 -Prompt 'Summarise what this script does in two sentences.' -Files scripts\qwen-models.ps1
```

| Option | What it is | Qwen edits files? |
|---|---|---|
| A. `ask-qwen.ps1` | Shell out, get text back. Driven by the `delegate-to-qwen` skill. | No |
| B. `mcp/qwen-mcp` | MCP server exposing `ask_qwen` next to `Read` and `Bash`. Register with `install-qwen-mcp.ps1`. | No |
| C. `qwen-task.ps1` | Hands a whole file-touching task to Qwen Code CLI behind git safety rails. | Yes |

See [docs/delegation.md](docs/delegation.md) for trade-offs, prompt patterns for smaller models, and common failure modes.

Expect noticeable latency. On the reference machine, `qwen-coder` runs at 13.5 tok/s, cold model loads add 7 to 50 seconds, and a small single-file edit through option C took 487 seconds end to end. Use delegation for background chores and keep it off interactive paths.

## If it is slow

Check these in order. The first cause is the most common:

1. **Lower `num_ctx`.** On Windows, exceeding VRAM does not raise an error. The driver silently pages over PCIe while `ollama ps` still reports `100% GPU`, and throughput drops ~200x. Measured: `ctx 16384` gave 39.8 tok/s while `ctx 24576` dropped to **0.2 tok/s**.
2. **Check for active downloads.** A concurrent `ollama pull` dropped the same model from 22.7 to 0.3 tok/s.
3. **Inspect the GPU/CPU split** with `ollama ps`. Heavy CPU offloading on a dense model means you need a smaller quantization.
4. **Free VRAM.** Browsers hold hundreds of MB. Close them and reload the model.

Full list of failure modes and fixes: [docs/troubleshooting.md](docs/troubleshooting.md).

## Companion utility: keeping AI tooling current

This repo previously shipped `update-claude-stack.ps1` to update Claude Code, its plugin marketplaces, global npm CLIs, and VS Code extensions. Because it is independent of Qwen, it now lives in its own cross-platform Python repository: **[claude-updater](https://github.com/CodedK/claude-updater)**.

```bash
python update_claude.py --dry-run   # show what would change
python update_claude.py             # run updates
```

## Scripts

`install.ps1` runs `detect-hardware`, `pull-models`, `create-modelfiles`, `configure-clients`, and `benchmark` in sequence. Every script is idempotent and can be run on its own.

| Script | Job |
|---|---|
| `install.ps1` | Detect, install, pull, configure. The main entry point |
| `detect-hardware.ps1` | Profile the machine, pick a tier, write `hardware-profile.json` |
| `pull-models.ps1` | Download the tier's models (with retries) |
| `create-modelfiles.ps1` | Build short tuned aliases |
| `configure-clients.ps1` | Write Qwen Code and Continue configs |
| `import-local-gguf.ps1` | Rescue a downloaded-but-uncommitted GGUF |
| `benchmark.ps1` | Measure real tok/s and GPU split |
| `ask-qwen.ps1` | Send a prompt and files to a local model and print the answer (option A) |
| `qwen-models.ps1` | List tags `ask-qwen.ps1` can target, with size and family |
| `qwen-task.ps1` | Hand a file-touching task to Qwen Code behind git safety rails (option C) |
| `install-qwen-mcp.ps1` | Register the `qwen-mcp` server with Claude Code (option B) |

## Documentation

| Doc | Contents |
|---|---|
| [docs/hardware-sizing.md](docs/hardware-sizing.md) | Bandwidth math, tier logic, how to size a new machine |
| [docs/model-catalog.md](docs/model-catalog.md) | Verified repos, exact file sizes, quant tradeoffs |
| [docs/troubleshooting.md](docs/troubleshooting.md) | Failures hit during development, with fixes |
| [docs/clients.md](docs/clients.md) | Per-client configuration details |
| [docs/delegation.md](docs/delegation.md) | Handing work to Qwen from Claude Code: the three options compared |
| [CLAUDE.md](CLAUDE.md) | Repo context for Claude Code |

## Requirements

- Windows 10 or 11
- PowerShell 5.1+ (7+ recommended)
- Node.js >= 22 (for Qwen Code CLI)
- ~45 GB free disk space for the full model set
- NVIDIA GPU recommended (CPU-only works at lower speed)

The installer installs or verifies `winget`, `git`, and VS Code where possible.

## Note on the uncensored models

The `qwen38-*` aliases use community abliterated builds where the refusal direction is orthogonalized out of the weights using the [Heretic](https://github.com/p-e-w/heretic) weight-editing method.

Abliteration slightly reduces instruction-following and tool-calling reliability, which matters most inside agent loops. For that reason, unmodified `qwen-coder` stays the default agent model, and the uncensored builds are installed alongside it for direct chat.

## License

MIT. See [LICENSE](LICENSE).
