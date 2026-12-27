#requires -Version 7.0
# Opens Start on a computer with an ARM processor. It has to stop with one clear sentence, and nothing may be downloaded or installed.
param([Parameter(Mandatory)][string]$Folder)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ((Get-CimInstance Win32_ComputerSystem).SystemType -notmatch 'ARM') { throw 'This check needs a computer with an ARM processor.' }
$place = Join-Path ([IO.Path]::GetTempPath()) "wsl-arm-$([guid]::NewGuid().ToString('N'))"
foreach ($system in 'centos', 'ubuntu', 'debian') {
    $workspace = Join-Path $place $system
    $said = & cmd /c (Join-Path $Folder 'Start.cmd') -System $system -Workspace $workspace -Install 2>&1 | Out-String
    $code = $LASTEXITCODE
    $said
    if ($code -ne 1) { throw "$system ended with code $code in place of 1." }
    if ($said -notmatch 'PCs with an ARM processor are not supported yet') { throw "$system does not say that ARM is not supported." }
    # Only the tools and the choices are saved. An image or a disk would lie in one of these two folders.
    foreach ($name in 'images', 'linux') {
        $made = @(Get-ChildItem (Join-Path $workspace $name) -Recurse -File -ErrorAction Ignore)
        if ($made) { throw "$system made $($made.Count) files in the folder $name." }
    }
}
$text = 'Start stops on ARM64 for all three systems, and nothing was downloaded or installed.'
$text
if ($env:GITHUB_STEP_SUMMARY) { $text >> $env:GITHUB_STEP_SUMMARY }
# The code 1 of Start was expected. Without this line the run would take it over as its own.
exit 0
