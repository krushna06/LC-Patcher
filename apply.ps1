$ErrorActionPreference = 'Stop'

$root = $PSScriptRoot
$launcherSettings = Join-Path $env:USERPROFILE '.lunarclient\settings\launcher.json'
$agentJar = Join-Path $root 'agent\lunar-unlock.jar'
$applyMarker = Join-Path $root '.apply-state.json'
$changes = Join-Path $root 'CHANGES.md'

function FileSha256([string]$p) { if (Test-Path -LiteralPath $p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLower() } else { $null } }
function Get-ClientVersion {
    if ($env:LUNAR_CLIENT_VERSION) { return [string]$env:LUNAR_CLIENT_VERSION }
    $exe = Join-Path (Split-Path -Parent $root) 'Lunar Client.exe'
    if (Test-Path -LiteralPath $exe) { return [string](Get-Item -LiteralPath $exe).VersionInfo.FileVersion }
    return ''
}
function Get-VersionBackupSuffix {
    $version = Get-ClientVersion
    $statePath = Join-Path $root '.install-state.json'
    if (!$version -or !(Test-Path -LiteralPath $statePath)) { return '' }
    try {
        $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        if ($state.clientVersion -and [string]$state.clientVersion -ne $version) {
            return '-' + ($version -replace '[^A-Za-z0-9.-]', '_')
        }
    } catch {
    }
    return ''
}
function WriteBackup([string]$p) {
    if (!(Test-Path -LiteralPath $p)) { return $null }
    $bak = "$p.bak$(Get-VersionBackupSuffix)"
    if (!(Test-Path -LiteralPath $bak)) { Copy-Item -LiteralPath $p -Destination $bak -Force }
    return $bak
}
function Get-JvmArgumentTokens([string]$value) {
    $tokens = New-Object 'System.Collections.Generic.List[string]'
    if ($value) {
        foreach ($match in [regex]::Matches($value, '(?:[^\s"]|"[^"]*")+')) { $tokens.Add($match.Value) }
    }
    return $tokens.ToArray()
}
function LogChange([string]$file, [string]$before, [string]$after, [string]$reason) {
    $stamp = (Get-Date).ToUniversalTime().ToString('s') + 'Z'
    $null = WriteBackup $changes
    Add-Content -LiteralPath $changes -Encoding UTF8 -Value "## $stamp`n- File: ``$file```n- Section: launcher settings / JVM args`n- Before SHA-256: ``$before```n- After SHA-256: ``$after```n- Reason: $reason`n"
}

if (!(Test-Path -LiteralPath $agentJar)) { throw "Agent jar missing: $agentJar" }

if ((Get-Item -LiteralPath $agentJar).Length -eq 0) { throw 'Agent jar is empty' }

$settingsExisted = Test-Path -LiteralPath $launcherSettings
if ($settingsExisted) {
    $beforeHash = FileSha256 $launcherSettings
    $bak = WriteBackup $launcherSettings
    $text = [System.IO.File]::ReadAllText($launcherSettings, [System.Text.UTF8Encoding]::new($false))
    $obj = $text | ConvertFrom-Json
} else {
    $beforeHash = '(missing)'
    $bak = $null
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $launcherSettings) | Out-Null
    $obj = [pscustomobject]@{ settings = [pscustomobject]@{} }
}
if ($null -eq $obj.settings) {
    $obj | Add-Member -NotePropertyName settings -NotePropertyValue ([pscustomobject]@{}) -Force
}
$arg = "-javaagent:`"$agentJar`""
$existing = [string]$obj.settings.jvmArgs
$tokens = @(Get-JvmArgumentTokens $existing | Where-Object {
    $_.Replace('"', '') -notmatch '(?i)^-javaagent:.*[\\/]+lunar-unlock[\\/]+agent[\\/]+lunar-unlock\.jar(?:=.*)?$'
})
$tokens += $arg
$newExisting = ($tokens -join ' ')
if ($obj.settings.PSObject.Properties.Name -contains 'jvmArgs') {
    $obj.settings.jvmArgs = $newExisting
} else {
    $obj.settings | Add-Member -NotePropertyName jvmArgs -NotePropertyValue $newExisting -Force
}
if ($obj.settings.PSObject.Properties.Name -contains 'advancedMode') {
    $obj.settings.advancedMode = $true
} else {
    $obj.settings | Add-Member -NotePropertyName advancedMode -NotePropertyValue $true -Force
}
$json = $obj | ConvertTo-Json -Depth 100
[System.IO.File]::WriteAllText($launcherSettings, $json + [Environment]::NewLine, [System.Text.UTF8Encoding]::new($false))
$afterHash = FileSha256 $launcherSettings

if ($beforeHash -ne $afterHash) {
    LogChange $launcherSettings $beforeHash $afterHash 'Load the local Java agent; set advancedMode true for JVM argument visibility.'
}

$null = WriteBackup $applyMarker
@{
    launcherSettings = $launcherSettings
    launcherSettingsExisted = $settingsExisted
    launcherBackup = $bak
    agentJar = $agentJar
    agentSha256 = (FileSha256 $agentJar)
    appliedUtc = (Get-Date).ToUniversalTime().ToString('o')
} | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $applyMarker -Encoding UTF8

Write-Output "APPLIED $launcherSettings"
Write-Output "Agent: $arg"
