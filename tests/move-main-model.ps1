# tests/move-main-model.ps1 - checks the main-model migration in install.ps1:
# env ANTHROPIC_MODEL moves to the top-level 'model' key (the env pin
# silenced a mid-session /model switch). No network: the block is extracted
# verbatim from install.ps1, so the test follows the code it tests.
# ASCII only on purpose: PS 5.1 reads BOM-less .ps1 as ANSI.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File tests/move-main-model.ps1
$ErrorActionPreference = 'Stop'

$script:fail = 0
function Check([string]$Name, [bool]$Ok) {
    if ($Ok) { "  [ok]   $Name" }
    else { "  [FAIL] $Name"; $script:fail++ }
}

'install.ps1: Move-AIMainModel'
# extract the block verbatim: from the '$oldMainModels' line to the first
# column-0 '}' after it (the function body's braces are indented)
$lines = Get-Content (Join-Path $PSScriptRoot '../install.ps1')
$i0 = ($lines | Select-String -Pattern '^\$oldMainModels' | Select-Object -First 1).LineNumber - 1
if ($null -eq $i0 -or $i0 -lt 0) { throw 'install.ps1: $oldMainModels line not found' }
$i1 = $null
for ($i = $i0; $i -lt $lines.Count; $i++) { if ($lines[$i] -eq '}') { $i1 = $i; break } }
if ($null -eq $i1) { throw 'install.ps1: end of Move-AIMainModel not found' }
Invoke-Expression (($lines[$i0..$i1] -join "`n"))

function New-Cfg([string]$model, [string]$envModel) {
    $j = [pscustomobject]@{}
    if ($envModel -ne '') {
        $j | Add-Member -NotePropertyName env -NotePropertyValue ([pscustomobject]@{ ANTHROPIC_MODEL = $envModel })
    }
    if ($model -ne '') {
        $j | Add-Member -NotePropertyName model -NotePropertyValue $model
    }
    return $j
}
function Has-EnvPin($j) {
    if (-not $j.env) { return $false }
    return [bool]($j.env.PSObject.Properties['ANTHROPIC_MODEL'])
}

# the env pin moves to the key as-is
$j = New-Cfg '' 'glm-5.3'
Check 'env value moves to the model key' ((Move-AIMainModel $j) -and ($j.model -eq 'glm-5.3') -and (-not (Has-EnvPin $j)))
# a value the template shipped before migrates to the current one
$j = New-Cfg '' 'MiniMax-M3'
Check 'old template value migrates' ((Move-AIMainModel $j) -and ($j.model -eq 'glm-5.3'))
# a hand-picked value moves as-is
$j = New-Cfg '' 'glm-5.2'
Check 'hand-picked value moves as-is' ((Move-AIMainModel $j) -and ($j.model -eq 'glm-5.2'))
# a model key already present is a picker-saved choice: it stays
$j = New-Cfg 'gpt-5.6-sol' 'glm-5.3'
Check 'picker-saved key stays, pin still removed' ((Move-AIMainModel $j) -and ($j.model -eq 'gpt-5.6-sol') -and (-not (Has-EnvPin $j)))
# nothing to do
$j = New-Cfg 'glm-5.3' ''
Check 'no-op when the key is there and the pin is gone' (-not (Move-AIMainModel $j))
# neither pin nor key: the template default appears
$j = New-Cfg '' ''
Check 'default appears when both are missing' ((Move-AIMainModel $j) -and ($j.model -eq 'glm-5.3'))
# a null object is a no-op
Check 'null input is a no-op' (-not (Move-AIMainModel $null))

''
if ($script:fail -eq 0) { 'ALL OK'; exit 0 }
else { "$script:fail failure(s)"; exit 1 }
