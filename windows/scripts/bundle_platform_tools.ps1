# 下载 Google 官方 Windows platform-tools，并放到 windows/platform-tools，
# 由 windows/CMakeLists.txt 在构建时安装到 exe 同目录（Microsoft Store 版只使用这里的 adb / fastboot）。
#
# 用法（在仓库根目录）：
#   powershell -ExecutionPolicy Bypass -File windows/scripts/bundle_platform_tools.ps1         已存在则跳过
#   powershell -ExecutionPolicy Bypass -File windows/scripts/bundle_platform_tools.ps1 -Force  重新下载最新版
param([switch]$Force)
$ErrorActionPreference = 'Stop'

$CacheDir = Join-Path $PSScriptRoot '..\platform-tools'
$Url = 'https://dl.google.com/android/repository/platform-tools-latest-windows.zip'
$Files = @('adb.exe', 'AdbWinApi.dll', 'AdbWinUsbApi.dll', 'fastboot.exe', 'NOTICE.txt', 'source.properties')
$SignedFiles = @('adb.exe', 'AdbWinApi.dll', 'AdbWinUsbApi.dll', 'fastboot.exe')

$missing = $Files | Where-Object { -not (Test-Path (Join-Path $CacheDir $_)) }
if (-not $Force -and -not $missing) {
  Write-Host "platform-tools already present in $CacheDir"
  exit 0
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("wearbox-platform-tools-" + [Guid]::NewGuid())
New-Item -ItemType Directory -Path $tmp | Out-Null
try {
  Write-Host "Downloading Android platform-tools from $Url"
  [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
  $zip = Join-Path $tmp 'platform-tools.zip'
  Invoke-WebRequest -Uri $Url -OutFile $zip -UseBasicParsing
  Expand-Archive -Path $zip -DestinationPath $tmp

  # 只接受 Google 签名且签名有效的二进制
  foreach ($f in $SignedFiles) {
    $sig = Get-AuthenticodeSignature (Join-Path $tmp "platform-tools\$f")
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'O=Google LLC') {
      throw "$f is not validly signed by Google LLC (status: $($sig.Status), signer: $($sig.SignerCertificate.Subject))"
    }
  }

  New-Item -ItemType Directory -Force -Path $CacheDir | Out-Null
  foreach ($f in $Files) {
    Copy-Item (Join-Path $tmp "platform-tools\$f") (Join-Path $CacheDir $f) -Force
  }
  Write-Host "platform-tools saved to $((Resolve-Path $CacheDir).Path)"
} finally {
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}
