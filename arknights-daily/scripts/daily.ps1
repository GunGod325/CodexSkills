param([switch]$CheckOnly,[switch]$ValidateCore,[switch]$ListStages,[string]$Stage,[switch]$Pick,[switch]$UpdateDepot,[switch]$Chat)
. "$PSScriptRoot\monitoring.ps1"
$script:failures = @()
. "$PSScriptRoot\inventory.ps1"
. "$PSScriptRoot\stages.ps1"
if ($ValidateCore) { $CheckOnly = $true }
$runDir = Join-Path $env:LOCALAPPDATA 'MaaDaily'
$log = Join-Path $runDir 'daily.log'
if (!$CheckOnly) { [void][IO.Directory]::CreateDirectory($runDir) }
$ErrorActionPreference = 'Stop'

function Test-MaaInstall([string]$exe) {
    if (!$exe -or $exe -match '\\(\.old|\$Recycle\.Bin|System Volume Information|Windows\.old|Temp|backup|\.bak)\\') { return $false }
    $dir = Split-Path $exe
    return ((Test-Path -LiteralPath $exe -PathType Leaf) -and
        (Test-Path -LiteralPath "$dir\MaaCore.dll" -PathType Leaf) -and
        (Test-Path -LiteralPath "$dir\resource" -PathType Container))
}

function Find-Maa {
    foreach ($process in @(Get-Process MAA -ErrorAction SilentlyContinue)) {
        if (Test-MaaInstall $process.Path) { return $process.Path }
    }
    $roots = @([IO.DriveInfo]::GetDrives() | Where-Object {
        $_.DriveType -in 'Fixed','Removable' -and $_.IsReady
    } | ForEach-Object { $_.Name })
    $common = $roots + @($env:USERPROFILE, "$env:USERPROFILE\Downloads", [Environment]::GetFolderPath('Desktop'), $env:ProgramFiles, $env:LOCALAPPDATA)
    foreach ($base in $common) {
        foreach ($folder in (Get-ChildItem -LiteralPath $base -Directory -Filter '*MAA*' -ErrorAction SilentlyContinue)) {
            $exe = Join-Path $folder.FullName 'MAA.exe'
            if (Test-MaaInstall $exe) { return $exe }
        }
    }
    foreach ($root in ($roots | Sort-Object { $_ -eq "$env:SystemDrive\" })) {
        Write-Status "正在搜索 $root"
        $queue = New-Object System.Collections.Queue
        $queue.Enqueue($root)
        while ($queue.Count) {
            $dir = $queue.Dequeue()
            try {
                foreach ($child in [IO.Directory]::EnumerateDirectories($dir)) {
                    if ($child -match '\\(\.old|\$Recycle\.Bin|System Volume Information|Windows\.old|Temp|backup|\.bak)$') { continue }
                    if ([IO.File]::GetAttributes($child) -band [IO.FileAttributes]::ReparsePoint) { continue }
                    $exe = "$child\MAA.exe"
                    if ([IO.File]::Exists($exe) -and (Test-MaaInstall $exe)) { return $exe }
                    $queue.Enqueue($child)
                }
            } catch [UnauthorizedAccessException] { continue } catch [IO.IOException] { continue }
        }
    }
}

function Test-LocalPort([int]$port) {
    $client = New-Object Net.Sockets.TcpClient
    try {
        $connect = $client.BeginConnect('127.0.0.1',$port,$null,$null)
        return ($connect.AsyncWaitHandle.WaitOne(400) -and $client.Connected)
    } catch { return $false } finally { $client.Dispose() }
}

function New-CoreTask($type, $params) {
    [pscustomobject]@{ Name=$type; Json=($params | ConvertTo-Json -Depth 8 -Compress) }
}

function Get-CoreTasks($tasks, $runtime) {
    foreach ($t in $tasks) {
        if ($t.UseWeeklySchedule) { throw '后台模式不支持按周切换方案，请先选用固定方案。' }
        switch ($t.TaskType) {
            StartUp {
                New-CoreTask StartUp @{client_type=$runtime.ClientType; start_game_enabled=[bool]$runtime.StartGame}
            }
            Fight {
                if ($t.EnableTargetDrop -or $t.UseOptionalStage -or $t.UseCustomAnnihilation -or $t.StagePlan.Count -ne 1) {
                    throw '后台刷理智请选单一关卡，关闭掉落目标、备选关卡和自定义剿灭。'
                }
                $times = if ($t.EnableTimesLimit) { [int]$t.TimesLimit } else { 2147483647 }
                New-CoreTask Fight @{
                    stage=[string]$t.StagePlan[0]; times=$times; series=[int]$t.Series
                    medicine=0; medicine_expire_days=0; stone=0; client_type=$runtime.ClientType
                    report_to_penguin=$false; report_to_yituliu=$false
                }
            }
            Infrast {
                $p = @{
                    facility=@($t.RoomList | Where-Object { $_.IsEnabled -ne $false } | ForEach-Object { $_.Room })
                    drones=$t.UsesOfDrones; threshold=$t.DormThreshold/100.0
                    continue_training=[bool]$t.ContinueTraining; dorm_notstationed_enabled=[bool]$t.DormFilterNotStationed
                    dorm_trust_enabled=[bool]$t.DormTrustEnabled; replenish=[bool]$t.OriginiumShardAutoReplenishment
                    reception_message_board=[bool]$t.ReceptionMessageBoard; reception_clue_exchange=[bool]$t.ReceptionClueExchange
                    reception_send_clue=[bool]$t.SendClue; fiammetta_recovery_enabled=[bool]$t.FiammettaRecoveryEnabled
                    fiammetta_targets=@($t.FiammettaTarget1,$t.FiammettaTarget2,$t.FiammettaTarget3)
                    use_pinus_sylvestris=[bool]$t.UsePinusSylvestris; use_perception_information=[bool]$t.UsePerceptionInformation
                    use_worldly_plight=[bool]$t.UseWorldlyPlight; use_abyssal_hunter=[bool]$t.UseAbyssalHunter
                }
                if ($t.Mode -eq 'Custom') {
                    if (!$t.Filename -or !(Test-Path -LiteralPath $t.Filename -PathType Leaf)) { throw '请在 MAA 中重新选择本机的基建排班文件。' }
                    $p.mode=10000; $p.filename=$t.Filename; $p.plan_index=[int]$t.PlanSelect
                } elseif ($t.Mode -eq 'Rotation') {
                    $p.mode=20000
                } elseif ($t.Mode -notin 'Normal','Default') { throw '后台模式不支持当前基建模式。' }
                New-CoreTask Infrast $p
            }
            Recruit {
                $levels = @(3..6 | Where-Object { $t."Level$($_)Choose" })
                $reserve = if ($t.Level3RecruitmentPermitReserveEnabled) { $t.Level3RecruitmentPermitReserve } else { 0 }
                $p = @{
                    refresh=[bool]$t.RefreshLevel3; force_refresh=[bool]$t.ForceRefresh
                    select=@($levels | Where-Object { $_ -ge 4 }); confirm=$levels
                    level3_recruitment_permit_reserve=$reserve; times=[int]$t.MaxTimes; set_time=$true
                    expedite=$false; extra_tags_mode=[int]$t.ExtraTagMode
                    recruitment_time=@{'3'=$t.Level3Time; '4'=$t.Level4Time; '5'=540; '6'=540}
                    report_to_penguin=$false; report_to_yituliu=$false
                }
                if ($t.PreserveTagEnabled) { $p.preserve_tags=@($t.PreserveTagList) }
                if ($t.PreferTagEnabled) { $p.first_tags=@($t.Level3PreferTags) }
                New-CoreTask Recruit $p
            }
            Mall {
                if ($t.CreditFight) { throw '后台模式请先关闭信用作战。' }
                $visit = $t.VisitFriends -and (!$t.VisitFriendsOnceADay -or $t.VisitFriendsLastTime -ne (Get-Date).AddHours(-4).ToString('yyyy/MM/dd'))
                New-CoreTask Mall @{
                    shopping=[bool]$t.Shopping; visit_friends=$visit; credit_fight=$false
                    buy_first=@($t.FirstList -split '[;；]' | Where-Object { $_ })
                    blacklist=@($t.BlackList -split '[;；]' | Where-Object { $_ })
                    force_shopping_if_credit_full=[bool]$t.ShoppingIgnoreBlackListWhenFull
                    only_buy_discount=[bool]$t.OnlyBuyDiscount; reserve_max_credit=[bool]$t.ReserveMaxCredit
                }
            }
            Award {
                New-CoreTask Award @{
                    award=[bool]$t.Award; mail=[bool]$t.Mail; recruit=[bool]$t.FreeGacha
                    orundum=[bool]$t.Orundum; mining=[bool]$t.Mining; specialaccess=[bool]$t.SpecialAccess
                    signinevent=[bool]$t.SignInEvent
                }
            }
            SwitchTheme {
                $themes = @($t.Themes | Where-Object { $_ -is [string] -and $_.Trim() })
                if (!$themes.Count) { throw '请在 MAA 的切换主题任务中指定主题。' }
                New-CoreTask SwitchTheme @{themes=$themes}
            }
            UserDataUpdate {
                if ($t.UpdateOperBox) { New-CoreTask OperBox @{} }
                if ($t.UpdateDepot) { New-CoreTask Depot @{} }
            }
        }
    }
}

function Initialize-MaaCore($dir,$runtime) {
    if ($script:coreReady) { return }
    Add-Type -Path "$PSScriptRoot\MaaCore.cs"
    if (![MaaCore]::SetDllDirectory($dir)) { throw '无法指定 MaaCore 目录。' }
    [Environment]::CurrentDirectory = $dir
    $userDir = Join-Path $env:LOCALAPPDATA 'MaaDaily'
    if ($ValidateCore) { $userDir = Join-Path $env:TEMP 'MaaDailyCheck' }
    [IO.Directory]::CreateDirectory($userDir) | Out-Null
    if (![MaaCore]::AsstSetUserDir([MaaCore]::Utf8($userDir))) { throw '无法建立后台日志目录。' }
    $paths = @($dir)
    if (Test-Path -LiteralPath "$dir\cache\resource") { $paths += "$dir\cache" }
    if ($runtime.ClientType -notin 'Official','Bilibili','') {
        $globalDir = "$dir\resource\global\$($runtime.ClientType)"
        if (!(Test-Path -LiteralPath "$globalDir\resource")) { throw '缺少对应客户端资源。' }
        $paths += $globalDir
    }
    foreach ($path in $paths) {
        if (![MaaCore]::AsstLoadResource([MaaCore]::Utf8($path))) { throw "无法加载资源 $path" }
    }
    $script:coreReady = $true
}

function Invoke-MaaCore($dir, $conn, $plan, $runtime, [bool]$depotOnly) {
    Initialize-MaaCore $dir $runtime
    [MaaCore]::ResetRun()
    $script:homeSanity = $null
    $script:failures = @()
    $script:fightCode = ''
    $h = [MaaCore]::AsstCreateEx([MaaCore]::Handler,[IntPtr]::Zero)
    if ($h -eq [IntPtr]::Zero) { throw 'MaaCore 初始化失败。' }
    try {
        $touch = ([string]$conn.TouchMode).ToLowerInvariant()
        if ($touch -notin 'minitouch','maatouch','adb') { $touch='adb' }
        if (![MaaCore]::AsstSetInstanceOption($h,2,[MaaCore]::Utf8($touch))) { throw '无法启用安卓触控。' }
        foreach ($step in $plan) {
            $id = [MaaCore]::AsstAppendTask($h,[MaaCore]::Utf8($step.Name),[MaaCore]::Utf8($step.Json))
            if ($id -le 0) { throw "MaaCore 拒绝任务 $($step.Name)" }
        }
        Write-Status "MaaCore 队列已建立  $($plan.Name -join ', ')"
        if ($ValidateCore) { return }
        Assert-MaaIdle $dir
        if (![MaaCore]::AsstConnect($h,[MaaCore]::Utf8($conn.AdbPath),[MaaCore]::Utf8($conn.Address),[MaaCore]::Utf8($conn.Config))) {
            throw 'ADB 连接失败，请检查模拟器及 MAA 的连接设置。'
        }
        Assert-MaaIdle $dir
        foreach ($step in $plan) {
            if ($step.Name -eq 'Fight') {
                $fresh = Get-StageMenu $dir $runtime.ClientType
                $script:fightCode = Resolve-Choice $fresh ($step.Json | ConvertFrom-Json).stage
            }
        }
        if (![MaaCore]::AsstStart($h)) { throw 'MAA 任务启动失败。' }
        if ($depotOnly) { Write-Status '正在单独识别仓库，不执行日常。' }
        else { Write-Status '已启动后台日常。创建 stop.txt 可停止。' }
        Wait-MaaQueue $h $runtime $depotOnly
        if ($plan.Name -contains 'Depot') {
            Save-DepotReport ([MaaCore]::DepotReport) $script:depotFile $script:homeSanity
            if ($depotOnly -and !$script:homeSanity) { Write-Status '本次未获取到首页理智。' }
            Write-Status '库存已同步。'
        }
        if ($depotOnly) { Write-Status '仓库预检已完成。' }
    } finally {
        [MaaCore]::AsstDestroy($h)
    }
}

function Assert-MaaIdle($dir) {
    foreach ($app in @(Get-Process MAA -ErrorAction SilentlyContinue)) {
        if ($app.Path -ne "$dir\MAA.exe") { throw '检测到其他 MAA 实例，已跳过。' }
        $state = Get-Content -LiteralPath "$dir\debug\gui.log" -Encoding UTF8 -Tail 1000 |
            Where-Object { $_ -match '\[RunningState\].*(Idle: |Idle state confirmed|BeginRun:|Stopping:|Init:)|Start Task Chain:' } |
            Select-Object -Last 1
        if (!$state -or $state -notmatch 'Idle: false to true|Idle state confirmed' -or
            [datetime]::ParseExact($state.Substring(1,23),'yyyy-MM-dd HH:mm:ss.fff',[Globalization.CultureInfo]::InvariantCulture) -lt $app.StartTime) {
            throw '无法确认 MAA 图形版处于空闲状态，为避免重复操作，已跳过。'
        }
    }
}

function Invoke-Plan($dir,$conn,$plan,$runtime,[bool]$depotOnly) {
    if (!$plan.Count) { throw '没有可执行任务。' }
    if (!$conn.AdbPath -or !(Test-Path -LiteralPath $conn.AdbPath -PathType Leaf) -or !$conn.Address -or $conn.Config -match 'Win32|PCClient') {
        throw '后台模式需要有效的安卓 ADB 路径和连接地址。'
    }
    if ($ValidateCore) { Invoke-MaaCore $dir $conn $plan $runtime $depotOnly; return }
    if ($CheckOnly) { return }
    Assert-MaaIdle $dir
    if (Test-Path -LiteralPath "$runDir\stop.txt") { throw '请先移除 stop.txt 再运行。' }
    if ($conn.Config -eq 'MuMuEmulator12' -and $conn.Address -eq '127.0.0.1:16384' -and !(Test-LocalPort 16384)) {
        $manager = Join-Path (Split-Path $conn.AdbPath) 'MuMuManager.exe'
        if (Test-Path -LiteralPath $manager) {
            Write-Status '正在启动 MuMu 默认实例'
            $launcher = Start-Process -FilePath $manager -ArgumentList 'control -v 0 launch' -WindowStyle Hidden -PassThru
            if (!$launcher.WaitForExit(45000) -and !(Test-LocalPort 16384)) { throw 'MuMu 管理器未响应。' }
            for ($i=0; $i -lt 90 -and !(Test-LocalPort 16384); $i++) { Start-Sleep 1 }
            if (!(Test-LocalPort 16384)) { throw 'MuMu 连接超时，请检查 MAA 的模拟器连接设置。' }
            Start-Sleep 5
        }
    }
    Invoke-MaaCore $dir $conn $plan $runtime $depotOnly
}

function Confirm-Inventory($dir,$cfg,[bool]$force) {
    $runtime = $cfg.Gui.RuntimeSettings
    $depot = Get-LatestDepot $dir $script:depotFile
    if ($depot) { Write-Status "仓库上次同步 $($depot.Time.ToString('yyyy-MM-dd HH:mm:ss zzz'))" }
    if (!$force -and (Test-DepotFresh $depot)) {
        Write-Status '库存仍在 24 小时内，跳过识别。'
        return
    }
    Write-Status '需要更新库存，成功前不展示关卡。'
    $plan = @(
        New-CoreTask StartUp @{client_type=$runtime.ClientType; start_game_enabled=$true}
        New-CoreTask Depot @{}
    )
    Invoke-Plan $dir $cfg.Gui.ConnectSettings $plan $runtime $true
    if ($CheckOnly) { return }
    $updated = Get-LatestDepot $dir $script:depotFile
    if (!(Test-DepotFresh $updated)) { throw '未能确认库存更新，请核查仓库识别结果。' }
}

function Read-MaaSnapshot([string]$file) {
    # MAA saves edits asynchronously. Read a stable copy, never write it back.
    for ($i=0; $i -lt 6; $i++) {
        try {
            $text = [IO.File]::ReadAllText($file)
            Start-Sleep -Milliseconds 300
            if ($text -cne [IO.File]::ReadAllText($file)) { continue }
            $json = $text | ConvertFrom-Json
            if (!$json.Current -or !$json.Configurations.($json.Current).TaskQueue) {
                throw '无当前任务方案'
            }
            return $json
        } catch {
            Start-Sleep -Milliseconds 200
        }
    }
    throw '未能读取稳定的 MAA 当前方案，请等本机配置保存完成。'
}

function Get-EnabledMaaTasks($cfg) {
    $supported = 'StartUp','Fight','Infrast','Recruit','Mall','Award','UserDataUpdate','SwitchTheme'
    foreach ($task in $cfg.TaskQueue) {
        if ($task.IsEnable -ne $true) { continue }
        if ($task.TaskType -notin $supported) {
            throw "后台尚未支持已勾选的任务 $($task.TaskType)，未跳过该任务或执行其他日常。"
        }
        $task
    }
}

function Start-Daily([string]$pickedStage = '') {
    Write-Host "MAA 工作目录 $runDir"
    if ($pickedStage) { $Stage=$pickedStage; $Pick=$false }
    $exe = Find-Maa
    if (!$exe) { throw '未找到可用的 MAA。请到 https://maa.plus/ 下载并完整解压或安装 MAA 后重试。' }
    Write-Status "找到 MAA  $exe"
    $dir = Split-Path $exe
    $file = "$dir\config\gui.new.json"
    if (!(Test-Path -LiteralPath $file)) { throw '需要新版 MAA 配置。请在 MAA 中完成首次引导，设置模拟器连接并勾选日常任务后重试。' }
    $json = Read-MaaSnapshot $file
    $cfg = $json.Configurations.($json.Current)
    $script:depotFile = Get-DepotPath $dir $json.Current $cfg.Gui.RuntimeSettings.ClientType $cfg.Gui.ConnectSettings.Address
    $runtime = $cfg.Gui.RuntimeSettings
    if ($UpdateDepot) {
        if ($Stage -or $ListStages -or $Pick) { throw '更新库存必须独立运行，请不要同时选关。' }
        Confirm-Inventory $dir $cfg $true
        if (!$CheckOnly) {
            Save-StageMenu (Get-StageMenu $dir $runtime.ClientType) "$runDir\stages.png"
            Write-Status '已生成选关图，未启动日常。' -Report
        }
        return
    }
    if (($ListStages -and $Pick) -or (($ListStages -or $Pick) -and $Stage)) { throw '请分开执行查看列表和启动关卡。' }
    $tasks = @(Get-EnabledMaaTasks $cfg)
    Write-Status "当前配置 $($json.Current)  任务 $($tasks.TaskType -join ', ')"
    if (!$tasks.Count) { throw 'MAA 的当前方案没有勾选任务。' }
    $fight = @($tasks | Where-Object TaskType -eq 'Fight')
    $runtime = $cfg.Gui.RuntimeSettings
    if ($ListStages -or $Pick -or $Stage -or !$CheckOnly) {
        if ($fight.Count -ne 1) { throw '请在 MAA 中启用一个刷理智任务后再选关。' }
        if ($ListStages -or $Pick) {
            Confirm-Inventory $dir $cfg $false
            if ($CheckOnly) { return }
        }
        $menu = Get-StageMenu $dir $runtime.ClientType
        if (!$menu.HasCache) { Write-Status '缺少本地活动数据，只列常规开放关卡。' }
        if ($ListStages) {
            Initialize-MaaCore $dir $runtime
            Save-StageMenu $menu "$runDir\stages.png"
            if (!$Chat) {
                foreach ($item in $menu.Items) { Write-Host "$($item.Number)  $($item.Code)  $($item.Label)" }
            }
            Write-Status '已生成选关图，等待选择，未执行日常。' -Report
            return
        }
        $choice = $Stage
        if ($Pick -and !$CheckOnly) {
            $choice = Show-StagePicker $menu
            if (!$choice) { Write-Status '已取消选关。'; return }
            Start-Daily -pickedStage $choice
            return
        }
        if (!$choice) { throw '请先用 -ListStages 查看开放关卡，再用 -Stage 指定本次关卡。' }
        $selected = Resolve-Choice (Get-StageMenu $dir $runtime.ClientType) $choice
        if ($fight[0].StagePlan.Count -ne 1) { throw '请在 MAA 中保留一个关卡位置。' }
        $fight[0].StagePlan = @($selected)
    }
    foreach ($task in $tasks) {
        if ($task.TaskType -eq 'Fight') {
            Write-Status "关卡 $($task.StagePlan -join ', ')"
            if ($task.UseStone -or $task.UseMedicine -or $task.UseExpiringMedicine -or $task.UseExpireMedicineForActivity) { throw '请先关闭使用源石和理智药选项。' }
        }
        if ($task.AccountSwitchEnabled) { throw '请先关闭自动切换账号。' }
    }
    if ($cfg.Gui.PostActions -ne 'None') { throw '请将完成后操作设为无。' }
    $conn = $cfg.Gui.ConnectSettings
    $runtime = $cfg.Gui.RuntimeSettings
    $plan = @(Get-CoreTasks $tasks $runtime)
    foreach ($theme in $tasks | Where-Object TaskType -eq 'SwitchTheme') {
        Write-Status "切换主题 $($theme.Themes -join '、')"
    }
    Invoke-Plan $dir $conn $plan $runtime $false
    if (!$CheckOnly) { Complete-MaaDaily }
}

$mutex = New-Object Threading.Mutex($false,'Local\MaaDailyBackground')
$held = $false
try {
    if (!$CheckOnly) {
        try { $held = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $held = $true }
        if (!$held) { throw '已有后台任务在运行，本次未执行。' }
    }
    Start-Daily
} catch {
    $reason = $_.Exception.Message
    if (!$script:failures.Count) {
        Write-Status "[MAA-ERROR] $reason" -Report
        Send-MaaNotice $reason
    } else {
        Write-Status "[MAA-END] $reason" -Report
    }
    exit 1
} finally {
    if ($held) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
    if ($script:notice) {
        if ($script:lastNotice) {
            $wait = 9000 - ([datetime]::UtcNow - $script:lastNotice).TotalMilliseconds
            if ($wait -gt 0) { Start-Sleep -Milliseconds ([int]$wait) }
        }
        $script:notice.Dispose()
    }
}
