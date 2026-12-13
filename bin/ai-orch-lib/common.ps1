# common - shared helpers, dot-sourced by ai-orch and every subcommand script.
# ASCII only on purpose: PS 5.1 reads BOM-less .ps1 as ANSI, so Russian
# prompt text lives in ~/.claude-glm/prompts/*.txt (read as UTF-8).
# Runs on Windows PowerShell 5.1 and on pwsh 7 (macOS/Linux included);
# $HOME works everywhere, path joins use forward slashes.

# orchestrator version (bump on every released change; ai-orch update compares
# this against the same line on GitHub)
$script:OrchVersion = '1.8.13'
$script:OrchRepoRaw = 'https://raw.githubusercontent.com/S1mkin/ai-orchestrator/main/bin/ai-orch-lib/common.ps1'

# pre-1.5 standalone commands: install.ps1 deletes them from ~/.claude/bin,
# ai-orch check flags any that are left
$script:OrchLegacyScripts = @('hapy-lib.ps1', 'hapy-ask.ps1', 'hapy-review.ps1', 'glm-task.ps1',
    'claude-mode.ps1', 'orch-check.ps1', 'orch-status.ps1', 'orch-token.ps1', 'orch-set-token.ps1',
    'orch-set-gateway.ps1', 'orch-update.ps1')

function Get-AIRemoteVersion {
    # latest OrchVersion from the public repo; '' when unreachable/unparsed
    try {
        $req = [Net.HttpWebRequest]::Create($script:OrchRepoRaw)
        $req.Method = 'GET'
        $req.Timeout = 15000
        $req.ReadWriteTimeout = 15000
        $resp = $req.GetResponse()
        $reader = New-Object IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8)
        $text = $reader.ReadToEnd()
        $reader.Close(); $resp.Close()
        if ($text -match '\$script:OrchVersion\s*=\s*''([0-9.]+)''') { return $Matches[1] }
        return ''
    } catch { return '' }
}

function Get-HapyConfig {
    $f = Join-Path $HOME '.claude/settings.hapy.json'
    if (-not (Test-Path $f)) { $f = Join-Path $HOME '.claude/settings.json' }
    if (-not (Test-Path $f)) { Write-Error "settings with gateway env not found: $f" }
    $j = Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json
    if (-not $j.env.ANTHROPIC_BASE_URL -or -not $j.env.ANTHROPIC_AUTH_TOKEN) {
        Write-Error "no ANTHROPIC_BASE_URL/ANTHROPIC_AUTH_TOKEN in $f"
    }
    if ($j.env.ANTHROPIC_AUTH_TOKEN -match '^__' -or $j.env.ANTHROPIC_BASE_URL -match '^__') {
        Write-Error "$f still has __HAPY_TOKEN__/__HAPY_BASE_URL__ placeholders - run install.ps1 -Token <key> -BaseUrl <url>, or edit by hand"
    }
    return @{ Base = $j.env.ANTHROPIC_BASE_URL; Token = $j.env.ANTHROPIC_AUTH_TOKEN }
}

$script:HapySecretRegex = @(
    'sk-ant-[A-Za-z0-9_-]{10,}',
    'sk-[A-Za-z0-9]{20,}',
    'AKIA[0-9A-Z]{16}',
    'AIza[0-9A-Za-z_-]{30,}',
    '-----BEGIN [A-Z ]*PRIVATE KEY-----',
    'eyJ[A-Za-z0-9_-]{30,}\.',
    'hapy_[A-Za-z0-9_]{20,}',
    'gho_[A-Za-z0-9]{30,}',
    'ghp_[A-Za-z0-9]{30,}',
    'xox[bpars]-[A-Za-z0-9-]{10,}',
    'glpat-[A-Za-z0-9_-]{15,}',
    'sk_live_[A-Za-z0-9]{20,}',
    '(?i)(password|passwd|secret|api[_-]?key|access[_-]?token)["'']?\s*[:=]\s*["''][^"''\s]{8,}',
    '(?i)\b(password|passwd|secret|api[_-]?key|access[_-]?token)\s*[:=]\s*[A-Za-z0-9_./+=-]{10,}'
) -join '|'

function Find-HapySecrets([string]$Text) {
    # returns up to 5 matched fragments, empty array when clean
    $m = [regex]::Matches($Text, $script:HapySecretRegex)
    return @($m | Select-Object -First 5 | ForEach-Object { $_.Value })
}

function Assert-AIModelName([string]$Model) {
    # the model string lands in a claude command line and inside a cmd /c
    # line - keep it to a plain identifier, no flags, no metacharacters
    if ($Model -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') {
        Write-Error "suspicious model name rejected: $Model"
    }
}

function Get-AIMask([string]$Secret) {
    # first 4 chars + stars: enough to recognize the hit, useless as a secret
    if ($Secret.Length -le 6) { return '*' * $Secret.Length }
    return $Secret.Substring(0, 4) + ('*' * [Math]::Min(24, $Secret.Length - 4))
}

function Show-AIMaskedHits([string[]]$Hits) {
    # print masked fragments - the raw values are secrets and must not
    # land in the transcript/console
    $n = 0
    foreach ($h in $Hits) {
        $n++
        Write-Host ("  hit {0}: {1} (length {2})" -f $n, (Get-AIMask $h), $h.Length)
    }
}

function Stop-AIProcessTree([Diagnostics.Process]$Proc) {
    # Kill() alone stops only the top process: on Windows the native worker
    # runs as cmd.exe -> claude.exe, and claude spawns tool shells of its own,
    # so the real worker would keep running (and spending quota) after a
    # timeout. taskkill /T takes the whole tree; cmd's own redirection keeps
    # its output away from PowerShell's native-stderr handling.
    try {
        if ($env:OS -eq 'Windows_NT') { & $env:ComSpec /c "taskkill /T /F /PID $($Proc.Id) >nul 2>&1" }
        else { $Proc.Kill($true) }   # pwsh 7: entire process tree
    } catch { }
    try { if (-not $Proc.HasExited) { $Proc.Kill() } } catch { }
}

function Get-AIRepoRoot {
    # top of the git work tree containing the current directory ('' outside
    # one), so commands work from any subfolder, not just the repo root
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'   # PS 5.1 turns native stderr into errors
    try { $top = & git rev-parse --show-toplevel 2>$null } finally { $ErrorActionPreference = $prev }
    if ($LASTEXITCODE -ne 0 -or -not $top) { return '' }
    return [IO.Path]::GetFullPath(([string]$top).Trim())
}

function Get-AIRunId {
    # unique per call: timestamp for humans + PID + random suffix, so parallel
    # calls (agents fire several at once) never share temp files or snapshots
    return '{0}-{1}-{2}' -f (Get-Date -Format 'yyyyMMdd-HHmmss'), $PID, ([guid]::NewGuid().ToString('N').Substring(0, 6))
}

# ------------------------------------------------- project mode overrides
# 'ai-orch mode hapy -Project' writes the gateway env (token included) into
# <git-root>/.claude/settings.local.json. Those files live outside ~/.claude,
# so their paths are registered here and set-token / set-gateway rotate the
# values in every registered file - a stale token in an override would 401.
$script:AIProjectOverridesFile = Join-Path $HOME '.claude/orch-project-overrides.txt'

function Get-AIProjectOverrides {
    # registered override paths that still exist; dead lines are pruned
    if (-not (Test-Path $script:AIProjectOverridesFile)) { return @() }
    $lines = @((Get-Content $script:AIProjectOverridesFile -Encoding UTF8) |
        ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $alive = @($lines | Where-Object { Test-Path $_ } | Select-Object -Unique)
    if ($alive.Count -ne $lines.Count) {
        [IO.File]::WriteAllText($script:AIProjectOverridesFile, ($alive -join "`n") + "`n",
            (New-Object Text.UTF8Encoding $false))
    }
    return $alive
}

function Add-AIProjectOverride([string]$Path) {
    $cur = Get-AIProjectOverrides
    if ($cur -notcontains $Path) {
        [IO.File]::WriteAllText($script:AIProjectOverridesFile, (($cur + $Path) -join "`n") + "`n",
            (New-Object Text.UTF8Encoding $false))
    }
}

function Remove-AIProjectOverride([string]$Path) {
    $rest = @(Get-AIProjectOverrides | Where-Object { $_ -ne $Path })
    $text = if ($rest.Count) { ($rest -join "`n") + "`n" } else { '' }
    [IO.File]::WriteAllText($script:AIProjectOverridesFile, $text, (New-Object Text.UTF8Encoding $false))
}

# ---------------------------------------------------------------- usage log
# Every worker call appends one TSV line to ~/.claude/orch-usage.tsv
# (see ai-orch status for the summary). Only sizes and counters are logged -
# never prompt, material or answer content.
$script:AIUsageLogPath = Join-Path $HOME '.claude/orch-usage.tsv'

function Write-AIUsageLog {
    param([string]$Role, [string]$Model, [string]$Backend, [long]$MaterialChars,
          [string]$TokensIn = '', [string]$TokensOut = '', [string]$Note = '')
    # best-effort: a logging problem must never fail the worker call itself
    try {
        $dir = Split-Path $script:AIUsageLogPath -Parent
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force $dir | Out-Null }
        $header = ''
        if (-not (Test-Path $script:AIUsageLogPath)) {
            $header = "date`trole`tmodel`tbackend`tmaterial_chars`ttokens_in`ttokens_out`tnote`n"
        }
        $line = (@((Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Role, $Model, $Backend,
                   $MaterialChars, $TokensIn, $TokensOut,
                   (($Note -replace "[`r`n`t]", ' '))) -join "`t")
        [IO.File]::AppendAllText($script:AIUsageLogPath, $header + $line + "`n",
            (New-Object Text.UTF8Encoding $false))
    } catch { }
}

# models the gateway is asked to serve one after another when it refuses the
# one it was given: every model on the gateway has a daily token ceiling and
# it runs out during a heavy day (429 model_token_limit_exhausted). The
# ceiling resets at midnight UTC, so the chain - not a manual edit - keeps
# the pipeline alive. Override with AI_ORCH_MODEL_FALLBACKS (comma separated).
$script:OrchModelFallbacks = @('glm-5.2', 'glm-5.4', 'glm-4.6', 'grok-4.7', 'MiniMax-M3.1-Flash')

function Get-AIModelChain([string]$Primary) {
    # the primary model first, the fallbacks after it, no repeats
    $chain = @($Primary)
    $extra = @($script:OrchModelFallbacks)
    if ($env:AI_ORCH_MODEL_FALLBACKS) {
        $extra = @($env:AI_ORCH_MODEL_FALLBACKS -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    }
    foreach ($m in $extra) {
        Assert-AIModelName $m
        if ($chain -notcontains $m) { $chain += $m }
    }
    return $chain
}

function Test-AIModelCeiling([string]$Text) {
    # the gateway's wording for a spent daily ceiling of one model
    if (-not $Text) { return $false }
    return [bool]($Text -match '(?i)token_limit_exhausted|token limit|model_token_limit|daily window')
}

function Test-AIRefusedModel([string]$Text) {
    # the same, plus the short forms the CLI prints when it does not repeat
    # the gateway's wording
    if (Test-AIModelCeiling $Text) { return $true }
    if (-not $Text) { return $false }
    return [bool](($Text -match '(?i)\b429\b') -and ($Text -match '(?i)error|limit|refus|exhaust'))
}

function Get-AIRemainingSec([datetime]$Deadline) {
    # seconds left until the deadline, 0 when it has passed - the whole
    # chain shares one deadline, so the timeout of the command stays the
    # timeout of the command
    $left = [int][Math]::Floor(($Deadline - (Get-Date)).TotalSeconds)
    if ($left -lt 0) { $left = 0 }
    return $left
}

function Invoke-AIModelChain {
    # walks the chain: $Call gets a model name and the seconds left and
    # returns @{ Ok = $true; Result = ... } or
    # @{ Ok = $false; Status = ...; Message = ...; Detail = ... }.
    # A call refused because the daily ceiling of that model is spent moves
    # to the next model - any other refusal ends the chain (a global rate
    # limit would refuse every model in it)
    param(
        [string[]]$Chain,
        [scriptblock]$Call,
        [datetime]$Deadline
    )
    for ($i = 0; $i -lt $Chain.Count; $i++) {
        $left = Get-AIRemainingSec $Deadline
        if ($left -le 0) { return @{ Ok = $false; Kind = 'timeout'; Model = $Chain[$i] } }
        $r = & $Call $Chain[$i] $left
        if ($r.Ok) { return @{ Ok = $true; Model = $Chain[$i]; Result = $r.Result } }
        $body = [string]$r.Detail
        # an empty body leaves nothing to go by - the next model gets a try
        $ceiling = (Test-AIModelCeiling $body) -or (-not $body)
        if ($r.Status -eq 429 -and $ceiling -and ($i + 1) -lt $Chain.Count) {
            Write-Host ("  gateway: {0} is rate-limited (429) - trying {1}" -f $Chain[$i], $Chain[$i + 1]) -ForegroundColor Yellow
            continue
        }
        return @{ Ok = $false; Kind = 'gateway'; Model = $Chain[$i]; Error = $r }
    }
    return @{ Ok = $false; Kind = 'gateway'; Model = $Chain[0]; Error = $null }
}

function Get-HapyResponse {
    # one POST /v1/messages. Returns the response on success, or a hashtable
    # with the status and the body the gateway refused the call with
    param(
        [string]$Base,
        [string]$Token,
        [byte[]]$Body,
        [int]$TimeoutSec
    )
    $req = [Net.HttpWebRequest]::Create("$Base/v1/messages")
    $req.Method = 'POST'
    $req.ContentType = 'application/json'
    $req.Headers.Add('Authorization', "Bearer $Token")
    $req.Headers.Add('anthropic-version', '2023-06-01')
    $req.UserAgent = 'hapy-cli/1.0'
    $req.Timeout = 120000
    $req.ReadWriteTimeout = $TimeoutSec * 1000
    $req.AllowReadStreamBuffering = $false
    $req.ContentLength = $Body.Length
    $rs = $req.GetRequestStream()
    $rs.Write($Body, 0, $Body.Length)
    $rs.Close()
    try { return $req.GetResponse() }
    catch {
        # a failed GetResponse arrives as MethodInvocationException with the
        # WebException (and the response with it) inside - the status code
        # and the body the gateway refused with live down there
        $status = 0
        $detail = ''
        $ex = $_.Exception
        $resp = $null
        while ($ex -and -not $resp) {
            if ($ex.Response) { $resp = $ex.Response }
            $ex = $ex.InnerException
        }
        if ($resp) {
            try { $status = [int]$resp.StatusCode } catch {}
            try {
                $sr = New-Object IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8)
                $detail = $sr.ReadToEnd()
            } catch {}
        }
        return @{ Status = $status; Message = $_.Exception.Message; Detail = $detail }
    }
}

function Send-HapyMessage {
    param(
        [string]$Model,
        [string]$Prompt,
        [string]$Material,
        [int]$MaxTokens = 2000,
        [int]$TimeoutSec = 300
    )
    # Always streams (SSE): long generations outlive the gateway's proxy
    # timeout on non-streaming requests (504), and the UTF8 StreamReader
    # fixes PS 5.1 charset guessing on the response.
    Assert-AIModelName $Model
    $cfg = Get-HapyConfig
    $payload = @{
        model       = $Model
        max_tokens  = $MaxTokens
        stream      = $true
        messages    = @(@{ role = 'user'; content = ($Prompt + "`n`n---`n" + $Material) })
    }
    # the model that served the call is not always the one that was asked for:
    # the gateway answers 429 when the daily ceiling of a model is spent, and
    # the next model of the chain takes the call
    $chain = Get-AIModelChain $Model
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    $call = {
        param([string]$Try, [int]$Left)
        $payload.model = $Try
        $body = [Text.Encoding]::UTF8.GetBytes(($payload | ConvertTo-Json -Depth 5))
        $r = Get-HapyResponse -Base $cfg.Base -Token $cfg.Token -Body $body -TimeoutSec $Left
        if ($r -is [Net.HttpWebResponse]) { return @{ Ok = $true; Result = $r } }
        return @{ Ok = $false; Status = $r.Status; Message = $r.Message; Detail = $r.Detail }
    }
    $walk = Invoke-AIModelChain -Chain $chain -Call $call -Deadline $deadline
    if (-not $walk.Ok) {
        # a terminating error: an empty answer must not look like a result
        if ($walk.Kind -eq 'timeout') { throw "timeout after ${TimeoutSec}s - the gateway did not answer in time" }
        throw ("gateway error: {0}`n{1}" -f $walk.Error.Message, $walk.Error.Detail)
    }
    $used = $walk.Model
    $resp = $walk.Result

    $reader = New-Object IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8)
    $sb = New-Object Text.StringBuilder
    $inTok = 0; $outTok = 0; $stop = ''; $served = ''; $thinkChars = 0
    # reasoning models think silently for minutes (grok-4.7 on a 100 KB diff:
    # ~14 min) - a heartbeat on stderr shows the call is alive, so a caller
    # that gave up waiting and reads the partial output does not take it for
    # an empty answer
    $sw = [Diagnostics.Stopwatch]::StartNew(); $beatAt = 60
    while (-not $reader.EndOfStream) {
        $line = $reader.ReadLine()
        if ($sw.Elapsed.TotalSeconds -ge $beatAt) {
            $phase = if ($sb.Length) { "writing the answer ($($sb.Length) chars)" } else { "thinking ($thinkChars chars of reasoning so far)" }
            [Console]::Error.WriteLine("  ... $used on the gateway: $([int]$sw.Elapsed.TotalSeconds)s, $phase")
            $beatAt += 60
        }
        if (-not $line.StartsWith('data:')) { continue }
        $data = $line.Substring(5).Trim()
        if ($data -eq '[DONE]') { break }
        try { $evt = $data | ConvertFrom-Json } catch { continue }
        switch ($evt.type) {
            'message_start'      {
                # message.model is what the gateway says served the request -
                # kept to catch a silent remap of the requested model
                if ($evt.message.model) { $served = [string]$evt.message.model }
                if ($evt.message.usage) { $inTok = $evt.message.usage.input_tokens }
            }
            'content_block_delta' {
                if ($evt.delta.text) { [void]$sb.Append($evt.delta.text) }
                elseif ($evt.delta.thinking) { $thinkChars += $evt.delta.thinking.Length }
            }
            'message_delta'      {
                if ($evt.delta.stop_reason) { $stop = $evt.delta.stop_reason }
                if ($evt.usage) {
                    $outTok = $evt.usage.output_tokens
                    # some gateways report input only here, message_start says 0
                    if ($evt.usage.input_tokens -gt 0) { $inTok = $evt.usage.input_tokens }
                }
            }
        }
    }
    $reader.Close(); $resp.Close()

    if (-not $sb.ToString().Trim()) {
        # GLM honours max_tokens and may spend all of it on reasoning: the
        # stream ends cleanly with no text at all - never pass that on as an
        # answer
        $why = if ($stop -eq 'max_tokens') {
            "the whole -MaxTokens $MaxTokens budget went to reasoning ($thinkChars chars) - re-run with a larger -MaxTokens"
        } else { "stop: $(if ($stop) { $stop } else { '?' }), reasoning $thinkChars chars - re-run, or use -Backend claude" }
        Write-Error "EMPTY answer from the gateway ($used, $([int]$sw.Elapsed.TotalSeconds)s): $why"
    }
    if ($stop -eq 'max_tokens') {
        # a cut answer looks complete to the reader - say it loudly
        Write-Warning "answer TRUNCATED at -MaxTokens $MaxTokens - re-run with a larger -MaxTokens"
    }
    if ($served -and $served -ne $used) {
        Write-Warning "gateway served '$served', not the requested '$used' - it remaps models on its side"
    }
    $gwHost = $cfg.Base
    try { $gwHost = ([Uri]$cfg.Base).Host } catch {}
    $modelNote = if ($served -and $served -ne $used) { "$used (served: $served)" } else { $used }
    $usage = '(gateway {0}: {1}; tokens as reported by the gateway, may be inaccurate: {2} in / {3} out, stop: {4})' -f `
        $gwHost, $modelNote, $inTok, $outTok, ($(if ($stop) { $stop } else { '?' }))
    # the model the gateway says it served - it may be a remap of the one that
    # was asked for, and the log has to name the one that answered
    $logModel = if ($served) { $served } else { $used }
    return @{ Text = $sb.ToString(); Usage = $usage; Model = $logModel }
}

function Get-HapyPrompt([string]$Name) {
    $f = Join-Path $HOME ".claude-glm/prompts/$Name.txt"
    if (-not (Test-Path $f)) { Write-Error "prompt file missing: $f" }
    return (Get-Content $f -Raw -Encoding UTF8)
}

function Read-HapyNumbered([string]$Path) {
    # file content with line numbers, so the model can cite file:line
    # -Width: Out-String wraps at the console width by default and would
    # silently break long lines the model is asked to cite by number
    $i = 0
    return ((Get-Content $Path -Encoding UTF8) | ForEach-Object { $i++; '{0,5}: {1}' -f $i, $_ } | Out-String -Width 4096)
}

# ------------------------------------------------------------- native backend
# One-shot workers on the local Claude subscription (no gateway): claude -p in
# an isolated profile (~/.claude-worker) carrying a copy of the login. The
# gateway token is never written into this profile.

function Get-AIBackend([string]$Backend = 'auto') {
    # 'auto': gateway when settings.hapy.json carries real gateway env
    # (a __placeholder__ means NOT configured), else native
    if ($Backend -ne 'auto') { return $Backend }
    $f = Join-Path $HOME '.claude/settings.hapy.json'
    if (Test-Path $f) {
        $j = Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($j.env.ANTHROPIC_BASE_URL -and $j.env.ANTHROPIC_AUTH_TOKEN -and
            $j.env.ANTHROPIC_BASE_URL -notmatch '^__' -and
            $j.env.ANTHROPIC_AUTH_TOKEN -notmatch '^__') { return 'gateway' }
    }
    return 'claude'
}

# env keys 'mode' owns: gateway routing plus the two gateway workarounds.
# mode.ps1 writes/removes them per project; Send-CCMessage strips them from
# a native worker so a gateway-mode calling session cannot leak them in.
$script:ManagedEnvPatterns = @('ANTHROPIC_*',
    'CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS', 'CLAUDE_CODE_EFFORT_LEVEL')

function Test-AIManagedEnvKey([string]$Name) {
    foreach ($pat in $script:ManagedEnvPatterns) {
        if ($Name -like $pat) { return $true }
    }
    return $false
}

function Find-CCBinary {
    # a .ps1/.cmd shim cannot be started as a process on Windows - only a real
    # executable works, so a native binary comes first and the PATH shim last
    $c = Get-Command claude.exe -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    $ext = Get-ChildItem (Join-Path $HOME '.vscode/extensions') -Directory `
        -Filter 'anthropic.claude-code-*' -ErrorAction SilentlyContinue |
        Sort-Object Name -Descending | Select-Object -First 1
    if ($ext) {
        foreach ($bin in @('claude.exe', 'claude')) {
            $candidate = Join-Path $ext.FullName "resources/native-binary/$bin"
            if (Test-Path $candidate) { return $candidate }
        }
    }
    # the npm install keeps the binary next to the shims
    if ($env:APPDATA) {
        $npm = Join-Path $env:APPDATA 'npm/node_modules/@anthropic-ai/claude-code/bin/claude.exe'
        if (Test-Path $npm) { return $npm }
    }
    $c = Get-Command claude -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    Write-Error 'claude CLI not found (PATH or VS Code extension)'
}

function Initialize-CCWorkerProfile {
    # Fresh copy of the subscription login on every call: tokens refresh in the
    # main profile, a stale copy would log the worker out.
    $prof = Join-Path $HOME '.claude-worker'
    New-Item -ItemType Directory -Force $prof | Out-Null
    $creds = Join-Path $HOME '.claude/.credentials.json'
    if (-not (Test-Path $creds)) {
        Write-Error "no subscription login: $creds missing (run claude, /login once)"
    }
    Copy-Item $creds (Join-Path $prof '.credentials.json') -Force
    $mini = Join-Path $prof '.claude.json'
    if (-not (Test-Path $mini)) {
        $mainF = Join-Path $HOME '.claude.json'
        $acct = $null
        if (Test-Path $mainF) {
            $main = Get-Content $mainF -Raw -Encoding UTF8 | ConvertFrom-Json
            $acct = $main.oauthAccount
        }
        @{ hasCompletedOnboarding = $true; oauthAccount = $acct } |
            ConvertTo-Json -Depth 5 | Out-File $mini -Encoding utf8
    }
    return $prof
}

function Send-CCMessage {
    param(
        [string]$Model,
        [string]$Prompt,
        [string]$Material,
        [int]$TimeoutSec = 300
    )
    # Native transport: claude -p with NO prompt argument - the full text
    # (prompt + material) goes in via stdin. On Windows the call rides
    # through cmd.exe file redirection: no pipe-buffer deadlock, no .NET
    # Framework encoding guessing, no quoting problems (cmd cannot carry
    # multi-line non-ASCII prompts as args). On macOS/Linux (pwsh 7)
    # claude is launched directly and both pipes are read asynchronously.
    Assert-AIModelName $Model
    $prof = Initialize-CCWorkerProfile
    $fullText = $Prompt + "`n`n---`n`n" + $Material

    if ($env:OS -eq 'Windows_NT') {
        $runId = Get-AIRunId
        $inFile  = Join-Path $env:TEMP "ccw-$runId.in"
        $outFile = Join-Path $env:TEMP "ccw-$runId.out"
        $errFile = Join-Path $env:TEMP "ccw-$runId.err"
        [IO.File]::WriteAllText($inFile, $fullText, (New-Object Text.UTF8Encoding $false))

        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $env:ComSpec
        # Outer quotes around the whole /c payload are REQUIRED: cmd strips the
        # first and last quote, which leaves a well-formed command; without them
        # it mangles the quoted exe path. Multi-line text never appears in the
        # arguments - the prompt rides in via stdin, so this quoting is safe.
        $psi.Arguments = '/c ""{0}" -p --model {1} --max-turns 2 < "{2}" > "{3}" 2> "{4}""' -f `
            (Find-CCBinary), $Model, $inFile, $outFile, $errFile
        $psi.WorkingDirectory = $env:TEMP
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        foreach ($k in @($psi.EnvironmentVariables.Keys)) {
            if (Test-AIManagedEnvKey $k) { $psi.EnvironmentVariables.Remove($k) }
        }
        $psi.EnvironmentVariables['CLAUDE_CONFIG_DIR'] = $prof

        $p = [System.Diagnostics.Process]::Start($psi)
        if (-not $p.WaitForExit($TimeoutSec * 1000)) {
            Stop-AIProcessTree $p
            throw "claude -p timeout after ${TimeoutSec}s - worker process tree killed"
        }
        $text = ''
        if (Test-Path $outFile) { $text = [IO.File]::ReadAllText($outFile, [Text.Encoding]::UTF8) }
        if ($p.ExitCode -ne 0) {
            $err = ''
            if (Test-Path $errFile) {
                $err = (([IO.File]::ReadAllText($errFile, [Text.Encoding]::UTF8) -split "`n") | Select-Object -Last 5) -join ' '
            }
            throw ("claude -p failed (exit {0}): {1} (kept for inspection: {2}, {3})" -f `
                $p.ExitCode, $err, $outFile, $errFile)
        }
        Remove-Item $inFile, $outFile, $errFile -Force -ErrorAction SilentlyContinue
        return @{ Text = $text.Trim(); Usage = "(native: $Model via claude -p, subscription quota)"; Model = $Model }
    }

    # ------------------------------------------------ macOS / Linux (pwsh 7)
    # NB: this branch was written for portability but NOT tested on a real
    # Mac - reports welcome.
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = (Find-CCBinary)
    $psi.Arguments = "-p --model $Model --max-turns 2"
    $psi.WorkingDirectory = [IO.Path]::GetTempPath()
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    foreach ($k in @($psi.EnvironmentVariables.Keys)) {
        if (Test-AIManagedEnvKey $k) { $psi.EnvironmentVariables.Remove($k) }
    }
    $psi.EnvironmentVariables['CLAUDE_CONFIG_DIR'] = $prof
    $p = [System.Diagnostics.Process]::Start($psi)
    $outTask = $p.StandardOutput.ReadToEndAsync()
    $errTask = $p.StandardError.ReadToEndAsync()
    $p.StandardInput.Write($fullText)
    $p.StandardInput.Close()
    if (-not $p.WaitForExit($TimeoutSec * 1000)) {
        Stop-AIProcessTree $p
        throw "claude -p timeout after ${TimeoutSec}s - worker process tree killed"
    }
    if ($p.ExitCode -ne 0) {
        $err = (($errTask.Result -split "`n") | Select-Object -Last 5) -join ' '
        throw ("claude -p failed (exit {0}): {1}" -f $p.ExitCode, $err)
    }
    return @{ Text = $outTask.Result.Trim(); Usage = "(native: $Model via claude -p, subscription quota)"; Model = $Model }
}
