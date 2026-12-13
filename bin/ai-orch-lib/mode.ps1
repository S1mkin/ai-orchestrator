# ai-orch mode - switch Claude Code backend between the hapy gateway and
# built-in Anthropic models.
#   global : swap ~/.claude/settings.json with a prepared variant
#            (settings.hapy.json / settings.claude.json)
#   project: -Project writes/clears a per-project override in
#            <git-root>/.claude/settings.local.json, which wins over the
#            global mode for that one project (settings precedence is
#            per env variable: project local beats user):
#            hapy   - gateway env; the token then lives in the work tree,
#                    so the file must be git-ignored: the command adds the
#                    ignore line itself and refuses to write when it cannot.
#            claude - pin built-in Claude models while the machine stays on
#                    the gateway: managed env keys get per-key replacements
#                    (empty string = unset for endpoint/auth/flags, real
#                    model ids for ANTHROPIC_MODEL / DEFAULT_* slots; the
#                    API rejects aliases like 'default'). No secret inside,
#                    so the file is deliberately NOT registered in the
#                    override registry (set-token must not touch it). Needs
#                    a live claude.ai login.
#            auto   - drop the override; the project follows the global
#                    mode again.
# After switching, reload the VS Code window (env is read at startup).
param(
    [Parameter(Position = 0)]
    [ValidateSet('hapy', 'claude', 'auto', 'status', 'help')]
    [string]$Mode = 'status',
    [switch]$Project
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')

$dir = Join-Path $HOME '.claude'
$live = Join-Path $dir 'settings.json'

# (managed env patterns and Test-AIManagedEnvKey live in common.ps1: they
# are shared with Send-CCMessage, which strips the same keys from native
# workers)

# model ids 'claude -Project' writes per env key. Aliases ('default',
# 'sonnet'...) are documented for the model key, but ANTHROPIC_MODEL is sent
# to the API verbatim, where aliases 404 - real ids only. Refresh these when
# the default Claude generation moves on.
$script:NativeSlots = @{
    'ANTHROPIC_MODEL'                = 'claude-opus-5-5'
    'ANTHROPIC_DEFAULT_HAIKU_MODEL'  = 'claude-haiku-5-5'
    'ANTHROPIC_DEFAULT_SONNET_MODEL' = 'claude-sonnet-5-5'
    'ANTHROPIC_DEFAULT_OPUS_MODEL'   = 'claude-opus-5-5'
}
# subscriptions without Opus (or a new generation out) can pin another id:
# AI_ORCH_NATIVE_MODEL replaces the main model (and the 'model' key)
if ($env:AI_ORCH_NATIVE_MODEL) {
    $script:NativeSlots['ANTHROPIC_MODEL'] = $env:AI_ORCH_NATIVE_MODEL
}

if ($Mode -eq 'help' -or $Mode -eq '') {
    "Usage: ai-orch mode [hapy | claude | auto | status] [-Project]"
    "  hapy    - gateway models (glm / grok / minimax)"
    "  claude  - built-in Claude models (needs claude.ai login)"
    "  auto    - drop the project override, follow the global mode (-Project only)"
    "  status  - show the current mode (+ project override, if any)"
    "  -Project - apply to ONE project (.claude/settings.local.json in its"
    "             git root) instead of the whole machine: hapy pins the"
    "             gateway, claude pins built-in Claude models, auto drops"
    "             the override"
    "reload VS Code window to apply: Ctrl+Shift+P -> 'Reload Window'"
    return
}

if ($Mode -eq 'status') {
    $raw = Get-Content $live -Raw -ErrorAction SilentlyContinue
    if ($raw -match 'ANTHROPIC_BASE_URL') { "current mode: hapy (gateway)" }
    else { "current mode: claude (built-in)" }
    $root = Get-AIRepoRoot
    if ($root) {
        $sl = Join-Path $root '.claude/settings.local.json'
        if (Test-Path $sl) {
            $pj = $null
            $parsed = $true
            try { $pj = Get-Content $sl -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $parsed = $false }
            if (-not $parsed) { "project override: unreadable .claude/settings.local.json ($root)" }
            elseif ($pj -and $pj.PSObject.Properties['env'] -and
                $pj.env.PSObject.Properties['ANTHROPIC_BASE_URL']) {
                if ([string]$pj.env.ANTHROPIC_BASE_URL) { "project override: hapy ($root)" }
                else { "project override: claude ($root)" }
            }
            elseif ($pj -and $pj.PSObject.Properties['env'] -and
                @($pj.env.PSObject.Properties | Where-Object { Test-AIManagedEnvKey $_.Name }).Count) {
                # no BASE_URL key, but managed keys are neutralized all the same
                "project override: claude ($root)"
            }
        }
    }
    return
}

if (-not $Project) {
    if ($Mode -eq 'auto') {
        Write-Error "auto is project-level: run 'ai-orch mode auto -Project' inside a repo"
        exit 1
    }
    $variant = Join-Path $dir "settings.$Mode.json"
    if (-not (Test-Path $variant)) {
        Write-Error "Variant file not found: $variant"
        exit 1
    }
    Copy-Item $variant $live -Force
    "switched to: $Mode"
    "reload VS Code window to apply: Ctrl+Shift+P -> 'Reload Window'"
    if ($Mode -eq 'claude') {
        "first time? run /login in the panel and check /status"
    }
    return
}

# ---------------------------------------------------------------- -Project
$root = Get-AIRepoRoot
if (-not $root) {
    Write-Error 'not inside a git repository: ai-orch mode -Project needs a repo (use the global switch otherwise)'
    exit 1
}
$slDir = Join-Path $root '.claude'
$sl = Join-Path $slDir 'settings.local.json'

if ($Mode -eq 'hapy') {
    # gateway env comes from the configured hapy variant; Get-HapyConfig
    # errors on placeholders / missing token before anything is written
    Get-HapyConfig | Out-Null
    $hj = Get-Content (Join-Path $dir 'settings.hapy.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $gwEnv = @{}
    foreach ($p in $hj.env.PSObject.Properties) {
        if (Test-AIManagedEnvKey $p.Name) { $gwEnv[$p.Name] = [string]$p.Value }
    }
    if (-not @($gwEnv.Keys | Where-Object { $_ -like 'ANTHROPIC_*' }).Count) {
        Write-Error "no ANTHROPIC_* env in $(Join-Path $dir 'settings.hapy.json') - nothing to delegate to"
        exit 1
    }

    # the file carries the token inside the work tree: it must be git-ignored
    New-Item -ItemType Directory -Force $slDir | Out-Null
    $rel = '.claude/settings.local.json'
    function Test-AIIgnored([string]$repoRoot, [string]$relPath) {
        $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
        try { & git -C $repoRoot check-ignore -q $relPath 2>$null } finally { $ErrorActionPreference = $prev }
        return ($LASTEXITCODE -eq 0)
    }
    if (-not (Test-AIIgnored $root $rel)) {
        $gi = Join-Path $root '.gitignore'
        $giText = if (Test-Path $gi) { Get-Content $gi -Raw -Encoding UTF8 } else { '' }
        if ($giText -notmatch [regex]::Escape($rel)) {
            $sep = if ($giText -eq '' -or $giText.EndsWith("`n")) { '' } else { "`r`n" }
            [IO.File]::WriteAllText($gi, $giText + $sep + $rel + "`r`n", (New-Object Text.UTF8Encoding $false))
            "added '$rel' to .gitignore (that file carries the gateway token)"
        }
        if (-not (Test-AIIgnored $root $rel)) {
            Write-Error "cannot git-ignore $rel in $root - refusing to write the gateway token into a committable file; add the ignore rule yourself and re-run"
            exit 1
        }
    }

    $j = $null
    if (Test-Path $sl) { $j = Get-Content $sl -Raw -Encoding UTF8 | ConvertFrom-Json }
    if (-not $j) { $j = [pscustomobject]@{} }
    if (-not $j.PSObject.Properties['env']) {
        $j | Add-Member -NotePropertyName env -NotePropertyValue ([pscustomobject]@{})
    }
    # only ANTHROPIC_* keys are managed: everything else the user (or the VS
    # Code extension) keeps in settings.local.json stays as it is
    # only the managed keys are touched: everything else the user (or the VS
    # Code extension) keeps in settings.local.json stays as it is
    foreach ($k in $gwEnv.Keys) {
        $j.env | Add-Member -NotePropertyName $k -NotePropertyValue $gwEnv[$k] -Force
    }
    # the main model is the top-level 'model' key now (the template no longer
    # ships the ANTHROPIC_MODEL env pin - it silenced a mid-session /model
    # switch, anthropics/claude-code#66100). Project settings beat user
    # settings for the whole key: the override carries it too, or the project
    # session would fall back to the Claude default and ask the gateway for
    # a model id it does not know. -Force like the env keys: the mode switch
    # is the managed path, a hand-set project model is replaced by it
    if ($hj.PSObject.Properties['model']) {
        $j | Add-Member -NotePropertyName model -NotePropertyValue ([string]$hj.model) -Force
    }
    # model rows that need behavesAs to work behind the gateway (gpt-*: the
    # gateway rejects the role:"system" entries Claude Code sends for an
    # unknown model id). The project picker ADDS rows to the global one - the
    # template's replaceBuiltInOptions is deliberately not copied, or the
    # project would lose every model the global picker lists. A row already
    # present under the same model is the user's and stays as it is.
    $tplRows = @($hj.modelPicker.options | Where-Object { $_.behavesAs })
    if ($tplRows.Count) {
        if (-not $j.PSObject.Properties['modelPicker']) {
            $j | Add-Member -NotePropertyName modelPicker -NotePropertyValue ([pscustomobject]@{ options = @() })
        }
        if (-not $j.modelPicker.PSObject.Properties['options'] -or $null -eq $j.modelPicker.options) {
            $j.modelPicker | Add-Member -NotePropertyName options -NotePropertyValue @() -Force
        }
        $have = @($j.modelPicker.options | ForEach-Object { [string]$_.model })
        $rows = @($j.modelPicker.options)
        foreach ($r in $tplRows) {
            if ($have -notcontains [string]$r.model) { $rows += $r }
        }
        $j.modelPicker | Add-Member -NotePropertyName options -NotePropertyValue $rows -Force
    }
    [IO.File]::WriteAllText($sl, ($j | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding $false))
    # register the file, so set-token / set-gateway keep its token fresh
    Add-AIProjectOverride $sl
    "project override set: hapy ($root)"
    "reload VS Code window to apply: Ctrl+Shift+P -> 'Reload Window'"
    return
}

# mode claude -Project: pin this one project to built-in Claude models
# while the machine stays on the gateway. Project local settings beat user
# settings per env variable, so every managed key the global mode sets gets
# a replacement here: empty string = unset (endpoint, token, flags - works
# as unset for provider selection and verified live), a real model id where
# the key names a model. The file carries no secret: it is removed from the
# override registry on purpose, because set-token would rewrite the empty
# ANTHROPIC_AUTH_TOKEN key with the real gateway token (a project switched
# from 'hapy -Project' still carries the registry entry - drop it).
if ($Mode -eq 'claude') {
    $lj = $null
    if (Test-Path $live) {
        try { $lj = Get-Content $live -Raw -Encoding UTF8 | ConvertFrom-Json }
        catch { Write-Error "unreadable $live - fix it first: $($_.Exception.Message)"; exit 1 }
    }
    $gwKeys = @()
    if ($lj -and $lj.PSObject.Properties['env']) {
        $gwKeys = @($lj.env.PSObject.Properties | Where-Object { Test-AIManagedEnvKey $_.Name } |
            ForEach-Object { $_.Name })
    }
    if (-not $gwKeys.Count) {
        # global mode is claude. The only thing left to do is drop a leftover
        # hapy override so the project follows global - the auto block below
        # does exactly that; without an override there is nothing to change
        $leftover = $false
        if (Test-Path $sl) {
            $pj2 = $null
            try { $pj2 = Get-Content $sl -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $pj2 = $null }
            if ($pj2 -and $pj2.PSObject.Properties['env'] -and
                @($pj2.env.PSObject.Properties | Where-Object { Test-AIManagedEnvKey $_.Name }).Count) {
                $leftover = $true
            }
        }
        if (-not $leftover) {
            "global mode is already claude: nothing to override in $root"
            return
        }
    }
    else {
        $j = $null
        if (Test-Path $sl) {
            try { $j = Get-Content $sl -Raw -Encoding UTF8 | ConvertFrom-Json }
            catch { Write-Error "unreadable $sl - fix or delete it first: $($_.Exception.Message)"; exit 1 }
        }
        if (-not $j) { $j = [pscustomobject]@{} }
        if (-not $j.PSObject.Properties['env']) {
            $j | Add-Member -NotePropertyName env -NotePropertyValue ([pscustomobject]@{})
        }
        foreach ($k in $gwKeys) {
            $v = if ($script:NativeSlots.ContainsKey($k)) { $script:NativeSlots[$k] } else { '' }
            $j.env | Add-Member -NotePropertyName $k -NotePropertyValue $v -Force
        }
        # ANTHROPIC_MODEL outranks the 'model' key, but pin it too: it documents
        # the intent and holds when the env block is not applied yet
        $j | Add-Member -NotePropertyName model -NotePropertyValue $script:NativeSlots['ANTHROPIC_MODEL'] -Force
        New-Item -ItemType Directory -Force $slDir | Out-Null
        [IO.File]::WriteAllText($sl, ($j | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding $false))
        Remove-AIProjectOverride $sl
        "project override set: claude ($root)"
        "reload VS Code window to apply: Ctrl+Shift+P -> 'Reload Window'"
        "note: the model picker is user-level - gateway rows stay listed in this"
        "project; new sessions start on the model key above"
        "note: claude.ai connectors are disabled in this project while an auth"
        "env key (even an empty one) is present - code work is not affected"
        return
    }
}

# mode auto -Project: drop any project override (this is what 'claude
# -Project' did before v1.8.12). Managed env keys go, unrelated keys of
# settings.local.json (permissions etc.) stay; delete the file when it
# becomes empty
if (Test-Path $sl) {
    $j = $null
    try { $j = Get-Content $sl -Raw -Encoding UTF8 | ConvertFrom-Json }
    catch { Write-Error "unreadable $sl - fix or delete it first: $($_.Exception.Message)"; exit 1 }
    $names = @()
    if ($j -and $j.PSObject.Properties['env']) {
        $names = @($j.env.PSObject.Properties | Where-Object { Test-AIManagedEnvKey $_.Name } |
            ForEach-Object { $_.Name })
    }
    if ($names.Count) {
        foreach ($n in $names) { $j.env.PSObject.Properties.Remove($n) }
        # the model key 'claude -Project' wrote goes too - but only while it
        # still holds our value; a model the user set themselves stays
        if ($j.PSObject.Properties['model'] -and
            [string]$j.model -eq $script:NativeSlots['ANTHROPIC_MODEL']) {
            $j.PSObject.Properties.Remove('model')
        }
        # the picker rows 'hapy -Project' added are its own too: remove the
        # ones identical to the template's (a row the user edited or wrote
        # themselves differs and stays), and drop an emptied picker
        if ($j.PSObject.Properties['modelPicker'] -and $j.modelPicker -and
            $j.modelPicker.PSObject.Properties['options'] -and $null -ne $j.modelPicker.options) {
            $tplFile = Join-Path $dir 'settings.hapy.json'
            if (Test-Path $tplFile) {
                $hj2 = Get-Content $tplFile -Raw -Encoding UTF8 | ConvertFrom-Json
                $tplJson = @($hj2.modelPicker.options | Where-Object { $_.behavesAs } |
                    ForEach-Object { $_ | ConvertTo-Json -Depth 10 -Compress })
                $kept = @($j.modelPicker.options | Where-Object {
                    $tplJson -cnotcontains ($_ | ConvertTo-Json -Depth 10 -Compress)
                })
                if ($kept.Count -ne @($j.modelPicker.options).Count) {
                    if ($kept.Count) {
                        $j.modelPicker | Add-Member -NotePropertyName options -NotePropertyValue $kept -Force
                    }
                    else { $j.PSObject.Properties.Remove('modelPicker') }
                }
            }
        }
        if (-not @($j.env.PSObject.Properties).Count) { $j.PSObject.Properties.Remove('env') }
        if (-not @($j.PSObject.Properties).Count) {
            Remove-Item $sl -Force
            Remove-AIProjectOverride $sl
            "project override removed (empty settings.local.json deleted): $root follows the global mode"
        }
        else {
            [IO.File]::WriteAllText($sl, ($j | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding $false))
            Remove-AIProjectOverride $sl
            "project override removed: $root follows the global mode"
        }
    }
    else { "no project override in $root" }
}
else { "no project override in $root" }
