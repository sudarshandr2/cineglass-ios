<#
.SYNOPSIS
    Idempotent native iOS Safari OTA (itms-services) publisher over Tailscale HTTPS.

.DESCRIPTION
    Publishes a signed CineGlass .ipa for native iOS Safari OTA installation:
      1. Computes the IPA SHA-256 and derives a 12-char cache-busting token (?v=<hash>).
      2. Reads CFBundleIdentifier / CFBundleShortVersionString / CFBundleVersion /
         CFBundleDisplayName from Payload/*.app/Info.plist inside the IPA via Python
         plistlib + zipfile (handles XML and binary plists).
      3. Resolves this PC's Tailscale HTTPS FQDN from `tailscale status --json`
         (Self.DNSName, trailing dot stripped).
      4. Writes build\ota\CineGlass-local.ipa, build\ota\manifest.plist and
         build\ota\index.html.
      5. Exposes build\ota\ over Tailscale HTTPS idempotently:
         - prefers native `tailscale serve --bg "<build\ota>"` (handles Range +
           Content-Length natively for iOS appstored), and
         - falls back to a single managed local HTTP server on 127.0.0.1:8787
           (Range-capable, zero duplicate processes) + `tailscale serve --bg 8787`
           when native directory serving is unavailable (e.g. non-admin Windows).
      6. Verifies https://<fqdn>/manifest.plist?v=<hash> returns HTTP 200 and prints
         the clickable URL: OTA Install (iPhone Safari): https://<fqdn>/

    Graceful failure: if Tailscale is offline or Tailscale HTTPS Certificates have
    not been enabled yet, build\ota\ is still generated and a clear warning is
    emitted instead of failing the signed IPA build.

.PARAMETER IpaPath
    Path to the signed IPA. Defaults to build\local-ipa\CineGlass-local.ipa.

.PARAMETER OtaDir
    Output directory for the OTA package. Defaults to build\ota.

.NOTES
    Windows PowerShell 5.1 compatible. Local-only; never touches CI/XcodeGen.
#>
[CmdletBinding()]
param(
    [string]$IpaPath,

    [string]$OtaDir
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path

if (-not $PSBoundParameters.ContainsKey('IpaPath') -or [string]::IsNullOrWhiteSpace($IpaPath)) {
    $IpaPath = 'build\local-ipa\CineGlass-local.ipa'
}
if (-not $PSBoundParameters.ContainsKey('OtaDir') -or [string]::IsNullOrWhiteSpace($OtaDir)) {
    $OtaDir = 'build\ota'
}

if (-not [System.IO.Path]::IsPathRooted($IpaPath)) {
    $IpaPath = Join-Path $RepoRoot $IpaPath
}
if (-not [System.IO.Path]::IsPathRooted($OtaDir)) {
    $OtaDir = Join-Path $RepoRoot $OtaDir
}
$IpaPath = [System.IO.Path]::GetFullPath($IpaPath)
$OtaDir = [System.IO.Path]::GetFullPath($OtaDir).TrimEnd('\')

if (-not (Test-Path -LiteralPath $IpaPath -PathType Leaf)) {
    throw "Signed IPA not found: $IpaPath"
}

$IpaFileName = 'CineGlass-local.ipa'
$OtaPort = 8787
$OtaProxyTarget = "http://127.0.0.1:$OtaPort"
$OtaProxyUrl = "http://127.0.0.1:$OtaPort"

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

function ConvertTo-WindowsArgument {
    param([AllowEmptyString()][string]$Value)

    if ($Value.Length -eq 0) { return '""' }
    if ($Value -notmatch '[\s"]') { return $Value }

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
        [switch]$AllowFailure
    )

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FilePath
    $psi.Arguments = (($Arguments | ForEach-Object { ConvertTo-WindowsArgument $_ }) -join ' ')
    $psi.WorkingDirectory = $RepoRoot
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    [void]$proc.Start()
    $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
    $stderrTask = $proc.StandardError.ReadToEndAsync()
    $proc.WaitForExit()
    $stdout = $stdoutTask.Result
    $stderr = $stderrTask.Result
    $code = $proc.ExitCode
    $proc.Dispose()

    $outLines = @()
    if ($stdout) { $outLines += @($stdout -split "`r?`n" | Where-Object { $_ -ne '' }) }
    $errLines = @()
    if ($stderr) { $errLines += @($stderr -split "`r?`n" | Where-Object { $_ -ne '' }) }

    $allLines = $outLines + $errLines
    if (-not $AllowFailure -and $code -ne 0) {
        throw "Command failed (exit $code): $FilePath $($Arguments -join ' ')`n$($allLines -join "`n")"
    }

    return [pscustomobject]@{
        ExitCode = $code
        Output   = $allLines
        StdOut   = $outLines
        StdErr   = $errLines
    }
}

function Write-TextAtomic {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Content
    )

    $tmp = "$Path.tmp"
    [System.IO.File]::WriteAllText($tmp, $Content, (New-Object System.Text.UTF8Encoding($false)))
    if (Test-Path -LiteralPath $Path) {
        Remove-Item -LiteralPath $Path -Force
    }
    [System.IO.File]::Move($tmp, $Path)
}

function Get-LocalHttpBody {
    param([Parameter(Mandatory = $true)][string]$Url)

    try {
        $req = [System.Net.HttpWebRequest]::Create($Url)
        $req.Timeout = 2000
        $req.ReadWriteTimeout = 2000
        $req.Proxy = $null
        $req.KeepAlive = $false
        $resp = $req.GetResponse()
        try {
            $reader = New-Object System.IO.StreamReader($resp.GetResponseStream())
            try {
                return $reader.ReadToEnd()
            }
            finally {
                $reader.Close()
            }
        }
        finally {
            $resp.Close()
        }
    }
    catch {
        return $null
    }
}

function Get-OtaServerHealth {
    $body = Get-LocalHttpBody -Url "$OtaProxyUrl/__ota_health"
    if (-not $body) { return $null }
    try {
        $obj = $body | ConvertFrom-Json
    }
    catch {
        return $null
    }
    if ($null -eq $obj) { return $null }
    $serviceProp = $obj.PSObject.Properties['service']
    if (-not $serviceProp -or [string]$serviceProp.Value -ne 'cineglass-ota') { return $null }
    return $obj
}

function Test-OtaRootMatch {
    param([Parameter(Mandatory = $true)]$Health)

    $rootProp = $Health.PSObject.Properties['root']
    if (-not $rootProp -or -not $rootProp.Value) { return $false }
    $a = ([string]$rootProp.Value).TrimEnd('\', '/').Replace('/', '\').ToLowerInvariant()
    $b = $OtaDir.TrimEnd('\', '/').Replace('/', '\').ToLowerInvariant()
    return ($a -eq $b)
}

function Get-PortListenerProcessId {
    param([Parameter(Mandatory = $true)][int]$Port)

    try {
        $conns = @(Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction Stop)
        if ($conns.Count -gt 0) {
            return [int]($conns[0].OwningProcess)
        }
    }
    catch {
        return $null
    }
    return $null
}

function Stop-ManagedOtaServer {
    $pidFile = Join-Path $RepoRoot "build\ota-http-server.pid"
    if (-not (Test-Path -LiteralPath $pidFile)) { return }
    $text = Get-Content -LiteralPath $pidFile -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($text -and $text.Trim() -match '^\d+$') {
        $procId = [int]$text.Trim()
        $proc = Get-CimInstance Win32_Process -Filter "ProcessId=$procId" -ErrorAction SilentlyContinue
        if ($proc -and $proc.CommandLine -and $proc.CommandLine -like '*ota-http-server.py*') {
            Stop-Process -Id $procId -Force -ErrorAction SilentlyContinue
        }
    }
    Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
}

function Test-ServeProxyActive {
    param(
        [Parameter(Mandatory = $true)][string]$TailscaleExe,
        [Parameter(Mandatory = $true)][string]$FqdnName,
        [Parameter(Mandatory = $true)][string]$Target
    )

    $res = Invoke-Native -FilePath $TailscaleExe -Arguments @('serve', 'status', '--json') -AllowFailure
    if ($res.ExitCode -ne 0) { return $false }
    $jsonText = ($res.StdOut -join "`n").Trim()
    if (-not $jsonText) { return $false }
    try {
        $cfg = $jsonText | ConvertFrom-Json
    }
    catch {
        return $false
    }
    $webProp = $cfg.PSObject.Properties['Web']
    if (-not $webProp -or -not $webProp.Value) { return $false }
    $hostProp = $webProp.Value.PSObject.Properties["${FqdnName}:443"]
    if (-not $hostProp -or -not $hostProp.Value) { return $false }
    $handlersProp = $hostProp.Value.PSObject.Properties['Handlers']
    if (-not $handlersProp -or -not $handlersProp.Value) { return $false }
    $rootProp = $handlersProp.Value.PSObject.Properties['/']
    if (-not $rootProp -or -not $rootProp.Value) { return $false }
    $proxyProp = $rootProp.Value.PSObject.Properties['Proxy']
    if (-not $proxyProp -or -not $proxyProp.Value) { return $false }
    return ([string]$proxyProp.Value.TrimEnd('/') -ieq $Target.TrimEnd('/'))
}

# ---------------------------------------------------------------------------
# 1. Python, SHA-256, and IPA metadata
# ---------------------------------------------------------------------------

$pythonCmd = Get-Command python -ErrorAction SilentlyContinue
if (-not $pythonCmd) {
    throw "Python was not found on PATH. Python 3 is required to read Info.plist and write manifest.plist."
}
$pythonExe = $pythonCmd.Source

$ipaHash = (Get-FileHash -LiteralPath $IpaPath -Algorithm SHA256).Hash.ToLowerInvariant()
$shortHash = $ipaHash.Substring(0, 12)

New-Item -ItemType Directory -Force -Path $OtaDir | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $RepoRoot 'build') | Out-Null

$destIpaPath = Join-Path $OtaDir $IpaFileName
if (-not [string]::Equals($IpaPath, $destIpaPath, [System.StringComparison]::OrdinalIgnoreCase)) {
    $tmpIpa = "$destIpaPath.tmp"
    [System.IO.File]::Copy($IpaPath, $tmpIpa, $true)
    if (Test-Path -LiteralPath $destIpaPath) {
        Remove-Item -LiteralPath $destIpaPath -Force
    }
    [System.IO.File]::Move($tmpIpa, $destIpaPath)
}
$ipaLength = (Get-Item -LiteralPath $destIpaPath).Length

# ---------------------------------------------------------------------------
# 2. Resolve Tailscale FQDN (graceful when offline)
# ---------------------------------------------------------------------------

$tsCmd = Get-Command tailscale -ErrorAction SilentlyContinue
$tsExe = $null
if ($tsCmd) { $tsExe = $tsCmd.Source }

$fqdn = $null
$tsOnline = $false
$tsBackendState = 'unavailable'

if ($tsExe) {
    $statusRes = Invoke-Native -FilePath $tsExe -Arguments @('status', '--json') -AllowFailure
    $statusText = ($statusRes.StdOut -join "`n").Trim()
    if ($statusText) {
        try {
            $status = $statusText | ConvertFrom-Json
        }
        catch {
            $status = $null
        }
        if ($status) {
            $stateProp = $status.PSObject.Properties['BackendState']
            if ($stateProp -and $stateProp.Value) { $tsBackendState = [string]$stateProp.Value }
            $selfProp = $status.PSObject.Properties['Self']
            if ($selfProp -and $selfProp.Value) {
                $dnsProp = $selfProp.Value.PSObject.Properties['DNSName']
                if ($dnsProp -and $dnsProp.Value) {
                    $candidate = ([string]$dnsProp.Value).Trim().TrimEnd('.')
                    if ($candidate) { $fqdn = $candidate }
                }
            }
            $tsOnline = ($tsBackendState -eq 'Running')
        }
    }
}

if (-not $fqdn) {
    $fallbackHost = $env:COMPUTERNAME.ToLowerInvariant()
    $fqdn = "$fallbackHost.tailnet.ts.net"
    Write-Warning "Could not resolve Tailscale FQDN from 'tailscale status --json'. Using placeholder '$fqdn' for generated URLs; re-run once Tailscale is online."
}

$ipaUrl = "https://$fqdn/$IpaFileName`?v=$shortHash"
$manifestBaseUrl = "https://$fqdn/manifest.plist"
$manifestUrl = "$manifestBaseUrl`?v=$shortHash"
$landingUrl = "https://$fqdn/"

# ---------------------------------------------------------------------------
# 3. Read Info.plist + write manifest.plist via Python plistlib/zipfile
# ---------------------------------------------------------------------------

$manifestPath = Join-Path $OtaDir 'manifest.plist'
$metaScriptPath = Join-Path $env:TEMP ("cineglass-ota-meta-" + [guid]::NewGuid().ToString('N') + '.py')
$metaScript = @'
import json
import os
import plistlib
import sys
import zipfile

ipa_path, manifest_path, ipa_url = sys.argv[1], sys.argv[2], sys.argv[3]

with zipfile.ZipFile(ipa_path) as zf:
    candidates = []
    for name in zf.namelist():
        parts = name.split("/")
        if len(parts) == 3 and parts[0] == "Payload" and parts[1].endswith(".app") and parts[2] == "Info.plist":
            candidates.append(name)
    if not candidates:
        sys.exit("IPA is missing Payload/*.app/Info.plist")
    info = plistlib.loads(zf.read(sorted(candidates)[0]))

bundle_id = info.get("CFBundleIdentifier")
if not bundle_id:
    sys.exit("Info.plist missing CFBundleIdentifier")
short_version = str(info.get("CFBundleShortVersionString") or "")
build_version = str(info.get("CFBundleVersion") or "")
display_name = info.get("CFBundleDisplayName") or info.get("CFBundleName") or "CineGlass"
manifest_bundle_version = build_version or short_version
if not manifest_bundle_version:
    sys.exit("Info.plist missing both CFBundleVersion and CFBundleShortVersionString")

manifest = {
    "items": [
        {
            "assets": [
                {
                    "kind": "software-package",
                    "url": ipa_url,
                }
            ],
            "metadata": {
                "bundle-identifier": str(bundle_id),
                "bundle-version": manifest_bundle_version,
                "kind": "software",
                "title": str(display_name),
            },
        }
    ]
}

with open(manifest_path, "wb") as fh:
    plistlib.dump(manifest, fh, fmt=plistlib.FMT_XML, sort_keys=False)

print(json.dumps({
    "bundle_identifier": str(bundle_id),
    "short_version": short_version,
    "build_version": build_version,
    "display_name": str(display_name),
    "manifest_bundle_version": manifest_bundle_version,
}))
'@
[System.IO.File]::WriteAllText($metaScriptPath, $metaScript, (New-Object System.Text.UTF8Encoding($false)))

$tmpManifestPath = Join-Path $OtaDir '.manifest.plist.tmp'
if (Test-Path -LiteralPath $tmpManifestPath) {
    Remove-Item -LiteralPath $tmpManifestPath -Force
}

try {
    $metaRes = Invoke-Native -FilePath $pythonExe -Arguments @($metaScriptPath, $IpaPath, $tmpManifestPath, $ipaUrl) -AllowFailure
    if ($metaRes.ExitCode -ne 0) {
        throw "Failed to read IPA Info.plist / write manifest.plist:`n$(($metaRes.Output) -join "`n")"
    }
    $metaLine = @($metaRes.StdOut | Where-Object { $_ -match '^\s*\{' } | Select-Object -Last 1)
    if ($metaLine.Count -eq 0) {
        throw "Metadata extraction produced no JSON output.`n$(($metaRes.Output) -join "`n")"
    }
    $meta = $metaLine[0] | ConvertFrom-Json
}
finally {
    if (Test-Path -LiteralPath $metaScriptPath) {
        Remove-Item -LiteralPath $metaScriptPath -Force -ErrorAction SilentlyContinue
    }
}

if (-not (Test-Path -LiteralPath $tmpManifestPath -PathType Leaf)) {
    throw "manifest.plist was not generated at $tmpManifestPath"
}
if (Test-Path -LiteralPath $manifestPath) {
    Remove-Item -LiteralPath $manifestPath -Force
}
[System.IO.File]::Move($tmpManifestPath, $manifestPath)

# ---------------------------------------------------------------------------
# 4. Generate dark mobile index.html
# ---------------------------------------------------------------------------

$appNameHtml = [System.Net.WebUtility]::HtmlEncode([string]$meta.display_name)
$shortVersionHtml = [System.Net.WebUtility]::HtmlEncode([string]$meta.short_version)
$buildVersionHtml = [System.Net.WebUtility]::HtmlEncode([string]$meta.build_version)
$bundleIdHtml = [System.Net.WebUtility]::HtmlEncode([string]$meta.bundle_identifier)
$buildTime = Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz'
$buildTimeHtml = [System.Net.WebUtility]::HtmlEncode($buildTime)
$shortHashHtml = [System.Net.WebUtility]::HtmlEncode($shortHash)

$itmsUrl = "itms-services://?action=download-manifest&url=" + [System.Uri]::EscapeDataString($manifestUrl)
$itmsUrlHtml = [System.Net.WebUtility]::HtmlEncode($itmsUrl)

$indexTemplate = @'
<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
  <meta http-equiv="Cache-Control" content="no-store, no-cache, must-revalidate">
  <meta name="apple-mobile-web-app-capable" content="yes">
  <meta name="apple-mobile-web-app-status-bar-style" content="black-translucent">
  <title>Install __APP_NAME__</title>
  <style>
    :root { color-scheme: dark; }
    * { box-sizing: border-box; }
    body {
      margin: 0;
      min-height: 100vh;
      min-height: 100dvh;
      display: flex;
      align-items: center;
      justify-content: center;
      padding: calc(24px + env(safe-area-inset-top)) 20px calc(28px + env(safe-area-inset-bottom));
      background: #09090B;
      color: #F5F5F7;
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", sans-serif;
      -webkit-font-smoothing: antialiased;
    }
    main { width: 100%; max-width: 440px; text-align: center; }
    .badge {
      display: inline-block;
      margin-bottom: 18px;
      padding: 6px 12px;
      border-radius: 999px;
      border: 1px solid rgba(245, 166, 35, 0.45);
      color: #F5A623;
      font-size: 12px;
      font-weight: 600;
      letter-spacing: 0.08em;
      text-transform: uppercase;
    }
    h1 { margin: 0 0 8px; font-size: 32px; line-height: 1.1; letter-spacing: -0.02em; }
    .version { margin: 0 0 26px; color: #A1A1AA; font-size: 15px; }
    a.install {
      display: flex;
      align-items: center;
      justify-content: center;
      width: 100%;
      min-height: 64px;
      padding: 18px 24px;
      border-radius: 18px;
      background: #F5A623;
      color: #09090B;
      font-size: 21px;
      font-weight: 700;
      text-decoration: none;
      box-shadow: 0 14px 34px rgba(245, 166, 35, 0.28);
      -webkit-tap-highlight-color: transparent;
    }
    a.install:active { transform: scale(0.98); }
    .hint { margin: 14px 0 0; color: #A1A1AA; font-size: 13px; line-height: 1.45; }
    dl {
      margin: 30px 0 0;
      padding: 18px 20px;
      border: 1px solid #27272A;
      border-radius: 16px;
      background: #111114;
      text-align: left;
    }
    dl div { display: flex; justify-content: space-between; gap: 16px; padding: 7px 0; }
    dt { color: #A1A1AA; font-size: 13px; }
    dd {
      margin: 0;
      font-family: ui-monospace, "SF Mono", Menlo, monospace;
      font-size: 13px;
      font-variant-numeric: tabular-nums;
      text-align: right;
      word-break: break-all;
    }
  </style>
</head>
<body>
  <main>
    <span class="badge">iOS OTA Install</span>
    <h1>__APP_NAME__</h1>
    <p class="version">Version __SHORT_VERSION__ (build __BUILD_VERSION__)</p>
    <a class="install" href="__ITMS_URL__">Install __APP_NAME__</a>
    <p class="hint">Opens in Safari. Tap <strong>Install</strong> when prompted.</p>
    <dl>
      <div><dt>Bundle ID</dt><dd>__BUNDLE_ID__</dd></div>
      <div><dt>Built</dt><dd>__BUILD_TIME__</dd></div>
      <div><dt>SHA-256</dt><dd>__SHORT_HASH__</dd></div>
    </dl>
  </main>
</body>
</html>
'@

$indexHtml = $indexTemplate.
    Replace('__APP_NAME__', $appNameHtml).
    Replace('__SHORT_VERSION__', $shortVersionHtml).
    Replace('__BUILD_VERSION__', $buildVersionHtml).
    Replace('__BUNDLE_ID__', $bundleIdHtml).
    Replace('__BUILD_TIME__', $buildTimeHtml).
    Replace('__SHORT_HASH__', $shortHashHtml).
    Replace('__ITMS_URL__', $itmsUrlHtml)

$indexPath = Join-Path $OtaDir 'index.html'
Write-TextAtomic -Path $indexPath -Content $indexHtml

# ---------------------------------------------------------------------------
# 5. Expose build\ota\ over Tailscale HTTPS idempotently
# ---------------------------------------------------------------------------

$serveMode = 'none'
$serveDetail = ''
$serveWarning = $null
$verified = $false

if (-not $tsExe) {
    $serveWarning = "Tailscale CLI ('tailscale') was not found on PATH. OTA files were written to $OtaDir but cannot be exposed over Tailscale HTTPS."
}
elseif (-not $tsOnline) {
    $serveWarning = "Tailscale is offline (BackendState=$tsBackendState). OTA files were written to $OtaDir but not published. Start Tailscale and re-run this script."
}
else {
    # Prefer native directory serving: tailscale serve --bg "<abs build\ota>"
    $nativeServe = Invoke-Native -FilePath $tsExe -Arguments @('serve', '--bg', $OtaDir) -AllowFailure
    if ($nativeServe.ExitCode -eq 0) {
        $serveMode = 'native'
        $serveDetail = "tailscale serve --bg `"$OtaDir`""
        # Stop any previously managed fallback HTTP server; no longer needed.
        Stop-ManagedOtaServer
    }
    else {
        $nativeError = (($nativeServe.Output) -join ' ').Trim()
        Write-Host "    [--] Native tailscale directory serve unavailable; using local HTTP proxy fallback on $OtaProxyUrl."
        if ($nativeError) {
            Write-Host "         ($nativeError)"
        }

        # Fallback: one idempotent local Range-capable HTTP server on 127.0.0.1:8787.
        $localServerOk = $false
        $existingHealth = Get-OtaServerHealth
        if ($existingHealth -and (Test-OtaRootMatch -Health $existingHealth)) {
            $localServerOk = $true
            $existingPidProp = $existingHealth.PSObject.Properties['pid']
            $existingPid = if ($existingPidProp) { $existingPidProp.Value } else { '?' }
            Write-Host "    [OK] Reusing existing OTA HTTP server on $OtaProxyUrl (PID $existingPid)."
        }
        else {
            $ownerProcessId = Get-PortListenerProcessId -Port $OtaPort
            if ($null -ne $ownerProcessId -and $ownerProcessId -gt 0) {
                $ownerProc = Get-CimInstance Win32_Process -Filter "ProcessId=$ownerProcessId" -ErrorAction SilentlyContinue
                $ownerCmd = ''
                if ($ownerProc -and $ownerProc.CommandLine) { $ownerCmd = [string]$ownerProc.CommandLine }
                $isLegacyOtaServer = ($ownerCmd -match '-m\s+http\.server\s+8787(?:\s|$)')
                $isManagedOtaServer = ($ownerCmd -like '*ota-http-server.py*')
                if ($isLegacyOtaServer -or $isManagedOtaServer) {
                    Write-Host "    [--] Replacing existing port $OtaPort listener (PID $ownerProcessId) with managed Range-capable OTA server."
                    Stop-Process -Id $ownerProcessId -Force -ErrorAction SilentlyContinue
                    for ($i = 0; $i -lt 25; $i++) {
                        if ($null -eq (Get-PortListenerProcessId -Port $OtaPort)) { break }
                        Start-Sleep -Milliseconds 120
                    }
                }
                else {
                    $serveWarning = "Port $OtaPort is already in use by PID $ownerProcessId ($ownerCmd). OTA files were written to $OtaDir but could not be exposed locally."
                }
            }

            if (-not $serveWarning) {
                $serverScriptPath = Join-Path $RepoRoot 'build\ota-http-server.py'
                $pidFile = Join-Path $RepoRoot 'build\ota-http-server.pid'
                $serverCode = @'
import argparse
import http.server
import json
import mimetypes
import os
import re
import socketserver
import sys
import urllib.parse

parser = argparse.ArgumentParser()
parser.add_argument("--root", required=True)
parser.add_argument("--port", type=int, default=8787)
parser.add_argument("--pid-file", required=True)
args = parser.parse_args()

ROOT = os.path.realpath(args.root)
CONTENT_TYPES = {
    ".ipa": "application/x-itunes-ipa",
    ".plist": "application/xml",
    ".html": "text/html; charset=utf-8",
    ".htm": "text/html; charset=utf-8",
}


class OtaHandler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *a):
        pass

    def _serve(self, head_only):
        parsed = urllib.parse.urlsplit(self.path)
        if parsed.path == "/__ota_health":
            body = json.dumps({
                "service": "cineglass-ota",
                "root": ROOT,
                "pid": os.getpid(),
            }).encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            if not head_only:
                self.wfile.write(body)
            return

        rel = urllib.parse.unquote(parsed.path)
        if rel.endswith("/"):
            rel += "index.html"
        rel = rel.lstrip("/")
        target = os.path.realpath(os.path.join(ROOT, rel))
        if not (target == ROOT or target.startswith(ROOT + os.sep)) or not os.path.isfile(target):
            self.send_error(404, "Not Found")
            return

        size = os.path.getsize(target)
        ext = os.path.splitext(target)[1].lower()
        ctype = CONTENT_TYPES.get(ext) or mimetypes.guess_type(target)[0] or "application/octet-stream"
        last_modified = self.date_time_string(int(os.path.getmtime(target)))

        if size == 0:
            self.send_response(200)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", "0")
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Last-Modified", last_modified)
            self.send_header("Cache-Control", "no-store, no-cache, must-revalidate")
            self.end_headers()
            return

        start, end = 0, size - 1
        status = 200
        range_header = self.headers.get("Range")
        if range_header:
            match = re.match(r"^bytes=(\d*)-(\d*)$", range_header.strip())
            if match and (match.group(1) or match.group(2)):
                if match.group(1):
                    start = int(match.group(1))
                    end = int(match.group(2)) if match.group(2) else size - 1
                else:
                    suffix = int(match.group(2))
                    if suffix <= 0:
                        self.send_response(416)
                        self.send_header("Content-Range", "bytes */%d" % size)
                        self.send_header("Content-Length", "0")
                        self.end_headers()
                        return
                    start = max(0, size - suffix)
                    end = size - 1
                if start > end or start >= size:
                    self.send_response(416)
                    self.send_header("Content-Range", "bytes */%d" % size)
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                end = min(end, size - 1)
                status = 206
            else:
                self.send_response(416)
                self.send_header("Content-Range", "bytes */%d" % size)
                self.send_header("Content-Length", "0")
                self.end_headers()
                return

        length = end - start + 1
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(length))
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Last-Modified", last_modified)
        self.send_header("Cache-Control", "no-store, no-cache, must-revalidate")
        if status == 206:
            self.send_header("Content-Range", "bytes %d-%d/%d" % (start, end, size))
        self.end_headers()

        if head_only:
            return
        with open(target, "rb") as fh:
            fh.seek(start)
            remaining = length
            while remaining > 0:
                chunk = fh.read(min(64 * 1024, remaining))
                if not chunk:
                    break
                try:
                    self.wfile.write(chunk)
                except (BrokenPipeError, ConnectionResetError):
                    break
                remaining -= len(chunk)

    def do_GET(self):
        self._serve(False)

    def do_HEAD(self):
        self._serve(True)


class OtaServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = False


def main():
    server = OtaServer(("127.0.0.1", args.port), OtaHandler)
    try:
        with open(args.pid_file, "w", encoding="utf-8") as fh:
            fh.write(str(os.getpid()))
    except OSError:
        pass
    try:
        server.serve_forever(poll_interval=0.25)
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
'@
                [System.IO.File]::WriteAllText($serverScriptPath, $serverCode, (New-Object System.Text.UTF8Encoding($false)))
                if (Test-Path -LiteralPath $pidFile) {
                    Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
                }

                $logOut = Join-Path $RepoRoot 'build\ota-http-server.out.log'
                $logErr = Join-Path $RepoRoot 'build\ota-http-server.err.log'
                $serverArgs = ('"{0}" --root "{1}" --port {2} --pid-file "{3}"' -f $serverScriptPath, $OtaDir, $OtaPort, $pidFile)
                Start-Process -FilePath $pythonExe -ArgumentList $serverArgs -WorkingDirectory $RepoRoot -WindowStyle Hidden -RedirectStandardOutput $logOut -RedirectStandardError $logErr | Out-Null

                for ($i = 0; $i -lt 50; $i++) {
                    $health = Get-OtaServerHealth
                    if ($health -and (Test-OtaRootMatch -Health $health)) {
                        $localServerOk = $true
                        break
                    }
                    Start-Sleep -Milliseconds 120
                }

                if (-not $localServerOk) {
                    $errText = ''
                    if (Test-Path -LiteralPath $logErr) {
                        $errText = (Get-Content -LiteralPath $logErr -Raw -ErrorAction SilentlyContinue)
                        if ($errText) { $errText = $errText.Trim() }
                    }
                    $serveWarning = "Failed to start local OTA HTTP server on $OtaProxyUrl. $errText"
                }
            }
        }

        if (-not $serveWarning -and $localServerOk) {
            if (Test-ServeProxyActive -TailscaleExe $tsExe -FqdnName $fqdn -Target $OtaProxyTarget) {
                $serveMode = 'proxy'
                $serveDetail = "tailscale serve proxy https://$fqdn/ -> $OtaProxyTarget (existing)"
            }
            else {
                $serveApply = Invoke-Native -FilePath $tsExe -Arguments @('serve', '--bg', "$OtaPort") -AllowFailure
                $serveApplyText = (($serveApply.Output) -join ' ').Trim()
                if ($serveApply.ExitCode -eq 0) {
                    $serveMode = 'proxy'
                    $serveDetail = "tailscale serve proxy https://$fqdn/ -> $OtaProxyTarget"
                }
                else {
                    $hint = " If this mentions HTTPS/certificates, enable Tailscale HTTPS Certificates once at https://login.tailscale.com/admin/dns (Enable HTTPS), then re-run."
                    $serveWarning = "Failed to configure 'tailscale serve --bg $OtaPort': $serveApplyText.$hint"
                }
            }
        }
    }

    # Verify the live HTTPS endpoint when serving is active.
    if (-not $serveWarning -and $serveMode -ne 'none') {
        $curlCmd = Get-Command curl.exe -ErrorAction SilentlyContinue
        if ($curlCmd) {
            $verifyRes = Invoke-Native -FilePath $curlCmd.Source -Arguments @('-sS', '-o', 'NUL', '-w', '%{http_code}', '--max-time', '20', $manifestUrl) -AllowFailure
            $statusCode = ''
            if ($verifyRes.StdOut.Count -gt 0) {
                $statusCode = ([string]($verifyRes.StdOut | Select-Object -Last 1)).Trim()
            }
            if ($verifyRes.ExitCode -eq 0 -and $statusCode -eq '200') {
                $verified = $true
            }
            else {
                $verifyErr = (($verifyRes.Output) -join ' ').Trim()
                $serveWarning = "Live HTTPS check failed for ${manifestUrl} (curl exit $($verifyRes.ExitCode), HTTP '$statusCode'). $verifyErr If Tailscale HTTPS Certificates are not enabled yet, enable them once at https://login.tailscale.com/admin/dns (Enable HTTPS), then re-run this script."
            }
        }
        else {
            Write-Host "    [--] curl.exe not found; skipping live HTTPS verification."
        }
    }
}

# ---------------------------------------------------------------------------
# 6. Report
# ---------------------------------------------------------------------------

Write-Host ""
Write-Host "==> OTA package"
Write-Host ("    OTA dir:  {0}" -f $OtaDir)
Write-Host ("    IPA:      {0} ({1:N0} bytes)" -f $destIpaPath, $ipaLength)
Write-Host ("    App:      {0} {1} (build {2})" -f $meta.display_name, $meta.short_version, $meta.build_version)
Write-Host ("    Bundle:   {0}" -f $meta.bundle_identifier)
Write-Host ("    SHA-256:  {0} (v={1})" -f $ipaHash, $shortHash)
Write-Host ("    Manifest: {0}" -f $manifestPath)
Write-Host ("    Page:     {0}" -f $indexPath)
if ($verified) {
    Write-Host ("    Served:   {0}" -f $serveDetail)
    Write-Host ("    Check:    https://{0}/manifest.plist?v={1} -> HTTP 200" -f $fqdn, $shortHash)
}
elseif ($serveMode -ne 'none' -and -not $serveWarning) {
    Write-Host ("    Served:   {0}" -f $serveDetail)
}

if ($serveWarning) {
    Write-Warning $serveWarning
    if ($serveMode -eq 'none') {
        Write-Warning "Fix: ensure Tailscale is running, enable HTTPS Certificates once at https://login.tailscale.com/admin/dns (Enable HTTPS), then re-run scripts\publish-ota-windows.ps1."
    }
}

Write-Host ""
Write-Host ("OTA Install (iPhone Safari): {0}" -f $landingUrl)
