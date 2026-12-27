#requires -Version 5.1
<#
.SYNOPSIS
Connects, disconnects and creates WSL data disks. Needs only wsl-disk.py beside it.

.DESCRIPTION
status      Shows the disks that this tool or WSL Disk Manager connected. Changes nothing.
start       Starts WSL and the distribution, which connects the disks with Auto-mount.
connect     Attaches a VHDX and mounts it.
disconnect  Unmounts it everywhere, removes its start rule and empty folder, and frees the file.
create      Makes a new ext4 disk and connects it.
set         Turns Auto-mount on or off for a disk that was connected before.
names       Lists the Linux folders that a disk uses or left behind, with the facts. Changes nothing.
finish      Ends what an interrupted connect or disconnect left half done. Every start does it too.
free        Gives back one folder name that you choose. Never removes files.

A connected disk stays until you disconnect it or restart WSL or the computer. When WSL goes idle
and wakes up again, the disk is still there. With Auto-mount it also returns after a restart, no
matter which program starts WSL.

.EXAMPLE
.\wsl-disk.ps1 connect D:\disks\data.vhdx -Folder /data -AutoMount on

.EXAMPLE
.\wsl-disk.ps1 create D:\disks\new.vhdx -Folder /new -SizeGB 50 -Distribution CentOS10

.EXAMPLE
.\wsl-disk.ps1 set D:\disks\data.vhdx -AutoMount off

.EXAMPLE
.\wsl-disk.ps1 disconnect D:\disks\data.vhdx

.EXAMPLE
.\wsl-disk.ps1 free /data
#>
[CmdletBinding()]
param(
    [Parameter(Position=0)][ValidateSet('status','start','connect','disconnect','create','set','names','finish','free')][string]$Action = 'status',
    # The disk file on Windows. With names and free, the folder in Linux.
    [Parameter(Position=1)][string]$Path,
    # The default distribution if omitted.
    [string]$Distribution,
    # Where Linux shows the disk, such as /data.
    [string]$Folder,
    # Connect this disk at every start of the distribution. If omitted, it stays as it was. New disks start with off.
    [ValidateSet('on','off')][string]$AutoMount,
    [ValidateRange(1,65536)][int]$SizeGB,
    # With connect: format the disk first. Works only on an empty disk.
    [switch]$Format,
    # The name of a new filesystem. The last part of the folder if omitted.
    [string]$Label,
    # The Linux user who owns a new disk. The default user if omitted.
    [string]$Owner,
    # What create does with the new file if a later step fails.
    [ValidateSet('Ask','Keep','Remove')][string]$OnFailure = 'Ask',
    # Return an object and throw errors, for use by another script.
    [switch]$PassThru,
    [switch]$Help
)
if ($Help) { return ([regex]::Match([IO.File]::ReadAllText($PSCommandPath), '(?s)<#\s*(.*?)\s*#>').Groups[1].Value) }
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 1
$attachedNow = $false

if (!('WslDataDisk' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

public static class WslDataDisk {
    [StructLayout(LayoutKind.Sequential)]
    struct Storage { public uint DeviceId; public Guid Vendor; }
    [StructLayout(LayoutKind.Sequential)]
    struct OpenOptions { public uint Version, InfoOnly, ReadOnly; public Guid Resiliency; }
    [StructLayout(LayoutKind.Sequential)]
    struct CreateV2 {
        public Guid UniqueId;
        public ulong Size;
        public uint BlockSize, SectorSize, PhysicalSectorSize;
        public IntPtr Parent, Source;
        public uint Flags;
        public Storage ParentStorage, SourceStorage;
        public Guid Resiliency;
    }
    [StructLayout(LayoutKind.Sequential)]
    struct CreateOptions { public uint Version; public CreateV2 V2; }
    [StructLayout(LayoutKind.Explicit, Size=64)]
    struct Info {
        [FieldOffset(0)] public uint Version;
        [FieldOffset(8)] public long Size;
        [FieldOffset(8)] public uint Value;
        [FieldOffset(8)] public Guid Id;
    }
    [DllImport("virtdisk.dll", CharSet=CharSet.Unicode, ExactSpelling=true)]
    static extern int OpenVirtualDisk(ref Storage type, string path, uint access, uint flags,
        ref OpenOptions options, out SafeFileHandle handle);
    [DllImport("virtdisk.dll", CharSet=CharSet.Unicode, ExactSpelling=true)]
    static extern int CreateVirtualDisk(ref Storage type, string path, uint access, IntPtr security,
        uint flags, uint providerFlags, ref CreateOptions options, IntPtr overlapped, out SafeFileHandle handle);
    [DllImport("virtdisk.dll")]
    static extern int GetVirtualDiskInformation(SafeFileHandle h, ref uint size, ref Info info, IntPtr used);

    public sealed class Image { public string Id; public long Capacity; public bool Attached; }

    static Storage Vhdx() {
        return new Storage { DeviceId=3, Vendor=new Guid("ec984aec-a0f9-47e9-901f-71415a66345b") };
    }
    static Info Read(SafeFileHandle handle, uint version) {
        var info = new Info { Version=version };
        uint size = (uint)Marshal.SizeOf(typeof(Info));
        int result = GetVirtualDiskInformation(handle, ref size, ref info, IntPtr.Zero);
        if (result != 0) throw new Win32Exception(result);
        return info;
    }
    // Reads the header only. It never attaches the disk or opens a parent disk.
    public static Image Inspect(string path) {
        var type = Vhdx();
        var options = new OpenOptions { Version=2, InfoOnly=1, ReadOnly=1 };
        SafeFileHandle handle;
        int result = OpenVirtualDisk(ref type, path, 0, 1, ref options, out handle);
        using (handle) {
            if (result != 0) throw new Win32Exception(result);
            uint kind = Read(handle, 7).Value;
            if (kind != 2 && kind != 3) throw new InvalidOperationException("Choose a fixed or dynamic VHDX. A disk that depends on another disk is not supported.");
            return new Image { Id=Read(handle, 14).Id.ToString("D"), Capacity=Read(handle, 1).Size, Attached=Read(handle, 13).Value != 0 };
        }
    }
    // Fails if the file exists.
    public static string Create(string path, long size) {
        var type = Vhdx();
        var options = new CreateOptions { Version=2, V2=new CreateV2 { UniqueId=Guid.NewGuid(), Size=(ulong)size } };
        SafeFileHandle handle;
        int result = CreateVirtualDisk(ref type, path, 0, IntPtr.Zero, 0, 0, ref options, IntPtr.Zero, out handle);
        using (handle) {
            if (result != 0) throw new Win32Exception(result);
            return Read(handle, 14).Id.ToString("D");
        }
    }
}
'@
}

function Write-Step([string]$Text) { if (!$PassThru) { Write-Host "  $Text" } }

function Join-Argument([string[]]$Arguments) {
    # Windows PowerShell has no argument list for a process, so quote by the Windows rules.
    ($Arguments | ForEach-Object {
        if ($_ -and $_ -notmatch '[\s"]') { $_ } else { '"' + ($_ -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"' }
    }) -join ' '
}

# A Linux program that is started here has to read its input to the end. Windows PowerShell puts a byte order mark in
# front of every input if the console uses UTF-8, and WSL 3.0.5 reports a failure if input arrives after the program ended.
function Invoke-Wsl([string[]]$Arguments, [string]$Text, [int]$Seconds = 60, [string]$Doing = 'WSL') {
    $start = New-Object Diagnostics.ProcessStartInfo (Join-Path $env:SystemRoot 'System32\wsl.exe'), (Join-Argument $Arguments)
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.WorkingDirectory = Join-Path $env:SystemRoot 'System32'
    $start.RedirectStandardInput = $start.RedirectStandardOutput = $start.RedirectStandardError = $true
    $start.StandardOutputEncoding = $start.StandardErrorEncoding = New-Object Text.UTF8Encoding $false
    $start.EnvironmentVariables['WSL_UTF8'] = '1'
    $process = [Diagnostics.Process]::Start($start)
    try {
        $out = $process.StandardOutput.ReadToEndAsync()
        $err = $process.StandardError.ReadToEndAsync()
        $bytes = [Text.Encoding]::ASCII.GetBytes($Text)
        try { $process.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length); $process.StandardInput.BaseStream.Close() }
        catch [IO.IOException] { }  # It ended early. The exit code says why.
        if (!$process.WaitForExit($Seconds * 1000)) {
            throw (New-Object TimeoutException "$Doing did not finish within $Seconds seconds. Nothing was forced. Check the state with: status")
        }
        $process.WaitForExit()
        [pscustomobject]@{ Exit=$process.ExitCode; Out=$out.Result.Trim(); Err=$err.Result.Trim() }
    } finally {
        # Ends only this request. It never stops a distribution.
        if (!$process.HasExited) { try { $process.Kill() } catch { } }
    }
}

function Get-WslText($Result) {
    # WSL adds a request to report the error, and lines from its own log.
    $lines = @((($Result.Out + "`n" + $Result.Err) -replace "`0", '' -replace '\s*If this error was unexpected,[^\r\n]*', '') -split '\r?\n' | Where-Object { $_.Trim() })
    $text = @($lines | Where-Object { $_ -notmatch '^<\d>WSL \(' })
    if ($text) { return $text -join ' ' }
    # If a program could not even begin, that log is the only place with the reason.
    if ($lines) { return "WSL ended with code $($Result.Exit): $(($lines -replace '^<\d>', '') -join ' ')" }
    "WSL ended with code $($Result.Exit) and gave no reason."
}

# Windows needs this form for long paths.
function Get-NativePath([string]$File = $Path) { if ($File.Length -lt 260) { $File } else { '\\?\' + $File } }

function Get-Target {
    $root = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss'
    $all = @(Get-ChildItem -LiteralPath $root -ErrorAction SilentlyContinue | ForEach-Object {
        $item = Get-ItemProperty -LiteralPath $_.PSPath
        if ($item.DistributionName) {
            $file = if ($item.VhdFileName) { $item.VhdFileName } else { 'ext4.vhdx' }
            # The value named Version is about the files of WSL 1. Only this flag says that a distribution is WSL 2.
            [pscustomobject]@{ Id=$_.PSChildName; Name=$item.DistributionName; Version=$(if ($item.Flags -band 8) { 2 } else { 1 })
                               Disk=[IO.Path]::Combine(($item.BasePath -replace '^\\\\\?\\', ''), $file) }
        }
    })
    if (!$all) { throw 'WSL has no distribution. Install one first, for example: wsl --install' }
    $wanted = if ($Distribution) { $all | Where-Object Name -eq $Distribution } else {
        $default = (Get-ItemProperty -LiteralPath $root).DefaultDistribution
        $all | Where-Object Id -eq $default
    }
    if (@($wanted).Count -ne 1) { throw "Choose one distribution with -Distribution: $($all.Name -join ', ')" }
    if ($wanted.Version -ne 2) { throw "$($wanted.Name) uses WSL 1, which cannot use VHDX disks." }
    if ($Path -and $all.Disk -contains $Path) { throw 'This file is the system disk of a distribution. Choose a data disk.' }
    return $wanted
}

function Test-Running($Target) {
    $list = Invoke-Wsl @('--list','--running','--quiet') -Doing 'Listing distributions'
    return ($list.Exit -eq 0 -and ($list.Out -split '\r?\n').Trim() -contains $Target.Name)
}

function Start-Target($Target) {
    if (!(Test-Running $Target)) { Write-Step "Starting $($Target.Name)" }
    # On a very busy computer WSL answers too late or ends without a word. A start may run twice, so it is repeated for a while.
    $watch = [Diagnostics.Stopwatch]::StartNew()
    for ($told = $false; ; $told = $true) {
        $result = Invoke-Wsl @('--distribution',$Target.Name,'--user','root','--cd','/','--exec','/bin/cat') -Seconds 180 -Doing "Starting $($Target.Name)"
        if ($result.Exit -ne -1 -or "$($result.Out)$($result.Err)" -notmatch '^\s*$|WSAETIMEDOUT' -or $watch.Elapsed.TotalMinutes -ge 5) { break }
        if (!$told) { Write-Step 'WSL does not answer yet. The computer is probably very busy. Asking again for up to 5 minutes' }
        Start-Sleep 5
    }
    if ($result.Exit) { throw "$($Target.Name) did not start. $(Get-WslText $result)" }
}

function Invoke-Linux($Target, [string[]]$Arguments, [int]$Seconds = 120) {
    $program = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'wsl-disk.py'))
    # The program arrives through standard input. It keeps its own text, so it can put itself into Linux. utf-8-sig drops the mark.
    $load = "SOURCE=__import__('sys').stdin.buffer.read().decode('utf-8-sig').encode();exec(compile(SOURCE,'wsl-disk.py','exec'))"
    $result = Invoke-Wsl (@('--distribution',$Target.Name,'--user','root','--cd','/','--exec','/usr/bin/env','-i',
        'PATH=/usr/sbin:/usr/bin:/sbin:/bin','LC_ALL=C','/usr/bin/python3','-I','-B','-c',$load) + $Arguments) $program $Seconds 'Linux'
    try { $answer = ($result.Out -split '\r?\n')[-1] | ConvertFrom-Json } catch { $answer = $null }
    if (!$answer) { throw "Linux gave no usable answer. $($Target.Name) needs Python 3. $(Get-WslText $result)" }
    if ($answer.error) {
        $failure = New-Object InvalidOperationException $answer.message
        $failure.Data['Code'] = $answer.error
        throw $failure
    }
    return $answer.result
}

function Get-LinuxDisk($Target, $Image) { @((Invoke-Linux $Target @('status',$Image.Id)).disks | Where-Object image -eq $Image.Id)[0] }

function Read-Image([string]$File = $Path) {
    if (!(Test-Path -LiteralPath $File -PathType Leaf)) { throw "There is no file at $File." }
    try { return [WslDataDisk]::Inspect((Get-NativePath $File)) } catch {
        $cause = $_.Exception.GetBaseException()
        throw "Windows cannot read $File as a VHDX disk. $($cause.Message)"
    }
}

# WSL adds its virtual machine to the file's permissions, so your account needs full control of the file.
# A file that an administrator created often lacks it. After idle and at a start, WSL attaches the disk
# without administrator rights, so attaching it once as administrator is not enough.
function Test-FullControl([string]$File) {
    try {
        $me = [Security.Principal.WindowsIdentity]::GetCurrent().User
        $rights = Get-Acl -LiteralPath $File
        if ($rights.GetOwner([Security.Principal.SecurityIdentifier]) -eq $me) { return $true }
        $full = [Security.AccessControl.FileSystemRights]::FullControl
        return [bool]@($rights.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) | Where-Object {
            $_.IdentityReference -eq $me -and $_.AccessControlType -eq 'Allow' -and ($_.FileSystemRights -band $full) -eq $full })
    } catch { return $true }  # Unknown. Attaching the disk shows whether it works.
}

function Grant-FullControl([string]$File) {
    try { $me = [Security.Principal.WindowsIdentity]::GetCurrent() } catch { return }
    if (!([Security.Principal.WindowsPrincipal]$me).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { return }
    if (Test-FullControl $File) { return }
    Write-Step 'Giving your Windows account full control of the file'
    $null = & "$env:SystemRoot\System32\icacls.exe" $File /grant "*$($me.User.Value):F" 2>&1
}

function Connect-Image($Target, $Image, [string]$File = $Path) {
    Grant-FullControl $File
    # Starting Linux first matters: after a stop, WSL attaches its earlier disks again by itself.
    $disk = Get-LinuxDisk $Target $Image
    if ($disk.state -ne 'detached') { return }
    if ($File -eq $Path) { Write-Step 'Attaching the disk' }
    $result = Invoke-Wsl @('--mount',(Get-NativePath $File),'--vhd','--bare') -Seconds 120 -Doing 'Attaching the disk'
    if ($File -eq $Path -and !$result.Exit) { $script:attachedNow = $true }
    for ($i = 0; $i -lt 40; $i++) {
        if ((Get-LinuxDisk $Target $Image).state -ne 'detached') { return }
        if ($result.Exit -and $i -ge 4) { break }
        Start-Sleep -Milliseconds 250
    }
    if (!$result.Exit) { throw 'WSL attached the disk, but Linux does not show it. Restart WSL and try again.' }
    $text = Get-WslText $result
    if ($text -match 'ELEVATION|ACCESSDENIED|0x80070005') {
        throw "Your Windows account needs full control of this file. Run this once in PowerShell as administrator, then connect again:`n  icacls `"$File`" /grant `"$env:USERDOMAIN\${env:USERNAME}:F`"`n$text"
    }
    if ($text -match 'SHARING_VIOLATION|0x80070020') { throw "Another program uses this file. If Windows shows it as a drive, eject it there first. $text" }
    throw "WSL could not attach the disk. $text"
}

# A refused connection leaves the file as free as it was. After a time limit the step may still run, so nothing is touched.
function Undo-Attach($Target, $Image, $Problem) {
    $mine, $script:attachedNow = $attachedNow, $false
    if (!$mine -or $Problem -is [TimeoutException] -or $Problem.Data['Code'] -eq 'timeout') { return }
    try {
        if ((Get-LinuxDisk $Target $Image).state -ne 'connected') {
            $null = Invoke-Wsl @('--unmount',(Get-NativePath)) -Seconds 60 -Doing 'Detaching the disk'
        }
    } catch { }  # The first problem matters more. Status shows the state.
}

function Format-Image($Target, $Image, [string]$Uuid) {
    $login = @('--distribution',$Target.Name)
    if ($Owner) { $login += '--user',$Owner }
    $user = Invoke-Wsl ($login + @('--cd','/','--exec','/bin/sh','-c','cat >/dev/null; id -u'))
    if ($user.Exit -or $user.Out -notmatch '^\d+$') { throw "Linux did not find the user who should own the disk. $(Get-WslText $user)" }
    Write-Step 'Formatting the empty disk'
    $null = Invoke-Linux $Target @('format',$Image.Id,"$($Image.Capacity)",$Folder,$Uuid,$user.Out,$Label) -Seconds 1900
    [IO.File]::WriteAllText("$Path.uuid", "$Uuid`n")
}

function Save-Session($Target) {
    # After a stop Linux cannot tell whether WSL was idle or really started again, and only a real
    # start may bring back a disk that you disconnected. WSL restores this small marker disk after
    # idle, but not after a real start. Each distribution needs its own, because they start separately.
    $file = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) "WslDataDisks\session-$($Target.Id.Trim('{}').ToLowerInvariant()).vhdx"
    try {
        if (!(Test-Path -LiteralPath $file)) {
            $null = New-Item -ItemType Directory -Force (Split-Path -Parent $file)
            $null = [WslDataDisk]::Create($file, 4MB)
        }
        $marker = Read-Image $file
        Connect-Image $Target $marker $file
        $null = Invoke-Linux $Target @('witness',$marker.Id)
        return $true
    } catch { return $false }
}

function Get-SavedUuid {
    if (!(Test-Path -LiteralPath "$Path.uuid")) { return }
    $saved = [IO.File]::ReadAllText("$Path.uuid").Trim().ToLowerInvariant()
    if ($saved -notmatch '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$') { throw "The file $Path.uuid is damaged. It should hold the disk's UUID." }
    return $saved
}

function Mount-Image($Target, $Image) {
    $expected = Get-SavedUuid
    if (!$expected) { $expected = '-' }
    Write-Step "Mounting it at $Folder"
    $auto = if ($AutoMount) { $AutoMount } else { 'keep' }
    return (Invoke-Linux $Target @('connect',$Image.Id,"$($Image.Capacity)",$Folder,$expected,$auto,(Get-NativePath)))
}

function Dismount-Image($Target, $Image) {
    Write-Step 'Unmounting it in Linux'
    $done = Invoke-Linux $Target @('disconnect',$Image.Id,"$($Image.Capacity)")
    # Linux reports a lost write only once, so an error here has to say it too.
    $lost = "$($done.notes)"
    if ($done.state -eq 'shared') {
        throw "Disconnected in $($Target.Name), but Windows cannot open the file yet. Another distribution probably uses this disk. Disconnect it there too, with -Distribution. $lost".TrimEnd()
    }
    if ($done.state -eq 'attached') {
        Write-Step 'Detaching the file'
        $result = Invoke-Wsl @('--unmount',(Get-NativePath)) -Seconds 120 -Doing 'Detaching the disk'
        for ($i = 0; (Get-LinuxDisk $Target $Image).state -ne 'detached'; $i++) {
            if ($i -ge 20) { throw "WSL did not detach the disk. It is unmounted. $(Get-WslText $result) $lost".TrimEnd() }
            Start-Sleep -Milliseconds 250
        }
    }
    for ($i = 0; ; $i++) {
        try { [IO.File]::Open($Path, 'Open', 'Read', 'None').Dispose(); break } catch {
            if ($i -ge 40) { throw "Linux released the disk, but Windows still uses the file. $($_.Exception.GetBaseException().Message) $lost".TrimEnd() }
            Start-Sleep -Milliseconds 500
        }
    }
    if ($done.auto) { $done | Add-Member Remembered (Save-Session $Target) }
    return $done
}

function Set-AutoMount($Target) {
    # The file may be gone, so its saved place also finds the disk.
    $id = if (Test-Path -LiteralPath $Path) { (Read-Image).Id }
    $known = @((Invoke-Linux $Target (@('status') + @($id | Where-Object { $_ }))).disks)
    if (!$id) { $id = @($known | Where-Object path -eq (Get-NativePath))[0].image }
    $disk = @($known | Where-Object image -eq $id)[0]
    if (!$disk) { throw "$($Target.Name) does not know this disk. Connect it first." }
    $done = Invoke-Linux $Target @('auto',$id,$AutoMount,(Get-NativePath))
    return [pscustomobject]@{ folder=$(if ($disk.rule) { $disk.rule } else { @($disk.folders)[0] }); uuid=$disk.uuid; label=$disk.label; auto=$AutoMount -eq 'on'; state=$disk.state; notes=$done.notes }
}

function New-Image($Target) {
    if ((Test-Path -LiteralPath $Path) -or (Test-Path -LiteralPath "$Path.uuid")) {
        throw "$Path already exists. Use connect for an existing disk. Add -Format if it is empty."
    }
    $parent = Split-Path -Parent $Path
    Start-Target $Target  # A distribution that does not start should not leave a file behind.
    # Neither should a folder that no disk can use.
    $name = @((Invoke-Linux $Target @('names',$Folder)).names | Where-Object folder -eq $Folder.TrimEnd('/'))[0]
    if ($name.state -notin 'free','left','returns','unfinished') {
        throw "$Folder cannot be used for a new disk. $(if ($name) { $name.message } else { 'Give the whole path in Linux, such as /data.' }) Nothing was created."
    }
    try { $null = [IO.Directory]::CreateDirectory($parent) } catch { throw "Windows cannot create the folder $parent. $($_.Exception.GetBaseException().Message)" }
    Write-Step "Creating a $SizeGB GB disk"
    try { $id = [WslDataDisk]::Create((Get-NativePath), [long]$SizeGB * 1GB) }
    catch { throw "Windows could not create $Path. $($_.Exception.GetBaseException().Message)" }
    $uuid = [guid]::NewGuid().ToString()
    while ($true) {
        try {
            $image = Read-Image
            if ($image.Id -ne $id) { throw 'The new file was replaced by another program.' }
            Start-Target $Target
            Connect-Image $Target $image
            Format-Image $Target $image $uuid
            return (Mount-Image $Target $image)
        } catch {
            $problem = $_
            Undo-Attach $Target $image $problem.Exception
            $choice = $OnFailure
            if ($choice -eq 'Ask') {
                if ($PassThru -or ![Environment]::UserInteractive -or [Console]::IsInputRedirected) { $choice = 'Keep' } else {
                    Write-Host "`n$($problem.Exception.Message)" -ForegroundColor Red
                    $answer = Read-Host 'The new disk is not ready. [C]ontinue, [R]emove the new file, or [K]eep it for later'
                    if ($answer -match '^c') { continue }
                    $choice = if ($answer -match '^r') { 'Remove' } else { 'Keep' }
                }
            }
            $end = 'The new file was kept. To finish it later: connect -Format'
            if ($choice -eq 'Remove') {
                try {
                    $image = Read-Image
                    if ($image.Id -ne $id) { throw 'It is no longer the file made here.' }
                    if ($image.Attached) { $null = Dismount-Image $Target $image }
                    Remove-Item -LiteralPath $Path
                    if (Test-Path -LiteralPath "$Path.uuid") { Remove-Item -LiteralPath "$Path.uuid" }
                    $end = 'The unfinished file was removed.'
                } catch { $end = "The unfinished file could not be removed. $($_.Exception.Message)" }
            }
            throw "$($problem.Exception.Message) $end"
        }
    }
}

# A folder name in words. Linux explains its state in one sentence. The facts help a person to decide what goes.
function Get-NameText($Name) {
    "$($Name.folder)  $($Name.message)"
    $facts = @(
        if ($Name.path) { "Disk $($Name.path)" } elseif ($Name.image) { "Disk $($Name.image)" }
        if ($Name.count) {
            "$(if (!$Name.complete) { 'At least ' })$($Name.count) $(if ($Name.count -eq 1) { 'entry' } else { 'entries' }), $(Get-SizeText $Name.size), such as $(@($Name.files | Select-Object -First 3) -join ', ')"
        }
        if ($Name.born) { "Made on $(([DateTimeOffset]::FromUnixTimeSeconds($Name.born)).LocalDateTime.ToString('yyyy-MM-dd HH:mm'))" }
        if ($Name.owner) { "Belongs to $($Name.owner)" }
    )
    if ($facts) { "  $($facts -join '. ')." }
    switch ($Name.state) {
        'files' { "  Afterwards: free $($Name.folder)" }
        'unfinished' { '  To end it now: finish' }
        'returns' { "  If the disk should not come back: free $($Name.folder)" }
        'left' { "  $(if ($Name.sure) { 'To give the name back' } else { 'If you know that nothing needs it' }): free $($Name.folder)" }
    }
}

function Get-SizeText([double]$Bytes) {
    foreach ($unit in 'bytes','KB','MB') { if ($Bytes -lt 1024) { return "$([math]::Round($Bytes, 1)) $unit" }; $Bytes /= 1024 }
    "$([math]::Round($Bytes, 1)) GB"
}

function Invoke-DiskAction {
    if ($Action -in 'names','free') {
        if ($Path) { $script:Folder = $Path; $script:Path = '' }
        if ($Folder -notlike '/?*' -and ($Folder -or $Action -eq 'free')) { throw "Name the Linux folder: $Action /data" }
    }
    if ($Path) {
        $script:Path = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
        if ($Path -like '\\*' -or $Path -notlike '*.vhdx') { throw 'Choose a .vhdx file on a local drive, such as D:\disks\data.vhdx.' }
    } elseif ($Action -in 'connect','disconnect','create','set') { throw "Name the disk file: $Action D:\disks\data.vhdx" }
    if ($Action -eq 'set' -and !$AutoMount) { throw 'Choose what to set: -AutoMount on or -AutoMount off' }
    $target = Get-Target
    if ($Action -eq 'status') {
        $running = Test-Running $target
        $disks = @()
        if ($running) {
            $wanted = @('status')
            if ($Path) { $wanted += (Read-Image).Id }
            $disks = @((Invoke-Linux $target $wanted).disks)
        }
        return [pscustomobject]@{ Action='status'; Distribution=$target.Name; Running=$running; Disks=$disks }
    }
    # The app uses the same name, so the two never change disks at the same moment.
    $mutex = New-Object Threading.Mutex $false, 'Local\WslDiskManager.DiskOperation'
    try { $owned = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $owned = $true }
    if (!$owned) { throw 'Another disk operation is running. Wait for it to finish.' }
    try {
        $done = $null
        switch ($Action) {
            'start' {
                Start-Target $target
                return [pscustomobject]@{ Action='start'; Distribution=$target.Name; Running=$true; Disks=@((Invoke-Linux $target @('status')).disks) }
            }
            'connect' {
                $image = Read-Image
                Start-Target $target
                if (!$Folder) { $known = Get-LinuxDisk $target $image; $script:Folder = @(@($known.folders) + $known.rule | Where-Object { $_ })[0] }
                if (!$Folder) { throw 'Choose where Linux shows the disk: -Folder /data' }
                try {
                    Connect-Image $target $image
                    if ($Format) {
                        $uuid = Get-SavedUuid  # A disk that create has already formatted is not formatted again.
                        if (!$uuid) { $uuid = [guid]::NewGuid().ToString() }
                        Format-Image $target $image $uuid
                    }
                    $done = Mount-Image $target $image
                } catch { Undo-Attach $target $image $_.Exception; throw }
            }
            'create' {
                if (!$Folder -or !$SizeGB) { throw 'Add the size and the Linux folder: -SizeGB 50 -Folder /data' }
                $done = New-Image $target
            }
            'disconnect' {
                $image = Read-Image
                Start-Target $target
                $done = Dismount-Image $target $image
            }
            'set' {
                Start-Target $target
                $done = Set-AutoMount $target
            }
            { $_ -in 'names','finish' } {
                Start-Target $target
                $names = @((Invoke-Linux $target (@($Action) + @($Folder | Where-Object { $_ }))).names)
                if ($Folder) { $names = @($names | Where-Object folder -eq $Folder.TrimEnd('/')) }
                return [pscustomobject]@{ Action=$Action; Distribution=$target.Name; Folder=$Folder; Names=$names }
            }
            'free' {
                Start-Target $target
                $name = Invoke-Linux $target @('free',$Folder)
                if ($name.state -ne 'free') { throw "$Folder is not free for a disk. $($name.message)" }
                return [pscustomobject]@{ Action='free'; Distribution=$target.Name; Folder=$Folder; State='free' }
            }
        }
        return [pscustomobject]@{ Action=$Action; Distribution=$target.Name; Path=$Path; Folder=$done.folder; Uuid=$done.uuid; Label=$done.label
            AutoMount=[bool]$done.auto; State=$done.state; Remembered=$done.Remembered; Kept=@($done.kept); Lines=@($done.lines); Notes=@($done.notes) }
    } finally { $mutex.ReleaseMutex(); $mutex.Dispose() }
}

# The whole command, so that it can be copied into any window.
function Get-AutoMountCommand($Result, [string]$Value) {
    $file, $disk = $PSCommandPath, $Result.Path | ForEach-Object { "'$($_.Replace("'","''"))'" }
    "pwsh -NoProfile -ExecutionPolicy Bypass -File $file set $disk -Distribution $($Result.Distribution) -AutoMount $Value"
}

function Show-Result($Result) {
    switch ($Result.Action) {
        { $_ -in 'status','start' } {
            if (!$Result.Running) { return "$($Result.Distribution) is stopped. Start it with: start" }
            if (!$Result.Disks) { return "$($Result.Distribution) is running. This tool has connected no data disk there. To look for one disk, add its path: status 'D:\WSL\disks\projects.vhdx'" }
            "$($Result.Distribution) is running."
            foreach ($disk in $Result.Disks) {
                $auto = if ($disk.auto) { 'Auto-mount on' } else { 'Auto-mount off' }
                switch ($disk.state) {
                    'connected' { "Connected at $(@($disk.folders) -join ', ')  $($disk.label)  UUID $($disk.uuid)  $auto" }
                    'attached' { "Attached, but not mounted  $($disk.label)  UUID $($disk.uuid). Use connect or disconnect." }
                    default { if ($disk.rule) { "Not connected at $($disk.rule)  $($disk.path)  $auto" } else { 'Not connected.' } }
                }
                if ($disk.problem) { "  $($disk.problem)" }
            }
        }
        'disconnect' {
            "Disconnected. You can move or copy $($Result.Path)."
            foreach ($item in $Result.Kept | Where-Object { $_ }) { "The folder $item was kept because it is not empty." }
            foreach ($item in $Result.Lines | Where-Object { $_ }) { "Line $item of /etc/fstab also names this disk. You added it, so it was left alone." }
            if ($Result.AutoMount) {
                if ($Result.Remembered) { 'Auto-mount is still on, so it returns when WSL or the computer restarts. To stop that, run:' }
                else { 'Auto-mount is still on, so it returns the next time WSL starts. To stop that, run:' }
                Get-AutoMountCommand $Result off
            }
        }
        'set' {
            if ($Result.AutoMount) { "Auto-mount is on. $($Result.Distribution) connects this disk at $($Result.Folder) whenever it starts." }
            else { "Auto-mount is off. $(if ($Result.State -eq 'connected') { 'The disk stays connected until you disconnect it or restart WSL or the computer.' } else { 'The disk stays disconnected until you connect it.' })" }
        }
        'names' {
            if (!$Result.Names) { return "No folder in $($Result.Distribution) is used or reserved for a disk." }
            foreach ($name in $Result.Names) { Get-NameText $name }
        }
        'finish' {
            $open = @($Result.Names | Where-Object state -eq 'unfinished')
            if (!$open) { return "Nothing is half done in $($Result.Distribution)." }
            'This could not be ended yet:'
            foreach ($name in $open) { Get-NameText $name }
        }
        'free' { "$($Result.Folder) is free in $($Result.Distribution). You can use the name again." }
        default {
            "Connected at $($Result.Folder) in $($Result.Distribution)."
            if ($Result.AutoMount) { 'Auto-mount is on, so it returns whenever WSL starts.' }
            else { 'It stays until you disconnect it or restart WSL or the computer. To connect it at every start, run:'; Get-AutoMountCommand $Result on }
        }
    }
    $Result.Notes | Where-Object { $_ }
}

if ($PassThru) { return (Invoke-DiskAction) }
try { Show-Result (Invoke-DiskAction) } catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
}
