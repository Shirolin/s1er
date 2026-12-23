# S1er release helper - run ONE step at a time (do not chain long uploads by default).
#
# Typical path A (recommended on slow GitHub upload links):
#   1) .\scripts\release.ps1 bump-build
#   2) .\scripts\release.ps1 build
#   3) .\scripts\release.ps1 create          # Release (notes: 更新内容取自 CHANGELOG + 下哪个包) + open browser + dist\
#   4) Upload dist\* in the browser (often faster than gh CLI here)
#   5) .\scripts\release.ps1 manifest         # fill latest.json direct links
#   6) Commit pubspec.yaml + docs/release/latest.json yourself
#
# Path B (CLI upload - can take tens of minutes for large APK):
#   .\scripts\release.ps1 upload
#
# Options:
#   -Version 0.1.1     Set product name before bump-build / when creating tag
#   -BumpName patch|minor|major   Change name (build keeps monotonic +1) instead of +build only
#   -SkipApk / -SkipWindows       Limit build platforms
#   -DryRun

param(
    [Parameter(Position = 0)]
    [ValidateSet(
        'help',
        'status',
        'bump-build',
        'bump-name',
        'build',
        'create',
        'upload',
        'manifest',
        'open'
    )]
    [string]$Step = 'help',

    [string]$Version,
    [ValidateSet('patch', 'minor', 'major')]
    [string]$BumpName,
    [switch]$SkipApk,
    [switch]$SkipWindows,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root

$Pubspec = Join-Path $Root 'pubspec.yaml'
$Changelog = Join-Path $Root 'CHANGELOG.md'
$Manifest = Join-Path $Root 'docs\release\latest.json'
$Dist = Join-Path $Root 'dist'
$RepoSlug = 'Shirolin/s1er'

function Get-PubspecVersion {
    # 显式按 UTF-8 读取：PS 5.1 的 Get-Content 默认按系统 ANSI 解码无 BOM 文件，会把非 ASCII 字节读坏
    $content = [System.IO.File]::ReadAllText($Pubspec, [System.Text.UTF8Encoding]::new($false))
    $match = [regex]::Match($content, '(?m)^version:\s*(.+)$')
    if (-not $match.Success) { throw 'pubspec.yaml: missing version:' }
    $raw = $match.Groups[1].Value.Trim()
    if ($raw -notmatch '^(\d+)\.(\d+)\.(\d+)\+(\d+)$') {
        throw "pubspec.yaml version must look like 0.1.0+1, got: $raw"
    }
    return [pscustomobject]@{
        Raw   = $raw
        Name  = "$($Matches[1]).$($Matches[2]).$($Matches[3])"
        Major = [int]$Matches[1]
        Minor = [int]$Matches[2]
        Patch = [int]$Matches[3]
        Build = [int]$Matches[4]
        Tag   = "v$($Matches[1]).$($Matches[2]).$($Matches[3])"
        Label = $raw
    }
}

function Set-PubspecVersion([string]$Name, [int]$Build) {
    $raw = "$Name+$Build"
    $content = [System.IO.File]::ReadAllText($Pubspec, [System.Text.UTF8Encoding]::new($false))
    $updated = [regex]::Replace($content, '(?m)^version:\s*.+$', "version: $raw")
    if ($updated -eq $content) { throw 'Failed to rewrite pubspec version' }
    if ($DryRun) {
        Write-Host "[dry-run] would set version: $raw" -ForegroundColor Yellow
        return
    }
    # 显式 UTF-8 无 BOM 写入：PS 5.1 的 Set-Content 默认按系统 ANSI 编码，会破坏 pubspec 中的非 ASCII 注释字节
    [System.IO.File]::WriteAllText($Pubspec, $updated, [System.Text.UTF8Encoding]::new($false))
    Write-Host "pubspec.yaml -> version: $raw" -ForegroundColor Green
}

function Get-ArtifactPaths($v) {
    $label = $v.Label
    return [pscustomobject]@{
        # Naming: platform + variant. universal = all ABIs; others are single-ABI.
        Apk        = Join-Path $Dist "s1er-$label-android-universal.apk"
        ApkArm64   = Join-Path $Dist "s1er-$label-android-arm64-v8a.apk"
        ApkArmeabi = Join-Path $Dist "s1er-$label-android-armeabi-v7a.apk"
        ApkX64     = Join-Path $Dist "s1er-$label-android-x86_64.apk"
        Zip        = Join-Path $Dist "s1er-$label-windows-x64.zip"
        Notes      = Join-Path $Dist "release-notes-$($v.Tag).md"
    }
}

function Get-AndroidArtifactList($arts) {
    return @($arts.Apk, $arts.ApkArm64, $arts.ApkArmeabi, $arts.ApkX64)
}

function Show-Help {
    Write-Host @"
S1er release.ps1 - step-by-step (preferred)

  status       Show current version + dist artifacts
  bump-build   Only increase +build (parentheses). Does NOT change latest.json need.
  bump-name    Require -BumpName patch|minor|major (build keeps monotonic +1)
  build        fat APK + per-ABI APKs + windows -> dist\  (NO upload)
  create       gh release create TAG; notes = CHANGELOG [X.Y.Z] 段(更新内容) + 下哪个包表; opens browser + dist\
  upload       gh release upload dist artifacts (SLOW on some networks)
  manifest     Rewrite docs/release/latest.json (all APK + Windows direct links)
  open         Open the GitHub Release page for current tag

Examples:
  .\scripts\release.ps1 bump-build
  .\scripts\release.ps1 build
  .\scripts\release.ps1 create
  # then drag-drop dist\*.apk / *.zip in the browser
  .\scripts\release.ps1 manifest

Raise product version (app update prompt):
  .\scripts\release.ps1 bump-name -BumpName patch
  .\scripts\release.ps1 build
  ...
"@
}

function Step-Status {
    $v = Get-PubspecVersion
    Write-Host "version: $($v.Raw)   name=$($v.Name)  build=$($v.Build)  tag=$($v.Tag)" -ForegroundColor Cyan
    $arts = Get-ArtifactPaths $v
    $paths = @(Get-AndroidArtifactList $arts) + @($arts.Zip, $arts.Notes)
    foreach ($p in $paths) {
        if (Test-Path $p) {
            $len = (Get-Item $p).Length
            Write-Host ("  OK  {0}  ({1:N1} MB)" -f (Split-Path $p -Leaf), ($len / 1MB)) -ForegroundColor Green
        } else {
            Write-Host ("  --  {0}" -f (Split-Path $p -Leaf)) -ForegroundColor DarkGray
        }
    }
    Write-Host "Release URL: https://github.com/$RepoSlug/releases/tag/$($v.Tag)"
    Write-Host "Next: if artifacts missing -> build; if Release empty -> create + browser upload"
}

function Step-BumpBuild {
    $v = Get-PubspecVersion
    if ($Version) {
        if ($Version -notmatch '^\d+\.\d+\.\d+$') { throw "-Version must be like 0.1.1 (no +build)" }
        Set-PubspecVersion -Name $Version -Build ($v.Build + 1)
    } else {
        Set-PubspecVersion -Name $v.Name -Build ($v.Build + 1)
    }
    Step-Status
}

function Step-BumpName {
    if (-not $BumpName) { throw 'bump-name requires -BumpName patch|minor|major' }
    $v = Get-PubspecVersion
    $major = $v.Major; $minor = $v.Minor; $patch = $v.Patch
    switch ($BumpName) {
        'patch' { $patch++ }
        'minor' { $minor++; $patch = 0 }
        'major' { $major++; $minor = 0; $patch = 0 }
    }
    $name = "$major.$minor.$patch"
    # build 必须全局单调递增（Android versionCode 防降级 INSTALL_FAILED_VERSION_DOWNGRADE），跨版本不重置为 +1
    Set-PubspecVersion -Name $name -Build ($v.Build + 1)
    Write-Host "Remember: name changed -> update latest.json (use 'manifest'), append assets/changelog/whats_new.json, and commit." -ForegroundColor Yellow
    Step-Status
}

function Invoke-FlutterBuild([string[]]$FlutterArgs) {
    Write-Host ("> flutter " + ($FlutterArgs -join ' ')) -ForegroundColor DarkCyan
    if ($DryRun) { return }
    & flutter $FlutterArgs
    if ($LASTEXITCODE -ne 0) { throw "flutter failed ($LASTEXITCODE)" }
}

function Step-Build {
    New-Item -ItemType Directory -Force -Path $Dist | Out-Null
    $v = Get-PubspecVersion
    $arts = Get-ArtifactPaths $v
    $apkOut = Join-Path $Root 'build\app\outputs\flutter-apk'

    # 每次打包前强制 clean，防止 Flutter/Gradle 增量缓存导致 APK 内残存旧版本号；
    # 仅暂存复用 Windows NuGet 静态包目录（build\windows\x64\packages，不含版本信息），
    # 避免每次发版重复从网络下载 WebView2 / WIL / nlohmann.json。
    $winPackagesDir = Join-Path $Root 'build\windows\x64\packages'
    $winPackagesStash = Join-Path $Root '.tmp\win-nuget-packages'
    $stashedWinPackages = $false
    if (-not $DryRun -and -not $SkipWindows -and (Test-Path $winPackagesDir)) {
        if (Test-Path $winPackagesStash) { Remove-Item $winPackagesStash -Recurse -Force }
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $winPackagesStash) | Out-Null
        Move-Item -Path $winPackagesDir -Destination $winPackagesStash -Force
        $stashedWinPackages = $true
    }

    Write-Host "[build] Cleaning previous build cache..." -ForegroundColor Cyan
    try {
        Invoke-FlutterBuild @('clean')
        Invoke-FlutterBuild @('pub', 'get')
    } finally {
        if ($stashedWinPackages -and (Test-Path $winPackagesStash)) {
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $winPackagesDir) | Out-Null
            Move-Item -Path $winPackagesStash -Destination $winPackagesDir -Force
        }
    }

    if (-not $SkipApk) {
        # 1) Per-ABI splits (smaller downloads)
        Write-Host "`n[build] Android per-ABI APKs (--split-per-abi)..." -ForegroundColor Cyan
        Invoke-FlutterBuild @(
            'build', 'apk', '--release', '--split-per-abi',
            '--obfuscate', "--split-debug-info=build/debug-info"
        )
        $splitMap = @{
            'app-arm64-v8a-release.apk'   = $arts.ApkArm64
            'app-armeabi-v7a-release.apk' = $arts.ApkArmeabi
            'app-x86_64-release.apk'      = $arts.ApkX64
        }
        foreach ($name in $splitMap.Keys) {
            $src = Join-Path $apkOut $name
            if (-not (Test-Path $src)) { throw "Missing $src" }
            if (-not $DryRun) {
                Copy-Item $src $splitMap[$name] -Force
                Write-Host "Wrote $($splitMap[$name])" -ForegroundColor Green
            }
        }

        # 2) Universal / fat (all ABIs in one file)
        Write-Host "`n[build] Android universal APK (all ABIs)..." -ForegroundColor Cyan
        Invoke-FlutterBuild @(
            'build', 'apk', '--release',
            '--obfuscate', "--split-debug-info=build/debug-info"
        )
        $fatSrc = Join-Path $apkOut 'app-release.apk'
        if (-not (Test-Path $fatSrc)) { throw "Missing $fatSrc" }
        if (-not $DryRun) {
            Copy-Item $fatSrc $arts.Apk -Force
            Write-Host "Wrote $($arts.Apk)" -ForegroundColor Green
        }
    }

    if (-not $SkipWindows) {
        Write-Host "`n[build] Windows Release..." -ForegroundColor Cyan
        Invoke-FlutterBuild @('build', 'windows', '--release')
        $winDir = Join-Path $Root 'build\windows\x64\runner\Release'
        if (-not (Test-Path (Join-Path $winDir 's1er.exe'))) { throw "Missing s1er.exe under $winDir" }
        if (-not $DryRun) {
            # 校验表情资产与 manifest.json 一致，避免打包缺图
            $emoticonDir = Join-Path $winDir 'data\flutter_assets\assets\emoticons'
            $manifestFile = Join-Path $emoticonDir 'manifest.json'
            if (-not (Test-Path $manifestFile)) {
                throw "Missing emoticon manifest under $emoticonDir"
            }
            $manifestRaw = [System.IO.File]::ReadAllText($manifestFile, [System.Text.UTF8Encoding]::new($false))
            $manifestObj = $manifestRaw | ConvertFrom-Json
            $missingEmoticons = @()
            foreach ($prop in $manifestObj.PSObject.Properties) {
                $rel = ([string]$prop.Value) -replace '^assets/emoticons/', '' -replace '/', '\'
                $target = Join-Path $emoticonDir $rel
                if (-not (Test-Path $target) -or (Get-Item $target).Length -eq 0) {
                    $missingEmoticons += $rel
                }
            }
            if ($missingEmoticons.Count -gt 0) {
                $sample = ($missingEmoticons | Select-Object -First 5) -join ', '
                throw "Windows build missing $($missingEmoticons.Count) emoticon asset(s): $sample"
            }
            Write-Host "Verified $($manifestObj.PSObject.Properties.Count) emoticon assets in Windows build" -ForegroundColor Green

            if (Test-Path $arts.Zip) { Remove-Item $arts.Zip -Force }
            Compress-Archive -Path (Join-Path $winDir '*') -DestinationPath $arts.Zip -Force
            Write-Host "Wrote $($arts.Zip)" -ForegroundColor Green
        }
    }

    Write-Host "`nBuild done. Artifacts stay local under dist\ - NO upload yet." -ForegroundColor Green
    Write-Host "Next: .\scripts\release.ps1 create   (then upload in browser)" -ForegroundColor Yellow
    Step-Status
}

function Get-ChangeLogSection([string]$Name) {
    # 抽取 CHANGELOG 的 "## [X.Y.Z]" 段，作为 Release 正文的「更新内容」
    # 显式按 UTF-8 读取（同 pubspec，避免 PS 5.1 按系统 ANSI 读坏中文）
    $content = [System.IO.File]::ReadAllText($Changelog, [System.Text.UTF8Encoding]::new($false))
    $escaped = [regex]::Escape("[$Name]")
    $m = [regex]::Match($content, "(?ms)^## ${escaped}[^\r\n]*\r?\n(.*?)(?=^## \[|\z)")
    # Match 失败时 Group.Value 为空串，与「段落存在但为空」合并为同一条报错
    $body = ''
    if ($m.Success) { $body = $m.Groups[1].Value.Trim() }
    if ([string]::IsNullOrWhiteSpace($body)) {
        throw "CHANGELOG.md 缺少 [$Name] 段或内容为空 - 先写更新内容（发版清单第 1 步），再执行 create"
    }
    # 分类标题转中文粗体小标题（### Added -> **新增**），其余 ### 标题降一级
    $labels = @{
        Added      = '新增'
        Changed    = '变更'
        Fixed      = '修复'
        Removed    = '移除'
        Deprecated = '废弃'
        Security   = '安全'
    }
    foreach ($key in $labels.Keys) {
        $body = $body -replace "(?m)^### $key[ \t]*\r?$", "**$($labels[$key])**"
    }
    return ($body -replace '(?m)^### ', '#### ').Trim()
}

function Write-NotesFile($v, $path) {
    $arts = Get-ArtifactPaths $v
    $updates = Get-ChangeLogSection $v.Name
    $body = @"
## S1er $($v.Name)

Build ``$($v.Label)``（关于页：``$($v.Name) ($($v.Build))``）

### 更新内容

$updates

### 下哪个包？（Android）

应用内「立即更新」会按设备 ABI 自动选分架构包；下表面向**浏览器手动下载**。

| 文件 | 选谁 |
|:---|:---|
| ``$(Split-Path $arts.ApkArm64 -Leaf)`` | 近 5 年大多数真机（arm64） |
| ``$(Split-Path $arts.ApkArmeabi -Leaf)`` | 较老的 32 位 ARM 机 |
| ``$(Split-Path $arts.ApkX64 -Leaf)`` | 模拟器 / 少数 x86 平板 |
| ``$(Split-Path $arts.Apk -Leaf)`` | **不确定就下这个**（universal，含全部架构，体积最大） |

装错架构会提示解析包失败或无法安装，换对应 ABI 或改下 universal 即可。

### 其它

- Windows：``$(Split-Path $arts.Zip -Leaf)``（解压后运行 ``s1er.exe``）

第三方 Stage1st 客户端；详见 CHANGELOG / README。
"@
    if ($DryRun) {
        Write-Host "[dry-run] notes -> $path" -ForegroundColor Yellow
        return
    }
    # UTF-8 without BOM for gh
    [System.IO.File]::WriteAllText($path, $body, [System.Text.UTF8Encoding]::new($false))
}

function Step-Create {
    $v = Get-PubspecVersion
    $arts = Get-ArtifactPaths $v
    New-Item -ItemType Directory -Force -Path $Dist | Out-Null
    Write-NotesFile $v $arts.Notes

    if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
        throw 'gh CLI not found. Install GitHub CLI or create the Release manually on github.com'
    }

    # PS 5.1 下 $ErrorActionPreference='Stop' 会把原生命令写入 stderr 当作 terminating error
    # （如 "release not found"），需临时降级后靠 $LASTEXITCODE 判断 release 是否已存在
    $oldEAP = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $null = & gh release view $v.Tag 2>$null
    $releaseExists = ($LASTEXITCODE -eq 0)
    $ErrorActionPreference = $oldEAP
    if ($releaseExists) {
        Write-Host "Release $($v.Tag) already exists." -ForegroundColor Yellow
    } else {
        Write-Host "Creating Release $($v.Tag) (notes only, no assets)..." -ForegroundColor Cyan
        if (-not $DryRun) {
            gh release create $v.Tag --title "S1er $($v.Name)" --notes-file $arts.Notes --latest
            if ($LASTEXITCODE -ne 0) { throw "gh release create failed ($LASTEXITCODE)" }
        }
    }

    $url = "https://github.com/$RepoSlug/releases/tag/$($v.Tag)"
    Write-Host "`nOpen this page and attach files from dist\ (browser upload is often faster):" -ForegroundColor Green
    Write-Host "  $url"
    foreach ($p in @(Get-AndroidArtifactList $arts) + @($arts.Zip)) {
        if (Test-Path $p) { Write-Host "  - $p" }
    }
    if (-not $DryRun) {
        Start-Process $url
        if (Test-Path $Dist) { Start-Process explorer.exe $Dist }
    }
    Write-Host "`nAfter assets are up: .\scripts\release.ps1 manifest" -ForegroundColor Yellow
}

function Step-Upload {
    $v = Get-PubspecVersion
    $arts = Get-ArtifactPaths $v
    $files = @()
    foreach ($p in @(Get-AndroidArtifactList $arts) + @($arts.Zip)) {
        if (Test-Path $p) { $files += $p }
    }
    if ($files.Count -eq 0) { throw 'No dist artifacts. Run: .\scripts\release.ps1 build' }

    Write-Host "CLI upload can be VERY slow (several APKs). Prefer browser after 'create'." -ForegroundColor Yellow
    Write-Host "Uploading $($files.Count) file(s)..." -ForegroundColor Cyan
    if ($DryRun) { return }

    # Ensure release exists (same EAP guard as Step-Create)
    $oldEAP = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $null = & gh release view $v.Tag 2>$null
    $releaseExists = ($LASTEXITCODE -eq 0)
    $ErrorActionPreference = $oldEAP
    if (-not $releaseExists) {
        Step-Create
    }
    foreach ($f in $files) {
        Write-Host "-> $(Split-Path $f -Leaf) ..." -ForegroundColor DarkCyan
        gh release upload $v.Tag $f --clobber
        if ($LASTEXITCODE -ne 0) { throw "upload failed for $f ($LASTEXITCODE)" }
        Write-Host "   OK" -ForegroundColor Green
    }
    Write-Host "Upload finished. Next: .\scripts\release.ps1 manifest" -ForegroundColor Green
}

function Get-GithubReleaseAssetUrl([string]$Tag, [string]$FileName) {
    return "https://github.com/$RepoSlug/releases/download/$Tag/$([uri]::EscapeDataString($FileName))"
}

function Assert-ManifestAndroidChannels($channels) {
    $required = @(
        'androidApk',
        'androidArm64V8aApk',
        'androidArmeabiV7aApk',
        'androidX8664Apk'
    )
    foreach ($key in $required) {
        $value = $channels.$key
        if ([string]::IsNullOrWhiteSpace($value)) {
            throw "latest.json channels.$key is missing or empty after manifest step"
        }
        if ($value -notmatch '^https://github\.com/') {
            throw "latest.json channels.$key must be a github.com https URL"
        }
    }
}

function Step-Manifest {
    $v = Get-PubspecVersion
    if (-not (Test-Path $Manifest)) { throw "Missing $Manifest" }

    $apkUniversalFile = "s1er-$($v.Label)-android-universal.apk"
    $apkArm64File = "s1er-$($v.Label)-android-arm64-v8a.apk"
    $apkArmeabiFile = "s1er-$($v.Label)-android-armeabi-v7a.apk"
    $apkX64File = "s1er-$($v.Label)-android-x86_64.apk"
    $zipFile = "s1er-$($v.Label)-windows-x64.zip"

    $baseUrl = "https://github.com/$RepoSlug/releases/download/$($v.Tag)"
    $apkUrl = "$baseUrl/$([uri]::EscapeDataString($apkUniversalFile))"
    $apkArm64Url = "$baseUrl/$([uri]::EscapeDataString($apkArm64File))"
    $apkArmeabiUrl = "$baseUrl/$([uri]::EscapeDataString($apkArmeabiFile))"
    $apkX64Url = "$baseUrl/$([uri]::EscapeDataString($apkX64File))"
    $zipUrl = "$baseUrl/$([uri]::EscapeDataString($zipFile))"
    $today = Get-Date -Format 'yyyy-MM-dd'

    $json = [System.IO.File]::ReadAllText($Manifest, [System.Text.UTF8Encoding]::new($false)) | ConvertFrom-Json
    $nameChanged = $json.latest -ne $v.Name
    $json.latest = $v.Name
    $json.publishedAt = $today
    if ($nameChanged -or [string]::IsNullOrWhiteSpace($json.notes) -or $json.notes -eq 'Beta') {
        $resolvedNotes = $null
        $whatsNewPath = Join-Path $Root 'assets\changelog\whats_new.json'
        if (Test-Path $whatsNewPath) {
            try {
                $wn = [System.IO.File]::ReadAllText($whatsNewPath, [System.Text.UTF8Encoding]::new($false)) | ConvertFrom-Json
                $entry = $wn.entries | Where-Object { $_.version -eq $v.Name } | Select-Object -First 1
                if ($entry -and $entry.highlights -and $entry.highlights.Count -gt 0) {
                    $resolvedNotes = ($entry.highlights | ForEach-Object { "- $_" }) -join "`n"
                }
            } catch {}
        }
        if ([string]::IsNullOrWhiteSpace($resolvedNotes)) {
            $clNotes = Get-ChangeLogSection $v.Name
            if (-not [string]::IsNullOrWhiteSpace($clNotes) -and $clNotes -notmatch '^_No changelog entry') {
                $resolvedNotes = $clNotes
            }
        }
        $json.notes = if (-not [string]::IsNullOrWhiteSpace($resolvedNotes)) { $resolvedNotes } else { 'Beta' }
    }
    $json.channels.github = "https://github.com/$RepoSlug/releases/latest"
    $json.channels.androidApk = $apkUrl
    $json.channels.androidArm64V8aApk = $apkArm64Url
    $json.channels.androidArmeabiV7aApk = $apkArmeabiUrl
    $json.channels.androidX8664Apk = $apkX64Url
    $json.channels.windows = $zipUrl
    # Preserve netdisk fields if already set (manual); ensure keys exist.
    if (-not ($json.channels.PSObject.Properties.Name -contains 'androidNetdisk')) {
        $json.channels | Add-Member -NotePropertyName androidNetdisk -NotePropertyValue $null
    }
    if (-not ($json.channels.PSObject.Properties.Name -contains 'netdiskHint')) {
        $json.channels | Add-Member -NotePropertyName netdiskHint -NotePropertyValue $null
    }

    $out = $json | ConvertTo-Json -Depth 6
    if ($DryRun) {
        Write-Host "[dry-run] latest.json would become:`n$out" -ForegroundColor Yellow
        return
    }
    # Prefer stable 2-space JSON without BOM
    $utf8 = New-Object System.Text.UTF8Encoding $false
    [System.IO.File]::WriteAllText($Manifest, ($out.Trim() + "`n"), $utf8)

    $written = [System.IO.File]::ReadAllText($Manifest, [System.Text.UTF8Encoding]::new($false)) | ConvertFrom-Json
    Assert-ManifestAndroidChannels $written.channels

    Write-Host "Updated $Manifest" -ForegroundColor Green
    Write-Host "  latest=$($v.Name)  androidApk=universal  androidArm64V8aApk=arm64-v8a  androidArmeabiV7aApk=armeabi-v7a  androidX8664Apk=x86_64"
    if ($nameChanged) {
        Write-Host "Name changed vs previous latest.json - commit pubspec.yaml + latest.json to main." -ForegroundColor Yellow
    } else {
        Write-Host "Name unchanged - committing latest.json is optional (direct links only)." -ForegroundColor DarkGray
    }
}

function Step-Open {
    $v = Get-PubspecVersion
    $url = "https://github.com/$RepoSlug/releases/tag/$($v.Tag)"
    Write-Host $url
    if (-not $DryRun) { Start-Process $url }
}

switch ($Step) {
    'help' { Show-Help }
    'status' { Step-Status }
    'bump-build' { Step-BumpBuild }
    'bump-name' { Step-BumpName }
    'build' { Step-Build }
    'create' { Step-Create }
    'upload' { Step-Upload }
    'manifest' { Step-Manifest }
    'open' { Step-Open }
}
