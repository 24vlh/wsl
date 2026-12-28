#requires -Version 7.0
[CmdletBinding()]
param(
    [ValidateSet('Install','Verify','Update','Configure','Move','Check','Prepare','Download')][string]$Action,
    [string]$Distribution,
    [string]$LinuxUser,
    [ValidateSet('Core','Full')][string]$Access,
    [string]$InstallDirectory,
    [string]$ImageDirectory,
    [string]$SourceImage,
    [string]$SourceSha256,
    [switch]$KeepDefault,
    [switch]$Help
)
. (Join-Path $PSScriptRoot 'wsl-setup-lib.ps1')
# Started by you, a problem is one clear sentence. Another script gets the error itself.
$direct = $MyInvocation.CommandOrigin -eq 'Runspace'
$result = 1
trap { if ($direct) { Write-Host "`n$($_.Exception.Message)" -ForegroundColor Red; exit $result }; break }

if ($Help -or !$Action) {
    Write-Host @"
Installs $($System.Name) in WSL and keeps it in order. Needs only the files in this folder.
  pwsh -NoProfile -ExecutionPolicy Bypass -File "$PSCommandPath" -Action Install

-Action
  Install     Do everything: install WSL if it is missing, download the official image, install it, set it up and
              check it. After a restart or an interruption, run it again. It continues where it stopped.
  Verify      Check everything. Changes nothing.
  Update      Update all packages and tools, and repair what is missing.
  Configure   Repair, or set up a $($System.Name) that you installed yourself.
  Move        Move the installed Linux to the new folder in -InstallDirectory, for example on another drive.
  Check       Show whether WSL is ready and $($System.Name) can be installed. Changes nothing.
  Prepare     Only install or update WSL itself.
  Download    Only load the installation file and check it. Install can use it later, also without internet.

Exit codes: 3010 means restart Windows, then start this again. The setup inside Linux ends with 10 without internet,
11 if a server does not answer, 12 without free space, 13 if another setup or update is running, 14 if a check failed
and 15 if you stopped it.

The settings come from setup.json in this folder, or from these options:
  -Distribution       Name in WSL. Default $($System.Distribution)
  -LinuxUser          Linux login. Default: your Windows name in lowercase
  -Access             Core, or Full with Podman, GitHub CLI, Codex and Claude. Default Core
  -InstallDirectory   Where WSL keeps this distribution
  -ImageDirectory     Where the downloaded image is kept
  -SourceImage        A .wsl file you already have, with -SourceSha256 to check it
  -KeepDefault        Do not make this the default distribution
"@
    return
}

$file = Join-Path $PSScriptRoot 'setup.json'
$saved = if ([IO.File]::Exists($file)) { Read-SetupSettings $file } else { @{} }
$settings = Join-SetupSettings $PSBoundParameters $saved
if (!$saved['ToolsDirectory']) { $settings.ToolsDirectory = $PSScriptRoot }
Assert-SetupSettings $settings
$distro = $settings.Distribution
$user = $settings.LinuxUser

function Say([string]$Text) { Write-Host "[setup] $Text" }

function Assert-WslReady {
    $version = Get-WslVersion
    if (!$version) { throw "WSL is not installed or not ready. Run this and choose Yes when Windows asks for permission: $(Get-SetupCommand $PSScriptRoot Prepare)" }
    if ($version -lt $MinimumWsl) { throw "This WSL is too old. Version $MinimumWsl or newer is needed. Run: $(Get-SetupCommand $PSScriptRoot Prepare)" }
    if (!(Test-VirtualMachine)) {
        throw 'Windows cannot start virtual machines yet. Restart Windows and try again. If it still fails, switch on virtualization in the firmware (BIOS or UEFI), then run Prepare and restart Windows.'
    }
    Say "WSL $version is ready."
}

# Installs or updates WSL itself. Windows asks for permission, unless this is an administrator window already.
function Install-Wsl {
    $before = Get-WslVersion
    $words = if ($before) { @('--update') } else { @('--install','--no-distribution') }
    Say $(if ($before) { 'Updating WSL' } else { 'WSL is missing. Installing it from Microsoft. This takes 2 to 10 minutes' })
    # Always in a window of its own: on a clean Windows, wsl.exe installs itself only if it has a console.
    $start = @{ FilePath='wsl.exe'; ArgumentList=$words; PassThru=$true }
    if (!(Test-Administrator)) { Say 'Windows asks for your permission now. Choose Yes'; $start.Verb = 'RunAs' }
    try { $run = Start-Process @start } catch { throw 'WSL was not installed, because Windows did not get your permission. Start this again and choose Yes.' }
    $null = $run.Handle
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while (!$run.WaitForExit(20000)) { Say "Still working in its own window, $($watch.Elapsed.ToString('m\:ss')) minutes so far" }
    if ($run.ExitCode -notin 0,3010,1641) { throw "Installing WSL failed with code $($run.ExitCode). To see the reason, open PowerShell as administrator and run: wsl $($words -join ' ')" }
    if ($before) { return }
    Write-Host "`nWSL is installed. Restart Windows now, then start this again. It continues where it stopped." -ForegroundColor Yellow
    exit 3010
}

# Get-FileHash alone reads 4 KB at a time, which takes minutes for an image.
function Get-Sha256([string]$File) {
    $stream = [IO.FileStream]::new($File, 'Open', 'Read', 'Read', 1MB)
    try { (Get-FileHash -InputStream $stream).Hash.ToLowerInvariant() } finally { $stream.Dispose() }
}

# Reads the publisher's list of images. A request that fails at once is often a matter of seconds, so it gets two more tries.
# The reason alone would not say what to do.
function Read-List([string]$Url) {
    for ($try = 1; ; $try++) {
        $from = Get-Date
        try { return Invoke-RestMethod $Url -TimeoutSec 60 } catch {
            if ($try -eq 3 -or (Get-Date) -ge $from.AddSeconds(30)) {
                throw "$Url does not answer as it should. $($_.Exception.Message) Check your connection and start this again."
            }
        }
        Start-Sleep 5
    }
}

# The image that was checked against the publisher's list before. It serves when the list or the download does not answer now.
function Get-KeptImage([string]$Note) {
    if (![IO.File]::Exists($Note)) { return }
    $digest, $name = [IO.File]::ReadAllText($Note).Trim() -split '  ', 2
    $image = Join-Path $settings.ImageDirectory ([IO.Path]::GetFileName($name))
    if ([IO.File]::Exists($image) -and (Get-Sha256 $image) -eq $digest) { $image }
}
function Get-Image {
    $note = Join-Path $settings.ImageDirectory "$($System.Id).sha256"
    try { $image, $digest = Get-NewImage } catch {
        $kept = if (!$SourceImage) { Get-KeptImage $note }
        if (!$kept) { throw }
        Say $_.Exception.Message
        Say "Using the image that is here. It matched the publisher's SHA-256 when it was loaded: $kept"
        return $kept
    }
    if (!$SourceImage) { [IO.File]::WriteAllText($note, "$digest  $([IO.Path]::GetFileName($image))`n") }
    Say "Image checked: $image"
    $image
}

# Returns the path of a checked image and its SHA-256. An image that is already there is checked and used again.
function Get-NewImage {
    if ($SourceImage) {
        $image = Resolve-Path -LiteralPath $SourceImage | Select-Object -ExpandProperty ProviderPath
        if (!$SourceSha256) { throw 'Give the SHA-256 from the publisher with -SourceSha256, so the file can be checked.' }
        $digest = $SourceSha256
    } else {
        Say "Looking up the current $($System.Name) image"
        if ($System['Checksums']) {
            $text = [string](Read-List $System.Checksums)
            $row = [regex]::Matches($text, "(?m)^([a-fA-F0-9]{64})[ \t]+\*?($($System.ImageName))\r?$") | Sort-Object { $_.Groups[2].Value } | Select-Object -Last 1
            if (!$row) { throw "No image was found in $($System.Checksums)" }
            $digest, $url = $row.Groups[1].Value, ($System.Checksums -replace '[^/]+$',$row.Groups[2].Value)
        } else {
            $list = Read-List $System.List
            if ($list -is [string]) { $list = $list | ConvertFrom-Json }
            $row = $list.ModernDistributions.($System.ListFamily) | Where-Object Name -EQ $System.ListName
            if (!$row) { throw "Microsoft's list has no $($System.ListName) now." }
            $digest, $url = ($row.Amd64Url.Sha256 -replace '^0x',''), $row.Amd64Url.Url
        }
        if ($url -notmatch '^https://') { throw "The image address is not secure: $url" }
        $image = Join-Path $settings.ImageDirectory ($url -split '/')[-1]
        $null = [IO.Directory]::CreateDirectory($settings.ImageDirectory)
        if ([IO.File]::Exists($image)) { Say 'It is here already. Comparing it with the SHA-256 of its publisher' }
        if (![IO.File]::Exists($image) -or (Get-Sha256 $image) -ne $digest) {
            Say "Downloading $url"
            # A connection that goes silent for a minute counts as broken. Without that limit curl would wait for ever.
            curl.exe --disable --fail --location --proto =https --proto-redir =https --connect-timeout 30 --speed-limit 1 --speed-time 60 --retry 3 --output "$image.part" $url
            if ($LASTEXITCODE) { throw "The download failed with code $LASTEXITCODE. Check your connection and start this again." }
            Say 'Comparing the download with the SHA-256 of its publisher'
            if ((Get-Sha256 "$image.part") -ne $digest) {
                [IO.File]::Delete("$image.part")
                throw 'The downloaded image does not match its published SHA-256. It was deleted. Try again.'
            }
            [IO.File]::Move("$image.part", $image, $true)
        }
    }
    if ((Get-Sha256 $image) -ne $digest) { throw "$image does not match its SHA-256." }
    $image
    $digest
}

function Invoke-LinuxSetup([string]$Option) {
    $arguments = @('--cd',$PSScriptRoot,'--exec','bash','./bootstrap-wsl.sh',
        "--user=$user","--access=$($settings.Access.ToLowerInvariant())")
    if ($Option) { $arguments += $Option }
    Invoke-Linux $distro @('-u','root') $arguments
    if (!$LASTEXITCODE) { return }
    # 10 to 15 are the reasons of the Linux part. They are passed on.
    if ($LASTEXITCODE -in 10..15) { $script:result = $LASTEXITCODE }
    throw $(switch ($LASTEXITCODE) {
        15 { "Stopped. What is done in $distro stays." }
        -1 { "Linux setup in $distro did not finish, because WSL broke it off. If WSL gave a reason, it stands above. What is done stays." }
        default { "Linux setup in $distro did not finish. The first error above says why." }
    })
}

# WSL keeps the disk of every distribution in use until the last one has stopped.
function Wait-FreeDisk([string]$File) {
    $end = (Get-Date).AddSeconds(60)
    while ([IO.File]::Exists($File)) {
        try { [IO.File]::Open($File, 'Open', 'ReadWrite', 'None').Dispose(); return } catch {
            if ((Get-Date) -ge $end) { throw "Another program still uses $File. Nothing was moved. Close programs that use $distro, then run the same again. If that does not help, restart Windows first." }
            Start-Sleep -Milliseconds 500
        }
    }
}

function Assert-DefaultLogin {
    $login = Invoke-Wsl 'Reading the default login' @('-d',$distro,'--cd','/','--exec','id','-un') -Answer -Again $distro
    if ($login -cne $user) { throw "$distro starts as $login, not as $user. Run Configure." }
    Write-Host "[OK]    $distro starts as $user"
}

if (!$IsWindows) { throw 'Run this in PowerShell 7 on Windows.' }
$unfinished = "Windows stopped while WSL installed or deleted $distro, so nobody can start it."
Assert-Processor
if ($Action -eq 'Check') {
    $version = Get-WslVersion
    if (!$version) { Write-Host '[WRONG] WSL is not installed or not ready.' } else { Write-Host "WSL $version. Needed: $MinimumWsl or newer." }
    Assert-WslReady
    $state = Get-InstallState $settings
    Say $(switch ($state) { Free { "$distro can be installed in $($settings.InstallDirectory)." } Registered { "$distro is installed in $($settings.InstallDirectory)." } Unfinished { $unfinished } default { $state } })
    return
}
if ($Action -eq 'Download') { return Get-Image }
if ($Action -eq 'Prepare') {
    Install-Wsl
    Assert-WslReady
    return
}

if ($Action -eq 'Move') {
    if (!$InstallDirectory) { throw 'Add -InstallDirectory with the new folder.' }
    $from = Get-WslRegistration $distro
    $to = $settings.InstallDirectory
    if (!$from) { throw "WSL has no distribution named $distro." }
    if ($from.Folder -eq $to) { Say "$distro is in $to already. Nothing was changed."; return }
    if ([IO.Directory]::Exists($to) -and [IO.Directory]::GetFileSystemEntries($to)) { throw "$to already contains files. Choose an empty or new folder." }
    Assert-WslReady
    $others = @(Get-RunningName $distro | Where-Object { $_ -ne $distro -and (Get-WslRegistration $_) })
    if ($others) { throw "WSL can move $distro only when no other Linux is running. Running now: $($others -join ', '). Save your work there, close WSL with this command, then run the same again: wsl --shutdown" }
    Say "Moving $distro from $($from.Folder) to $to. WSL is closed for this. On another drive this takes minutes, depending on the size"
    Invoke-Wsl 'Closing WSL' @('--shutdown') -Quiet
    Wait-FreeDisk (Join-Path $from.Folder $from.Disk)
    Invoke-Wsl 'Moving the distribution' @('--manage',$distro,'--move',$to)
    Save-SetupSettings $settings $PSScriptRoot
    Write-Host "`n$distro is now in $to. Open it: wsl -d $distro" -ForegroundColor Green
    return
}

Write-Host "$($System.Name) as $distro in $($settings.InstallDirectory), login $user, $($settings.Access)."
$state = Get-InstallState $settings
if ($state -eq 'Unfinished') {
    if ($Action -ne 'Install') { throw "$unfinished Install deletes what is left and begins again: $(Get-SetupCommand $PSScriptRoot Install)" }
    # Nobody has worked in one that was never finished, and the deletion of the other was wanted. While WSL still works on it, WSL refuses this.
    Say "$unfinished Deleting what is left"
    Invoke-Wsl "Deleting what is left of $distro" @('--unregister',$distro) -Quiet
    $state = Get-InstallState $settings
}
if ($Action -eq 'Install') {
    if ($state -notin 'Free','Registered') { throw $state }
    $version = Get-WslVersion
    if (!$version -or $version -lt $MinimumWsl) { Install-Wsl }
}
Assert-WslReady
$again = Get-SetupCommand $PSScriptRoot $Action
if ($KeepDefault) { $again += ' -KeepDefault' }
if ($Action -eq 'Install' -and $state -eq 'Registered') {
    Say "$distro is there already. Setup continues with what is missing and restarts $distro at the end"
} elseif ($Action -eq 'Install') {
    $image = Get-Image
    Save-SetupSettings $settings $PSScriptRoot
    Say 'Installing the image. This takes about a minute'
    Invoke-Wsl 'Installing the image' @('--install','--from-file',$image,'--name',$distro,'--location',$settings.InstallDirectory,'--version','2','--no-launch')
} elseif ($state -ne 'Registered') {
    throw $(if ($state -eq 'Free') { "$distro is not installed yet. Run: $(Get-SetupCommand $PSScriptRoot Install)" } else { $state })
}
$registration = Get-WslRegistration $distro
# A new system starts as root until its setup is complete. Only then it becomes the default, a repair changes nothing.
$new = $Action -eq 'Install' -and !$registration.Login
if ($registration.Version -ne 2) { throw "$distro uses WSL 1. Convert it first: wsl --set-version $distro 2" }

if ($Action -eq 'Verify') {
    Invoke-LinuxSetup '--verify'
    Assert-DefaultLogin
    Write-Host "Verify passed for $distro." -ForegroundColor Green
    return
}
try {
    Say 'Setting up Linux. The first time takes 5 to 30 minutes, depending on your connection'
    Invoke-LinuxSetup $(if ($Action -eq 'Update') { '--update' })
    if ($Action -ne 'Update') {
        if ($new -and !$KeepDefault) { Invoke-Wsl 'Making it the default distribution' @('--set-default',$distro) -Quiet -Again $distro }
        Invoke-Wsl 'Setting the default login' @('--manage',$distro,'--set-default-user',$user) -Quiet -Again $distro
        Say "Restarting $distro only, so its new settings count"
        Invoke-Wsl 'Restarting the distribution' @('--terminate',$distro) -Quiet -Again $distro
    }
    Assert-DefaultLogin
} catch {
    Write-Host "`n$(if ($result -ne 15) { 'The last line says what went wrong. When that is solved, run' } else { 'Run' }) the same again to continue where it stopped:`n$again" -ForegroundColor Yellow
    throw
}
Save-SetupSettings $settings $PSScriptRoot
Write-Host "`n$distro is ready. All checks passed." -ForegroundColor Green
Write-Host "Open it:         wsl -d $distro`nCheck it later:  $(Get-SetupCommand $PSScriptRoot Verify)"
