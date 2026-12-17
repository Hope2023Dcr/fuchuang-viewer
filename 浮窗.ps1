<#
  已废弃 —— 请用 start-viewer.ps1
  ============================================================
  这个文件是早期留下的重复副本，逻辑比 start-viewer.ps1 旧：
  它只知道「只转 H.265」，认不出 mpeg4 / mp4v / DivX / WMV
  这些浏览器同样解不出来的编码，遇到会一直黑屏；
  也没有码率上限、没有按标题找 Edge 窗口的兜底。

  主启动器是 start-viewer.ps1（浮窗.bat 和右键菜单调的都是它）。
  这里只保留一个转发，防止有人还留着指向 浮窗.ps1 的旧快捷方式。
#>

$ErrorActionPreference = 'Stop'
$real = Join-Path $PSScriptRoot 'start-viewer.ps1'

if (-not (Test-Path -LiteralPath $real)) {
  Write-Host ""
  Write-Host "  找不到 start-viewer.ps1。" -ForegroundColor Red
  Write-Host "  浮窗.ps1 只是个转发入口，真正的启动器是 start-viewer.ps1，" -ForegroundColor Yellow
  Write-Host "  请确认它和本文件在同一个文件夹里（整个文件夹要一起拷）。" -ForegroundColor Yellow
  Write-Host ""
  Read-Host "  按回车退出"
  exit 1
}

# 原样把参数转给真正的启动器
& $real @args
exit $LASTEXITCODE
