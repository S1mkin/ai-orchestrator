# tests/model-chain.ps1 - checks the model chain and the wording of a refused
# call. No network: only the pure helpers of common.ps1 are exercised.
# ASCII only on purpose: PS 5.1 reads BOM-less .ps1 as ANSI.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File tests/model-chain.ps1
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../bin/ai-orch-lib/common.ps1')

$script:fail = 0
function Check([string]$Name, [bool]$Ok) {
    if ($Ok) { "  [ok]   $Name" }
    else { "  [FAIL] $Name"; $script:fail++ }
}

'chain'
$chain = Get-AIModelChain 'glm-5.3'
Check 'the primary model comes first' ($chain[0] -eq 'glm-5.3')
Check 'the chain has no repeats' (@($chain | Select-Object -Unique).Count -eq $chain.Count)
Check 'the fallback list is used' ($chain -contains 'glm-5.2')
Check 'the chain is not empty' ($chain.Count -ge 2)

$env:AI_ORCH_MODEL_FALLBACKS = 'grok-4.7, MiniMax-M3.1-Flash'
$chain = Get-AIModelChain 'glm-5.3'
Check 'the env override replaces the list' ($chain[1] -eq 'grok-4.7')
Check 'the env override is split and trimmed' ($chain -contains 'MiniMax-M3.1-Flash')
Check 'the default list is gone under the override' (-not ($chain -contains 'glm-5.2'))
$env:AI_ORCH_MODEL_FALLBACKS = ''
$chain = Get-AIModelChain 'glm-5.3'
Check 'an empty override keeps the default list' ($chain -contains 'glm-5.2')
Remove-Item Env:\AI_ORCH_MODEL_FALLBACKS -ErrorAction SilentlyContinue

'refused call'
Check 'the ceiling wording is recognized' (Test-AIModelExhausted '429 Too Many Requests')
Check 'the refusal code is recognized' (Test-AIModelExhausted '{"code":"model_token_limit_exhausted"}')
Check 'a plain rate limit is recognized' (Test-AIModelExhausted 'API Error: rate limit')
Check 'the CLI wording is recognized' (Test-AIModelExhausted 'API Error: 429 {"type":"error","error":{"type":"rate_limit_error"}}')
Check 'an empty text is not a refused call' (-not (Test-AIModelExhausted ''))
Check 'a normal answer is not a refused call' (-not (Test-AIModelExhausted 'all good'))

'model name'
$rejected = $false
try { Get-AIModelChain 'glm-5.3' | Out-Null; $env:AI_ORCH_MODEL_FALLBACKS = 'bad name'; Get-AIModelChain 'glm-5.3' | Out-Null }
catch { $rejected = $true }
finally { Remove-Item Env:\AI_ORCH_MODEL_FALLBACKS -ErrorAction SilentlyContinue }
Check 'a suspicious model name in the override is rejected' $rejected

if ($script:fail -eq 0) { 'ALL OK' }
else { "$($script:fail) FAILED"; exit 1 }
