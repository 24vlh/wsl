#requires -Version 7.0
# Checks the backup scripts alone in an empty folder, with made-up commands in place of WSL.
# It runs on Windows and Linux and never touches a real distribution or disk.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
# In WSL the programs of Windows are in the path. Here nothing may reach the real WSL of this computer.
if (!$IsWindows) { $env:PATH = ($env:PATH -split ':' | Where-Object { $_ -notlike '/mnt/*' }) -join ':' }
$root = Split-Path -Parent $PSScriptRoot
$work = Join-Path ([IO.Path]::GetTempPath()) "wsl-recovery-test-$([guid]::NewGuid().ToString('N'))"
$only = Join-Path $work 'only recovery'
$null = New-Item -ItemType Directory $work
Copy-Item -Recurse (Join-Path $root 'scripts/recovery') $only

function Assert($Condition, [string]$Text) { if (!$Condition) { throw "[recovery] $Text" } }
function Assert-Refused([scriptblock]$Action, [string]$Reason) {
    try { $null = & $Action *>&1 } catch { Assert ($_.Exception.Message -like "*$Reason*") "Expected '$Reason', got: $($_.Exception.Message)"; return }
    throw "[recovery] Not refused: $Reason"
}
function Get-Hash([string]$File) { (Get-FileHash -LiteralPath $File).Hash.ToLowerInvariant() }
function Get-Entries([string]$Folder) { @(Get-ChildItem -LiteralPath $Folder -Recurse | ForEach-Object Name | Sort-Object) -join ' ' }

try {
    $disks = Join-Path $only 'wsl-disk-backup.ps1'
    $distros = Join-Path $only 'wsl-backup.ps1'
    foreach ($script in $disks, $distros) {
        $help = & $script -Help *>&1 | Out-String
        Assert ($help -match '-Action' -and (& $script *>&1 | Out-String) -eq $help) "$script help"
    }

    # Disk files
    $disk = Join-Path $work 'data.vhdx'
    [IO.File]::WriteAllBytes($disk, [Text.Encoding]::ASCII.GetBytes('vhdxfile') + [byte[]](1..200) * 50)
    [IO.File]::WriteAllText("$disk.uuid", "11111111-2222-3333-4444-555555555555`n")
    $backups = Join-Path $work 'disk backups'
    & $disks -Action Backup -Path $disk -BackupDirectory $backups -DryRun *>&1 | Out-Null
    Assert (!(Test-Path $backups)) 'A dry run wrote something'
    & $disks -Action Backup -Path $disk -BackupDirectory $backups *>&1 | Out-Null
    $folder = (Get-ChildItem $backups).FullName
    Assert ((Get-Entries $folder) -eq 'data.vhdx data.vhdx.sha256 data.vhdx.uuid') 'Files in the backup'
    Assert ([IO.File]::ReadAllText((Join-Path $folder 'data.vhdx.sha256')) -ceq "$(Get-Hash $disk)  data.vhdx`n") 'SHA-256 file'
    & $disks -Action Verify -Path $folder *>&1 | Out-Null
    $back = Join-Path $work 'back/again.vhdx'
    & $disks -Action Restore -Path $folder -Destination $back *>&1 | Out-Null
    Assert ((Get-Hash $back) -eq (Get-Hash $disk) -and (Test-Path "$back.uuid")) 'Restored disk'
    Assert-Refused { & $disks -Action Restore -Path $folder -Destination $back } 'already exists'
    Assert-Refused { & $disks -Action Backup -Path (Join-Path $work 'none.vhdx') -BackupDirectory $backups } 'Choose an existing .vhdx'
    # On Windows a connected disk is open, and so is this one.
    $open = [IO.File]::Open($disk, 'Open', 'ReadWrite', 'None')
    try { Assert-Refused { & $disks -Action Backup -Path $disk -BackupDirectory (Join-Path $work 'in use') } 'is in use' } finally { $open.Dispose() }
    Assert (!(Get-ChildItem (Join-Path $work 'in use'))) 'A refused backup left a folder'
    $copy = Join-Path $folder 'data.vhdx'
    $bytes = [IO.File]::ReadAllBytes($copy)
    $bytes[99] = 0
    [IO.File]::WriteAllBytes($copy, $bytes)
    Assert-Refused { & $disks -Action Verify -Path $folder } 'is damaged'
    Assert-Refused { & $disks -Action Restore -Path $folder -Destination (Join-Path $work 'bad.vhdx') } 'is damaged'
    Assert (!(Get-ChildItem $work -Filter 'bad.vhdx*')) 'A damaged backup was restored'
    [IO.File]::WriteAllText((Join-Path $work 'text.vhdx'), 'just some text')
    Assert-Refused { & $disks -Action Backup -Path (Join-Path $work 'text.vhdx') -BackupDirectory $backups } 'is not a VHDX file'

    # Without its SHA-256 file a backup is not trusted. Two disks in one folder have to be named.
    $loose = Join-Path $work 'loose'
    $null = New-Item -ItemType Directory $loose
    foreach ($name in 'one.vhdx','two.vhdx') { Copy-Item $disk (Join-Path $loose $name) }
    Assert-Refused { & $disks -Action Verify -Path $loose } 'There is no SHA-256'
    Assert-Refused { & $disks -Action Restore -Path $loose -Destination (Join-Path $work 'one.vhdx') } 'has 2 disks'

    # Distributions
    $system = Join-Path $work 'system'
    foreach ($entry in 'etc/passwd','usr/bin/bash','usr/lib/os-release') {
        $null = New-Item -ItemType Directory -Force (Split-Path -Parent (Join-Path $system $entry))
        [IO.File]::WriteAllText((Join-Path $system $entry), "made up`n")
    }
    $good, $bad = (Join-Path $work 'good.tar'), (Join-Path $work 'bad.tar')
    # A name that tar.exe cannot show in most languages of Windows. It says so, reads on and then reports an error.
    $strange = "usr/$([char]0x65E5)$([char]0x672C)"
    [IO.File]::WriteAllText((Join-Path $system $strange), 'a file with a Japanese name')
    # The archive of a real backup comes from Linux. tar.exe itself crashes when it has to write such a name.
    function Save-Archive([string]$File, [string[]]$Entries) {
        $writer = [Formats.Tar.TarWriter]::new([IO.File]::Create($File), $false)
        try { foreach ($entry in $Entries) { $writer.WriteEntry((Join-Path $system $entry), $entry) } } finally { $writer.Dispose() }
    }
    if (!$IsWindows) {
        $global:RealTar = @(Get-Command tar -CommandType Application)[0].Source
        function global:tar {
            & $RealTar @args
            Write-Error 'tar.exe: Archive entry has empty or unreadable filename ... skipping' -ErrorAction Continue
            Write-Error 'tar.exe: Error exit delayed from previous errors.' -ErrorAction Continue
            $global:LASTEXITCODE = 1
        }
    }
    Save-Archive $good 'etc/passwd', $strange, 'usr/bin/bash', 'usr/lib/os-release'
    Save-Archive $bad 'etc/passwd'
    $home1 = Join-Path $work 'install/Example10'
    $null = New-Item -ItemType Directory $home1
    [IO.File]::WriteAllText((Join-Path $home1 'ext4.vhdx'), 'the system disk')
    $global:Fake = @{ Calls=[Collections.Generic.List[string]]::new(); Registered=@{ Example10=$home1 }; Running=''; Opened=$false; Gives='all'; Moment=0; Damaged=$false; Offline=$false; Waits=$false; Tar=$good; Fail=''; Code=1; Reason=''; Late=0; Waited=0; Patient=$true; Takes='all'; Login='tester'; Answer=''; Disk=$null; Meanwhile={} }
    [IO.File]::AppendAllText((Join-Path $only 'wsl-recovery-lib.ps1'), @'

function Test-WslName([string]$Name) { [bool]$Fake.Registered[$Name] }
function Test-VirtualMachine { !$Fake.Waits }
function Start-Sleep { $Fake.Waited++; if ($Fake.Moment -and !--$Fake.Moment) { $Fake.Gives = 'all' }; if (!$Fake.Patient) { Set-Variable WslPatience 0 -Scope Script } }
function Get-Registration([string]$Name) {
    if ($Fake.Registered[$Name]) { [pscustomobject]@{ Id="{$Name}"; Name='Example10'; Folder=$Fake.Registered[$Name]; Login=1000; Disk=(Join-Path $Fake.Registered[$Name] 'ext4.vhdx'); Unfinished=$Name -in $Fake['Unfinished'] } }
}
'@)
    function global:wsl.exe {
        $null = @($input)
        $line = $args -join ' '
        $Fake.Calls.Add($line)
        $global:LASTEXITCODE = 0
        # WSL still works on it and refuses to delete it.
        if ($args[0] -eq '--unregister' -and $Fake['Busy']) {
            'An install, uninstall, or conversion is in progress for this distribution. Error code: Wsl/Service/UnregisterDistro/E_ILLEGAL_STATE_CHANGE'
            $global:LASTEXITCODE = -1; if (!--$Fake.Busy) { $null = . $Fake.Then }; return
        }
        if ($Fake.Fail -and $line -match $Fake.Fail) {
            if ($Fake.Reason) { $Fake.Reason }
            if ($args[0] -eq '--unregister') { $null = $Fake.Registered.Remove($args[1]) }
            $global:LASTEXITCODE = $Fake.Code
            if ($Fake.Late -and !--$Fake.Late) { $Fake.Fail = '' }
            return
        }
        switch ($args[0]) {
            '--unregister' { Set-Running; [IO.File]::Delete((Join-Path $Fake.Registered[$args[1]] 'ext4.vhdx')); $null = $Fake.Registered.Remove($args[1]) }
            '-d' {
                if ($line -match ' -u root --cd / --exec id -un 1000$') { 'tester' } elseif ($line -match ' id -un$') { $Fake.Login }
                # The part in Linux saves a volume with the SHA-256 that it had there.
                elseif ($line -match ' --cd (.+) --exec python3 .* capture') {
                    $folder = (New-Item -ItemType Directory (Join-Path $Matches[1] 'volumes')).FullName
                    [IO.File]::WriteAllText((Join-Path $folder 'one.tar'), 'a volume')
                    [IO.File]::WriteAllText((Join-Path $folder 'one.sha256'), "$(Get-Hash (Join-Path $folder 'one.tar'))  one.tar`n")
                    if ($Fake.Damaged) { [IO.File]::WriteAllText((Join-Path $folder 'one.tar'), 'a Volume') }
                }
            }
            '--list' { if ($Fake.Running) { $Fake.Running } else { 'Es werden keine Distributionen ausgeführt.'; $global:LASTEXITCODE = -1 } }
        }
    }
    # The thread that watches starts a program of its own, so it gets one here that reads the names from a file and notes them.
    $list, $running, $asked = (Join-Path $work 'list.ps1'), (Join-Path $work 'running.txt'), (Join-Path $work 'asked.txt')
    [IO.File]::WriteAllText($list, "`$names = [IO.File]::ReadAllText('$running'); `$names; [IO.File]::AppendAllText('$asked', `"<`$names>`")")
    $text = [IO.File]::ReadAllText($distros)
    # WSL gives the archive out through its output, so that is a program of its own too. It can break off, or end early without a word.
    $gives = Join-Path $work 'gives.ps1'
    [IO.File]::WriteAllText($gives, @'
param([string]$Tar, [string]$How)
$out = [Console]::OpenStandardOutput(); $all = [IO.File]::ReadAllBytes($Tar)
if ($How -eq 'missed') { [Console]::Write('Error code: Wsl/Service/ReadDistroConfig/WSL_E_DISTRO_NOT_FOUND'); exit 255 }
if ($How -eq 'fails') { [Console]::Write('The reason of WSL'); exit 1 }
# wsl.exe starts another wsl.exe that does the work. Both wait until somebody reads.
if ($How -eq 'waits') {
    $worker = Start-Process pwsh '-NoProfile -NonInteractive -Command Start-Sleep 120' -PassThru
    [IO.File]::WriteAllLines((Join-Path $PSScriptRoot 'process.txt'), [string[]]@($PID, $worker.Id))
    $out.Write($all, 0, 2000); $out.Flush(); Start-Sleep 120
}
$size = switch ($How) { 'breaks' { 2000 } 'short' { 2000 } 'unended' { $all.Length - 1024 } default { $all.Length } }
$out.Write($all, 0, $size); $out.Flush(); exit $(if ($How -eq 'breaks') { 255 } else { 0 })
'@)
    $given = $text.Replace('::new(''wsl.exe'', "--export $Distribution -")', '::new(''pwsh'', "-NoProfile -NonInteractive -File `"' + $gives + '`" `"$($Fake.Tar)`" $($Fake.Gives)$($Fake.Calls.Add("--export $Distribution -"); if ($Fake.Opened) { Set-Running Other, Example10 })")')
    Assert ($given -cne $text) 'The place where the script gets the archive from WSL'
    $text = $given
    # A restore starts a program of its own too. This one ends at once, or works until somebody ends it.
    $takes = Join-Path $work 'takes.ps1'
    [IO.File]::WriteAllText($takes, @'
[IO.File]::WriteAllText((Join-Path $PSScriptRoot 'words.txt'), ($args[1..($args.Count - 1)] -join ' '))
if ($args[0] -eq 'works') { [IO.File]::WriteAllText((Join-Path $PSScriptRoot 'process.txt'), "$PID"); Start-Sleep 120 }
exit $(if ($args[0] -eq 'fails') { 1 } else { 0 })
'@)
    function global:Set-Import([string]$Name, [string]$Folder) {
        Assert (Test-Path -LiteralPath (Split-Path $Folder)) 'WSL cannot find the path'
        if ($Fake.Takes -ne 'fails') { $Fake.Registered[$Name] = $Folder }
    }
    $given = $text.Replace("::new('wsl.exe')", "::new('pwsh'); Set-Import `$Distribution `$InstallDirectory; foreach (`$word in '-NoProfile','-NonInteractive','-File','$takes',`$Fake.Takes) { `$ask.ArgumentList.Add(`$word) }")
    $given = $given.Replace('if ($run.ExitCode -in 3010', "`$Fake.Calls.Add([IO.File]::ReadAllText('$(Join-Path $work 'words.txt')')); if (`$run.ExitCode -in 3010")
    Assert ($given.Length -gt $text.Length + 300) 'The place where the script gives the archive to WSL'
    $text = $given
    # Nothing here may reach the real WSL of this computer. A program that the script starts itself does not see the made-up command.
    Assert ($given.Replace("::new('wsl.exe', '--list --running --quiet')", '') -cnotmatch "(::new|Start)\('wsl") 'The script starts WSL in a place that this test does not know'
    $watched = $text.Replace("::new('wsl.exe', '--list --running --quiet')", "::new('pwsh', '-NoProfile -NonInteractive -File `"$list`"')")
    Assert ($watched -cne $text) 'The place where the script starts WSL to watch'
    [IO.File]::WriteAllText($distros, $watched)
    # WSL holds the disk files of all distributions, also of those that have ended, as long as one of them runs.
    function global:Set-Running([string[]]$Names) {
        $Fake.Running = $Names
        [IO.File]::WriteAllText($running, $Names -join "`n")
        if ($Fake.Disk) { $Fake.Disk.Dispose(); $Fake.Disk = $null }
        if ($Names) { $Fake.Disk = [IO.File]::Open((Join-Path $home1 'ext4.vhdx'), 'Open', 'ReadWrite', 'None') }
    }
    # Waits until the thread has got an answer with this name in it.
    function global:Wait-Watch([string]$Name) {
        $from = if ([IO.File]::Exists($asked)) { [IO.File]::ReadAllText($asked).Length } else { 0 }
        for ($i = 0; $i -lt 600; $i++) {
            if ([IO.File]::Exists($asked) -and [IO.File]::ReadAllText($asked).Substring($from) -like "*$Name*>") { return }
            [Threading.Thread]::Sleep(50)
        }
        throw "Nobody looks whether $Name is opened"
    }
    function global:Read-Host { $Fake.Calls.Add('question'); $null = . $Fake.Meanwhile; $Fake.Answer }
    Set-Running
    $sets = Join-Path $work "backups of $([char]0x218)tefan"
    Assert-Refused { & $distros -Action Backup -Distribution None -BackupDirectory $sets } 'no distribution named None'
    Assert-Refused { & $distros -Action Backup -Distribution Example10 -BackupDirectory $home1 } 'outside the folder'
    & $distros -Action Backup -Distribution Example10 -BackupDirectory $sets -DryRun *>&1 | Out-Null
    Assert (!(Test-Path $sets) -and !$Fake.Calls.Count) 'A dry run changed something'

    # Two backups on one day, in a folder where you may change files but no rights and owners, as on most other drives
    if ($IsWindows) {
        $null = New-Item -ItemType Directory $sets
        $null = icacls.exe $sets /inheritance:r /grant "*$([Security.Principal.WindowsIdentity]::GetCurrent().User.Value):(OI)(CI)M"
        Assert (!$LASTEXITCODE) 'The rights of the test folder'
    }
    & $distros -Action Backup -Distribution example10 -BackupDirectory $sets *>&1 | Out-Null
    Start-Sleep -Milliseconds 1100
    & $distros -Action Backup -Distribution Example10 -BackupDirectory $sets *>&1 | Out-Null
    $folders = @(Get-ChildItem $sets | Sort-Object Name)
    Assert ($folders.Count -eq 2 -and $folders[0].Name -match '^Example10-\d{8}-\d{6}$') "Backups on one day: $($folders.Name)"
    Assert ([IO.File]::ReadAllText((Join-Path $folders[1] 'Example10.tar.sha256')) -ceq "$(Get-Hash $good)  Example10.tar`n") 'SHA-256 file'
    Assert ([IO.File]::ReadAllText((Join-Path $folders[1] 'Example10.tar.login')) -ceq "1000`n") 'The login in the backup'
    Assert (!($Fake.Calls -match 'python3|--unregister')) 'A backup did more than it should'
    & $distros -Action Verify -Backup $folders[0] *>&1 | Out-Null
    if ($IsWindows) {
        $rights = Get-Acl $folders[0]
        Assert ($rights.AreAccessRulesProtected -and @($rights.Access).Count -eq 2) 'Others can read the backup'
    }

    # Restoring under a new name
    Assert-Refused { & $distros -Action Restore -Distribution Example10 -Backup $folders[0] -InstallDirectory (Join-Path $work 'x') } 'already has a distribution'
    Assert-Refused { & $distros -Action Restore -Distribution Copy -Backup $folders[0] -InstallDirectory $home1 } 'is not empty'
    $Fake.Waits = $true
    Assert-Refused { & $distros -Action Restore -Distribution Copy -Backup $folders[0] -InstallDirectory (Join-Path $work 'early') } 'Restart Windows and start this again'
    Assert (!(Test-Path (Join-Path $work 'early'))) 'A restore before the restart leaves a folder'
    $Fake.Waits = $false
    $Fake.Calls.Clear()
    $said = & $distros -Action Restore -Distribution Copy -Backup $folders[0] -InstallDirectory (Join-Path $work 'copy') *>&1 | Out-String
    Assert (($Fake.Calls -join '; ') -ceq "--import Copy $(Join-Path $work 'copy') $(Join-Path $folders[0] 'Example10.tar') --version 2; -d Copy -u root --cd / --exec id -un 1000; --manage Copy --set-default-user tester; --terminate Copy; -d Copy --cd / --exec id -un; --terminate Copy" -and $said -notmatch 'starts as root') "Restore: $($Fake.Calls -join '; ')"
    # Windows stopped while WSL restored it. The same command deletes what is left and restores again. Everything else names the way out.
    $Fake.Unfinished = @('Copy')
    $Fake.Calls.Clear()
    $null = New-Item -Force (Join-Path $work 'copy' 'ext4.vhdx')
    foreach ($step in 'Backup','Rebuild') { Assert-Refused { & $distros -Action $step -Distribution Copy -BackupDirectory $sets } 'nobody can start it. Use -Action Remove, then install or restore it again' }
    Assert-Refused { & $distros -Action Restore -Distribution Copy -Backup $folders[0] -InstallDirectory (Join-Path $work 'elsewhere') } 'already has a distribution'
    & $distros -Action Restore -Distribution Copy -Backup $folders[0] -InstallDirectory (Join-Path $work 'copy') -DryRun *>&1 | Out-Null
    Assert (!$Fake.Calls.Count) "Something ran for an unfinished one: $($Fake.Calls -join '; ')"
    $said = & $distros -Action Restore -Distribution Copy -Backup $folders[0] -InstallDirectory (Join-Path $work 'copy') *>&1 | Out-String
    Assert ($Fake.Calls[0] -ceq '--unregister Copy' -and $Fake.Calls[1] -clike '--import Copy *' -and $said -match 'Copy is restored') "Restore after a stop: $($Fake.Calls -join '; ') $said"
    # WSL was still at work. It takes everything back, or it finishes the copy without the login.
    $again = { & $distros -Action Restore -Distribution Copy -Backup $folders[0] -InstallDirectory (Join-Path $work 'copy') }
    $Fake.Calls.Clear(); $Fake.Busy, $Fake.Then = 40, { $Fake.Registered.Remove('Copy') }
    $said = & $again *>&1 | Out-String
    Assert ($Fake.Calls[0] -ceq '--unregister Copy' -and $Fake.Calls[40] -clike '--import Copy *' -and $said -match 'WSL still works on it[\s\S]*Copy is restored') "Restore while WSL takes it back: $($Fake.Calls -join '; ') $said"
    $Fake.Busy, $Fake.Then, $Fake.Login = 3, { $Fake.Unfinished = @() }, 'root'
    Assert-Refused $again 'run: wsl --manage Copy --set-default-user tester'
    Assert ($Fake.Registered.Copy -and !$Fake.Busy) 'A copy that WSL finished meanwhile was deleted'
    $Fake.Unfinished = @('Copy'); $Fake.Busy, $Fake.Patient, $Fake.Then = 9, $false, { }
    Assert-Refused $again 'Deleting what is left of Copy did not work. WSL says: An install'
    Assert ($Fake.Busy -eq 7) "It waits for ever or gives up at once: $($Fake.Busy)"
    $Fake.Busy, $Fake.Patient, $Fake.Unfinished = 0, $true, @()
    $Fake.Calls.Clear()
    # A finished copy at the same place can be in use. The answer names its login and the missing command, and nothing is changed.
    foreach ($case in @('root', 'It starts as root. To start it with your own login, run: wsl --manage Copy --set-default-user tester'), @('tester', 'It starts as tester. Start it with: wsl -d Copy')) {
        $Fake.Login = $case[0]; Assert-Refused $again $case[1]; Assert-Refused $again 'Nothing was changed'
    }
    $Fake.Fail, $Fake.Code, $Fake.Reason = ' id -un$', 1, 'The reason of WSL'; Assert-Refused $again 'It is not known which login it starts with'
    $Fake.Fail, $Fake.Reason, $Fake.Login = '', '', 'tester'
    Assert (!($Fake.Calls -match '^--(import|unregister|manage|terminate)')) "A finished copy was changed: $($Fake.Calls -join '; ')"
    $Fake.Takes = 'fails'
    Assert-Refused { & $distros -Action Restore -Distribution Fails -Backup $folders[0] -InstallDirectory (Join-Path $work 'fails') } 'Restoring did not work. It ended with code 1'
    $Fake.Takes = 'all'
    # When the script is stopped in the middle, the program of WSL ends with it, so WSL takes the copy back.
    $Fake.Takes = 'works'
    $stopped = [powershell]::Create()
    $null = $stopped.AddScript({ param($Script, $Backup, $Folder, $State) $global:Fake = $State; function global:wsl.exe {}; function global:Assert {}; function global:Set-Import {}
        & $Script -Action Restore -Distribution Stopped -Backup $Backup -InstallDirectory $Folder }).AddArgument($distros).AddArgument($folders[0]).AddArgument((Join-Path $work 'stopped')).AddArgument($Fake)
    $process = Join-Path $work 'process.txt'; $run = $stopped.BeginInvoke()
    for ($i = 0; !(Test-Path $process) -and $i -lt 300; $i++) { [Threading.Thread]::Sleep(100) }
    Assert (Test-Path $process) 'The restore never reached WSL'
    $worker = [Diagnostics.Process]::GetProcessById([int][IO.File]::ReadAllText($process))
    $stopped.Stop(); $ended = $worker.WaitForExit(5000)
    if (!$ended) { $worker.Kill() }
    Assert $ended 'WSL goes on after the restore was stopped'
    $stopped.Dispose(); [IO.File]::Delete($process); $Fake.Takes = 'all'
    $Fake.Unfinished = @()
    $Fake.Calls.Clear()
    # One file with its SHA-256 beside it
    $old = Join-Path $work 'Example10-2026.08.08.tar'
    Copy-Item $good $old
    [IO.File]::WriteAllText("$old.sha256", "$((Get-FileHash $old).Hash)  Example10-2026.08.08.tar")
    $Fake.Login = 'root'
    $said = & $distros -Action Restore -Distribution Old -Backup $old -InstallDirectory (Join-Path $work 'not there yet' 'old') *>&1 | Out-String
    Assert ($said -match 'Old starts as root\.[\s\S]*wsl --manage Old --set-default-user NAME') "A backup that does not know the login: $said"
    # The copy itself says who it starts as. Its wsl.conf can name the login, so a late answer of WSL is no reason to call it root.
    $Fake.Code, $Fake.Reason, $Fake.Login = -1, 'Error code: Wsl/Service/WSAETIMEDOUT', 'tester'
    $Fake.Fail, $Fake.Late, $Fake.Waited = ' id -un 1000$', 2, 0
    $said = & $distros -Action Restore -Distribution Late -Backup $folders[0] -InstallDirectory (Join-Path $work 'late') *>&1 | Out-String
    Assert ($Fake.Waited -eq 2 -and $Fake.Calls -ccontains '--manage Late --set-default-user tester' -and $said -notmatch 'as root|not known') "A late answer: $said"
    $Fake.Patient, $Fake.Late, $Fake.Fail = $false, 0, ' id -un 1000$'
    $said = & $distros -Action Restore -Distribution Later -Backup $folders[0] -InstallDirectory (Join-Path $work 'later') *>&1 | Out-String
    Assert ($said -notmatch 'as root|not known' -and $said -match 'is restored') "The copy starts as tester: $said"
    $Fake.Fail = ' id -un'
    $said = & $distros -Action Restore -Distribution Last -Backup $folders[0] -InstallDirectory (Join-Path $work 'last') *>&1 | Out-String
    Assert ($said -match 'It is not known which login Last starts with' -and $said -match 'did not answer in time.*WSAETIMEDOUT' -and $said -notmatch 'as root') "It says something that it does not know: $said"
    $Fake.Patient, $Fake.Fail, $Fake.Reason, $Fake.Code = $true, '', '', 1
    Copy-Item $bad $old -Force
    Assert-Refused { & $distros -Action Restore -Distribution Older -Backup $old -InstallDirectory (Join-Path $work 'older') } 'is damaged'
    # One that is cut off is refused, although a name in it cannot be shown either.
    [IO.File]::WriteAllBytes((Join-Path $system 'etc/large'), [byte[]]::new(100000))
    Save-Archive $old $strange, 'usr/bin/bash', 'usr/lib/os-release', 'etc/passwd', 'etc/large'
    $file = [IO.File]::OpenWrite($old); $file.SetLength($file.Length - 40000); $file.Dispose()
    [IO.File]::WriteAllText("$old.sha256", "$((Get-FileHash $old).Hash)  Example10-2026.08.08.tar")
    Assert-Refused { & $distros -Action Verify -Backup $old } 'could not be read to its end'

    # Rebuild begins only when the new installation is ready: a setup for this distribution whose installation file is here.
    $setup, $image = (Join-Path $work "the setup's folder"), (Join-Path $work 'images/new.wsl')
    $new = @{ SetupFolder=$setup }
    $null = New-Item -ItemType Directory $setup, (Split-Path $image)
    [IO.File]::WriteAllText($image, 'an installation file')
    $plan = Join-Path $setup 'setup.json'
    $sets = Join-Path $work 'never'
    $Fake.Calls.Clear()
    $refuses = { param($With, $Reason) Assert-Refused { & $distros -Action Rebuild @With -Distribution Example10 -BackupDirectory $sets -ConfirmDelete Example10 } $Reason }
    & $refuses @{} 'Add -SetupFolder'
    & $refuses $new 'There is no wsl-setup.ps1 in'
    [IO.File]::WriteAllText((Join-Path $setup 'wsl-setup.ps1'), "param([string]`$Action)`nif (`$Action -ne 'Download') { throw 'Something else' }`nif (`$Fake.Offline) { throw 'The list does not answer.' }`nWrite-Host 'Loading'`n'$image'")
    & $refuses $new 'There is no setup.json in'
    [IO.File]::WriteAllText($plan, (@{ Distribution='Other'; InstallDirectory=$home1 } | ConvertTo-Json))
    & $refuses $new 'is for Other in'
    [IO.File]::WriteAllText($plan, (@{ Distribution='Example10'; InstallDirectory=$work } | ConvertTo-Json))
    & $refuses $new "Example10 is in $home1"
    [IO.File]::WriteAllText($plan, (@{ Distribution='Example10'; InstallDirectory=$home1 } | ConvertTo-Json))
    $Fake.Offline = $true
    & $refuses $new 'The list does not answer.'
    $Fake.Offline = $false
    & $refuses @{ Image=$image } 'There is no SHA-256'
    [IO.File]::WriteAllText("$image.sha256", "$('0' * 64)  new.wsl")
    & $refuses @{ Image=$image } 'is damaged'
    [IO.File]::WriteAllText("$image.sha256", "$(Get-Hash $image)  new.wsl")
    $within = Join-Path $home1 'new.wsl'
    Copy-Item $image $within; Copy-Item "$image.sha256" "$within.sha256"
    & $refuses @{ Image=$within } 'is in the folder that is deleted'
    Remove-Item $within, "$within.sha256"
    Assert (!$Fake.Calls.Count -and !(Test-Path $sets)) "It began without a way forward: $($Fake.Calls -join '; ')"

    # A failed or incomplete backup never counts as one, and nothing is deleted.
    $Fake.Calls.Clear()
    $sets = Join-Path $work 'failed'
    $Fake.Tar = $bad
    Assert-Refused { & $distros -Action Rebuild @new -Distribution Example10 -BackupDirectory $sets -ConfirmDelete Example10 } 'not a complete Linux system'
    $Fake.Tar = $good
    foreach ($row in @('fails','Saving the distribution did not work. WSL says: The reason of WSL'), @('breaks','Saving the distribution did not work. WSL gave no reason, only code 255'),
        @('short','could not be read to its end'), @('unended','is missing')) {
        $Fake.Gives = $row[0]
        Start-Sleep -Milliseconds 1100
        Assert-Refused { & $distros -Action Rebuild @new -Distribution Example10 -BackupDirectory $sets -ConfirmDelete Example10 } $row[1]
    }
    # The drive fills up. Then closing the file fails too, and the error still names the reason. If the program of WSL went on, WSL would
    # keep the Linux locked.
    Add-Type @'
public sealed class FullDrive : System.IO.FileStream {
    public FullDrive(string path) : base(path, System.IO.FileMode.CreateNew) { }
    static void Full() { throw new System.IO.IOException("There is not enough space on the disk"); }
    public override void Write(byte[] data, int from, int count) { Full(); }
    protected override void Dispose(bool all) { base.Dispose(all); if (all) Full(); }
}
'@
    $kept, $process = [IO.File]::ReadAllText($distros), (Join-Path $work 'process.txt')
    $full = $kept.Replace("[IO.File]::Open(`$File, 'CreateNew', 'Write', 'None')", '[FullDrive]::new($File)')
    Assert ($full -cne $kept) 'The place where the script opens the backup'
    [IO.File]::WriteAllText($distros, $full)
    $Fake.Gives = 'waits'
    Start-Sleep -Milliseconds 1100
    Assert-Refused { & $distros -Action Rebuild @new -Distribution Example10 -BackupDirectory $sets -ConfirmDelete Example10 } 'Writing the backup did not work. There is not enough space on the disk'
    foreach ($id in [IO.File]::ReadAllLines($process)) { Assert (!(Get-Process -Id $id -ErrorAction Ignore)) "WSL still gives out the archive: $id" }
    [IO.File]::WriteAllText($distros, $kept)
    # While another distribution is deleted, WSL misses this one for a moment. Then it is asked again, five times at most.
    $missed = Join-Path $work 'missed'
    $Fake.Gives = 'missed'
    $Fake.Calls.Clear()
    Assert-Refused { & $distros -Action Backup -Distribution Example10 -BackupDirectory $missed } 'WSL_E_DISTRO_NOT_FOUND'
    Assert (@($Fake.Calls -like '--export*').Count -eq 5) "Asked for the archive: $($Fake.Calls -join '; ')"
    $Fake.Moment = 2
    Start-Sleep -Milliseconds 1100
    $null = & $distros -Action Backup -Distribution Example10 -BackupDirectory $missed *>&1
    $copy = @(Get-ChildItem $missed -Directory | Where-Object Name -NotLike '*.partial')
    Assert ($copy.Count -eq 1 -and (Get-Hash (Join-Path $copy[0] 'Example10.tar')) -eq (Get-Hash $good)) 'WSL missed it for a moment, and there is no backup'
    $Fake.Moment = 0
    $Fake.Gives = 'all'
    # The drive changes one byte while the backup is written. What is on it still reads well to its end, so only the SHA-256 of WSL shows it.
    $spoiled = Join-Path $only 'spoiled.ps1'
    $all = [IO.File]::ReadAllText($distros)
    [IO.File]::WriteAllText($spoiled, $all.Replace('$target.Write($buffer, 0, $count)', '$buffer[515] = $buffer[515] -bxor 1; $target.Write($buffer, 0, $count)'))
    Assert ([IO.File]::ReadAllText($spoiled) -cne $all) 'The place where the script writes'
    foreach ($job in 'Backup','Rebuild') {
        $more = if ($job -eq 'Rebuild') { $new + @{ ConfirmDelete='Example10' } } else { @{} }
        Start-Sleep -Milliseconds 1100
        Assert-Refused { & $spoiled -Action $job @more -Distribution Example10 -BackupDirectory $sets } 'The drive has something else in'
    }
    $Fake.Damaged = $true
    Start-Sleep -Milliseconds 1100
    Assert-Refused { & $distros -Action Rebuild @new -Distribution Example10 -BackupDirectory $sets -ConfirmDelete Example10 } 'something else in *one.tar than Linux gave out'
    $Fake.Damaged = $false
    $Fake.Fail = 'capture'
    Start-Sleep -Milliseconds 1100
    Assert-Refused { & $distros -Action Rebuild @new -Distribution Example10 -BackupDirectory $sets -ConfirmDelete Example10 } 'Linux part did not finish'
    Assert (@(Get-ChildItem $sets).Count -eq 10 -and !@(Get-ChildItem $sets | Where-Object Name -NotLike '*.partial')) 'An incomplete backup looks complete'
    Assert (!($Fake.Calls -match '--unregister') -and [IO.File]::Exists((Join-Path $home1 'ext4.vhdx'))) 'Deleted without a good backup'
    $Fake.Fail = ''

    # Rebuild deletes only after the typed name, and only if nothing changed since the backup.
    $sets = Join-Path $work 'rebuild'
    Assert-Refused { & $distros -Action Rebuild @new -Distribution Example10 -BackupDirectory $sets -ConfirmDelete centos } 'has to be exactly Example10'
    # Your own disk in the folder that is deleted
    $own = Join-Path $home1 'mine/data.vhdx'
    $null = New-Item -ItemType Directory (Split-Path $own)
    [IO.File]::WriteAllText($own, 'data')
    $Fake.Calls.Clear()
    Assert-Refused { & $distros -Action Rebuild @new -Distribution Example10 -BackupDirectory $sets -DryRun } 'Other disks lie in the folder'
    Assert-Refused { & $distros -Action Remove -Distribution Example10 -ConfirmDelete Example10 } 'Other disks lie in the folder'
    Assert (!$Fake.Calls.Count) 'It began with a disk in the way'
    Remove-Item -Recurse (Split-Path $own)
    & $distros -Action Rebuild @new -Distribution Example10 -BackupDirectory $sets -Include work -DryRun *>&1 | Out-Null
    # Enter alone after the backup: the distribution and the backup both stay. Another one runs all the time.
    Set-Running Other
    $Fake.Meanwhile = { Wait-Watch Other }
    $said = & $distros -Action Rebuild @new -Distribution Example10 -BackupDirectory $sets *>&1 | Out-String
    $first = @(Get-ChildItem $sets)
    Assert ($said -match 'was kept, and you can use it again\. The backup stays too' -and $first.Count -eq 1 -and $first[0].Name -notlike '*.partial') "An empty answer: $said"
    Assert ($Fake.Calls[1] -ceq '-d Example10 --cd / --exec python3 -I -B - list work' -and $Fake.Calls[-1] -ceq 'question' -and $Fake.Calls[-3] -clike '--export*' -and !($Fake.Calls -match '--unregister')) "Before the answer: $($Fake.Calls -join '; ')"
    & $distros -Action Verify -Backup $first[0] *>&1 | Out-Null
    # Opened for a moment while the question waits, and closed again before the answer: newer work is missing from the backup.
    $Fake.Meanwhile = { Wait-Watch Other; Set-Running Other, Example10; Wait-Watch Example10; Set-Running Other }
    $Fake.Answer = 'Example10'
    Start-Sleep -Milliseconds 1100
    Assert-Refused { & $distros -Action Rebuild @new -Distribution Example10 -BackupDirectory $sets } 'was opened after its backup, so newer work could be missing in it. It was not deleted, and the backup stays'
    # Opened and closed again while the backup is read from the drive, which takes minutes
    $reading = Join-Path $only 'reading.ps1'
    $all = [IO.File]::ReadAllText($distros)
    [IO.File]::WriteAllText($reading, $all.Replace("Write-Host 'Reading the backup from the drive to check it'", '& $Fake.Meanwhile'))
    Assert ([IO.File]::ReadAllText($reading) -cne $all) 'The place where the script reads the backup'
    Start-Sleep -Milliseconds 1100
    Assert-Refused { & $reading -Action Rebuild @new -Distribution Example10 -BackupDirectory $sets -ConfirmDelete Example10 } 'was opened after its backup'
    # Opened as soon as it was saved
    $Fake.Opened = $true
    Start-Sleep -Milliseconds 1100
    Assert-Refused { & $distros -Action Rebuild @new -Distribution Example10 -BackupDirectory $sets -ConfirmDelete Example10 } 'was opened after its backup'
    $Fake.Opened = $false
    Set-Running Other
    # The backup or the installation file goes away while the question waits.
    $Fake.New = $image
    foreach ($row in @({ Wait-Watch Other; Get-ChildItem $sets | Sort-Object Name | Select-Object -Last 1 | ForEach-Object { Move-Item (Join-Path $_ 'Example10.tar') (Join-Path $_ 'away') } }, 'The backup is not there any more'),
        @({ Wait-Watch Other; [IO.File]::WriteAllText($Fake.New, 'An installation file') }, 'The installation file is not there any more, or it is damaged')) {
        $Fake.Meanwhile = $row[0]
        Start-Sleep -Milliseconds 1100
        Assert-Refused { & $distros -Action Rebuild @new -Distribution Example10 -BackupDirectory $sets } $row[1]
    }
    [IO.File]::WriteAllText($image, 'an installation file')
    # WSL does not say what runs
    $Fake.Code, $Fake.Reason, $Fake.Fail, $Fake.Patient = -1, 'Error code: Wsl/Service/WSAETIMEDOUT', '--list', $false
    Start-Sleep -Milliseconds 1100
    Assert-Refused { & $distros -Action Rebuild @new -Distribution Example10 -BackupDirectory $sets -ConfirmDelete Example10 } 'Asking which Linux is running did not work'
    $Fake.Code, $Fake.Reason, $Fake.Fail, $Fake.Patient = 1, '', '', $true
    # Nobody could look
    [IO.File]::WriteAllText((Join-Path $only 'other.ps1'), $text.Replace("::new('wsl.exe', '--list", "::new('not-there.exe', '--list"))
    $Fake.Meanwhile = { [Threading.Thread]::Sleep(500) }
    Start-Sleep -Milliseconds 1100
    Assert-Refused { & (Join-Path $only 'other.ps1') -Action Rebuild @new -Distribution Example10 -BackupDirectory $sets } 'It is not known whether Example10 was opened after its backup'
    Assert (!($Fake.Calls -match '--unregister') -and [IO.File]::Exists((Join-Path $home1 'ext4.vhdx'))) 'Deleted without permission'
    Assert (@(Get-ChildItem $sets).Count -eq 8 -and !@(Get-ChildItem $sets -Filter '*.partial')) 'A complete backup looks incomplete'
    $Fake.Meanwhile = { Wait-Watch Other }
    $Fake.Calls.Clear()
    [IO.File]::WriteAllText((Join-Path $home1 'shortcut.ico'), 'icon')
    Start-Sleep -Milliseconds 1100
    $said = & $distros -Action Rebuild @new -Distribution Example10 -BackupDirectory $sets -LinuxUser tester -Include 'projects, .npmrc' *>&1 | Out-String
    $set = @(Get-ChildItem $sets | Sort-Object Name)[-1].FullName
    Assert ($Fake.Calls[2] -ceq '-d Example10 -u tester --cd / --exec true' -and $Fake.Calls[3] -ceq "-d Example10 -u tester --cd $set.partial --exec python3 -I -B - capture projects .npmrc") "Capture: $($Fake.Calls -join '; ')"
    Assert (($Fake.Calls | ForEach-Object { ($_ -split ' ')[0] }) -join ' ' -ceq '-d -d -d -d --terminate --export --list question --list --unregister') "Order: $($Fake.Calls -join '; ')"
    $next = [IO.File]::ReadAllText((Join-Path $set 'next steps.txt'))
    foreach ($place in $said, $next) {
        Assert ($place -match "the setup''s folder.wsl-setup\.ps1' -Action Install" -and $place -match '-Action BringBack -Distribution Example10 -Backup ''.*Example10-\d+-\d+''' -and
            $place -match "-Action Restore -Distribution Example10 -Backup '.*' -InstallDirectory '$([regex]::Escape($home1))'") "What to do next: $place"
    }
    Assert (!(Test-Path $home1)) 'After the deletion'
    $Fake.Meanwhile = {}

    # Bringing files back
    $Fake.Registered.Example10 = $home1
    $Fake.Calls.Clear()
    & $distros -Action BringBack -Distribution Example10 -Backup $set -DryRun *>&1 | Out-Null
    & $distros -Action BringBack -Distribution Example10 -Backup $set -Include work *>&1 | Out-Null
    Assert ($Fake.Calls[1] -ceq "-d Example10 --cd $set --exec python3 -I -B - preview Example10.tar" -and $Fake.Calls[3] -cmatch '- restore Example10\.tar work$') "Bring back: $($Fake.Calls -join '; ')"
    $tar = Join-Path $set 'Example10.tar'
    [IO.File]::AppendAllText($tar, 'x')
    Assert-Refused { & $distros -Action BringBack -Distribution Example10 -Backup $set } 'is damaged'
    # Python reads an archive without its end and says nothing. Here even the SHA-256 is the one of the shortened file.
    $bytes = [IO.File]::ReadAllBytes($tar)
    $last = [Array]::FindLastIndex($bytes, $bytes.Length - 2, [Predicate[byte]]{ param($byte) $byte -ne 0 })
    [IO.File]::WriteAllBytes($tar, $bytes[0..($last - $last % 512 + 511)])
    [IO.File]::WriteAllText("$tar.sha256", "$((Get-FileHash $tar).Hash)  Example10.tar")
    $Fake.Calls.Clear()
    Assert-Refused { & $distros -Action BringBack -Distribution Example10 -Backup $set } "The end of $tar is missing"
    Assert (!($Fake.Calls -match 'restore Example10')) "Nothing is brought back from it: $($Fake.Calls -join '; ')"

    # Remove makes no backup. It deletes only after the typed name.
    $null = [IO.Directory]::CreateDirectory($home1)
    [IO.File]::WriteAllText((Join-Path $home1 'ext4.vhdx'), 'disk')
    $Fake.Calls.Clear()
    $said = & $distros -Action Remove -Distribution Example10 -DryRun *>&1 | Out-String
    Assert ($said -match 'for good' -and $said -match 'Nothing was changed') "Remove preview: $said"
    Assert-Refused { & $distros -Action Remove -Distribution Example10 -ConfirmDelete centos } 'has to be exactly Example10'
    Assert-Refused { & $distros -Action Remove -Distribution None } 'no distribution named None'
    $Fake.Answer = 'example10'
    $said = & $distros -Action Remove -Distribution Example10 *>&1 | Out-String
    Assert ($said -match 'was kept' -and "$($Fake.Calls)" -ceq 'question') "A wrong name: $said"
    $Fake.Calls.Clear()
    $Fake.Answer = 'Example10'
    $said = & $distros -Action Remove -Distribution Example10 *>&1 | Out-String
    Assert (($Fake.Calls -join '; ') -ceq 'question; --unregister Example10' -and !(Test-Path $home1) -and $said -match 'is deleted') "Remove: $($Fake.Calls -join '; ')"
    # WSL deleted it and answered too late. What counts is whether Windows still has it. One that is still there is never called deleted.
    $null = [IO.Directory]::CreateDirectory($home1)
    $Fake.Registered.Example10 = $home1
    [IO.File]::WriteAllText((Join-Path $home1 'ext4.vhdx'), 'disk')
    $Fake.Code, $Fake.Fail = -1, '--unregister'
    $said = & $distros -Action Remove -Distribution Example10 *>&1 | Out-String
    Assert ($said -match 'is deleted') "A late answer after the deletion: $said"
    $Fake.Registered.Example10 = $home1
    function global:wsl.exe { $global:LASTEXITCODE = -1 }
    Assert-Refused { & $distros -Action Remove -Distribution Example10 } 'Deleting the distribution did not work'
    Write-Host '[recovery][OK] The recovery folder works alone: disks, distributions, two backups on one day, rebuild, remove'
} finally {
    Remove-Item function:global:wsl.exe, function:global:Read-Host -ErrorAction Ignore
    Remove-Variable Fake -Scope Global -ErrorAction Ignore
    Remove-Item -LiteralPath $work -Recurse -Force
}
