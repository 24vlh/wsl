#requires -Version 5.1
# Checks the idle setting alone in an empty folder, with made-up settings files.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$work = Join-Path ([IO.Path]::GetTempPath()) "wsl-idle-test-$([guid]::NewGuid().ToString('N'))"
$null = New-Item -ItemType Directory $work
Copy-Item (Join-Path $PSScriptRoot '../scripts/idle/*') $work
$script = Join-Path $work 'wsl-idle.ps1'
$file = Join-Path $work '.wslconfig'
function Assert($Condition, [string]$Text) { if (!$Condition) { throw "[idle] $Text" } }
# Windows PowerShell breaks a line at the width of the window, so a long path would cut a sentence in two.
function Invoke-Idle([string]$Action) { $global:LASTEXITCODE = 0; & $script $Action -ConfigFile $file *>&1 | Out-String -Width 1000 }
function Set-Text([string]$Text) { [IO.File]::WriteAllText($file, $Text) }
function Get-Text { if (Test-Path -LiteralPath $file) { [IO.File]::ReadAllText($file) } else { '(none)' } }
function Get-Copies { @(Get-ChildItem -LiteralPath $work -Force -Filter '.wslconfig.backup-*') }
function Clear-Copies { Get-Copies | Remove-Item -Force }
function Show([string]$Text) { $Text.Replace("`r", '\r').Replace("`n", '\n') }

try {
    Assert ((& $script -Help *>&1 | Out-String) -match 'on  .*Keep every distribution') 'Help'
    $both = "[general]`r`ninstanceIdleTimeout=-1`r`n[wsl2]`r`nvmIdleTimeout=-1`r`n"
    # Text before, state before, text after on, text after off again
    $cases = @(
        @('No file', '(none)', 'Off', $both, '(none)'),
        @('Empty file', '', 'Off', $both, '(none)'),
        @('Other settings and comments', "# mine`n[wsl2]`nmemory = 8GB # half`n`n[experimental]`nsparseVhd=true", 'Off',
            "# mine`n[wsl2]`nvmIdleTimeout=-1`nmemory = 8GB # half`n`n[experimental]`nsparseVhd=true`n[general]`ninstanceIdleTimeout=-1`n",
            "# mine`n[wsl2]`nmemory = 8GB # half`n`n[experimental]`nsparseVhd=true`n"),
        @('A value and its comment', "[WSL2]`r`n VMIdleTimeout = 9000   # nine`r`n[General]`r`ninstanceidletimeout=`"-1`"`r`n", 'Changed by hand: instanceIdleTimeout = -1, vmIdleTimeout = 9000',
            "[WSL2]`r`n VMIdleTimeout = -1   # nine`r`n[General]`r`ninstanceidletimeout=-1`r`n", '(none)'),
        @('The same setting twice', "[wsl2]`nvmIdleTimeout=100`nvmIdleTimeout=-1`nmemory=4GB`n[wsl2]`nvmIdleTimeout=5`n", 'Changed by hand: instanceIdleTimeout = not set, vmIdleTimeout = 100',
            "[wsl2]`nvmIdleTimeout=-1`nmemory=4GB`n[wsl2]`n[general]`ninstanceIdleTimeout=-1`n", "[wsl2]`nmemory=4GB`n[wsl2]`n"),
        @('A comment keeps its section', "[general]`n# note`ninstanceIdleTimeout=60000`n", 'Changed by hand: instanceIdleTimeout = 60000, vmIdleTimeout = not set',
            "[general]`n# note`ninstanceIdleTimeout=-1`n[wsl2]`nvmIdleTimeout=-1`n", "[general]`n# note`n"),
        @('A key without a value', "[wsl2]`r`nvmIdleTimeout=`r`nmemory=4GB`r`n", 'Changed by hand: instanceIdleTimeout = not set, vmIdleTimeout = ',
            "[wsl2]`r`nvmIdleTimeout=-1`r`nmemory=4GB`r`n[general]`r`ninstanceIdleTimeout=-1`r`n", "[wsl2]`r`nmemory=4GB`r`n"),
        @('A line that is off', "[wsl2]`n#vmIdleTimeout=-1`n", 'Off', "[wsl2]`nvmIdleTimeout=-1`n#vmIdleTimeout=-1`n[general]`ninstanceIdleTimeout=-1`n", "[wsl2]`n#vmIdleTimeout=-1`n"),
        @('Another section', "[other]`nvmIdleTimeout=-1`n[wsl2]", 'Off', "[other]`nvmIdleTimeout=-1`n[wsl2]`nvmIdleTimeout=-1`n[general]`ninstanceIdleTimeout=-1`n", "[other]`nvmIdleTimeout=-1`n")
    )
    foreach ($case in $cases) {
        $name, $before, $state, $on, $off = $case
        Clear-Copies
        if ($before -eq '(none)') { if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file -Force } } else { Set-Text $before }
        Assert ((Invoke-Idle status).Trim() -eq "Keep WSL running when idle: $state".Trim()) "$name status: $(Invoke-Idle status)"
        Assert ((Get-Text) -ceq $before -and !(Get-Copies)) "$name status changed something"
        $said = Invoke-Idle on
        Assert ((Get-Text) -ceq $on -and $said -match 'next start of WSL') "$name on: $(Show (Get-Text)) $said"
        Assert ((Invoke-Idle status) -match 'idle: On') "$name on status"
        Assert (@(Get-Copies).Count -eq [int]($before -ne '(none)')) "$name copies"
        if ($before -ne '(none)') { Assert ([IO.File]::ReadAllText(@(Get-Copies)[0].FullName) -ceq $before) "$name copy" }
        Clear-Copies
        Assert ((Invoke-Idle on) -match 'Already on' -and !(Get-Copies)) "$name on twice"
        $null = Invoke-Idle off
        Assert ((Get-Text) -ceq $off) "$name off: $(Show (Get-Text))"
        Assert (@(Get-Copies).Count -eq 1) "$name copy after off"
        Clear-Copies
        Assert ((Invoke-Idle off) -match 'Already off' -and !(Get-Copies)) "$name off twice"
    }
    # The mark at the start of a UTF-8 file stays. Other encodings are left alone.
    $marked = New-Object Text.UTF8Encoding $true
    [IO.File]::WriteAllText($file, "[wsl2]`r`nkernel=C:\\Üb\\k`r`n", $marked)
    $null = Invoke-Idle on
    $bytes = [IO.File]::ReadAllBytes($file)
    Assert ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and (Get-Text) -match 'C:\\\\Üb' -and @([regex]::Matches((Get-Text), '\[wsl2\]')).Count -eq 1) 'UTF-8 mark'
    foreach ($bytes in [Text.Encoding]::Unicode.GetPreamble() + [Text.Encoding]::Unicode.GetBytes('[wsl2]'), [byte[]](91,0xDC,93)) {
        [IO.File]::WriteAllBytes($file, $bytes)
        Clear-Copies
        Assert ((Invoke-Idle on) -match 'not saved as UTF-8' -and $LASTEXITCODE -eq 1) 'Encoding'
        Assert (([IO.File]::ReadAllBytes($file) -join ' ') -eq ($bytes -join ' ') -and !(Get-Copies)) 'A refused file was changed'
    }
    if ($env:OS -ne 'Windows_NT') {
        Remove-Item -LiteralPath $file -Force
        $null = New-Item -ItemType SymbolicLink -Path $file -Target (Join-Path $work 'real')
        [IO.File]::WriteAllText((Join-Path $work 'real'), '[wsl2]')
        Assert ((Invoke-Idle on) -match 'is a link' -and [IO.File]::ReadAllText((Join-Path $work 'real')) -eq '[wsl2]') 'Link'
    }
    Assert (!(Get-ChildItem -LiteralPath $work -Force -Filter '*.tmp')) 'A temporary file stayed'
    Write-Host '[idle][OK] On, off and status keep other settings and save the old file'
} finally { Remove-Item -LiteralPath $work -Recurse -Force }
