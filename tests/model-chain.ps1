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
Check 'the ceiling wording is recognized' (Test-AIModelCeiling 'Your token limit for model glm-5.3 in the daily window is used up')
Check 'the refusal code is recognized' (Test-AIModelCeiling '{"code":"model_token_limit_exhausted"}')
Check 'a global rate limit is not a ceiling' (-not (Test-AIModelCeiling 'API Error: rate limit exceeded'))
Check 'the CLI wording is recognized' (Test-AIRefusedModel 'API Error: 429 {"type":"error","error":{"type":"rate_limit_error"}}')
Check 'a plain number is not a refused call' (-not (Test-AIRefusedModel 'the file has 429 lines'))
Check 'an empty text is not a refused call' (-not (Test-AIRefusedModel ''))
Check 'a normal answer is not a refused call' (-not (Test-AIRefusedModel 'all good'))

'chain walk'
$script:calls = @()
$callOk = {
    param([string]$m, [int]$left)
    $script:calls += $m
    return @{ Ok = $true; Result = "answer from $m" }
}
$callCeiling = {
    param([string]$m, [int]$left)
    $script:calls += $m
    if ($m -eq 'a') {
        return @{ Ok = $false; Status = 429; Message = 'too many requests'; Detail = 'token limit for model is used up' }
    }
    return @{ Ok = $true; Result = "answer from $m" }
}
$callCeilingAll = {
    param([string]$m, [int]$left)
    $script:calls += $m
    return @{ Ok = $false; Status = 429; Message = 'too many requests'; Detail = 'token limit for model is used up' }
}
$callGlobal = {
    param([string]$m, [int]$left)
    $script:calls += $m
    return @{ Ok = $false; Status = 429; Message = 'too many requests'; Detail = 'rate limit exceeded for the account' }
}
$callBroken = {
    param([string]$m, [int]$left)
    $script:calls += $m
    return @{ Ok = $false; Status = 500; Message = 'server error'; Detail = 'boom' }
}
$soon = (Get-Date).AddSeconds(60)

$script:calls = @()
$w = Invoke-AIModelChain -Chain @('a', 'b') -Call $callOk -Deadline $soon
Check 'the first model answers' ($w.Ok -and $w.Model -eq 'a')
Check 'the answered model is the one reported' ($w.Result -eq 'answer from a')

$script:calls = @()
$w = Invoke-AIModelChain -Chain @('a', 'b') -Call $callCeiling -Deadline $soon
Check 'a spent ceiling moves to the next model' ($w.Ok -and $w.Model -eq 'b')
Check 'both models were tried' ($script:calls.Count -eq 2)

$script:calls = @()
$w = Invoke-AIModelChain -Chain @('a', 'b') -Call $callCeilingAll -Deadline $soon
Check 'a spent chain ends with the last refusal' (-not $w.Ok -and $script:calls.Count -eq 2)

$script:calls = @()
$w = Invoke-AIModelChain -Chain @('a', 'b') -Call $callGlobal -Deadline $soon
Check 'a global rate limit ends the chain' (-not $w.Ok -and $script:calls.Count -eq 1)

$script:calls = @()
$w = Invoke-AIModelChain -Chain @('a', 'b') -Call $callBroken -Deadline $soon
Check 'a server error ends the chain' (-not $w.Ok -and $script:calls.Count -eq 1)

$script:calls = @()
$w = Invoke-AIModelChain -Chain @('a', 'b') -Call $callCeiling -Deadline (Get-Date).AddSeconds(-1)
Check 'a spent deadline stops before the first call' (-not $w.Ok -and $w.Kind -eq 'timeout' -and $script:calls.Count -eq 0)

'deadline'
Check 'the seconds left are counted' ((Get-AIRemainingSec (Get-Date).AddSeconds(30)) -ge 28)
Check 'a past deadline leaves nothing' ((Get-AIRemainingSec (Get-Date).AddSeconds(-5)) -eq 0)

'model name'
$rejected = $false
try { Get-AIModelChain 'glm-5.3' | Out-Null; $env:AI_ORCH_MODEL_FALLBACKS = 'bad name'; Get-AIModelChain 'glm-5.3' | Out-Null }
catch { $rejected = $true }
finally { Remove-Item Env:\AI_ORCH_MODEL_FALLBACKS -ErrorAction SilentlyContinue }
Check 'a suspicious model name in the override is rejected' $rejected

if ($script:fail -eq 0) { 'ALL OK' }
else { "$($script:fail) FAILED"; exit 1 }
