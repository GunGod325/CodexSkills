#requires -Version 7.0
# 两个入口共用相同的文件边界。所有路径由调用者明确指定。
function Assert-ArchivePart([string]$Part) {
    if ($Part -match '(^$|^\.{1,2}$|[<>:"|?*\\\x00-\x1f]|[. ]$|^\.(git|ssh|aws|codex)$|^\.env($|\.)|^(credentials|secrets)\.json$|\.(pfx|p12|key|pem|kdbx|log)$)') { throw "不支持的文件名或目录名 $Part" }
}

function Get-ArchivePath {
    param([string]$Root, [string]$Relative, [switch]$File)
    $base = Get-Item -LiteralPath $Root -Force -ErrorAction Stop
    if ($base.PSProvider.Name -ne 'FileSystem' -or !$base.PSIsContainer -or
        ($base.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw '请使用实际目录，先确认并解析目录联接。'
    }
    $path = $base.FullName
    foreach ($name in $Relative.Split('/')) {
        Assert-ArchivePart $name
        $path = Join-Path $path $name
        $node = Get-Item -LiteralPath $path -Force -ErrorAction Stop
        if ($node.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "不收录链接 $Relative" }
    }
    if ($File -and $node.PSIsContainer) { throw "请列出具体文件 $Relative" }
    $node.FullName
}

function Read-ArchiveManifest {
    param([string]$Project)
    $path = Get-ArchivePath $Project 'archive.json' -File
    $config = Get-Content -LiteralPath $path -Raw -Encoding utf8 | ConvertFrom-Json
    if ($config.id -isnot [string] -or $config.id -cnotmatch '\A[A-Za-z][A-Za-z0-9_-]{0,63}\z' -or
        $config.version -isnot [string] -or $config.version -cnotmatch '\A[0-9]+\.[0-9]+\.[0-9]+\z') {
        throw '软件 id 或三段版本号不正确。'
    }
    foreach ($group in 'sourceFiles','programFiles') {
        $names = $config.$group
        if ($names -isnot [array] -or $names.Count -eq 0) { throw "清单缺少文件数组 $group" }
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($name in $names) {
            if ($name -isnot [string] -or !$seen.Add($name)) { throw "清单中有无效或重复路径 $group" }
            foreach ($part in $name.Split('/')) {
                Assert-ArchivePart $part
            }
        }
    }
    if ($config.sourceFiles -cnotcontains 'archive.json') { throw '源码包需包含 archive.json。' }
    $config
}

function Get-ArchiveNames($Manifest) {
    "$($Manifest.id)-Windows-v$($Manifest.version).zip"
    "$($Manifest.id)-Source-v$($Manifest.version).zip"
}

function Test-ArchiveContent {
    param([string]$Directory, [string]$Project, [string]$Program, [object]$Manifest)
    $zipNames = @(Get-ArchiveNames $Manifest)
    $sums = @(Get-Content -LiteralPath (Get-ArchivePath $Directory 'SHA256SUMS.txt' -File) -Encoding ascii)
    if ($sums.Count -ne 2) { throw '校验文件应当只列出两个包。' }
    $summary = [ordered]@{}
    for ($i=0; $i -lt 2; $i++) {
        $name = $zipNames[$i]
        $zipPath = Get-ArchivePath $Directory $name -File
        $hash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($sums -cnotcontains "$hash  $name") { throw "压缩包校验值不同 $name" }
        $summary[$name] = $hash
        $wanted = if ($i -eq 0) { $Manifest.programFiles } else { $Manifest.sourceFiles }
        $root = if ($i -eq 0) { $Program } else { $Project }
        $zip = [IO.Compression.ZipFile]::OpenRead($zipPath)
        try {
            if ($zip.Entries.Count -ne @($wanted).Count) { throw "包内文件数量不同 $name" }
            foreach ($relative in $wanted) {
                $disk = Get-ArchivePath $root $relative -File
                $entry = $zip.GetEntry($relative)
                if ($null -eq $entry -or $entry.Length -ne (Get-Item -LiteralPath $disk -Force).Length -or
                    (($entry.ExternalAttributes -shr 16) -band 0xf000) -eq 0xa000 -or
                    ($entry.ExternalAttributes -band 0x400)) { throw "压缩条目异常 $relative" }
                $stream = $entry.Open()
                try { $actual = (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash }
                finally { $stream.Dispose() }
                if ($actual -cne (Get-FileHash -LiteralPath $disk -Algorithm SHA256).Hash) {
                    throw "快照与压缩包不一致 $relative"
                }
            }
        } finally { $zip.Dispose() }
    }
    $summary['SHA256SUMS.txt'] = (Get-FileHash -LiteralPath (Join-Path $Directory 'SHA256SUMS.txt') -Algorithm SHA256).Hash.ToLowerInvariant()
    $summary
}
