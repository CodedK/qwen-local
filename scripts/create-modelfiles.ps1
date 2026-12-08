<#
.SYNOPSIS
    Creates short, tuned aliases for whichever Qwen models are installed.
.DESCRIPTION
    Raw Hugging Face refs like
      hf.co/mradermacher/Qwen3.8-9B-heretic-uncensored-GGUF:Q4_K_M
    are miserable to type and to put in config files. This wraps each installed
    base model in a stable alias with sampling parameters and a context length
    that suit the model family.

    Aliases created (only for models actually present):
      qwen-coder      -> qwen3-coder:30b (or qwen3.5:4b on cpu-only)
      qwen38-9b       -> Qwen3.8-9B uncensored   (fits fully in VRAM)
      qwen38-27b      -> Qwen3.8-27B uncensored  (dense, hybrid offload)
      qwen-coder-next -> Qwen3-Coder-Next 80B    (MoE, needs >= 64 GB RAM)
      qwen-fim        -> Qwen2.5-Coder FIM base  (autocomplete, low num_ctx)

    Context lengths are derived from hardware-profile.json unless overridden.

    Re-running is safe - `ollama create` overwrites the alias in place and does
    not re-download anything.
#>
[CmdletBinding()]
param(
    # All three default to 0, meaning "derive from hardware-profile.json". Pass a
    # positive number to pin one explicitly.
    #
    # Context length for the big dense model.
    [int]$DenseContext = 0,
    # MoE models stream experts from RAM, so context is cheap for them.
    [int]$MoeContext   = 0,
    # Context for models meant to sit ENTIRELY in VRAM. Kept conservative on small
    # cards: on Windows, overshooting VRAM does not fail - the WDDM driver silently
    # pages over PCIe and throughput drops ~200x while `ollama ps` still says
    # "100% GPU". Measured on an 8 GB RTX 2060S:
    # 8192->43 tok/s, 16384->40 tok/s, 24576->0.2 tok/s.
    [int]$VramFitContext = 0,
    # Autocomplete context. NOT derived from VRAM - it is bounded by what the
    # client sends, and Continue caps its prompt at 1024 tokens. Left at the
    # server default the 3B FIM model costs 2943 MB of VRAM; at 4096 it costs
    # 2261 MB. Both measured on the RTX 3090. That 682 MB is pure waste on a card
    # already holding a 20 GB agent model.
    [int]$FimContext = 4096
)

$ErrorActionPreference = 'Stop'

$ollama = "$env:LOCALAPPDATA\Programs\Ollama\ollama.exe"
if (-not (Test-Path $ollama)) {
    $c = Get-Command ollama -ErrorAction Ignore
    if ($c) { $ollama = $c.Source } else { throw "ollama.exe not found. Run install.ps1 first." }
}

# ---- context defaults, scaled to the card ------------------------------------
# A 24 GB card holds a 17 GB MoE plus a 32k KV cache with room to spare; an 8 GB
# card does not. Reading the profile keeps one script from being tuned for one box.
$profilePath = Join-Path (Split-Path $PSScriptRoot -Parent) 'hardware-profile.json'
$hw     = $null
$vramGB = 0.0
if (Test-Path $profilePath) {
    $hw     = Get-Content $profilePath -Raw | ConvertFrom-Json
    $vramGB = [double]$hw.usableVramGB
} else {
    Write-Host '  hardware-profile.json missing - assuming a small card' -ForegroundColor Yellow
}

if ($vramGB -ge 20) {
    $dDense = 32768; $dMoe = 32768; $dVramFit = 32768
} elseif ($vramGB -ge 10) {
    # 12-16 GB cards hold a 9B model + 32k KV cache comfortably, while a dense
    # 27B is tight/offloaded and stays conservative at 16384.
    $dDense = 16384; $dMoe = 32768; $dVramFit = 32768
} else {
    $dDense = 16384; $dMoe = 32768; $dVramFit = 16384
}
if ($DenseContext   -le 0) { $DenseContext   = $dDense }
if ($MoeContext     -le 0) { $MoeContext     = $dMoe }
if ($VramFitContext -le 0) { $VramFitContext = $dVramFit }
Write-Host ("  contexts: dense={0} moe={1} vram-fit={2}  (usable VRAM {3} GB)" -f `
            $DenseContext, $MoeContext, $VramFitContext, $vramGB) -ForegroundColor DarkGray

$listOut = & $ollama list
if ($LASTEXITCODE -ne 0) {
    throw "ollama list failed (exit $LASTEXITCODE). Is the Ollama server running? Start it with: & '$ollama' serve"
}
$installed = @($listOut -split "`n" | ForEach-Object { ($_ -split '\s+')[0] } | Where-Object { $_ -and $_ -ne 'NAME' })

# `ollama list` always prints an explicit tag, so a base referenced without one
# ('qwen3-coder-next') has to be matched against 'qwen3-coder-next:latest'.
function Resolve-InstalledBase([string[]]$candidates, [string]$prefixPattern = '') {
    foreach ($base in $candidates) {
        if (-not $base) { continue }
        if ($installed -contains $base) { return $base }
        if ($base -notmatch ':') {
            if ($installed -contains "${base}:latest") { return "${base}:latest" }
        } else {
            $stripped = $base -replace ':latest$', ''
            if ($installed -contains $stripped) { return $stripped }
        }
    }
    if ($prefixPattern) {
        $any = $installed | Where-Object { $_ -match $prefixPattern } | Select-Object -First 1
        if ($any) { return $any }
    }
    return $null
}

# Qwen's published sampling recommendations for the Qwen3 family. Greedy decoding
# on these models causes repetition loops, so temperature stays > 0.
$commonParams = @'
PARAMETER temperature 0.7
PARAMETER top_p 0.8
PARAMETER top_k 20
PARAMETER repeat_penalty 1.05
'@

# Prefer whatever quant detect-hardware.ps1 recommended for this box, then fall
# back across all quants that the tier table can pull so every tier gets aliases.
$recAgent = if ($hw -and $hw.recommended) { $hw.recommended.agent } else { $null }
$recUncen = if ($hw -and $hw.recommended) { $hw.recommended.uncensored } else { $null }

$u9Prefix  = 'hf.co/mradermacher/Qwen3.8-9B-heretic-uncensored-GGUF'
$u27Prefix = 'hf.co/JonathanColetti/Qwen3.8-27B-Uncensored-GGUF'

$u9Candidates = @()
if ($recUncen -and $recUncen -like "$u9Prefix*") { $u9Candidates += $recUncen }
$u9Candidates += @(
    "${u9Prefix}:Q8_0", "${u9Prefix}:Q6_K", "${u9Prefix}:Q5_K_M",
    "${u9Prefix}:Q4_K_M", "${u9Prefix}:Q4_K_S", "${u9Prefix}:IQ4_XS",
    "${u9Prefix}:Q3_K_M", "${u9Prefix}:Q2_K"
)

$u27Candidates = @()
if ($recUncen -and $recUncen -like "$u27Prefix*") { $u27Candidates += $recUncen }
$u27Candidates += @(
    "${u27Prefix}:noMTP-Q8_0", "${u27Prefix}:noMTP-Q6_K", "${u27Prefix}:noMTP-Q5_K_M",
    "${u27Prefix}:noMTP-Q4_K_M", "${u27Prefix}:noMTP-IQ4_XS",
    "${u27Prefix}:noMTP-IQ3_M", "${u27Prefix}:noMTP-IQ2_M"
)

$nextCandidates = @()
if ($recAgent -and $recAgent -like 'qwen3-coder-next*') { $nextCandidates += $recAgent }
$nextCandidates += @('qwen3-coder-next:q8_0', 'qwen3-coder-next:latest')

$coderBase = Resolve-InstalledBase @('qwen3-coder:30b')
$coderCtx  = $MoeContext
$coderDesc = 'MoE agentic coder, 3B active params'
if (-not $coderBase) {
    # cpu-only tier pulls qwen3.5:4b as its agent model.
    $coderBase = Resolve-InstalledBase @('qwen3.5:4b')
    $coderCtx  = $VramFitContext
    $coderDesc = 'Small dense coder for CPU-only machines'
}

$aliases = @(
    @{
        alias      = 'qwen-coder'
        base       = $coderBase
        fallback   = 'qwen3-coder:30b'
        ctx        = $coderCtx
        chatParams = $true
        desc       = $coderDesc
    }
    @{
        alias      = 'qwen38-9b'
        base       = (Resolve-InstalledBase $u9Candidates ("^" + [regex]::Escape($u9Prefix) + ":"))
        fallback   = "${u9Prefix}:Q4_K_M"
        ctx        = $VramFitContext
        chatParams = $true
        desc       = 'Qwen3.8 9B uncensored, sized to stay entirely in VRAM'
    }
    @{
        alias      = 'qwen38-27b'
        base       = (Resolve-InstalledBase $u27Candidates ("^" + [regex]::Escape($u27Prefix) + ":"))
        fallback   = "${u27Prefix}:noMTP-Q4_K_M"
        ctx        = $DenseContext
        chatParams = $true
        desc       = 'Qwen3.8 27B uncensored, dense - slow if it spills out of VRAM'
    }
    @{
        # 80B total / 3B active. Too big for any consumer card, but only ~1.5 GB of
        # weights move per token, so the RAM-resident half is not the disaster it
        # would be for a dense model of this size. Needs >= 64 GB system RAM.
        alias      = 'qwen-coder-next'
        base       = (Resolve-InstalledBase $nextCandidates '^qwen3-coder-next(:|$)')
        fallback   = 'qwen3-coder-next:latest'
        ctx        = $MoeContext
        chatParams = $true
        desc       = 'Qwen3-Coder-Next 80B-A3B MoE - strongest local agent, hybrid VRAM/RAM'
    }
)

# Autocomplete alias. Without this the FIM model inherits OLLAMA_CONTEXT_LENGTH -
# 32768 on a big card - and sits in VRAM three-quarters empty next to the agent.
# chatParams=$false: this is a Qwen2.5 base FIM model, not a Qwen3 chat model,
# so do not bake in chat temperature or repeat_penalty (which hurts code FIM).
$fimBase = Resolve-InstalledBase @('qwen2.5-coder:3b-base', 'qwen2.5-coder:1.5b-base')
if ($fimBase) {
    $aliases += @{
        alias      = 'qwen-fim'
        base       = $fimBase
        fallback   = 'qwen2.5-coder:3b-base'
        ctx        = $FimContext
        chatParams = $false
        desc       = 'Fill-in-the-middle autocomplete, context capped to what the client actually sends'
    }
}

$tmpDir = Join-Path $env:TEMP 'qwen-modelfiles'
New-Item -ItemType Directory -Force -Path $tmpDir | Out-Null

foreach ($a in $aliases) {
    if (-not $a.base) {
        Write-Host ("  skip  {0,-15} - base not installed ({1})" -f $a.alias, $a.fallback) -ForegroundColor DarkGray
        continue
    }

    $extraParams = if ($a.chatParams) { "`n$commonParams" } else { '' }
    $content = @"
# $($a.desc)
# Generated by create-modelfiles.ps1 - edit the script, not this file.
FROM $($a.base)

PARAMETER num_ctx $($a.ctx)$extraParams
"@

    $mf = Join-Path $tmpDir "$($a.alias).Modelfile"
    Set-Content -Path $mf -Value $content -Encoding UTF8

    Write-Host ("  build {0,-15} <- {1}" -f $a.alias, $a.base) -ForegroundColor Cyan
    # Relax ErrorActionPreference around 2>&1: ollama create writes progress to
    # stderr, which PS 5.1 promotes to a terminating NativeCommandError under Stop.
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $createOut = & $ollama create $a.alias -f $mf 2>&1
        $createCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prevEap
    }
    $createOut | Where-Object { "$_" -match 'error|success' } | ForEach-Object { "        $_" }
    if ($createCode -ne 0) { Write-Warning "failed to create $($a.alias)" }
}

Write-Host ""
Write-Host "  Aliases now available:" -ForegroundColor Green
(& $ollama list) -split "`n" | Where-Object { $_ -match '^(qwen-coder|qwen38-|qwen-fim|NAME)' } | ForEach-Object { "    $_" }
