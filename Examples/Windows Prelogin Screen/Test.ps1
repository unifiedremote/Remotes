param([string]$LuaCommand)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'AdapterFiles.ps1')
$stock = Join-Path $PSScriptRoot '..\..\Main\Screen\remote.lua'
$template = Join-Path $PSScriptRoot 'Screen.remote.lua.in'
$work = Join-Path $PSScriptRoot ('.test-work-'+[guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $work
function Check([bool]$Condition, [string]$Name) {
    if (-not $Condition) { throw ('FAIL: '+$Name) }
    Write-Output ('PASS: '+$Name)
}
function Must-Reject([scriptblock]$Operation, [string]$Name) {
    $rejected = $false
    try { & $Operation } catch { $rejected = $true }
    Check $rejected $Name
}
try {
    foreach ($file in Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.ps1' -File) {
        $tokens=$null; $errors=$null
        $null=[Management.Automation.Language.Parser]::ParseFile($file.FullName,[ref]$tokens,[ref]$errors)
        Check ($errors.Count -eq 0) ('PowerShell syntax: '+$file.Name)
    }
    & (Join-Path $PSScriptRoot 'Build.ps1') -OutputDirectory (Join-Path $work 'build')
    $exe = Join-Path $work 'build\Bridge.exe'
    if (-not [Security.Principal.WindowsIdentity]::GetCurrent().IsSystem) {
        foreach ($mode in @('--broker','--worker')) {
            $info = [Diagnostics.ProcessStartInfo]::new($exe,$mode)
            $info.UseShellExecute=$false; $info.CreateNoWindow=$true
            $info.RedirectStandardError=$true
            $process=[Diagnostics.Process]::Start($info)
            try {
                if (-not $process.WaitForExit(5000)) { $process.Kill(); throw 'Privilege guard timed out.' }
                $message=$process.StandardError.ReadToEnd()
                Check ($process.ExitCode -eq 1 -and $message -match 'SYSTEM') ($mode+' rejects a non-SYSTEM caller')
            } finally { $process.Dispose() }
        }
    } else { Write-Output 'SKIP: privilege rejection requires a non-SYSTEM caller.' }
    $data = Join-Path $work 'data with spaces'
    $null = New-Item -ItemType Directory -Path $data
    $target = Join-Path $work 'Screen.lua'
    Copy-Item -LiteralPath $stock -Destination $target
    Check ((Get-FileHash -LiteralPath $target).Hash -eq $StockScreenSHA256) 'Stock adapter fixture matches supported version'
    Install-ScreenAdapter $target $data $template
    $patchedHash=(Get-FileHash -LiteralPath $target).Hash
    Check ($patchedHash -ne $StockScreenSHA256) 'Adapter installed into a temporary fixture'
    Check (-not [IO.File]::ReadAllText($target).Contains('__DATA_ROOT__')) 'Data path rendered in adapter'
    Must-Reject { Install-ScreenAdapter $target $data $template } 'Repeated install preserves the existing backup'
    [IO.File]::AppendAllText($target,"`n-- later edit")
    $edited=(Get-FileHash -LiteralPath $target).Hash
    Must-Reject { Restore-ScreenAdapter $target $data } 'Rollback refuses a later edit'
    Check ((Get-FileHash -LiteralPath $target).Hash -eq $edited) 'Later edit remains untouched'
    $rendered=[IO.File]::ReadAllText($template).Replace('__DATA_ROOT__',$data.Replace('\','\\').Replace('"','\"'))
    [IO.File]::WriteAllText($target,$rendered,[Text.UTF8Encoding]::new($false))
    Restore-ScreenAdapter $target $data
    Check ((Get-FileHash -LiteralPath $target).Hash -eq $StockScreenSHA256) 'Rollback restores the exact original bytes'
    Restore-ScreenAdapter $target $data
    Check ((Get-FileHash -LiteralPath $target).Hash -eq $StockScreenSHA256) 'Repeated restore is harmless'
    $backup=Join-Path $data 'Screen.original.lua'
    [IO.File]::AppendAllText($backup,'corrupt')
    Must-Reject { Restore-ScreenAdapter $target $data } 'Rollback rejects a corrupted backup'
    $fresh=Join-Path $work 'fresh'
    $null=New-Item -ItemType Directory -Path $fresh
    [IO.File]::AppendAllText($target,'modified')
    Must-Reject { Install-ScreenAdapter $target $fresh $template } 'Install rejects a modified stock adapter'
    Check (@(Get-ChildItem -LiteralPath $fresh -Force).Count -eq 0) 'Rejected install creates no backup or state'
    'WindowsPreloginScreenExample-v1' | Set-Content -LiteralPath (Join-Path $fresh 'bridge-owned.txt') -Encoding ASCII
    Assert-OwnedTree $fresh
    Write-Output 'PASS: ownership marker and ordinary directory accepted'
    $junction=Join-Path $fresh 'unexpected-link'
    $null=New-Item -ItemType Junction -Path $junction -Target $data
    try {
        Must-Reject { Assert-OwnedTree $fresh } 'Cleanup rejects an internal junction'
        Must-Reject { Assert-PlainPath (Join-Path $junction 'child') } 'Deployment rejects an ancestor junction'
    } finally { Remove-Item -LiteralPath $junction -Force }
    if ($LuaCommand) {
        & $LuaCommand (Join-Path $PSScriptRoot 'Test-Adapter.lua') $template
        if ($LASTEXITCODE -ne 0) { throw 'Lua routing tests failed.' }
    } else { Write-Output 'SKIP: Lua routing tests (supply -LuaCommand with a Lua 5.1+ interpreter/runner).' }
    Write-Output 'PASS: fixture suite completed; no real startup task or installed Screen was changed.'
} finally {
    $resolved=[IO.Path]::GetFullPath($work)
    if ([IO.Path]::GetDirectoryName($resolved) -ne [IO.Path]::GetFullPath($PSScriptRoot) -or
        [IO.Path]::GetFileName($resolved) -notlike '.test-work-*') { throw 'Unexpected test cleanup path.' }
    Assert-PlainPath $resolved
    # The single test junction was removed explicitly before recursive cleanup.
    if (@(Get-ChildItem -LiteralPath $resolved -Force -Recurse | Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint }).Count) { throw 'Test directory contains an unexpected link; refusing cleanup.' }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
