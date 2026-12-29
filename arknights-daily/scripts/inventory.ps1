function Get-DepotPath($dir,$profile,$client,$address) {
    $key = [Text.Encoding]::UTF8.GetBytes("$dir|$profile|$client|$address")
    $hash = [Security.Cryptography.SHA256]::Create()
    try { $id = [BitConverter]::ToString($hash.ComputeHash($key)).Replace('-','').Substring(0,20) }
    finally { $hash.Dispose() }
    Join-Path $env:LOCALAPPDATA "MaaDaily\Depot-$id.json"
}

# Only the small in-game sanity panel is kept. Never save the full frame or
# infer a current balance from an older observation.
function Get-HomeSanity([IntPtr]$handle) {
    Add-Type -AssemblyName System.Drawing
    $bytes = [byte[]]::new(8MB)
    $n = [MaaCore]::AsstGetImage($handle,$bytes,$bytes.Length)
    if (!$n -or $n -gt $bytes.Length) { return }
    $stream = [IO.MemoryStream]::new($bytes,0,[int]$n,$false)
    try {
        $frame = [Drawing.Bitmap]::FromStream($stream)
        try { Get-SanityPanel $frame } finally { $frame.Dispose() }
    } finally { $stream.Dispose() }
}

function Get-SanityPanel($frame) {
    # MaaCore normalizes landscape captures to a reference height of 720.
    # The home terminal is anchored to the right, not the left.
    $scale = $frame.Height / 720.0
    if ($frame.Height -lt 540 -or $frame.Width -lt 1200*$scale) { return }
    $panel = [Drawing.Bitmap]::new(188,156)
    $g = [Drawing.Graphics]::FromImage($panel)
    $out = [IO.MemoryStream]::new()
    try {
        $src = [Drawing.RectangleF]::new($frame.Width-568*$scale,120*$scale,188*$scale,156*$scale)
        $g.DrawImage($frame,[Drawing.RectangleF]::new(0,0,188,156),$src,[Drawing.GraphicsUnit]::Pixel)
        $panel.Save($out,[Drawing.Imaging.ImageFormat]::Png)
        [pscustomobject]@{ time=[datetime]::UtcNow.ToString('o'); png=[Convert]::ToBase64String($out.ToArray()) }
    } finally { $out.Dispose(); $g.Dispose(); $panel.Dispose() }
}

function Save-DepotReport([string]$report,[string]$file,$sanity=$null) {
    if (!$report) { throw '未收到仓库识别结果，保留上次库存。' }
    $msg = $report | ConvertFrom-Json
    if ($msg.what -ne 'DepotInfo' -or $msg.taskchain -ne 'Depot' -or $msg.details.done -ne $true) {
        throw '仓库识别不完整，保留上次库存。'
    }
    $data = $msg.details.data
    if ($data -is [string]) { $data = $data | ConvertFrom-Json }
    $counts = @{}
    foreach ($p in $data.PSObject.Properties) {
        if ($p.Name -match '^[0-9a-z_]+$' -and $p.Value -is [ValueType] -and [string]$p.Value -match '^\d+$') {
            $counts[$p.Name] = [long]$p.Value
        }
    }
    if (!$counts.Count) { throw '仓库没有有效数量，保留上次库存。' }
    $record = @{done=$true; syncTime=[datetime]::UtcNow.ToString('o'); data=$counts}
    if ($sanity) { $record.sanity=$sanity }
    $temp = "$file.$PID.tmp"
    [IO.File]::WriteAllText($temp,($record | ConvertTo-Json -Depth 4),[Text.Encoding]::UTF8)
    if ([IO.File]::Exists($file)) { [IO.File]::Replace($temp,$file,[NullString]::Value) }
    else { [IO.File]::Move($temp,$file) }
}

function Get-LatestDepot($dir,$file) {
    $latest = $null
    foreach ($path in @("$dir\data\DepotData.json",$file)) {
        if (!$path -or ![IO.File]::Exists($path)) { continue }
        try {
            $record = [IO.File]::ReadAllText($path) | ConvertFrom-Json
            if ($record.done -ne $true -or !$record.data -or !$record.syncTime) { continue }
            $time = ([datetimeoffset]$record.syncTime).ToLocalTime()
            if ($time -gt [datetimeoffset]::Now) { continue }
            $valid = @($record.data.PSObject.Properties | Where-Object {
                $_.Name -match '^[0-9a-z_]+$' -and $_.Value -is [ValueType] -and [string]$_.Value -match '^\d+$'
            })
            if (!$valid.Count) { continue }
            if (!$latest -or $time -gt $latest.Time) {
                $panel = if ($path -eq $file) { $record.sanity }
                $latest = [pscustomobject]@{Time=$time; Data=$record.data; Sanity=$panel}
            }
        } catch { Write-Warning '库存缓存无效，已跳过。' }
    }
    return $latest
}

function Get-StockText($depot,$code) {
    $ids = switch -Regex ($code) {
        '^PR-([A-D])-([12])$' {
            $pair = @{A='63';B='54';C='17';D='28'}[$Matches[1]]
            foreach ($n in $pair.ToCharArray()) { "32$n$($Matches[2])" }
        }
        '^CA-5$' { '3301'; '3302'; '3303' }
        '^AP-5$' { '4006' }
        '^CE-6$' { '4001' }
        '^1-7$' { '30012' }
    }
    if (!$ids) { return '' }
    $values = foreach ($id in $ids) {
        if ($null -eq $depot.Data.$id) { '—' } else { [string]$depot.Data.$id }
    }
    return ($values -join ' / ')
}


function Test-DepotFresh($depot, [datetimeoffset]$now = [datetimeoffset]::UtcNow) {
    if (!$depot -or !$depot.Time) { return $false }
    $age = $now - [datetimeoffset]$depot.Time
    return ($age -ge [timespan]::Zero -and $age -lt [timespan]::FromHours(24))
}
