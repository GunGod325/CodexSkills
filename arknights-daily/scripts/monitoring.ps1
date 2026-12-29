# Keep the notification icon alive between events; never steal focus.
function Write-Status([string]$message,[switch]$Report) {
    $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $message"
    if (!$Chat -or $CheckOnly -or $Report) { Write-Host $line }
    if (!$CheckOnly) { Add-Content -LiteralPath $log -Encoding UTF8 -Value $line }
}

function Send-MaaNotice([string]$message,[switch]$Success) {
    if ($CheckOnly -or $Chat) { return }
    try {
        if (!$script:notice) {
            Add-Type -AssemblyName System.Windows.Forms,System.Drawing
            $script:notice = New-Object System.Windows.Forms.NotifyIcon
            $script:notice.Icon = if ($Success) { [System.Drawing.SystemIcons]::Information } else { [System.Drawing.SystemIcons]::Warning }
            $script:notice.Text = 'MAA 后台日常'
            $script:notice.Visible = $true
        }
        if ($Success) {
            $script:notice.ShowBalloonTip(9000,'MAA 日常完成',$message,[System.Windows.Forms.ToolTipIcon]::Info)
        } else {
            $script:notice.ShowBalloonTip(9000,'MAA 任务异常',$message,[System.Windows.Forms.ToolTipIcon]::Warning)
        }
        $script:lastNotice = [datetime]::UtcNow
    } catch { Write-Warning "Windows 通知不可用，请查看 daily.log。$($_.Exception.Message)" }
}

# Use only this run's native callbacks. Missing optional details must never
# change a successful result or trigger a second scan of the emulator.
function Get-FightSummary {
    if (!$script:fightCode) { return '' }
    $parts = @($script:fightCode)
    try {
        if ([MaaCore]::FightReport) {
            $fight = ([MaaCore]::FightReport | ConvertFrom-Json -ErrorAction Stop).details
            if ($fight.cur_times -gt 0) { $parts += "完成 $($fight.cur_times) 次" }
            foreach ($item in $fight.stats) {
                if ($item.itemName -and $item.quantity -gt 0) { $parts += "$($item.itemName) × $($item.quantity)" }
            }
            if ([MaaCore]::SanityReport) {
                $s = ([MaaCore]::SanityReport | ConvertFrom-Json -ErrorAction Stop).details
                if ($null -ne $s.current_sanity -and $s.max_sanity -gt 0) {
                    $parts += "战后理智 $($s.current_sanity)/$($s.max_sanity)"
                }
            }
        }
    } catch { Write-Status '未能解析可选的作战统计。' }
    return ($parts -join '，')
}

function Complete-MaaDaily {
    if ($CheckOnly -or $script:dailyNotified) { return }
    if ($script:failures.Count -or [MaaCore]::Failed -or ![MaaCore]::Completed) {
        throw '日常未全部完成，请核查。'
    }
    $message = "后台任务已完成。$(Get-FightSummary)"
    Write-Status "[MAA-DONE] $message" -Report
    $script:dailyNotified = $true
    if ($script:Pick) { Send-MaaNotice $message -Success }
}

function Read-MaaEvents($homeHandle=$null) {
    $names = @{ StartUp='启动游戏'; Fight='刷理智'; Infrast='基建换班'; Recruit='公开招募'
        Mall='信用购物'; Award='领取奖励'; OperBox='干员识别'; Depot='仓库识别'; Visit='访问好友'; SwitchTheme='切换主题' }
    $entry = ''
    while ([MaaCore]::Events.TryDequeue([ref]$entry)) {
        if ($entry -eq 'HomeFrame') {
            if ($homeHandle -and !$script:homeSanity) {
                try { $script:homeSanity = Get-HomeSanity $homeHandle }
                catch { Write-Warning '未能读取首页理智，将继续识别仓库。' }
            }
            continue
        }
        $code,$chain,$sub = $entry -split ' ',3
        $name = if ($chain -and $names[$chain]) { $names[$chain] } elseif ($chain) { $chain } else { 'MAA' }
        if ($chain -eq 'Fight' -and $script:fightCode) { $name += "（$script:fightCode）" }
        $reason = switch ($code) {
            '0'     { 'MAA 核心内部错误' }
            '1'     { 'MAA 核心初始化失败' }
            '2'     { '模拟器连接中断或分辨率异常' }
            '10000' { "$name 任务失败" }
            '10004' { "$name 任务中断" }
            '10001' { Write-Status "开始 $name" }
            '10002' { Write-Status "完成 $name" }
            '20000' { Write-Status "子任务异常 $name $sub，等待 MAA 返回任务结果。" }
        }
        if ($reason -and $script:failures -notcontains $reason) {
            $script:failures += $reason
            Write-Status "[MAA-ERROR] $reason，请核查。" -Report
            Send-MaaNotice "$reason，请核查游戏或 MAA 日志。"
        }
    }
}

function Wait-MaaQueue($handle,$runtime,[bool]$captureSanity=$false) {
    $homeHandle = if ($captureSanity) { $handle }
    $started = Get-Date
    do {
        Start-Sleep -Milliseconds 500
        Read-MaaEvents $homeHandle
        $running = [MaaCore]::AsstRunning($handle)
        if ($running -and ((Test-Path -LiteralPath "$runDir\stop.txt") -or
            ($runtime.EnableRunDurationLimit -and ((Get-Date)-$started).TotalMinutes -ge $runtime.RunDurationLimitMinutes))) {
            [void][MaaCore]::AsstStop($handle)
            throw '任务已中止，请检查 stop.txt 或 MAA 的运行时限。'
        }
    } while ($running)
    # Final callbacks may arrive slightly after AsstRunning changes to false.
    for ($i=0; $i -lt 30 -and ![MaaCore]::Completed -and ![MaaCore]::Failed; $i++) {
        Start-Sleep -Milliseconds 100
        Read-MaaEvents
    }
    Read-MaaEvents
    if ($script:failures.Count) { throw "本次未全部完成：$($script:failures -join '、')。请核查。" }
    if ([MaaCore]::Failed -or ![MaaCore]::Completed) { throw '未收到正常完成消息，请检查 MaaDaily\debug\asst.log。' }
}
