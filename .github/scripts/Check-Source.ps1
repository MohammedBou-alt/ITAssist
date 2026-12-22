# Parse repository scripts as data. No application, device or repair code runs here.
$ErrorActionPreference = 'Stop'
$root = (Get-Item -LiteralPath $PSScriptRoot).Parent.Parent.FullName
$scriptPath = Join-Path $root 'App/ITAssist.ps1'
$header = Join-Path $root 'Source/digest.h'
foreach ($folder in 'App','Source','tests','.github/scripts') {
    foreach ($file in Get-ChildItem -LiteralPath (Join-Path $root $folder) -Filter '*.ps1' -Recurse -File) {
        $tokens = $errors = $null
        $null = [Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
        if ($errors.Count) { throw "PowerShell syntax error in $($file.Name) at line $($errors[0].Extent.StartLineNumber)" }
        Write-Output "Parsed $($file.Name)"
    }
}
$sha = [Security.Cryptography.SHA256]::Create()
try { $digest = $sha.ComputeHash([IO.File]::ReadAllBytes($scriptPath)) } finally { $sha.Dispose() }
$expected = 'static const unsigned char expected[32] = {' + ($digest -join ',') + '};'
if ([IO.File]::ReadAllText($header).Trim() -cne $expected) { throw 'Script bytes do not match the launcher digest' }
Write-Output ('App/ITAssist.ps1 SHA-256 ' + [BitConverter]::ToString($digest).Replace('-',''))
[xml]$manifest = [IO.File]::ReadAllText((Join-Path $root 'Source/ITAssist.manifest'))
$level = $manifest.SelectNodes("//*[local-name()='requestedExecutionLevel']")
if ($level.Count -ne 1 -or $level[0].GetAttribute('level') -cne 'asInvoker' -or $level[0].GetAttribute('uiAccess') -cne 'false') {
    throw 'The diagnostic launcher must run as the caller without UI access privileges'
}
foreach ($policy in 'SECURITY.md','PRIVACY.md','CODE_SIGNING.md') {
    if (!(Test-Path -LiteralPath (Join-Path $root $policy) -PathType Leaf) -or
        ![IO.File]::ReadAllText((Join-Path $root 'README.md')).Contains("]($policy)")) {
        throw "Policy file or README link missing for $policy"
    }
}
Write-Output 'Manifest, digest and policy links passed.'

# Keep the public product label and numeric Windows version tied to this source.
$firstLine = Get-Content -LiteralPath $scriptPath -TotalCount 1
if ($firstLine -cnotmatch '^# ITAssist (\d+\.\d+\.\d+)(?:-preview\.(\d+))? Portable ') {
    throw 'Unrecognized ITAssist version in the application header'
}
$baseVersion = $Matches[1]
$iteration = [int]$Matches[2]
$product = $baseVersion
if ($iteration -gt 0) { $product += "-preview.$iteration" }
$numeric = "$baseVersion.$iteration"
$identity = $manifest.SelectSingleNode("//*[local-name()='assemblyIdentity']")
if ($identity.GetAttribute('version') -cne $numeric -or $identity.GetAttribute('name') -cne 'ITAssist.Portable') {
    throw 'Manifest identity differs from the application'
}
$resources = [IO.File]::ReadAllText((Join-Path $root 'Source/ITAssist.rc'))
foreach ($entry in @('VALUE "ProductName", "ITAssist Portable\0"',
                     ('VALUE "ProductVersion", "' + $product + '\0"'),
                     ('VALUE "FileVersion", "' + $numeric + '\0"'),
                     ('FILEVERSION ' + $numeric.Replace('.',',')),
                     ('PRODUCTVERSION ' + $numeric.Replace('.',',')))) {
    if ($resources.Trim().Split([char]10).Trim() -cnotcontains $entry) { throw "Resource metadata differs at $entry" }
}
Write-Output "Verified ITAssist Portable $product ($numeric)"
