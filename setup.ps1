#requires -Version 7.0
[CmdletBinding()]
param(
    [ValidateSet('centos','ubuntu','debian')][string]$System,
    [string]$Distribution,
    [string]$LinuxUser,
    [ValidateSet('Core','Full')][string]$Access,
    [string]$Workspace,
    [string]$ToolsDirectory,
    [string]$InstallDirectory,
    [string]$ImageDirectory,
    [string]$ConfigFile,
    [switch]$KeepDefault,
    [switch]$Install,
    [switch]$SaveOnly,
    [switch]$DryRun,
    [switch]$Help
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
# Started by you, a problem is one clear sentence. Another script gets the error itself.
$direct = $MyInvocation.CommandOrigin -eq 'Runspace'
trap { if ($direct) { Write-Host "`n$($_.Exception.Message)" -ForegroundColor Red; exit 1 }; break }

$systems = [ordered]@{ centos='CentOS Stream 10'; ubuntu='Ubuntu 26.04 LTS'; debian='Debian 13' }
if ($Help) {
    Write-Host @"
Installs Linux on Windows and keeps the tools for it in a folder on this PC.
  pwsh -NoProfile -ExecutionPolicy Bypass -File "$PSCommandPath"

Without an option it shows your choices, and you press Enter to install. After a restart or an interruption, start it
again. It continues where it stopped.

  -Install            Install without questions, with the choices below
  -SaveOnly           Only save the tools and the choices. Install later
  -DryRun             Show what would happen, with every file. Changes nothing

  -System             centos, ubuntu or debian. Default centos
  -Distribution       Name in WSL. Default CentOS10, Ubuntu-26.04 or Debian
  -LinuxUser          Linux login. Default: your Windows name in lowercase
  -Access             Core, or Full with Podman, GitHub CLI, Codex and Claude. Default Core
  -Workspace          Folder for everything. Default: WSL and the name, in your user folder
  -KeepDefault        Do not make it the default distribution

  -ToolsDirectory, -InstallDirectory and -ImageDirectory move single parts out of that folder. Default: tools, linux
  and images inside it.
  -ConfigFile         Choices from a setup.json. The options above win over it

Files of an older version are kept in a folder named replaced-<date> in the tools folder.
"@
    return
}
if (([int][bool]$Install + [int][bool]$SaveOnly + [int][bool]$DryRun) -gt 1) { throw 'Use only one of -Install, -SaveOnly and -DryRun.' }

# What you typed wins over a settings file. Without one, the choices of the last time are used, unless you name another installation.
$chosen = @{}
foreach ($name in 'System','Distribution','LinuxUser','Access','Workspace','ToolsDirectory','InstallDirectory','ImageDirectory') {
    if ($PSBoundParameters[$name]) { $chosen[$name] = $PSBoundParameters[$name] }
}
$remembered = Join-Path $PSScriptRoot 'setup.json'
$another = @($chosen.Keys | Where-Object { $_ -notin 'Access','LinuxUser' })
$file = if ($ConfigFile) { [IO.Path]::GetFullPath($ConfigFile, $PWD.ProviderPath) } elseif (!$another -and [IO.File]::Exists($remembered)) { $remembered }
if ($file) {
    $config = & { . (Join-Path $PSScriptRoot 'scripts/linux/centos/wsl-setup-lib.ps1'); Read-SetupSettings $file }
    # The tools folder knows best what is installed. The remembered choices only have to find it.
    $folder = $config['ToolsDirectory']
    if (!$ConfigFile -and $folder -and $config['System'] -in $systems.Keys -and [IO.File]::Exists((Join-Path $folder "scripts/linux/$($config.System)/setup.json"))) {
        $config = @{ System=$config.System; ToolsDirectory=$folder }
    }
    foreach ($name in $config.Keys) { if (!$chosen[$name]) { $chosen[$name] = $config[$name] } }
}
# A copy in a tools folder belongs to the system that was saved there.
if (!$chosen['System']) {
    $here = @($systems.Keys | Where-Object { [IO.File]::Exists((Join-Path $PSScriptRoot "scripts/linux/$_/setup.json")) })
    $chosen.System = if ($here.Count -eq 1) { $here[0] } else { 'centos' }
}
if ($chosen.System -notin $systems.Keys) { throw "There is no setup for $($chosen.System)." }

function Get-FileList([string]$Folder) {
    foreach ($name in [IO.File]::ReadAllLines((Join-Path $Folder 'workspace-assets.manifest'))) {
        if (!$name -or $name.StartsWith('#')) { continue }
        if ($name -notmatch '^[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*$' -or $name -match '(^|/)\.\.?(/|$)') { throw "The file list in $Folder has a path that is not allowed: $name" }
        $name
    }
}

# Your choices win over the settings saved in the tools folder. Those win over the defaults.
function Get-Plan($Chosen) {
    . (Join-Path $PSScriptRoot "scripts/linux/$($Chosen.System)/wsl-setup-lib.ps1")
    $settings = Join-SetupSettings $Chosen @{}
    $folder = "scripts/linux/$($Chosen.System)"
    # An installed copy keeps its own place.
    if (!$Chosen['Workspace'] -and !$Chosen['ToolsDirectory'] -and [IO.File]::Exists((Join-Path $PSScriptRoot "$folder/setup.json"))) { $settings.ToolsDirectory = $PSScriptRoot }
    $file = Join-Path $settings.ToolsDirectory "$folder/setup.json"
    if ([IO.File]::Exists($file)) {
        $saved = Read-SetupSettings $file
        $saved.Remove('ToolsDirectory')
        $given = $Chosen + @{}
        $given.Remove('Workspace')
        $given.ToolsDirectory = $settings.ToolsDirectory
        $settings = Join-SetupSettings $given $saved
    }
    Assert-SetupSettings $settings
    $tools = $settings.ToolsDirectory
    if ($tools -ne $PSScriptRoot -and ((Test-FolderInside $tools $PSScriptRoot) -or (Test-FolderInside $PSScriptRoot $tools))) {
        throw "Choose a folder outside $PSScriptRoot."
    }
    $names = @(Get-FileList $PSScriptRoot)
    $changed = @(foreach ($name in $names) {
        $from, $to = (Join-Path $PSScriptRoot $name), (Join-Path $tools $name)
        if (![IO.File]::Exists($to) -or (Get-FileHash -LiteralPath $from).Hash -ne (Get-FileHash -LiteralPath $to).Hash) { $name }
    })
    $old = @(if ([IO.File]::Exists((Join-Path $tools 'workspace-assets.manifest'))) {
        Get-FileList $tools | Where-Object { $_ -notin $names -and [IO.File]::Exists((Join-Path $tools $_)) }
    })
    [pscustomobject]@{ Settings=$settings; Folder=(Join-Path $tools $folder); Changed=$changed; Old=$old; State=(Get-InstallState $settings); Command=(Get-SetupCommand (Join-Path $tools $folder) Install) }
}

# In whole GB. Nothing if Windows does not tell.
function Get-FreeSpace([string]$Folder) {
    try { [math]::Floor([IO.DriveInfo]::new([IO.Path]::GetPathRoot($Folder)).AvailableFreeSpace / 1GB) } catch { Write-Verbose $_.Exception.Message }
}

# The parts are shown as one folder as long as they lie together.
function Get-PlaceText($Settings) {
    $parent = Split-Path $Settings.ToolsDirectory
    if ($Settings.ToolsDirectory -eq (Join-Path $parent 'tools') -and $Settings.InstallDirectory -eq (Join-Path $parent 'linux') -and
        $Settings.ImageDirectory -eq (Join-Path $parent 'images')) { return $parent }
    "tools   $($Settings.ToolsDirectory)", "linux   $($Settings.InstallDirectory)", "images  $($Settings.ImageDirectory)"
}

function Show-Plan($Plan) {
    $set = $Plan.Settings
    $place = @(Get-PlaceText $set)
    Write-Host "`nLinux on Windows`n" -ForegroundColor Cyan
    Write-Host "  1  System       $($systems[$set.System])"
    Write-Host "  2  Tools        $($set.Access)$(if ($set.Access -eq 'Core') { ': Git, Node.js, Python, C++, PowerShell, a browser for tests' } else { ': Core with Podman, GitHub CLI, Codex and Claude' })"
    Write-Host "  3  Linux login  $($set.LinuxUser)"
    Write-Host "  4  Name in WSL  $($set.Distribution)"
    Write-Host "  5  Folder       $($place[0])"
    $place | Select-Object -Skip 1 | ForEach-Object { Write-Host "                  $_" }
    Write-Host ''
    switch ($Plan.State) {
        Free {
            Write-Host $(switch ($wsl) {
                missing { 'WSL, the part of Windows that runs Linux, is missing and is installed first. Windows asks for your permission and needs one restart.' }
                old { 'WSL is too old and is updated first. Windows asks for your permission. Other running Linux systems may stop.' }
                waits { 'WSL is there, but Windows cannot start Linux yet. Restart Windows first, then open Start again.' }
                default { "WSL $wsl is ready. Nothing else is needed." }
            })
            $free = Get-FreeSpace $set.InstallDirectory
            if ($null -ne $free -and $free -lt 20) { Write-Host "Only $free GB are free on that drive. Plan at least 20 GB, or choose another folder." -ForegroundColor Yellow }
        }
        Registered { Write-Host "$($set.Distribution) is installed there already. Setup repairs what is missing and restarts it. Close its programs first." }
        default { Write-Host $Plan.State -ForegroundColor Yellow }
    }
}

function Save-Plan($Plan) {
    . (Join-Path $PSScriptRoot "scripts/linux/$($Plan.Settings.System)/wsl-setup-lib.ps1")
    $tools = $Plan.Settings.ToolsDirectory
    $kept = Join-Path $tools "replaced-$(Get-Date -Format yyyyMMdd-HHmmss)"
    foreach ($name in $Plan.Changed + $Plan.Old) {
        $target = Join-Path $tools $name
        if ([IO.File]::Exists($target)) {
            $copy = Join-Path $kept $name
            $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($copy))
            [IO.File]::Move($target, $copy)
        }
        if ($name -in $Plan.Old) {
            $folder = [IO.Path]::GetDirectoryName($target)
            while ($folder.Length -gt $tools.Length -and ![IO.Directory]::GetFileSystemEntries($folder)) {
                [IO.Directory]::Delete($folder)
                $folder = [IO.Path]::GetDirectoryName($folder)
            }
            continue
        }
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
        [IO.File]::Copy((Join-Path $PSScriptRoot $name), "$target.new", $true)
        [IO.File]::SetAttributes("$target.new", 'Normal')
        [IO.File]::Move("$target.new", $target, $true)
    }
    Save-SetupSettings $Plan.Settings $Plan.Folder
    # The next start from here shows the same choices again. Not needed in a folder that cannot be written.
    if ($tools -ne $PSScriptRoot) { try { Save-SetupSettings $Plan.Settings $PSScriptRoot } catch { Write-Verbose $_.Exception.Message } }
    Write-Host "`nThe tools and your choices are saved in $tools."
    if ([IO.Directory]::Exists($kept)) { Write-Host "The previous files are in $kept." }
}

function Install-Linux($Plan) {
    if ($Plan.State -notin 'Free','Registered') { throw $Plan.State }
    Save-Plan $Plan
    # Nothing can start Linux before the restart. This is no fault, so it says only what comes next.
    if ($wsl -eq 'waits') {
        Write-Host "`nWindows cannot start Linux yet. Restart Windows and try again with the same command. It continues where it stopped." -ForegroundColor Yellow
        Write-Host 'If you read this again after the restart, switch on virtualization in the firmware of your computer (BIOS or UEFI) and restart Windows once more.'
        exit 3010
    }
    $global:LASTEXITCODE = 0
    & (Join-Path $Plan.Folder 'wsl-setup.ps1') -Action Install -KeepDefault:$KeepDefault
    if ($LASTEXITCODE -eq 3010) { exit 3010 }
    Write-Host "`nOptional next steps, such as SSH keys, Git and external disks, are in the guide:`n$(Join-Path $Plan.Settings.ToolsDirectory 'Guide.html')"
}

if (!$IsWindows -and !($SaveOnly -or $DryRun)) { throw 'Run this in PowerShell 7 on Windows.' }
# Each line says what is looked at before it begins. So nobody sits in front of an empty window without knowing what happens.
function Show-Check([string]$What) { Write-Host "  $($What.PadRight(18))" -NoNewline }
$wsl = if ($IsWindows) {
    & {
        . (Join-Path $PSScriptRoot 'scripts/linux/centos/wsl-setup-lib.ps1')
        Write-Host "`nLooking at this computer. This changes nothing."
        Show-Check 'Processor'
        Assert-Processor
        Write-Host '64-bit Intel or AMD'
        Show-Check 'WSL'
        $version = Get-WslVersion
        if (!$version) { Write-Host 'not installed or not ready'; return 'missing' }
        if ($version -lt $MinimumWsl) { Write-Host 'too old'; return 'old' }
        Write-Host "$version"
        Show-Check 'Virtual machines'
        if (!(Test-VirtualMachine)) { Write-Host 'not before a restart of Windows'; return 'waits' }
        Write-Host 'work'
        "$version"
    }
} else { 'missing' }
if ($IsWindows) { Show-Check 'These tools' }
$plan = Get-Plan $chosen
if ($IsWindows) { Write-Host "$($plan.Changed.Count) files to copy" }
if ($DryRun) {
    Write-Host "`nFiles to copy: $($plan.Changed.Count)"
    $plan.Changed | ForEach-Object { Write-Host "  $_" }
    if ($plan.Old) { Write-Host "Files of an older version to put away: $($plan.Old.Count)"; $plan.Old | ForEach-Object { Write-Host "  $_" } }
    Show-Plan $plan
    Write-Host "`nNothing was changed."
    return
}
if ($SaveOnly) { Show-Plan $plan; Save-Plan $plan; Write-Host "Install Linux later with:`n$($plan.Command)"; return }
if ($Install) { Show-Plan $plan; Install-Linux $plan; return }

# Without a keyboard, no answer would count as Enter.
if ([Console]::IsInputRedirected) { throw 'Open Start in a normal window, or add -Install.' }

# Asks again until the answer works. Enter keeps what is there.
function Read-Choice([string]$Text, [string[]]$Allowed) {
    while ($true) {
        $answer = "$(Read-Host $Text)".Trim()
        if (!$answer -or !$Allowed -or $answer -in $Allowed) { return $answer }
        Write-Host "Type $($Allowed -join ', ') or press Enter." -ForegroundColor Yellow
    }
}
while ($true) {
    Show-Plan $plan
    $choice = Read-Choice "`nPress Enter to $(if ($plan.State -eq 'Registered') { 'repair' } else { 'install' }). Type 1 to 5 to change a line, or Q to leave" '1','2','3','4','5','Q'
    if ($choice -eq 'Q') { Write-Host 'Nothing was changed.'; return }
    if (!$choice) {
        if ($plan.State -in 'Free','Registered') { Install-Linux $plan; return }
        continue
    }
    $next = $chosen + @{}
    switch ($choice) {
        1 {
            $ids = @($systems.Keys)
            for ($i = 0; $i -lt $ids.Count; $i++) { Write-Host "  $($i + 1)  $($systems[$ids[$i]])" }
            $answer = Read-Choice 'Number of the system' '1','2','3'
            # Another system has its own name and folder.
            if ($answer) { $next = @{ System=$ids[[int]$answer - 1] }; foreach ($name in 'LinuxUser','Access') { if ($chosen[$name]) { $next[$name] = $chosen[$name] } } }
        }
        2 {
            Write-Host "  1  Core: Git, OpenSSH, Python, C++, Node.js with pnpm, TypeScript, Angular CLI, Nest CLI, PowerShell and a browser for tests"
            Write-Host "  2  Full: Core with Podman for containers, GitHub CLI, Codex CLI, Claude CLI and Cairo"
            $answer = Read-Choice 'Number' '1','2'
            if ($answer) { $next.Access = 'Core','Full' | Select-Object -Index ([int]$answer - 1) }
        }
        3 { $answer = Read-Choice 'Linux login, in lowercase'; if ($answer) { $next.LinuxUser = $answer } }
        4 { $answer = Read-Choice 'Name in WSL. You type it to open Linux'; if ($answer) { $next.Distribution = $answer } }
        5 {
            $answer = Read-Choice 'Full path of a new or empty folder, such as D:\WSL. Plan at least 20 GB'
            if ($answer) { $next.Workspace = $answer; 'ToolsDirectory','InstallDirectory','ImageDirectory' | ForEach-Object { $next.Remove($_) } }
        }
    }
    try { $plan = Get-Plan $next; $chosen = $next } catch { Write-Host $_.Exception.Message -ForegroundColor Yellow }
}
