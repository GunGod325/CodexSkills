# Offline regression tests. No emulator, game, GUI or notification is started.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\inventory.ps1"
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
