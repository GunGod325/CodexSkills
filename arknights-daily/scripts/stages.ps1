# 与 MAA v6.23.5 的 StageManager 常驻关卡顺序一致。周日为 0。
function Test-ActivityWindow($activity, [datetime]$utc) {
    if (!$activity.UtcStartTime -or !$activity.UtcExpireTime) { return $false }
    $culture = [Globalization.CultureInfo]::InvariantCulture
    $start = [datetime]::ParseExact($activity.UtcStartTime,'yyyy/MM/dd HH:mm:ss',$culture)
    $end = [datetime]::ParseExact($activity.UtcExpireTime,'yyyy/MM/dd HH:mm:ss',$culture)
    $local = $utc.AddHours([double]$activity.TimeZone)
    return ($start -le $local -and $local -lt $end)
}

function Get-StageMenu($dir, $client, [datetime]$utc = [datetime]::UtcNow) {
    if (!$client -or $client -eq 'Bilibili') { $client = 'Official' }
    $offset = @{Official=8; txwy=8; YoStarEN=-7; YoStarJP=9; YoStarKR=9}[$client]
    if ($null -eq $offset) { throw "不支持此区服的开放时间 $client" }
    $day = $utc.AddHours($offset - 4)
    $cache = Join-Path $dir 'cache\gui\StageActivityV2.json'
    $server = $null
    if (Test-Path -LiteralPath $cache) {
        try { $server = (Get-Content -LiteralPath $cache -Encoding UTF8 -Raw | ConvertFrom-Json).$client }
        catch { Write-Warning '本地活动数据读取失败，仅列常规开放关卡。' }
    }
    $openAll = Test-ActivityWindow $server.resourceCollection $utc
    $items = New-Object System.Collections.ArrayList
    function Add-Choice([string]$code,[string]$name,[string]$days='') {
        if ($days -and !$openAll -and !$days.Contains([string][int]$day.DayOfWeek)) { return }
        if (!$code -or $items.Code -contains $code) { return }
        [void]$items.Add([pscustomobject]@{Number=$items.Count+1; Code=$code; Label=$name})
    }
    $version = (Get-Item -LiteralPath "$dir\MAA.dll").VersionInfo.ProductVersion
    foreach ($entry in $server.sideStoryStage.PSObject.Properties) {
        $event = $entry.Value
        if (!(Test-ActivityWindow $event.Activity $utc)) { continue }
        if ($event.MinimumRequired) {
            if ($version -notmatch '^v?(\d+\.\d+\.\d+)') { continue }
            $installed = [version]$Matches[1]
            if ($event.MinimumRequired -notmatch '^v?(\d+\.\d+\.\d+)' -or $installed -lt [version]$Matches[1]) { continue }
        }
        foreach ($s in $event.Stages) {
            if ($s.Activity -and !(Test-ActivityWindow $s.Activity $utc)) { continue }
            if ($s.Value -notmatch '^[a-zA-Z0-9][a-zA-Z0-9@_-]*$') { continue }
            $label = $s.Display
            if (!$label -or $label -eq $s.Value) { $label = $event.Activity.StageName }
            Add-Choice $s.Value $label
        }
    }
    Add-Choice '1-7' '固源岩'
    Add-Choice 'R8-11' '主线'
    Add-Choice '12-17-HARD' '主线 · 磨难'
    Add-Choice 'CE-6' '龙门币-6/5' '2460'
    Add-Choice 'AP-5' '红票-5' '1460'
    Add-Choice 'CA-5' '技能-5' '2350'
    Add-Choice 'LS-6' '经验-6/5'
    Add-Choice 'SK-5' '碳-5' '1356'
    Add-Choice 'Annihilation' '当期剿灭'
    foreach ($pair in @('A 奶/盾 1450','B 术/狙 1256','C 先/辅 3460','D 近/特 2360')) {
        $letter,$label,$days = $pair.Split(' ')
        Add-Choice "PR-$letter-1" "$($label)芯片" $days
        Add-Choice "PR-$letter-2" "$($label)芯片组" $days
    }
    $depot = Get-LatestDepot $dir $script:depotFile
    foreach ($item in $items) {
        $item | Add-Member -NotePropertyName Stock -NotePropertyValue (Get-StockText $depot $item.Code)
    }
    $stamp = '库存尚未同步'
    if ($depot) {
        $stamp = '库存同步于 ' + $depot.Time.ToString('yyyy-MM-dd HH:mm')
        if (!(Test-DepotFresh $depot)) { $stamp += '  ·  库存已过期' }
    }
    [pscustomobject]@{Stamp=$stamp;Day=$day; Client=$client; Items=$items.ToArray(); HasCache=($null -ne $server); Sanity=$depot.Sanity}
}

function Resolve-Choice($menu,[string]$choice) {
    $choice = $choice.Trim()
    $found = @($menu.Items | Where-Object { $_.Code -eq $choice -or $_.Label -eq $choice })
    if ($found.Count -ne 1) { throw "关卡「$choice」不在当前开放列表中，请重新选关。" }
    return $found[0].Code
}

function Draw-MenuSanity($g,$fonts,$colors,$sanity) {
    $stamp='未获取'
    if ($sanity.png -and $sanity.png.Length -lt 200000 -and $sanity.time) {
        try {
            $time=([datetimeoffset]$sanity.time).ToLocalTime()
            if (!(Test-DepotFresh @{Time=$time})) { throw '过期' }
            $ms=[IO.MemoryStream]::new([Convert]::FromBase64String($sanity.png))
            try {
                $panel=[Drawing.Bitmap]::FromStream($ms)
                try {
                    if ($panel.Width -ne 188 -or $panel.Height -ne 156) { throw '尺寸不符' }
                    $g.InterpolationMode='HighQualityBicubic'
                    $g.DrawImage($panel,566,4,94,78)
                    $stamp=$time.ToString('MM-dd HH:mm')+' 读取'
                } finally { $panel.Dispose() }
            } finally { $ms.Dispose() }
        } catch { $stamp='未获取' }
    }
    $g.DrawString('剩余理智',$fonts[20],$colors['FFFFFF'],403,13)
    $g.DrawString($stamp,$fonts[16],$colors['E5F4FF'],404,47)
}

function Save-StageMenu($menu,[string]$path) {
    Add-Type -AssemblyName System.Drawing
    $count=$menu.Items.Count
    $height=180+46*$count
    $bmp=[Drawing.Bitmap]::new(680,$height)
    $g=[Drawing.Graphics]::FromImage($bmp)
    $fonts=@{}
    $colors=@{}
    try {
        $g.TextRenderingHint='AntiAliasGridFit'
        foreach ($size in 16,18,20,25) {
            $fonts[$size]=[Drawing.Font]::new('Microsoft YaHei UI',$size,[Drawing.FontStyle]::Regular,[Drawing.GraphicsUnit]::Pixel)
        }
        foreach ($hex in '142D46','0878BD','F0F6FB','FFFFFF','536D83','E5F4FF') {
            $colors[$hex]=[Drawing.SolidBrush]::new([Drawing.ColorTranslator]::FromHtml("#$hex"))
        }
        $g.Clear([Drawing.Color]::White)
        $g.FillRectangle($colors['142D46'],0,0,680,86)
        $g.DrawString('今日开放关卡',$fonts[25],$colors['FFFFFF'],20,11)
        $date=$menu.Day.ToString('yyyy.MM.dd  dddd',[Globalization.CultureInfo]::GetCultureInfo('zh-CN'))
        $g.DrawString("$date    /    $($menu.Client)",$fonts[16],$colors['E5F4FF'],22,51)
        $g.DrawString("共 $count 项",$fonts[16],$colors['E5F4FF'],189,20)
        Draw-MenuSanity $g $fonts $colors $menu.Sanity
        $g.DrawString($menu.Stamp,$fonts[16],$colors['536D83'],20,94)
        $g.DrawString('库存（按左侧顺序）',$fonts[16],$colors['536D83'],493,94)
        foreach ($item in $menu.Items) {
            $y=124+46*($item.Number-1)
            if ($item.Number%2 -eq 0) { $g.FillRectangle($colors['F0F6FB'],0,$y,680,46) }
            $g.DrawString($item.Number.ToString('00'),$fonts[18],$colors['0878BD'],22,($y+10))
            $g.DrawString($item.Code,$fonts[18],$colors['142D46'],82,($y+10))
            $g.DrawString($item.Label,$fonts[18],$colors['536D83'],281,($y+10))
            $g.DrawString($item.Stock,$fonts[18],$colors['0878BD'],493,($y+10))
        }
        $g.FillRectangle($colors['E5F4FF'],0,($height-56),680,56)
        $g.DrawString('回复编号或关卡名开始日常，也可以先说「更新库存」。',$fonts[18],$colors['0878BD'],20,($height-41))
        $bmp.Save($path,[Drawing.Imaging.ImageFormat]::Png)
    } finally {
        foreach ($obj in @($fonts.Values)+@($colors.Values)) { $obj.Dispose() }
        $g.Dispose()
        $bmp.Dispose()
    }
}

# 仅供用户手动双击启动器使用。聊天流程不会打开选关窗口。
function Show-StagePicker($menu) {
    Add-Type -AssemblyName System.Windows.Forms,System.Drawing
    $form=New-Object Windows.Forms.Form
    try {
        $form.Text="MAA  ·  今日开放关卡  $($menu.Stamp)"
        $form.ClientSize=[Drawing.Size]::new(410,454)
        $form.StartPosition='CenterScreen'
        $form.FormBorderStyle='FixedDialog'
        $form.MaximizeBox=$false
        $form.Font=[Drawing.Font]::new('Microsoft YaHei UI',11)
        $list=New-Object Windows.Forms.ListBox
        $list.SetBounds(16,16,378,370)
        foreach ($item in $menu.Items) { [void]$list.Items.Add("$($item.Number).    $($item.Code)     $($item.Label)     $($item.Stock)") }
        $ok=New-Object Windows.Forms.Button
        $ok.Text='选好并开始'
        $ok.SetBounds(248,397,146,40)
        $ok.Enabled=$false
        $ok.DialogResult='OK'
        $list.add_SelectedIndexChanged({ $ok.Enabled=($list.SelectedIndex -ge 0) })
        $cancel=New-Object Windows.Forms.Button
        $cancel.Text='取消'
        $cancel.SetBounds(16,397,100,40)
        $cancel.DialogResult='Cancel'
        $form.CancelButton=$cancel
        $form.Controls.AddRange(@($list,$ok,$cancel))
        if ($form.ShowDialog() -eq 'OK' -and $list.SelectedIndex -ge 0) { return $menu.Items[$list.SelectedIndex].Code }
    } finally { $form.Dispose() }
}
