# Shared file operations, also exercised against temporary fixtures by Test.ps1.
$StockScreenSHA256 = 'A3A9B88F60AB29AA2BF1849199E390EBD25B006642D148851F099A6A3763794A'
function Assert-PlainPath([string]$Path) {
    $current = [IO.Path]::GetFullPath($Path)
    while ($current) {
        if (Test-Path -LiteralPath $current) {
            if ((Get-Item -LiteralPath $current -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) {
                throw 'Reparse points are not supported for deployment paths.'
            }
        }
        $parent = [IO.Path]::GetDirectoryName($current)
        if ($parent -eq $current) { break }
        $current = $parent
    }
}
function Install-ScreenAdapter([string]$Target, [string]$DataDirectory, [string]$Template) {
    foreach ($path in @($Target, $DataDirectory, $Template)) { Assert-PlainPath $path }
    $backup = Join-Path $DataDirectory 'Screen.original.lua'
    $state = Join-Path $DataDirectory 'adapter-state.json'
    if ((Test-Path -LiteralPath $backup) -or (Test-Path -LiteralPath $state)) { throw 'Adapter backup/state already exists.' }
    if ((Get-FileHash -LiteralPath $Target).Hash -ne $StockScreenSHA256) {
        throw 'Unsupported or modified Screen script; no changes made.'
    }
    $text = [IO.File]::ReadAllText($Template)
    if (-not $text.Contains('__DATA_ROOT__')) { throw 'Adapter template placeholder missing.' }
    $escaped = $DataDirectory.Replace('\','\\').Replace('"','\"')
    $patched = [Text.UTF8Encoding]::new($false).GetBytes($text.Replace('__DATA_ROOT__', $escaped))
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $installedHash = [BitConverter]::ToString($sha.ComputeHash($patched)).Replace('-','') }
    finally { $sha.Dispose() }
    Copy-Item -LiteralPath $Target -Destination $backup
    if ((Get-FileHash -LiteralPath $backup).Hash -ne $StockScreenSHA256) { throw 'Original changed while creating the backup; adapter not written.' }
    [ordered]@{ OriginalSHA256 = $StockScreenSHA256; InstalledSHA256 = $installedHash } |
        ConvertTo-Json | Set-Content -LiteralPath $state -Encoding UTF8
    [IO.File]::WriteAllBytes($Target, $patched)
}
function Restore-ScreenAdapter([string]$Target, [string]$DataDirectory) {
    foreach ($path in @($Target, $DataDirectory)) { Assert-PlainPath $path }
    $statePath = Join-Path $DataDirectory 'adapter-state.json'
    $backup = Join-Path $DataDirectory 'Screen.original.lua'
    Assert-PlainPath $statePath
    Assert-PlainPath $backup
    $state = Get-Content -Raw -LiteralPath $statePath | ConvertFrom-Json
    if ($state.OriginalSHA256 -ne $StockScreenSHA256 -or
        (Get-FileHash -LiteralPath $backup).Hash -ne $StockScreenSHA256) { throw 'Original backup integrity check failed.' }
    $current = (Get-FileHash -LiteralPath $Target).Hash
    if ($current -eq $StockScreenSHA256) { return }
    if ($current -ne $state.InstalledSHA256) { throw 'Screen was changed after installation; preserving it.' }
    [IO.File]::WriteAllBytes($Target, [IO.File]::ReadAllBytes($backup))
}
function Assert-OwnedTree([string]$Path) {
    Assert-PlainPath $Path
    $marker = Join-Path $Path 'bridge-owned.txt'
    Assert-PlainPath $marker
    if ((Get-Content -Raw -LiteralPath $marker).Trim() -ne 'WindowsPreloginScreenExample-v1') { throw 'Ownership marker missing or invalid.' }
    $pending = [Collections.Generic.Stack[string]]::new()
    $pending.Push([IO.Path]::GetFullPath($Path))
    while ($pending.Count) {
        foreach ($child in Get-ChildItem -LiteralPath $pending.Pop() -Force) {
            if ($child.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Unexpected link inside owned directory.' }
            if ($child.PSIsContainer) { $pending.Push($child.FullName) }
        }
    }
}
