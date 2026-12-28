#requires -Version 7.0
# Shared by wsl-setup.ps1 in this folder and by setup.ps1. Load it, don't run it.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$env:WSL_UTF8 = '1'

$System = Import-PowerShellDataFile -LiteralPath (Join-Path $PSScriptRoot 'system.psd1')
$SettingNames = 'System','Distribution','Access','LinuxUser','ToolsDirectory','InstallDirectory','ImageDirectory'
# The first version that installs a .wsl file under a name and in a folder you choose.
$MinimumWsl = [version]'2.4.4'

# Images and packages are for Intel and AMD.
function Assert-Processor {
    if ((Get-CimInstance Win32_ComputerSystem).SystemType -match 'ARM') { throw 'You need Windows 11 on a 64-bit Intel or AMD processor. PCs with an ARM processor are not supported yet.' }
}

function Test-Administrator {
    ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# Nothing if WSL is not installed. Windows has a wsl.exe of its own. As long as WSL is missing, every command of it, also --status, asks whether
# to install WSL and waits for a key. Here nobody would see that question. So Windows' own list of what is installed comes first, and wsl.exe
# is started only when WSL is in it. An older kind of WSL is not in the list but has a service. It is too old in any case.
# The status looks at every distribution, so it fails with WSL's own code -1 for a moment while another one is deleted. Then it is asked again.
function Get-WslVersion {
    $PSNativeCommandUseErrorActionPreference = $false
    $entry = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Lxss\MSI' -Name Version -ErrorAction Ignore
    if (!$entry -or "$($entry.Version)" -notmatch '^\d+\.\d+\.\d+') {
        if (Get-Service LxssManager,WSLService -ErrorAction Ignore) { return [version]'0.0' }
        return
    }
    $version = [version]$Matches[0]
    if (!(Get-Command wsl.exe -ErrorAction Ignore)) { return }
    for ($try = 1; ; $try++) {
        $said = @(& wsl.exe --status 2>&1 | Where-Object { "$_".Trim() }) -join ' '
        if ($LASTEXITCODE -ne -1 -or $try -eq 10) { break }
        if ($try -eq 1) { Write-Host 'WSL is busy. Asking it again for up to 10 seconds.' }
        Start-Sleep 1
    }
    if ($LASTEXITCODE -eq -1) { Write-Host "WSL says: $said" }
    if ($LASTEXITCODE) { return }
    $version
}

# >>> Asking WSL. The libraries of the setup and of the backup hold the same lines, because each folder works alone.
# WSL's own failure is code -1, a program in Linux ends with 0 to 255. On a very busy computer WSL answers too late or ends
# without a word. While another distribution is deleted, it can miss one for a moment that Windows still knows.
$WslPatience = 300 # Seconds

function Test-WslName([string]$Name) {
    [bool](Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss' -ErrorAction Ignore | Where-Object { $_.GetValue('DistributionName') -eq $Name -and $_.GetValue('State') -notin 3,4 })
}

# Every Linux runs as a virtual machine. The service of Windows for that is missing until the restart that a new WSL needs,
# although WSL itself already answers. A computer can also have virtual machines switched off in its firmware.
function Test-VirtualMachine {
    [bool](Get-Service vmcompute -ErrorAction Ignore) -and (Get-CimInstance Win32_ComputerSystem).HypervisorPresent
}

# Returns the code, the answer and a sentence with the reason of a failure. With -Again a step that may run twice is repeated
# after a late answer. It names the distribution.
function Read-Wsl([string[]]$Arguments, [string]$Again) {
    $PSNativeCommandUseErrorActionPreference = $false
    $watch = [Diagnostics.Stopwatch]::StartNew()
    for ($told = $false; ; $told = $true) {
        $lines = @(& wsl.exe @Arguments 2>&1 | Where-Object { "$_".Trim() -and "$_" -notmatch '^If this error was unexpected' })
        $code = $LASTEXITCODE
        $answer = ($lines | Where-Object { $_ -isnot [Management.Automation.ErrorRecord] }) -join "`n"
        $warnings = @($lines | Where-Object { "$_" -match '^wsl: ' }) -join ' '
        $said = @($lines | Where-Object { "$_" -notmatch '^wsl: ' }) -join ' '
        # Without a running distribution, a list ends with -1 too.
        $late = $code -eq -1 -and ($said -match 'WSAETIMEDOUT' -or (!$said -and $Arguments[0] -ne '--list') -or
            ($Again -and $said -match 'WSL_E_DISTRO_NOT_FOUND' -and (Test-WslName $Again)))
        if (!$late -or !$Again -or $watch.Elapsed.TotalSeconds -ge $WslPatience) { break }
        if (!$told) { Write-Host "WSL does not answer yet. The computer is probably very busy. Asking again for up to $([math]::Ceiling($WslPatience / 60)) minutes." }
        Start-Sleep 5
    }
    $reason = if ($late) { 'WSL did not answer in time. The computer is probably very busy. Wait a little, then start the same again.' }
    if ($said) { $reason = "$reason WSL says: $said".Trim() } elseif (!$late) { $reason = "WSL gave no reason, only code $code." }
    if ($warnings) { $reason += " $warnings" }
    [pscustomobject]@{ Code=$code; Answer=$answer.Trim(); Reason=$reason }
}

# Runs wsl.exe and shows what it says. With -Quiet only after a failure. With -Answer it returns the answer.
function Invoke-Wsl([string]$What, [string[]]$Arguments, [switch]$Quiet, [switch]$Answer, [string]$Again) {
    $PSNativeCommandUseErrorActionPreference = $false
    if ($Quiet -or $Answer) { $run = Read-Wsl $Arguments $Again } else {
        & wsl.exe @Arguments
        $run = [pscustomobject]@{ Code=$LASTEXITCODE; Reason="It ended with code $LASTEXITCODE. If WSL gave a reason, it stands above." }
    }
    if ($run.Code -in 3010,1641) { throw "$What needs a restart of Windows. Restart, then start this again." }
    if ($run.Code) { throw "$What did not work. $($run.Reason)" }
    if ($Answer) { $run.Answer }
}

# The names of the running distributions. If WSL does not answer, that is an error and never means that nothing is running.
function Get-RunningName([string]$Again) {
    $run = Read-Wsl @('--list','--running','--quiet') $Again
    if ($run.Code -and $run.Reason -match 'Wsl/|did not answer') { throw "Asking which Linux is running did not work. $($run.Reason)" }
    if (!$run.Code) { $run.Answer -replace "`0" -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ } }
}
# Runs a step inside a Linux and shows what it says. While another distribution is deleted, WSL can miss this one even right after it
# has answered. It says so at once, before anything has begun, and then the step starts again. A step that breaks off later was closed
# by somebody and stays closed.
function Invoke-Linux([string]$Name, [string[]]$Login, [string[]]$Arguments, [string]$Text) {
    $PSNativeCommandUseErrorActionPreference = $false
    for ($try = 1; ; $try++) {
        Invoke-Wsl "Starting $Name" (@('-d',$Name) + $Login + @('--cd','/','--exec','true')) -Quiet -Again $Name
        $watch = [Diagnostics.Stopwatch]::StartNew()
        if ($Text) { $Text | & wsl.exe -d $Name @Login @Arguments } else { & wsl.exe -d $Name @Login @Arguments }
        if ($LASTEXITCODE -ne -1 -or $try -eq 5 -or $watch.Elapsed.TotalSeconds -gt 10 -or !(Test-WslName $Name)) { return }
        Start-Sleep 2
    }
}
# <<< Asking WSL

# One folder for each system, in your user folder: tools, linux and images are inside.
function Get-DefaultWorkspace([string]$Name) {
    $base = if ($env:USERPROFILE) { $env:USERPROFILE } else { [Environment]::GetFolderPath('UserProfile') }
    Join-Path $base 'WSL' $Name
}

function Resolve-SetupFolder([string]$Path, [string]$Label) {
    $Path = $Path.Trim().Trim('"')
    if (![IO.Path]::IsPathFullyQualified($Path)) { throw "${Label}: give the full path, for example D:\WSL." }
    if ($IsWindows -and ($Path -notmatch '^[A-Za-z]:[\\/]' -or $Path.Substring(2) -match '[<>"|?*:\x00-\x1f]|[. ]([\\/]|$)' -or
            $Path -match '[\\/](CON|NUL|PRN|AUX|COM[1-9]|LPT[1-9])([.\\/]|$)')) {
        throw "${Label}: use a folder on a local drive without special characters. $Path does not work."
    }
    $full = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Path))
    if ($full -eq [IO.Path]::GetPathRoot($full)) { throw "${Label}: choose a folder, not a whole drive." }
    if ([IO.File]::Exists($full)) { throw "${Label}: $full is a file." }
    $full
}

function Test-FolderInside([string]$Inner, [string]$Outer) {
    $slash = [IO.Path]::DirectorySeparatorChar
    ($Inner + $slash).StartsWith($Outer + $slash, [StringComparison]::OrdinalIgnoreCase)
}

function Assert-SetupSettings($Settings) {
    if ($Settings.System -ne $System.Id) {
        throw "These settings are for $($Settings.System). This folder sets up $($System.Name). Use scripts\linux\$($Settings.System) instead."
    }
    if ($Settings.Distribution -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,62}$') { throw 'The name in WSL may contain letters, digits, dots, hyphens and underscores.' }
    if ($Settings.Access -notin 'Core','Full') { throw 'Access is Core or Full.' }
    if ($Settings.LinuxUser -cnotmatch '^[a-z_][a-z0-9_-]{0,31}$' -or $Settings.LinuxUser -eq 'root') {
        throw 'The Linux login has 1 to 32 lowercase letters, digits, underscores or hyphens and starts with a letter or underscore. root is not allowed.'
    }
    $folders = 'ToolsDirectory','InstallDirectory','ImageDirectory'
    foreach ($name in $folders) { $Settings[$name] = Resolve-SetupFolder $Settings[$name] $name }
    foreach ($one in $folders) {
        foreach ($other in $folders) {
            if ($one -ne $other -and (Test-FolderInside $Settings[$one] $Settings[$other])) { throw "$one is inside $other. Choose separate folders." }
        }
    }
}

# Reads setup.json in an installed copy, or a settings file saved by the HTML guide.
function Read-SetupSettings([string]$Path) {
    $values = [ordered]@{}
    try { $data = [IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable } catch { throw "Cannot read the settings in ${Path}: $($_.Exception.Message)" }
    if ($data -isnot [Collections.IDictionary]) { throw "$Path is not a settings file." }
    foreach ($name in $data.Keys) {
        if ($name -notin $SettingNames -and $name -ne 'Workspace') { throw "$Path has a setting that is not known here: $name" }
        if ($data[$name] -isnot [string] -or !$data[$name].Trim()) { throw "$name in $Path needs a text value." }
        $values[$name] = $data[$name]
    }
    $values
}

function Save-SetupSettings($Settings, [string]$Folder) {
    $file = Join-Path $Folder 'setup.json'
    $values = [ordered]@{}
    foreach ($name in $SettingNames) { $values[$name] = $Settings[$name] }
    [IO.File]::WriteAllText("$file.new", ($values | ConvertTo-Json) + "`n")
    [IO.File]::Move("$file.new", $file, $true)
}

# What you typed wins, then the settings file, then the defaults.
function Join-SetupSettings($Given, $Saved) {
    $pick = { param($Name, $Default) if ($Given[$Name]) { $Given[$Name] } elseif ($Saved[$Name]) { $Saved[$Name] } else { $Default } }
    $name = & $pick Distribution $System.Distribution
    $workspace = Resolve-SetupFolder (& $pick Workspace (Get-DefaultWorkspace $name)) 'Folder'
    # A workspace you typed also moves the folders that were saved for the previous one.
    if ($Given['Workspace']) { $Saved = $Saved + @{}; 'ToolsDirectory','InstallDirectory','ImageDirectory' | ForEach-Object { $Saved.Remove($_) } }
    $login = "$([Environment]::UserName)".ToLowerInvariant() -replace '[^a-z0-9_-]+','-' -replace '^[^a-z_]+',''
    [ordered]@{
        System = & $pick System $System.Id
        Distribution = $name
        Access = & $pick Access 'Core'
        LinuxUser = & $pick LinuxUser $(if ($login -and $login -ne 'root') { $login } else { 'developer' })
        ToolsDirectory = & $pick ToolsDirectory (Join-Path $workspace 'tools')
        InstallDirectory = & $pick InstallDirectory (Join-Path $workspace 'linux')
        ImageDirectory = & $pick ImageDirectory (Join-Path $workspace 'images')
    }
}

# Reads the registration from Windows without starting WSL.
# Windows can stop while WSL installs or deletes a Linux, for example without power. What is left keeps the name and the folder, and WSL never
# starts it. State 3 is one that was being installed, 4 one that was being deleted.
function Get-WslRegistration([string]$Name) {
    if (!$IsWindows) { return }
    Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss' -ErrorAction Ignore |
        Where-Object { $_.GetValue('DistributionName') -eq $Name } | Select-Object -First 1 | ForEach-Object {
            $folder = ([string]$_.GetValue('BasePath')) -replace '^\\\\\?\\',''
            $disk = if ($_.GetValue('VhdFileName')) { $_.GetValue('VhdFileName') } else { 'ext4.vhdx' }
            # The value named Version is about the files of WSL 1. Only this flag says that a distribution is WSL 2.
            $two = [bool]($_.GetValue('Flags') -band 8)
            [pscustomobject]@{ Id=$_.PSChildName; Folder=[IO.Path]::TrimEndingDirectorySeparator($folder); Version=$(if ($two) { 2 } else { 1 }); Login=[int]$_.GetValue('DefaultUid')
                               Unfinished=$_.GetValue('State') -in 3,4; Missing=$two -and ![IO.File]::Exists((Join-Path $folder $disk)); Disk=$disk }
        }
}

# Free, Registered here, Unfinished here, or a sentence that says why the place is taken.
function Get-InstallState($Settings) {
    $found = Get-WslRegistration $Settings.Distribution
    if ($found -and $found.Folder -eq $Settings.InstallDirectory) {
        if ($found.Unfinished) { return 'Unfinished' }
        if ($found.Missing) { return "WSL knows $($Settings.Distribution), but its disk $(Join-Path $found.Folder $found.Disk) is not there. If it lies on another drive, connect that drive. If it was deleted, run: wsl --unregister $($Settings.Distribution). Then start this again." }
        return 'Registered'
    }
    if ($found) { return "WSL already has a distribution named $($Settings.Distribution) in $($found.Folder). Choose another name or use its folder." }
    if ([IO.Directory]::Exists($Settings.InstallDirectory) -and [IO.Directory]::EnumerateFileSystemEntries($Settings.InstallDirectory).GetEnumerator().MoveNext()) {
        return "$($Settings.InstallDirectory) already contains files. Choose an empty folder for a new installation. If an installation that broke off has left them, delete them."
    }
    'Free'
}

function Get-SetupCommand([string]$Folder, [string]$Action) {
    "pwsh -NoProfile -ExecutionPolicy Bypass -File '$((Join-Path $Folder 'wsl-setup.ps1').Replace("'","''"))' -Action $Action"
}
