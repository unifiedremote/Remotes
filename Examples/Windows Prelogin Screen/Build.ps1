param([string]$OutputDirectory = (Join-Path $PSScriptRoot '.build'))
$ErrorActionPreference = 'Stop'
if (-not [Environment]::Is64BitProcess) { throw 'Use 64-bit PowerShell on Windows.' }
if (Test-Path -LiteralPath $OutputDirectory) { throw 'Build output already exists; choose a fresh directory.' }
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path -LiteralPath $compiler -PathType Leaf)) { throw '.NET Framework x64 compiler not found.' }
$null = New-Item -ItemType Directory -Path $OutputDirectory
$exe = Join-Path $OutputDirectory 'Bridge.exe'
& $compiler /nologo /target:exe /platform:x64 /debug- /r:System.Drawing.dll "/out:$exe" (Join-Path $PSScriptRoot 'Bridge.cs')
if ($LASTEXITCODE -ne 0) { throw 'Bridge compilation failed.' }
& $exe --self-test
if ($LASTEXITCODE -ne 0) { throw 'Bridge self-test failed.' }
Write-Output 'Build and synthetic self-test passed. No startup task or adapter was changed.'
