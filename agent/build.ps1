$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$agentRoot = $PSScriptRoot
$projectRoot = Split-Path -Parent $agentRoot
$sourceFile = Join-Path $agentRoot 'src\lunarunlock\UnlockAgent.java'
$agentJar = Join-Path $agentRoot 'lunar-unlock.jar'
$gameJar = Join-Path $env:USERPROFILE '.lunarclient\offline\multiver\lunar.jar'
$buildId = (Get-Date).ToUniversalTime().ToString('yyyyMMddTHHmmssfffffffZ')
$stage = Join-Path $agentRoot "build-$buildId"
$classes = Join-Path $stage 'classes'
$asmDir = Join-Path $stage 'asm'
$candidateJar = Join-Path $stage 'lunar-unlock.jar'
$manifest = Join-Path $stage 'MANIFEST.MF'

function Backup-IfPresent([string]$path) {
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    $installRoot = Split-Path -Parent $projectRoot
    $clientExe = Join-Path $installRoot 'Lunar Client.exe'
    $version = ''
    if (Test-Path -LiteralPath $clientExe) { $version = [string](Get-Item -LiteralPath $clientExe).VersionInfo.FileVersion }
    if (!$version) {
        $statePath = Join-Path $projectRoot '.install-state.json'
        if (Test-Path -LiteralPath $statePath) {
            try { $version = [string](Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json).clientVersion } catch { $version = '' }
        }
    }
    $suffix = if ($version) { '-' + ($version -replace '[^A-Za-z0-9.-]', '_') } else { '' }
    $backup = "$path.bak$suffix"
    if (!(Test-Path -LiteralPath $backup)) { Copy-Item -LiteralPath $path -Destination $backup }
    return $backup
}

if (!(Test-Path -LiteralPath $sourceFile)) { throw "Agent source missing: $sourceFile" }
if (!(Test-Path -LiteralPath $gameJar)) { throw "Launch Lunar once to download the target game jar: $gameJar" }

$javac = $null
$jarExe = $null
if ($env:JAVA_HOME) {
    $candidateJavac = Join-Path $env:JAVA_HOME 'bin\javac.exe'
    $candidateJar = Join-Path $env:JAVA_HOME 'bin\jar.exe'
    if (Test-Path -LiteralPath $candidateJavac) { $javac = $candidateJavac }
    if (Test-Path -LiteralPath $candidateJar) { $jarExe = $candidateJar }
}
if (!$javac -and $env:ProgramFiles) {
    $javaFolders = Join-Path $env:ProgramFiles 'Java'
    if (Test-Path -LiteralPath $javaFolders) {
        foreach ($folder in (Get-ChildItem -LiteralPath $javaFolders -Directory -Filter 'jdk*' -ErrorAction SilentlyContinue | Sort-Object Name -Descending)) {
            $candidateJavac = Join-Path $folder.FullName 'bin\javac.exe'
            $candidateJarExe = Join-Path $folder.FullName 'bin\jar.exe'
            if ((Test-Path -LiteralPath $candidateJavac) -and (Test-Path -LiteralPath $candidateJarExe)) {
                $javac = $candidateJavac
                $jarExe = $candidateJarExe
                break
            }
        }
    }
}
if (!$javac) {
    $javacCommand = Get-Command javac.exe -ErrorAction SilentlyContinue
    if ($javacCommand) { $javac = $javacCommand.Source }
}
if (!$jarExe) {
    $jarCommand = Get-Command jar.exe -ErrorAction SilentlyContinue
    if ($jarCommand) { $jarExe = $jarCommand.Source }
}
if ($javac -and !$jarExe) {
    $siblingJar = Join-Path (Split-Path -Parent $javac) 'jar.exe'
    if (Test-Path -LiteralPath $siblingJar) { $jarExe = $siblingJar }
}
if (!$javac -or !$jarExe) { throw 'Java 17 javac/jar were not found. Set JAVA_HOME or add them to PATH.' }

$asm = $null
$gradleAsm = Join-Path $env:USERPROFILE '.gradle\caches\modules-2\files-2.1\org.ow2.asm\asm\9.6'
if (Test-Path -LiteralPath $gradleAsm) {
    $cached = Get-ChildItem -LiteralPath $gradleAsm -Recurse -Filter 'asm-9.6.jar' -File | Select-Object -First 1
    if ($cached) { $asm = $cached.FullName }
}
if (!$asm) {
    $tools = Join-Path $env:LOCALAPPDATA 'lunar-unlock-build-tools'
    New-Item -ItemType Directory -Force -Path $tools | Out-Null
    $asm = Join-Path $tools 'asm-9.6.jar'
    if (!(Test-Path -LiteralPath $asm)) {
        $temporary = "$asm.tmp-$buildId"
        try {
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            Invoke-WebRequest -UseBasicParsing -Uri 'https://repo.maven.apache.org/maven2/org/ow2/asm/asm/9.6/asm-9.6.jar' -OutFile $temporary
            if (!(Test-Path -LiteralPath $temporary) -or (Get-Item $temporary).Length -lt 50000) { throw 'Downloaded ASM jar is missing or unexpectedly small.' }
            Move-Item -LiteralPath $temporary -Destination $asm
        } finally {
            if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force }
        }
    }
}

New-Item -ItemType Directory -Force -Path $classes,$asmDir | Out-Null
& $javac -cp "$asm;$gameJar" -d $classes $sourceFile
if ($LASTEXITCODE -ne 0) { throw 'javac failed.' }

Push-Location $asmDir
try {
    & $jarExe xf $asm
    if ($LASTEXITCODE -ne 0) { throw 'Failed to extract ASM classes.' }
} finally {
    Pop-Location
}
Copy-Item -LiteralPath (Join-Path $asmDir 'org') -Destination $classes -Recurse -Force

@'
Manifest-Version: 1.0
Premain-Class: lunarunlock.UnlockAgent
Agent-Class: lunarunlock.UnlockAgent
Can-Redefine-Classes: true
Can-Retransform-Classes: true
'@ | Set-Content -LiteralPath $manifest -Encoding ASCII

Push-Location $classes
try {
    & $jarExe cfm $candidateJar $manifest .
    if ($LASTEXITCODE -ne 0) { throw 'Failed to package agent jar.' }
} finally {
    Pop-Location
}

$backup = Backup-IfPresent $agentJar
Copy-Item -LiteralPath $candidateJar -Destination $agentJar -Force
Write-Output "Built agent: $agentJar"
Write-Output "Backup: $backup"
Write-Output "SHA-256: $((Get-FileHash $agentJar -Algorithm SHA256).Hash.ToLowerInvariant())"
