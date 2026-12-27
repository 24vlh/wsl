#requires -Version 7.0
[CmdletBinding()]
param(
    [ValidateSet('Backup','Verify','Restore')][string]$Action,
    [string]$Path,
    [string]$BackupDirectory,
    [string]$Destination,
    [switch]$DryRun,
    [switch]$Help
)
. (Join-Path $PSScriptRoot 'wsl-recovery-lib.ps1')
# Started by you, a problem is one clear sentence. Another script gets the error itself.
$direct = $MyInvocation.CommandOrigin -eq 'Runspace'
trap { if ($direct) { Write-Host "`n$($_.Exception.Message)" -ForegroundColor Red; exit 1 }; break }

if ($Help -or !$Action) {
    Write-Host @"
Backs up, checks and restores one VHDX file, such as an external data disk.
  pwsh -NoProfile -ExecutionPolicy Bypass -File "$PSCommandPath" -Action Backup -Path D:\disks\data.vhdx -BackupDirectory E:\backups

-Action
  Backup    Copy the disk to a new dated folder in -BackupDirectory, then compare the copy.
  Verify    Check a backup against its saved SHA-256. -Path is the backup folder or its .vhdx file.
  Restore   Copy a backup to -Destination, a new .vhdx file. An existing file is never replaced.
-DryRun     Show what would happen. Changes nothing.

Disconnect the disk in Linux first. A disk in use cannot be copied.
"@
    return
}

function Copy-Disk([string]$From, [string]$To, [string]$Expected) {
    try { $source = [IO.File]::Open($From, 'Open', 'Read', 'None') } catch {
        if (![IO.File]::Exists($From)) { throw "There is no file at $From." }
        throw "$From is in use. Disconnect the disk in Linux, or eject it in Windows, then try again."
    }
    $part = "$To.partial"
    try {
        $mark = [byte[]]::new(8)
        if ($source.Read($mark, 0, 8) -ne 8 -or [Text.Encoding]::ASCII.GetString($mark) -ne 'vhdxfile') { throw "$From is not a VHDX file." }
        $source.Position = 0
        $hash = [Security.Cryptography.IncrementalHash]::CreateHash('SHA256')
        $target = [IO.File]::Open($part, 'CreateNew', 'Write', 'None')
        try {
            $buffer = [byte[]]::new(4MB)
            while (($count = $source.Read($buffer, 0, $buffer.Length)) -gt 0) {
                $target.Write($buffer, 0, $count)
                $hash.AppendData($buffer, 0, $count)
                Write-Progress "Copying $([IO.Path]::GetFileName($From))" -PercentComplete ($source.Position * 100 / $source.Length)
            }
            $target.Flush($true)
        } finally { $target.Dispose() }
        Write-Progress 'Copying' -Completed
        $digest = [BitConverter]::ToString($hash.GetHashAndReset()).Replace('-','').ToLowerInvariant()
        if ($Expected -and $digest -ne $Expected) { throw "$From is damaged. Its SHA-256 does not match." }
        Write-Host 'Reading the copy again to compare it'
        if ((Get-Sha256 $part) -ne $digest) { throw 'The copy differs from the original. Check the destination drive.' }
        # A small file with the disk's own ID can belong to it.
        if ([IO.File]::Exists("$From.uuid")) { [IO.File]::Copy("$From.uuid", "$To.uuid") }
        [IO.File]::Move($part, $To)
        Sync-File $To
        $digest
    } finally {
        $source.Dispose()
        if ([IO.File]::Exists($part)) { [IO.File]::Delete($part) }
    }
}

$Path = Get-FullPath $Path '-Path'
if ($Action -eq 'Backup') {
    if ($Path -notlike '*.vhdx' -or ![IO.File]::Exists($Path)) { throw "Choose an existing .vhdx file. There is none at $Path." }
    $name = [IO.Path]::GetFileNameWithoutExtension($Path)
    $folder = Join-Path (Get-FullPath $BackupDirectory '-BackupDirectory') "$name-$(Get-Date -Format yyyyMMdd-HHmmss)"
    Write-Host "Backing up $Path to $folder"
    Assert-Space ([IO.Path]::GetDirectoryName($folder)) ([IO.FileInfo]::new($Path).Length + 1MB) $Path
    if ($DryRun) { Write-Host 'Nothing was changed.'; return }
    New-PrivateFolder $folder
    $copy = Join-Path $folder ([IO.Path]::GetFileName($Path))
    try {
        $digest = Copy-Disk $Path $copy
        Write-Kept "$copy.sha256" "$digest  $([IO.Path]::GetFileName($copy))`n"
    } catch {
        # Only an empty folder goes. A finished copy is never deleted.
        if (![IO.Directory]::EnumerateFileSystemEntries($folder).GetEnumerator().MoveNext()) { [IO.Directory]::Delete($folder) }
        throw
    }
    Write-Host "The backup is complete and checked: $copy" -ForegroundColor Green
    return
}

$files = @(if ([IO.Directory]::Exists($Path)) { [IO.Directory]::GetFiles($Path, '*.vhdx') } else { $Path })
if (!$files -or ![IO.File]::Exists($files[0])) { throw "There is no backup at $Path." }
if ($Action -eq 'Verify') {
    foreach ($file in $files) {
        $digest = Assert-Hash $file
        Write-Host "The backup is complete: $file`nSHA-256 $digest" -ForegroundColor Green
    }
    return
}
if ($files.Count -ne 1) { throw "This backup has $($files.Count) disks. Name one of them with -Path:`n$($files -join "`n")" }
$Path = $files[0]
$Destination = Get-FullPath $Destination '-Destination'
if ($Destination -notlike '*.vhdx') { throw 'The destination is a new file that ends in .vhdx.' }
foreach ($file in $Destination, "$Destination.uuid") { if (Test-Path -LiteralPath $file) { throw "$file already exists. Move it away or choose another name." } }
$digest = Get-SavedHash $Path
if (!$digest) { throw "There is no SHA-256 for $Path. Its .sha256 file must be beside it and name this file." }
Write-Host "Restoring $Path to $Destination"
$parent = [IO.Path]::GetDirectoryName($Destination)
Assert-Space $parent ([IO.FileInfo]::new($Path).Length + 1MB) $Path
if ($DryRun) { Write-Host 'Nothing was changed.'; return }
$null = [IO.Directory]::CreateDirectory($parent)
$null = Copy-Disk $Path $Destination $digest.ToLowerInvariant()
Write-Host "Restored and checked: $Destination" -ForegroundColor Green
Write-Host 'Connect it in Linux, and turn Auto-mount on again if you use it. The original and this copy have the same identity, so never connect both at the same time.'
