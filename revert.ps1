$ErrorActionPreference = 'Stop'

$root = $PSScriptRoot
$launcherSettings = Join-Path $env:USERPROFILE '.lunarclient\settings\launcher.json'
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

$beforeHash = FileSha256 $launcherSettings

$restored = $false
$settingsWasPresentBefore = $true
if (Test-Path -LiteralPath $applyMarker) {
    try {
        $marker = Get-Content -LiteralPath $applyMarker -Raw | ConvertFrom-Json
        if ($marker.PSObject.Properties.Name -contains 'launcherSettingsExisted') {
            $settingsWasPresentBefore = [bool]$marker.launcherSettingsExisted
        }
        if (-not $settingsWasPresentBefore) {
            if (Test-Path -LiteralPath $launcherSettings) {
                $null = WriteBackup $launcherSettings
                Remove-Item -LiteralPath $launcherSettings -Force
            }
            $restored = $true
        } else {
            $bak = [string]$marker.launcherBackup
            if ($bak -and (Test-Path -LiteralPath $bak)) {
                Copy-Item -LiteralPath $bak -Destination $launcherSettings -Force
                $restored = $true
            }
        }
    } catch {
        $restored = $false
    }
}

if (-not $restored) {
    if (!(Test-Path -LiteralPath $launcherSettings)) { throw "Launcher settings missing and no valid apply marker exists: $launcherSettings" }
    $bak = WriteBackup $launcherSettings
    $text = [System.IO.File]::ReadAllText($launcherSettings, [System.Text.UTF8Encoding]::new($false))
    $obj = $text | ConvertFrom-Json
    if ($obj.settings) {
        $args = @(Get-JvmArgumentTokens ([string]$obj.settings.jvmArgs) | Where-Object {
            $_.Replace('"', '') -notmatch '(?i)^-javaagent:.*[\\/]+lunar-unlock[\\/]+agent[\\/]+lunar-unlock\.jar(?:=.*)?$'
        })
        if ($args.Count -gt 0) { $obj.settings.jvmArgs = ($args -join ' ') }
        else { $obj.settings.PSObject.Properties.Remove('jvmArgs') }
        $obj.settings.PSObject.Properties.Remove('advancedMode')
    }
    $json = $obj | ConvertTo-Json -Depth 100
    [System.IO.File]::WriteAllText($launcherSettings, $json + [Environment]::NewLine, [System.Text.UTF8Encoding]::new($false))
}

$afterHash = FileSha256 $launcherSettings
if ($beforeHash -ne $afterHash) {
    $stamp = (Get-Date).ToUniversalTime().ToString('s') + 'Z'
    $afterLabel = if ($afterHash) { $afterHash } else { '(missing)' }
    $null = WriteBackup $changes
    Add-Content -LiteralPath $changes -Encoding UTF8 -Value "## $stamp`n- File: ``$launcherSettings```n- Section: launcher settings / JVM args`n- Before SHA-256: ``$beforeHash```n- After SHA-256: ``$afterLabel```n- Reason: Revert local agent setting and restore clean baseline.`n"
}
if (Test-Path -LiteralPath $applyMarker) {
    $null = WriteBackup $applyMarker
    Remove-Item -LiteralPath $applyMarker -Force
}
Write-Output 'REVERTED launcher JVM agent setting.'
