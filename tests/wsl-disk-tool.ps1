#requires -Version 7.0
# Runs scripts/disk/wsl-disk.ps1 on Linux against a small imitation of WSL. No disk or distribution is touched.
$ErrorActionPreference = 'Stop'
$source = @((Join-Path $PSScriptRoot '../scripts/disk'), $PSScriptRoot) | Where-Object { Test-Path (Join-Path $_ 'wsl-disk.ps1') } | Select-Object -First 1
if (!$source) { throw 'Missing scripts/disk/wsl-disk.ps1' }
$area = Join-Path ([IO.Path]::GetTempPath()) ('wsl-disk-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Force "$area/System32", "$area/tool", "$area/disks", "$area/local"
$oldRoot = $env:SystemRoot
$env:SystemRoot = $area
$oldLocal = $env:XDG_DATA_HOME
$env:XDG_DATA_HOME = "$area/local"
$env:FAKE_WSL = "$area/state"
$image = '11111111-2222-4333-8444-555555555555'
$disk = "$area/disks/data.vhdx"
# The tool must work from a folder that holds nothing else.
Copy-Item "$source/wsl-disk.ps1", "$source/wsl-disk.py" "$area/tool"
$tool = "$area/tool/wsl-disk.ps1"

@'
#!/bin/sh
# A stopped WSL attaches its earlier disks again when it starts, as the real one does.
s=$FAKE_WSL
echo "$*" >> "$s/log"
said() { if [ -e "$s/fail-$1" ]; then cat "$s/fail-$1"; exit 1; fi; }
boot() { if [ ! -e "$s/vm" ]; then : > "$s/vm"; for f in "$s"/saved-*; do [ ! -e "$f" ] || : > "$s/attached-${f##*saved-}"; done; fi; }
case $1 in
  --list) [ ! -e "$s/running" ] || echo Linux; exit ;;
  --mount|--unmount)
    boot
    id=$(cut -d' ' -f1 "$2")
    said "${1#--}"
    if [ "$1" = --mount ]; then
      if [ -e "$s/attached-$id" ]; then echo 'Error code: Wsl/Service/AttachDisk/WSL_E_USER_VHD_ALREADY_ATTACHED'; exit 1; fi
      : > "$s/attached-$id"; : > "$s/saved-$id"
    else rm -f "$s/attached-$id" "$s/saved-$id"; fi
    exit ;;
esac
boot; : > "$s/running"
while [ "$1" != --exec ]; do shift; done
shift
# With a UTF-8 console, Windows PowerShell puts a byte order mark in front of every input.
mark() { /usr/bin/printf '\357\273\277'; }
if [ "$1" != /usr/bin/env ]; then
  if [ -e "$s/late" ]; then cat "$s/late"; [ ! -e "$s/once" ] || rm "$s/late"; exit 255; fi
  said start; [ ! -e "$s/slow" ] || exec sleep 30
  # As WSL 3.0.5 does, this reports a failure if the program ended before its input arrived.
  (trap '' PIPE; sleep 0.05; mark 2>/dev/null || : > "$s/unread") | "$@" || exit
  [ ! -e "$s/unread" ]; exit
fi
if [ -e "$s/python" ]; then { mark; cat; } | "$@"; exit; fi
cmp -s - "$s/helper" || { echo 'The helper arrived changed'; exit 1; }
while [ "$1" != -c ]; do shift; done
shift
action=$2 id=$3
# Not echo, because the sh of Ubuntu and Debian turns the \\t of a Windows path into a tab.
answer() { printf '{"result": %s}\n' "$1"; exit; }
if [ -e "$s/fail-$action" ]; then echo "{\"error\": \"busy\", \"message\": \"$(cat "$s/fail-$action")\"}"; exit; fi
auto=false; [ ! -e "$s/auto-$id" ] || auto=true
case $action in
  status)
    state=detached folders=
    [ ! -e "$s/attached-$id" ] || state=attached
    [ ! -e "$s/mounted-$id" ] || { state=connected; folders='"/data"'; }
    known=
    for f in "$s"/auto-*; do [ ! -e "$f" ] || known="${f##*auto-}"; done
    if [ -z "$id" ] && [ -n "$known" ]; then
      answer "{\"disks\": [{\"image\": \"$known\", \"rule\": \"/data\", \"path\": \"$(cat "$s/auto-$known")\", \"auto\": true, \"state\": \"detached\", \"folders\": [], \"problem\": \"Windows found no file.\"}]}"
    fi
    [ -n "$id" ] || answer '{"disks": []}'
    answer "{\"disks\": [{\"image\": \"$id\", \"rule\": null, \"auto\": $auto, \"state\": \"$state\", \"folders\": [$folders], \"uuid\": null, \"label\": null}]}" ;;
  format)
    # Formatting it again with another UUID would be refused.
    [ ! -e "$s/uuid" ] || [ "$(cat "$s/uuid")" = "$6" ] || { echo '{"error": "content", "message": "The disk already contains data."}'; exit; }
    echo "$6" > "$s/uuid"; answer '{"state": "formatted"}' ;;
  connect)
    : > "$s/mounted-$id"
    case $7 in on) echo "$8" > "$s/auto-$id"; auto=true ;; off) rm -f "$s/auto-$id"; auto=false ;; esac
    answer "{\"state\": \"connected\", \"folder\": \"$5\", \"uuid\": \"$6\", \"auto\": $auto, \"notes\": [\"A note.\"]}" ;;
  auto) if [ "$4" = on ]; then echo "$5" > "$s/auto-$id"; else rm -f "$s/auto-$id"; fi; answer '{"state": "auto"}' ;;
  names|finish)
    [ -e "$s/names" ] || [ -n "$id" ] || answer '{"names": []}'
    [ -e "$s/names" ] || answer "{\"names\": [{\"folder\": \"$id\", \"state\": \"free\", \"message\": \"\"}]}"
    answer "$(cat "$s/names")" ;;
  free) [ "$id" = /data ] || exit 1; answer "$(cat "$s/name")" ;;
  witness) [ -e "$s/attached-$id" ] || exit 1; echo "$id" > "$s/witness"; answer '{"state": "attached"}' ;;
  disconnect)
    rm -f "$s/mounted-$id"
    state=detached; [ ! -e "$s/attached-$id" ] || state=attached
    [ ! -e "$s/shared" ] || state=shared
    notes=; [ ! -e "$s/lost" ] || notes='"A lost write."'
    answer "{\"state\": \"$state\", \"folder\": \"/data\", \"kept\": [], \"lines\": [], \"auto\": $auto, \"notes\": [$notes]}" ;;
esac
'@.Replace("`r", '') | ForEach-Object { [IO.File]::WriteAllText("$area/System32/wsl.exe", $_) }
chmod 755 "$area/System32/wsl.exe"

# Stands in for the Windows disk functions. A file holds its identity and size.
Add-Type -TypeDefinition @'
using System;
using System.IO;
public static class WslDataDisk {
    public sealed class Image { public string Id; public long Capacity; public bool Attached; }
    public static Image Inspect(string path) {
        var parts = File.ReadAllText(path).Split(' ');
        return new Image { Id=parts[0], Capacity=long.Parse(parts[1]), Attached=File.Exists(Environment.GetEnvironmentVariable("FAKE_WSL") + "/attached-" + parts[0]) };
    }
    public static string Create(string path, long size) {
        var id = Guid.NewGuid().ToString("D");
        using (var file = new StreamWriter(new FileStream(path, FileMode.CreateNew))) file.Write(id + " " + size);
        return id;
    }
}
'@
$flags = 15 # As WSL 2 writes it. WSL 1 writes 7, and the value named Version is 2 for both.
function Get-ChildItem { [pscustomobject]@{ PSChildName='{ONE}'; PSPath='one' } }
function Get-ItemProperty([string]$LiteralPath) {
    if ($LiteralPath -ne 'one') { return [pscustomobject]@{ DefaultDistribution='{ONE}' } }
    [pscustomobject]@{ DistributionName='Linux'; Version=2; Flags=$flags; BasePath="$area/disks"; VhdFileName='system.vhdx' }
}
function Reset([string[]]$State = @()) {
    if (Test-Path $env:FAKE_WSL) { Remove-Item -Recurse $env:FAKE_WSL }
    Remove-Item "$area/disks/*"
    $null = New-Item -ItemType Directory $env:FAKE_WSL
    Copy-Item "$area/tool/wsl-disk.py" "$env:FAKE_WSL/helper"
    [IO.File]::WriteAllText($disk, "$image 1073741824")
    foreach ($name in $State) { Set-State $name }
}
function Set-State([string]$Name, [string]$Text = '') { [IO.File]::WriteAllText("$env:FAKE_WSL/$Name", $Text) }
function Test-State([string]$Name) { Test-Path "$env:FAKE_WSL/$Name" }
function Get-Log([string]$Pattern) { @(Get-Content "$env:FAKE_WSL/log" | Where-Object { $_ -match $Pattern }) }
function Require($Condition, [string]$Message) { if (!$Condition) { Get-Content "$env:FAKE_WSL/log" | Write-Host; throw "Failed: $Message" } }
function Reject([scriptblock]$Action, [string]$Text) {
    try { $null = & $Action } catch {
        if ($_.Exception.Message -notlike "*$Text*") { throw "Expected '$Text' but got: $($_.Exception.Message)" }
        return
    }
    throw "Expected a refusal: $Text"
}

try {
    # Nothing runs yet.
    Reset
    $done = & $tool connect $disk -Folder /data -PassThru
    Require ($done.Folder -eq '/data' -and $done.Distribution -eq 'Linux' -and (Test-State "mounted-$image")) 'connect from a stopped WSL'
    Require ((Get-Log '^--mount ').Count -eq 1 -and !$done.AutoMount) 'one attachment, no Auto-mount unless asked'
    $null = & $tool connect $disk -PassThru
    Require ((Get-Log '^--mount ').Count -eq 1) 'a second connect changes nothing'

    # After an idle stop WSL attaches the disk by itself.
    Reset "saved-$image"
    $null = & $tool connect $disk -Folder /data -PassThru
    Require ((Test-State "mounted-$image") -and !(Get-Log '^--mount ')) 'mount a disk that WSL attached again'

    Reset
    Set-State fail-mount 'Error code: Wsl/Service/AttachDisk/MountVhd/HCS/ERROR_SHARING_VIOLATION'
    Reject { & $tool connect $disk -Folder /data -PassThru } 'Another program uses this file'
    Require (!(Test-State "mounted-$image")) 'nothing mounted after a refused attachment'
    Set-State fail-mount 'Error code: Wsl/Service/AttachDisk/MountDisk/HCS/E_ACCESSDENIED'
    Reject { & $tool connect $disk -Folder /data -PassThru } "icacls `"$disk`" /grant"

    Reset
    Set-State fail-connect '/data already contains files.'
    Reject { & $tool connect $disk -Folder /data -PassThru } '/data already contains files.'
    Require (!(Test-State "attached-$image") -and (Get-Log '^--unmount').Count -eq 1) 'a refused connection leaves the file free'
    Set-State "attached-$image"
    Reject { & $tool connect $disk -Folder /data -PassThru } '/data already contains files.'
    Require ((Test-State "attached-$image") -and (Get-Log '^--unmount').Count -eq 1) 'a disk that was attached before stays attached'

    # Auto-mount belongs to the disk and is kept in Linux, with the place of the file.
    Reset
    $null = & $tool connect $disk -Folder /data -PassThru
    $done = & $tool set $disk -AutoMount on -PassThru
    Require ($done.AutoMount -and $done.Folder -eq '/data' -and (Get-Log " status $image$")) 'a connected disk without a rule is asked for by its ID'
    Reset
    Require ((& $tool connect $disk -Folder /data -AutoMount on -PassThru).AutoMount) 'connect with Auto-mount'
    Require (Get-Log " connect $image 1073741824 /data - on $([regex]::Escape($disk))$") 'the place of the file reaches Linux'
    Require ((& $tool connect $disk -PassThru).AutoMount) 'connecting again keeps it'
    Require ("$(& $tool connect $disk 6>&1)" -like '*A note.') 'notes from Linux are shown'
    $marker = "$area/local/WslDataDisks/session-one.vhdx"
    Require (!(Test-Path $marker)) 'no marker disk before it is needed'
    $done = & $tool disconnect $disk -PassThru
    $id = (Get-Content $marker).Split(' ')[0]
    Require ($done.AutoMount -and $done.Remembered -and (Test-State "attached-$id") -and (Get-Content "$env:FAKE_WSL/witness") -eq $id) 'Linux can tell idle from a real start'
    $null = & $tool disconnect $disk -PassThru
    Require ((Get-Content $marker).Split(' ')[0] -eq $id -and (Get-Log '^--mount .*session').Count -eq 1) 'one marker disk is enough'
    Set-State fail-witness 'No.'
    Require (!(& $tool disconnect $disk -PassThru).Remembered) 'a missing marker is not hidden'
    Require (("$(& $tool status 6>&1)") -match 'Not connected at /data .* Auto-mount on   Windows found no file\.') 'status names a problem of the last start'
    Remove-Item $disk
    $done = & $tool set $disk -AutoMount off -PassThru
    Require (!$done.AutoMount -and !(Test-State "auto-$image")) 'turn it off although the file is gone'
    Reject { & $tool set $disk -AutoMount on -PassThru } 'does not know this disk'
    Reject { & $tool set $disk -PassThru } '-AutoMount on or -AutoMount off'

    Reset
    # A hint is a whole command. The test runs it as it is printed, only without the start of another PowerShell.
    $said = & $tool connect $disk -Folder /data -AutoMount off 6>&1 | Out-String
    $hint = [regex]::Match($said, '(?m)^pwsh -NoProfile -ExecutionPolicy Bypass -File (.+ -AutoMount on)\r?$').Groups[1].Value
    Require $hint "no command for Auto-mount: $said"
    Require ((Invoke-Expression "& $hint -PassThru").AutoMount) 'the command turns Auto-mount on'
    $said = & $tool disconnect $disk 6>&1 | Out-String
    $hint = [regex]::Match($said, '(?m)^pwsh -NoProfile -ExecutionPolicy Bypass -File (.+ -AutoMount off)\r?$').Groups[1].Value
    Require $hint "no command against Auto-mount: $said"
    Require (!(Invoke-Expression "& $hint -PassThru").AutoMount) 'the command turns Auto-mount off'

    Reset
    Set-Content "$disk.uuid" '22222222-2222-4333-8444-555555555555'
    $null = & $tool connect $disk -Folder /data -PassThru
    Require (Get-Log " connect $image 1073741824 /data 22222222-") 'the saved UUID reaches Linux'
    Set-Content "$disk.uuid" 'text'
    Reject { & $tool connect $disk -Folder /data -PassThru } 'is damaged'

    # Refusals that need no WSL call.
    Reset
    Reject { & $tool connect $disk -Distribution Other -Folder /data -PassThru } 'Choose one distribution'
    Reject { & $tool connect "$area/disks/none.vhdx" -Folder /data -PassThru } 'no file at'
    Reject { & $tool connect "$area/disks/system.vhdx" -Folder /data -PassThru } 'system disk'
    Reject { & $tool connect '\\server\share\data.vhdx' -Folder /data -PassThru } 'local drive'
    Reject { & $tool connect "$area/disks/data.img" -Folder /data -PassThru } '.vhdx'
    Reject { & $tool disconnect -PassThru } 'Name the disk file'
    Require (!(Test-State log)) 'refused before WSL starts'
    Reject { & $tool connect $disk -PassThru } '-Folder /data'

    # Status never starts WSL.
    Reset
    Require (!(& $tool status -PassThru).Running -and !(Test-State running)) 'status leaves WSL stopped'
    Set-State running
    Set-State "attached-$image"
    Require ((& $tool status $disk -PassThru).Disks[0].state -eq 'attached') 'status of a named disk'

    Reset
    Set-State fail-start 'Error code: Wsl/Service/CreateInstance/E_FAIL'
    Reject { & $tool start -PassThru } 'did not start. Error code: Wsl/Service/CreateInstance/E_FAIL'
    Set-State fail-start "User not found.`nError code: Wsl/WSL_E_USER_NOT_FOUND`nIf this error was unexpected, please file an issue at https://github.com/microsoft/WSL/issues.`n<3>WSL (4 - Relay) ERROR: getpwnam failed"
    try { $null = & $tool start -PassThru } catch { $said = $_.Exception.Message }
    Require ($said -eq 'Linux did not start. User not found. Error code: Wsl/WSL_E_USER_NOT_FOUND') 'an error without WSL''s own log'
    Set-State fail-start "<3>WSL (4 - Relay) ERROR: CreateProcessCommon:754: Connection refused`n"
    Reject { & $tool start -PassThru } 'Linux did not start. WSL ended with code 1: WSL (4 - Relay) ERROR: CreateProcessCommon:754: Connection refused'
    Set-State fail-start
    Reject { & $tool start -PassThru } 'Linux did not start. WSL ended with code 1 and gave no reason.'

    # The helper gets its own text without the byte order mark, because it saves that text in Linux.
    Reset python
    $null = New-Item -ItemType Directory "$area/marked"
    Copy-Item "$source/wsl-disk.ps1" "$area/marked"
    Set-Content "$area/marked/wsl-disk.py" "import json; print(json.dumps(dict(error='text', message='It begins with ' + str(SOURCE[:6]))))"
    Reject { & "$area/marked/wsl-disk.ps1" start -PassThru } "It begins with b'import'"

    # Disconnect.
    Reset
    $null = & $tool connect $disk -Folder /data -PassThru
    Set-State fail-disconnect 'In use by vim (12).'
    Reject { & $tool disconnect $disk -PassThru } 'In use by vim (12).'
    Require ((Test-State "attached-$image") -and !(Get-Log '^--unmount')) 'a used disk stays attached'
    Remove-Item "$env:FAKE_WSL/fail-disconnect"
    Set-State shared
    Reject { & $tool disconnect $disk -PassThru } 'Disconnect it there too'
    Require (!(Get-Log '^--unmount')) 'a disk that another distribution uses stays attached'
    Remove-Item "$env:FAKE_WSL/shared"
    $null = & $tool disconnect $disk -PassThru
    Require (!(Test-State "attached-$image") -and (Get-Log '^--unmount').Count -eq 1) 'disconnect detaches'
    $null = & $tool disconnect $disk -PassThru
    Require ((Get-Log '^--unmount').Count -eq 1) 'a second disconnect is harmless'
    Reset "saved-$image"
    $null = & $tool disconnect $disk -PassThru
    Require (!(Test-State "attached-$image") -and !(Test-State "saved-$image")) 'disconnect a disk that WSL attached again'
    $null = & $tool connect $disk -Folder /data -PassThru
    Set-State fail-unmount 'Error code: Wsl/Service/DetachDisk/E_FAIL'
    Reject { & $tool disconnect $disk -PassThru } 'did not detach the disk'

    # A lost write is told with the result and with every error.
    Reset
    Set-State lost
    $null = & $tool connect $disk -Folder /data -PassThru
    Set-State shared
    Reject { & $tool disconnect $disk -PassThru } '-Distribution. A lost write.'
    Remove-Item "$env:FAKE_WSL/shared"
    Set-State fail-unmount 'Error code: Wsl/Service/DetachDisk/E_FAIL'
    Reject { & $tool disconnect $disk -PassThru } 'E_FAIL A lost write.'
    Remove-Item "$env:FAKE_WSL/fail-unmount"
    Require ((& $tool disconnect $disk) -ccontains 'A lost write.') 'a lost write is shown after a disconnect'

    # Create.
    $new = "$area/disks/new.vhdx"
    Reset
    $done = & $tool create $new -Folder /data -SizeGB 3 -Label work -PassThru
    $uuid = (Get-Content "$new.uuid").Trim()
    Require ($uuid -eq (Get-Content "$env:FAKE_WSL/uuid").Trim() -and $done.Uuid -eq $uuid) 'one UUID in Linux and beside the file'
    Require (Get-Log " format [0-9a-f-]+ 3221225472 /data [0-9a-f-]+ $(id -u) work$") 'size, folder, user and label'
    Reject { & $tool create $new -Folder /data -SizeGB 3 -PassThru } 'already exists'
    Reject { & $tool create "$new/none/new.vhdx" -Folder /data -SizeGB 3 -PassThru } 'cannot create the folder'
    Reject { & $tool create "$area/disks/other.vhdx" -PassThru } '-SizeGB 50'
    Remove-Item "$env:FAKE_WSL/uuid"
    $null = & $tool create "$area/new folder/owned.vhdx" -Folder /owned -SizeGB 3 -Owner developer -PassThru
    Require ((Get-Log '--user developer --cd / --exec /bin/sh -c .*id -u$').Count -eq 1) 'the chosen user owns a new disk'
    Reset
    Set-State fail-start 'It failed.'
    Reject { & $tool create $new -Folder /data -SizeGB 3 -PassThru } 'It failed.'
    Require (!(Test-Path $new)) 'no file when Linux does not start'
    foreach ($step in 'mount','format','connect') {
        foreach ($choice in 'Keep','Remove') {
            Reset
            Set-State "fail-$step" 'It failed.'
            Reject { & $tool create $new -Folder /data -SizeGB 3 -OnFailure $choice -PassThru } 'It failed.'
            Require ((Test-Path $new) -eq ($choice -eq 'Keep')) "$choice after a failed $step"
            if ($choice -eq 'Keep') {
                Remove-Item "$env:FAKE_WSL/fail-$step"
                $null = & $tool connect $new -Folder /data -Format -PassThru
                Require (Test-State "mounted-$((Get-Content $new).Split(' ')[0])") "finish later after a failed $step"
            } else {
                Require (!(Test-Path "$new.uuid") -and !(Get-Item "$env:FAKE_WSL/attached-*")) "nothing left after a failed $step"
            }
        }
    }

    # On a very busy computer WSL answers too late or without a word. A start is repeated, for a limited time.
    # A program ends with 255 here where Windows says -1.
    $text = (Get-Content -Raw $tool).Replace('$result.Exit -ne -1', '$result.Exit -ne 255').Replace('Start-Sleep 5', 'Start-Sleep -Milliseconds 20')
    Set-Content "$area/tool/late.ps1" $text
    foreach ($reason in '', 'Error code: Wsl/Service/WSAETIMEDOUT') {
        Reset once
        Set-State late $reason
        Require ((& "$area/tool/late.ps1" start -PassThru).Running) "a start after a late answer: $reason"
    }
    Set-Content "$area/tool/late.ps1" $text.Replace('TotalMinutes -ge 5', 'TotalMilliseconds -ge 100')
    Reset
    Set-State late 'Error code: Wsl/Service/WSAETIMEDOUT'
    Reject { & "$area/tool/late.ps1" start -PassThru } 'did not start. Error code: Wsl/Service/WSAETIMEDOUT'

    # A call that takes too long is reported as such, not as cancelled.
    Reset slow
    $text = (Get-Content -Raw $tool).Replace('-Seconds 180', '-Seconds 1')
    Set-Content "$area/tool/quick.ps1" $text
    Reject { & "$area/tool/quick.ps1" start -PassThru } 'did not finish within 1 seconds'

    # Folder names are listed with the words of Linux and with facts. Only a person gives one back.
    function Set-Names([hashtable[]]$Names) {
        $all = foreach ($name in $Names) {
            $full = [ordered]@{ folder='/data'; state='free'; sure=$false; by='unknown'; removable=$false; why=''; message=''; image=$null; path=$null; locked=$false
                                owner=$null; born=$null; files=@(); count=0; folders=0; size=0; complete=$true; line=$null }
            foreach ($key in $name.Keys) { if (!$full.Contains($key)) { throw "No such field: $key" }; $full[$key] = $name[$key] }
            $full
        }
        Set-State names (ConvertTo-Json @{ names=@($all) } -Depth 5 -Compress)
        if ($all) { Set-State name (ConvertTo-Json @($all)[0] -Depth 5 -Compress) }
    }
    # A folder that no disk can use is refused before a file is made, and without a question.
    foreach ($state in 'refused','files','line','used','unknown') {
        Reset
        Set-Names @(@{ folder='/data'; state=$state; message='The reason of Linux.' })
        Reject { & $tool create $new -Folder /data -SizeGB 3 -PassThru } '/data cannot be used for a new disk. The reason of Linux. Nothing was created.'
        Require (!(Test-Path $new) -and !(Get-Log '^--mount')) "nothing is made for a folder that is $state"
    }
    # Linux answers with the usual form of a path. A name in another form is not the one that was asked for.
    Reset
    Set-Names @(@{ folder='/data'; state='free'; message='' })
    Reject { & $tool create $new -Folder /x/../data -SizeGB 3 -PassThru } 'Give the whole path in Linux, such as /data. Nothing was created.'
    Require (!(Test-Path $new) -and !(Get-Log '^--mount')) 'nothing is made for a path with dots'
    Reset
    Set-Names @(@{ folder='/data'; state='left' })
    Require ((& $tool create $new -Folder /data -SizeGB 3 -PassThru).State -eq 'connected') 'an empty folder of an earlier disk can be used'
    Reset
    Set-Names @()
    Require ("$(& $tool names 6>&1)" -match 'No folder in Linux is used or reserved') 'no names'
    Require ("$(& $tool finish 6>&1)" -eq 'Nothing is half done in Linux.') 'nothing to finish'
    Reset
    Set-Names @{ folder='/one'; state='used'; message='A disk is connected there.' },
        @{ folder='/two'; state='returns'; path='D:\two.vhdx'; image='abc'; message='Auto-mount connects it again.' },
        @{ folder='/three'; state='files'; files='a','b'; count=2; size=1536; owner='root'; born=1798761600; message='It is not empty.' },
        @{ folder='/four'; state='line'; line=7; message='Line 7 of /etc/fstab uses it.' },
        @{ folder='/five'; state='left'; message='It is empty.' }, @{ folder='/six'; state='left'; sure=$true; image='def'; message='This tool made it.' },
        @{ folder='/seven'; state='unfinished'; sure=$true; message='It stopped halfway.' }, @{ folder='/eight'; state='unknown'; message='Linux cannot read it.' },
        @{ folder='/nine'; state='files'; files=@('c'); count=1; complete=$false; message='It is not empty.' }
    $said = (& $tool names 6>&1 | Out-String).Replace("`r", '')
    $day = [DateTimeOffset]::FromUnixTimeSeconds(1798761600).LocalDateTime.ToString('yyyy-MM-dd HH:mm')
    foreach ($text in "/one  A disk is connected there.`n/two", "/two  Auto-mount connects it again.`n  Disk D:\two.vhdx.`n  If the disk should not come back: free /two`n",
        "/three  It is not empty.`n  2 entries, 1.5 KB, such as a, b. Made on $day. Belongs to root.`n  Afterwards: free /three`n", "/four  Line 7 of /etc/fstab uses it.`n/five",
        "/five  It is empty.`n  If you know that nothing needs it: free /five`n", "/six  This tool made it.`n  Disk def.`n  To give the name back: free /six`n",
        "/seven  It stopped halfway.`n  To end it now: finish`n", "/eight  Linux cannot read it.`n/nine", "  At least 1 entry, 0 bytes, such as c.`n") {
        Require ($said.Contains($text)) "names says: $text`nbut it said:`n$said"
    }
    Require (!(Get-Log ' free ') -and !(Get-Log ' finish')) 'names only looks'
    $done = & $tool names /six -PassThru
    Require ($done.Names.Count -eq 1 -and $done.Names[0].image -eq 'def' -and (Get-Log ' names /six$')) 'one folder with all its fields'
    $said = "$(& $tool finish 6>&1)"
    Require ($said -like 'This could not be ended yet: /seven *' -and $said -notlike '*/six*') 'finish names only what is still half done'
    Set-Names @{ message='There is no such folder.' }
    Require ("$(& $tool free /data 6>&1)" -match '/data is free in Linux') 'free by position'
    Require ((& $tool free -Folder /data -PassThru).State -eq 'free') 'free with -Folder'
    foreach ($state in 'files','refused') {
        Set-Names @{ state=$state; message="Linux says $state." }
        Reject { & $tool free /data -PassThru } "/data is not free for a disk. Linux says $state."
    }
    Set-State fail-free 'A disk is connected at /data. Disconnect it first.'
    Reject { & $tool free /data -PassThru } 'Disconnect it first'
    Reject { & $tool free -PassThru } 'Name the Linux folder: free /data'
    Reject { & $tool free data -PassThru } 'Name the Linux folder: free /data'
    Reject { & $tool names data -PassThru } 'Name the Linux folder: names /data'

    $flags = 7
    Reject { & $tool connect $disk -Folder /data -PassThru } 'Linux uses WSL 1, which cannot use VHDX disks'
    $flags = 15

    # As a command it prints one plain sentence and an exit code.
    Reset
    $said = & $tool status 6>&1
    Require ("$said" -eq 'Linux is stopped. Start it with: start') 'plain status'
    Write-Host 'Disk tool: connect, disconnect, create, status, start, names, finish and free behave as described.'
} finally {
    $env:SystemRoot = $oldRoot
    $env:XDG_DATA_HOME = $oldLocal
    Remove-Item -Recurse -Force $area
}
