#requires -Version 7.0
# 只按快照中的 archive.json 制作两个 ZIP 和校验文件。不联网，不运行成品。
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ProjectDirectory,
    [Parameter(Mandatory)][string]$ProgramDirectory,
    [Parameter(Mandatory)][string]$OutputDirectory
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'package.ps1')

$manifest = Read-ArchiveManifest $ProjectDirectory
$names = @(Get-ArchiveNames $manifest)
$groups = @(
    @{Base=$ProgramDirectory; Files=$manifest.programFiles}
    @{Base=$ProjectDirectory; Files=$manifest.sourceFiles}
)
foreach ($group in $groups) {
    foreach ($item in $group.Files) { $null = Get-ArchivePath $group.Base $item -File }
}
$target = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory)
if (Test-Path -LiteralPath $target) { throw '输出目录已存在，请保留旧版并指定新目录。' }
[void][IO.Directory]::CreateDirectory($target)
$checks = for ($i=0; $i -lt $groups.Count; $i++) {
    $file = Join-Path $target $names[$i]
    $zip = [IO.Compression.ZipFile]::Open($file, [IO.Compression.ZipArchiveMode]::Create, [Text.Encoding]::UTF8)
    try {
        foreach ($item in $groups[$i].Files) {
            $inputFile = Get-ArchivePath $groups[$i].Base $item -File
            [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
                $zip, $inputFile, $item, [IO.Compression.CompressionLevel]::Optimal)
        }
    } finally { $zip.Dispose() }
    (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant() + '  ' + $names[$i]
}
[IO.File]::WriteAllLines((Join-Path $target 'SHA256SUMS.txt'), [string[]]$checks, [Text.Encoding]::ASCII)
$null = Test-ArchiveContent $target $ProjectDirectory $ProgramDirectory $manifest
$checks
