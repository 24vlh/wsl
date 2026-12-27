#requires -Version 7.0

param(
    [ValidateSet("menu", "generate", "convert", "inspect")]
    [string]$Mode = "menu",

    # The default distribution if omitted.
    [Alias('DistroName')][string]$Distribution,

    [switch]$Help,

    [switch]$DryRun,

    [string]$OutputRoot = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Fail($msg) {
    throw $msg
}

function Assert-Command($cmd) {
    if (-not (Get-Command $cmd -ErrorAction SilentlyContinue)) {
        Fail "Required command not found: $cmd"
    }
}

function Format-ArgForMessage([string]$arg) {
    if ($arg -match '\s') {
        return '"' + ($arg -replace '"', '\"') + '"'
    }
    return $arg
}

function Show-Usage {
    Write-Host @"
AdES demo certificate helper (non-qualified)

Usage:
  pwsh -NoProfile -ExecutionPolicy Bypass -File "$PSCommandPath" [-Mode menu|generate|convert|inspect] [options]

Options:
  -Help                 Show this help without calling WSL or OpenSSL.
  -DryRun               Preview intent without calling WSL, prompting for secrets, or writing files.
  -OutputRoot <path>    User-local root for generated demo material.
  -Distribution <name>  WSL distribution whose OpenSSL does the work. Without it, your default one.

Needs PowerShell 7 on Windows and one WSL distribution with OpenSSL. This file works on its own.

Modes:
  menu      Interactive chooser.
  generate  Create a private demo CA, signer key, signer CSR, signer cert(s), and optional P12/PFX.
  convert   Convert an existing cert/key pair to P12/PFX.
  inspect   Inspect an X.509 certificate or P12/PFX through WSL OpenSSL.

Boundaries:
  This helper creates demo/test material only. It does not create eIDAS-qualified
  certificates, does not validate QTSP/QSCD status, does not manage trust lists,
  and does not import anything into the Windows certificate store.
"@
}

function Get-UserLocalBaseDir {
    if (-not [string]::IsNullOrWhiteSpace($env:USERPROFILE)) {
        return (Join-Path $env:USERPROFILE "Documents")
    }
    if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        return $env:LOCALAPPDATA
    }
    if (-not [string]::IsNullOrWhiteSpace($env:HOME)) {
        return $env:HOME
    }
    return [System.IO.Path]::GetTempPath()
}

function Get-DefaultOutputRoot {
    return (Join-Path (Get-UserLocalBaseDir) "ades-demo-certs")
}

function Normalize-FullPath([string]$path, [string]$label) {
    if ([string]::IsNullOrWhiteSpace($path)) {
        Fail "$label is required"
    }
    if ($path -match '[\r\n]') {
        Fail "$label must be a single line"
    }
    if (-not [System.IO.Path]::IsPathFullyQualified($path)) {
        Fail "$label must be an absolute path: $path"
    }
    try {
        return [System.IO.Path]::GetFullPath($path)
    } catch {
        Fail "Invalid $label path: $path"
    }
}

function Ensure-TrailingSeparator([string]$path) {
    return ([System.IO.Path]::TrimEndingDirectorySeparator($path) + [System.IO.Path]::DirectorySeparatorChar)
}

function Test-IsSameOrChildPath([string]$candidate, [string]$parent) {
    $candidateFull = Ensure-TrailingSeparator (Normalize-FullPath $candidate "candidate")
    $parentFull = Ensure-TrailingSeparator (Normalize-FullPath $parent "parent")
    return $candidateFull.StartsWith($parentFull, [System.StringComparison]::OrdinalIgnoreCase)
}

function Assert-NoSymlinkAncestor([string]$path, [string]$label) {
    $probe = Normalize-FullPath $path $label
    while (-not [string]::IsNullOrWhiteSpace($probe)) {
        if (Test-Path -LiteralPath $probe) {
            $item = Get-Item -LiteralPath $probe -Force
            if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                Fail "$label must not be or live under a symlink/reparse point: $probe"
            }
        }
        $parent = Split-Path -Parent $probe
        if ([string]::IsNullOrWhiteSpace($parent) -or $parent -eq $probe) { break }
        $probe = $parent
    }
}

function Assert-SafeOutputPath([string]$path, [string]$label) {
    $full = Normalize-FullPath $path $label
    $root = [System.IO.Path]::GetPathRoot($full)
    if ([System.IO.Path]::TrimEndingDirectorySeparator($full) -eq [System.IO.Path]::TrimEndingDirectorySeparator($root)) {
        Fail "$label must not be a filesystem root: $full"
    }

    if (Test-IsSameOrChildPath $full $PSScriptRoot) {
        Fail "$label must stay outside the folder of this script: $full"
    }

    $systemDirs = @(
        $env:SystemRoot,
        $env:windir,
        $env:ProgramFiles,
        ${env:ProgramFiles(x86)},
        $env:ProgramData
    ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }

    foreach ($systemDir in $systemDirs) {
        if (Test-IsSameOrChildPath $full $systemDir) {
            Fail "$label must not be inside a core system directory: $full"
        }
    }

    Assert-NoSymlinkAncestor $full $label
    return $full
}

function Get-EffectiveOutputRoot {
    if ([string]::IsNullOrWhiteSpace($OutputRoot)) {
        return (Assert-SafeOutputPath (Get-DefaultOutputRoot) "Output root")
    }
    return (Assert-SafeOutputPath $OutputRoot "Output root")
}

function Get-TimestampedOutputDir {
    param(
        [string]$Root,
        [string]$Stamp
    )
    return (Assert-SafeOutputPath (Join-Path $Root ("ades-certs-" + $Stamp)) "Output directory")
}

function Show-DryRun {
    $root = Get-EffectiveOutputRoot
    $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
    $sampleOut = Get-TimestampedOutputDir -Root $root -Stamp $stamp
    Write-Host "[DRY-RUN] mode=$Mode"
    Write-Host "[DRY-RUN] mutation=no"
    Write-Host "[DRY-RUN] calls_wsl=no"
    Write-Host "[DRY-RUN] calls_openssl=no"
    Write-Host "[DRY-RUN] prompts_for_secrets=no"
    Write-Host "[DRY-RUN] distribution=$distributionLabel"
    Write-Host "[DRY-RUN] output_root=$root"
    Write-Host "[DRY-RUN] sample_output_dir=$sampleOut"
    Write-Host "[DRY-RUN] generated_files=root.cnf signer.cnf rootCA.key rootCA.crt signer.key signer.csr signer_<profile>.crt signer_<profile>.p12"
    Write-Host "[DRY-RUN] boundary=demo/test only; not eIDAS-qualified; no QTSP/QSCD validation; no Windows cert-store import"
}

function WslExec([string[]]$argv) {
    if ($null -eq $argv -or $argv.Count -eq 0) {
        Fail "Internal error: empty WSL command"
    }

    & wsl.exe @target --exec @argv
    if ($LASTEXITCODE -ne 0) {
        $cmdText = (@($argv) | ForEach-Object { Format-ArgForMessage $_ }) -join " "
        Fail ("WSL command failed (exit {0}): {1}" -f $LASTEXITCODE, $cmdText)
    }
}

function WslPath([string]$winPath) {
    if ([string]::IsNullOrWhiteSpace($winPath)) {
        Fail "Windows path is empty"
    }

    try {
        $fullPath = [System.IO.Path]::GetFullPath($winPath)
    } catch {
        Fail ("Invalid Windows path: {0}" -f $winPath)
    }

    $normalized = $fullPath -replace '\\', '/'
    $out = @(& wsl.exe @target --exec wslpath -a -u "$normalized")
    if ($LASTEXITCODE -ne 0 -or $out.Count -ne 1 -or $out[0] -cnotmatch '^/[^\x00-\x1f]+$') {
        Fail "Cannot resolve one absolute Linux path for: $winPath"
    }
    $converted = $out[0]
    return $converted
}

function Resolve-ExistingFile([string]$path, [string]$label) {
    if (!$path -or -not (Test-Path -LiteralPath $path -PathType Leaf)) {
        Fail "$label not found: $path"
    }
    $full = (Resolve-Path -LiteralPath $path).ProviderPath
    Assert-NoSymlinkAncestor $full $label
    return $full
}

function Assert-FileNonEmpty([string]$path, [string]$label) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        Fail "$label was not created: $path"
    }
    $item = Get-Item -LiteralPath $path -Force
    if ($item.Length -le 0) {
        Fail "$label is empty: $path"
    }
}

function Assert-ConfigValue([string]$label, [string]$value) {
    if ($null -eq $value -or [string]::IsNullOrWhiteSpace($value)) {
        throw "$label is required"
    }
    if ($value -match '[\\$#"]') { throw "$label contains an OpenSSL configuration metacharacter" }
    if ($value -match '[\r\n]') {
        throw "$label must be a single line"
    }
    if ($value -match '[\x00-\x08\x0B\x0C\x0E-\x1F]') {
        throw "$label contains control characters"
    }
}

function Prompt-ConfigDefault([string]$label, [string]$default) {
    while ($true) {
        $val = Prompt-Default $label $default
        try {
            Assert-ConfigValue $label $val
            return $val
        } catch {
            Write-Host $_.Exception.Message
        }
    }
}

function Prompt-Country([string]$label, [string]$default) {
    while ($true) {
        $val = Prompt-Default $label $default
        if ($val -match '^[A-Za-z]{2}$') {
            return $val.ToUpperInvariant()
        }
        Write-Host "Invalid country code. Use exactly two letters, e.g. RO."
    }
}

function Prompt-Default([string]$label, [string]$default) {
    $val = Read-Host "$label [$default]"
    if ([string]::IsNullOrWhiteSpace($val)) { return $default }
    return $val
}

function Prompt-YesNo([string]$label, [bool]$defaultYes) {
    if ($defaultYes) {
        $hint = "[Y/n]"
    } else {
        $hint = "[y/N]"
    }
    while ($true) {
        $val = Read-Host "$label $hint"
        if ([string]::IsNullOrWhiteSpace($val)) { return $defaultYes }
        if ($val -match '^[Yy]([Ee][Ss])?$') { return $true }
        if ($val -match '^[Nn][Oo]?$') { return $false }
        Write-Host "Answer yes or no."
    }
}

function Prompt-Int([string]$label, [int]$default) {
    while ($true) {
        $raw = Read-Host "$label [$default]"
        if ([string]::IsNullOrWhiteSpace($raw)) { return $default }
        [int]$parsed = 0
        $ok = [int]::TryParse($raw, [ref]$parsed)
        if ($ok -and $parsed -gt 0) { return $parsed }
        Write-Host "Invalid number. Try again."
    }
}

function Prompt-ProfileKey([string]$label, [string]$default) {
    while ($true) {
        $val = Prompt-Default $label $default
        if ($val -match '^[A-Za-z0-9_-]+$') { return $val }
        Write-Host "Invalid. Use only letters, numbers, underscore, dash."
    }
}

function Split-CommaList([string]$raw) {
    if ([string]::IsNullOrWhiteSpace($raw)) { return @() }
    return @($raw.Split(",") | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne "" })
}

function Test-Oid([string]$oid) {
    if ($oid -notmatch '^[0-2](\.(0|[1-9][0-9]*)){1,}$') { return $false }
    $parts = $oid.Split(".")
    [Int64]$secondArc = 0
    if (-not [Int64]::TryParse($parts[1], [ref]$secondArc)) { return $false }
    if (($parts[0] -eq "0" -or $parts[0] -eq "1") -and ($secondArc -gt 39)) {
        return $false
    }
    return $true
}

function Prompt-OidList([string]$label, [string]$default) {
    while ($true) {
        $raw = Prompt-Default $label $default
        if ([string]::IsNullOrWhiteSpace($raw)) { return "" }
        $oids = @(Split-CommaList $raw)
        $bad = @($oids | Where-Object { -not (Test-Oid $_) })
        if ($bad.Count -eq 0) { return ($oids -join ",") }
        Write-Host ("Invalid OID(s): " + ($bad -join ", "))
    }
}

function Test-AbsoluteUri([string]$value) {
    [System.Uri]$uri = $null
    return [System.Uri]::TryCreate($value, [System.UriKind]::Absolute, [ref]$uri)
}

function Prompt-UriOptional([string]$label, [string]$default) {
    while ($true) {
        $raw = Prompt-Default $label $default
        if ([string]::IsNullOrWhiteSpace($raw)) { return "" }
        try {
            Assert-ConfigValue $label $raw
            if (Test-AbsoluteUri $raw) { return $raw }
            Write-Host "Invalid URI. Use an absolute URI such as http://crl.test/root.crl."
        } catch {
            Write-Host $_.Exception.Message
        }
    }
}

function Prompt-AiaOptional([string]$label, [string]$default) {
    while ($true) {
        $raw = Prompt-Default $label $default
        if ([string]::IsNullOrWhiteSpace($raw)) { return "" }
        try {
            Assert-ConfigValue $label $raw
            $entries = @(Split-CommaList $raw)
            $bad = @()
            foreach ($entry in $entries) {
                $parts = $entry.Split(";", 2)
                if ($parts.Count -ne 2) {
                    $bad += $entry
                    continue
                }
                $method = $parts[0].Trim()
                $location = $parts[1].Trim()
                if (($method -ne "OCSP" -and $method -ne "caIssuers") -or ($location -notmatch '^URI:.+')) {
                    $bad += $entry
                    continue
                }
                $uriValue = $location.Substring(4)
                if (-not (Test-AbsoluteUri $uriValue)) {
                    $bad += $entry
                }
            }
            if ($bad.Count -eq 0) { return ($entries -join ",") }
            Write-Host ("Invalid AIA value(s): " + ($bad -join ", "))
        } catch {
            Write-Host $_.Exception.Message
        }
    }
}

function Prompt-KeyUsageList([string]$label, [string]$default) {
    $allowed = @(
        "digitalSignature",
        "nonRepudiation",
        "keyEncipherment",
        "dataEncipherment",
        "keyAgreement",
        "keyCertSign",
        "cRLSign",
        "encipherOnly",
        "decipherOnly"
    )
    $canonical = @{}
    foreach ($item in $allowed) { $canonical[$item.ToLowerInvariant()] = $item }

    while ($true) {
        $raw = Prompt-Default $label $default
        $items = @(Split-CommaList $raw)
        if ($items.Count -eq 0) {
            Write-Host "At least one keyUsage value is required."
            continue
        }
        $result = @()
        $bad = @()
        foreach ($item in $items) {
            $key = $item.ToLowerInvariant()
            if ($canonical.ContainsKey($key)) {
                $result += $canonical[$key]
            } else {
                $bad += $item
            }
        }
        if ($bad.Count -eq 0) { return ($result -join ", ") }
        Write-Host ("Invalid keyUsage value(s): " + ($bad -join ", "))
    }
}

function Prompt-EkuList([string]$label, [string]$default) {
    $allowed = @(
        "serverAuth",
        "clientAuth",
        "codeSigning",
        "emailProtection",
        "OCSPSigning",
        "timeStamping",
        "anyExtendedKeyUsage"
    )
    $canonical = @{}
    foreach ($item in $allowed) { $canonical[$item.ToLowerInvariant()] = $item }

    while ($true) {
        $raw = Prompt-Default $label $default
        if ([string]::IsNullOrWhiteSpace($raw)) { return "" }
        $items = @(Split-CommaList $raw)
        $result = @()
        $bad = @()
        foreach ($item in $items) {
            $key = $item.ToLowerInvariant()
            if ($canonical.ContainsKey($key)) {
                $result += $canonical[$key]
            } elseif (Test-Oid $item) {
                $result += $item
            } else {
                $bad += $item
            }
        }
        if ($bad.Count -eq 0) { return ($result -join ", ") }
        Write-Host ("Invalid extendedKeyUsage value(s): " + ($bad -join ", "))
    }
}

function Convert-SanEntries([string]$raw, [string[]]$allowedKinds, [bool]$required, [string]$label) {
    $items = @(Split-CommaList $raw)
    if ($items.Count -eq 0) {
        if ($required) { throw "$label requires at least one entry" }
        return @()
    }

    $allowed = @{}
    foreach ($kind in $allowedKinds) { $allowed[$kind.ToLowerInvariant()] = $kind }
    $result = @()
    foreach ($item in $items) {
        Assert-ConfigValue $label $item
        $parts = $item.Split(":", 2)
        if ($parts.Count -ne 2) {
            throw "Invalid SAN entry '$item'. Use KIND:value, e.g. DNS:example.com."
        }

        $kindKey = $parts[0].Trim().ToLowerInvariant()
        $value = $parts[1].Trim()
        if (-not $allowed.ContainsKey($kindKey)) {
            throw "Invalid SAN kind '$($parts[0])'. Allowed: $($allowedKinds -join ', ')."
        }
        if ([string]::IsNullOrWhiteSpace($value)) {
            throw "SAN entry '$item' has an empty value"
        }

        switch ($kindKey) {
            "ip" {
                [System.Net.IPAddress]$ip = $null
                if (-not [System.Net.IPAddress]::TryParse($value, [ref]$ip)) {
                    throw "Invalid IP SAN value: $value"
                }
            }
            "uri" {
                if (-not (Test-AbsoluteUri $value)) {
                    throw "Invalid URI SAN value: $value"
                }
            }
            "email" {
                try {
                    [void](New-Object System.Net.Mail.MailAddress($value))
                } catch {
                    throw "Invalid email SAN value: $value"
                }
            }
            "dns" {
                if ($value -match '\s') {
                    throw "Invalid DNS SAN value with whitespace: $value"
                }
            }
        }

        $result += @{ Kind = $allowed[$kindKey]; Value = $value }
    }
    return @($result)
}

function New-SanConfig([string]$section, [object[]]$entries) {
    if ($null -eq $entries -or $entries.Count -eq 0) {
        return @{ Ext = ""; Block = "" }
    }

    $prefix = @{
        DNS = "DNS"
        IP = "IP"
        email = "email"
        URI = "URI"
    }
    $counters = @{}
    $block = "[ $section ]`n"
    foreach ($entry in $entries) {
        $kind = $entry.Kind
        if (-not $counters.ContainsKey($kind)) { $counters[$kind] = 0 }
        $counters[$kind] = [int]$counters[$kind] + 1
        $block += ("{0}.{1} = {2}`n" -f $prefix[$kind], $counters[$kind], $entry.Value)
    }
    return @{
        Ext = "subjectAltName = @$section`n"
        Block = $block
    }
}

function Prompt-SanConfig([string]$label, [string]$default, [string[]]$allowedKinds, [bool]$required, [string]$section) {
    while ($true) {
        $raw = Prompt-Default $label $default
        try {
            $entries = @(Convert-SanEntries -raw $raw -allowedKinds $allowedKinds -required $required -label $label)
            return New-SanConfig -section $section -entries $entries
        } catch {
            Write-Host $_.Exception.Message
        }
    }
}

function Write-Utf8NoBom([string]$path, [string]$content) {
    $enc = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($path, $content, $enc)
}

if ($Help) {
    Show-Usage
    exit 0
}

$target = @(if ($Distribution) { '-d'; $Distribution })
$distributionLabel = if ($Distribution) { $Distribution } else { 'your default distribution' }

if ($DryRun) {
    Show-DryRun
    exit 0
}

Assert-Command wsl.exe
# On a very busy computer WSL answers too late and ends with -1. This question may be asked twice, so it is repeated for a while.
$watch = [Diagnostics.Stopwatch]::StartNew()
for ($told = $false; ; $told = $true) {
    $said = @(& wsl.exe @target --exec sh -c 'command -v openssl >/dev/null || exit 42' 2>&1) -join ' '
    if ($LASTEXITCODE -ne -1 -or $said -notmatch '^\s*$|WSAETIMEDOUT' -or $watch.Elapsed.TotalMinutes -ge 5) { break }
    if (!$told) { Write-Host 'WSL does not answer yet. The computer is probably very busy. Asking again for up to 5 minutes.' }
    Start-Sleep 5
}
if ($LASTEXITCODE -eq 42) {
    Fail "OpenSSL is missing in $distributionLabel. Install it there with 'sudo dnf install openssl' or 'sudo apt install openssl'."
}
if ($LASTEXITCODE -ne 0) { Fail "Cannot start $distributionLabel (exit $LASTEXITCODE). $said See the installed ones with: wsl --list --verbose" }

# Convert and inspect suggest the files of the newest folder that generate made.
function Get-LastOutput([string]$Name) {
    $folder = Get-ChildItem -LiteralPath (Get-EffectiveOutputRoot) -Directory -Filter 'ades-certs-*' -ErrorAction Ignore |
        Sort-Object Name | Select-Object -Last 1
    if ($folder) { Join-Path $folder.FullName $Name } else { '' }
}

if ($Mode -eq "menu") {
    Write-Host ""
    Write-Host "ADvanced Signature Demo Certs (AdES-like, NOT qualified)"
    Write-Host "  1) Generate new CA + signer cert"
    Write-Host "  2) Convert existing cert+key to P12/PFX"
    Write-Host "  3) Inspect a cert or P12"
    Write-Host ""
    $choice = Read-Host "Choose [1-3]"
    switch ($choice) {
        "1" { $Mode = "generate" }
        "2" { $Mode = "convert" }
        "3" { $Mode = "inspect" }
        default { Fail "Invalid choice" }
    }
}

if ($Mode -eq "generate") {
    Write-Host ""
    Write-Host "[*] This generates test/demo certificates only (NOT eIDAS qualified)."
    Write-Host ""

    $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
    $defaultOut = Get-TimestampedOutputDir -Root (Get-EffectiveOutputRoot) -Stamp $stamp
    $finalOutDir = Assert-SafeOutputPath (Prompt-Default "Output directory" $defaultOut) "Output directory"

    if (Test-Path -LiteralPath $finalOutDir) {
        Fail "Output directory already exists: $finalOutDir"
    }
    $stageDir = Join-Path ([IO.Path]::GetTempPath()) (".ades-certgen-stage-" + [guid]::NewGuid().ToString('N'))
    $publishDir = Join-Path (Split-Path -Parent $finalOutDir) (".ades-certgen-publish-" + [guid]::NewGuid().ToString('N'))
    $outDir = $stageDir

    $rootCountry = Prompt-Country "CA: Country (C)" "RO"
    $rootOrg     = Prompt-ConfigDefault "CA: Organization (O)" "Test Trust Authority"
    $rootOU      = Prompt-ConfigDefault "CA: Org Unit (OU)" "Test CA"
    $rootCN      = Prompt-ConfigDefault "CA: Common Name (CN)" "Test Root CA"

    $signerCountry = Prompt-Country "Signer: Country (C)" "RO"
    $signerOrg     = Prompt-ConfigDefault "Signer: Organization (O)" "Advanced Signature Holder"
    $signerOU      = Prompt-ConfigDefault "Signer: Org Unit (OU)" "Semnatura Electronica"
    $signerCN      = Prompt-ConfigDefault "Signer: Common Name (CN)" "Demo Signer"

    $profiles = @(
        @{ Id = "1"; Key = "pdf";        Name = "PDF-safe minimal";     Ext = "v3_pdf";        Crt = "signer_pdf.crt";        P12 = "signer_pdf.p12" },
        @{ Id = "2"; Key = "ades";       Name = "AdES-test";            Ext = "v3_ades";       Crt = "signer_ades.crt";       P12 = "signer_ades.p12" },
        @{ Id = "3"; Key = "codesign";   Name = "Code-signing";         Ext = "v3_codesign";   Crt = "signer_codesign.crt";   P12 = "signer_codesign.p12" },
        @{ Id = "4"; Key = "smime";      Name = "S/MIME";               Ext = "v3_smime";      Crt = "signer_smime.crt";      P12 = "signer_smime.p12" },
        @{ Id = "5"; Key = "tls_client"; Name = "TLS client (mTLS)";    Ext = "v3_tls_client"; Crt = "signer_tls_client.crt"; P12 = "signer_tls_client.p12" },
        @{ Id = "6"; Key = "tls_server"; Name = "TLS server (HTTPS)";   Ext = "v3_tls_server"; Crt = "signer_tls_server.crt"; P12 = "signer_tls_server.p12" },
        @{ Id = "7"; Key = "ocsp";       Name = "OCSP responder";       Ext = "v3_ocsp";       Crt = "signer_ocsp.crt";       P12 = "signer_ocsp.p12" },
        @{ Id = "8"; Key = "tsa";        Name = "Time-stamping (TSA)";  Ext = "v3_tsa";        Crt = "signer_tsa.crt";        P12 = "signer_tsa.p12" }
    )

    Write-Host ""
    Write-Host "Profiles (choose one or more):"
    foreach ($p in $profiles) {
        Write-Host ("  {0}) {1}" -f $p.Id, $p.Name)
    }
    Write-Host "  9) All profiles"
    Write-Host "  10) Custom profile (interactive)"
    $rawProfiles = Read-Host "Choose [e.g. 1,3 or all]"
    if ([string]::IsNullOrWhiteSpace($rawProfiles)) { $rawProfiles = "1" }
    $raw = $rawProfiles.Trim().ToLowerInvariant()
    $profileTokens = @(Split-CommaList $rawProfiles | ForEach-Object { $_.ToLowerInvariant() })
    if ($profileTokens.Count -eq 0) { $profileTokens = @("1") }
    $includeAll = ($raw -eq "all" -or $profileTokens -contains "all" -or $profileTokens -contains "9")
    $includeCustom = ($profileTokens -contains "10")
    if ($includeAll) {
        $invalidWithAll = @($profileTokens | Where-Object { $_ -ne "all" -and $_ -ne "9" -and $_ -ne "10" })
        if ($invalidWithAll.Count -gt 0) {
            Fail "Use either all/9 or explicit profile IDs, not both."
        }
        $selected = @($profiles)
    } else {
        $validProfileIds = @($profiles | ForEach-Object { $_.Id })
        $invalidIds = @($profileTokens | Where-Object { ($validProfileIds -notcontains $_) -and $_ -ne "10" })
        if ($invalidIds.Count -gt 0) {
            Fail ("Invalid profile selection: " + ($invalidIds -join ", "))
        }
        $selected = @($profiles | Where-Object { $profileTokens -contains $_.Id })
    }
    Write-Host ""
    Write-Host "Profile descriptions:"
    Write-Host "  PDF-safe minimal  : strict PDF/PAdES parsing, minimal EKU"
    Write-Host "  AdES-test         : digital signature + content commitment (non-qualified)"
    Write-Host "  Code-signing      : binary/app signing scenarios"
    Write-Host "  S/MIME            : email signing/encryption demos"
    Write-Host "  TLS client (mTLS) : client identity in mutual-TLS"
    Write-Host "  TLS server (HTTPS): server identity; SAN required"
    Write-Host "  OCSP responder    : signs OCSP status responses"
    Write-Host "  Time-stamping TSA : signs RFC 3161 timestamps"
    Write-Host ""
    Write-Host "AIA / policy cheat sheet (examples):"
    Write-Host "  AIA OCSP     : OCSP;URI:http://ocsp.test"
    Write-Host "  AIA Issuers  : caIssuers;URI:http://ca.test/issuer.crt"
    Write-Host "  AIA combined : OCSP;URI:http://ocsp.test,caIssuers;URI:http://ca.test/issuer.crt"
    Write-Host "  Policy OIDs  : 1.2.3.4.5.6.7,2.23.140.1.2.1"
    Write-Host ""
    Write-Host "SAN cheat sheet (examples):"
    Write-Host "  DNS    : DNS:example.com,DNS:api.example.com"
    Write-Host "  Email  : email:user@example.com"
    Write-Host "  URI    : URI:urn:device:123"
    Write-Host "  IP     : IP:192.0.2.10"
    Write-Host "EKU cheat sheet (common):"
    Write-Host "  TLS server : serverAuth"
    Write-Host "  TLS client : clientAuth"
    Write-Host "  Code sign  : codeSigning"
    Write-Host "  S/MIME     : emailProtection"
    Write-Host "  OCSP       : OCSPSigning"
    Write-Host "  TSA        : timeStamping"
    Write-Host ""
    Write-Host "Notes:"
    Write-Host "  nonRepudiation is legacy; many stacks treat it like digitalSignature."
    Write-Host "  PDF validators (e.g., Adobe) are strict on EKU and encoding."
    $customExtBlock = ""
    $tlsServerSanBlock = ""
    $tlsServerSanExt = ""
    $tlsClientSanBlock = ""
    $tlsClientSanExt = ""
    $tlsServerPolicyExt = ""
    $tlsServerAiaExt = ""
    $tlsServerCrlExt = ""
    $tlsClientPolicyExt = ""
    $tlsClientAiaExt = ""
    $tlsClientCrlExt = ""
    if ($includeCustom) {
        Write-Host ""
        Write-Host "Custom profile fields (press Enter to accept defaults/skip optional fields)."
        while ($true) {
            $customKey = Prompt-ProfileKey "Custom profile key (for filenames)" "custom"
            $existingCustomKey = @($profiles | Where-Object { $_.Key -eq $customKey })
            if ($existingCustomKey.Count -eq 0) { break }
            Write-Host "Profile key already exists. Choose a unique key."
        }
        $customName = Prompt-ConfigDefault "Custom profile display name" "Custom"
        $customKeyUsage = Prompt-KeyUsageList "keyUsage (comma list)" "digitalSignature"
        $customEku = Prompt-EkuList "extendedKeyUsage (comma list or empty)" ""
        $customSanConfig = Prompt-SanConfig "subjectAltName (e.g., email:user@example.com,DNS:example.com) or empty" "" @("DNS", "email", "URI", "IP") $false "alt_names_custom_$customKey"
        $customPolicies = Prompt-OidList "certificatePolicies (OID list or empty)" ""
        $customCrl = Prompt-UriOptional "crlDistributionPoints URI (empty to skip)" ""
        $customAia = Prompt-AiaOptional "authorityInfoAccess (e.g., OCSP;URI:http://ocsp.test) or empty" ""

        $customExtBlock = @"
[ v3_custom_$customKey ]
basicConstraints = critical, CA:FALSE
keyUsage = critical, $customKeyUsage
"@
        $customExtBlock += "`n"
        if (-not [string]::IsNullOrWhiteSpace($customEku)) {
            $customExtBlock += "extendedKeyUsage = $customEku`n"
        }
        $customExtBlock += "subjectKeyIdentifier = hash`n"
        $customExtBlock += "authorityKeyIdentifier = keyid,issuer`n"
        if (-not [string]::IsNullOrWhiteSpace($customPolicies)) {
            $customExtBlock += "certificatePolicies = $customPolicies`n"
        }
        if (-not [string]::IsNullOrWhiteSpace($customCrl)) {
            $customExtBlock += "crlDistributionPoints = URI:$customCrl`n"
        }
        if (-not [string]::IsNullOrWhiteSpace($customAia)) {
            $customExtBlock += "authorityInfoAccess = $customAia`n"
        }
        if (-not [string]::IsNullOrWhiteSpace($customSanConfig.Ext)) {
            $customExtBlock += $customSanConfig.Ext
            $customExtBlock += "`n" + $customSanConfig.Block
        }

        $customProfile = @{
            Id = "10"
            Key = $customKey
            Name = $customName
            Ext = "v3_custom_$customKey"
            Crt = "signer_$customKey.crt"
            P12 = "signer_$customKey.p12"
        }
        $profiles += $customProfile
        $selected = @(@($selected) + @($customProfile))
    }

    if ($selected.Count -eq 0) { Fail "Invalid profile selection" }

    if ($selected | Where-Object { $_.Key -eq "tls_server" }) {
        Write-Host ""
        Write-Host "TLS server SAN entries are required by modern clients."
        Write-Host "Enter a comma list like: DNS:example.com,IP:127.0.0.1"
        $tlsServerSanConfig = Prompt-SanConfig "TLS server subjectAltName" "DNS:localhost,IP:127.0.0.1" @("DNS", "IP") $true "alt_names_tls_server"
        $tlsServerSanExt = $tlsServerSanConfig.Ext
        $tlsServerSanBlock = $tlsServerSanConfig.Block
        $tlsServerPolicies = Prompt-OidList "TLS server certificatePolicies (OID list or empty)" ""
        if (-not [string]::IsNullOrWhiteSpace($tlsServerPolicies)) {
            $tlsServerPolicyExt = "certificatePolicies = $tlsServerPolicies`n"
        }
        $tlsServerCrl = Prompt-UriOptional "TLS server CRL URI (optional)" ""
        if (-not [string]::IsNullOrWhiteSpace($tlsServerCrl)) {
            $tlsServerCrlExt = "crlDistributionPoints = URI:$tlsServerCrl`n"
        }
        $tlsServerAia = Prompt-AiaOptional "TLS server AIA (e.g., OCSP;URI:http://ocsp.test) (optional)" ""
        if (-not [string]::IsNullOrWhiteSpace($tlsServerAia)) {
            $tlsServerAiaExt = "authorityInfoAccess = $tlsServerAia`n"
        }
    }
    if ($selected | Where-Object { $_.Key -eq "tls_client" }) {
        Write-Host ""
        Write-Host "TLS client SAN entries are optional but useful for identity (email/URI/DNS/IP)."
        Write-Host "Enter a comma list like: email:user@example.com,URI:urn:device:123"
        $tlsClientSanConfig = Prompt-SanConfig "TLS client subjectAltName (optional)" "" @("DNS", "email", "URI", "IP") $false "alt_names_tls_client"
        $tlsClientSanExt = $tlsClientSanConfig.Ext
        $tlsClientSanBlock = $tlsClientSanConfig.Block
        $tlsClientPolicies = Prompt-OidList "TLS client certificatePolicies (OID list or empty)" ""
        if (-not [string]::IsNullOrWhiteSpace($tlsClientPolicies)) {
            $tlsClientPolicyExt = "certificatePolicies = $tlsClientPolicies`n"
        }
        $tlsClientCrl = Prompt-UriOptional "TLS client CRL URI (optional)" ""
        if (-not [string]::IsNullOrWhiteSpace($tlsClientCrl)) {
            $tlsClientCrlExt = "crlDistributionPoints = URI:$tlsClientCrl`n"
        }
        $tlsClientAia = Prompt-AiaOptional "TLS client AIA (e.g., OCSP;URI:http://ocsp.test) (optional)" ""
        if (-not [string]::IsNullOrWhiteSpace($tlsClientAia)) {
            $tlsClientAiaExt = "authorityInfoAccess = $tlsClientAia`n"
        }
    }

    $rootDays = Prompt-Int "CA validity days" 3650
    $signerDays = Prompt-Int "Signer validity days" 730

    $rootCnf = Join-Path $outDir "root.cnf"
    $signerCnf = Join-Path $outDir "signer.cnf"
    $rootKey = Join-Path $outDir "rootCA.key"
    $rootCrt = Join-Path $outDir "rootCA.crt"
    $signerKey = Join-Path $outDir "signer.key"
    $signerCsr = Join-Path $outDir "signer.csr"

    $rootCnfText = @"
[ req ]
prompt = no
distinguished_name = dn
x509_extensions = v3_ca
string_mask = utf8only
utf8 = yes

[ dn ]
C  = $rootCountry
O  = $rootOrg
OU = $rootOU
CN = $rootCN

[ v3_ca ]
basicConstraints = critical, CA:TRUE
keyUsage = critical, keyCertSign, cRLSign
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always,issuer
"@

    $signerExt = @"
[ v3_pdf ]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid,issuer

[ v3_ades ]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature, nonRepudiation
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid,issuer

[ v3_codesign ]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = codeSigning
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid,issuer

[ v3_smime ]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = emailProtection
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid,issuer

[ v3_tls_client ]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = clientAuth
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid,issuer
$tlsClientSanExt
$tlsClientPolicyExt
$tlsClientCrlExt
$tlsClientAiaExt

[ v3_tls_server ]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid,issuer
$tlsServerSanExt
$tlsServerPolicyExt
$tlsServerCrlExt
$tlsServerAiaExt

[ v3_ocsp ]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = OCSPSigning
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid,issuer

[ v3_tsa ]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = timeStamping
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid,issuer
"@

    if (-not [string]::IsNullOrWhiteSpace($customExtBlock)) {
        $signerExt += "`n" + $customExtBlock
    }
    if (-not [string]::IsNullOrWhiteSpace($tlsServerSanBlock)) {
        $signerExt += "`n" + $tlsServerSanBlock
    }
    if (-not [string]::IsNullOrWhiteSpace($tlsClientSanBlock)) {
        $signerExt += "`n" + $tlsClientSanBlock
    }

    $signerCnfText = @"
[ req ]
prompt = no
distinguished_name = dn
string_mask = utf8only
utf8 = yes

[ dn ]
C  = $signerCountry
O  = $signerOrg
OU = $signerOU
CN = $signerCN

$signerExt
"@

    if ($signerDays -gt $rootDays) { Fail 'Signer validity exceeds CA validity.' }
    New-Item -ItemType Directory -Path $stageDir -ErrorAction Stop | Out-Null
    try {
        Write-Utf8NoBom $rootCnf $rootCnfText
        Write-Utf8NoBom $signerCnf $signerCnfText

        $wRootCnf = WslPath $rootCnf
        $wSignerCnf = WslPath $signerCnf
        $wRootKey = WslPath $rootKey
        $wRootCrt = WslPath $rootCrt
        $wSignerKey = WslPath $signerKey
        $wSignerCsr = WslPath $signerCsr

        Write-Host ""
        Write-Host "[*] Generating Root CA key..."
        WslExec @("openssl", "genrsa", "-out", $wRootKey, "4096")
        Assert-FileNonEmpty $rootKey "Root CA key"

        Write-Host "[*] Generating Root CA cert..."
        WslExec @("openssl", "req", "-x509", "-new", "-sha256", "-days", ([string]$rootDays), "-key", $wRootKey, "-config", $wRootCnf, "-out", $wRootCrt)
        Assert-FileNonEmpty $rootCrt "Root CA cert"

        Write-Host "[*] Generating signer key..."
        WslExec @("openssl", "genrsa", "-out", $wSignerKey, "4096")
        Assert-FileNonEmpty $signerKey "Signer key"

        Write-Host "[*] Generating signer CSR..."
        WslExec @("openssl", "req", "-new", "-sha256", "-key", $wSignerKey, "-config", $wSignerCnf, "-out", $wSignerCsr)
        Assert-FileNonEmpty $signerCsr "Signer CSR"

        Write-Host "[*] Signing signer cert(s)..."
        foreach ($p in $selected) {
            $crtPath = Join-Path $outDir $p.Crt
            $wCrt = WslPath $crtPath
            WslExec @("openssl", "x509", "-req", "-in", $wSignerCsr, "-sha256", "-days", ([string]$signerDays), "-CA", $wRootCrt, "-CAkey", $wRootKey, "-CAcreateserial", "-extfile", $wSignerCnf, "-extensions", $p.Ext, "-out", $wCrt)
            Assert-FileNonEmpty $crtPath ("Signer cert: " + $p.Name)
            WslExec @("openssl", "verify", "-CAfile", $wRootCrt, $wCrt)
        }

        Write-Host ""
        if (Prompt-YesNo "Create P12/PFX for selected profiles now?" $true) {
            foreach ($p in $selected) {
                $p12Name = if ($selected.Count -eq 1) { "signer_with_chain.p12" } else { $p.P12 }
                $p12Path = Join-Path $outDir $p12Name
                $wP12 = WslPath $p12Path
                $crtPath = Join-Path $outDir $p.Crt
                $wCrt = WslPath $crtPath
                Write-Host ""
                Write-Host ("[*] Exporting P12: " + $p.Name)
                Write-Host "[*] You will be prompted for an export password in WSL."
                $friendly = $signerCN + " (" + $p.Name + ")"
                WslExec @("openssl", "pkcs12", "-export", "-inkey", $wSignerKey, "-in", $wCrt, "-certfile", $wRootCrt, "-name", $friendly, "-out", $wP12, "-macalg", "sha256", "-keypbe", "AES-256-CBC", "-certpbe", "AES-256-CBC")
                Assert-FileNonEmpty $p12Path ("P12/PFX: " + $p.Name)
                Write-Host "[+] Prepared $p12Name"
            }
        }

        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $finalOutDir) | Out-Null
        if (Test-Path -LiteralPath $publishDir) {
            Fail "Temporary AdES publish directory already exists: $publishDir"
        }
        Copy-Item -LiteralPath $stageDir -Destination $publishDir -Recurse
        if (Test-Path -LiteralPath $finalOutDir) {
            Fail "Output directory appeared during generation: $finalOutDir"
        }
        [IO.Directory]::Move($publishDir, $finalOutDir)
        Write-Host "[+] Generated AdES demo material: $finalOutDir"
    }
    finally {
        if (Test-Path -LiteralPath $publishDir) { Remove-Item -LiteralPath $publishDir -Recurse -Force -ErrorAction SilentlyContinue }
        if (Test-Path -LiteralPath $stageDir) { Remove-Item -LiteralPath $stageDir -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

if ($Mode -eq "convert") {
    Write-Host ""
    $signerKey = Prompt-Default "Signer private key path" (Get-LastOutput "signer.key")
    $signerCrt = Prompt-Default "Signer certificate path (e.g., signer_pdf.crt)" (Get-LastOutput "signer_pdf.crt")
    $chainCrt  = Prompt-Default "CA chain path (optional, enter to skip)" ""
    $defaultConvertDir = Get-TimestampedOutputDir -Root (Get-EffectiveOutputRoot) -Stamp (Get-Date -Format "yyyyMMdd-HHmmss")
    $outP12    = Assert-SafeOutputPath (Prompt-Default "Output P12/PFX path" (Join-Path $defaultConvertDir "signer_with_chain.p12")) "Output P12/PFX path"

    if ([string]::IsNullOrWhiteSpace($outP12)) { Fail "Output path required" }
    if (Test-Path -LiteralPath $outP12) { Fail "Output P12/PFX already exists: $outP12" }

    $wKey = WslPath (Resolve-ExistingFile $signerKey "Key")
    $wCrt = WslPath (Resolve-ExistingFile $signerCrt "Cert")
    $outDir = Split-Path -Parent $outP12
    if (-not [string]::IsNullOrWhiteSpace($outDir)) {
        New-Item -ItemType Directory -Force -Path $outDir | Out-Null
    }
    $outParent = Split-Path -Parent $outP12
    $outTemp = Join-Path $outParent (".ades-p12-" + [guid]::NewGuid().ToString('N') + ".tmp")
    $wOut = WslPath $outTemp

    $pkcs12Args = @("openssl", "pkcs12", "-export", "-inkey", $wKey, "-in", $wCrt)
    if (-not [string]::IsNullOrWhiteSpace($chainCrt)) {
        $wChain = WslPath (Resolve-ExistingFile $chainCrt "Chain cert")
        $pkcs12Args += @("-certfile", $wChain)
    }
    $pkcs12Args += @("-out", $wOut, "-macalg", "sha256", "-keypbe", "AES-256-CBC", "-certpbe", "AES-256-CBC")

    Write-Host ""
    Write-Host "[*] You will be prompted for an export password in WSL."
    try {
        WslExec $pkcs12Args
        Assert-FileNonEmpty $outTemp "P12/PFX staging file"
        [IO.File]::Move($outTemp, $outP12)
        Write-Host "[+] P12 created: $outP12"
    }
    finally {
        if (Test-Path -LiteralPath $outTemp) { Remove-Item -LiteralPath $outTemp -Force -ErrorAction SilentlyContinue }
    }
}

if ($Mode -eq "inspect") {
    Write-Host ""
    Write-Host "Inspect:"
    Write-Host "  1) X.509 cert (text)"
    Write-Host "  2) PKCS#12/PFX (info)"
    $what = Read-Host "Choose [1-2]"
    switch ($what) {
        "1" {
            $certPath = Prompt-Default "Cert path (e.g., signer_pdf.crt)" (Get-LastOutput "signer_pdf.crt")
            $wCert = WslPath (Resolve-ExistingFile $certPath "Cert")
            WslExec @("openssl", "x509", "-in", $wCert, "-text", "-noout")
        }
        "2" {
            $p12Path = Prompt-Default "P12/PFX path (e.g., signer_pdf.p12)" (Get-LastOutput "signer_pdf.p12")
            $wP12 = WslPath (Resolve-ExistingFile $p12Path "P12/PFX")
            WslExec @("openssl", "pkcs12", "-info", "-in", $wP12, "-noout")
        }
        default { Fail "Invalid selection" }
    }
}
