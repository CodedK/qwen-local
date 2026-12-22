# qwen-local

This repo sets up a local Qwen coding stack on Windows. One PowerShell script checks your GPU and RAM, picks models that will actually fit, installs Ollama along with three coding clients, and wires their configs together.

The idea is to offload routine work like refactors, boilerplate, tests, docs, and commit messages onto your own GPU instead of burning metered cloud API tokens.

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

The installer is idempotent, so you can re-run it whenever you want. Passing `-All` also pulls the larger uncensored dense model, or you can drop `-All` for a leaner setup. Without those two one-time PowerShell commands above, Windows refuses to run cloned `.ps1` scripts.

If you just want to see what tier your machine lands in without changing anything:

```powershell
.\scripts\detect-hardware.ps1
```

## What gets installed

| Layer | Component | What it does |
|---|---|---|
| Runtime | [Ollama](https://ollama.com) | Model management and an OpenAI-compatible API on `:11434` |
| Terminal agent | [Qwen Code CLI](https://github.com/QwenLM/qwen-code) | Terminal agent like Claude Code that reads/edits files and runs commands |
| IDE agent | [Cline](https://marketplace.visualstudio.com/items?itemName=saoudrizwan.claude-dev) | Plan/act coding agent with diff approval inside VS Code |
| Autocomplete | [Continue.dev](https://continue.dev) | Inline tab completion backed by a small FIM model |

The installer also builds short model aliases so you don't have to keep typing long Hugging Face strings:

| Alias | Backing model | Role |
|---|---|---|
| `qwen-coder` | Qwen3-Coder 30B-A3B | Agentic file editing and tool use |
| `qwen-coder-next` | Qwen3-Coder-Next 80B-A3B | Strongest local agent (needs >= 64 GB RAM, pull it yourself) |
| `qwen38-9b` | Qwen3.8 9B (uncensored) | Fast general chat that fits in VRAM |
| `qwen38-27b` | Qwen3.8 27B (uncensored) | Tougher reasoning, slow unless you have plenty of VRAM |
| `qwen-fim` | Qwen2.5-Coder 3B base | Tab autocomplete with context pinned low to save VRAM |

Only the aliases whose backing model is actually installed get created.

## Dense vs MoE

A dense model touches every parameter on every token. A Mixture-of-Experts (MoE) model only activates a small slice. Qwen3-Coder-30B is "A3B", meaning 3B active parameters out of 30B total.

Because token generation is memory-bandwidth bound:

```
tok/s  ~  usable_RAM_bandwidth  /  GB_of_weights_read_per_token
```

The moment a model spills out of VRAM into system RAM, MoE wins by a mile. Here's what I measured on my reference box (RTX 2060 SUPER 8 GB, DDR4-2133, ~25.6 GB/s):

| Model | Size on disk | GPU/CPU split | tok/s |
|---|---|---|---|
| Qwen3-Coder 30B (MoE) | 18 GB | 69% CPU / 31% GPU | 13.5 |
| Qwen3.8 27B (dense) | 16 GB | 65% CPU / 35% GPU | 1.39 |

With almost the exact same CPU split, the bigger MoE model ran about 10x faster than the dense one. Short version: if a model won't fit completely in VRAM, go with MoE.

## Hardware tiers

`detect-hardware.ps1` subtracts ~1.5 GB from total VRAM for desktop headroom and maps what's left to a tier:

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

System RAM gates the top tiers too. Qwen3-Coder-Next needs at least 64 GB of RAM, so the script automatically steps down if your box has less.

## Day-to-day usage

For the terminal agent:

```powershell
cd C:\path\to\your\project
qwen                      # starts with the default model
```

Inside the CLI, run `/model` to swap between aliases on the fly.

In VS Code, open the Cline sidebar for agent work or just hit Tab for Continue autocomplete.

For quick direct chat:

```powershell
ollama run qwen38-9b
```

To check what's loaded and how much spilled onto CPU:

```powershell
ollama ps
```

To re-check token speed after changing anything:

```powershell
.\scripts\benchmark.ps1
```

## Handing chores off from Claude Code

Local models are slower than cloud APIs, sure, though they cost nothing to run. The setup that actually pays off is letting Claude Code hand Qwen the boring, mechanical parts of a task: docstring passes, test stubs, changelog drafts, and log summaries. You still review the result, and a slow round trip doesn't matter when you're not staring at a spinner.

The lightest option just prints Qwen's answer to stdout so Claude can read it and make the edits itself:

```powershell
.\scripts\ask-qwen.ps1 -Prompt 'Summarise what this script does in two sentences.' -Files scripts\qwen-models.ps1
```

| Option | How it works | Qwen edits files? |
|---|---|---|
| A. `ask-qwen.ps1` | Shell out and get text back. Driven by the `delegate-to-qwen` skill. | No |
| B. `mcp/qwen-mcp` | MCP server that adds `ask_qwen` next to `Read` and `Bash`. Register it with `install-qwen-mcp.ps1`. | No |
| C. `qwen-task.ps1` | Hands a whole file-editing job to Qwen Code CLI behind git safety checks. | Yes |

[docs/delegation.md](docs/delegation.md) covers when to pick each option, how to prompt a smaller model so it doesn't go sideways, and how each path tends to fail.

Watch the latency before putting this in an interactive loop. On the reference box, `qwen-coder` runs at 13.5 tok/s, cold model loads add 7 to 50 seconds, and a small single-file edit through option C took 487 seconds end to end. Save it for background chores.

## When things run slow

Check these in order, since the first one catches most slowdowns:

1. Drop `num_ctx`. On Windows, running out of VRAM doesn't throw an error. The driver quietly pages over PCIe while `ollama ps` still claims `100% GPU`, and throughput falls off a cliff (~200x slower). I measured 39.8 tok/s at `ctx 16384` and 0.2 tok/s at `ctx 24576`.
2. Make sure nothing is downloading in the background. A concurrent `ollama pull` knocked the same model from 22.7 down to 0.3 tok/s.
3. Run `ollama ps` and check the GPU/CPU split. Heavy CPU offloading on a dense model means you should drop to a smaller quant.
4. Close open browser tabs and reload the model. Browsers quietly sit on hundreds of MB of VRAM.

Every other failure mode I hit while building this is documented in [docs/troubleshooting.md](docs/troubleshooting.md).

## Updating Claude Code and related tools

I used to keep `update-claude-stack.ps1` in this repo for updating Claude Code, plugin marketplaces, global npm CLIs, and VS Code extensions. Since it had nothing to do with Qwen, I moved it to its own cross-platform Python repo: [claude-updater](https://github.com/CodedK/claude-updater).

```bash
python update_claude.py --dry-run   # preview what would change
python update_claude.py             # run updates
```

## Scripts

`install.ps1` runs `detect-hardware`, `pull-models`, `create-modelfiles`, `configure-clients`, and `benchmark` in order. Every script is idempotent, so you can run any of them standalone.

| Script | What it does |
|---|---|
| `install.ps1` | Detect, install, pull, and configure (the main entry point) |
| `detect-hardware.ps1` | Profile the box, pick a tier, and write `hardware-profile.json` |
| `pull-models.ps1` | Download the tier's models with retries |
| `create-modelfiles.ps1` | Build the short tuned aliases |
| `configure-clients.ps1` | Write Qwen Code and Continue configs |
| `import-local-gguf.ps1` | Rescue a downloaded-but-uncommitted GGUF |
| `benchmark.ps1` | Measure real tok/s and GPU/CPU split |
| `ask-qwen.ps1` | Send a prompt and files to a local model and print the reply (option A) |
| `qwen-models.ps1` | List tags `ask-qwen.ps1` can target, with size and family |
| `qwen-task.ps1` | Hand a file-editing task to Qwen Code behind git safety rails (option C) |
| `install-qwen-mcp.ps1` | Register the `qwen-mcp` server with Claude Code (option B) |

## Docs

| File | What's in it |
|---|---|
| [docs/hardware-sizing.md](docs/hardware-sizing.md) | Bandwidth math, tier logic, and how to size a new machine |
| [docs/model-catalog.md](docs/model-catalog.md) | Verified repos, exact file sizes, and quant tradeoffs |
| [docs/troubleshooting.md](docs/troubleshooting.md) | Every bug and failure mode I ran into, with fixes |
| [docs/clients.md](docs/clients.md) | Per-client configuration details |
| [docs/delegation.md](docs/delegation.md) | Comparing the three ways to hand work to Qwen from Claude Code |
| [CLAUDE.md](CLAUDE.md) | Repo notes for Claude Code |

## Requirements

- Windows 10 or 11
- PowerShell 5.1+ (7+ is nicer)
- Node.js >= 22 (for Qwen Code CLI)
- Around 45 GB of free disk space for the full model set
- An NVIDIA GPU is recommended (CPU-only works, just slowly)

The installer installs or verifies `winget`, `git`, and VS Code where it can.

## About the uncensored models

The `qwen38-*` aliases use community abliterated builds, where the refusal direction is orthogonalized out of the weights with the [Heretic](https://github.com/p-e-w/heretic) weight edit.

Abliteration takes a slight edge off instruction following and tool calling, which you notice fast inside an agent loop. That's why unmodified `qwen-coder` stays the default for agent work while the uncensored builds sit next to it for direct chat.

## License

MIT. See [LICENSE](LICENSE).
