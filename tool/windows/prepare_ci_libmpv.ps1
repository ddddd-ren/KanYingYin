[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)]
  [ValidateNotNullOrEmpty()]
  [string]$TemporaryWorkspace,

  [string]$DestinationDirectory,

  [string]$CachedInstallerPath,

  [string]$CachedUnpackerArchivePath,

  [string]$CachedUnpackerPath
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)

$bundleId = '20260730-ad59ff1b4-ffmpeg8.1.2-r2'
$manifestName = 'kanyingyin-libmpv-manifest.json'
$expectedFileCount = 121
$installerUrl = 'https://github.com/ddddd-ren/KanYingYin/releases/download/v1.0.20/KanYingYin-1.0.20.exe'
$expectedInstallerSha256 =
  'B5C7665F8C7B653ED3D19A83982F5908ECBB0643A3F997F2AE9C92B2DD4FC819'
# 使用官方仓库的固定提交，ZIP 和实际执行文件分别核验。
$unpackerArchiveUrl = 'https://raw.githubusercontent.com/jrathlev/InnoUnpacker-Windows-GUI/d8153a2aa54fb5e641b2deeaeb5b54858f971f95/innounp-2/bin/innounp-2.zip'
$expectedUnpackerArchiveSha256 =
  '7218A4C6EC5EF1E7EB0AB828F9788FA9BE658119385C23CAD865AA07CCD6084C'
$expectedUnpackerSha256 =
  '1D7EC88C52D17AA3C4877CAFE10FA281E113906111C9CAB6B85C0D80A5B2984F'
$expectedManifestSha256 =
  '8516082E55E104CF0EED972D8D4B11AE07879C157EE872BB15EBB9D14F76E50B'
$expectedLibmpvSha256 =
  '6CC4EAA6E60128A4C61E7F1BF6FE79FD4BC40A2A4DDF9CBDEB3363C520599BBF'

function Assert-PathWithinWorkspace {
  param(
    [Parameter(Mandatory = $true)][string]$Candidate,
    [Parameter(Mandatory = $true)][string]$WorkspaceRoot
  )
  $separator = [System.IO.Path]::DirectorySeparatorChar
  $workspacePrefix = [System.IO.Path]::GetFullPath($WorkspaceRoot).
    TrimEnd('\', '/') + $separator
  $resolvedCandidate = [System.IO.Path]::GetFullPath($Candidate).TrimEnd('\', '/')
  foreach ($segment in $resolvedCandidate.Split([char[]]@('\', '/'))) {
    if ($segment.TrimEnd(' ', '.') -cne $segment) {
      throw "路径包含有歧义的尾随空格或句点 $resolvedCandidate"
    }
  }
  if (-not $resolvedCandidate.StartsWith(
      $workspacePrefix,
      [System.StringComparison]::OrdinalIgnoreCase
    )) {
    throw "路径超出指定临时工作区 $resolvedCandidate"
  }
}

function Assert-NoReparsePoint {
  param([Parameter(Mandatory = $true)][string]$Path)
  $currentPath = [System.IO.Path]::GetFullPath($Path)
  while (-not [string]::IsNullOrEmpty($currentPath)) {
    if (Test-Path -LiteralPath $currentPath) {
      $item = Get-Item -LiteralPath $currentPath -Force
      if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw "不允许通过链接或联接目录写入组件 $currentPath"
      }
    }
    $parent = [System.IO.Directory]::GetParent($currentPath)
    if ($null -eq $parent) { break }
    $currentPath = $parent.FullName
  }
}

function Assert-FileSha256 {
  param(
    [Parameter(Mandatory = $true)][string]$Path,
    [Parameter(Mandatory = $true)][string]$ExpectedSha256
  )
  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
    throw "缺少待校验文件 $Path"
  }
  Assert-NoReparsePoint -Path $Path
  $actualSha256 = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
  if ($actualSha256 -ne $ExpectedSha256) {
    throw "SHA-256 校验失败 $Path"
  }
}

function Assert-SafeDllName {
  param([Parameter(Mandatory = $true)][string]$Name)
  $excludedApplicationDllNames = @(
    'dartjni.dll',
    'flutter_windows.dll',
    'WebView2Loader.dll'
  )
  if ($Name -notmatch '\A[A-Za-z0-9][A-Za-z0-9._+-]*\.dll\z' -or
      [System.IO.Path]::GetFileName($Name) -cne $Name -or
      $Name -match '\A(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])\.' -or
      $Name -match '_plugin\.dll$' -or
      $Name -in $excludedApplicationDllNames) {
    throw "组件清单包含不允许的 DLL 名称 $Name"
  }
}

function Get-ValidatedBundleManifest {
  param(
    [Parameter(Mandatory = $true)][string]$RootDirectory,
    [switch]$RequireExactFileSet
  )
  if (-not (Test-Path -LiteralPath $RootDirectory -PathType Container)) {
    throw "组件目录不存在 $RootDirectory"
  }
  Assert-NoReparsePoint -Path $RootDirectory
  $manifestPath = Join-Path $RootDirectory $manifestName
  Assert-FileSha256 -Path $manifestPath `
    -ExpectedSha256 $expectedManifestSha256
  $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 |
    ConvertFrom-Json
  if ($manifest.bundleId -cne $bundleId -or
      $manifest.libmpvSha256 -ne $expectedLibmpvSha256 -or
      @($manifest.files).Count -ne $expectedFileCount) {
    throw '组件清单版本、libmpv 摘要或 DLL 数量不匹配'
  }

  $allowedNames = [System.Collections.Generic.HashSet[string]]::new(
    [System.StringComparer]::OrdinalIgnoreCase
  )
  foreach ($entry in $manifest.files) {
    if ($entry.name -isnot [string] -or $entry.sha256 -isnot [string]) {
      throw '组件清单的 DLL 名称或摘要类型无效'
    }
    Assert-SafeDllName -Name $entry.name
    if (-not $allowedNames.Add($entry.name) -or
        $entry.sha256 -notmatch '\A[A-Fa-f0-9]{64}\z') {
      throw '组件清单包含重复名称或无效摘要'
    }
    $dllPath = Join-Path $RootDirectory $entry.name
    Assert-PathWithinWorkspace -Candidate $dllPath -WorkspaceRoot $RootDirectory
    Assert-FileSha256 -Path $dllPath -ExpectedSha256 $entry.sha256
  }
  foreach ($requiredDllName in @(
      'libmpv-2.dll',
      'avcodec-62.dll',
      'avformat-62.dll',
      'avutil-60.dll',
      'swresample-6.dll',
      'swscale-9.dll'
    )) {
    if (-not $allowedNames.Contains($requiredDllName)) {
      throw "组件清单缺少必要运行库 $requiredDllName"
    }
  }
  Assert-FileSha256 -Path (Join-Path $RootDirectory 'libmpv-2.dll') `
    -ExpectedSha256 $expectedLibmpvSha256

  if ($RequireExactFileSet) {
    [void]$allowedNames.Add($manifestName)
    $actualFiles = @(Get-ChildItem -LiteralPath $RootDirectory -Force)
    if ($actualFiles.Count -ne $allowedNames.Count) {
      throw '目标目录包含清单之外的文件，拒绝复用'
    }
    foreach ($actualFile in $actualFiles) {
      if ($actualFile.PSIsContainer -or
          -not $allowedNames.Contains($actualFile.Name)) {
        throw "目标目录包含清单之外的文件 $($actualFile.Name)"
      }
    }
  }
  return $manifest
}

function Get-VerifiedInputFile {
  param(
    [string]$CachedPath,
    [Parameter(Mandatory = $true)][string]$DownloadUrl,
    [Parameter(Mandatory = $true)][string]$DownloadPath,
    [Parameter(Mandatory = $true)][string]$ExpectedSha256
  )
  if ([string]::IsNullOrWhiteSpace($CachedPath)) {
    Assert-PathWithinWorkspace -Candidate $DownloadPath `
      -WorkspaceRoot $workspaceRoot
    Assert-NoReparsePoint -Path $DownloadPath
    Invoke-WebRequest -Uri $DownloadUrl -OutFile $DownloadPath
    $inputPath = $DownloadPath
  } else {
    $inputPath = [System.IO.Path]::GetFullPath($CachedPath)
  }
  Assert-FileSha256 -Path $inputPath -ExpectedSha256 $ExpectedSha256
  return $inputPath
}

if (-not [System.IO.Path]::IsPathFullyQualified($TemporaryWorkspace)) {
  throw '临时工作区必须使用绝对路径'
}
$workspaceRoot = [System.IO.Path]::GetFullPath($TemporaryWorkspace)
if (-not (Test-Path -LiteralPath $workspaceRoot -PathType Container) -or
    $workspaceRoot.TrimEnd('\', '/') -eq
      [System.IO.Path]::GetPathRoot($workspaceRoot).TrimEnd('\', '/')) {
  throw '临时工作区必须是已经存在的非根目录'
}
Assert-NoReparsePoint -Path $workspaceRoot
if ([string]::IsNullOrWhiteSpace($DestinationDirectory)) {
  $DestinationDirectory = Join-Path $workspaceRoot "kanyingyin-libmpv/$bundleId"
}
if (-not [System.IO.Path]::IsPathFullyQualified($DestinationDirectory)) {
  throw '目标组件目录必须使用绝对路径'
}
$destinationRoot = [System.IO.Path]::GetFullPath($DestinationDirectory)
Assert-PathWithinWorkspace -Candidate $destinationRoot `
  -WorkspaceRoot $workspaceRoot
Assert-NoReparsePoint -Path $destinationRoot
if (-not [string]::IsNullOrWhiteSpace($CachedUnpackerPath) -and
    -not [string]::IsNullOrWhiteSpace($CachedUnpackerArchivePath)) {
  throw '解包器 EXE 与 ZIP 缓存只能指定其中一项'
}

# 现有目录必须完整复验。无效目录保持原样，由调用方另选临时目录。
if (Test-Path -LiteralPath $destinationRoot) {
  $null = Get-ValidatedBundleManifest -RootDirectory $destinationRoot `
    -RequireExactFileSet
  Write-Output "已复验并复用 Windows 播放器组件 $destinationRoot"
  return
}

$workRoot = Join-Path $workspaceRoot (
  "kanyingyin-ci-libmpv-$([Guid]::NewGuid().ToString('N'))"
)
Assert-PathWithinWorkspace -Candidate $workRoot -WorkspaceRoot $workspaceRoot
Assert-NoReparsePoint -Path $workRoot
New-Item -ItemType Directory -Path $workRoot | Out-Null
$installerPath = Get-VerifiedInputFile -CachedPath $CachedInstallerPath `
  -DownloadUrl $installerUrl `
  -DownloadPath (Join-Path $workRoot 'KanYingYin-1.0.20.exe') `
  -ExpectedSha256 $expectedInstallerSha256

$toolRoot = Join-Path $workRoot 'unpacker'
New-Item -ItemType Directory -Path $toolRoot | Out-Null
$unpackerPath = Join-Path $toolRoot 'innounp.exe'
if (-not [string]::IsNullOrWhiteSpace($CachedUnpackerPath)) {
  $cachedExecutable = [System.IO.Path]::GetFullPath($CachedUnpackerPath)
  Assert-FileSha256 -Path $cachedExecutable `
    -ExpectedSha256 $expectedUnpackerSha256
  Copy-Item -LiteralPath $cachedExecutable -Destination $unpackerPath
} else {
  $archivePath = Get-VerifiedInputFile `
    -CachedPath $CachedUnpackerArchivePath `
    -DownloadUrl $unpackerArchiveUrl `
    -DownloadPath (Join-Path $workRoot 'innounp-2.67.7.zip') `
    -ExpectedSha256 $expectedUnpackerArchiveSha256
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  $archive = [System.IO.Compression.ZipFile]::OpenRead($archivePath)
  try {
    # 仅取固定名称的 EXE，不将 ZIP 中的其他条目写入文件系统。
    $executables = @($archive.Entries | Where-Object {
        $_.FullName -ceq 'innounp.exe'
      })
    if ($executables.Count -ne 1) {
      throw '官方解包器 ZIP 中必须恰好包含一个根目录 innounp.exe'
    }
    [System.IO.Compression.ZipFileExtensions]::ExtractToFile(
      $executables[0], $unpackerPath, $false
    )
  } finally {
    $archive.Dispose()
  }
}
Assert-FileSha256 -Path $unpackerPath -ExpectedSha256 $expectedUnpackerSha256

$extractionRoot = Join-Path $workRoot 'extracted'
Assert-PathWithinWorkspace -Candidate $extractionRoot `
  -WorkspaceRoot $workspaceRoot
$extractionLog = Join-Path $workRoot 'innounp-extraction.log'
Push-Location $toolRoot
try {
  # 仅解包应用根目录 DLL 和组件清单，不运行安装程序。
  & $unpackerPath '-x' "-d$extractionRoot" $installerPath `
    '{app}\*.dll' "{app}\$manifestName" *> $extractionLog
  if ($LASTEXITCODE -ne 0) {
    throw "官方解包器执行失败，退出码 $LASTEXITCODE，日志 $extractionLog"
  }
} finally {
  Pop-Location
}
$sourceRoot = Join-Path $extractionRoot '{app}'
$manifest = Get-ValidatedBundleManifest -RootDirectory $sourceRoot
$stagingRoot = Join-Path $workRoot 'verified-bundle'
New-Item -ItemType Directory -Path $stagingRoot | Out-Null
foreach ($entry in $manifest.files) {
  $sourceFile = Join-Path $sourceRoot $entry.name
  $destinationFile = Join-Path $stagingRoot $entry.name
  Copy-Item -LiteralPath $sourceFile -Destination $destinationFile
}
Copy-Item -LiteralPath (Join-Path $sourceRoot $manifestName) `
  -Destination (Join-Path $stagingRoot $manifestName)
$null = Get-ValidatedBundleManifest -RootDirectory $stagingRoot `
  -RequireExactFileSet

$destinationParent = Split-Path -Parent $destinationRoot
Assert-NoReparsePoint -Path $destinationParent
[System.IO.Directory]::CreateDirectory($destinationParent) | Out-Null
Assert-NoReparsePoint -Path $destinationRoot
if (Test-Path -LiteralPath $destinationRoot) {
  throw "目标组件目录在准备期间已经出现，拒绝覆盖 $destinationRoot"
}
# Directory.Move 在目标已存在时失败，避免并发任务合并或覆盖目录。
[System.IO.Directory]::Move($stagingRoot, $destinationRoot)
$null = Get-ValidatedBundleManifest -RootDirectory $destinationRoot `
  -RequireExactFileSet
Write-Output "已准备 Windows 播放器组件 $destinationRoot"
Write-Output "组件 DLL 数量 $expectedFileCount"
Write-Output "libmpv SHA-256 $expectedLibmpvSha256"
Write-Output "解包审计目录 $workRoot"
