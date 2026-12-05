# 构建 Windows 版并打包为可上传 Partner Center 的 .msix。
#
# Windows 只发布 Microsoft Store 版（lib/platform_support.dart 的 isMicrosoftStoreBuild 等同 Platform.isWindows）：
#   - 应用内只提示有新版本，不跳转下载；只使用随包安装的 adb / fastboot，
#     adb 服务使用独立端口 15037，App 退出时由 windows/runner/main.cpp 关闭
#   - 打包：msix（配置见 pubspec.yaml 的 msix_config，store: true，由微软商店签名）
#
# 用法（在仓库根目录）：
#   powershell -ExecutionPolicy Bypass -File windows/scripts/build_msix.ps1
#   powershell -ExecutionPolicy Bypass -File windows/scripts/build_msix.ps1 -Flutter D:\path\to\flutter\bin\flutter.bat
# 产物：build/windows/msix/WearBox.msix
param(
  [string]$Flutter = (Join-Path $env:USERPROFILE 'fvm\versions\3.47.8\bin\flutter.bat')
)
$ErrorActionPreference = 'Stop'

$Root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
Set-Location $Root

if (-not (Test-Path $Flutter)) {
  throw "Flutter not found at $Flutter (pass -Flutter <path to flutter.bat>)"
}
# 用同一 SDK 的 dart 运行 msix，msix 会据此找到同目录的 flutter 执行 flutter build windows
$Dart = Join-Path (Split-Path $Flutter) 'dart.bat'

if (Select-String -Path (Join-Path $Root 'pubspec.yaml') -Pattern 'TODO' -SimpleMatch -Quiet) {
  throw 'Fill in msix_config (identity_name / publisher / publisher_display_name) in pubspec.yaml from Partner Center first'
}

& (Join-Path $PSScriptRoot 'bundle_platform_tools.ps1')
if ($LASTEXITCODE) { exit $LASTEXITCODE }

& $Flutter pub get
if ($LASTEXITCODE) { exit $LASTEXITCODE }

# msix 会把整个 Release 目录打进包，先清空，避免旧版 exe、发布用 zip 等残留文件混入商店包
$exeDir = Join-Path $Root 'build\windows\x64\runner\Release'
if (Test-Path $exeDir) {
  Remove-Item -Recurse -Force $exeDir
}

& $Dart run msix:create
if ($LASTEXITCODE) { exit $LASTEXITCODE }

if (-not (Test-Path (Join-Path $exeDir 'adb.exe'))) {
  throw "adb.exe was not bundled into $exeDir"
}
Write-Host "MSIX: $(Join-Path $Root 'build\windows\msix\WearBox.msix')"
