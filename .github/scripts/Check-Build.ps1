# Build in independent temporary directories. Never run the generated executables.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Zig)
$ErrorActionPreference = 'Stop'
$root = (Get-Item -LiteralPath $PSScriptRoot).Parent.Parent.FullName
$tool = (Get-Item -LiteralPath $Zig).FullName
$version = & $tool version
if ($LASTEXITCODE -ne 0 -or $version -ne '0.13.0') { throw 'Expected Zig 0.13.0' }
$work = [IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ('itassist-' + [guid]::NewGuid().ToString('N'))))
function Get-ComparisonDigest([string]$Path) {
    $bytes = [IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -lt 256 -or [BitConverter]::ToUInt16($bytes,0) -ne 0x5A4D) { throw 'Invalid DOS header' }
    $pe = [BitConverter]::ToInt32($bytes,60)
    if ($pe -lt 64 -or $pe -gt $bytes.Length - 96 -or [BitConverter]::ToUInt32($bytes,$pe) -ne 0x4550 -or
        [BitConverter]::ToUInt16($bytes,$pe+4) -ne 0x8664 -or [BitConverter]::ToUInt16($bytes,$pe+24) -ne 0x20B) {
        throw 'Expected a Windows x64 PE32+ launcher'
    }
    # Compare an in-memory copy. Ignore exactly the four-byte COFF TimeDateStamp.
    [Array]::Clear($bytes, ($pe + 8), 4)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-','') }
    finally { $sha.Dispose() }
}
try {
    $checks = @()
    $raw = @()
    foreach ($n in 1,2) {
        $dir = [IO.Directory]::CreateDirectory((Join-Path $work.FullName "build$n"))
        foreach ($inputFile in 'launcher.c','digest.h','ITAssist.rc','ITAssist.manifest','ITAssist.ico') {
            Copy-Item -LiteralPath (Join-Path $root "Source/$inputFile") -Destination $dir.FullName
        }
        Push-Location -LiteralPath $dir.FullName
        try {
            & $tool build-exe launcher.c ITAssist.rc -target x86_64-windows-gnu -O ReleaseSmall -fstrip --subsystem windows -lc -luser32 -lbcrypt --cache-dir local-cache '-femit-bin=ITAssist.exe'
            if ($LASTEXITCODE -ne 0) { throw "Launcher build $n failed" }
            $path = Join-Path $dir.FullName 'ITAssist.exe'
            $raw += (Get-FileHash -Algorithm SHA256 -LiteralPath $path).Hash
            $checks += Get-ComparisonDigest $path
            Write-Output "Build $n  SHA-256 $($raw[-1])"
        } finally { Pop-Location }
    }
    if ($checks[0] -ne $checks[1]) { throw 'Rebuild differs outside the COFF timestamp' }
    Write-Output "Comparison SHA-256 excluding timestamp $($checks[0])"
    if ($raw[0] -eq $raw[1]) { Write-Output 'Exact build hashes match.' }
    else { Write-Output 'Only the COFF timestamp differs.' }
} finally {
    Remove-Item -LiteralPath $work.FullName -Recurse -Force
}
