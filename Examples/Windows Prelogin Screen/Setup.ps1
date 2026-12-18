param(
    [Parameter(Mandatory=$true)][ValidateSet('Install','Uninstall')][string]$Action,
    [switch]$EnableSecureDesktopCapture,
    [string]$ReaderSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'AdapterFiles.ps1')
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = [Security.Principal.WindowsPrincipal]::new($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Use elevated 64-bit PowerShell.' }
if (-not [Environment]::Is64BitProcess) { throw 'Use elevated 64-bit PowerShell.' }
$programFiles = [Environment]::GetFolderPath([Environment+SpecialFolder]::ProgramFiles)
$programData = [Environment]::GetFolderPath([Environment+SpecialFolder]::CommonApplicationData)
$code = Join-Path $programFiles 'UnifiedRemotePreloginBridge'
$data = Join-Path $programData 'UnifiedRemotePreloginBridge'
$target = Join-Path $programData 'Unified Remote\Remotes\Bundled\Unified\Main\Screen\remote.lua'
$taskName = 'Unified Remote Prelogin Bridge'
$exe = Join-Path $code 'Bridge.exe'
foreach ($path in @($code, $data, $target)) { Assert-PlainPath $path }
function Set-PrivateDirectory([string]$Path, [string]$Sid, [bool]$SignalDirectory) {
    $acl = [Security.AccessControl.DirectorySecurity]::new()
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($trusted in @('S-1-5-18','S-1-5-32-544')) {
        $rule = [Security.AccessControl.FileSystemAccessRule]::new(
            [Security.Principal.SecurityIdentifier]::new($trusted), 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')
        $acl.AddAccessRule($rule)
    }
    if ($Sid -notin @('S-1-5-18','S-1-5-32-544')) {
        $rights = if ($SignalDirectory) { 'Modify' } else { 'ReadAndExecute' }
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
            [Security.Principal.SecurityIdentifier]::new($Sid), $rights, 'ContainerInherit,ObjectInherit', 'None', 'Allow'))
    }
    $acl.SetOwner([Security.Principal.SecurityIdentifier]::new('S-1-5-32-544'))
    Set-Acl -LiteralPath $Path -AclObject $acl
}
function Get-BridgeTask {
    # An elevated enumeration must succeed; absence must not mask access errors.
    @(Get-ScheduledTask -ErrorAction Stop | Where-Object { $_.TaskName -eq $taskName -and $_.TaskPath -eq '\' })
}
function Assert-BridgeTask($Task) {
    if (@($Task.Actions).Count -ne 1 -or $Task.Actions[0].Execute -ne $exe -or $Task.Actions[0].Arguments -ne '--broker') {
        throw 'Unexpected task with the same name; refusing to alter it.'
    }
}
function Wait-BridgeExit {
    $deadline = [DateTime]::UtcNow.AddSeconds(10)
    do {
        $running = @(Get-Process -Name Bridge -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $exe })
        if (-not $running.Count) { return }
        Start-Sleep -Milliseconds 100
    } while ([DateTime]::UtcNow -lt $deadline)
    throw 'Owned companion still running; files and backup retained. Retry after inspecting the task.'
}
function Remove-OwnedProductDirectory([string]$Path) {
    $resolved = [IO.Path]::GetFullPath($Path)
    $allowed = @([IO.Path]::GetFullPath($code), [IO.Path]::GetFullPath($data))
    if ($resolved -notin $allowed) { throw 'Unexpected recursive removal target.' }
    Assert-OwnedTree $resolved
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
if ($Action -eq 'Uninstall') {
    # Check every destructive target before restoring or stopping anything.
    foreach ($path in @($code,$data)) { Assert-OwnedTree $path }
    $task = Get-BridgeTask
    if ($task.Count -gt 1) { throw 'Ambiguous task ownership.' }
    if ($task.Count) { Assert-BridgeTask $task[0] }
    Restore-ScreenAdapter $target $data
    if ($task.Count) {
        Stop-ScheduledTask -TaskName $taskName
        Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
    }
    Wait-BridgeExit
    # Fixed absolute product paths only; all descendants were checked above.
    foreach ($path in @($code,$data)) {
        Remove-OwnedProductDirectory $path
    }
    Write-Output 'Original Screen restored; companion removed. Unified Remote was not restarted.'
    return
}
if (-not $EnableSecureDesktopCapture) { throw 'Read README.txt and explicitly pass -EnableSecureDesktopCapture to opt in.' }
$null = [Security.Principal.SecurityIdentifier]::new($ReaderSid)
if ((Test-Path -LiteralPath $code) -or (Test-Path -LiteralPath $data) -or (Get-BridgeTask).Count) {
    throw 'Existing companion/task detected. This example does not upgrade or overwrite it.'
}
if ((Get-FileHash -LiteralPath $target).Hash -ne $StockScreenSHA256) { throw 'Unsupported or modified stock Screen adapter.' }
$created = [Collections.Generic.List[string]]::new()
$registered = $false
try {
    foreach ($path in @($code,$data)) {
        $null = New-Item -ItemType Directory -Path $path
        Assert-PlainPath $path
        Set-PrivateDirectory $path $ReaderSid $false
        'WindowsPreloginScreenExample-v1' | Set-Content -LiteralPath (Join-Path $path 'bridge-owned.txt') -Encoding ASCII
        $created.Add($path)
    }
    $viewer = Join-Path $data 'viewer'
    $null = New-Item -ItemType Directory -Path $viewer
    Set-PrivateDirectory $viewer $ReaderSid $true
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'Bridge.cs') -Destination (Join-Path $code 'Bridge.cs')
    $compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    & $compiler /nologo /target:exe /platform:x64 /debug- /r:System.Drawing.dll "/out:$exe" (Join-Path $code 'Bridge.cs')
    if ($LASTEXITCODE -ne 0) { throw 'Bridge compilation failed.' }
    & $exe --self-test
    if ($LASTEXITCODE -ne 0) { throw 'Bridge self-test failed.' }
    Install-ScreenAdapter $target $data (Join-Path $PSScriptRoot 'Screen.remote.lua.in')
    $actionSpec = New-ScheduledTaskAction -Execute $exe -Argument '--broker' -WorkingDirectory $code
    $trigger = New-ScheduledTaskTrigger -AtStartup
    $system = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero) -StartWhenAvailable -RestartCount 3 -RestartInterval ([TimeSpan]::FromMinutes(1)) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    $null = Register-ScheduledTask -TaskName $taskName -TaskPath '\' -Action $actionSpec -Trigger $trigger -Principal $system -Settings $settings -Description 'Opt-in physical-console Screen capture before Windows sign-in.'
    $registered = $true
    Start-ScheduledTask -TaskName $taskName
    Write-Output 'Companion installed and startup task started. Reopen Screen; see README.txt for verification.'
} catch {
    $failure = $_
    # Never discard the original backup if the adapter cannot safely be restored.
    if (Test-Path -LiteralPath (Join-Path $data 'adapter-state.json')) { Restore-ScreenAdapter $target $data }
    if ($registered) {
        $task = Get-BridgeTask
        if ($task.Count -ne 1) { throw 'Rollback task state unexpected; inspect installation manually.' }
        Assert-BridgeTask $task[0]
        Stop-ScheduledTask -TaskName $taskName
        Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
    }
    Wait-BridgeExit
    foreach ($path in $created) {
        Remove-OwnedProductDirectory $path
    }
    throw $failure
}
