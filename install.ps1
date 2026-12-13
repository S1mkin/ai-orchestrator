# install.ps1 - install the ai-orchestrator toolkit on this machine
# (Windows PowerShell 5.1, or pwsh 7 on macOS/Linux).
#
#   git clone <repo url> ; cd ai-orchestrator ; .\install.ps1
#   .\install.ps1 -Token hapy_xxx -BaseUrl https://gw.example   # non-interactive
#   .\install.ps1 -NoToken                                      # no gateway / token later
#   .\install.ps1 -NoToken -BaseUrl https://gw.example          # URL now, token via ai-orch set-token
#   .\install.ps1 -HomeDir C:\temp\home                         # dry-run placement (skips PATH)
#
# Safe to re-run: files that are already configured (no __HAPY_* placeholders
# left) are never overwritten; snapshots/, patches/ and the worker login copy
# live in the profiles at runtime and are not touched.
param(
    [string]$Token = '',
    [string]$BaseUrl = '',
    [string]$HomeDir = '',
    [switch]$NoToken
)
$ErrorActionPreference = 'Stop'
$src = $PSScriptRoot
if (-not $HomeDir) { $HomeDir = $HOME }
$dryRun = ($HomeDir -ne $HOME)
$claudeDir = Join-Path $HomeDir '.claude'
$binDst = Join-Path $claudeDir 'bin'
$isWin = ($env:OS -eq 'Windows_NT')

# ---------------------------------------------------------------- prerequisites
foreach ($t in @('git', 'tar')) {
    if (-not (Get-Command $t -ErrorAction SilentlyContinue)) {
        Write-Error "prerequisite missing: $t (install Git)"
    }
}
$claude = Get-Command claude -ErrorAction SilentlyContinue
if (-not $claude) {
    $ext = Get-ChildItem (Join-Path $HOME '.vscode/extensions') -Directory `
        -Filter 'anthropic.claude-code-*' -ErrorAction SilentlyContinue |
        Sort-Object Name -Descending | Select-Object -First 1
    if (-not $ext) {
        Write-Warning 'claude CLI not found: install the Claude Code CLI or the VS Code extension. ai-orch task and the native backend need it.'
    }
}

# ---------------------------------------------------------------- files
# never clobber a destination that is already configured (no placeholder
# left) - the user may have edited it by hand
function Copy-UnlessConfigured([string]$from, [string]$to) {
    if ((Test-Path $to) -and -not ((Get-Content $to -Raw -Encoding UTF8) -match '__HAPY_')) {
        "kept existing $to (already configured)"
        return
    }
    Copy-Item $from $to -Force
    "placed $to"
}

New-Item -ItemType Directory -Force $binDst | Out-Null
Copy-Item (Join-Path $src 'bin/ai-orch.ps1') $binDst -Force
$libDst = Join-Path $binDst 'ai-orch-lib'
New-Item -ItemType Directory -Force $libDst | Out-Null
Copy-Item (Join-Path $src 'bin/ai-orch-lib/*.ps1') $libDst -Force
# pre-1.5 installs put every script straight into bin (on PATH) as its own
# command; ai-orch is the only command now, so remove the old ones
. (Join-Path $src 'bin/ai-orch-lib/common.ps1')
foreach ($old in $script:OrchLegacyScripts) {
    $p = Join-Path $binDst $old
    if (Test-Path $p) { Remove-Item $p -Force; "removed old command $p" }
}
# POSIX shim: Claude Code's Bash tool (Git Bash on Windows) cannot run .ps1,
# so without it 'ai-orch' is "command not found" there and the model quietly
# does the work itself. Written with LF whatever the clone's checkout did.
$shim = Join-Path $binDst 'ai-orch'
[IO.File]::WriteAllText($shim, (Get-Content (Join-Path $src 'bin/ai-orch') -Raw).Replace("`r`n", "`n"),
    (New-Object Text.UTF8Encoding $false))
if (-not $isWin) { & chmod +x $shim }
New-Item -ItemType Directory -Force $claudeDir | Out-Null
Copy-UnlessConfigured (Join-Path $src 'settings/settings.hapy.json') (Join-Path $claudeDir 'settings.hapy.json')
Copy-UnlessConfigured (Join-Path $src 'settings/settings.claude.json') (Join-Path $claudeDir 'settings.claude.json')
# the sonnet/opus alias remaps must reach an ALREADY configured hapy variant
# too (Copy-UnlessConfigured keeps it as-is): without them, subagents that
# ask for sonnet/opus send Claude model names to the gateway and fail. Keys
# are added only when missing - a hand-picked mapping is never overwritten.
# The model picker follows the opposite rule - it is the repo's, not the
# user's: the gateway has no machine-readable model list, so a new model
# reaches the picker only through the template. Every file that runs through
# this gateway takes the whole modelPicker from it (a list edited by hand
# does not survive an update): the hapy variant, and the live settings.json
# while it points at the same gateway. Env with the token is not touched.
$tplPicker = (Get-Content (Join-Path $src 'settings/settings.hapy.json') -Raw -Encoding UTF8 | ConvertFrom-Json).modelPicker
# returns $true when the object was changed. Guards: an EMPTY file parses to
# nothing (no object to sync into), a template without modelPicker has
# nothing to deliver - null is never written. Invalid JSON is another case:
# ConvertFrom-Json has already stopped the installer, the file stays as is.
function Set-ModelPickerFromTemplate($j) {
    if (-not $j -or -not $tplPicker) { return $false }
    if (($j.modelPicker | ConvertTo-Json -Depth 10) -ceq ($tplPicker | ConvertTo-Json -Depth 10)) { return $false }
    $j | Add-Member -NotePropertyName modelPicker -NotePropertyValue $tplPicker -Force
    return $true
}
$hapyVariant = Join-Path $claudeDir 'settings.hapy.json'
$aliasAdded = $false
$aliasMoved = $false
$mainModelMoved = $false
$envKeysAdded = @()
$pickerReplaced = $false
$gwUrl = ''
# the alias values this template ships. A variant that still carries one of
# the old ones was never hand-picked - it is ours - so it moves to the
# current value; a value of the user's own is left alone.
$migrate = @{
    'ANTHROPIC_DEFAULT_HAIKU_MODEL'  = @{ 'glm-5.3' = 'glm-4.5-air' }
    # every old value maps straight to the current one: the migration makes
    # one step per run, so a chain (glm-5.3 -> glm-5.2 -> ...) would stop
    # halfway on a model this template no longer ships
    'ANTHROPIC_DEFAULT_SONNET_MODEL' = @{ 'glm-5.2' = 'glm-5.3'; 'MiniMax-M3' = 'glm-5.3' }
}
# CLAUDE_CODE_* keys of the template keep non-Anthropic models (gpt-*) usable
# behind the gateway - without them it answers 400. Copy-UnlessConfigured
# keeps an existing variant as it is, so they are added where missing: in the
# variant and in the live file on the same gateway. A value already there is
# the user's and stays.
$tplEnvKeys = [ordered]@{}
$tplEnv = (Get-Content (Join-Path $src 'settings/settings.hapy.json') -Raw -Encoding UTF8 | ConvertFrom-Json).env
if ($tplEnv) {
    foreach ($p in $tplEnv.PSObject.Properties) {
        if ($p.Name -like 'CLAUDE_CODE_*') { $tplEnvKeys[$p.Name] = [string]$p.Value }
    }
}
function Add-AIGatewayEnvKeys($j) {
    # returns the names of the keys it added
    $added = @()
    if (-not $j -or -not $j.env) { return $added }
    foreach ($k in $tplEnvKeys.Keys) {
        if (-not $j.env.PSObject.Properties[$k]) {
            $j.env | Add-Member -NotePropertyName $k -NotePropertyValue $tplEnvKeys[$k]
            $added += $k
        }
    }
    return $added
}
$aliases = @{
    ANTHROPIC_DEFAULT_HAIKU_MODEL  = 'glm-4.5-air'
    ANTHROPIC_DEFAULT_SONNET_MODEL = 'glm-5.3'
    ANTHROPIC_DEFAULT_OPUS_MODEL   = 'grok-4.7'
}
# The main model is the top-level 'model' key, not the ANTHROPIC_MODEL env
# key: the env pin re-applied on every session start and silences a
# mid-session /model switch (anthropics/claude-code#66100) - a chat whose
# model hit its daily ceiling stayed on it until a new session. The key is
# what the picker itself writes ('Enter' saves the choice as the default,
# 's' keeps it for the session), and /model beats it within a session, so
# the switch applies to the next request at once. One-time migration: the
# env value moves to the key - a value this template shipped before
# (MiniMax-M3) moves to the current one, anything else moves as is. A
# 'model' key already present is a picker-saved choice and stays. The value
# is not validated on purpose: whatever the env pin selected was already
# the main model - the move changes the pin, not the choice.
$oldMainModels = @{ 'MiniMax-M3' = 'glm-5.3' }
function Move-AIMainModel($j) {
    # returns $true when something changed
    if (-not $j) { return $false }
    $changed = $false
    $cur = ''
    if ($j.env -and $j.env.PSObject.Properties['ANTHROPIC_MODEL']) {
        $cur = [string]$j.env.ANTHROPIC_MODEL
        $j.env.PSObject.Properties.Remove('ANTHROPIC_MODEL')
        if ($oldMainModels.ContainsKey($cur)) { $cur = [string]$oldMainModels[$cur] }
        $changed = $true
    }
    if (-not $j.PSObject.Properties['model']) {
        if (-not $cur) { $cur = 'glm-5.3' }
        $j | Add-Member -NotePropertyName model -NotePropertyValue $cur
        $changed = $true
    }
    return $changed
}
function Set-AIGatewayEnvMigration($j) {
    # moves the alias values this template shipped before to the current ones;
    # $true when something changed
    if (-not $j -or -not $j.env) { return $false }
    $changed = $false
    foreach ($key in $migrate.Keys) {
        $prop = $j.env.PSObject.Properties[$key]
        if (-not $prop) { continue }
        $cur = [string]$prop.Value
        if (-not $migrate[$key].ContainsKey($cur)) { continue }
        $new = [string]$migrate[$key][$cur]
        if ($new -eq $cur) { continue }
        $j.env.$key = $new
        $changed = $true
    }
    return $changed
}
if (Test-Path $hapyVariant) {
    $hj = Get-Content $hapyVariant -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($hj.env) {
        foreach ($k in $aliases.Keys) {
            if (-not $hj.env.PSObject.Properties[$k]) {
                $hj.env | Add-Member -NotePropertyName $k -NotePropertyValue $aliases[$k]
                $aliasAdded = $true
            }
        }
        $gwUrl = [string]$hj.env.ANTHROPIC_BASE_URL
    }
    if (Set-AIGatewayEnvMigration $hj) { $aliasMoved = $true }
    $mainModelMoved = Move-AIMainModel $hj
    $envKeysAdded = @(Add-AIGatewayEnvKeys $hj)
    $pickerReplaced = Set-ModelPickerFromTemplate $hj
    if ($aliasAdded -or $aliasMoved -or $mainModelMoved -or $envKeysAdded.Count -or $pickerReplaced) {
        [IO.File]::WriteAllText($hapyVariant, ($hj | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding $false))
        if ($aliasAdded) { "added model alias remaps (haiku -> glm-4.5-air, sonnet -> glm-5.3, opus -> grok-4.7) to $hapyVariant" }
        if ($aliasMoved) { "model aliases in $hapyVariant moved to the current ones (the old remaps were ours, not hand-picked)" }
        if ($mainModelMoved) { "main model of $hapyVariant moved from env ANTHROPIC_MODEL to the top-level 'model' key (the env pin silenced a mid-session /model switch)" }
        if ($envKeysAdded.Count) { "added $($envKeysAdded -join ', ') to $hapyVariant (gpt-* behind the gateway need them)" }
        if ($pickerReplaced) { "model picker in $hapyVariant replaced with the repo's ($(@($tplPicker.options).Count) models)" }
    }
}
$live = Join-Path $claudeDir 'settings.json'
if (-not (Test-Path $live)) {
    Copy-Item (Join-Path $src 'settings/settings.hapy.json') $live -Force
    "seeded ~/.claude/settings.json from the hapy variant (ai-orch mode switches it later)"
}
# same gateway? Only cosmetic differences are forgiven: the case of scheme
# and host, a default port written out explicitly, a trailing slash - a live
# file that differs from the variant just that way is still the variant in
# effect (hand-edited once). Everything else must be identical, the case of
# the path included: paths are case-sensitive, /API and /api may be two
# different gateways. No query or credentials are dropped from the compare
function Test-SameGateway([string]$a, [string]$b) {
    if (-not $a -or -not $b) { return $false }
    $ua = $null; $ub = $null
    if ([Uri]::TryCreate($a.Trim(), [UriKind]::Absolute, [ref]$ua) -and [Uri]::TryCreate($b.Trim(), [UriKind]::Absolute, [ref]$ub)) {
        return (($ua.Scheme -eq $ub.Scheme) -and ($ua.Host -eq $ub.Host) -and ($ua.Port -eq $ub.Port) -and
            ($ua.AbsolutePath.TrimEnd('/') -ceq $ub.AbsolutePath.TrimEnd('/')) -and
            ($ua.Query -ceq $ub.Query) -and ($ua.UserInfo -ceq $ub.UserInfo))
    }
    # not an absolute URL: only surrounding blanks and the trailing slash are forgiven
    return ($a.Trim().TrimEnd('/') -ceq $b.Trim().TrimEnd('/'))
}
# the live file gets the new list in place while it points at the same
# gateway as the variant: 'ai-orch update -Apply' plus a window reload is
# enough, and everything else the user keeps there (the chosen model etc.)
# stays - the file is re-serialized the way the read gate step below
# re-serializes it on every run anyway. A configured gateway only: the
# template's placeholder would match nothing. In claude mode, or on another
# gateway, the file is not touched - and when the variant has just received
# a new list, the installer says why the live one did not. An empty live
# file parses to nothing; invalid JSON stops the installer here with its own
# error, as the read gate step would a few lines later.
if ($gwUrl -and ($gwUrl -notmatch '__HAPY_') -and (Test-Path $live)) {
    $lj = Get-Content $live -Raw -Encoding UTF8 | ConvertFrom-Json
    $liveUrl = ''
    if ($lj -and $lj.env) { $liveUrl = [string]$lj.env.ANTHROPIC_BASE_URL }
    # same gateway: bring the list up to date (nothing printed when it
    # already is). Another one, or claude mode: not ours to touch
    if ($lj -and (Test-SameGateway $liveUrl $gwUrl)) {
        $liveChanged = $false
        if (Set-ModelPickerFromTemplate $lj) {
            $liveChanged = $true
            "model picker in $live replaced with the repo's ($(@($tplPicker.options).Count) models)"
        }
        if (Set-AIGatewayEnvMigration $lj) {
            $liveChanged = $true
            "model aliases in $live moved to the current ones (haiku -> glm-4.5-air, sonnet -> glm-5.3)"
        }
        if (Move-AIMainModel $lj) {
            $liveChanged = $true
            "main model of $live moved from env ANTHROPIC_MODEL to the top-level 'model' key (the env pin silenced a mid-session /model switch)"
        }
        $liveKeys = @(Add-AIGatewayEnvKeys $lj)
        if ($liveKeys.Count) {
            $liveChanged = $true
            "added $($liveKeys -join ', ') to $live"
        }
        if ($liveChanged) {
            [IO.File]::WriteAllText($live, ($lj | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding $false))
            "reload the VS Code window to see it"
        }
    }
    elseif ($pickerReplaced -and $lj) {
        if (-not $liveUrl) {
            "live settings.json is in claude mode now: the new model list arrives with the next 'ai-orch mode hapy'"
        }
        else { "live settings.json points at another gateway than the hapy variant: its model picker is left alone" }
    }
}
if ($aliasAdded -or $aliasMoved) { "run 'ai-orch mode hapy' to refresh the live settings.json, then reload the VS Code window" }
# read gate: PreToolUse hook of the MAIN session that turns the first whole
# Read of a long file into 'ai-orch ask'. Registered in both variants AND the
# live file - ai-orch mode copies a variant over the live one, so a hook kept
# only in settings.json would vanish on the next switch. Only our own entry
# (recognised by read-gate.ps1) is added or refreshed; other hooks stay.
$psHost = if ($isWin) { 'powershell -NoProfile -ExecutionPolicy Bypass' } else { 'pwsh -NoProfile' }
$gateCmd = "$psHost -File `"$((Join-Path $libDst 'read-gate.ps1').Replace('\', '/'))`""
foreach ($f in @((Join-Path $claudeDir 'settings.hapy.json'), (Join-Path $claudeDir 'settings.claude.json'), $live)) {
    if (-not (Test-Path $f)) { continue }
    $j = Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json
    if (-not $j) { $j = [pscustomobject]@{} }
    if (-not $j.PSObject.Properties['hooks']) { $j | Add-Member -NotePropertyName hooks -NotePropertyValue ([pscustomobject]@{}) }
    $pre = @()
    if ($j.hooks.PSObject.Properties['PreToolUse']) { $pre = @($j.hooks.PreToolUse) }
    $entry = $pre | Where-Object { @($_.hooks | Where-Object { $_.command -match 'read-gate\.ps1' }).Count } | Select-Object -First 1
    if ($entry) {
        $h = @($entry.hooks | Where-Object { $_.command -match 'read-gate\.ps1' })[0]
        if ($entry.matcher -eq 'Read' -and $h.command -eq $gateCmd) { continue }
        $entry.matcher = 'Read'
        $h.command = $gateCmd
    }
    else {
        $pre += [pscustomobject]@{ matcher = 'Read'; hooks = @([pscustomobject]@{ type = 'command'; command = $gateCmd; timeout = 15 }) }
    }
    $j.hooks | Add-Member -NotePropertyName PreToolUse -NotePropertyValue ([object[]]$pre) -Force
    [IO.File]::WriteAllText($f, ($j | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding $false))
    "read gate hook registered in $f"
}
$glmDst = Join-Path $HomeDir '.claude-glm'
New-Item -ItemType Directory -Force $glmDst | Out-Null
Copy-UnlessConfigured (Join-Path $src 'profiles/glm/settings.json') (Join-Path $glmDst 'settings.json')
# the worker profile keeps its configured copy, so the model it ships with
# moves on its own: a worker starts with --model anyway, and this is what
# its own calls fall back to
$glmSettings = Join-Path $glmDst 'settings.json'
if (Test-Path $glmSettings) {
    $gj = Get-Content $glmSettings -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($gj -and $gj.env -and $gj.env.PSObject.Properties['ANTHROPIC_MODEL']) {
        if ([string]$gj.env.ANTHROPIC_MODEL -eq 'glm-5.3') {
            $gj.env.ANTHROPIC_MODEL = 'glm-5.2'
            [IO.File]::WriteAllText($glmSettings, ($gj | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding $false))
            "worker profile model moved to glm-5.2 in $glmSettings"
        }
    }
}
# profile template text; the path-guard hook runs under Windows PowerShell on
# Windows and under pwsh 7 elsewhere
function Get-ProfileTemplate([string]$name) {
    $t = Get-Content (Join-Path $src "profiles/$name/settings.json") -Raw -Encoding UTF8
    if (-not $isWin) { $t = $t.Replace('"powershell -NoProfile', '"pwsh -NoProfile') }
    return $t
}
# a configured profile is kept for its env (gateway URL + token), but its
# permissions and hooks are the worker's walls and must follow the repo -
# refresh just those keys, so tightened walls reach existing installs too
$glmSettings = Join-Path $glmDst 'settings.json'
$tplJson = (Get-ProfileTemplate 'glm') | ConvertFrom-Json
$curJson = Get-Content $glmSettings -Raw -Encoding UTF8 | ConvertFrom-Json
$changed = $false
foreach ($key in @('permissions', 'hooks')) {
    if (($curJson.$key | ConvertTo-Json -Depth 10) -ne ($tplJson.$key | ConvertTo-Json -Depth 10)) {
        $curJson | Add-Member -NotePropertyName $key -NotePropertyValue $tplJson.$key -Force
        $changed = $true
    }
}
if ($changed) {
    [IO.File]::WriteAllText($glmSettings, ($curJson | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding $false))
    "refreshed worker permissions + hooks in $glmSettings (env kept)"
}
Copy-Item (Join-Path $src 'profiles/guard-paths.ps1') $glmDst -Force
Copy-Item (Join-Path $src 'profiles/glm/CLAUDE.md') $glmDst -Force
New-Item -ItemType Directory -Force (Join-Path $glmDst 'prompts') | Out-Null
Copy-Item (Join-Path $src 'profiles/glm/prompts/*.txt') (Join-Path $glmDst 'prompts') -Force
$workerDst = Join-Path $HomeDir '.claude-worker'
New-Item -ItemType Directory -Force $workerDst | Out-Null
[IO.File]::WriteAllText((Join-Path $workerDst 'settings.json'), (Get-ProfileTemplate 'worker'),
    (New-Object Text.UTF8Encoding $false))
Copy-Item (Join-Path $src 'profiles/guard-paths.ps1') $workerDst -Force
Copy-Item (Join-Path $src 'profiles/worker/CLAUDE.md') $workerDst -Force
# ---------------------------------------------------------------- delegation rules
# rules of engagement for the MAIN session: Claude Code does not know ai-orch
# exists, so without these it never delegates and everything stays on the
# expensive model. A managed block inside markers, so text the user wrote in
# ~/.claude/CLAUDE.md survives re-runs (that file is the user's, not ours).
$memF = Join-Path $claudeDir 'CLAUDE.md'
$rulesBlock = (Get-Content (Join-Path $src 'profiles/delegation-rules.md') -Raw -Encoding UTF8).TrimEnd()
$beginTag = '<!-- ai-orch:delegation-begin'
$endTag = 'ai-orch:delegation-end -->'
$memExisting = if (Test-Path $memF) { Get-Content $memF -Raw -Encoding UTF8 } else { '' }
$bi = $memExisting.IndexOf($beginTag)
if ($bi -ge 0 -and $memExisting.IndexOf($endTag, $bi) -ge 0) {
    # plain IndexOf splicing, not -replace: the block text must not run through
    # regex replacement semantics ($ chars would be read as group references)
    $ei = $memExisting.IndexOf($endTag, $bi) + $endTag.Length
    $memNew = $memExisting.Substring(0, $bi) + $rulesBlock + $memExisting.Substring($ei)
    if ($memNew -cne $memExisting) {
        [IO.File]::WriteAllText($memF, $memNew, (New-Object Text.UTF8Encoding $false))
        "updated delegation rules block in $memF"
    }
    else { "delegation rules already current in $memF" }
}
else {
    $sep = if ($memExisting -eq '' -or $memExisting.EndsWith("`n")) { '' } else { "`r`n" }
    [IO.File]::WriteAllText($memF, $memExisting + $sep + $rulesBlock + "`r`n", (New-Object Text.UTF8Encoding $false))
    "placed delegation rules into $memF"
}
# remember where the clone lives, so ai-orch update -Apply can pull+reinstall
[IO.File]::WriteAllText((Join-Path $claudeDir 'orch-clone-path'), ($src + "`n"),
    (New-Object Text.UTF8Encoding $false))

# ---------------------------------------------------------------- PATH
if ($dryRun) {
    "dry-run: PATH step skipped"
}
elseif ($isWin) {
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    if (($userPath -split ';') -notcontains $binDst) {
        [Environment]::SetEnvironmentVariable('Path', ($userPath.TrimEnd(';') + ';' + $binDst), 'User')
        "added $binDst to user PATH (new terminals only)"
    }
    # VS Code integrated terminals inherit the environment of the VS Code
    # PROCESS, which may be older than this install - a fresh shell there
    # never re-reads the registry PATH. Fix it at shell startup: append a
    # guarded line to the PowerShell profiles (5.1 and 7), so every new
    # shell, VS Code terminal included, sees the commands.
    $marker = 'ai-orchestrator PATH - added by install.ps1'
    $docs = [Environment]::GetFolderPath('MyDocuments')
    $profileLines = @"
# $marker (remove this block to undo)
if ((Test-Path "`$HOME\.claude\bin") -and ((`$env:Path -split ';') -notcontains "`$HOME\.claude\bin")) { `$env:Path += ";`$HOME\.claude\bin" }
"@
    foreach ($prof in @(
        (Join-Path $docs 'WindowsPowerShell\Microsoft.PowerShell_profile.ps1'),
        (Join-Path $docs 'PowerShell\Microsoft.PowerShell_profile.ps1')
    )) {
        $dir = Split-Path $prof -Parent
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force $dir | Out-Null }
        $existing = if (Test-Path $prof) { Get-Content $prof -Raw -Encoding UTF8 } else { '' }
        if ($existing -match [regex]::Escape('ai-orchestrator PATH')) { "profile already has the PATH line: $prof" }
        else {
            [IO.File]::WriteAllText($prof, $existing + $profileLines + "`r`n", (New-Object Text.UTF8Encoding $false))
            "profile PATH line added: $prof"
        }
    }
    if ((Get-ExecutionPolicy) -in @('Restricted', 'Default')) {
        Write-Warning 'execution policy is Restricted: PowerShell profiles do not run, so this line is inert until scripts are allowed (Set-ExecutionPolicy RemoteSigned -Scope CurrentUser); the registry PATH still works after a FULL VS Code restart'
    }
}
else {
    "macOS/Linux: add the scripts dir to PATH yourself, e.g. in ~/.zshrc:"
    "  export PATH=`"`$PATH:$binDst`""
}

# ---------------------------------------------------------------- gateway settings
# non-interactive params work in a dry-run too; the interactive prompts only
# run for the real home directory
$interactiveOk = (-not $dryRun)
$targets = @(
    (Join-Path $claudeDir 'settings.hapy.json'),
    (Join-Path $glmDst 'settings.json'),
    $live
)
if (-not $NoToken -and ($interactiveOk -or ($Token -and $BaseUrl))) {
    if (-not $BaseUrl -and $interactiveOk) { $BaseUrl = Read-Host 'gateway base URL (https://..., empty to skip)' }
    if (-not $Token -and $interactiveOk)   { $Token = Read-Host 'gateway token (hapy_..., empty to skip)' }
    if ($BaseUrl -and $Token) {
        foreach ($f in $targets) {
            if ((Test-Path $f) -and ((Get-Content $f -Raw -Encoding UTF8) -match '__HAPY_')) {
                # .Replace() (not -replace): the replacement side of -replace
                # would treat $ inside the token/URL as group references
                $new = (Get-Content $f -Raw -Encoding UTF8).Replace('__HAPY_TOKEN__', $Token).Replace('__HAPY_BASE_URL__', $BaseUrl)
                [IO.File]::WriteAllText($f, $new, (New-Object Text.UTF8Encoding $false))
            }
        }
        'gateway URL + token installed into settings.hapy.json, live settings.json and ~/.claude-glm/settings.json'
    }
    else {
        Write-Warning 'no URL/token given: the gateway backend stays disabled until you replace __HAPY_BASE_URL__ / __HAPY_TOKEN__ by hand'
    }
}
elseif ($NoToken -and $BaseUrl) {
    # the address is not a secret: an agent may collect it in chat and pass it
    # here; the token placeholder stays for ai-orch set-token (interactive entry)
    if ($BaseUrl -notmatch '^https?://[A-Za-z0-9._:/-]+$') {
        Write-Error "base URL rejected (unexpected characters): $BaseUrl"
    }
    foreach ($f in $targets) {
        if ((Test-Path $f) -and ((Get-Content $f -Raw -Encoding UTF8) -match '__HAPY_BASE_URL__')) {
            $new = (Get-Content $f -Raw -Encoding UTF8).Replace('__HAPY_BASE_URL__', $BaseUrl)
            [IO.File]::WriteAllText($f, $new, (New-Object Text.UTF8Encoding $false))
        }
    }
    'gateway URL installed (token placeholder left for ai-orch set-token)'
}

# ---------------------------------------------------------------- summary
''
'installed:'
"  command : $binDst/ai-orch.ps1  (subcommands in $libDst)"
"            $binDst/ai-orch  (shim for Git Bash / sh)"
"  hook    : read gate (long whole-file Read -> ai-orch ask) in settings.json + both variants"
"  clone   : $src (recorded for ai-orch update -Apply)"
"  profiles: $glmDst (gateway worker)"
"            $workerDst (native worker)"
"  variants: $claudeDir/settings.hapy.json, settings.claude.json"
if (-not $dryRun) {
    'next:'
    '  1. open a NEW terminal, run: ai-orch check'
    '  2. gateway:  ai-orch ask README.md       (needs URL + token)'
    '  3. native:   run "claude" once and /login (subscription), then: ai-orch task scout "test" -Backend claude -MaxTurns 5'
}
