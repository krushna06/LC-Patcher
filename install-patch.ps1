$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$sourceRoot = $PSScriptRoot
$targetRoot = $null
$installRoot = $null
$clientExe = $null
$clientVersion = ''
$previousVersion = ''
$versionChanged = $false
$settingsPath = Join-Path $env:USERPROFILE '.lunarclient\settings\launcher.json'
$jitRoot = Join-Path $env:USERPROFILE '.lunarclient\jit\assets\lunar-jit'
$runId = [guid]::NewGuid().ToString('N')
$changes = New-Object 'System.Collections.Generic.List[string]'

function Get-Sha256([string]$path) {
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        return (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
    }
    return '(missing)'
}

function Find-LunarInstallRoot {
    $directories = New-Object 'System.Collections.Generic.List[string]'
    function Add-InstallCandidate([string]$candidate) {
        if ([string]::IsNullOrWhiteSpace($candidate)) { return }
        $candidate = $candidate.Trim().Trim('"')
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            if ([IO.Path]::GetFileName($candidate) -ine 'Lunar Client.exe') { return }
            $candidate = Split-Path -Parent $candidate
        }
        $exe = Join-Path $candidate 'Lunar Client.exe'
        if (Test-Path -LiteralPath $exe -PathType Leaf) {
            $full = [IO.Path]::GetFullPath($candidate)
            if ($directories -notcontains $full) { $directories.Add($full) }
        }
    }

    $common = @(
        (Join-Path $env:USERPROFILE 'Downloads\Lunar Client'),
        (Join-Path $env:USERPROFILE 'Desktop\Lunar Client'),
        (Join-Path $env:LOCALAPPDATA 'Programs\Lunar Client'),
        (Join-Path $env:LOCALAPPDATA 'Lunar Client')
    )
    if ($env:ProgramFiles) { $common += (Join-Path $env:ProgramFiles 'Lunar Client') }
    if (${env:ProgramFiles(x86)}) { $common += (Join-Path ${env:ProgramFiles(x86)} 'Lunar Client') }
    foreach ($candidate in $common) { Add-InstallCandidate $candidate }

    $uninstallKeys = @(
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    foreach ($key in $uninstallKeys) {
        foreach ($entry in (Get-ItemProperty -Path $key -ErrorAction SilentlyContinue)) {
            $display = $entry.PSObject.Properties['DisplayName']
            if (!$display -or [string]$display.Value -notmatch 'Lunar Client') { continue }
            $location = $entry.PSObject.Properties['InstallLocation']
            if ($location) { Add-InstallCandidate ([string]$location.Value) }
            $icon = $entry.PSObject.Properties['DisplayIcon']
            if ($icon) { Add-InstallCandidate (([string]$icon.Value -replace ',\d+$', '').Trim('"')) }
        }
    }

    try {
        $shell = New-Object -ComObject WScript.Shell
        $shortcutRoots = @(
            (Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'),
            (Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs'),
            (Join-Path $env:USERPROFILE 'Desktop')
        )
        foreach ($shortcutRoot in $shortcutRoots) {
            if (!(Test-Path -LiteralPath $shortcutRoot)) { continue }
            foreach ($shortcut in (Get-ChildItem -LiteralPath $shortcutRoot -Filter '*.lnk' -File -Recurse -ErrorAction SilentlyContinue | Where-Object { $_.BaseName -match 'Lunar Client' })) {
                Add-InstallCandidate ([string]$shell.CreateShortcut($shortcut.FullName).TargetPath)
            }
        }
    } catch {
    }

    $unique = @($directories | Sort-Object -Unique)
    if ($unique.Count -eq 1) { return $unique[0] }
    if ($unique.Count -gt 1) {
        $preferred = @($unique | Where-Object {
            $_ -match '^.*\\Downloads\\Lunar Client$|^.*\\Desktop\\Lunar Client$'
        })
        if ($preferred.Count -eq 1) { return $preferred[0] }
        $hashGroups = @($unique | Group-Object {
            $exe = Join-Path $_ 'Lunar Client.exe'
            (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash.ToLowerInvariant()
        })
        $identicalSingle = @($hashGroups | Where-Object { $_.Count -eq $unique.Count })
        if ($identicalSingle.Count -eq 1) { return ($unique | Select-Object -First 1) }
        throw "Multiple Lunar Client installs were found: $($unique -join '; '). Use the copy you intend to patch or remove unused copies."
    }
    throw 'Could not locate Lunar Client.exe. Install Lunar Client in a standard location and retry.'
}

function Get-BackupSuffix {
    if ($script:versionChanged -and $script:clientVersion) {
        return '-' + ($script:clientVersion -replace '[^A-Za-z0-9.-]', '_')
    }
    return ''
}

function Backup-IfPresent([string]$path) {
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    $backup = "$path.bak$(Get-BackupSuffix)"
    if (!(Test-Path -LiteralPath $backup)) { Copy-Item -LiteralPath $path -Destination $backup }
    return $backup
}

function Copy-PayloadFile([string]$relativePath) {
    $source = Join-Path $sourceRoot $relativePath
    $destination = Join-Path $targetRoot $relativePath
    if (!(Test-Path -LiteralPath $source -PathType Leaf)) {
        throw "Required patch file is missing: $source"
    }
    $sourceFull = [System.IO.Path]::GetFullPath($source)
    $destinationFull = [System.IO.Path]::GetFullPath($destination)
    if ([string]::Equals($sourceFull, $destinationFull, [System.StringComparison]::OrdinalIgnoreCase)) { return }

    $before = Get-Sha256 $destination
    if ($before -eq (Get-Sha256 $source)) { return }
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
    $backup = Backup-IfPresent $destination
    Copy-Item -LiteralPath $source -Destination $destination -Force
    $after = Get-Sha256 $destination
    $changes.Add("- File: ``$destination```n- Section: installer payload / $relativePath`n- Before SHA-256: ``$before```n- After SHA-256: ``$after```n- Backup: ``$backup```n- Reason: Install or update local patch files from the bundled backup.")
}

function Install-VerifiedAsset([string]$indexPath, [string]$sha1, [int]$expectedSize) {
    $relative = $indexPath.Substring('assets/lunar/'.Length).Replace('/', [System.IO.Path]::DirectorySeparatorChar)
    $destination = Join-Path $jitRoot $relative
    $before = Get-Sha256 $destination
    if (Test-Path -LiteralPath $destination -PathType Leaf) {
        $existingHash = (Get-FileHash -LiteralPath $destination -Algorithm SHA1).Hash.ToLowerInvariant()
        if ($existingHash -eq $sha1) {
            Write-Host "Asset already verified: $relative"
            return
        }
    }

    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
    $backup = Backup-IfPresent $destination
    $temporary = "$destination.tmp-$runId"
    if (Test-Path -LiteralPath $temporary) { throw "Temporary path already exists: $temporary" }
    try {
        Invoke-WebRequest -UseBasicParsing -Uri ("https://textures.lunarclientcdn.com/file/" + $sha1) `
            -Headers @{ 'User-Agent' = 'LunarClientLauncher/3.8.11-ow' } -OutFile $temporary
        $actualSize = (Get-Item -LiteralPath $temporary).Length
        $actualHash = (Get-FileHash -LiteralPath $temporary -Algorithm SHA1).Hash.ToLowerInvariant()
        if ($actualHash -ne $sha1) { throw "SHA-1 mismatch for $relative (expected $sha1, got $actualHash)" }
        if ($actualSize -ne $expectedSize) { throw "Size mismatch for $relative (expected $expectedSize, got $actualSize)" }
        Move-Item -LiteralPath $temporary -Destination $destination -Force
        $after = Get-Sha256 $destination
        $changes.Add("- File: ``$destination```n- Section: JIT asset index / $indexPath`n- Before SHA-256: ``$before```n- After SHA-256: ``$after```n- Backup: ``$backup```n- Reason: Preload the verified model asset; SHA-1 validated against the JIT index.")
        Write-Host "Installed verified asset: $relative"
    } finally {
        if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force }
    }
}

try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

    $requiredPayload = @(
        'install-patch.ps1',
        'apply.ps1',
        'revert.ps1',
        'README.md',
        'agent\lunar-unlock.jar',
        'agent\build.ps1',
        'agent\src\lunarunlock\UnlockAgent.java',
        'agent\test\TestAgent.java'
    )
    $clientProcess = Get-Process -ErrorAction SilentlyContinue | Where-Object {
        $_.ProcessName -match '^Lunar Client$|^LunarClient$'
    }
    if ($clientProcess) {
        throw 'Close Lunar Client completely, then double-click install-patch.cmd again.'
    }

    $script:installRoot = Find-LunarInstallRoot
    $script:clientExe = Join-Path $script:installRoot 'Lunar Client.exe'
    $script:clientVersion = [string](Get-Item -LiteralPath $script:clientExe).VersionInfo.FileVersion
    if (!$script:clientVersion) { $script:clientVersion = 'unknown' }
    $script:targetRoot = Join-Path $script:installRoot 'lunar-unlock'
    $statePath = Join-Path $script:targetRoot '.install-state.json'
    if (Test-Path -LiteralPath $statePath) {
        try { $script:previousVersion = [string](Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json).clientVersion } catch { $script:previousVersion = '' }
    }
    $script:versionChanged = [bool]($script:previousVersion -and $script:clientVersion -ne $script:previousVersion)
    $env:LUNAR_CLIENT_VERSION = $script:clientVersion
    New-Item -ItemType Directory -Force -Path $script:targetRoot | Out-Null

    foreach ($relativePath in $requiredPayload) { Copy-PayloadFile $relativePath }

    if ($env:PATCH_SELF -and (Test-Path -LiteralPath $env:PATCH_SELF -PathType Leaf)) {
        $cmdDestination = Join-Path $targetRoot 'install-patch.cmd'
        $cmdBefore = Get-Sha256 $cmdDestination
        $cmdAfter = Get-Sha256 $env:PATCH_SELF
        if ($cmdBefore -ne $cmdAfter) {
            $cmdBackup = Backup-IfPresent $cmdDestination
            Copy-Item -LiteralPath $env:PATCH_SELF -Destination $cmdDestination -Force
            $cmdNow = Get-Sha256 $cmdDestination
            $changes.Add("- File: ``$cmdDestination```n- Section: standalone one-click installer`n- Before SHA-256: ``$cmdBefore```n- After SHA-256: ``$cmdNow```n- Backup: ``$cmdBackup```n- Reason: Keep a copy of the self-contained installer in the patch root.")
        }
    }

    $assets = @(
        @{ Path = 'assets/lunar/cosmetics/models/gek/pets/general/lunana/textures/brown.gek.json'; Sha1 = 'e7f773f7452f4cca86727c866aa9538c21267dc2'; Size = 1425 },
        @{ Path = 'assets/lunar/cosmetics/models/gek/pets/general/lunana/textures/brown.webp'; Sha1 = '97fbe3a8e3a76d90fd8268922c5493586fb023f6'; Size = 890 },
        @{ Path = 'assets/lunar/cosmetics/models/gek/pets/general/lunana/lunana.geo.json'; Sha1 = '5e5183a1fc428d806d4c88ce95621d3d0e781451'; Size = 18250 },
        @{ Path = 'assets/lunar/cosmetics/models/gek/pets/general/lunana/lunana.anim.json'; Sha1 = '26eb8906a4d54809e236cfb1143525f03c1c472f'; Size = 9865 }
    )
    foreach ($asset in $assets) { Install-VerifiedAsset $asset.Path $asset.Sha1 $asset.Size }

    & (Join-Path $targetRoot 'apply.ps1')
    $settings = Get-Content -LiteralPath $settingsPath -Raw | ConvertFrom-Json
    $agentJar = Join-Path $targetRoot 'agent\lunar-unlock.jar'
    $agentArgument = "-javaagent:`"$agentJar`""
    $normalizedJvmArgs = ([string]$settings.settings.jvmArgs).Replace('"', '')
    if ($normalizedJvmArgs -notmatch [regex]::Escape("-javaagent:$agentJar")) {
        throw 'The Java agent argument is missing from launcher settings after apply.'
    }

    $statePath = Join-Path $targetRoot '.install-state.json'
    $null = Backup-IfPresent $statePath
    $state = [ordered]@{
        installRoot = $installRoot
        clientVersion = $clientVersion
        updatedUtc = (Get-Date).ToUniversalTime().ToString('o')
    }
    [System.IO.File]::WriteAllText($statePath, ($state | ConvertTo-Json -Depth 5) + [Environment]::NewLine, [System.Text.UTF8Encoding]::new($false))

    if ($changes.Count -gt 0) {
        $entryTime = (Get-Date).ToUniversalTime().ToString('s') + 'Z'
        $entry = "`n## $entryTime - all-in-one installer`n`n" + ($changes -join "`n`n") + "`n"
        $changesPath = Join-Path $targetRoot 'CHANGES.md'
        $null = Backup-IfPresent $changesPath
        Add-Content -LiteralPath $changesPath -Encoding UTF8 -Value $entry
    }

    Write-Host ''
    Write-Host 'Patch setup completed.' -ForegroundColor Green
    Write-Host "Install: $installRoot"
    Write-Host "Patch:   $targetRoot"
    Write-Host "Agent:   $agentArgument"
    Write-Host "Log:     $targetRoot\agent.log"
    Write-Host 'Launch Lunar Client normally to load the updated agent.'
} catch {
    Write-Host ''
    Write-Host "SETUP FAILED: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host 'No Lunar executable or game jar was modified.'
    exit 1
}
