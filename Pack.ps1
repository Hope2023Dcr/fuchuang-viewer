# 打包「浮窗」为可换机使用的压缩包
# 用法：右键本文件 → 使用 PowerShell 运行，或
#       powershell -NoProfile -ExecutionPolicy Bypass -File Pack.ps1
#
# 产出：同目录下 浮窗_换机包_yyyyMMdd.zip

$ErrorActionPreference = 'Stop'
$ToolDir = Split-Path -Parent $MyInvocation.MyCommand.Path

# 必须是这个文件夹（防止误打包）
$need = @('start-viewer.ps1', 'viewer.html', '浮窗.bat', 'Install-Shell.ps1')
foreach ($n in $need) {
  if (-not (Test-Path (Join-Path $ToolDir $n))) {
    Write-Host ""
    Write-Host "  打包中止：缺少 $n" -ForegroundColor Red
    Write-Host "  请确认本脚本和工具文件在同一个文件夹。" -ForegroundColor Red
    Write-Host ""
    exit 1
  }
}

# 自带 ffmpeg 必须存在，否则换机后 H.265 不能转码
$ownFfmpeg = Join-Path $ToolDir 'ffmpeg\ffmpeg.exe'
if (-not (Test-Path $ownFfmpeg)) {
  Write-Host ""
  Write-Host "  打包中止：缺少 ffmpeg\ffmpeg.exe" -ForegroundColor Red
  Write-Host "  没有它，换机后 H.265 视频会黑屏。" -ForegroundColor Red
  Write-Host ""
  exit 1
}

$stamp = Get-Date -Format 'yyyyMMdd'
$zip   = Join-Path $ToolDir ("浮窗_换机包_" + $stamp + ".zip")
$stage = Join-Path $env:TEMP ("_fuchuang_pack_" + [Guid]::NewGuid().ToString('N').Substring(0,8))
$root  = Join-Path $stage '浮窗'

Write-Host ""
Write-Host "  打包「浮窗」换机包…" -ForegroundColor Cyan
Write-Host ""

try {
  New-Item -ItemType Directory -Path $root -Force | Out-Null

  # 要带的文件（白名单，避免把旧版/临时文件打进去）
  # 注意：不要放 浮窗.ps1 —— 那是早期重复副本，文件头已标记「已废弃」且只做转发，
  # 它和 start-viewer.ps1 内容重叠，混在一起会让人改错文件。
  # 也不要放 选目录-现在停在项目集合层.png —— 那张截图里有客户店名，不能随包外发。
  # 守护置顶.ps1 必须带：置顶失效时的兜底靠它，漏了在新机上就补不回来。
  $include = @(
    '浮窗.bat', '安装右键菜单.bat', '卸载右键菜单.bat',
    'start-viewer.ps1', 'serve.ps1', '守护置顶.ps1', 'viewer.html', 'Install-Shell.ps1',
    'icon.ico', 'icon-256.png',
    'README.md', '换机说明.md', '修复说明-换文件夹与转码.md',
    'screenshot.jpg', 'screenshot-transcoding.png', 'proof-hevc.png', '打包换机包.bat'
  )
  $copied = 0
  foreach ($n in $include) {
    $p = Join-Path $ToolDir $n
    if (Test-Path $p) {
      Copy-Item $p (Join-Path $root $n) -Force
      $copied++
    } else {
      Write-Host ("    跳过（不存在）: " + $n) -ForegroundColor DarkYellow
    }
  }

  # ffmpeg 单独放子目录
  $ffDst = Join-Path $root 'ffmpeg'
  New-Item -ItemType Directory -Path $ffDst -Force | Out-Null
  Copy-Item $ownFfmpeg (Join-Path $ffDst 'ffmpeg.exe') -Force

  Write-Host ("    文件: " + $copied + " 个 + ffmpeg\ffmpeg.exe")

  # 打 zip
  if (Test-Path $zip) { Remove-Item $zip -Force }
  Write-Host "    压缩中…" -ForegroundColor DarkGray
  Compress-Archive -Path $root -DestinationPath $zip -CompressionLevel Optimal

  $zipSize = [math]::Round((Get-Item $zip).Length / 1MB, 1)
  $rawSize = [math]::Round(((Get-ChildItem $root -Recurse -File | Measure-Object Length -Sum).Sum) / 1MB, 1)

  Write-Host ""
  Write-Host "  完成" -ForegroundColor Green
  Write-Host ""
  Write-Host ("    原始体积: " + $rawSize + " MB")
  Write-Host ("    压缩后　: " + $zipSize + " MB")
  Write-Host ("    保存位置: " + $zip)
  Write-Host ""
  Write-Host "  换机步骤（详见 换机说明.md）:" -ForegroundColor Cyan
  Write-Host "    1. 解压到新电脑的固定位置（别放桌面/下载）"
  Write-Host "    2. 双击 安装右键菜单.bat"
  Write-Host "    3. 右键测试一下"
  Write-Host ""
  Write-Host "  提醒：整个文件夹要一起拷，别漏 ffmpeg\ 子目录。" -ForegroundColor Yellow
  Write-Host ""
}
finally {
  if (Test-Path $stage) { Remove-Item $stage -Recurse -Force -ErrorAction SilentlyContinue }
}
