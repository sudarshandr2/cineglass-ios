<#
.SYNOPSIS
    Local Windows build & wireless deploy pipeline for CineGlass.

.DESCRIPTION
    Compiles every CineGlass Metal shader with the Windows Metal Developer Tools
    (metal.exe / metallib.exe) into build\metal\default.metallib, syncs the repo
    into a persistent WSL2 ext4 directory, builds a local .ipa and signs it with
    zsign using your own .p12 certificate + .mobileprovision profile, copies it to
    build\local-ipa\CineGlass-local.ipa, publishes/refreshes the native iOS Safari
    OTA package under build\ota\ over Tailscale HTTPS and prints the live
    https://<tailscale-fqdn>/ URL (unless -SkipOTA), then (unless -SkipDeploy)
    installs it wirelessly with pymobiledevice3.

    Certificate signing is REQUIRED: when no certificate/profile is found the
    script aborts instead of silently falling back to `xtool --sign` (free
    personal team, capped at 3 installed apps per device and missing kernel
    memory entitlements). Pass -AllowFreeTeamFallback to opt in explicitly.

    This script NEVER touches project.yml, XcodeGen, .github/workflows, or app
    Swift/Metal sources. Xcode CI remains owned by project.yml.

.PARAMETER Configuration
    SwiftPM build configuration: Release (default) or Debug.

.PARAMETER Distro
    Optional WSL distro name override. When omitted, every installed distro is
    probed as user `lovely` and the first one with a logged-in xtool + darwin
    Swift SDK is selected.

.PARAMETER P12Path
    Optional path to a .p12 signing certificate (Windows path). When provided
    together with -ProvisionPath, the unsigned .ipa is built with xtool and then
    signed with zsign in WSL using the supplied certificate + provisioning
    profile. Falls back to the CINEGLASS_P12_PATH environment variable (Process
    scope first, then User scope).

.PARAMETER ProvisionPath
    Optional path to a .mobileprovision profile (Windows path). Required when
    -P12Path is supplied. Falls back to CINEGLASS_PROVISION_PATH (Process scope
    first, then User scope).

.PARAMETER P12Password
    Password for the .p12 (never logged or printed). Falls back to the env var
    CINEGLASS_P12_PASSWORD (Process scope first, then User scope).

.PARAMETER AllowFreeTeamFallback
    Explicit opt-in to the free personal iCloud-team signing fallback
    (`xtool dev build --sign --ipa`) when no certificate/profile is configured.
    Without this switch and without a certificate, the script aborts with an
    error instead of silently using the free-team profile (3-app device cap,
    no kernel memory entitlements).

.PARAMETER SkipDeploy
    Build (and sign) the .ipa only; skip the pymobiledevice3 wireless install.

.PARAMETER SkipOTA
    Skip publishing/refreshing the native iOS Safari OTA package under build\ota\
    over Tailscale HTTPS. OTA publishing is enabled by default and never changes
    signing behavior.

.PARAMETER Clean
    Wipe the WSL build cache (~/cineglass-local-build/.build) before building.

.NOTES
    Windows PowerShell 5.1 compatible. Run from anywhere:
      .\scripts\build-local-windows.ps1 -Configuration Release -SkipDeploy
    Signing uses your own .p12 + .mobileprovision via zsign (parameters or
    CINEGLASS_P12_* env vars in Process or User scope). Without a certificate
    the script aborts unless -AllowFreeTeamFallback is passed explicitly.
#>
[CmdletBinding()]
param(
    [ValidateSet('Release', 'Debug')]
    [string]$Configuration = 'Release',

    [string]$Distro,

    [string]$P12Path,

    [string]$ProvisionPath,

    [string]$P12Password,

    [switch]$AllowFreeTeamFallback,

    [switch]$SkipDeploy,

    [switch]$SkipOTA,

    [switch]$Clean
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$WslUser = 'lovely'
$WslBuildDirName = 'cineglass-local-build'

# Optional certificate/credential inputs come only from parameters or env vars.
# Never hardcode paths or passwords here, and never write the password to logs.
# Environment variables are read from the Process scope first and then the User
# scope, so values set with [Environment]::SetEnvironmentVariable(..., 'User')
# are picked up even in a shell whose process environment predates them.
function Get-CineGlassCredentialEnv {
    param(
        [Parameter(Mandatory = $true)][string]$Name
    )

    $value = [Environment]::GetEnvironmentVariable($Name, 'Process')
    if ([string]::IsNullOrWhiteSpace($value)) {
        $value = [Environment]::GetEnvironmentVariable($Name, 'User')
    }
    if ([string]::IsNullOrWhiteSpace($value)) {
        return $null
    }
    return $value
}

if (-not $PSBoundParameters.ContainsKey('P12Path')) {
    $P12Path = Get-CineGlassCredentialEnv 'CINEGLASS_P12_PATH'
}
if (-not $PSBoundParameters.ContainsKey('ProvisionPath')) {
    $ProvisionPath = Get-CineGlassCredentialEnv 'CINEGLASS_PROVISION_PATH'
}
if (-not $PSBoundParameters.ContainsKey('P12Password')) {
    $P12Password = Get-CineGlassCredentialEnv 'CINEGLASS_P12_PASSWORD'
    if ($null -eq $P12Password) {
        $P12Password = [Environment]::GetEnvironmentVariable('CINEGLASS_P12_PASSWORD', 'Process')
    }
}

$UseZSign = $false
if ($P12Path -or $ProvisionPath) {
    if (-not $P12Path -or -not $ProvisionPath) {
        throw "-P12Path and -ProvisionPath must be provided together (or set CINEGLASS_P12_PATH and CINEGLASS_PROVISION_PATH)."
    }
    if (-not (Test-Path -LiteralPath $P12Path -PathType Leaf)) {
        throw "Certificate not found: $P12Path"
    }
    if (-not (Test-Path -LiteralPath $ProvisionPath -PathType Leaf)) {
        throw "Provisioning profile not found: $ProvisionPath"
    }
    $P12Path = (Resolve-Path -LiteralPath $P12Path).Path
    $ProvisionPath = (Resolve-Path -LiteralPath $ProvisionPath).Path
    if ($null -eq $P12Password) {
        $P12Password = ''
    }
    $UseZSign = $true
}

if (-not $UseZSign) {
    if (-not $AllowFreeTeamFallback) {
        throw @'
No signing certificate / provisioning profile configured.

Refusing to silently fall back to "xtool --sign" (free personal iCloud team):
free-team profiles are capped at 3 installed apps per device and omit the
kernel memory / virtual-address entitlements (increased-memory-limit).

Provide your certificate + profile either as parameters:
  -P12Path '<path-to-cert.p12>' -ProvisionPath '<path-to-profile.mobileprovision>' [-P12Password '<password>']
or via environment variables (Process or User scope):
  CINEGLASS_P12_PATH, CINEGLASS_PROVISION_PATH, CINEGLASS_P12_PASSWORD

If you really want the free-team fallback, re-run with -AllowFreeTeamFallback.
'@
    }
    Write-Warning "No signing certificate/profile found; -AllowFreeTeamFallback is set - building with the free-team xtool --sign fallback (3-app device cap, no kernel memory entitlements)."
}

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

function ConvertTo-WindowsArgument {
    param([AllowEmptyString()][string]$Value)

    if ($Value.Length -eq 0) { return '""' }
    if ($Value -notmatch '[\s"]') { return $Value }

    # Standard Windows command-line quoting (CommandLineToArgvW rules).
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('"')
    $backslashes = 0
    foreach ($ch in $Value.ToCharArray()) {
        if ($ch -eq '\') {
            $backslashes++
            continue
        }
        if ($ch -eq '"') {
            [void]$sb.Append('\', ($backslashes * 2 + 1))
            [void]$sb.Append('"')
            $backslashes = 0
            continue
        }
        if ($backslashes -gt 0) {
            [void]$sb.Append('\', $backslashes)
            $backslashes = 0
        }
        [void]$sb.Append($ch)
    }
    if ($backslashes -gt 0) {
        [void]$sb.Append('\', ($backslashes * 2))
    }
    [void]$sb.Append('"')
    return $sb.ToString()
}

function Invoke-Native {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string[]]$Arguments = @(),
        [switch]$AllowFailure,
        [switch]$RedirectStdin,
        [string]$StandardInputText = ''
    )

    # PowerShell 5.1 does not correctly quote space-containing arguments from an
    # array splat, so invoke through ProcessStartInfo with explicit Windows quoting.
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FilePath
    $psi.Arguments = (($Arguments | ForEach-Object { ConvertTo-WindowsArgument $_ }) -join ' ')
    $psi.WorkingDirectory = $RepoRoot
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardInput = [bool]$RedirectStdin
    $psi.CreateNoWindow = $true

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    [void]$proc.Start()
    if ($RedirectStdin) {
        # Pass secrets (e.g. the P12 password) over stdin only - never argv/logs.
        $proc.StandardInput.Write($StandardInputText)
        $proc.StandardInput.Close()
    }
    $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
    $stderrTask = $proc.StandardError.ReadToEndAsync()
    $proc.WaitForExit()
    $stdout = $stdoutTask.Result
    $stderr = $stderrTask.Result
    $code = $proc.ExitCode
    $proc.Dispose()

    $lines = @()
    if ($stdout) {
        $lines += @($stdout -split "`r?`n" | Where-Object { $_ -ne '' })
    }
    if ($stderr) {
        $lines += @($stderr -split "`r?`n" | Where-Object { $_ -ne '' })
    }

    if (-not $AllowFailure -and $code -ne 0) {
        throw "Command failed (exit $code): $FilePath $($Arguments -join ' ')`n$($lines -join "`n")"
    }

    return [pscustomobject]@{
        ExitCode = $code
        Output   = $lines
    }
}

function ConvertTo-WslPath {
    param([Parameter(Mandatory = $true)][string]$WindowsPath)

    $full = [System.IO.Path]::GetFullPath($WindowsPath)
    $drive = $full.Substring(0, 1).ToLowerInvariant()
    $rest = $full.Substring(2).Replace('\', '/')
    return "/mnt/$drive$rest"
}

function ConvertTo-BashSingleQuoted {
    param([Parameter(Mandatory = $true)][string]$Value)
    return "'" + $Value.Replace("'", "'\''") + "'"
}

function Invoke-WslBash {
    param(
        [Parameter(Mandatory = $true)][string]$DistroName,
        [Parameter(Mandatory = $true)][string]$ScriptText,
        [switch]$AllowFailure
    )

    $bytes = [System.Text.Encoding]::UTF8.GetBytes($ScriptText)
    $b64 = [Convert]::ToBase64String($bytes)
    $bashCommand = "echo $b64 | base64 -d | bash"
    return Invoke-Native -FilePath 'wsl.exe' -Arguments @(
        '-d', $DistroName, '-u', $WslUser, '--', 'bash', '-c', $bashCommand
    ) -AllowFailure:$AllowFailure
}

function Get-WslDistroNames {
    $result = Invoke-Native -FilePath 'wsl.exe' -Arguments @('-l', '-q') -AllowFailure
    $text = ($result.Output -join "`n")
    $text = $text.Replace([string][char]0, '').Replace([string][char]0xFEFF, '')
    $names = @()
    foreach ($line in ($text -split "`r?`n")) {
        $name = $line.Trim()
        if ($name.Length -gt 0) {
            $names += $name
        }
    }
    return $names
}

function New-BashPrologue {
    return @'
export PATH="$HOME/.local/share/swiftly/bin:$PATH"
if [ -f "$HOME/.local/share/swiftly/env.sh" ]; then
  . "$HOME/.local/share/swiftly/env.sh"
fi
export PATH="$HOME/.local/share/swiftly/bin:$PATH"
'@
}

# ---------------------------------------------------------------------------
# 1. Locate Metal Developer Tools (metal.exe + metallib.exe)
# ---------------------------------------------------------------------------

$metalRoot = 'C:\Program Files\Metal Developer Tools'
$metalCandidates = @()
if (Test-Path $metalRoot) {
    $metalCandidates += (Join-Path $metalRoot 'bin')
    $metalCandidates += (Join-Path $metalRoot 'ios\bin')
    $metalSubdir = Join-Path $metalRoot 'metal'
    if (Test-Path $metalSubdir) {
        Get-ChildItem -Path $metalSubdir -Directory -ErrorAction SilentlyContinue | ForEach-Object {
            $metalCandidates += (Join-Path $_.FullName 'bin')
        }
    }
}

$metalExe = $null
$metallibExe = $null
foreach ($dir in $metalCandidates) {
    $candidateMetal = Join-Path $dir 'metal.exe'
    $candidateMetallib = Join-Path $dir 'metallib.exe'
    if ((Test-Path $candidateMetal) -and (Test-Path $candidateMetallib)) {
        $metalExe = $candidateMetal
        $metallibExe = $candidateMetallib
        break
    }
}

if (-not $metalExe) {
    throw @"
Metal Developer Tools not found. Expected metal.exe and metallib.exe under:
  $metalRoot\bin
  $metalRoot\ios\bin
  $metalRoot\metal\<version>\bin
Install 'Metal Developer Tools' for Windows and re-run this script.
"@
}

Write-Host "==> Metal toolchain"
Write-Host "    metal.exe:    $metalExe"
Write-Host "    metallib.exe: $metallibExe"

# ---------------------------------------------------------------------------
# 2. Compile all Metal shaders -> build\metal\air\*.air -> default.metallib
# ---------------------------------------------------------------------------

$projectYmlPath = Join-Path $RepoRoot 'project.yml'
if (-not (Test-Path $projectYmlPath)) {
    throw "project.yml not found at $projectYmlPath"
}
$projectYml = Get-Content -Path $projectYmlPath -Raw -Encoding UTF8
if ($projectYml -match 'IPHONEOS_DEPLOYMENT_TARGET:\s*"?([0-9]+(?:\.[0-9]+)*)"?') {
    $iosDeploymentTarget = $Matches[1]
}
elseif ($projectYml -match 'deploymentTarget:\s*"?iOS:\s*"?([0-9]+(?:\.[0-9]+)*)"?') {
    $iosDeploymentTarget = $Matches[1]
}
else {
    throw "Could not determine iOS deployment target from project.yml (IPHONEOS_DEPLOYMENT_TARGET)."
}
$metalTarget = "air64-apple-ios$iosDeploymentTarget"

Write-Host "==> Compiling Metal shaders for $metalTarget"

$sourcesDir = Join-Path $RepoRoot 'Sources'
$shaderFiles = @(Get-ChildItem -Path $sourcesDir -Recurse -Filter *.metal -File | Sort-Object FullName)
if ($shaderFiles.Count -eq 0) {
    throw "No .metal shader files found under $sourcesDir"
}

$includeDirs = @(
    Get-ChildItem -Path $sourcesDir -Recurse -Filter *.h -File |
        ForEach-Object { $_.DirectoryName } |
        Sort-Object -Unique
)

$metalOutDir = Join-Path $RepoRoot 'build\metal'
$airDir = Join-Path $metalOutDir 'air'
if (Test-Path $airDir) {
    Remove-Item -Path $airDir -Recurse -Force
}
New-Item -ItemType Directory -Force -Path $airDir | Out-Null

$repoPrefix = $RepoRoot.TrimEnd('\') + '\'
foreach ($shader in $shaderFiles) {
    $airName = [System.IO.Path]::GetFileNameWithoutExtension($shader.Name) + '.air'
    $airPath = Join-Path $airDir $airName

    # The Windows Metal port mishandles quoted absolute paths containing spaces
    # (e.g. "D:\codex 2\..."), so invoke with WorkingDirectory = repo root and
    # repo-relative paths (which never contain spaces).
    $shaderRel = $shader.FullName.Substring($repoPrefix.Length)
    $airRel = $airPath.Substring($repoPrefix.Length)

    # -ffast-math mirrors project.yml MTL_FAST_MATH: YES.
    # The two -Wno flags silence host-environment-only diagnostics from the Windows
    # port (no Darwin SDKSettings.json / Windows sysroot) while -Werror keeps every
    # real shader warning fatal.
    $metalArgs = @(
        '-target', $metalTarget,
        '-ffast-math',
        '-Wno-darwin-sdk-settings',
        '-Wno-incompatible-sysroot',
        '-Werror'
    )
    foreach ($inc in $includeDirs) {
        $metalArgs += @('-I', $inc.Substring($repoPrefix.Length))
    }
    $metalArgs += @('-c', $shaderRel, '-o', $airRel)

    $compile = Invoke-Native -FilePath $metalExe -Arguments $metalArgs -AllowFailure
    $compileText = ($compile.Output -join "`n")
    if ($compile.ExitCode -ne 0 -or $compileText -match '(?i)\b(warning|error):') {
        throw "Metal compile failed for $($shader.FullName):`n$compileText"
    }
    if (-not (Test-Path $airPath)) {
        throw "Metal compiler produced no AIR output for $($shader.FullName)"
    }
    Write-Host ("    [OK] {0} -> {1}" -f $shader.Name, $airName)
}

$metallibPath = Join-Path $metalOutDir 'default.metallib'
if (Test-Path $metallibPath) {
    Remove-Item -Path $metallibPath -Force
}
$airFiles = @(Get-ChildItem -Path $airDir -Filter *.air -File | Sort-Object Name | ForEach-Object { $_.FullName })
if ($airFiles.Count -ne $shaderFiles.Count) {
    throw "Expected $($shaderFiles.Count) .air files but found $($airFiles.Count)."
}

Write-Host "==> Linking $($airFiles.Count) AIR files -> default.metallib"
$metallibRel = $metallibPath.Substring($repoPrefix.Length)
$linkArgs = @('-o', $metallibRel) + @($airFiles | ForEach-Object { $_.Substring($repoPrefix.Length) })
$link = Invoke-Native -FilePath $metallibExe -Arguments $linkArgs -AllowFailure
$linkText = ($link.Output -join "`n")
if ($link.ExitCode -ne 0 -or $linkText -match '(?i)\b(warning|error):') {
    throw "metallib link failed:`n$linkText"
}
if (-not (Test-Path $metallibPath)) {
    throw "metallib.exe produced no output at $metallibPath"
}
$metallibInfo = Get-Item -Path $metallibPath
Write-Host ("    [OK] default.metallib ({0:N0} bytes, {1} shaders, 0 warnings)" -f $metallibInfo.Length, $shaderFiles.Count)

# ---------------------------------------------------------------------------
# 3. Detect (or validate) the WSL2 distro with xtool auth + darwin Swift SDK
# ---------------------------------------------------------------------------

Write-Host "==> Detecting WSL2 distro (user '$WslUser')"

$allDistros = @(Get-WslDistroNames)
if ($allDistros.Count -eq 0) {
    throw "No WSL distros found. Install a WSL2 distro with xtool + the darwin Swift SDK."
}

$probeBody = @'

command -v xtool >/dev/null 2>&1 || { echo "missing xtool"; exit 21; }
command -v swift >/dev/null 2>&1 || { echo "missing swift"; exit 22; }
if ! xtool auth status 2>&1 | grep -q "Logged in"; then
  echo "xtool not logged in"
  exit 23
fi
if ! swift sdk list 2>&1 | grep -qw "darwin"; then
  echo "darwin Swift SDK not installed"
  exit 24
fi
echo "READY"
'@
$probeScript = (New-BashPrologue) + $probeBody

$selectedDistro = $null
$candidateDistros = @()
if ($Distro) {
    $match = $allDistros | Where-Object { $_ -ieq $Distro } | Select-Object -First 1
    if (-not $match) {
        throw "Requested distro '$Distro' was not found. Installed distros: $($allDistros -join ', ')"
    }
    $candidateDistros = @($match)
}
else {
    $candidateDistros = $allDistros
}

foreach ($name in $candidateDistros) {
    $probe = Invoke-WslBash -DistroName $name -ScriptText $probeScript -AllowFailure
    $probeOut = ($probe.Output -join ' ').
        Replace([string][char]0, '').
        Replace([string][char]0xFEFF, '').
        Trim()
    if ($probe.ExitCode -eq 0 -and $probeOut -match 'READY') {
        $selectedDistro = $name
        Write-Host "    [OK] ${name} (user ${WslUser}: xtool logged in, darwin SDK present)"
        break
    }
    Write-Host "    [--] ${name}: $probeOut"
}

if (-not $selectedDistro) {
    throw @"
Could not find a WSL distro where user '$WslUser' has both a logged-in xtool and the darwin Swift SDK.
Tried: $($candidateDistros -join ', ')
Fix inside WSL (as $WslUser): 'xtool auth login' and 'swift sdk install <darwin artifact bundle>'.
"@
}

# ---------------------------------------------------------------------------
# 4-5. Clean (optional), rsync into WSL, build + sign .ipa, copy back
# ---------------------------------------------------------------------------

$wslRepoSource = (ConvertTo-WslPath $RepoRoot).TrimEnd('/') + '/'
$localIpaDir = Join-Path $RepoRoot 'build\local-ipa'
$localIpaPath = Join-Path $localIpaDir 'CineGlass-local.ipa'
$wslIpaTarget = ConvertTo-WslPath $localIpaPath
New-Item -ItemType Directory -Force -Path $localIpaDir | Out-Null

if ($Clean) {
    Write-Host "==> Cleaning WSL .build cache (~/$WslBuildDirName/.build)"
    $cleanScript = (New-BashPrologue) + @"

rm -rf "`$HOME/$WslBuildDirName/.build"
echo "CLEANED"
"@
    $cleanResult = Invoke-WslBash -DistroName $selectedDistro -ScriptText $cleanScript
    if (($cleanResult.Output -join "`n") -notmatch 'CLEANED') {
        throw "Failed to clean WSL build cache."
    }
}

$configLower = $Configuration.ToLowerInvariant()
$repoSourceQuoted = ConvertTo-BashSingleQuoted $wslRepoSource
$wslIpaTargetQuoted = ConvertTo-BashSingleQuoted $wslIpaTarget

if ($UseZSign) {
    $xtoolBlock = @'
echo "Building UNSIGNED IPA with xtool (-c __CONFIG__ --ipa) ..."
rm -f "$DEST/xtool/CineGlass.ipa"
xtool dev build -c __CONFIG__ --ipa
'@.Replace('__CONFIG__', $configLower)

    $copyBackBlock = @'
IPA_SRC="$DEST/xtool/CineGlass.ipa"
if [ ! -f "$IPA_SRC" ]; then
  echo "Expected unsigned IPA not found: $IPA_SRC" >&2
  exit 31
fi
echo "UNSIGNED_IPA_READY"
'@
}
else {
    $xtoolBlock = @'
echo "Building + signing with xtool (-c __CONFIG__ --sign --ipa) ..."
# xtool may ask to confirm revoking old free-team dev certificates on the very
# first signed build; auto-confirm only when stdin is not an interactive TTY.
# (Process substitution keeps pipefail happy: yes dying of SIGPIPE after xtool
# finishes must not fail the build.)
if [ -t 0 ]; then
  xtool dev build -c __CONFIG__ --sign --ipa
else
  xtool dev build -c __CONFIG__ --sign --ipa < <(yes)
fi
'@.Replace('__CONFIG__', $configLower)

    $copyBackBlock = @'
IPA_SRC="$DEST/xtool/CineGlass.ipa"
if [ ! -f "$IPA_SRC" ]; then
  echo "Expected IPA not found: $IPA_SRC" >&2
  exit 31
fi
mkdir -p "$(dirname __TARGET__)"
cp "$IPA_SRC" __TARGET__
echo "IPA_COPIED"
'@.Replace('__TARGET__', $wslIpaTargetQuoted)
}

$syncTemplate = @'
set -euo pipefail

DEST="$HOME/__BUILD_DIR__"
mkdir -p "$DEST"

echo "Syncing sources into $DEST ..."
rsync -a --delete \
  --include '/build/' \
  --include '/build/metal/' \
  --include '/build/metal/default.metallib' \
  --exclude '/build/*' \
  --exclude '/.git/' \
  --exclude '/build/signed-ipa/' \
  --exclude '/build/local-ipa/' \
  --exclude '/.build/' \
  --exclude '/.xtool-tmp/' \
  --exclude '/xtool/' \
  --exclude '/DerivedData/' \
  --exclude '/.pytest_cache/' \
  --exclude '__pycache__/' \
  --exclude '*.xcarchive' \
  __REPO_SOURCE__ "$DEST/"

cd "$DEST"
__XTOOL_BLOCK__
__COPY_BACK_BLOCK__
'@

$syncAndBuildScript = (New-BashPrologue) + "`n" + $syncTemplate.
    Replace('__BUILD_DIR__', $WslBuildDirName).
    Replace('__REPO_SOURCE__', $repoSourceQuoted).
    Replace('__XTOOL_BLOCK__', $xtoolBlock).
    Replace('__COPY_BACK_BLOCK__', $copyBackBlock)

if ($UseZSign) {
    Write-Host "==> WSL2 xtool unsigned build ($Configuration, distro: $selectedDistro)"
}
else {
    Write-Host "==> WSL2 xtool FREE-TEAM fallback build + sign (-AllowFreeTeamFallback, $Configuration, distro: $selectedDistro)"
}
$buildResult = Invoke-Native -FilePath 'wsl.exe' -Arguments @(
    '-d', $selectedDistro, '-u', $WslUser, '--', 'bash', '-c',
    ("echo " + [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($syncAndBuildScript)) + " | base64 -d | bash")
) -AllowFailure

$buildOutput = $buildResult.Output
foreach ($line in $buildOutput) {
    Write-Host "    $line"
}
if ($buildResult.ExitCode -ne 0) {
    throw "xtool build failed (exit $($buildResult.ExitCode)). See output above."
}

if ($UseZSign) {
    $zsignTemplate = @'
set -euo pipefail
trap 'rm -f /tmp/.cineglass-zsign-run.sh' EXIT

echo "Signing unsigned IPA with zsign ..."
if ! command -v zsign >/dev/null 2>&1; then
  echo "zsign not found on PATH for WSL user $(whoami). Install zsign (required for certificate signing) or re-run with -AllowFreeTeamFallback to use the free-team xtool --sign fallback." >&2
  exit 41
fi

# P12 password arrives on stdin only (never in argv, logs, or error output).
IFS= read -r ZSIGN_PASSWORD || true

DEST="$HOME/__BUILD_DIR__"
UNSIGNED_IPA="$DEST/xtool/CineGlass.ipa"
SIGNED_IPA="$DEST/xtool/CineGlass-zsigned.ipa"
ENT_DIR="$DEST/build/local-sign"
ENT_PATH="$ENT_DIR/entitlements.plist"
mkdir -p "$ENT_DIR"
rm -f "$SIGNED_IPA"

P12_WSL="$(wslpath -u __P12_WIN__)"
PROV_WSL="$(wslpath -u __PROV_WIN__)"
[ -f "$P12_WSL" ] || { echo "P12 not found from WSL: $P12_WSL" >&2; exit 42; }
[ -f "$PROV_WSL" ] || { echo "Provisioning profile not found from WSL: $PROV_WSL" >&2; exit 43; }
[ -f "$UNSIGNED_IPA" ] || { echo "Unsigned IPA not found: $UNSIGNED_IPA" >&2; exit 44; }

PROFILE_REPORT="$(python3 - "$PROV_WSL" "$ENT_PATH" <<'PY'
import plistlib
import re
import subprocess
import sys

prov_path, ent_path = sys.argv[1], sys.argv[2]
res = subprocess.run(
    ["openssl", "smime", "-verify", "-noverify", "-inform", "DER", "-in", prov_path],
    stdout=subprocess.PIPE,
    stderr=subprocess.DEVNULL,
)
data = res.stdout
start = data.find(b"<?xml")
if start < 0:
    sys.exit("Unable to decode provisioning profile CMS payload")
plist = plistlib.loads(data[start:])
ents = plist.get("Entitlements", {})
teams = plist.get("TeamIdentifier") or []
team = teams[0] if teams else ents.get("com.apple.developer.team-identifier")
app_id = ents.get("application-identifier")
if not team or not app_id:
    sys.exit("Provisioning profile missing application-identifier/TeamIdentifier")
prefix = team + "."
if not app_id.startswith(prefix):
    sys.exit(f"Unexpected application-identifier {app_id!r} for team {team}")
suffix = app_id[len(prefix):]
local_bundle = "com.cineglass.local"
if "*" in suffix:
    pattern = "^" + re.escape(suffix).replace(r"\*", ".*") + "$"
    bundle_id = local_bundle if re.match(pattern, local_bundle) else suffix.replace("*", "cineglass")
else:
    bundle_id = suffix
final_app_id = team + "." + bundle_id
if ents.get("com.apple.developer.kernel.increased-memory-limit") is not True:
    sys.exit("Provisioning profile does not grant com.apple.developer.kernel.increased-memory-limit")
out_ents = {
    "application-identifier": final_app_id,
    "com.apple.developer.team-identifier": team,
    "get-task-allow": bool(ents.get("get-task-allow", False)),
    "keychain-access-groups": ents.get("keychain-access-groups", [team + ".*"]),
    "com.apple.developer.kernel.increased-memory-limit": True,
}
has_eva = ents.get("com.apple.developer.kernel.extended-virtual-addressing") is True
if has_eva:
    out_ents["com.apple.developer.kernel.extended-virtual-addressing"] = True
with open(ent_path, "wb") as fh:
    plistlib.dump(out_ents, fh, fmt=plistlib.FMT_XML)
print("PROFILE_APP_ID=" + final_app_id)
print("PROFILE_BUNDLE_ID=" + bundle_id)
print("PROFILE_TEAM_ID=" + team)
print("PROFILE_GET_TASK_ALLOW=" + ("1" if out_ents["get-task-allow"] else "0"))
print("PROFILE_HAS_INCREASED_MEMORY_LIMIT=1")
print("PROFILE_HAS_EXTENDED_VIRTUAL_ADDRESSING=" + ("1" if has_eva else "0"))
print("PROFILE_EXPIRATION=" + str(plist.get("ExpirationDate", "")))
PY
)"
printf '%s\n' "$PROFILE_REPORT"
BUNDLE_ID="$(printf '%s\n' "$PROFILE_REPORT" | sed -n 's/^PROFILE_BUNDLE_ID=//p')"
if [ -z "$BUNDLE_ID" ]; then
  echo "Failed to determine target bundle id from provisioning profile" >&2
  exit 45
fi

echo "Running zsign (bundle id: $BUNDLE_ID) ..."
zsign -k "$P12_WSL" -p "$ZSIGN_PASSWORD" -m "$PROV_WSL" -e "$ENT_PATH" -b "$BUNDLE_ID" -o "$SIGNED_IPA" "$UNSIGNED_IPA"

echo "Verifying signed IPA ..."
python3 - "$SIGNED_IPA" "$BUNDLE_ID" "$PROV_WSL" <<'PY'
import plistlib
import struct
import sys
import zipfile

ipa_path, expected_bundle, prov_path = sys.argv[1], sys.argv[2], sys.argv[3]
app_dir = "Payload/CineGlass.app/"
z = zipfile.ZipFile(ipa_path)
names = z.namelist()
if app_dir + "Info.plist" not in names:
    sys.exit("Signed IPA missing Payload/CineGlass.app/Info.plist")
info = plistlib.loads(z.read(app_dir + "Info.plist"))
actual_bundle = info.get("CFBundleIdentifier")
if actual_bundle != expected_bundle:
    sys.exit(f"Bundle ID mismatch: Info.plist={actual_bundle!r} expected={expected_bundle!r}")
if app_dir + "embedded.mobileprovision" not in names:
    sys.exit("Signed IPA missing embedded.mobileprovision")
if z.read(app_dir + "embedded.mobileprovision") != open(prov_path, "rb").read():
    sys.exit("embedded.mobileprovision does not match source provisioning profile")
exe_name = info.get("CFBundleExecutable")
if not exe_name or app_dir + exe_name not in names:
    sys.exit("Signed IPA missing app executable")
macho = z.read(app_dir + exe_name)


def slices(buf):
    if struct.unpack(">I", buf[:4])[0] == 0xCAFEBABE:
        n = struct.unpack(">I", buf[4:8])[0]
        out = []
        for i in range(n):
            off, size = struct.unpack(">II", buf[8 + i * 20 + 8:8 + i * 20 + 16])
            out.append(buf[off:off + size])
        return out
    return [buf]


def entitlements(sl):
    magic = struct.unpack("<I", sl[:4])[0]
    if magic not in (0xFEEDFACF, 0xFEEDFACE):
        return None
    is64 = magic == 0xFEEDFACF
    ncmds = struct.unpack("<I", sl[16:20])[0]
    off = 32 if is64 else 28
    sig_off = sig_size = None
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack("<II", sl[off:off + 8])
        if cmd == 0x1D:
            sig_off, sig_size = struct.unpack("<II", sl[off + 8:off + 16])
        off += cmdsize
    if sig_off is None:
        return None
    sb = sl[sig_off:sig_off + sig_size]
    count = struct.unpack(">I", sb[8:12])[0]
    for i in range(count):
        btype, boff = struct.unpack(">II", sb[12 + i * 8:12 + i * 8 + 8])
        bmagic, blen = struct.unpack(">II", sb[boff:boff + 8])
        if bmagic == 0xFADE7171:
            return plistlib.loads(sb[boff + 8:boff + blen])
    return None


found = None
for sl in slices(macho):
    ent = entitlements(sl)
    if ent:
        found = ent
        break
if found is None:
    sys.exit("No code-signature entitlements blob found in signed executable")
if found.get("com.apple.developer.kernel.increased-memory-limit") is not True:
    sys.exit("Signed entitlements missing com.apple.developer.kernel.increased-memory-limit")
app_id = found.get("application-identifier", "")
if not app_id.endswith("." + expected_bundle):
    sys.exit(f"application-identifier {app_id!r} does not match bundle {expected_bundle!r}")
print("SIGNED_BUNDLE_ID=" + actual_bundle)
print("SIGNED_APP_ID=" + app_id)
print("SIGNED_ENTITLEMENT_INCREASED_MEMORY_LIMIT=1")
print("SIGNED_ENTITLEMENT_EXTENDED_VA=" + ("1" if found.get("com.apple.developer.kernel.extended-virtual-addressing") is True else "0"))
print("EMBEDDED_PROFILE_MATCHES_SOURCE=1")
PY

mkdir -p "$(dirname __SIGNED_TARGET__)"
cp "$SIGNED_IPA" __SIGNED_TARGET__
echo "IPA_SIGNED_AND_COPIED"
'@

    $zsignScript = (New-BashPrologue) + "`n" + $zsignTemplate.
        Replace('__BUILD_DIR__', $WslBuildDirName).
        Replace('__P12_WIN__', (ConvertTo-BashSingleQuoted $P12Path)).
        Replace('__PROV_WIN__', (ConvertTo-BashSingleQuoted $ProvisionPath)).
        Replace('__SIGNED_TARGET__', (ConvertTo-BashSingleQuoted $wslIpaTarget))

    Write-Host "==> zsign signing in WSL (cert: $(Split-Path -Leaf $P12Path), profile: $(Split-Path -Leaf $ProvisionPath))"
    # Decode the script to a temp file and `exec bash <file>` so that stdin stays
    # free for the P12 password (piping the script into `bash` would consume
    # stdin for the script itself). The wrapper deliberately contains NO `$`
    # characters: wsl.exe expands `$var` in its Windows command-line arguments
    # before Linux sees them.
    $zsignB64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($zsignScript))
    $zsignCommand = 'rm -f /tmp/.cineglass-zsign-run.sh; echo ' + $zsignB64 + ' | base64 -d > /tmp/.cineglass-zsign-run.sh && exec bash /tmp/.cineglass-zsign-run.sh'
    $zsignResult = Invoke-Native -FilePath 'wsl.exe' -Arguments @(
        '-d', $selectedDistro, '-u', $WslUser, '--', 'bash', '-c', $zsignCommand
    ) -AllowFailure -RedirectStdin -StandardInputText ("$P12Password`n")

    foreach ($line in $zsignResult.Output) {
        Write-Host "    $line"
    }
    if ($zsignResult.ExitCode -ne 0) {
        throw "zsign signing failed (exit $($zsignResult.ExitCode)). See output above."
    }
    $zsignText = ($zsignResult.Output -join "`n")
    if ($zsignText -notmatch 'IPA_SIGNED_AND_COPIED' -or $zsignText -notmatch 'SIGNED_ENTITLEMENT_INCREASED_MEMORY_LIMIT=1') {
        throw "zsign verification did not confirm the required signed entitlements (see output above)."
    }
}

if (-not (Test-Path -LiteralPath $localIpaPath)) {
    throw "Build reported success but $localIpaPath is missing."
}

$ipaInfo = Get-Item -Path $localIpaPath
$ipaHash = (Get-FileHash -Path $localIpaPath -Algorithm SHA256).Hash

Write-Host ""
Write-Host "==> Local IPA ready"
Write-Host ("    Path:    {0}" -f $localIpaPath)
Write-Host ("    Size:    {0:N0} bytes ({1:N2} MB)" -f $ipaInfo.Length, ($ipaInfo.Length / 1MB))
Write-Host ("    SHA-256: {0}" -f $ipaHash)

# ---------------------------------------------------------------------------
# 5b. Publish native iOS Safari OTA over Tailscale HTTPS (unless -SkipOTA)
# ---------------------------------------------------------------------------

$otaScript = Join-Path $PSScriptRoot 'publish-ota-windows.ps1'
$otaInstallLine = $null
if ($SkipOTA) {
    Write-Host ""
    Write-Host "==> Skipping OTA publish (-SkipOTA)."
}
elseif (-not (Test-Path -LiteralPath $otaScript -PathType Leaf)) {
    Write-Warning "OTA publisher script not found at $otaScript; skipping OTA publish."
}
else {
    Write-Host ""
    Write-Host "==> Publishing native iOS Safari OTA over Tailscale HTTPS"
    try {
        $otaLines = @(& $otaScript -IpaPath $localIpaPath *>&1 | ForEach-Object { "$_" })
        foreach ($line in $otaLines) {
            Write-Host $line
        }
        $otaMatch = @($otaLines | Where-Object { $_ -match '^OTA Install \(iPhone Safari\):\s*\S+' } | Select-Object -Last 1)
        if ($otaMatch.Count -gt 0) {
            $otaInstallLine = $otaMatch[0]
        }
    }
    catch {
        Write-Warning "OTA publish failed (signed IPA build is still valid): $($_.Exception.Message)"
    }
}

# ---------------------------------------------------------------------------
# 6. Wireless deploy via pymobiledevice3 (unless -SkipDeploy)
# ---------------------------------------------------------------------------

$relativeIpa = 'build\local-ipa\CineGlass-local.ipa'
if ($SkipDeploy) {
    Write-Host ""
    Write-Host "==> Skipping deploy (-SkipDeploy)."
}
else {
    Write-Host ""
    Write-Host "==> Installing wirelessly (pymobiledevice3 apps install --mobdev2)"
    $pymob = Get-Command 'pymobiledevice3' -ErrorAction SilentlyContinue
    if (-not $pymob) {
        Write-Host ''
        Write-Host "pymobiledevice3 was not found on PATH. Install it (pip install pymobiledevice3) and run:"
        Write-Host "  pymobiledevice3 apps install --mobdev2 `"$relativeIpa`""
        throw "pymobiledevice3 not found on PATH."
    }
    $deploy = Invoke-Native -FilePath $pymob.Source -Arguments @('apps', 'install', '--mobdev2', $localIpaPath) -AllowFailure
    foreach ($line in $deploy.Output) {
        Write-Host "    $line"
    }
    if ($deploy.ExitCode -ne 0) {
        Write-Host "Wireless install failed. Make sure the iPhone is paired on the same network (Wi-Fi + Lockdown) and retry:"
        Write-Host "  pymobiledevice3 apps install --mobdev2 `"$relativeIpa`""
        throw "pymobiledevice3 install failed (exit $($deploy.ExitCode))."
    }
    Write-Host "    [OK] Installed on device."
}

Write-Host ""
Write-Host "Done."
if ($otaInstallLine) {
    Write-Host ("  {0}" -f $otaInstallLine)
}
elseif (-not $SkipOTA) {
    Write-Host "  OTA URL unavailable (see OTA warnings above). Enable Tailscale / HTTPS Certificates once at https://login.tailscale.com/admin/dns, then re-run scripts\publish-ota-windows.ps1."
}
Write-Host "Manual USB / USB-over-Wi-Fi fallback:"
Write-Host ("  pymobiledevice3 apps install --mobdev2 `"{0}`"" -f $relativeIpa)
