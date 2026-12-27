#requires -Version 7.0
# Run in Linux PowerShell on a copy of scripts/certificates alone in an empty folder.
# Substitute only the Windows process boundary and prompts.
$ErrorActionPreference = 'Stop'
if (!$IsLinux) { throw 'Use Linux PowerShell to run this isolated test.' }
$area = [IO.Directory]::CreateTempSubdirectory('cert-fixture-').FullName
$alone = [IO.Directory]::CreateTempSubdirectory('cert-alone-').FullName
Copy-Item -LiteralPath (Join-Path $PSScriptRoot '../scripts/certificates') -Destination $alone -Recurse
$entry = Join-Path $alone 'certificates/ades-certgen.ps1'
$output = Join-Path $area 'test profiles'
$bundle = Join-Path $area 'converted signer.p12'
$oldTemp = $env:TMPDIR
$oldProfile = $env:USERPROFILE
$openssl = (Get-Command openssl -CommandType Application)[0].Source
$missing = $false
$late = [Collections.Generic.Queue[string]]::new()
$used = [Collections.Generic.HashSet[string]]::new()
$env:TMPDIR = $area
$case = 'fail'
$seen = [Collections.Generic.List[string]]::new()
function Read-Host([string]$Prompt) {
    switch -Wildcard ($Prompt) {
        'Output directory*' { return $output }
        'Choose *or all*' { return 'all' }
        'Create P12*' { return 'n' }
        # An empty answer takes the suggested file.
        'Signer private key path*' { return $(if ($suggested) { '' } else { Join-Path $output 'signer.key' }) }
        'Signer certificate path*' { return $(if ($suggested) { '' } else { Join-Path $output 'signer_pdf.crt' }) }
        'CA chain path*' { return (Join-Path $output 'rootCA.crt') }
        'Output P12/PFX path*' { return $bundle }
        'Choose *' { return $case }
        'Cert path*' { return (Join-Path $output 'signer_pdf.crt') }
        'P12/PFX path*' { return $bundle }
        default { return '' }
    }
}
function wsl.exe {
    if ($noCalls) { throw 'A preview called WSL' }
    $list = @($args)
    if ($list[0] -eq '-d') { $null = $used.Add($list[1]); $list = $list[2..($list.Count-1)] } else { $null = $used.Add('default') }
    if ($list[0] -ne '--exec') { throw 'Expected a direct WSL argument list' }
    $global:LASTEXITCODE = 0
    switch ($list[1]) {
        'wslpath' { return $list[-1] }
        'sh' {
            if ($late.Count) { $global:LASTEXITCODE = -1; return $late.Dequeue() }
            if ($missing) { $global:LASTEXITCODE = 42 }; return }
        'openssl' {
            $params = $list[2..($list.Count-1)]
            if ($params[0] -eq 'req' -and $case -eq 'fail') { $global:LASTEXITCODE = 17; return }
            if ($params[0] -eq 'pkcs12') {
                $params += $(if ($params -contains '-export') { '-passout' } else { '-passin' })
                $params += 'pass:fixture'
            }
            $seen.Add($params[0])
            & $openssl @params
        }
        default { throw 'Unexpected WSL request' }
    }
}
function Start-Sleep { }
$suggested = $noCalls = $false
function Expect-Error([scriptblock]$Action, [string]$Text) {
    try { & $Action | Out-Null } catch { if ($_.Exception.Message -notmatch $Text) { throw }; return }
    throw "Accepted, expected: $Text"
}
try {
    $env:USERPROFILE = Join-Path $area 'person'
    $noCalls = $true
    & $entry -Help
    $preview = & $entry -Mode generate -DryRun 6>&1 | Out-String
    $root = Join-Path $env:USERPROFILE 'Documents/ades-demo-certs'
    if ($preview -notmatch [regex]::Escape("output_root=$root") -or $preview -notmatch 'your default distribution') { throw "Unexpected preview: $preview" }
    if ((& $entry -DryRun -Distribution Demo 6>&1 | Out-String) -notmatch 'distribution=Demo') { throw 'Ignored the distribution' }
    Expect-Error { & $entry -DryRun -OutputRoot (Join-Path $alone 'certificates/keys') } 'outside the folder of this script'
    if (Test-Path -LiteralPath $env:USERPROFILE) { throw 'A preview created a folder' }
    $noCalls = $false
    $missing = $true
    Expect-Error { & $entry -Mode inspect -Distribution Demo } 'OpenSSL is missing in Demo'
    # On a very busy computer WSL answers too late. The question is repeated. Another failure is shown with its reason.
    '', 'Error code: Wsl/Service/WSAETIMEDOUT' | ForEach-Object { $late.Enqueue($_) }
    $said = try { & $entry -Mode inspect -Distribution Demo 6>&1 | ForEach-Object { "$_" } } catch { "$_" }
    if ($late.Count -or "$said" -notmatch 'does not answer yet') { throw "Gave up at a late answer: $said" }
    $late.Enqueue('Error code: Wsl/Service/WSL_E_OTHER')
    Expect-Error { & $entry -Mode inspect -Distribution Demo } 'Cannot start Demo.*WSL_E_OTHER'
    $missing = $false
    $used.Clear()
    try { & $entry -Mode generate -OutputRoot $area; throw 'Failed command accepted' }
    catch { if ($_.Exception.Message -notmatch 'exit 17') { throw } }
    if (@(Get-ChildItem -LiteralPath $area -Force).Count) { throw 'Interrupted generation left material behind' }
    $case='generate'
    & $entry -Mode generate -OutputRoot $area
    if (@(Get-ChildItem -LiteralPath $output -Filter 'signer_*.crt').Count -ne 8) { throw 'Expected all eight profiles' }
    & $entry -Mode convert -OutputRoot $area
    if (!(Get-Item -LiteralPath $bundle).Length) { throw 'Empty P12 file' }
    foreach ($case in '1','2') { & $entry -Mode inspect -OutputRoot $area | Out-Null }
    if ($seen[-2] -ne 'x509' -or $seen[-1] -ne 'pkcs12') { throw 'Inspection was skipped' }
    try { & $entry -Mode convert -OutputRoot $area; throw 'Converted twice' }
    catch { if ($_.Exception.Message -notmatch 'already exists') { throw } }
    if (($used -join ',') -ne 'default') { throw 'Used another distribution than the default one' }
    [IO.File]::Delete($bundle)
    $made = $output
    $output = Join-Path $area 'ades-certs-20260101-000000'
    [IO.Directory]::Move($made,$output)
    $suggested = $true
    & $entry -Mode convert -OutputRoot $area -DistroName Demo
    if (!(Get-Item -LiteralPath $bundle).Length -or !$used.Contains('Demo')) { throw 'Suggested files were not used' }
    if (@(Get-ChildItem -LiteralPath (Join-Path $alone 'certificates') -Force).Count -ne 1) { throw 'Wrote beside the script' }
    Write-Output 'Eight demo chains, P12 conversion, both inspections, conflict and interrupted generation passed.'
} finally {
    $env:TMPDIR = $oldTemp
    $env:USERPROFILE = $oldProfile
    [IO.Directory]::Delete($alone,$true)
    [IO.Directory]::Delete($area,$true)
}
