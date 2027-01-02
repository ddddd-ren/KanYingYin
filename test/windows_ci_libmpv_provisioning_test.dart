import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  late String provisioner;

  setUpAll(() {
    provisioner = File(
      'tool/windows/prepare_ci_libmpv.ps1',
    ).readAsStringSync(encoding: utf8);
  });

  test('CI 组件来源与安装程序、解包器、清单和 libmpv 摘要全部固定', () {
    for (final expected in <String>[
      'https://github.com/ddddd-ren/KanYingYin/releases/download/v1.0.20/KanYingYin-1.0.20.exe',
      'B5C7665F8C7B653ED3D19A83982F5908ECBB0643A3F997F2AE9C92B2DD4FC819',
      'https://raw.githubusercontent.com/jrathlev/InnoUnpacker-Windows-GUI/d8153a2aa54fb5e641b2deeaeb5b54858f971f95/innounp-2/bin/innounp-2.zip',
      '7218A4C6EC5EF1E7EB0AB828F9788FA9BE658119385C23CAD865AA07CCD6084C',
      '1D7EC88C52D17AA3C4877CAFE10FA281E113906111C9CAB6B85C0D80A5B2984F',
      '8516082E55E104CF0EED972D8D4B11AE07879C157EE872BB15EBB9D14F76E50B',
      '6CC4EAA6E60128A4C61E7F1BF6FE79FD4BC40A2A4DDF9CBDEB3363C520599BBF',
      '20260730-ad59ff1b4-ffmpeg8.1.2-r2',
      r'$expectedFileCount = 121',
    ]) {
      expect(provisioner, contains(expected));
    }
    expect(provisioner, isNot(contains('/releases/latest/')));
    expect(provisioner, contains('Get-FileHash -LiteralPath'));
    expect(provisioner, contains('-Algorithm SHA256'));
    expect(
      provisioner.indexOf(
        r'Assert-FileSha256 -Path $unpackerPath -ExpectedSha256 $expectedUnpackerSha256',
      ),
      lessThan(provisioner.indexOf(r'& $unpackerPath')),
    );
    expect(
      provisioner.indexOf(
        r'Assert-FileSha256 -Path $manifestPath',
      ),
      lessThan(provisioner.indexOf('ConvertFrom-Json')),
    );
  });

  test('CI 脚本支持三种缓存输入并分别校验后使用', () {
    for (final parameter in <String>[
      'CachedInstallerPath',
      'CachedUnpackerArchivePath',
      'CachedUnpackerPath',
    ]) {
      expect(provisioner, contains('[string]\$$parameter'));
    }
    expect(
      provisioner,
      contains(r'-ExpectedSha256 $expectedInstallerSha256'),
    );
    expect(
      provisioner,
      contains(r'-ExpectedSha256 $expectedUnpackerArchiveSha256'),
    );
    expect(provisioner, contains(r'Assert-FileSha256 -Path $cachedExecutable'));
    expect(provisioner, contains(r"$_.FullName -ceq 'innounp.exe'"));
    expect(provisioner, contains('ZipFileExtensions]::ExtractToFile'));
    expect(provisioner, isNot(contains('Expand-Archive')));
  });

  test('CI 组件仅逐项复制清单 DLL 和清单，不携带旧应用运行库', () {
    final copyStart = provisioner.lastIndexOf(
      r'foreach ($entry in $manifest.files)',
    );
    final copyEnd = provisioner.indexOf(
      r'$null = Get-ValidatedBundleManifest -RootDirectory $stagingRoot',
      copyStart,
    );
    expect(copyStart, greaterThanOrEqualTo(0));
    expect(copyEnd, greaterThan(copyStart));
    final copyBlock = provisioner.substring(copyStart, copyEnd);
    expect(copyBlock, contains(r'Join-Path $sourceRoot $entry.name'));
    expect(copyBlock, contains(r'Join-Path $stagingRoot $entry.name'));
    expect(
      copyBlock,
      contains(
        r'Copy-Item -LiteralPath $sourceFile -Destination $destinationFile',
      ),
    );
    expect(copyBlock, contains(r'Join-Path $sourceRoot $manifestName'));
    expect(copyBlock, isNot(contains('Get-ChildItem')));
    expect(copyBlock, isNot(contains('-Recurse')));
    expect(copyBlock, isNot(contains('-Force')));
    for (final forbidden in <String>[
      'dartjni.dll',
      'flutter_windows.dll',
      'WebView2Loader.dll',
      r"'_plugin\.dll$'",
    ]) {
      expect(provisioner, contains(forbidden));
    }
    expect(provisioner, contains('StringComparer]::OrdinalIgnoreCase'));
    expect(provisioner, contains(r'$allowedNames.Add($entry.name)'));
    expect(provisioner, contains(r'-ExpectedSha256 $entry.sha256'));
    expect(provisioner, contains(r'$manifest.bundleId -cne $bundleId'));
  });

  test('现有目标须完整复验，准备过程不覆盖、不安装且不删除目录', () {
    final existingTargetCheck = provisioner.indexOf(
      r'if (Test-Path -LiteralPath $destinationRoot)',
    );
    final inputDownload = provisioner.indexOf(
      r'$installerPath = Get-VerifiedInputFile',
    );
    expect(existingTargetCheck, greaterThanOrEqualTo(0));
    expect(existingTargetCheck, lessThan(inputDownload));
    expect(
      provisioner.substring(existingTargetCheck, inputDownload),
      contains('-RequireExactFileSet'),
    );
    expect(
        provisioner, contains(r'$actualFiles.Count -ne $allowedNames.Count'));
    expect(provisioner, contains(r'$actualFile.PSIsContainer'));
    expect(provisioner, contains('FileAttributes]::ReparsePoint'));
    expect(
      provisioner,
      contains(r'[System.IO.Directory]::Move($stagingRoot, $destinationRoot)'),
    );
    for (final forbidden in <String>[
      'Remove-Item',
      '-Recurse',
      'Start-Process',
      r'& $installerPath',
      'SetEnvironmentVariable',
      r'$env:PATH =',
      '/VERYSILENT',
    ]) {
      expect(provisioner, isNot(contains(forbidden)));
    }
  });

  test(
    'CI PowerShell 语法有效且 DLL 名称拒绝路径分隔符与应用运行库',
    () {
      final result = _runProvisionerFunctions(r'''
foreach ($name in @('libmpv-2.dll', 'libstdc++-6.dll', 'libLerc.dll')) {
  Assert-SafeDllName -Name $name
}
foreach ($name in @(
  '../outside.dll', '..\outside.dll', 'child/file.dll', 'child\file.dll',
  'C:\outside.dll', 'C:outside.dll', '\\server\file.dll', 'bad.dll:stream',
  'bad.dll ', 'bad.dll.', 'bad.exe', 'CON.dll', 'lpt1.dll',
  'flutter_windows.dll', 'FLUTTER_WINDOWS.DLL', 'dartjni.dll',
  'WebView2Loader.dll', 'video_plugin.dll', 'VIDEO_PLUGIN.DLL'
)) {
  $rejected = $false
  try { Assert-SafeDllName -Name $name } catch { $rejected = $true }
  if (-not $rejected) { throw "Unsafe DLL name accepted $name" }
}
Write-Output 'DLL_NAME_GUARDS_PASSED'
''');
      expect(result.exitCode, 0, reason: _resultText(result));
      expect(result.stdout, contains('DLL_NAME_GUARDS_PASSED'));
    },
    skip: !Platform.isWindows,
  );

  test(
    'CI 路径检查拒绝目标等于工作区、前缀同名目录及规范化后越界',
    () {
      final result = _runProvisionerFunctions(r'''
$workspace = Join-Path ([System.IO.Path]::GetTempPath()) 'libmpv-test-workspace'
Assert-PathWithinWorkspace -Candidate (Join-Path $workspace 'bundle') `
  -WorkspaceRoot $workspace
foreach ($candidate in @(
  $workspace,
  "$workspace\",
  "$workspace-sibling\bundle",
  (Join-Path $workspace '..\outside'),
  (Join-Path $workspace 'inside\..\..\outside'),
  (Join-Path $workspace '.. \outside'),
  (Join-Path $workspace '.. .\outside')
)) {
  $rejected = $false
  try {
    Assert-PathWithinWorkspace -Candidate $candidate -WorkspaceRoot $workspace
  } catch { $rejected = $true }
  if (-not $rejected) { throw "Outside path accepted $candidate" }
}
Write-Output 'WORKSPACE_GUARDS_PASSED'
''');
      expect(result.exitCode, 0, reason: _resultText(result));
      expect(result.stdout, contains('WORKSPACE_GUARDS_PASSED'));
    },
    skip: !Platform.isWindows,
  );

  test('Release 工作流在测试后、构建前准备组件并使用临时环境变量', () {
    final workflow = File(
      '.github/workflows/release.yaml',
    ).readAsStringSync(encoding: utf8);
    final testStep = workflow.indexOf('- name: Flutter 测试');
    final preparation = workflow.indexOf('- name: 准备已验证的 Windows 播放器组件');
    final buildStep = workflow.indexOf('- name: 构建 Windows Release');
    expect(testStep, greaterThanOrEqualTo(0));
    expect(preparation, greaterThan(testStep));
    expect(buildStep, greaterThan(preparation));
    final preparationBlock = workflow.substring(preparation, buildStep);
    expect(preparationBlock, contains('shell: pwsh'));
    expect(
      preparationBlock,
      contains(r'& .\tool\windows\prepare_ci_libmpv.ps1'),
    );
    expect(
      preparationBlock,
      contains(r'-TemporaryWorkspace $env:RUNNER_TEMP'),
    );
    expect(
      preparationBlock,
      contains(r'-DestinationDirectory $componentRoot'),
    );
    expect(
      preparationBlock,
      contains(
        r'Join-Path $env:RUNNER_TEMP '
        "'kanyingyin-libmpv/20260730-ad59ff1b4-ffmpeg8.1.2-r2'",
      ),
    );
    expect(
      preparationBlock,
      contains(
        r'"KANYINGYIN_WINDOWS_LIBMPV_ROOT=$componentRoot" >> $env:GITHUB_ENV',
      ),
    );
    expect(
      preparationBlock.indexOf('prepare_ci_libmpv.ps1'),
      lessThan(preparationBlock.indexOf('>> \$env:GITHUB_ENV')),
    );
    expect(preparationBlock, isNot(contains('USERPROFILE')));
    expect(preparationBlock, isNot(contains('SetEnvironmentVariable')));
  });
}

ProcessResult _runProvisionerFunctions(String assertions) => Process.runSync(
      'pwsh.exe',
      <String>[
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        r'''
$ErrorActionPreference = 'Stop'
$utf8Encoding = [System.Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = $utf8Encoding
$OutputEncoding = $utf8Encoding
$tokens = $null
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile(
  (Resolve-Path -LiteralPath 'tool/windows/prepare_ci_libmpv.ps1').Path,
  [ref]$tokens,
  [ref]$errors
)
if ($errors.Count -gt 0) { throw ($errors.Message -join "`n") }
$functions = $ast.FindAll({
  param($node)
  $node -is [System.Management.Automation.Language.FunctionDefinitionAst]
}, $false)
. ([scriptblock]::Create(($functions.Extent.Text -join "`n")))
''' +
            assertions,
      ],
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );

String _resultText(ProcessResult result) =>
    '${result.stdout}\n${result.stderr}';
