#requires -Version 7.0
<#
默认检查私有仓库中已经提交的版本，不写远端。-Publish 才可创建或续传。
不提交源工程、不建仓、不更改仓库可见性，不运行软件。
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('\A[A-Za-z0-9][A-Za-z0-9-]{0,38}/MySoftware\z')][string]$Repository,
    [Parameter(Mandatory)][ValidatePattern('\A[0-9a-f]{40}\z')][string]$Commit,
    [Parameter(Mandatory)][string]$ProjectDirectory,
    [Parameter(Mandatory)][string]$ProgramDirectory,
    [Parameter(Mandatory)][string]$PackageDirectory,
    [string]$Title, [string]$NotesFile, [switch]$Publish,
    [string]$DownloadDirectory
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$VerbosePreference = 'SilentlyContinue'
$DebugPreference = 'SilentlyContinue'
. (Join-Path $PSScriptRoot 'package.ps1')

function Get-RepositoryHeaders([string]$Login) {
    $oldPrompt = $env:GIT_TERMINAL_PROMPT
    $oldGcm = $env:GCM_INTERACTIVE
    Push-Location -LiteralPath $PSScriptRoot
    try {
        $env:GIT_TERMINAL_PROMPT = '0'
        $env:GCM_INTERACTIVE = 'Never'
        $request = @('protocol=https','host=github.com',"username=$Login",'') -join [char]10
        $result = $request | git -c credential.interactive=false credential fill 2>$null
        if ($LASTEXITCODE -ne 0) { throw '本机 Git 尚未授权所选账号，请使用 GitHub 官方登录流程。' }
        $value = ($result | Where-Object { $_.StartsWith('password=') } | Select-Object -First 1) -replace '^password=',''
        if ([string]::IsNullOrWhiteSpace($value)) { throw '未取得 GitHub 授权。' }
        @{ Accept='application/vnd.github+json'; Authorization="Bearer $value"; 'User-Agent'='MySoftware-Publisher' }
    } finally {
        Pop-Location
        $env:GIT_TERMINAL_PROMPT = $oldPrompt
        $env:GCM_INTERACTIVE = $oldGcm
    }
}

function Invoke-LibraryApi {
    param([string]$Path, [string]$Method='GET', [hashtable]$Fields, [string]$Upload, [switch]$Optional)
    $domain = if ($Upload) { 'uploads.github.com' } else { 'api.github.com' }
    $options = @{
        Uri="https://$domain$Path"; Method=$Method; Headers=$headers; HttpVersion='1.1'
        MaximumRedirection=0; DisableKeepAlive=$true; SkipHttpErrorCheck=$true
        TimeoutSec=300; ErrorAction='Stop'
    }
    if ($Method -ne 'GET' -and !$Publish) { throw '只读模式禁止写入。' }
    if ($Fields) {
        $options.ContentType = 'application/json; charset=utf-8'
        $options.Body = [Text.Encoding]::UTF8.GetBytes(($Fields | ConvertTo-Json -Compress -Depth 5))
    }
    if ($Upload) {
        $options.InFile = $Upload
        $options.ContentType = if ($Upload.EndsWith('.zip')) { 'application/zip' } else { 'text/plain' }
    }
    try { $reply = Invoke-WebRequest @options }
    catch { throw "GitHub $Method 请求未确认。重新检查草稿和标签后继续，勿盲目重复写入。" }
    $status = [int]$reply.StatusCode
    if ($Optional -and $status -eq 404) { return }
    if ($status -lt 200 -or $status -ge 300) { throw "GitHub $Method 返回 HTTP $status。先核对远端现状。" }
    $content = $reply.Content
    if ($content -is [byte[]]) { $content = [Text.Encoding]::UTF8.GetString($content) }
    $content | ConvertFrom-Json -Depth 60
}

function Confirm-PrivateRepository {
    $info = Invoke-LibraryApi $base
    if ($info.full_name -cne $Repository -or $info.owner.login -cne $owner -or
        $info.private -ne $true -or $info.visibility -cne 'private' -or $info.fork -or
        $info.archived -or $info.disabled -or ($Publish -and !$info.permissions.push)) {
        throw '账号、仓库、私有状态或权限不符，已停止。'
    }
    $info
}

function Confirm-Snapshot {
    $tree = Invoke-LibraryApi "$base/git/trees/$($Commit)?recursive=1"
    if ($tree.truncated -or !$tree.tree) { throw '无法完整核对源码树。' }
    $prefix = "apps/$($manifest.id)/"
    $remote = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    foreach ($node in $tree.tree) {
        if ($node.type -eq 'tree' -or !$node.path.StartsWith($prefix, [StringComparison]::Ordinal)) { continue }
        if ($node.type -ne 'blob' -or $node.mode -notin '100644','100755') { throw '源码目录包含链接或子模块。' }
        $remote.Add($node.path.Substring($prefix.Length), $node.sha)
    }
    if ($remote.Count -ne $manifest.sourceFiles.Count) { throw '远端应用目录与源码清单的文件数不同。' }
    $inputs = @(foreach ($f in $manifest.sourceFiles) { Get-ArchivePath $ProjectDirectory $f -File })
    $OutputEncoding = [Text.UTF8Encoding]::new($false)
    $ids = @($inputs | git hash-object --no-filters --stdin-paths)
    if ($LASTEXITCODE -ne 0 -or $ids.Count -ne $inputs.Count) { throw '本地 Git 内容核验失败。' }
    for ($i=0; $i -lt $ids.Count; $i++) {
        $entry = $manifest.sourceFiles[$i]
        if (!$remote.ContainsKey($entry) -or $remote[$entry] -cne $ids[$i]) { throw "源码与目标提交不匹配 $entry" }
    }
}

function Get-LibraryRelease {
    $hit = Invoke-LibraryApi "$base/releases/tags/$tag" -Optional
    if ($hit -and !$hit.draft) { return $hit }
    $candidate = $null
    for ($page=1; ; $page++) {
        $batch = @(Invoke-LibraryApi "$base/releases?per_page=100&page=$page")
        foreach ($match in ($batch | Where-Object tag_name -ieq $tag)) {
            if ($candidate) { throw '发现多个同名草稿，请先确认。' }
            $candidate = $match
        }
        if ($batch.Count -lt 100) { break }
    }
    if ($hit -and $candidate.id -ne $hit.id) { throw '草稿列表发生变化，请复查。' }
    $candidate
}

function Confirm-Assets($Release, [switch]$Complete) {
    if ($Release.tag_name -cne $tag -or $Release.prerelease -or !$Release.id) { throw '版本标签或状态有冲突。' }
    if ($Release.draft -and ($Release.author.login -cne $owner -or
        $Release.target_commitish -cne $Commit)) { throw '已有草稿的创建者或提交不同。' }
    $seen = @{}
    foreach ($item in $Release.assets) {
        if ($item.name -cnotin $hashes.Keys -or $seen.ContainsKey($item.name) -or $item.state -ne 'uploaded' -or
            $item.digest -ne "sha256:$($hashes[$item.name])") {
            throw '附件冲突或上传未完成，保留远端原件。请先核对草稿。'
        }
        $seen[$item.name] = $true
    }
    if ($Complete -and $seen.Count -ne $hashes.Count) { throw '附件不齐全。' }
}

function Confirm-Draft($Draft, [long]$ExpectedId, [switch]$Complete) {
    Confirm-Assets $Draft -Complete:$Complete
    $actual = ([string]$Draft.body -replace '\r\n?', [char]10).Trim()
    $expected = ($notes -replace '\r\n?', [char]10).Trim()
    if (!$Draft.draft -or [long]$Draft.id -ne $ExpectedId -or
        $Draft.name -cne $Title -or $actual -cne $expected) {
        throw '草稿标题、说明、编号或状态不同，不发布。请先检查现有草稿。'
    }
}

function Save-ReleaseCopy($Release, [string]$Folder) {
    if (Test-Path -LiteralPath $Folder) { throw '请指定不存在的回下载目录。' }
    $output = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Folder)
    [void][IO.Directory]::CreateDirectory($output)
    $fileHeaders = $headers.Clone()
    $fileHeaders.Accept = 'application/octet-stream'
    foreach ($asset in $Release.assets) {
        $file = Join-Path $output $asset.name
        $url = "https://api.github.com$base/releases/assets/$([long]$asset.id)"
        try {
            # 保持 PowerShell 默认的跨重定向移除 Authorization 行为。
            Invoke-WebRequest -Headers $fileHeaders -Uri $url -HttpVersion 1.1 -DisableKeepAlive -MaximumRedirection 4 -OutFile $file -TimeoutSec 300 -ErrorAction Stop
        } catch { throw "远端已发布，回下载中断。可在只读模式下换新目录重试 $($asset.name)" }
        if ((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne $hashes[$asset.name]) { throw "下载校验失败 $($asset.name)" }
    }
    $output
}

if ($DownloadDirectory -and (Test-Path -LiteralPath $DownloadDirectory)) { throw '请指定不存在的回下载目录。' }
$manifest = Read-ArchiveManifest $ProjectDirectory
$hashes = Test-ArchiveContent $PackageDirectory $ProjectDirectory $ProgramDirectory $manifest
$owner = $Repository.Split('/')[0]
$base = "/repos/$Repository"
$tag = "$($manifest.id.ToLowerInvariant())-v$($manifest.version)"
$headers = Get-RepositoryHeaders $owner
try {
    if ((Invoke-LibraryApi '/user').login -cne $owner) { throw '当前登录账号与仓库所有者不符。' }
    $repo = Confirm-PrivateRepository
    Confirm-Snapshot
    $release = Get-LibraryRelease
    $ref = Invoke-LibraryApi "$base/git/ref/tags/$tag" -Optional
    if ($ref -and (!$release -or $ref.object.sha -cne $Commit)) { throw '已有标签未对应本次发布，未改动。' }
    if ($release) { Confirm-Assets $release }

    if (!$release -or $release.draft) {
        $state = if ($release) { 'Draft' } else { 'New' }
        $branch = [uri]::EscapeDataString([string]$repo.default_branch)
        $head = Invoke-LibraryApi "$base/git/ref/heads/$branch"
        if ($head.object.sha -cne $Commit -and !$release) { throw '默认分支已更新，请检查后重新发布。' }
        if (!$Publish) {
            [pscustomobject]@{ State=$state; Repository=$Repository; Tag=$tag; Commit=$Commit; Written=$false }
            return
        }
        if ([string]::IsNullOrWhiteSpace($Title) -or !$NotesFile) { throw '正式发布需要标题和已审核的说明文件。' }
        $notes = (Get-Content -LiteralPath $NotesFile -Raw -Encoding utf8 -ErrorAction Stop).Trim()
        if (!$notes) { throw '版本说明不能为空。' }
        if ((Confirm-PrivateRepository).id -ne $repo.id) { throw '发布前仓库状态发生变化。' }
        if (!$release) {
            $fields = @{ tag_name=$tag; target_commitish=$Commit; name=$Title; body=$notes; draft=$true; prerelease=$false }
            $release = Invoke-LibraryApi "$base/releases" POST $fields
        }
        $draftId = [long]$release.id
        Confirm-Draft $release $draftId
        $endpoint = "$base/releases/$([long]$release.id)"
        foreach ($name in $hashes.Keys) {
            if ($release.assets.name -ccontains $name) { continue }
            if ((Confirm-PrivateRepository).id -ne $repo.id) { throw '上传前仓库状态发生变化。' }
            $file = Get-ArchivePath $PackageDirectory $name -File
            if ((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne $hashes[$name]) { throw "附件已改变 $name" }
            $asset = Invoke-LibraryApi "$endpoint/assets?name=$name" POST -Upload $file
            if ($asset.name -cne $name -or $asset.state -ne 'uploaded' -or $asset.digest -ne "sha256:$($hashes[$name])") {
                throw "上传回执不匹配，保留草稿 $name"
            }
        }
        if ((Confirm-PrivateRepository).id -ne $repo.id) { throw '仓库身份发生变化。' }
        $currentRef = Invoke-LibraryApi "$base/git/ref/tags/$tag" -Optional
        if ($currentRef -and $currentRef.object.sha -cne $Commit) { throw '发布前检测到标签冲突，保留草稿。' }
        $draft = Invoke-LibraryApi $endpoint
        Confirm-Draft $draft $draftId -Complete
        $null = Invoke-LibraryApi $endpoint PATCH @{draft=$false; prerelease=$false}
        $release = Invoke-LibraryApi "$base/releases/tags/$tag"
        $ref = Invoke-LibraryApi "$base/git/ref/tags/$tag"
    }
    Confirm-Assets $release -Complete
    if ($release.draft -or $ref.object.sha -cne $Commit) { throw '远端标签尚未核对成功，请只读复查。' }
    $copy = $null
    if ($Publish -and !$DownloadDirectory) {
        $DownloadDirectory = Join-Path ([IO.Path]::GetTempPath()) ('MySoftware-' + [guid]::NewGuid().ToString('N'))
    }
    if ($DownloadDirectory) { $copy = Save-ReleaseCopy $release $DownloadDirectory }
    [pscustomobject]@{
        State='Published'; Repository=$Repository; Tag=$tag; Commit=$Commit
        Release=$release.html_url; Downloads=$release.assets.browser_download_url; VerifiedCopy=$copy
    }
} finally { $headers.Clear() }
