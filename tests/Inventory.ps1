# Synthetic provider and report checks. No admin rights, live scans or network.
$ErrorActionPreference = 'Stop'
$path = Join-Path (Split-Path $PSScriptRoot -Parent) 'App/ITAssist.ps1'
$source = [IO.File]::ReadAllText($path)
$tokens = $errors = $null
$ast = [Management.Automation.Language.Parser]::ParseInput($source,[ref]$tokens,[ref]$errors)
if ($errors) { throw ($errors -join [Environment]::NewLine) }
# Load the actual functions without creating the WPF window or starting a sampler.
$functions = $ast.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst]},$true)
foreach ($fn in $functions) {
    if ($fn.Name -in 'Get-InventoryText','Format-InventoryDate','New-InventoryRow','Get-DriverInventory',
        'Get-ChannelKey','Compare-OfficeBuild','Convert-WinGetTable','Format-OfferCount','Format-InventoryCount',
        'Add-Signal','Get-Advice','Invoke-Inventory','Write-InventoryPage','Show-Item','Publish-Reading',
        'New-ScanText','Convert-ScanCell','Show-Inventory','Get-WindowsOffers','Get-UpdateHistory') {
        . ([scriptblock]::Create($fn.Extent.Text))
    }
}
$rules = ConvertFrom-Json ([regex]::Match($source,"(?s)rules = ConvertFrom-Json -InputObject @'\s*(.*?)\s*'@").Groups[1].Value)
$checked = 0
function Assert-Scan($Condition,[string]$Label) {
    if (!$Condition) { throw "Failed check - $Label" }
    $script:checked++
}
Assert-Scan ((Format-InventoryDate '20240229') -eq '2024-02-29') 'registration date'
Assert-Scan ((Format-InventoryDate '20230229') -eq 'unknown') 'bad date'
Assert-Scan ((Format-InventoryDate $null) -eq 'unknown') 'absent installation date'
$guid = '492350f6-3a01-4f97-b9c0-c7c6ddf67d60'
$office = @{Channel=$guid; Build='16.0.9999.10'}
$feed = @(@{officeVersions=@(@{cdnBaseUrl="http://officecdn.microsoft.com/pr/$guid"});latestVersion='16.0.10000.1'})
Assert-Scan (Compare-OfficeBuild $office $feed).Newer 'compare numeric channel build'
$office.Build = '16.0.10000.1'
Assert-Scan (!(Compare-OfficeBuild $office $feed).Newer) 'equal versions'
Assert-Scan (!(Get-ChannelKey "https://example.invalid/pr/$guid")) 'ignore unrecognized registry URLs'
$invalid = $false
try { Compare-OfficeBuild @{Channel='other';Build='16.0.9999.10'} $feed } catch { $invalid=$true }
Assert-Scan $invalid 'no cross-channel comparison'
$table = @'
Nom               Id                 Version      Disponible
------------------------------------------------------------
Example App       Example.App        1.0.0        2.0.0
1 mise a niveau disponible.
'@
$parsed = Convert-WinGetTable $table
Assert-Scan ($parsed.Rows.Count -eq 1 -and !$parsed.Limited -and $parsed.Rows[0].Info.Contains('1.0.0 -> 2.0.0')) 'localized upgrade row'
Assert-Scan (Convert-WinGetTable ($table + "`nAmbiguous or truncated row")).Limited 'unrecognized data'
$invalid = $false
try { Convert-WinGetTable 'source unavailable' } catch { $invalid = $true }
Assert-Scan $invalid 'unknown layout'
Assert-Scan ((Format-OfferCount $null @()) -like 'Unavailable*') 'no false clean report on error'
Assert-Scan ((Format-OfferCount @{Limited=$false} @()) -like 'No offers*') 'completed empty search'
function Get-CimInstance {
    param($ClassName,$Filter,$Property,$OperationTimeoutSec)
    if ($ClassName -eq 'Win32_PnPSignedDriver') {
        @{DeviceName='Sample <GPU>'; DeviceClass='Display'; DriverVersion='9.8.7'; DriverDate=[datetime]'2007-09-01'}
    } else {
        @{Name='Monitor'; ConfigManagerErrorCode=0}
        @{Name='Camera'; ConfigManagerErrorCode=28}
        @{Name='Printer'; ConfigManagerErrorCode=22}
    }
}
$d=Get-DriverInventory
Assert-Scan ($d.Rows.Count -eq 1 -and !$d.Limited -and $d.Rows[0].Info -like '*2007-09-01*Installed unknown*') 'old driver is not an offer'
Assert-Scan ($d.Issues.Count -eq 2 -and $d.Issues[0].Info -like 'Driver not installed*' -and $d.Issues[1].Info -like 'Device disabled*') 'PnP codes'
# Emulate the WUA automation interface, including partial results.
function New-Object {
    param($ComObject)
    if ($ComObject -eq 'Microsoft.Update.SystemInfo') { return @{RebootRequired=$true} }
    $fake = [pscustomobject]@{Online=$false;CanAutomaticallyUpgradeService=$true}
    $fake | Add-Member ScriptMethod CreateUpdateSearcher { return $this }
    $fake | Add-Member ScriptMethod GetTotalHistoryCount { return 2 }
    $fake | Add-Member ScriptMethod QueryHistory { param($first,$count)
        return ,([Collections.ArrayList]@(@{Date=[datetime]'2026-01-12';Operation=1;ResultCode=4;Title='Failed'},
            @{Date=[datetime]'2026-01-10';Operation=1;ResultCode=2;Title='Done'}))
    }
    $fake | Add-Member ScriptMethod BeginSearch { param($filter,$callback,$arg)
        if ($filter -ne 'IsInstalled=0 and IsHidden=0' -or !$this.Online -or $this.CanAutomaticallyUpgradeService) { throw 'search options' }
        $job = [pscustomobject]@{IsCompleted=$true}
        $job | Add-Member ScriptMethod CleanUp {}
        return $job
    }
    $fake | Add-Member ScriptMethod EndSearch {
        return @{ResultCode=3;Updates=[Collections.ArrayList]@(@{Type=2;Title='Private driver'},@{Type=1;Title='Private system'})}
    }
    return $fake
}
if (!('ITAssist100.UpdateCompletion' -as [type])) {
    $callbackSource=[regex]::Match($source,'(?s)\[ComVisible\(true\), ClassInterface.*?class UpdateCompletion.*?\n    \}').Value
    Add-Type -TypeDefinition ("using System.Runtime.InteropServices; namespace ITAssist100 {" + $callbackSource + "}")
}
$wu=Get-WindowsOffers
Assert-Scan ($wu.Drivers.Count -eq 1 -and $wu.Other.Count -eq 1 -and $wu.Limited) 'separate WUA update types and partial results'
$history=Get-UpdateHistory
Assert-Scan ($history.Last -eq '2026-01-10' -and $history.Restart -like 'Required*' -and $history.Rows.Count -eq 2) 'latest successful install'
function Get-SoftwareInventory { @{OfficePrograms=@((New-InventoryRow 'Microsoft PowerPoint' 'File version 15.2'));Rows=@((New-InventoryRow 'Private <script>' 'Internal'));Limited=$false;Office=$office} }
$onlineCalls = 0
function Get-WindowsOffers { $script:onlineCalls++; if ($broken) { throw 'denied' }; $wuFixture }
function Get-WinGetOffers { $script:onlineCalls++; if ($broken) { throw 'blocked' }; $parsed }
function Get-OfficeOffer { $script:onlineCalls++; if ($broken) { throw 'unsupported' }; @{Newer=$true;Text='Newer channel build'} }
$wuFixture=$wu
foreach ($mode in 'Offline','WindowsOnly','AppsOnly','Both','Denied') {
    $broken = $mode -eq 'Denied'
    $onlineCalls = 0
    $signals = [ordered]@{}
    $win = $mode -in 'Both','Denied','WindowsOnly'
    $app = $mode -in 'Both','Denied','AppsOnly'
    $sync = @{Mode='Full';CheckWindows=$win;CheckApps=$app;Inventory=@{};Messages=[Collections.Queue]::new()}
    $html = (Invoke-Inventory) -join ''
    Assert-Scan ($onlineCalls -eq ([int]$win + 2*[int]$app)) "provider opt-in $mode"
    Assert-Scan ($html.Contains('Private &lt;script&gt;') -and !$html.Contains('<script>')) "HTML escaping $mode"
    Assert-Scan ($html.Contains('Microsoft PowerPoint') -and $sync.Inventory.Software.Count -ge 2) "Office programs $mode"
    $advice=@(Get-Advice)
    Assert-Scan ($advice.Count -eq $signals.Count -and $advice.Count -gt 0) "diagnostic rule coverage $mode"
    $report = '<title>ITAssist | Full scan</title>Local snapshot &middot; 2026-12-01 16:00:00<article>Test<br>1<br>2<br>3</article>'+$html+'</html>'
    $filtered = New-ScanText $report
    Assert-Scan ($filtered -notmatch 'Private|PowerPoint|Example.App|&lt;|Sample|9\.8\.7|16\.0\.10000' -and $filtered -match 'Desktop apps = 1 record' -and $filtered -match 'Driver updates') "filtered report $mode"
    if ($broken) { Assert-Scan ($html -match 'Unavailable' -and $html -notmatch 'No offers' -and $signals.Contains('PackageCoverage') -and $signals.Contains('WindowsCoverage')) 'denied checks' }
    if ($mode -eq 'Both') { Assert-Scan ($signals.Contains('OfficeOffer') -and $signals.Contains('AppOffers') -and $signals.Contains('DriverOffers') -and $signals.Contains('WindowsOffers')) 'offers and smart findings' }
}
# Test pagination and literal search independently of WPF.
function Add-Reading($PageName,$Label,$Reading) { [void]$ui[$PageName].Children.Add($Label) }
$state = @{Offset=@{};Inventory=@{Drivers=@(1..45 | ForEach-Object {New-InventoryRow "Driver $_" 'Test'})}}
$ui = @{DriversList=@{Children=[Collections.ArrayList]::new()};DriversSearch=@{Text=''};DriversCount=@{};DriversNext=@{};DriversPrev=@{}}
Show-Inventory Drivers 20
Assert-Scan ($ui.DriversList.Children.Count -eq 20 -and $ui.DriversList.Children[0] -eq 'Driver 21') 'middle page'
Show-Inventory Drivers 40
Assert-Scan (!$ui.DriversNext.IsEnabled -and $ui.DriversList.Children.Count -eq 5) 'last page'
$ui.DriversSearch.Text='driver 33'
Show-Inventory Drivers 0
Assert-Scan ($ui.DriversList.Children.Count -eq 1) 'case insensitive search'
$ui.DriversSearch.Text='['
Show-Inventory Drivers 0
Assert-Scan ($ui.DriversList.Children.Count -eq 0) 'literal search'
Write-Output "Passed $checked update and inventory checks."
