# Lunar cosmetic local patch

## Installers

`install-patch.cmd` is the standalone installer. It embeds the PowerShell installer and the required patch files, including the prebuilt agent jar.

`install-patch.ps1` is a source installer. It requires the other project files: `apply.ps1`, `revert.ps1`, `agent/lunar-unlock.jar`, `agent/build.ps1`, and the agent source/test files where rebuild or test operations are needed.

## Install

Close Lunar Client completely, then double-click `install-patch.cmd`.

The installer:

- Locates `Lunar Client.exe`.
- Copies the patch into `<Lunar install folder>/lunar-unlock`.
- Uses the current Windows user's `%USERPROFILE%\.lunarclient` settings and JIT cache.
- Downloads and SHA-1-verifies the JIT assets.
- Adds the quoted Java-agent argument to launcher JVM settings.
- Does not modify `Lunar Client.exe`, `lunar.jar`, or `app.asar`.

## Revert

Close Lunar Client, open PowerShell, and run:

```powershell
& '<Lunar install folder>\lunar-unlock\revert.ps1'
```

## Build `agent/lunar-unlock.jar`

### Requirements

- Java 17 JDK with `javac.exe` and `jar.exe`.
- Lunar Client 3.8.11-ow or an already reconfirmed compatible class layout.
- Lunar launched once so this game jar exists:

```text
%USERPROFILE%\.lunarclient\offline\multiver\lunar.jar
```

### Automatic build

From the project root, run:

```powershell
& .\agent\build.ps1
```

The script can find Java through `JAVA_HOME`, `PATH`, or `C:\Program Files\Java`, then builds the agent and replaces `agent/lunar-unlock.jar`. It downloads ASM 9.6 if it is not cached locally.

### Manual build

Set `JAVA_HOME` to the Java 17 JDK, if needed:

```powershell
$env:JAVA_HOME = 'C:\Program Files\Java\jdk-17'
$env:PATH = "$env:JAVA_HOME\bin;$env:PATH"
```

Compile the agent source against the cached Lunar jar and ASM 9.6:

```powershell
$asm = '<path-to-asm-9.6.jar>'
$gameJar = "$env:USERPROFILE\.lunarclient\offline\multiver\lunar.jar"
New-Item -ItemType Directory -Force '.\agent\build\classes' | Out-Null
& javac.exe -cp "$asm;$gameJar" -d '.\agent\build\classes' '.\agent\src\lunarunlock\UnlockAgent.java'
```

Unpack ASM, copy its `org` directory into the classes directory, create the agent manifest, and package the jar:

```powershell
New-Item -ItemType Directory -Force '.\agent\build\asm' | Out-Null
Push-Location '.\agent\build\asm'
& jar.exe xf $asm
Pop-Location
Copy-Item -Recurse -Force '.\agent\build\asm\org' '.\agent\build\classes\org'

@'
Manifest-Version: 1.0
Premain-Class: lunarunlock.UnlockAgent
Agent-Class: lunarunlock.UnlockAgent
Can-Redefine-Classes: true
Can-Retransform-Classes: true
'@ | Set-Content -Encoding ASCII '.\agent\MANIFEST.MF'

Push-Location '.\agent\build\classes'
& jar.exe cfm '..\lunar-unlock.jar' '..\MANIFEST.MF' .
Pop-Location
```

Verify the jar hash:

```powershell
Get-FileHash '.\agent\lunar-unlock.jar' -Algorithm SHA256
```

### Test

Compile and run the supplied smoke test:

```powershell
$gameJar = "$env:USERPROFILE\.lunarclient\offline\multiver\lunar.jar"
$agentJar = (Resolve-Path '.\agent\lunar-unlock.jar').Path
New-Item -ItemType Directory -Force '.\agent\test\build' | Out-Null
& javac.exe -cp $gameJar -d '.\agent\test\build' '.\agent\test\TestAgent.java'
& java.exe "-javaagent:$agentJar" -cp "$gameJar;.\agent\test\build" TestAgent
```

The test must report all tested ownership getters and backing fields as `true`.