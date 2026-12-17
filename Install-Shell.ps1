# 浮窗 —— 右键菜单安装 / 卸载
# 全部写在 HKCU 下，不需要管理员权限
#
#   安装：右键「浮窗」到文件夹和图片/视频上
#   卸载：双击「卸载右键菜单.bat」，或 -Uninstall

param(
  [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'
$ToolDir  = Split-Path -Parent $MyInvocation.MyCommand.Path
$Launcher = Join-Path $ToolDir 'start-viewer.ps1'
$Bat      = Join-Path $ToolDir '浮窗.bat'

if (-not (Test-Path -LiteralPath $Launcher)) {
  Write-Host "  找不到 start-viewer.ps1，请确认本脚本和启动器在同一目录。" -ForegroundColor Red
  exit 1
}

$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
# 文件夹右键：%1 就是被选中的文件夹
$cmdFolder = '"{0}" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{1}" -Folder "%1"' -f $psExe, $Launcher
# 文件夹空白处右键：必须用 %V（%1 在这里不生效）
$cmdFolderBg = '"{0}" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{1}" -Folder "%V"' -f $psExe, $Launcher
# 文件右键：%1 是文件全路径，交给启动器自己反推目录并定位到该文件
$cmdFile   = '"{0}" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{1}" -SelectFile "%1"' -f $psExe, $Launcher

$exts = @('.jpg','.jpeg','.jfif','.png','.webp','.gif','.bmp','.avif','.svg','.ico',
          '.mp4','.webm','.ogv','.m4v','.mov','.mkv')

function Set-Menu {
  param([string]$Base, [string]$Label, [string]$Cmd, [string]$Icon, [int]$Order = 10)

  New-Item -Path $Base -Force | Out-Null
  Set-ItemProperty -Path $Base -Name '(Default)' -Value $Label
  if ($Icon) { Set-ItemProperty -Path $Base -Name 'Icon' -Value $Icon }
  New-ItemProperty -Path $Base -Name 'Position' -Value 'top' -PropertyType String -Force | Out-Null
  New-ItemProperty -Path $Base -Name 'MultiSelectModel' -Value 'Player' -PropertyType String -Force | Out-Null

  $cmdKey = Join-Path $Base 'command'
  New-Item -Path $cmdKey -Force | Out-Null
  Set-ItemProperty -Path $cmdKey -Name '(Default)' -Value $Cmd
}

if ($Uninstall) {
  Write-Host ""
  Write-Host "  移除「浮窗」右键菜单…" -ForegroundColor Cyan
  $targets = @(
    'HKCU:\Software\Classes\Directory\shell\KanPian',
    'HKCU:\Software\Classes\Directory\Background\shell\KanPian'
  )
  foreach ($e in $exts) {
    $targets += "HKCU:\Software\Classes\SystemFileAssociations\$e\shell\KanPian"
  }
  $n = 0
  foreach ($t in $targets) {
    if (Test-Path $t) { Remove-Item $t -Recurse -Force; $n++ }
  }
  Write-Host "  已移除 $n 项。" -ForegroundColor Green
  Write-Host ""
  exit 0
}

Write-Host ""
Write-Host "  安装「浮窗」右键菜单…" -ForegroundColor Cyan
Write-Host ""

# 图标：优先用自带的 icon.ico（靛蓝浮窗），找不到才回退到系统图片图标
$icon = "$env:SystemRoot\System32\imageres.dll,68"
$ownIco = Join-Path $PSScriptRoot 'icon.ico'
if (Test-Path $ownIco) { $icon = $ownIco }

# 1) 文件夹上右键（选中文件夹时）
Set-Menu -Base 'HKCU:\Software\Classes\Directory\shell\KanPian' `
         -Label '用「浮窗」打开' -Cmd $cmdFolder -Icon $icon
Write-Host "  ✓ 文件夹右键" -ForegroundColor Green

# 2) 文件夹空白处右键
Set-Menu -Base 'HKCU:\Software\Classes\Directory\Background\shell\KanPian' `
         -Label '用「浮窗」打开当前文件夹' -Cmd $cmdFolderBg -Icon $icon
Write-Host "  ✓ 文件夹空白处右键" -ForegroundColor Green

# 3) 图片 / 视频文件上右键
$cnt = 0
foreach ($e in $exts) {
  Set-Menu -Base "HKCU:\Software\Classes\SystemFileAssociations\$e\shell\KanPian" `
           -Label '用「浮窗」打开' -Cmd $cmdFile -Icon $icon
  $cnt++
}
Write-Host "  ✓ 图片/视频右键（$cnt 种格式）" -ForegroundColor Green

Write-Host ""
Write-Host "  完成。不需要管理员权限，随时双击「卸载右键菜单.bat」撤销。" -ForegroundColor Green
Write-Host "  提示：资源管理器已经开着的话，改名/注销后菜单才会刷新。" -ForegroundColor DarkGray
Write-Host ""
