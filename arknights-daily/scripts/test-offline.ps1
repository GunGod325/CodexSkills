# Offline regression tests. No emulator, game, GUI or notification is started.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\inventory.ps1"
. "$PSScriptRoot\stages.ps1"
. "$PSScriptRoot\monitoring.ps1"
Add-Type -Path "$PSScriptRoot\MaaCore.cs"
$now = [datetimeoffset]'2026-12-29T01:30:00+08:00'
foreach ($age in -1,0,1,86399,86400,86401) {
    $fresh = Test-DepotFresh @{Time=$now.AddSeconds(-$age)} $now
    if ($fresh -ne ($age -ge 0 -and $age -lt 86400)) { throw "Bad freshness at $age seconds" }
}
if (Test-DepotFresh $null $now) { throw 'Missing data treated as fresh' }

function Write-Status($line) { $script:lines += $line }
function Send-MaaNotice($line) { $script:alerts += $line }
function Send-TestEvent([int]$code,[string]$json) {
    $p = [Runtime.InteropServices.Marshal]::StringToHGlobalAnsi($json)
    try { [MaaCore]::Handler.Invoke($code,$p,[IntPtr]::Zero) }
    finally { [Runtime.InteropServices.Marshal]::FreeHGlobal($p) }
    Read-MaaEvents
}
$script:failures=@()
$script:alerts=@()
$script:lines=@()
$script:fightCode='AP-5'
Send-TestEvent 10001 '{"taskchain":"Fight"}'
Send-TestEvent 20000 '{"taskchain":"Fight","subtask":"ProcessTask"}'
if ($alerts.Count -or [MaaCore]::Failed) { throw 'Retry reported as terminal' }
Send-TestEvent 10000 '{"taskchain":"Fight"}'
if ($alerts.Count -ne 1 -or $alerts[0] -notmatch 'AP-5.*失败') { throw 'No immediate stage alert' }
Send-TestEvent 10000 '{"taskchain":"Fight"}'
Send-TestEvent 10001 '{"taskchain":"Infrast"}'
Send-TestEvent 10000 '{"taskchain":"Infrast"}'
Send-TestEvent 3 '{}'
if ($alerts.Count -ne 2 -or $alerts[1] -notmatch '基建' -or ![MaaCore]::Failed) { throw 'Bad summary or duplicate' }
[MaaCore]::ResetRun()
if ([MaaCore]::Completed -or [MaaCore]::Failed) { throw 'State leaked between runs' }
Send-TestEvent 2 '{"what":"Connected"}'
if ($alerts.Count -ne 2) { throw 'Spurious connection error' }
Send-TestEvent 2 '{"what":"Disconnect"}'
Send-TestEvent 10004 '{"taskchain":"Depot"}'
if ($alerts.Count -ne 4 -or $alerts[-1] -notmatch '仓库识别') { throw 'Missing disconnect or interruption' }
$lines
'PASS: freshness, retries, immediate and deduplicated notifications, reset, interruption'

[MaaCore]::ResetRun()
$sample='{"taskchain":"Depot","details":{"task":"Depot","result":{"template":"SwitchTheme@ToggleSettingsMenu.png"}}}'
function Test-HomeEvent([string]$json,[bool]$expected) {
    $p=[Runtime.InteropServices.Marshal]::StringToHGlobalAnsi($json)
    try { [MaaCore]::Handler.Invoke(20001,$p,[IntPtr]::Zero) }
    finally { [Runtime.InteropServices.Marshal]::FreeHGlobal($p) }
    $event=''
    if ([MaaCore]::Events.TryDequeue([ref]$event) -ne $expected -or ($expected -and $event -ne 'HomeFrame')) {
        throw 'Wrong home event'
    }
}
Test-HomeEvent $sample $true
Test-HomeEvent ($sample.Replace('Depot','StartUp').Replace('Menu.png','Menu-v2.png')) $true
Test-HomeEvent ($sample.Replace('Depot','Fight')) $false
Test-HomeEvent ($sample.Replace('template','next')) $false

Add-Type -AssemblyName System.Drawing
$tempDir=New-Item -ItemType Directory -Path (Join-Path $env:TEMP ([guid]::NewGuid().ToString()))
$file=Join-Path $tempDir.FullName 'test.json'
$png=Join-Path $tempDir.FullName 'test.png'
$frame=[Drawing.Bitmap]::new(1920,1080)
$canvas=[Drawing.Graphics]::FromImage($frame)
try {
    $canvas.FillRectangle([Drawing.Brushes]::Red,1068,180,282,234)
    $panel=Get-SanityPanel $frame
    $report='{"what":"DepotInfo","taskchain":"Depot","details":{"done":true,"data":{"30012":744}}}'
    Save-DepotReport $report $file $panel
    $cache=Get-LatestDepot $tempDir.FullName $file
    if (!$panel.png -or $cache.Sanity.png -ne $panel.png -or (Get-StockText $cache '1-7') -ne '744') {throw 'Panel cache mismatch'}
    $mock=[pscustomobject]@{Day=Get-Date;Client='Official';Items=@();Stamp='Test';Sanity=$cache.Sanity}
    function Test-DrawPanel([bool]$expected) {
        Save-StageMenu $mock $png
        $image=[Drawing.Bitmap]::FromFile($png)
        try {
            if (($image.GetPixel(615,41).R -gt 240) -ne $expected) {throw 'Wrong panel rendered'}
        } finally { $image.Dispose() }
    }
    Test-DrawPanel $true
    $mock.Sanity.time=[datetime]::UtcNow.AddHours(-25).ToString('o')
    Test-DrawPanel $false
    $mock.Sanity=@{time=[datetime]::UtcNow.ToString('o');png='bad!'}
    Test-DrawPanel $false
    Save-DepotReport $report $file
    $mock.Sanity=(Get-LatestDepot $tempDir.FullName $file).Sanity
    if ($mock.Sanity) { throw 'Stale sanity survived a new scan' }
    Test-DrawPanel $false
} finally {
    $canvas.Dispose()
    $frame.Dispose()
    foreach ($path in $file,$png) { if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path } }
    Remove-Item -LiteralPath $tempDir.FullName
}
'PASS: home callback filtering, panel crop, cache, image, missing/expired/invalid data'

# Restore the real output filter. Chat mode never creates a Windows icon.
. "$PSScriptRoot\monitoring.ps1"
$Chat=$true
$CheckOnly=$false
$script:Pick=$false
$log=Join-Path $env:TEMP ("maa-offline-"+[guid]::NewGuid()+".log")
try {
    [MaaCore]::ResetRun()
    $script:failures=@()
    $script:fightCode='PR-D-2'
    $script:dailyNotified=$false
    $messages=@(& {
        Write-Status '仓库预检已完成。'
        Send-TestEvent 10001 '{"taskchain":"Fight"}'
        Send-TestEvent 20000 '{"taskchain":"Fight","subtask":"ProcessTask"}'
        Send-TestEvent 20003 '{"what":"SanityBeforeStage","details":{"current_sanity":144,"max_sanity":210}}'
        Send-TestEvent 20003 '{"what":"StageDrops","details":{"cur_times":4,"stats":[{"itemName":"chip","quantity":2}]}}'
        if ((Get-FightSummary) -match '144') { throw 'Stale sanity' }
        Send-TestEvent 20003 '{"what":"SanityBeforeStage","details":{"current_sanity":0,"max_sanity":210}}'
        Send-TestEvent 10002 '{"taskchain":"Fight"}'
        Send-TestEvent 3 '{}'
        Complete-MaaDaily
        Complete-MaaDaily
    } 6>&1)
    if ($messages.Count -ne 1 -or "$messages" -notmatch '\[MAA-DONE\].*PR-D-2.*4 次.*chip × 2.*0/210') {
        throw "Expected exactly one summary, got $messages"
    }
    if ((Get-Content -LiteralPath $log -Raw -Encoding UTF8) -notmatch '子任务异常') {throw 'Retry missing from local log'}
    [MaaCore]::ResetRun()
    $script:dailyNotified=$false
    if ([MaaCore]::FightReport -or [MaaCore]::SanityReport) {throw 'Old fight data'}
    $incomplete=$false
    try { Complete-MaaDaily } catch { $incomplete=$true }
    if (!$incomplete) {throw 'Missing completion reported as success'}
    $errors=@(& {
        Send-TestEvent 10000 '{"taskchain":"Fight"}'
        Send-TestEvent 10000 '{"taskchain":"Fight"}'
        Send-TestEvent 10001 '{"taskchain":"Infrast"}'
        Send-TestEvent 10004 '{"taskchain":"Infrast"}'
        Send-TestEvent 3 '{}'
    } 6>&1)
    if ($errors.Count -ne 2 -or "$($errors[0])" -notmatch '\[MAA-ERROR\].*PR-D-2' -or
        "$($errors[1])" -notmatch '\[MAA-ERROR\].*基建' -or $script:notice) {throw "Unexpected notifications: $errors"}
    $blocked=$false
    try { Complete-MaaDaily } catch { $blocked=$true }
    if (!$blocked) {throw 'Failed queue reported as success'}
    'PASS: quiet local monitoring, exactly one summary, no duplicate alerts, no false success'
} finally {
    if (Test-Path -LiteralPath $log) { Remove-Item -LiteralPath $log }
}
