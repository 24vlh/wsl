#requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateSet('status','on','off')][string]$Action = 'status',
    [string]$ConfigFile = (Join-Path ([Environment]::GetFolderPath('UserProfile')) '.wslconfig'),
    [switch]$Help
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($Help) {
    Write-Host @"
Keeps WSL running when idle. Without this, Linux stops about 15 seconds after its last program ends.
  powershell -NoProfile -ExecutionPolicy Bypass -File "$PSCommandPath" on

  status   Show the current setting (default)
  on       Keep every distribution running until you stop it, sign out or restart Windows
  off      Let WSL stop idle distributions again

It writes two lines in .wslconfig in your user folder and keeps your other settings. The old file is saved beside it first.
The setting counts for every distribution, keeps its memory in use and takes effect the next time WSL starts.
Disks stay connected without it.
"@
    return
}

$keys = @(@('general','instanceIdleTimeout'), @('wsl2','vmIdleTimeout'))
$path = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ConfigFile)

function Read-Config {
    if (!(Test-Path -LiteralPath $path)) { return $null }
    if ((Get-Item -LiteralPath $path -Force).Attributes -band ([IO.FileAttributes]::ReparsePoint -bor [IO.FileAttributes]::Directory)) {
        throw "$path is a link or a folder, so it is left alone. Change the two lines yourself."
    }
    return ,[IO.File]::ReadAllBytes($path)
}

function ConvertTo-Text([byte[]]$Bytes) {
    try { $text = (New-Object Text.UTF8Encoding $false, $true).GetString($Bytes) } catch { $text = "`0" }
    if ($text.Contains("`0")) { throw "$path is not saved as UTF-8, so it is left alone. Save it as UTF-8 in Notepad and try again." }
    return $text
}

# Each line with its section and key, read as WSL reads them.
function ConvertTo-Lines([string]$Text) {
    $section = ''
    foreach ($match in [regex]::Matches($Text, '[^\r\n]*(?:\r\n|\r|\n)|[^\r\n]+$')) {
        $line = $match.Value
        $key = $value = ''
        $plain = $line.TrimStart([char]0xFEFF)
        $header = $plain -match '^\s*\[([^\]#]*)\]'
        if ($header) { $section = $Matches[1].Trim() }
        elseif ($plain -match '^\s*([^=#\s]+)\s*=([^#\r\n]*)') { $key, $value = $Matches[1], $Matches[2].Trim().Trim('"') }
        [pscustomobject]@{ Text=$line; Section=$section; Header=$header; Key=$key; Value=$value }
    }
}

function Find-Key($Lines, $Pair) { @($Lines | Where-Object { $_.Section -eq $Pair[0] -and $_.Key -eq $Pair[1] }) }

function Get-State($Lines) {
    $values = @(foreach ($pair in $keys) { $found = @(Find-Key $Lines $pair); if ($found) { $found[0].Value } else { $null } })
    if (@($values | Where-Object { $_ -match '^-0*[1-9]\d*$' }).Count -eq 2) { return 'On' }
    if (@($values | Where-Object { $null -ne $_ }).Count -eq 0) { return 'Off' }
    $shown = for ($i = 0; $i -lt 2; $i++) { "$($keys[$i][1]) = $(if ($null -eq $values[$i]) { 'not set' } else { $values[$i] })" }
    return "Changed by hand: $($shown -join ', ')"
}

function Get-OnText([Collections.Generic.List[object]]$Lines, [string]$Break) {
    foreach ($pair in $keys) {
        $found = @(Find-Key $Lines $pair)
        if ($found) {
            $found[0].Text = $found[0].Text -replace '^([^=]*=[ \t]*)([^#\r\n]*?)([ \t]*(?:#[^\r\n]*)?)(\r\n|\r|\n|$)', '${1}-1${3}${4}'
            $found | Select-Object -Skip 1 | ForEach-Object { $null = $Lines.Remove($_) }
            continue
        }
        $new = [pscustomobject]@{ Text="$($pair[1])=-1$Break"; Section=$pair[0]; Header=$false; Key=$pair[1]; Value='-1' }
        $head = @($Lines | Where-Object { $_.Header -and $_.Section -eq $pair[0] })
        if (!$head) {
            $head = @([pscustomobject]@{ Text="[$($pair[0])]$Break"; Section=$pair[0]; Header=$true; Key=''; Value='' })
            if ($Lines.Count -and $Lines[$Lines.Count - 1].Text -notmatch '[\r\n]$') { $Lines[$Lines.Count - 1].Text += $Break }
            $Lines.Add($head[0])
        } elseif ($head[0].Text -notmatch '[\r\n]$') { $head[0].Text += $Break }
        $Lines.Insert($Lines.IndexOf($head[0]) + 1, $new)
    }
    return -join $Lines.Text
}

function Get-OffText([Collections.Generic.List[object]]$Lines) {
    $emptied = New-Object Collections.Generic.List[object]
    foreach ($line in @($keys | ForEach-Object { Find-Key $Lines $_ })) {
        for ($i = $Lines.IndexOf($line); !$Lines[$i].Header; $i--) { }
        $emptied.Add($Lines[$i])
        $null = $Lines.Remove($line)
    }
    foreach ($head in $emptied) {
        $start = $Lines.IndexOf($head)
        if ($start -lt 0 -or $head.Text -match '#') { continue }
        for ($end = $start + 1; $end -lt $Lines.Count -and !$Lines[$end].Header; $end++) { }
        if (-not (-join @($Lines.GetRange($start + 1, $end - $start - 1) | ForEach-Object Text)).Trim()) { $Lines.RemoveRange($start, $end - $start) }
    }
    return -join @($Lines | ForEach-Object Text)
}

function Save-Config($Before, [string]$Text) {
    $stamp = Get-Date -Format yyyyMMdd-HHmmss
    $temp = "$path.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        if ($Text.Trim([char]0xFEFF, ' ', "`t", "`r", "`n")) { [IO.File]::WriteAllBytes($temp, (New-Object Text.UTF8Encoding $false).GetBytes($Text)) }
        $now = Read-Config
        if (($null -eq $now) -ne ($null -eq $Before) -or ($null -ne $now -and [Convert]::ToBase64String($now) -ne [Convert]::ToBase64String($Before))) {
            throw "$path was changed by another program just now. Nothing was written. Try again."
        }
        if ($null -ne $now) {
            $copy = "$path.backup-$stamp"
            [IO.File]::Copy($path, $copy)
            Write-Host "The previous file is saved as $copy"
        }
        if (!(Test-Path -LiteralPath $temp)) { [IO.File]::Delete($path) }
        elseif ($null -ne $now) { [IO.File]::Replace($temp, $path, [NullString]::Value) }
        else { [IO.File]::Move($temp, $path) }
    } finally { if (Test-Path -LiteralPath $temp) { [IO.File]::Delete($temp) } }
}

try {
    $before = Read-Config
    $text = if ($null -eq $before) { '' } else { ConvertTo-Text $before }
    $lines = New-Object Collections.Generic.List[object]
    ConvertTo-Lines $text | ForEach-Object { $lines.Add($_) }
    $state = Get-State $lines
    if ($Action -eq 'status') { Write-Host "Keep WSL running when idle: $state"; return }
    if ($state -eq $Action) { Write-Host "Already $Action. Nothing was changed."; return }
    $break = if ($text -match '\r\n|\n|\r') { $Matches[0] } else { "`r`n" }
    Save-Config $before $(if ($Action -eq 'on') { Get-OnText $lines $break } else { Get-OffText $lines })
    if ($Action -eq 'on') {
        Write-Host 'On. WSL keeps every distribution running, also when it is idle. That keeps its memory in use.' -ForegroundColor Green
    } else { Write-Host 'Off. WSL stops an idle distribution by itself again.' -ForegroundColor Green }
    Write-Host 'This counts from the next start of WSL. Save your work, then run: wsl --shutdown'
} catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
}
