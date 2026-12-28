#requires -Version 7.0
[CmdletBinding()]
param(
    [ValidateSet('Backup','Verify','Restore','Rebuild','BringBack','Remove')][string]$Action,
    [string]$Distribution,
    [string]$BackupDirectory,
    [string]$Backup,
    [string]$InstallDirectory,
    [string]$LinuxUser,
    [string[]]$Include = @(),
    [string]$SetupFolder,
    [string]$Image,
    [string]$ConfirmDelete,
    [switch]$DryRun,
    [switch]$Help
)
. (Join-Path $PSScriptRoot 'wsl-recovery-lib.ps1')
# Started by you, a problem is one clear sentence. Another script gets the error itself.
$direct = $MyInvocation.CommandOrigin -eq 'Runspace'
trap { if ($direct) { Write-Host "`n$($_.Exception.Message)" -ForegroundColor Red; exit 1 }; break }

if ($Help -or !$Action) {
    Write-Host @"
Backs up a whole WSL distribution, restores it, prepares it for a new installation or removes it.
  pwsh -NoProfile -ExecutionPolicy Bypass -File "$PSCommandPath" -Action Backup -Distribution CentOS10 -BackupDirectory E:\backups

-Action
  Backup      Stop the distribution and save it to a new dated folder in -BackupDirectory.
  Verify      Check the backup in -Backup against its saved SHA-256 and read it to the end.
  Restore     Add the backup in -Backup as a new distribution. Needs an unused name in -Distribution
              and an empty or new folder in -InstallDirectory.
  Rebuild     Load and check what a new installation needs, show which personal files come back after it, back the
              distribution up and check the backup. Then ask for its name and delete it, so you can install it again.
              What to do next also stands in a file beside the backup. Needs -SetupFolder or -Image.
  BringBack   After the new installation: bring back personal files and Podman volumes from -Backup.
              Nothing is replaced. A file that is different now stays, and the saved one goes to a folder
              named recovered-<date> in your home folder.
  Remove      Delete the distribution with everything in it, without a backup. It asks for the name first.

-Backup          The backup folder or its .tar file
-LinuxUser       Your Linux login. Default: the default login of the distribution
-Include         More files or folders in your home folder to bring back, such as projects,.npmrc
-SetupFolder     The folder of the wsl-setup.ps1 that installs this distribution again
-Image           For a Linux without such a folder: its installation file, with the .sha256 file beside it
-ConfirmDelete   The name of the distribution, to answer the question of Rebuild or Remove in advance
-DryRun          Show what would happen. Changes nothing

Close your Linux programs first. External disks are not part of these backups. They stay untouched, but after a
new installation you connect them again and turn Auto-mount on again.
"@
    return
}

# Runs workspace_data.py as your Linux user in a Windows folder. The program itself arrives through standard input.
function Invoke-Data([string]$Folder, [string[]]$Arguments) {
    $PSNativeCommandUseErrorActionPreference = $false
    $login = @(if ($LinuxUser) { '-u',$LinuxUser })
    Invoke-Linux $Distribution $login (@('--cd',$Folder,'--exec','python3','-I','-B','-') + $Arguments) ([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'workspace_data.py')))
    if ($LASTEXITCODE -eq -1) { throw 'The Linux part did not finish, because WSL broke it off. If WSL gave a reason, it stands above.' }
    if ($LASTEXITCODE) { throw 'The Linux part did not finish. The message above says why.' }
}

# Windows ends this program of WSL together with the script, also when somebody ends the script by force. The limit is KILL_ON_JOB_CLOSE.
function Join-Script([Diagnostics.Process]$Run) {
    if (!('WslBackup.Job' -as [type])) {
        Add-Type -Namespace WslBackup -Name Job -MemberDefinition @'
[DllImport("kernel32.dll", CharSet=CharSet.Unicode, ExactSpelling=true)] static extern IntPtr CreateJobObjectW(IntPtr rights, string name);
[DllImport("kernel32.dll", ExactSpelling=true)] static extern bool SetInformationJobObject(IntPtr job, int kind, int[] limits, int size);
[DllImport("kernel32.dll", ExactSpelling=true)] static extern bool AssignProcessToJobObject(IntPtr job, IntPtr process);
static readonly IntPtr Together = CreateJobObjectW(IntPtr.Zero, null);
public static void Add(IntPtr process) {
    var limits = new int[36];
    limits[4] = 0x2000;
    SetInformationJobObject(Together, 9, limits, 144);
    AssignProcessToJobObject(Together, process);
}
'@
    }
    if ($IsWindows) { [WslBackup.Job]::Add($Run.Handle) }
}
# Saves the distribution and returns the SHA-256 of what WSL gave out. WSL hands the archive to this script and not to the drive, so
# the drive cannot have changed anything yet. Assert-Written compares what the drive has with that.
# While WSL gives out an archive it does not start this Linux, and when its reader is gone it waits for ever. So it must not outlive the script.
function Save-Distribution([string]$File) {
    $ask = [Diagnostics.ProcessStartInfo]::new('wsl.exe', "--export $Distribution -")
    $ask.RedirectStandardInput = $ask.RedirectStandardOutput = $ask.RedirectStandardError = $true
    $hash = [Security.Cryptography.IncrementalHash]::CreateHash('SHA256')
    $buffer, $size, $shown, $target = [byte[]]::new(4MB), 0L, 0L, $null
    $run = [Diagnostics.Process]::Start($ask)
    try {
        Join-Script $run
        $run.StandardInput.Close()
        $said, $from = $run.StandardError.ReadToEndAsync(), $run.StandardOutput.BaseStream
        try {
            $target = [IO.File]::Open($File, 'CreateNew', 'Write', 'None')
            while (($count = $from.Read($buffer, 0, $buffer.Length)) -gt 0) {
                $hash.AppendData($buffer, 0, $count)
                $target.Write($buffer, 0, $count)
                $size += $count
                if ($size - $shown -ge 64MB) { $shown = $size; Write-Progress "Saving $Distribution" ('{0:N1} GB' -f ($size / 1GB)) }
            }
            $target.Flush($true)
            $target.Dispose()
        } catch { throw "Writing the backup did not work. $($_.Exception.GetBaseException().Message)" }
        $run.WaitForExit()
        if ($run.ExitCode) {
            # WSL can give its reason in place of the archive. An archive has empty bytes, a sentence has none.
            $why = "$($said.Result) $(if ($size -lt 4KB -and [Array]::IndexOf($buffer, [byte]0, 0, [int]$size) -lt 0) { [Text.Encoding]::UTF8.GetString($buffer, 0, $size) })" -replace '\s+', ' '
            throw "Saving the distribution did not work. $(if ($why.Trim()) { "WSL says: $($why.Trim())" } else { "WSL gave no reason, only code $($run.ExitCode)." })"
        }
    } finally {
        # First WSL, with the wsl.exe that wsl.exe has started. Closing the file comes after it, because on a full drive that fails too.
        if (!$run.HasExited) { $run.Kill($true); $run.WaitForExit() }
        $run.Dispose()
        if ($target) { try { $target.Dispose() } catch { } }
        Write-Progress "Saving $Distribution" -Completed
    }
    [Convert]::ToHexString($hash.GetHashAndReset()).ToLowerInvariant()
}
function Assert-Written([string]$File, [string]$Digest, [string]$Source) {
    if ((Get-Sha256 $File) -ne $Digest) { throw "The drive has something else in $File than $Source gave out. Do not trust this drive. Check it, or choose another one." }
}

# Reads the whole archive, so a damaged end is found too.
function Assert-Archive([string]$File) {
    $ErrorActionPreference, $PSNativeCommandUseErrorActionPreference = 'Continue', $false
    $tar = if ($IsWindows) { Join-Path ([Environment]::SystemDirectory) 'tar.exe' } else { 'tar' }
    $found, $said, $wrong = @{}, 0, @()
    # Started in the folder, because tar.exe cannot open a path with such characters.
    Push-Location -LiteralPath (Split-Path -Parent $File)
    & $tar -tf "./$(Split-Path -Leaf $File)" 2>&1 | ForEach-Object {
        if ($_ -is [Management.Automation.ErrorRecord]) {
            $said++
            # tar.exe cannot show a name with characters that the language of Windows does not have, such as Japanese ones. It
            # says so, reads on to the end and then reports an error. In the archive the name is right.
            if ("$_" -notmatch "unreadable filename|can't be converted|Error exit delayed") { $wrong += "$_" }
        } elseif ($_ -cmatch '^(?:\./)?(etc/passwd|(?:usr/)?bin/bash|(?:etc|usr/lib)/os-release)$') { $found[$Matches[1]] = $true }
    }
    Pop-Location
    $wrong | Write-Host
    if ($LASTEXITCODE -and ($LASTEXITCODE -ne 1 -or $wrong -or !$said)) { throw "$File could not be read to its end." }
    if (!$found['etc/passwd'] -or !($found.Keys -like '*bash') -or !($found.Keys -like '*os-release')) { throw "$File is not a complete Linux system." }
    if ($File -notlike '*.tar') { return }
    # An archive ends with two empty blocks. One that was cut off between two files has none, and tar.exe says nothing about it.
    $end, $stream = [byte[]]::new(1024), [IO.File]::OpenRead($File)
    try {
        $null = $stream.Seek(-1024, 'End')
        $stream.ReadExactly($end, 0, 1024)
    } finally { $stream.Dispose() }
    if ($end -ne 0) { throw "The end of $File is missing." }
}

# WSL finishes a restore also when the script is gone, and nobody sets the login then. When its program ends, it takes everything back by itself.
function Import-Distribution([string]$File) {
    $ask = [Diagnostics.ProcessStartInfo]::new('wsl.exe')
    foreach ($word in '--import',$Distribution,$InstallDirectory,$File,'--version','2') { $ask.ArgumentList.Add($word) }
    $run = [Diagnostics.Process]::Start($ask)
    try {
        Join-Script $run
        while (!$run.WaitForExit(200)) { }
        if ($run.ExitCode -in 3010,1641) { throw 'Restoring needs a restart of Windows. Restart, then start this again.' }
        if ($run.ExitCode) { throw "Restoring did not work. It ended with code $($run.ExitCode). If WSL gave a reason, it stands above." }
    } finally {
        if (!$run.HasExited) { $run.Kill($true); $run.WaitForExit() }
        $run.Dispose()
    }
}
# WSL can have finished a restore whose script was stopped before it had set the login. Nobody can tell such a Linux from one that is in use.
# So this says what is there and which login it starts with, and changes nothing.
function Get-ExistingText([string]$File) {
    $id = if ([IO.File]::Exists($File)) { [IO.File]::ReadAllText($File).Trim() }
    $login, $now = 'NAME', ''
    try {
        $now = Invoke-Wsl 'Asking which login it starts with' @('-d',$Distribution,'--cd','/','--exec','id','-un') -Answer -Again $Distribution
        if ($now -eq 'root' -and $id -match '^[1-9]\d*$') { $login = Invoke-Wsl 'Looking up your login' @('-d',$Distribution,'-u','root','--cd','/','--exec','id','-un',$id) -Answer -Again $Distribution }
    } catch { }
    "$Distribution is already in $InstallDirectory. A restore that was stopped can have left it, or somebody uses it. Nothing was changed."
    if (!$now) { "It is not known which login it starts with. To see it, run: wsl -d $Distribution --exec id -un" }
    elseif ($now -ne 'root' -or $id -eq '0') { "It starts as $now. Start it with: wsl -d $Distribution" }
    else { "It starts as root. To start it with your own login, run: wsl --manage $Distribution --set-default-user $login" }
    'To restore this backup beside it, choose another name and another folder.'
}
# WSL starts a restored system as root. The backup knows the number of the login that it had. At the end the system itself
# says who it starts as, because its own wsl.conf can name a login too.
function Restore-Login([string]$File) {
    $id = if ([IO.File]::Exists($File)) { [IO.File]::ReadAllText($File).Trim() }
    if ($id -eq '0') { return }
    $login, $now, $problem = 'NAME', '', ''
    try {
        if ($id -match '^\d+$') {
            $login = Invoke-Wsl 'Looking up your login' @('-d',$Distribution,'-u','root','--cd','/','--exec','id','-un',$id) -Answer -Again $Distribution
            Invoke-Wsl 'Setting your login' @('--manage',$Distribution,'--set-default-user',$login) -Quiet -Again $Distribution
            Invoke-Wsl 'Closing the restored system' @('--terminate',$Distribution) -Quiet -Again $Distribution
        }
    } catch { $problem = $_.Exception.Message }
    try {
        $now = Invoke-Wsl 'Asking which login it starts with' @('-d',$Distribution,'--cd','/','--exec','id','-un') -Answer -Again $(if (!$problem) { $Distribution })
        Invoke-Wsl 'Closing the restored system' @('--terminate',$Distribution) -Quiet -Again $(if (!$problem) { $Distribution })
    } catch { if (!$problem) { $problem = $_.Exception.Message } }
    if ($now -and $now -ne 'root') { return }
    Write-Host $(if ($now) { "$Distribution starts as root." } else { "It is not known which login $Distribution starts with. To see it, run: wsl -d $Distribution --exec id -un" }) -ForegroundColor Yellow
    if ($problem) { Write-Host $problem -ForegroundColor Yellow }
    Write-Host "To start it with your own login, run: wsl --manage $Distribution --set-default-user $login" -ForegroundColor Yellow
}

function Find-Archive {
    $file = Get-FullPath $Backup '-Backup'
    if ([IO.Directory]::Exists($file)) {
        $files = @([IO.Directory]::GetFiles($file, '*.tar'))
        if ($files.Count -ne 1) { throw "Name one .tar file. $file has $($files.Count)." }
        $file = $files[0]
    }
    if ($file -notmatch '\.tar(\.xz|\.gz)?$' -or ![IO.File]::Exists($file)) { throw "There is no .tar backup at $file." }
    $file
}

if ($Action -eq 'Verify') {
    $file = Find-Archive
    $digest = Assert-Hash $file
    Assert-Archive $file
    Write-Host "The backup is complete: $file`nSHA-256 $digest" -ForegroundColor Green
    return
}

if (!$Distribution) { throw 'Add -Distribution with the name in WSL, such as CentOS10.' }
# From another program, a,b arrives as one text.
$Include = @($Include -split ',' | ForEach-Object Trim | Where-Object { $_ })
if (!(Get-Command wsl.exe -ErrorAction Ignore)) { throw 'Run this in PowerShell 7 on Windows with WSL installed.' }
$current = Get-Registration $Distribution
if ($Action -eq 'Restore') {
    if (!(Test-VirtualMachine)) { throw 'Windows cannot start Linux yet. Restart Windows and start this again. If it still fails, switch on virtualization in the firmware (BIOS or UEFI).' }
    $file = Find-Archive
    $InstallDirectory = Get-FullPath $InstallDirectory '-InstallDirectory'
    # The same command again finishes a restore that broke off.
    $again = $current -and $current.Unfinished -and $current.Folder -eq $InstallDirectory
    if ($current -and !$again) {
        if ($current.Folder -eq $InstallDirectory) { throw ((Get-ExistingText "$file.login") -join "`n") }
        throw "WSL already has a distribution named $Distribution. Choose another name."
    }
    if (!$again -and ([IO.File]::Exists($InstallDirectory) -or ([IO.Directory]::Exists($InstallDirectory) -and [IO.Directory]::GetFileSystemEntries($InstallDirectory)))) { throw "$InstallDirectory is not empty. Choose a new folder. If a restore that broke off has left something there, delete it." }
    Write-Host "Restoring $file as $Distribution in $InstallDirectory"
    Assert-Space $InstallDirectory ([IO.FileInfo]::new($file).Length) $file
    $null = Assert-Hash $file
    Assert-Archive $file
    if ($DryRun) { Write-Host 'The backup is good. Nothing was changed.'; return }
    if ($again) {
        # After a stop WSL takes everything back by itself, on a busy computer for more than a minute. Another window can also finish it.
        # As long as WSL works on it, WSL refuses to delete it. Then this waits and looks again.
        Write-Host "A restore of $Distribution was stopped. Deleting what is left"
        $watch, $told = [Diagnostics.Stopwatch]::StartNew(), $false
        for (; $current = Get-Registration $Distribution; Start-Sleep 2) {
            if (!$current.Unfinished) { throw ((Get-ExistingText "$file.login") -join "`n") }
            $run = Read-Wsl @('--unregister',$Distribution)
            if (!$run.Code -or !(Get-Registration $Distribution)) { break }
            if ($run.Reason -notmatch 'E_ILLEGAL_STATE_CHANGE' -or $watch.Elapsed.TotalSeconds -ge $WslPatience) { throw "Deleting what is left of $Distribution did not work. $($run.Reason)" }
            if (!$told) { Write-Host 'WSL still works on it. This waits until it is done.'; $told = $true }
        }
    }
    # WSL itself creates only the last folder of the path.
    $null = [IO.Directory]::CreateDirectory($InstallDirectory)
    Import-Distribution $file
    Restore-Login "$file.login"
    Write-Host "$Distribution is restored. Start it with: wsl -d $Distribution" -ForegroundColor Green
    Write-Host 'If you use external disks, connect them again and turn Auto-mount on again.'
    return
}

if (!$current) { throw "WSL has no distribution named $Distribution." }
if ($current.Unfinished -and $Action -ne 'Remove') { throw "Windows stopped while WSL installed or deleted $Distribution, so nobody can start it. Use -Action Remove, then install or restore it again." }
$Distribution = $current.Name
if ($Action -eq 'BringBack') {
    $file = Find-Archive
    if ($file -notlike '*.tar') { throw 'BringBack needs an uncompressed .tar backup.' }
    $null = Assert-Hash $file
    Assert-Archive $file
    Invoke-Data ([IO.Path]::GetDirectoryName($file)) (@($(if ($DryRun) { 'preview' } else { 'restore' }), [IO.Path]::GetFileName($file)) + $Include)
    return
}

if ($ConfirmDelete -and $ConfirmDelete -cne $Distribution) { throw "-ConfirmDelete has to be exactly $Distribution." }
function Test-Confirmed {
    $answer = if ($ConfirmDelete) { $ConfirmDelete } else { Read-Host "Type $Distribution to delete it, or press Enter to keep it" }
    $answer -ceq $Distribution
}
# WSL deletes the folder of a distribution. A disk of yours in it would be lost.
function Assert-NoOtherDisk {
    $others = @([IO.Directory]::GetFiles($current.Folder, '*.vhd*', 'AllDirectories') | Where-Object { $_ -match '\.vhdx?$' -and $_ -ne $current.Disk })
    if ($others) { throw "Other disks lie in the folder of $Distribution. Disconnect them and move them to another folder first:`n$($others -join "`n")" }
}
function Remove-Distribution {
    $now = Get-Registration $Distribution
    if (!$now -or $now.Id -ne $current.Id) { throw "$Distribution has changed since this started. Nothing was deleted." }
    # WSL can delete it and still answer too late.
    try { Invoke-Wsl 'Deleting the distribution' @('--unregister',$Distribution) } catch { if (Get-Registration $Distribution) { throw } }
    # WSL can leave its own icon behind. Anything else in the folder stays.
    $icon = Join-Path $current.Folder 'shortcut.ico'
    if ([IO.File]::Exists($icon)) { [IO.File]::Delete($icon) }
    if ([IO.Directory]::Exists($current.Folder) -and ![IO.Directory]::GetFileSystemEntries($current.Folder)) { [IO.Directory]::Delete($current.Folder) }
}
if ($Action -eq 'Remove') {
    Assert-NoOtherDisk
    $size = if ([IO.File]::Exists($current.Disk)) { ', {0:N1} GB' -f ([IO.FileInfo]::new($current.Disk).Length / 1GB) }
    Write-Host "This deletes $Distribution with everything in it, for good: $($current.Folder)$size"
    Write-Host 'There is no backup. If you want to keep something, press Enter and use -Action Backup first.'
    Write-Host 'External disks, backups and the tools folder stay.'
    if ($DryRun) { Write-Host 'Nothing was changed.'; return }
    if (!(Test-Confirmed)) { Write-Host "$Distribution was kept."; return }
    Remove-Distribution
    Write-Host "$Distribution is deleted." -ForegroundColor Green
    return
}

# Backup and Rebuild
$rebuild = $Action -eq 'Rebuild'
function Quote([string]$Text) { "'$($Text.Replace("'","''"))'" }
# After the deletion nobody can promise a connection. So what the new installation needs is on this computer and checked before
# anything stops. A preview loads nothing.
function Get-Installation {
    if (!$SetupFolder -and !$Image) {
        throw "Add -SetupFolder with the folder of the wsl-setup.ps1 that installs $Distribution again, or -Image with its installation file. To delete it without a new installation, use Backup and then Remove."
    }
    if ($Image) {
        $file = Get-FullPath $Image '-Image'
        if (!$DryRun) { $null = Assert-Hash $file }
        $install = "wsl --install --from-file $(Quote $file) --name $Distribution --location $(Quote $current.Folder)"
    } else {
        $home1 = Get-FullPath $SetupFolder '-SetupFolder'
        $script, $plan = (Join-Path $home1 'wsl-setup.ps1'), (Join-Path $home1 'setup.json')
        foreach ($one in $script, $plan) { if (![IO.File]::Exists($one)) { throw "There is no $([IO.Path]::GetFileName($one)) in $home1. Name the folder that installed $Distribution." } }
        $plan = [IO.File]::ReadAllText($plan) | ConvertFrom-Json -AsHashtable
        if ($plan['Distribution'] -ne $Distribution -or $plan['InstallDirectory'] -ne $current.Folder) {
            throw "The setup in $home1 is for $($plan['Distribution']) in $($plan['InstallDirectory']). $Distribution is in $($current.Folder)."
        }
        $file = if (!$DryRun) { & $script -Action Download | Select-Object -Last 1 }
        $install = "pwsh -NoProfile -ExecutionPolicy Bypass -File $(Quote $script) -Action Install"
    }
    if ("$file".StartsWith((Join-Path $current.Folder ''), [StringComparison]::OrdinalIgnoreCase)) { throw "The installation file is in the folder that is deleted. Move it first: $file" }
    [pscustomobject]@{ File=$file; Digest=$(if (!$DryRun) { Get-Sha256 $file }); Install=$install }
}
# What to do after the deletion. It lies beside the backup too, because the window can be closed and the computer can restart.
function Get-NextStep {
    $self = "pwsh -NoProfile -ExecutionPolicy Bypass -File $(Quote $PSCommandPath)"
    @"
Install it again with the same login, then bring your files back:
  $($new.Install)
  $self -Action BringBack -Distribution $Distribution -Backup $(Quote $folder)

If that does not work out, this brings everything back as it was. It needs no internet. If a new $Distribution is
there already, the first line removes it:
  $self -Action Remove -Distribution $Distribution
  $self -Action Restore -Distribution $Distribution -Backup $(Quote $folder) -InstallDirectory $(Quote $current.Folder)

"@
}
$folder = Join-Path (Get-FullPath $BackupDirectory '-BackupDirectory') "$Distribution-$(Get-Date -Format yyyyMMdd-HHmmss)"
$name = "$Distribution.tar"
if ($folder.StartsWith((Join-Path $current.Folder ''), [StringComparison]::OrdinalIgnoreCase)) { throw 'Choose a backup folder outside the folder of the distribution.' }
if ($rebuild) {
    Assert-NoOtherDisk
    $new = Get-Installation
    Write-Host $(if ($DryRun) { 'Before anything stops, the installation file for the new Linux is loaded and checked.' } else { "The new installation is ready: $($new.File)" })
}
Write-Host "Backing up $Distribution from $($current.Folder) to $folder"
$needed = [IO.FileInfo]::new($current.Disk).Length + 1GB
Assert-Space ([IO.Path]::GetDirectoryName($folder)) $needed $current.Disk
if ($rebuild) { Invoke-Data '/' (@('list') + $Include) }
if ($DryRun) { Write-Host 'Nothing was changed.'; return }
if ($rebuild -and $ConfirmDelete) { Write-Host "When the backup is complete and checked, $Distribution is deleted with everything in it." }
elseif ($rebuild) { Write-Host 'When the backup is complete and checked, you are asked for the name. Nothing is deleted before that.' }
Write-Host "Stopping $Distribution now. Its open programs end."

# Work that you save after the backup would be lost. So a thread of its own looks every second whether the distribution was opened,
# also while the question waits. Linux runs for some seconds after its last window. Keeping its disk file open would not work,
# because WSL itself uses the file as long as any other Linux runs.
function Start-Watch {
    $ask = [Diagnostics.ProcessStartInfo]::new('wsl.exe', '--list --running --quiet')
    $ask.CreateNoWindow = $ask.RedirectStandardInput = $ask.RedirectStandardOutput = $ask.RedirectStandardError = $true
    $seen = [hashtable]::Synchronized(@{ Opened=$false; End=$false })
    $thread = [powershell]::Create().AddScript({ param($Seen, $Ask, $Name)
        $ErrorActionPreference = 'Stop'
        while (!$Seen.End -and !$Seen.Opened) {
            $run = [Diagnostics.Process]::Start($Ask)
            $run.StandardInput.Close()
            $names = $run.StandardOutput.ReadToEnd() -replace "`0" -split "`n" | ForEach-Object Trim
            $null = $run.StandardError.ReadToEnd()
            $run.Dispose()
            if ($names -contains $Name) { $Seen.Opened = $true }
            [Threading.Thread]::Sleep(1000)
        }
    }).AddArgument($seen).AddArgument($ask).AddArgument($Distribution)
    @{ Seen=$seen; Thread=$thread; Ended=$thread.BeginInvoke().AsyncWaitHandle }
}
function Assert-StillClosed([switch]$Last) {
    if ($Last) { $watch.Seen.End = $true; $null = $watch.Ended.WaitOne($WslPatience * 1000) }
    if ($watch.Seen.Opened -or @(Get-RunningName $Distribution) -contains $Distribution) {
        throw "$Distribution was opened after its backup, so newer work could be missing in it. It was not deleted, and the backup stays. Close $Distribution and run Rebuild again."
    }
    if ($watch.Thread.InvocationStateInfo.State -ne $(if ($Last) { 'Completed' } else { 'Running' })) {
        throw "It is not known whether $Distribution was opened after its backup. It was not deleted, and the backup stays. Run Rebuild again."
    }
}
$watch = $null

$part = "$folder.partial"
New-PrivateFolder $part
try {
    if ($rebuild) {
        Invoke-Data $part (@('capture') + $Include)
        Assert-Space $part $needed $current.Disk
    }
    Invoke-Wsl 'Stopping the distribution' @('--terminate',$Distribution) -Quiet -Again $Distribution
    Write-Host 'Saving the distribution. This takes a few minutes, depending on its size'
    $digest = $null
    for ($try = 1; !$digest; $try++) {
        try { $digest = Save-Distribution (Join-Path $part $name) } catch {
            # Missed for a moment, as in Invoke-Linux. Nothing was given out yet.
            if ("$_" -notmatch 'WSL_E_DISTRO_NOT_FOUND' -or $try -eq 5 -or !(Test-WslName $Distribution)) { throw }
            [IO.File]::Delete((Join-Path $part $name))
            Start-Sleep 2
        }
    }
    if ($rebuild) { $watch = Start-Watch }
    Write-Host 'Reading the backup from the drive to check it'
    Assert-Written (Join-Path $part $name) $digest WSL
    Assert-Archive (Join-Path $part $name)
    Write-Kept (Join-Path $part "$name.sha256") "$digest  $name`n"
    Write-Kept (Join-Path $part "$name.login") "$($current.Login)`n"
    if ($rebuild) {
        # What Linux saved beside the archive has its SHA-256 from Linux.
        foreach ($list in [IO.Directory]::GetFiles($part, '*.sha256', 'AllDirectories')) {
            foreach ($row in [IO.File]::ReadAllLines($list)) {
                Assert-Written (Join-Path (Split-Path $list) $row.Substring(66)) $row.Substring(0,64) Linux
            }
        }
        Write-Kept (Join-Path $part 'next steps.txt') "$Distribution, backup of $(Get-Date -Format 'yyyy-MM-dd HH:mm').`n`n$(Get-NextStep)"
    }
    [IO.Directory]::Move($part, $folder)
    Sync-File (Join-Path $folder "$name.sha256")
} catch {
    if ($watch) { $watch.Seen.End = $true }
    Write-Host "The backup is not complete. $Distribution was not changed. You can delete $part." -ForegroundColor Yellow
    throw
}
Write-Host "The backup is complete and checked: $(Join-Path $folder $name)" -ForegroundColor Green
if (!$rebuild) { return }

# The question can wait for hours. The drive of the backup can be gone since, and so can the installation file.
function Assert-WayBack {
    $file = Join-Path $folder $name
    if (![IO.File]::Exists($file) -or [IO.FileInfo]::new($file).Length -ne $size -or (Get-SavedHash $file) -ne $digest) { throw "The backup is not there any more: $file. $Distribution was not deleted. Run Rebuild again." }
    if (![IO.File]::Exists($new.File) -or (Get-Sha256 $new.File) -ne $new.Digest) { throw "The installation file is not there any more, or it is damaged: $($new.File). $Distribution was not deleted. Run Rebuild again." }
}
$size = [IO.FileInfo]::new((Join-Path $folder $name)).Length
try {
    Assert-StillClosed
    if (!$ConfirmDelete) { Write-Host "Keep $Distribution closed until you have answered. The next step deletes it with everything in it." }
    if (!(Test-Confirmed)) { Write-Host "$Distribution was kept, and you can use it again. The backup stays too."; return }
    Assert-WayBack
    Assert-StillClosed -Last
} finally { $watch.Seen.End = $true }
Remove-Distribution
Write-Host "$Distribution is deleted. These lines also stand in $(Join-Path $folder 'next steps.txt')" -ForegroundColor Green
Write-Host (Get-NextStep)
