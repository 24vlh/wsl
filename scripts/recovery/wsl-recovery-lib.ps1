#requires -Version 7.0
# Shared by wsl-backup.ps1 and wsl-disk-backup.ps1 in this folder. Load it, don't run it.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$env:WSL_UTF8 = '1'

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

function Get-FullPath([string]$Path, [string]$Label) {
    if (!$Path) { throw "Add $Label." }
    [IO.Path]::TrimEndingDirectorySeparator($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path))
}

# Your backup holds private files such as keys. Only you and Windows itself get access.
function New-PrivateFolder([string]$Path) {
    if (Test-Path -LiteralPath $Path) { throw "$Path already exists. Nothing was replaced." }
    $null = [IO.Directory]::CreateDirectory($Path)
    if (!$IsWindows) { [IO.File]::SetUnixFileMode($Path, 'UserRead,UserWrite,UserExecute'); return }
    if ([IO.DriveInfo]::new([IO.Path]::GetPathRoot($Path)).DriveFormat -in 'exFAT','FAT32') {
        Write-Warning 'This drive keeps no access rights, like most USB drives. Everyone who can use it can read the backup, with the private keys in it.'
        return
    }
    $rights = [Security.AccessControl.DirectorySecurity]::new()
    $rights.SetAccessRuleProtection($true, $false)
    foreach ($sid in [Security.Principal.WindowsIdentity]::GetCurrent().User, [Security.Principal.SecurityIdentifier]::new('S-1-5-18')) {
        $rights.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($sid, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow'))
    }
    # Set-Acl would write the owner too. On another drive you may usually change files, but not owners, and Windows refuses it.
    [IO.FileSystemAclExtensions]::SetAccessControl([IO.DirectoryInfo]::new($Path), $rights)
}

function Assert-Space([string]$Folder, [long]$Needed, [string]$Original) {
    if ($Folder -like '\\*') { throw "Choose a folder on a drive of this computer. This does not work: $Folder" }
    $free = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($Folder)).AvailableFreeSpace
    $text = "Needed at most {0:N1} GB in {1}. Free {2:N1} GB." -f ($Needed / 1GB), $Folder, ($free / 1GB)
    if ($free -lt $Needed) { throw "There is not enough space. $text" }
    Write-Host $text
    if ([IO.Path]::GetPathRoot($Folder) -eq [IO.Path]::GetPathRoot($Original)) {
        Write-Warning 'The backup is on the same drive as the original. If that drive fails, both are lost.'
    }
}

# Get-FileHash reads 4 KB at a time, which takes many minutes for a large file.
# Reads from the drive itself. Windows keeps a file that it has just written in its memory, so a normal read would say that a backup is good
# although the drive has something else. For this Windows wants whole blocks: a buffer of 4 MB whose address is a multiple of 4096.
function Get-Sha256([string]$File) {
    $stream = [IO.FileStream]::new($File, 'Open', 'Read', 'Read', 1, [IO.FileOptions]0x20000000)
    $hash = [Security.Cryptography.IncrementalHash]::CreateHash('SHA256')
    $size = 4MB
    $buffer = [GC]::AllocateUninitializedArray[byte]($size + 4096, $true)
    $start = -[Runtime.InteropServices.Marshal]::UnsafeAddrOfPinnedArrayElement($buffer, 0).ToInt64() -band 4095
    try {
        while ($count = $stream.Read($buffer, $start, $size)) { $hash.AppendData($buffer, $start, $count) }
        [Convert]::ToHexString($hash.GetHashAndReset()).ToLowerInvariant()
    } finally { $hash.Dispose(); $stream.Dispose() }
}

# Windows writes names and sizes later than the contents, and a drive can be unplugged before. This waits until the drive has all of it.
function Sync-File([string]$File) {
    $stream = [IO.File]::Open($File, 'Open', 'ReadWrite', 'Read')
    try { $stream.Flush($true) } finally { $stream.Dispose() }
}
function Write-Kept([string]$File, [string]$Text) {
    [IO.File]::WriteAllText($File, $Text)
    Sync-File $File
}

# Finds the saved SHA-256 of a file in the .sha256 file beside it.
function Get-SavedHash([string]$File) {
    if (![IO.File]::Exists("$File.sha256")) { return }
    $rows = @([IO.File]::ReadAllLines("$File.sha256") -match "^[a-fA-F0-9]{64}[ \t]+\*?$([regex]::Escape([IO.Path]::GetFileName($File)))$")
    if ($rows.Count -eq 1) { $rows[0].Substring(0,64) }
}

function Assert-Hash([string]$File, [string]$Expected) {
    if (!$Expected) { $Expected = Get-SavedHash $File }
    if (!$Expected) { throw "There is no SHA-256 for $File. Its .sha256 file must be beside it and name this file." }
    if ((Get-Sha256 $File) -ne $Expected) { throw "$File is damaged. Its SHA-256 does not match." }
    $Expected.ToLowerInvariant()
}

# Windows can stop while WSL installs or deletes a Linux, for example without power. What is left keeps the name and the folder, and WSL never
# starts it. State 3 is one that was being installed, 4 one that was being deleted.
function Get-Registration([string]$Name) {
    Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss' -ErrorAction Ignore |
        Where-Object { $_.GetValue('DistributionName') -eq $Name } | Select-Object -First 1 | ForEach-Object {
            $folder = [IO.Path]::TrimEndingDirectorySeparator((([string]$_.GetValue('BasePath')) -replace '^\\\\\?\\',''))
            $file = $_.GetValue('VhdFileName')
            [pscustomobject]@{ Id=$_.PSChildName; Name=$_.GetValue('DistributionName'); Folder=$folder; Login=[int]$_.GetValue('DefaultUid'); Unfinished=$_.GetValue('State') -in 3,4; Disk=(Join-Path $folder $(if ($file) { $file } else { 'ext4.vhdx' })) }
        }
}
