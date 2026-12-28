#requires -Version 7.0
# Checks the Windows side of the setup with made-up commands in place of WSL.
# It runs on Windows and Linux and never touches a real distribution.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$work = Join-Path ([IO.Path]::GetTempPath()) "wsl-setup-test-$([guid]::NewGuid().ToString('N'))"
$null = New-Item -ItemType Directory $work

function Assert($Condition, [string]$Text) { if (!$Condition) { throw "[setup] $Text" } }
function Assert-Refused([scriptblock]$Action, [string]$Reason) {
    try { $null = & $Action *>&1 } catch { Assert ($_.Exception.Message -like "*$Reason*") "Expected '$Reason', got: $($_.Exception.Message)"; return }
    throw "[setup] Not refused: $Reason"
}

try {
    foreach ($name in 'centos','ubuntu','debian') {
        # The folder alone, with made-up answers from Windows and WSL.
        $only = Join-Path $work "only $name"
        Copy-Item -Recurse (Join-Path $root "scripts/linux/$name") $only
        $script = Join-Path $only 'wsl-setup.ps1'
        $help = & $script -Help *>&1 | Out-String
        Assert ($help -match '-Action' -and $help -match 'Install') "$name has no help"
        Assert ((& $script *>&1 | Out-String) -eq $help) "$name does something without an action"
        [IO.File]::WriteAllText($script, [IO.File]::ReadAllText($script).Replace('if (!$IsWindows)','if ($false)'))
        [IO.File]::AppendAllText((Join-Path $only 'wsl-setup-lib.ps1'), @'

function Test-Administrator { $Fake.Admin }
function Test-WslName([string]$Name) { [bool]$Fake.Registered[$Name] }
function Start-Sleep { $Fake.Waited++; if (!$Fake.Patient) { Set-Variable WslPatience 0 -Scope Script } }
function Start-Process([string]$FilePath, $ArgumentList, $Verb, [switch]$PassThru) {
    $Fake.Calls.Add("window $Verb $($ArgumentList -join ' ')")
    if ($Fake.Refuse) { throw 'The operation was canceled by the user.' }
    if ($ArgumentList -contains '--install' -and !$Fake.Code) { $Fake.Status = 0 }
    if ($ArgumentList -contains '--update' -and !$Fake.Code) { $Fake.Version = '2.6.3.0' }
    $Fake.Long = 2
    [pscustomobject]@{ ExitCode=$Fake.Code; Handle=1 } | Add-Member -PassThru ScriptMethod WaitForExit { !$Fake.Long-- }
}
function Get-WslRegistration([string]$Name) { if ($Fake.Registered[$Name]) { [pscustomobject]@{ Folder=$Fake.Registered[$Name]; Version=$Fake.Kind; Login=[int]$Fake.Logins[$Name]; Disk='ext4.vhdx'; Unfinished=$Name -in $Fake['Unfinished']; Missing=$Name -in $Fake['Missing'] } } }
'@)
        $data = Import-PowerShellDataFile (Join-Path $only 'system.psd1')
        $distro = $data.Distribution
        $image = [Text.Encoding]::UTF8.GetBytes("image of $name")
        $digest = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($image))
        $global:Fake = @{ Calls=[Collections.Generic.List[string]]::new(); Registered=@{}; Logins=@{}; Kind=2; Machines=$true; Service=$true; Computer='x64-based PC'; Version='2.6.3.0'; Status=0; Ancient=$false; Long=0; Fail=''; Code=1; Reason=''; Late=0; Slow=$false; Moment=0; Admin=$false; Refuse=$false; Login='tester'; Running=@(); Image=$image; Waited=0; Patient=$false; Downloads=0; Digest=$digest; List=$data }
        function global:Get-Service([string[]]$Name) {
            if ('vmcompute' -in $Name -and $Fake.Service) { [pscustomobject]@{ Name='vmcompute'; Status='Stopped' } }
            if ('LxssManager' -in $Name -and $Fake.Ancient) { [pscustomobject]@{ Name='LxssManager'; Status='Running' } }
        }
        # The list of Windows with the version of WSL that is installed
        function global:Get-ItemProperty([string]$Path, [string]$Name) { if ($Path -like '*\Lxss\MSI' -and $Fake.Status -ne 1) { [pscustomobject]@{ Version=$Fake.Version } } }
        function global:Get-CimInstance { [pscustomobject]@{ HypervisorPresent=$Fake.Machines; SystemType=$Fake.Computer } }
        function global:wsl.exe {
            $line = $args -join ' '
            $Fake.Calls.Add($line)
            $global:LASTEXITCODE = 0
            if ($line -eq '--install --no-distribution' -and !$Fake.Fail) { $Fake.Status = 0 }
            if ($line -eq '--status') {
                $global:LASTEXITCODE = $Fake.Status
                if ($Fake.Status -eq -1) { 'There is no distribution with the supplied name. Error code: Wsl/WSL_E_DISTRO_NOT_FOUND'; if (!--$Fake.Moment) { $Fake.Status = 0 } }
                return
            }
            if ($line -eq '--list --running --quiet' -and !($Fake.Fail -and $line -match $Fake.Fail)) { if ($Fake.Running) { $Fake.Running } else { 'Es werden keine Distributionen ausgeführt.'; $global:LASTEXITCODE = -1 }; return }
            if ($line -eq '--version') { "WSL version: $($Fake.Version)"; return }
            if ($Fake.Fail -and $line -match $Fake.Fail) {
                if ($Fake.Reason) { if ($Fake.Reason -ne 'nothing') { $Fake.Reason } } else { "The reason of WSL for: $line" } # In the normal output, as WSL does it
                if ($Fake.Slow) { [Threading.Thread]::Sleep(10100) }
                $global:LASTEXITCODE = $Fake.Code
                if ($Fake.Late -and !--$Fake.Late) { $Fake.Fail = '' }
                return
            }
            if ($line -match '^--manage (\S+) --set-default-user') { $Fake.Logins[$Matches[1]] = 1000 }
            if ($line -match '^--manage (\S+) --move (.+)$') { $Fake.Registered[$Matches[1]] = $Matches[2] }
            if ($line -match '^--install --from-file .* --name (\S+) --location (.+) --version 2 --no-launch$') { $Fake.Registered[$Matches[1]] = $Matches[2] }
            if ($line -match '^--unregister (\S+)$') { $null = $Fake.Registered.Remove($Matches[1]); $Fake.Unfinished = @() }
            if ($line -match ' id -un$') { $Fake.Login }
        }
        function global:curl.exe {
            $Fake.Downloads++
            [IO.File]::WriteAllBytes($args[[Array]::IndexOf($args,'--output') + 1], $Fake.Image)
            $global:LASTEXITCODE = 0
        }
        function global:Invoke-RestMethod([string]$Uri) {
            $Fake.Asked++
            if ($Fake['Silent'] -and $Fake.Silent--) { throw 'The request was canceled.' }
            if ($Fake.List['Checksums']) {
                "$('0' * 64)  CentOS-Stream-Image-WSL-Base.x86_64-10-202601010101.wsl`n$($Fake.Digest)  CentOS-Stream-Image-WSL-Base.x86_64-10-202608080808.wsl`n"
            } else {
                @{ ModernDistributions=@{ $Fake.List.ListFamily=@(@{ Name='Other'; Amd64Url=@{ Url='https://example.org/other.wsl'; Sha256='00' } }, @{ Name=$Fake.List.ListName; Amd64Url=@{ Url='https://example.org/right.wsl'; Sha256="0x$($Fake.Digest)" } }) } } | ConvertTo-Json -Depth 9
            }
        }
        $place = @{ InstallDirectory=(Join-Path $work "$name linux"); ImageDirectory=(Join-Path $work "$name images"); LinuxUser='tester' }

        # The images and packages are for Intel and AMD. Other processors are refused before anything is asked, changed or downloaded.
        $Fake.Computer = 'ARM64-based PC'
        foreach ($step in 'Check','Prepare','Install','Configure') { Assert-Refused { & $script -Action $step @place } 'ARM processor are not supported' }
        Assert (!$Fake.Calls.Count -and !$Fake.Downloads) "$name started on an ARM processor"
        $Fake.Computer = 'x64-based PC'

        # Install brings WSL itself. Windows asks for permission, and a new WSL needs a restart before anything else.
        $Fake.Status = 1
        $Fake.Refuse = $true
        Assert-Refused { & $script -Action Install @place } 'Windows did not get your permission'
        $Fake.Refuse = $false
        Assert-Refused { & $script -Action Install @place } 'Installing WSL failed with code 1'
        Assert-Refused { & $script -Action Configure @place } 'WSL is not installed or not ready. Run this and choose Yes when Windows asks'
        # The wsl.exe of Windows asks for a key as long as WSL is missing, and nobody would see the question. So it is only started in its own window.
        Assert (!($Fake.Calls -notmatch '^window ')) "$name starts wsl.exe although WSL is missing: $($Fake.Calls -join '; ')"
        $Fake.Ancient = $true
        Assert-Refused { & $script -Action Configure @place } 'too old'
        $Fake.Ancient = $false
        $Fake.Code = 0
        $said = & $script -Action Install @place *>&1 | Out-String
        Assert (($said -split 'Still working in its own window, 0:0\d minutes so far').Count -eq 3) "$name does not show that it is still installing: $said"
        Assert ($LASTEXITCODE -eq 3010 -and $said -match 'Restart Windows now, then start this again' -and $Fake.Calls -ccontains 'window RunAs --install --no-distribution') "$name installation of WSL: $said"
        $Fake.Machines = $false
        Assert-Refused { & $script -Action Install @place } 'Restart Windows and try again'
        $Fake.Machines = $true
        # WSL answers before the restart too, and other virtual machines may work already. Only the service is still missing.
        $Fake.Service = $false
        Assert-Refused { & $script -Action Install @place } 'Restart Windows and try again'
        $Fake.Service = $true
        Assert (!($Fake.Calls -match '--from-file') -and !$Fake.Downloads) "$name went on without WSL"
        # While another distribution is deleted, the status of WSL fails for a moment. That never means that WSL is missing.
        $Fake.Status, $Fake.Moment = -1, 3
        $said = & $script -Action Check @place *>&1 | Out-String
        Assert ($said -match 'WSL 2\.6\.3 is ready' -and $said -notmatch 'not installed') "$name takes a short failure of WSL for a missing one: $said"
        $Fake.Status, $Fake.Moment = -1, 1000
        $heard = [Collections.Generic.List[string]]::new()
        try { & $script -Action Check @place *>&1 | ForEach-Object { $heard.Add("$_") } } catch { $heard.Add("$_") }
        Assert ("$heard" -match 'WSL says: There is no distribution.* not installed or not ready\. Run this') "$name hides why WSL is not ready: $heard"
        $Fake.Status = 0
        $Fake.Calls.Clear()
        $Fake.Version = '2.3.26.0'
        Assert-Refused { & $script -Action Configure @place } 'too old'
        $Fake.Code = 1
        $Fake.Version = '2.6.3.0'
        Assert-Refused { & $script -Action Install @place -SourceImage $script } '-SourceSha256'
        Assert-Refused { & $script -Action Install @place -Distribution 'bad name' } 'name in WSL'
        Assert-Refused { & $script -Action Install -InstallDirectory $place.InstallDirectory -ImageDirectory $place.ImageDirectory -LinuxUser root } 'root is not allowed'
        Assert-Refused { & $script -Action Configure @place } 'is not installed yet'
        Assert (!($Fake.Calls -match '--install')) "$name installed something"

        # A wrong download is deleted and never installed.
        $Fake.Image = [Text.Encoding]::UTF8.GetBytes('changed')
        $Fake['Silent'], $Fake['Asked'] = 9, 0
        Assert-Refused { & $script -Action Install @place } 'does not answer as it should. The request was canceled. Check your connection and start this again'
        Assert ($Fake.Asked -eq 3) "$name asked $($Fake.Asked) times for the list"
        # Two requests that fail for a moment stop nobody.
        $Fake.Silent = 2
        Assert-Refused { & $script -Action Install @place } 'does not match its published SHA-256'
        Assert (!(Get-ChildItem $place.ImageDirectory)) "$name kept a wrong download"
        $Fake.Image = $image

        # An installation that fails inside Linux says how to continue. The same command continues and does not install again.
        $Fake.Fail = 'bootstrap-wsl'
        $said = [Collections.Generic.List[string]]::new()
        try { & $script -Action Install @place -KeepDefault *>&1 | ForEach-Object { $said.Add("$_") }; throw 'Not refused' } catch { Assert ($_.Exception.Message -match 'Linux setup in .* did not finish') "$name $_" }
        Assert (($said | Out-String) -match '-Action Install -KeepDefault') "$name does not say how to continue"
        # You stopped it: that is no error, and the way to continue is the same.
        $Fake.Code = 15
        $said.Clear()
        try { & $script -Action Install @place -KeepDefault *>&1 | ForEach-Object { $said.Add("$_") }; throw 'Not refused' } catch { Assert ($_.Exception.Message -match '^Stopped\. What is done') "$name $_" }
        Assert (($said | Out-String) -match 'Run the same again to continue' -and ($said | Out-String) -notmatch 'error above') "$name calls a stop an error: $said"
        $Fake.Code = 1
        $Fake.Fail = ''
        $Fake.Calls.Clear()
        $said = & $script -Action Install -KeepDefault *>&1 | Out-String
        Assert ($said -match 'is there already' -and $said -match 'All checks passed') "$name did not continue: $said"
        Assert (!($Fake.Calls -match '--install|--set-default ')) "$name installed again or changed the default"
        $expected = "-d $distro -u root --cd $only --exec bash ./bootstrap-wsl.sh --user=tester --access=core"
        Assert ($Fake.Calls -ccontains $expected) "$name setup call: $($Fake.Calls -join '; ')"
        Assert ($Fake.Calls -ccontains "--manage $distro --set-default-user tester" -and $Fake.Calls -ccontains "--terminate $distro") "$name did not set the login"
        Assert ($Fake.Downloads -eq 2) "$name downloaded $($Fake.Downloads) times"

        # A second system keeps the image and the saved choices.
        $saved = [IO.File]::ReadAllText((Join-Path $only 'setup.json')) | ConvertFrom-Json
        Assert ($saved.System -eq $name -and $saved.LinuxUser -eq 'tester' -and $saved.InstallDirectory -eq $place.InstallDirectory) "$name settings"
        $Fake.Calls.Clear()
        & $script -Action Install -Distribution Second -InstallDirectory (Join-Path $work "$name second") -Access Full *>&1 | Out-Null
        Assert ($Fake.Downloads -eq 2) "$name downloaded a checked image again"
        Assert ($Fake.Calls -ccontains '--set-default Second' -and ($Fake.Calls -match '--access=full')) "$name second"

        # An image that was checked before serves when the list does not answer now. So nobody stands there without Linux.
        $kept = (Get-ChildItem $place.ImageDirectory -Exclude '*.sha256').FullName
        $Fake.Calls.Clear()
        Assert ((& $script -Action Download 6>$null) -ceq $kept -and !$Fake.Calls.Count -and $Fake.Downloads -eq 2) "$name Download did more than load: $($Fake.Calls -join '; ')"
        $Fake.Silent = 9
        $third = @{ Distribution='Third'; InstallDirectory=(Join-Path $work "$name third") }
        $said = & $script -Action Install @third *>&1 | Out-String
        Assert ($said -match 'does not answer as it should[\s\S]*Using the image that is here' -and ($Fake.Calls -like "--install --from-file $kept --name Third*")) "$name without the list: $said"
        $Fake.Silent = 9
        [IO.File]::AppendAllText($kept, 'x')
        Assert-Refused { & $script -Action Download } 'does not answer as it should'
        [IO.File]::WriteAllBytes($kept, $image)
        $Fake.Silent = 0
        & $script -Action Install -Distribution Second -InstallDirectory (Join-Path $work "$name second") -Access Full *>&1 | Out-Null

        # Windows stopped while WSL installed it. The same command deletes what is left and installs it, and every other action names that command.
        $Fake.Unfinished = @('Second')
        $Fake.Calls.Clear()
        foreach ($step in 'Configure','Verify','Update') { Assert-Refused { & $script -Action $step } 'Windows stopped while WSL installed or deleted Second*-Action Install' }
        $said = & $script -Action Check *>&1 | Out-String
        Assert ($said -match 'Windows stopped while WSL installed or deleted Second' -and !($Fake.Calls -match '--unregister|--install')) "$name with an unfinished one: $said"
        # While WSL still works on it, WSL refuses, and nothing is installed beside it.
        $Fake.Fail, $Fake.Reason = '^--unregister', 'Error code: Wsl/Service/E_ILLEGAL_STATE_CHANGE'
        Assert-Refused { & $script -Action Install } 'Deleting what is left of Second did not work*E_ILLEGAL_STATE_CHANGE'
        Assert (!($Fake.Calls -match '--install')) "$name installs beside one that WSL still works on"
        $Fake.Fail, $Fake.Reason = '', ''
        $Fake.Calls.Clear()
        $said = & $script -Action Install *>&1 | Out-String
        Assert ($Fake.Calls.IndexOf('--unregister Second') -ge 0 -and $Fake.Calls.IndexOf('--unregister Second') -lt $Fake.Calls.FindIndex({ $args[0] -like '--install --from-file*--name Second*' }) -and $said -match 'All checks passed') "$name does not install again after a stop: $said"
        # A disk that is not there can lie on a drive that is not connected. Nothing is deleted for it, and the sentence names both ways.
        $Fake.Missing = @('Second')
        $Fake.Calls.Clear()
        foreach ($step in 'Install','Verify') { Assert-Refused { & $script -Action $step } 'is not there. If it lies on another drive, connect that drive. If it was deleted, run: wsl --unregister Second' }
        Assert (!($Fake.Calls -match '--unregister|--install')) "$name deletes a Linux whose drive is not connected"
        $Fake.Missing = @()

        # A repair leaves the default alone, whichever way it is started.
        $Fake.Calls.Clear()
        & $script -Action Install *>&1 | Out-Null
        & $script -Action Configure *>&1 | Out-Null
        Assert (($Fake.Calls -match '^--manage Second --set-default-user').Count -eq 2 -and !($Fake.Calls -match '--set-default ')) "$name repair: $($Fake.Calls -join '; ')"

        # Verify and Update pass their option on and leave the default alone.
        $Fake.Calls.Clear()
        & $script -Action Verify *>&1 | Out-Null
        & $script -Action Update *>&1 | Out-Null
        Assert (($Fake.Calls -match ' --verify$').Count -eq 1 -and ($Fake.Calls -match ' --update$').Count -eq 1 -and !($Fake.Calls -match '--set-default|--terminate')) "$name verify or update"
        $Fake.Login = 'root'
        Assert-Refused { & $script -Action Verify } 'starts as root'
        # WSL gives its reason where the answer would be. It has to reach the person who reads the error.
        $Fake.Fail = ' id -un$'
        $said = [Collections.Generic.List[string]]::new()
        try { & $script -Action Verify *>&1 | ForEach-Object { $said.Add("$_") }; throw 'Not refused' } catch { Assert ($_.Exception.Message -match 'Reading the default login did not work\. WSL says: The reason of WSL for: .* id -un$') "$name hides why WSL did not answer: $_" }

        # On a very busy computer WSL answers too late, says nothing, or misses the distribution for a moment. A step that may
        # run twice is repeated, and the setup still ends well. It says so once.
        $Fake.Code = -1
        $Fake.Patient = $true
        foreach ($step in '--set-default-user','--terminate',' id -un$','--exec true$') {
            foreach ($reason in 'nothing','Error code: Wsl/Service/WSAETIMEDOUT','Error code: Wsl/Service/ReadDistroConfig/WSL_E_DISTRO_NOT_FOUND') {
                $Fake.Fail, $Fake.Reason, $Fake.Late, $Fake.Waited, $Fake.Login = $step, $reason, 2, 0, 'tester'
                $said = & $script -Action Install *>&1 | Out-String
                Assert ($said -match 'All checks passed' -and $Fake.Waited -eq 2 -and ($said -split 'does not answer yet').Count -eq 2) "$name with $reason at ${step}: $said"
            }
        }
        # The step inside Linux starts again when WSL misses the distribution at once, even right after it has answered.
        $Fake.Fail, $Fake.Reason, $Fake.Late, $Fake.Waited = 'bootstrap-wsl', 'Error code: Wsl/Service/ReadDistroConfig/WSL_E_DISTRO_NOT_FOUND', 2, 0
        $Fake.Calls.Clear()
        $said = & $script -Action Install *>&1 | Out-String
        Assert ($said -match 'All checks passed' -and $Fake.Waited -eq 2 -and @($Fake.Calls -match 'bootstrap-wsl').Count -ge 3) "$name gave up when WSL missed it for a moment: $said"
        # A step that breaks off later was closed by somebody. It does not start again. Neither does one of a distribution that is gone.
        $Fake.Fail, $Fake.Late, $Fake.Slow = 'bootstrap-wsl', 0, $true
        $Fake.Calls.Clear()
        try { & $script -Action Install *>&1 | Out-Null; throw 'Not refused' } catch { Assert ($_.Exception.Message -match 'because WSL broke it off') "$name $_" }
        Assert (@($Fake.Calls -match 'bootstrap-wsl').Count -eq 1) "$name started a Linux again that somebody closed"
        $Fake.Slow = $false
        # It does not wait for ever, and then it gives the reason. No sentence points to an error that is not there.
        $Fake.Patient = $false
        $Fake.Late = 0
        foreach ($case in @('nothing','did not answer in time'), @('Error code: Wsl/Service/WSAETIMEDOUT','did not answer in time.*WSAETIMEDOUT'), @('Error code: Wsl/Service/WSL_E_OTHER','WSL says: Error code: Wsl/Service/WSL_E_OTHER')) {
            $Fake.Fail, $Fake.Reason = '--set-default-user', $case[0]
            $said = [Collections.Generic.List[string]]::new()
            try { & $script -Action Install *>&1 | ForEach-Object { $said.Add("$_") }; throw 'Not refused' } catch { Assert ($_.Exception.Message -match "Setting the default login did not work\. .*$($case[1])") "$name $_" }
            Assert (($said | Out-String) -match 'run the same again to continue' -and ($said | Out-String) -notmatch 'error above') "$name points to an error that is not there: $said"
        }
        # One that is really gone is not waited for.
        $Fake.Reason, $Fake.Waited = 'Error code: Wsl/Service/WSL_E_DISTRO_NOT_FOUND', 0
        $known, $Fake.Fail = $Fake.Registered, ' id -un$'
        $Fake.Registered = @{}
        . (Join-Path $only 'wsl-setup-lib.ps1')
        Assert ((Read-Wsl @('-d',$distro,'--cd','/','--exec','id','-un') $distro).Reason -match 'NOT_FOUND' -and !$Fake.Waited) "$name waits for a distribution that is gone"
        $Fake.Registered, $Fake.Reason, $Fake.Code = $known, '', 1
        $Fake.Fail = ''
        $Fake.Login = 'tester'
        $Fake.Kind = 1
        Assert-Refused { & $script -Action Verify } 'WSL 1'
        $Fake.Kind = 2
        $Fake.Registered.Second = Join-Path $work 'elsewhere'
        Assert-Refused { & $script -Action Verify } 'already has a distribution named Second'

        # Move closes WSL, moves the distribution and remembers the new place. It stops no other Linux.
        $Fake.Registered.Second = Join-Path $work "$name second"
        $new = Join-Path $work "$name moved"
        Assert-Refused { & $script -Action Move } 'Add -InstallDirectory'
        $null = New-Item -Force (Join-Path $work 'used/file')
        Assert-Refused { & $script -Action Move -InstallDirectory (Join-Path $work 'used') } 'already contains files'
        $Fake.Registered.Mine = Join-Path $work 'mine'
        $Fake.Running = 'Second', 'Mine'
        $Fake.Calls.Clear()
        Assert-Refused { & $script -Action Move -InstallDirectory $new } 'Running now: Mine. Save your work there'
        Assert (!($Fake.Calls -match 'shutdown|terminate|--move')) "$name stopped another Linux: $($Fake.Calls -join '; ')"
        $Fake.Running = @('Second')
        $Fake.Calls.Clear()
        & $script -Action Move -InstallDirectory $new *>&1 | Out-Null
        Assert ($Fake.Calls.IndexOf('--shutdown') -ge 0 -and $Fake.Calls.IndexOf('--shutdown') -lt $Fake.Calls.IndexOf("--manage Second --move $new") -and $Fake.Calls -ccontains "--manage Second --move $new") "$name move: $($Fake.Calls -join '; ')"
        # If WSL does not say what is running, nothing is closed.
        $Fake.Fail, $Fake.Reason, $Fake.Code, $Fake.Patient = '^--list', 'Error code: Wsl/Service/WSAETIMEDOUT', -1, $false
        $Fake.Calls.Clear()
        Assert-Refused { & $script -Action Move -InstallDirectory "$new again" } 'Asking which Linux is running did not work'
        Assert (!($Fake.Calls -match 'shutdown|terminate|--move')) "$name closed WSL without knowing what runs: $($Fake.Calls -join '; ')"
        $Fake.Fail, $Fake.Reason, $Fake.Code = '', '', 1
        # Nothing runs. Windows says so in its own language.
        $Fake.Running = @()
        & $script -Action Move -InstallDirectory "$new again" *>&1 | Out-Null
        Assert ($Fake.Registered.Second -eq "$new again") "$name move without a running Linux"
        & $script -Action Verify *>&1 | Out-Null

        # Prepare in an administrator window asks nothing. It updates a WSL that is there and installs a missing one.
        $Fake.Admin = $true
        $Fake.Code = 0
        $Fake.Calls.Clear()
        & $script -Action Prepare *>&1 | Out-Null
        Assert ($Fake.Calls -ccontains 'window  --update') "$name update of WSL"
        $Fake.Status = 1
        $said = & $script -Action Prepare *>&1 | Out-String
        Assert ($LASTEXITCODE -eq 3010 -and $Fake.Calls -ccontains 'window  --install --no-distribution' -and $said -match 'Restart Windows now' -and $said -notmatch 'is ready') "$name Prepare: $said"
        Write-Host "[setup][OK] scripts/linux/$name alone: WSL itself, install, continue, update, verify and move"
    }

    # Start copies the listed files, keeps replaced ones, saves the choices and installs.
    $project = Join-Path $work 'project'
    $names = [IO.File]::ReadAllLines((Join-Path $root 'workspace-assets.manifest')) | Where-Object { $_ -and !$_.StartsWith('#') }
    foreach ($name in $names) {
        $null = New-Item -ItemType Directory -Force (Split-Path (Join-Path $project $name))
        Copy-Item (Join-Path $root $name) (Join-Path $project $name)
    }
    $menu = Join-Path $project 'setup.ps1'
    [IO.File]::WriteAllText($menu, [IO.File]::ReadAllText($menu).Replace('if (!$IsWindows -and','if ($false -and').Replace('if ($IsWindows)','if ($true)').Replace('if ([Console]::IsInputRedirected)','if ($false)'))
    $Fake.Status = 0
    $Fake.Machines = $true
    $Fake.Registered.Clear()
    $place = Join-Path $work 'my workspace'
    $tools = Join-Path $place 'tools'
    $said = & $menu -System debian -Workspace $place -LinuxUser tester -DryRun *>&1 | Out-String
    Assert (![IO.Directory]::Exists($place) -and $said -match 'WSL 2.6.3 is ready') "A dry run wrote files or shows no WSL: $said"
    Assert ($said -match 'Looking at this computer[\s\S]*Processor[\s\S]*Intel or AMD[\s\S]*WSL\s+2\.6\.3\s+Virtual machines\s+work\s+These tools\s+\d+ files to copy') "Start does not show its checks: $said"
    foreach ($name in $names) { Assert ($said -match "(?m)^  $([regex]::Escape($name))\s*$") "The preview does not name $name" }
    & $menu -System debian -Workspace $place -LinuxUser tester -SaveOnly *>&1 | Out-Null
    foreach ($name in $names) { Assert ((Get-FileHash (Join-Path $tools $name)).Hash -eq (Get-FileHash (Join-Path $project $name)).Hash) "Not copied: $name" }
    $saved = Get-Content -Raw (Join-Path $tools 'scripts/linux/debian/setup.json') | ConvertFrom-Json
    Assert ($saved.Distribution -eq 'Debian' -and $saved.InstallDirectory -eq (Join-Path $place 'linux')) 'Saved choices'
    # Your own files stay. Changed and retired files are kept.
    [IO.File]::WriteAllText((Join-Path $tools 'mine.txt'), 'mine')
    [IO.File]::WriteAllText((Join-Path $tools 'README.md'), 'changed')
    $null = [IO.Directory]::CreateDirectory((Join-Path $tools 'scripts/common/old'))
    [IO.File]::WriteAllText((Join-Path $tools 'scripts/common/old/retired.ps1'), 'retired')
    [IO.File]::AppendAllText((Join-Path $tools 'workspace-assets.manifest'), "scripts/common/old/retired.ps1`n")
    $said = & $menu -System debian -Workspace $place -DryRun *>&1 | Out-String
    Assert ($said -match 'Files to copy: 2\s+README\.md\s+workspace-assets\.manifest\s+Files of an older version to put away: 1\s+scripts/common/old/retired\.ps1\s') "The preview of a newer version: $said"
    & $menu -System debian -Workspace $place -Access Full -SaveOnly *>&1 | Out-Null
    $kept = @(Get-ChildItem $tools -Directory -Filter 'replaced-*')
    Assert ($kept.Count -eq 1 -and [IO.File]::ReadAllText((Join-Path $kept[0] 'README.md')) -eq 'changed' -and [IO.File]::Exists((Join-Path $kept[0] 'scripts/common/old/retired.ps1'))) 'Replaced files were not kept'
    Assert ([IO.File]::Exists((Join-Path $tools 'mine.txt')) -and ![IO.Directory]::Exists((Join-Path $tools 'scripts/common'))) 'Files in the tools folder'
    $saved = Get-Content -Raw (Join-Path $tools 'scripts/linux/debian/setup.json') | ConvertFrom-Json
    Assert ($saved.Access -eq 'Full' -and $saved.LinuxUser -eq 'tester') 'Saved choices were lost'
    # The installed copy knows its own place and its system. The extracted folder remembers the last choices.
    $said = & (Join-Path $tools 'setup.ps1') -DryRun *>&1 | Out-String
    Assert ($said -match [regex]::Escape($place) -and $said -match 'Debian 13' -and $said -match 'Files to copy: 0') "Installed copy: $said"
    $said = & $menu -DryRun *>&1 | Out-String
    Assert ($said -match [regex]::Escape($place) -and $said -match 'Debian 13' -and $said -match 'Full: Core with') "Remembered choices: $said"
    # What you add changes only that. A system or a folder that you name is another installation.
    $said = & $menu -Access Core -DryRun *>&1 | Out-String
    Assert ($said -match [regex]::Escape($place) -and $said -match 'Debian 13' -and $said -notmatch 'Full: Core with') "Remembered choices with one option: $said"
    $said = & $menu -System ubuntu -DryRun *>&1 | Out-String
    Assert ($said -match 'Ubuntu 26.04' -and $said -notmatch [regex]::Escape($place)) "Another system: $said"
    # A system that was moved stays where it is now.
    $saved.InstallDirectory = Join-Path $work 'moved'
    [IO.File]::WriteAllText((Join-Path $tools 'scripts/linux/debian/setup.json'), ($saved | ConvertTo-Json))
    $said = & $menu -DryRun *>&1 | Out-String
    Assert ($said -match [regex]::Escape((Join-Path $work 'moved'))) "Moved system: $said"
    Assert-Refused { & $menu -Workspace $project -SaveOnly } 'Choose a folder outside'
    # Too little space is said before anything is installed.
    $small = Join-Path $project 'small.ps1'
    foreach ($free in 7, 20) {
        [IO.File]::WriteAllText($small, [IO.File]::ReadAllText($menu).Replace('    try { [math]::Floor(', "    return $free; try { [math]::Floor("))
        $said = & $small -System ubuntu -Workspace (Join-Path $work 'space') -DryRun *>&1 | Out-String
        Assert (($said -match 'Only 7 GB are free') -eq ($free -eq 7)) "Free space ${free}: $said"
    }
    Remove-Item $small
    Assert-Refused { & $menu -Workspace (Join-Path $work 'x') -ToolsDirectory (Join-Path $work 'x/linux/tools') -SaveOnly } 'is inside'
    Assert-Refused { & $menu -Install -DryRun } 'Use only one of'

    # A settings file from the guide. The options on the command line win.
    $file = Join-Path $work 'settings.json'
    [IO.File]::WriteAllText($file, (@{ System='ubuntu'; Workspace=(Join-Path $work 'from file'); LinuxUser='fromfile' } | ConvertTo-Json))
    $said = & $menu -ConfigFile $file -LinuxUser typed -DryRun *>&1 | Out-String
    Assert ($said -match 'Ubuntu 26.04 LTS' -and $said -match 'Linux login  typed' -and $said -match 'from file') "Settings file: $said"
    [IO.File]::WriteAllText($file, '{"Password":"x"}')
    Assert-Refused { & $menu -ConfigFile $file -DryRun } 'not known here'

    # One screen: choose Ubuntu, a login that is refused, one that is accepted, another folder, then Enter installs.
    foreach ($name in 'centos','ubuntu','debian') {
        [IO.File]::Copy((Join-Path $work "only $name/wsl-setup-lib.ps1"), (Join-Path $project "scripts/linux/$name/wsl-setup-lib.ps1"), $true)
        [IO.File]::Copy((Join-Path $work "only $name/wsl-setup.ps1"), (Join-Path $project "scripts/linux/$name/wsl-setup.ps1"), $true)
    }
    $Fake.List = Import-PowerShellDataFile (Join-Path $root 'scripts/linux/ubuntu/system.psd1')
    $Fake.Image = [Text.Encoding]::UTF8.GetBytes('image of ubuntu')
    $Fake.Digest = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Fake.Image))
    $Fake.Calls.Clear()
    $global:Answers = [Collections.Generic.Queue[string]]::new([string[]]('9','1','2','3','Root','3','tester','5',(Join-Path $work 'menu'),''))
    function global:Read-Host { $Answers.Dequeue() }
    $said = & $menu *>&1 | Out-String
    $saved = Get-Content -Raw (Join-Path $work 'menu/tools/scripts/linux/ubuntu/setup.json') | ConvertFrom-Json
    Assert ($saved.LinuxUser -eq 'tester' -and $saved.Distribution -eq 'Ubuntu-26.04' -and !$Answers.Count) "Screen: $said"
    Assert ($Fake.Registered['Ubuntu-26.04'] -eq (Join-Path $work 'menu/linux') -and $said -match 'All checks passed' -and $said -match 'Guide.html') "Installation from the screen: $said"
    # Started again it offers a repair and does not install a second time.
    $Fake.Calls.Clear()
    $Answers.Enqueue('')
    $said = & $menu *>&1 | Out-String
    Assert ($said -match 'is installed there already' -and !($Fake.Calls -match '--install')) "Second start: $said"
    # Opened again before the restart, it says so and downloads nothing.
    $Fake.Service = $false
    $Fake.Downloads = 0
    $Answers.Enqueue('Q')
    $said = & $menu -System centos -Workspace (Join-Path $work 'early') *>&1 | Out-String
    Assert ($said -match 'Restart Windows first, then open Start again' -and $said -notmatch 'is ready') "Start before the restart: $said"
    $said = & $menu -System centos -Workspace (Join-Path $work 'early') -LinuxUser tester -Install *>&1 | Out-String
    Assert ($LASTEXITCODE -eq 3010 -and $said -match 'Restart Windows and try again with the same command' -and [IO.File]::Exists((Join-Path $work 'early/tools/Guide.html'))) "Installation before the restart: $said"
    Assert (!$Fake.Downloads) 'Start downloads before the restart'
    $Fake.Service = $true
    # Without WSL it says so first, installs it and ends with the code for a restart.
    $Fake.Status = 1
    $Fake.Admin = $true
    $Fake.Calls.Clear()
    $said = & $menu -System centos -Workspace (Join-Path $work 'fresh') -LinuxUser tester -Install *>&1 | Out-String
    Assert (!($Fake.Calls -notmatch '^window ')) "Start starts wsl.exe although WSL is missing: $($Fake.Calls -join '; ')"
    Assert ($LASTEXITCODE -eq 3010 -and $said -match 'is missing and is installed first' -and $said -match 'Restart Windows now' -and $said -notmatch 'Optional next steps') "Start without WSL: $said"
    $Answers.Enqueue('Q')
    $said = & $menu -System centos -Workspace (Join-Path $work 'never') *>&1 | Out-String
    Assert ($said -match 'Nothing was changed' -and ![IO.Directory]::Exists((Join-Path $work 'never'))) 'Cancel'
    Write-Host '[setup][OK] Start: copy, keep, remember, settings file, one screen, install, repair, restart and cancel'
} finally {
    'Get-CimInstance','Get-Service','Get-ItemProperty','wsl.exe','curl.exe','Invoke-RestMethod','Read-Host' | ForEach-Object { Remove-Item "Function:$_" -ErrorAction Ignore }
    Remove-Item -Recurse -Force $work
}
