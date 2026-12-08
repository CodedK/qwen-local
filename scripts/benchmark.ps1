<#
.SYNOPSIS
    Measures real generation speed and GPU/CPU split for installed Qwen models.
.DESCRIPTION
    Estimates from spec sheets are unreliable - actual throughput depends on how
    many layers Ollama managed to fit on the GPU. This runs a fixed prompt through
    each model and reports:

      - prompt eval rate (how fast it ingests context)
      - generation rate  (tokens/sec of output - the number you feel)
      - processor split  (what % ended up on GPU vs spilled to CPU)

    Results land in benchmark-results.json.
#>
[CmdletBinding()]
param(
    [string[]]$Models,
    [int]$MaxTokens = 160,
    [string]$Prompt = 'Write a Python function that merges two sorted lists into one sorted list. Return only the code.'
)

$ErrorActionPreference = 'Stop'
$api = 'http://127.0.0.1:11434'

$ollama = "$env:LOCALAPPDATA\Programs\Ollama\ollama.exe"
if (-not (Test-Path $ollama)) { $ollama = (Get-Command ollama -ErrorAction Stop).Source }

if (-not $Models -or $Models.Count -eq 0) {
    $listOut = & $ollama list
    if ($LASTEXITCODE -ne 0) {
        throw "ollama list failed (exit $LASTEXITCODE). Is the Ollama server running? Start it with: & '$ollama' serve"
    }
    $Models = @($listOut -split "`n" |
              ForEach-Object { ($_ -split '\s+')[0] } |
              Where-Object { $_ -match '^(qwen-coder|qwen38-)' })
}
if (-not $Models -or $Models.Count -eq 0) { throw 'No qwen aliases found. Run create-modelfiles.ps1 first.' }

# With OLLAMA_MAX_LOADED_MODELS > 1, a previously resident model (e.g. qwen-fim
# or the prior model in this loop) can stay in VRAM and force the benchmarked
# model to split or page. Evict other resident models before each run.
function Clear-OtherLoadedModels([string]$keepModel) {
    try {
        $ps = Invoke-RestMethod -Uri "$api/api/ps" -Method Get -TimeoutSec 10
        $keepBase = $keepModel -replace ':latest$', ''
        foreach ($loaded in @($ps.models)) {
            if (-not $loaded -or -not $loaded.name) { continue }
            $loadedBase = $loaded.name -replace ':latest$', ''
            if ($loaded.name -eq $keepModel -or $loadedBase -eq $keepBase) { continue }
            $evictBody = (@{ model = $loaded.name; keep_alive = 0 } | ConvertTo-Json -Depth 3)
            Invoke-RestMethod -Uri "$api/api/generate" -Method Post -Body $evictBody -ContentType 'application/json' -TimeoutSec 30 | Out-Null
        }
    } catch { }
}

$results = @()

foreach ($m in $Models) {
    Write-Host ""
    Write-Host "  benchmarking $m ..." -ForegroundColor Cyan
    Clear-OtherLoadedModels $m

    $body = @{
        model  = $m
        prompt = $Prompt
        stream = $false
        options = @{ num_predict = $MaxTokens }
    } | ConvertTo-Json -Depth 5

    try {
        # First call also pays the model-load cost; that is intentional and reported.
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $r  = Invoke-RestMethod -Uri "$api/api/generate" -Method Post -Body $body -ContentType 'application/json' -TimeoutSec 1800
        $sw.Stop()
    } catch {
        Write-Warning "  $m failed: $($_.Exception.Message)"
        $results += [ordered]@{ model = $m; error = $_.Exception.Message }
        continue
    }

    # Ollama returns durations in nanoseconds.
    $genRate    = if ($r.eval_count       -and $r.eval_duration)        { [math]::Round($r.eval_count        / ($r.eval_duration        / 1e9), 1) } else { 0 }
    $promptRate = if ($r.prompt_eval_count -and $r.prompt_eval_duration) { [math]::Round($r.prompt_eval_count / ($r.prompt_eval_duration / 1e9), 1) } else { 0 }
    $loadSec    = if ($r.load_duration)  { [math]::Round($r.load_duration / 1e9, 1) } else { 0 }

    # `ollama ps` is the only place the GPU/CPU split is exposed.
    # Anchor to the start of the NAME column so "qwen-coder" does not match
    # "qwen-coder-next:latest" when multiple models are loaded.
    $baseName = $m -replace ':latest$', ''
    $namePattern = if ($m -match ':') { '^' + [regex]::Escape($m) + '\s' } else { '^' + [regex]::Escape($baseName) + '(:latest)?\s' }
    $psLine = (& $ollama ps) -split "`n" | Where-Object { $_ -match $namePattern } | Select-Object -First 1
    $split  = if ($psLine -match '(\d+%\s*/\s*\d+%\s*CPU/GPU|\d+%\s*(GPU|CPU))') { $matches[0] } else { 'unknown' }

    $results += [ordered]@{
        model          = $m
        generationTps  = $genRate
        promptTps      = $promptRate
        loadSeconds    = $loadSec
        tokensOut      = $r.eval_count
        processorSplit = $split
        wallSeconds    = [math]::Round($sw.Elapsed.TotalSeconds, 1)
    }

    Write-Host ("    generation : {0} tok/s" -f $genRate) -ForegroundColor Green
    Write-Host ("    prompt     : {0} tok/s" -f $promptRate)
    Write-Host ("    load       : {0} s" -f $loadSec)
    Write-Host ("    split      : {0}" -f $split)
}

$out = Join-Path (Split-Path $PSScriptRoot -Parent) 'benchmark-results.json'
# -Encoding UTF8 emits a BOM on PS 5.1, and a BOM'd .json is rejected by node and
# python parsers. Use -InputObject @(...) so PS 5.1 keeps a single-model result
# as a JSON array rather than unwrapping it into a bare object.
$enc = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($out, (ConvertTo-Json -InputObject @($results) -Depth 5), $enc)

Write-Host ""
Write-Host "  Saved to $out" -ForegroundColor DarkGray
$results | ForEach-Object { [pscustomobject]$_ } | Format-Table -AutoSize
