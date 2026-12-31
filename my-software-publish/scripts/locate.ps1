#requires -Version 7.0
# 仅在本机解析已配置的仓库与移动硬盘，不主动联网。
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$base = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME '.codex' }
$settings = Join-Path $base 'my-software-publish.local.json'
$repository = $null
$found = @()
if (Test-Path -LiteralPath $settings -PathType Leaf) {
    $config = Get-Content -LiteralPath $settings -Raw -Encoding utf8 | ConvertFrom-Json
    if ($config.repository -isnot [string] -or
        $config.repository -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9-]{0,38}/MySoftware\z') {
        throw '检查本机软件库映射中的 repository 字段。'
    }
    $repository = $config.repository
    if ($config.libraryRelative) {
        if ($config.libraryRelative -isnot [string]) { throw '离线路径必须是相对路径。' }
        $parts = $config.libraryRelative.Replace('\','/').Split('/')
        foreach ($part in $parts) {
            if ($part -match '(^$|^\.{1,2}$|[:*?"<>|\x00-\x1f]|[. ]$)') { throw '离线路径必须是相对路径。' }
        }
        foreach ($drive in [IO.DriveInfo]::GetDrives()) {
            if ($drive.DriveType -notin 'Fixed','Removable' -or !$drive.IsReady) { continue }
            $path = $drive.RootDirectory.FullName
            $ok = $true
            foreach ($part in $parts) {
                $path = Join-Path $path $part
                $node = Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
                if (!$node.PSIsContainer -or ($node.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                    $ok = $false
                    break
                }
            }
            if (!$ok) { continue }
            $md = Join-Path $path '软件清单.md'
            $html = Join-Path $path '打开软件库.html'
            if (!(Test-Path -LiteralPath $md -PathType Leaf) -or !(Test-Path -LiteralPath $html -PathType Leaf)) { continue }
            if (((Get-Item -LiteralPath $md -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) -or
                ((Get-Item -LiteralPath $html -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) { continue }
            $needle = 'https://github\.com/' + [regex]::Escape($repository) + '(?=[/#?\s)"'']|$)'
            if ((Get-Content -LiteralPath $md -Raw -Encoding utf8) -cmatch $needle) { $found += $path }
        }
    }
}
[pscustomobject]@{ Repository = $repository; OfflineLibraries = $found }
