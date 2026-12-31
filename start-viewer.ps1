<#
  浮窗 —— 一键启动器（悬浮看图 / 看视频，常驻最上层）

  用法：
    .\浮窗.bat                         # 看当前所在文件夹，窗口置顶
    .\浮窗.bat -Folder "E:\项目\现场"   # 指定文件夹
    .\浮窗.bat -Recursive              # 连子文件夹一起扫
    .\浮窗.bat -NoPin                  # 这次不置顶
    .\浮窗.bat -Size 900x620           # 指定窗口大小
    .\浮窗.bat -Folder "E:\x" -Pin     # 让已在运行的窗口重新置顶

  说明：Edge 的 --app 模式对「含中文的路径」会失败（会退化成普通标签页），
        所以本脚本把页面和清单一起放到纯英文路径
        %LOCALAPPDATA%\KanPian\ 下再启动，绕开这个问题。
#>
[CmdletBinding()]
param(
  [string]$Folder = "",
  [string]$SelectFile = "",
  [switch]$Recursive,
  [switch]$NoPin,
  [string]$Size = "1180x760",
  [switch]$Worker
)

$ErrorActionPreference = 'Stop'
$ToolDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RuntimeDir = Join-Path $env:LOCALAPPDATA 'KanPian'
$ProfileDir = Join-Path $RuntimeDir 'profile'
# 每次启动写一个不同文件名的页面：file:// 下带 ?v= 仍可能命中磁盘缓存，
# 换文件名才能确保窗口里一定是这次扫描的清单
$ViewName   = "view_" + [DateTime]::Now.ToString('yyyyMMdd_HHmmss_fff') + ".html"
$ViewPath   = Join-Path $RuntimeDir $ViewName

function Fail($msg) { Write-Host ""; Write-Host "  $msg" -ForegroundColor Red; Write-Host ""; exit 1 }

# ---------------------------------------------------------------- 1. 定文件夹
$LastFile = Join-Path $RuntimeDir 'last-folder.txt'

# 从右键菜单传进来的文件路径：反推它所在的文件夹，并记住要定位到哪个文件
if ($SelectFile) {
  if (Test-Path -LiteralPath $SelectFile) {
    $sfi = Get-Item -LiteralPath $SelectFile
    if ($sfi.PSIsContainer) {
      # 传进来的其实是个文件夹
      $Folder = $sfi.FullName
      $SelectFile = ""
    } else {
      $Folder = $sfi.DirectoryName
      $SelectFile = $sfi.FullName
    }
  }
}

if (-not $Folder) {
  $cwd = (Get-Location).Path
  # 从「现场」这类素材文件夹里直接运行时，优先用当前目录
  $cwdIsUseful = $cwd -and $cwd -ne $ToolDir -and $cwd -ne $RuntimeDir -and $cwd -ne $env:WINDIR -and $cwd -notmatch '\\Windows(\\|$)'
  if ($cwdIsUseful) {
    $Folder = $cwd
  } elseif (Test-Path -LiteralPath $LastFile) {
    $prev = (Get-Content -LiteralPath $LastFile -Raw -ErrorAction SilentlyContinue)
    if ($prev) { $prev = $prev.Trim() }
    if ($prev -and (Test-Path -LiteralPath $prev)) { $Folder = $prev }
  }
  if (-not $Folder) { $Folder = Split-Path -Parent $ToolDir }
}
if (-not (Test-Path -LiteralPath $Folder)) { Fail "找不到文件夹：$Folder" }
$Folder = (Resolve-Path -LiteralPath $Folder).Path

# 记住这次看的文件夹，下次双击直接回到这里
try {
  New-Item -ItemType Directory -Force -Path $RuntimeDir | Out-Null
  [System.IO.File]::WriteAllText($LastFile, $Folder, (New-Object System.Text.UTF8Encoding $false))
} catch { }

# ---------------------------------------------------------------- 2. 扫文件
$imgExt   = @('.jpg','.jpeg','.jfif','.png','.webp','.gif','.bmp','.avif','.svg','.ico','.apng')
$vidExt   = @('.mp4','.webm','.ogv','.m4v','.mov','.mkv')
$unsupExt = @('.heic','.heif','.tif','.tiff','.psd','.psb','.ai','.eps','.raw','.cr2','.cr3','.nef','.arw','.dng','.orf','.rw2','.raf','.3fr')
$allExt   = $imgExt + $vidExt + $unsupExt

$scan = @(Get-ChildItem -LiteralPath $Folder -File -Recurse:$Recursive -ErrorAction SilentlyContinue |
  Where-Object {
    $allExt -contains $_.Extension.ToLower() -and
    $_.Name -notmatch '^\s*[.~]' -and
    $_.Name -notmatch '^(Thumbs\.db|desktop\.ini)$'
  })

if ($scan.Count -eq 0) {
  Write-Host ""
  Write-Host "  「$Folder」里没有找到图片或视频。" -ForegroundColor Yellow
  if (-not $Recursive) { Write-Host "  如果素材在子文件夹里，加上 -Recursive 再试。" -ForegroundColor DarkGray }
  Write-Host "  图片：JPG / PNG / WEBP / GIF / BMP / AVIF　视频：MP4 / WEBM / MOV / M4V" -ForegroundColor DarkGray
  Write-Host ""
  exit 1
}

# ---------------------------------------------------------------- 3. 生成清单
# 找 ffmpeg（用于把 H.265/HEVC 转成浏览器能播的 H.264）
# 优先用工具自带的 ffmpeg\ 目录 —— 换机后即使目标机器没装任何带 ffmpeg 的软件也能转码
$ffmpeg = $null
$ffCandidates = @(
  (Join-Path $ToolDir 'ffmpeg\ffmpeg.exe'),
  "$env:LOCALAPPDATA\Filee\engines\ffmpeg\bin\ffmpeg.exe",
  "$env:LOCALAPPDATA\JianyingPro\Apps\*\ffmpeg.exe",
  "$env:APPDATA\D5 Render\framework\ffmpeg.exe",
  "$env:LOCALAPPDATA\D5 Render\framework\ffmpeg.exe",
  "$env:ProgramFiles\D5 Render\framework\ffmpeg.exe"
)

# 最后一招：PATH 里的 ffmpeg（用户自己装过的话）
$onPath = Get-Command ffmpeg.exe -ErrorAction SilentlyContinue
if ($onPath) { $ffCandidates += $onPath.Source }
foreach ($c in $ffCandidates) {
  $hit = Get-ChildItem -Path $c -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($hit) {
    # 只有真正支持 hevc 解码的才算数（2013 老版本不支持）
    $prevEAP0 = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $dec = & $hit.FullName -hide_banner -decoders 2>&1 | Select-String -Pattern '^\s*V\S*\s+hevc\b'
    $ErrorActionPreference = $prevEAP0
    if ($dec) { $ffmpeg = $hit.FullName; break }
  }
}

# 转码缓存目录：按「文件大小+修改时间」命名，内容不变就复用
# ★ 这里只查缓存、绝不转码 —— 窗口必须立刻弹出，转码交给后台 worker
$CacheDir = Join-Path $RuntimeDir 'cache'
$StatusPath = Join-Path $RuntimeDir 'status.js'
$converted = @{}
$pendingList = New-Object System.Collections.ArrayList
$pendingCount = 0

if ($ffmpeg) {
  $vidFiles = @($scan | Where-Object { $vidExt -contains $_.Extension.ToLower() })
  if ($vidFiles.Count -gt 0) {
    New-Item -ItemType Directory -Force -Path $CacheDir | Out-Null
  }
  foreach ($f in $vidFiles) {
    $key = "{0}_{1}_{2}" -f $f.BaseName, $f.Length, $f.LastWriteTimeUtc.Ticks
    $key = $key -replace '[^A-Za-z0-9_\-]','_'
    $cached = Join-Path $CacheDir ($key + '.mp4')

    if (Test-Path -LiteralPath $cached) {
      $converted[$f.FullName] = $cached
    } else {
      # 没有缓存时，先问这个编码浏览器能不能直接播 —— h264 这类本来就能播的
      # 不该进待转队列：进了就会白拉起一个 worker，页面还会一直显示「正在转码」。
      $prevE = $ErrorActionPreference
      $ErrorActionPreference = 'Continue'
      try {
        $probe = & $ffmpeg -hide_banner -i $f.FullName 2>&1 | Out-String
      } catch { $probe = '' } finally { $ErrorActionPreference = $prevE }

      $vcodec = ''
      if ($probe -match 'Video:\s*([A-Za-z0-9_]+)') { $vcodec = $Matches[1].ToLower() }
      $tagHint = ''
      if ($probe -match '\b(avc1|hvc1|hev1|mp4v|divx|dx50|xvid|wmv3|vp08|vp09|av01)\b') {
        $tagHint = $Matches[1].ToLower()
      }
      $browserOk = @('h264', 'vp8', 'vp9', 'av1', 'theora')
      $canPlay = ($browserOk -contains $vcodec) -or
                 ($tagHint -eq 'avc1' -and $vcodec -eq '') -or
                 ($tagHint -in @('vp08','vp09','av01') -and $vcodec -eq '')

      if ($canPlay) {
        # 直接播原文件，不进待转队列，也不占缓存
        $converted[$f.FullName] = $f.FullName
      } else {
        [void]$pendingList.Add($f)
      }
    }
  }
  $pendingCount = $pendingList.Count
}

# 先把「待转码」状态写进 status.js，页面据此显示「转码中」，随后由 worker 逐个更新
$statusObj = [ordered]@{
  ts    = (Get-Date).ToString('o')
  root  = $Folder
  done  = ($pendingCount -eq 0)
  items = [ordered]@{}
}
foreach ($f in $pendingList) {
  $rel = $f.FullName
  if ($rel.StartsWith($Folder)) { $rel = $rel.Substring($Folder.Length).TrimStart('\') }
  $statusObj['items'][($rel -replace '\\','/')] = [ordered]@{ state = 'pending'; url = '' }
}
try {
  New-Item -ItemType Directory -Force -Path $RuntimeDir | Out-Null
  $sj = $statusObj | ConvertTo-Json -Depth 6 -Compress
  [System.IO.File]::WriteAllText($StatusPath, "window.__TRANSCODE_STATUS__=$sj;", (New-Object System.Text.UTF8Encoding $false))
} catch { }

# ---------------------------------------------------------------- 3.5 后台转码 worker
# 用 -Worker 启动时：只做转码，把进度写进 status.js，页面轮询后自动换上可播放的缓存
if ($Worker) {
  $StatusPath = Join-Path $RuntimeDir 'status.js'
  $CacheDir = Join-Path $RuntimeDir 'cache'
  New-Item -ItemType Directory -Force -Path $CacheDir | Out-Null

  # 同一个文件夹只允许一个 worker 在跑。
  # 用系统级命名 Mutex（原子操作、进程退出自动释放），
  # 避免「两次快速打开 → 两个 worker 抢着写 status.js」和锁文件残留
  $mtxName = 'Local\KanPianWorker_' + ([System.BitConverter]::ToString(
    [System.Security.Cryptography.MD5]::Create().ComputeHash(
      [System.Text.Encoding]::UTF8.GetBytes($Folder.ToLower())))).Replace('-','')
  $script:WorkerMtx = New-Object System.Threading.Mutex($false, $mtxName)
  $gotLock = $false
  try { $gotLock = $script:WorkerMtx.WaitOne(0) } catch { $gotLock = $false }
  if (-not $gotLock) { exit 0 }

  # 先做一次全量状态表（页面按相对路径对应）
  $st = [ordered]@{ ts = (Get-Date).ToString('o'); root = $Folder; done = $false; items = [ordered]@{} }
  $vidAll = @($scan | Where-Object { $vidExt -contains $_.Extension.ToLower() })
  foreach ($f in $vidAll) {
    $r = $f.FullName
    if ($r.StartsWith($Folder)) { $r = $r.Substring($Folder.Length).TrimStart('\') }
    $st['items'][($r -replace '\\','/')] = [ordered]@{ state = 'pending'; url = '' }
  }
  function Save-Status {
    param($s)
    $s['ts'] = (Get-Date).ToString('o')
    try { [System.IO.File]::WriteAllText($StatusPath, "window.__TRANSCODE_STATUS__=$($s | ConvertTo-Json -Depth 6 -Compress);", (New-Object System.Text.UTF8Encoding $false)) } catch { }
  }
  Save-Status $st

  if (-not $ffmpeg) {
    foreach ($k in @($st['items'].Keys)) { $st['items'][$k]['state'] = 'nofmpeg' }
    $st['done'] = $true
    Save-Status $st
    exit 0
  }

  # 探测是否能用硬件编码（有编码器还要真能跑，失败就回退 libx264）
  $hwEnc = $null
  $prevE = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  $encList = & $ffmpeg -hide_banner -encoders 2>&1 | Out-String
  $ErrorActionPreference = $prevE
  if ($encList -match 'h264_nvenc') { $hwEnc = 'nvenc' }
  elseif ($encList -match 'h264_qsv') { $hwEnc = 'qsv' }
  elseif ($encList -match 'h264_amf') { $hwEnc = 'amf' }

  foreach ($f in $vidAll) {
    $rel = $f.FullName
    if ($rel.StartsWith($Folder)) { $rel = $rel.Substring($Folder.Length).TrimStart('\') }
    $rel = $rel -replace '\\','/'

    # 判断要不要转码。原则：只有「浏览器确定能播」的才跳过，其余一律转。
    #
    # 原来这里写的是「只转 H.265 / HEVC」，反过来了 —— 它假设非 HEVC 的都能播，
    # 而实际上 Edge 只原生支持 H.264（以及部分 VP8/VP9/AV1），
    # mpeg4/mp4v/msmpeg4/divx/wmv 这些它根本解不出来，画面全黑、连声音都没有。
    # 用户拿 Enscape 导出的 mp4（mpeg4 Simple Profile）正是这一类，
    # 结果被判断成"能播"直接跳过 → 永远不转码 → 永远黑屏。
    # 现在改成白名单：认不出的编码一律当成需要转。
    $prevE2 = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $probe = & $ffmpeg -hide_banner -i $f.FullName 2>&1 | Out-String
    $ErrorActionPreference = $prevE2

    # 取出视频流那一行里的编码名，例如 "Video: h264 (High)" / "Video: mpeg4 (Simple Profile)"
    $vcodec = ''
    if ($probe -match 'Video:\s*([A-Za-z0-9_]+)') { $vcodec = $Matches[1].ToLower() }
    # 容器里常见的四字符码也算进来（hvc1/hev1 是 HEVC，avc1 是 H.264）
    $tagHint = ''
    if ($probe -match '\b(avc1|hvc1|hev1|mp4v|divx|dx50|xvid|wmv3|vp08|vp09|av01)\b') {
      $tagHint = $Matches[1].ToLower()
    }

    # 浏览器能直接播的编码白名单
    $browserOk = @('h264', 'vp8', 'vp9', 'av1', 'theora')
    $canPlay = $false
    if ($browserOk -contains $vcodec) { $canPlay = $true }
    elseif ($tagHint -eq 'avc1' -and $vcodec -eq '') { $canPlay = $true }
    elseif ($tagHint -in @('vp08','vp09','av01') -and $vcodec -eq '') { $canPlay = $true }

    if ($canPlay) {
      # 本来就能播，不用转，也不用占缓存
      $st['items'].Remove($rel)
      Save-Status $st
      continue
    }

    $key = "{0}_{1}_{2}" -f $f.BaseName, $f.Length, $f.LastWriteTimeUtc.Ticks
    $key = $key -replace '[^A-Za-z0-9_\-]','_'
    $out = Join-Path $CacheDir ($key + '.mp4')

    if (Test-Path -LiteralPath $out) {
      $st['items'][$rel] = [ordered]@{ state = 'done'; url = ([System.Uri]::new($out)).AbsoluteUri }
      Save-Status $st
      continue
    }

    $st['items'][$rel] = [ordered]@{ state = 'running'; url = '' }
    Save-Status $st

    $ok = $false
    if ($hwEnc) {
      $prevE3 = $ErrorActionPreference
      $ErrorActionPreference = 'Continue'
      # -cq 是「恒定质量」，不封顶码率。4K 源用它转出来能有几百 MB
      # （实测一段 30 秒 4K 的 Enscape 演示转出 281 MB），
      # 缓存目录很快被撑爆。所以配合 -maxrate/-bufsize 加个上限。
      # 2160p 给 12M，够清楚又不失控。
      switch ($hwEnc) {
        'nvenc' { $null = & $ffmpeg -hide_banner -loglevel error -y -i $f.FullName -c:v h264_nvenc -preset p4 -cq 26 -maxrate 12M -bufsize 24M -pix_fmt yuv420p -c:a aac -b:a 96k -movflags +faststart $out 2>&1 }
        'qsv'   { $null = & $ffmpeg -hide_banner -loglevel error -y -i $f.FullName -c:v h264_qsv -global_quality 26 -maxrate 12M -bufsize 24M -pix_fmt nv12 -c:a aac -b:a 96k -movflags +faststart $out 2>&1 }
        'amf'   { $null = & $ffmpeg -hide_banner -loglevel error -y -i $f.FullName -c:v h264_amf -quality balanced -qp_i 24 -qp_p 26 -maxrate 12M -bufsize 24M -pix_fmt yuv420p -c:a aac -b:a 96k -movflags +faststart $out 2>&1 }
      }
      $ErrorActionPreference = $prevE3
      if ((Test-Path -LiteralPath $out) -and ((Get-Item -LiteralPath $out).Length -gt 1024)) { $ok = $true }
      else { Remove-Item -LiteralPath $out -Force -ErrorAction SilentlyContinue }
    }

    if (-not $ok) {
      $prevE4 = $ErrorActionPreference
      $ErrorActionPreference = 'Continue'
      $null = & $ffmpeg -hide_banner -loglevel error -y -i $f.FullName `
        -c:v libx264 -preset veryfast -crf 23 -maxrate 12M -bufsize 24M -pix_fmt yuv420p `
        -c:a aac -b:a 96k -movflags +faststart $out 2>&1
      $ErrorActionPreference = $prevE4
      $ok = (Test-Path -LiteralPath $out) -and ((Get-Item -LiteralPath $out).Length -gt 1024)
    }

    if ($ok) {
      $st['items'][$rel] = [ordered]@{ state = 'done'; url = ([System.Uri]::new($out)).AbsoluteUri }
    } else {
      Remove-Item -LiteralPath $out -Force -ErrorAction SilentlyContinue
      $st['items'][$rel] = [ordered]@{ state = 'error'; url = '' }
    }
    Save-Status $st
  }

  $st['done'] = $true
  Save-Status $st
  try { $script:WorkerMtx.ReleaseMutex() } catch { }
  exit 0
}

$items = New-Object System.Collections.ArrayList
$pendingSet = @{}
foreach ($pf in $pendingList) { $pendingSet[$pf.FullName] = $true }

foreach ($f in $scan) {
  $e = $f.Extension.ToLower()
  $kind = if ($imgExt -contains $e) { 'img' } elseif ($vidExt -contains $e) { 'vid' } else { 'unsup' }
  $rel = $f.FullName
  if ($rel.StartsWith($Folder)) { $rel = $rel.Substring($Folder.Length).TrimStart('\') }
  $rel = $rel -replace '\\','/'

  # 有转码结果就用转码结果，否则用原文件
  $playPath = $f.FullName
  $isConverted = $false
  if ($converted.ContainsKey($f.FullName)) {
    $playPath = $converted[$f.FullName]
    $isConverted = $true
  }

  # 还在排队转码的视频：先挂原文件地址（保证不会被页面过滤掉），
  # 页面会显示「转码中」并轮询 status.js，转完自动换成缓存地址
  $isPending = ($kind -eq 'vid' -and $pendingSet.ContainsKey($f.FullName))

  [void]$items.Add([ordered]@{
    name = $f.Name
    path = $rel
    ext  = $e.TrimStart('.')
    kind = $kind
    url  = ([System.Uri]::new($playPath)).AbsoluteUri
    converted   = $isConverted
    pending     = $isPending
    needsConvert = ($kind -eq 'vid' -and -not $ffmpeg)
  })
}

$manifest = [ordered]@{
  root      = $Folder
  generated = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
  count     = $items.Count
  pending   = $pendingCount
  items     = $items
}

# 右键菜单指定了某个文件时，记下它的相对路径，页面打开后直接定位过去
if ($SelectFile) {
  $selRel = $SelectFile
  if ($selRel.StartsWith($Folder)) { $selRel = $selRel.Substring($Folder.Length).TrimStart('\') }
  $manifest['select'] = ($selRel -replace '\\','/')
}

$json = $manifest | ConvertTo-Json -Depth 6 -Compress
# JS 里 U+2028/2029 是换行，需转义
$json = $json -replace "`u{2028}", '\u2028' -replace "`u{2029}", '\u2029'

# ---------------------------------------------------------------- 3.9 本机服务
# 页面是 file:// 静态页，不能监听磁盘、不能写文件、不能删文件、不能最小化窗口。
# 起一个只听 127.0.0.1 的迷你服务补上这四项能力（刷新 / 粘贴 / 删除 / 最小化）。
function Test-Port([int]$p) {
  $c = New-Object System.Net.Sockets.TcpClient
  try {
    $iar = $c.BeginConnect('127.0.0.1', $p, $null, $null)
    if (-not $iar.AsyncWaitHandle.WaitOne(220)) { return $false }
    $c.EndConnect($iar)
    return $true
  } catch { return $false } finally { $c.Close() }
}
function Find-FreePort {
  for ($i = 0; $i -lt 40; $i++) {
    $l = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
    try {
      $l.Start()
      $p = $l.LocalEndpoint.Port
      $l.Stop()
      if (-not (Test-Port $p)) { return $p }
    } catch { try { $l.Stop() } catch { } }
  }
  return 0
}

$ApiPort = 0
$serveScript = Join-Path $ToolDir 'serve.ps1'
if (Test-Path -LiteralPath $serveScript) {
  # 先复用这个文件夹已有的服务（同一文件夹重复打开时不再另起一个）
  $PortFile = Join-Path $RuntimeDir ('port_' + ([System.BitConverter]::ToString(
    [System.Security.Cryptography.MD5]::Create().ComputeHash(
      [System.Text.Encoding]::UTF8.GetBytes($Folder.ToLower())))).Replace('-','') + '.txt')
  $prevPort = 0
  if (Test-Path -LiteralPath $PortFile) {
    $pv = (Get-Content -LiteralPath $PortFile -Raw -ErrorAction SilentlyContinue)
    if ($pv) { [void][int]::TryParse($pv.Trim(), [ref]$prevPort) }
  }
  if ($prevPort -gt 0 -and (Test-Port $prevPort)) {
    $ApiPort = $prevPort
  } else {
    $ApiPort = Find-FreePort
  }

  if ($ApiPort -gt 0) {
    try {
      $psExe = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
      if (-not (Test-Path -LiteralPath $psExe)) { $psExe = 'powershell.exe' }
      $sargs = @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass',
        '-WindowStyle', 'Hidden',
        '-File', ('"' + $serveScript + '"'),
        '-Folder', ('"' + $Folder + '"'),
        '-Port', $ApiPort
      )
      if ($ffmpeg) { $sargs += @('-Ffmpeg', ('"' + $ffmpeg + '"')) }
      if ($Recursive) { $sargs += '-Recursive' }
      Start-Process -FilePath $psExe -ArgumentList $sargs -WindowStyle Hidden | Out-Null
      # 不等服务就绪：窗口先弹出来才是第一优先。
      # 页面会自己重试连（/state 探测，最多约 3 秒），连上后自动刷新/粘贴/删除/最小化全部可用。
      [System.IO.File]::WriteAllText($PortFile, [string]$ApiPort, (New-Object System.Text.UTF8Encoding $false))
    } catch { $ApiPort = 0 }
  }
}


# ---------------------------------------------------------------- 4. 就绪运行时目录 + 页面
New-Item -ItemType Directory -Force -Path $RuntimeDir | Out-Null
New-Item -ItemType Directory -Force -Path $ProfileDir | Out-Null

$template = Join-Path $ToolDir 'viewer.html'
if (-not (Test-Path -LiteralPath $template)) { Fail "缺少 viewer.html，请确认它和本脚本在同一目录。" }

$html = [System.IO.File]::ReadAllText($template, [System.Text.Encoding]::UTF8)
$inject = "<script>window.__MANIFEST__=$json;window.__API_PORT__=$ApiPort;</script>" + "`r`n</head>"
if ($html -notmatch '</head>') { Fail "viewer.html 结构异常（缺少 </head>）。" }
$html = [regex]::Replace($html, '</head>', [System.Text.RegularExpressions.MatchEvaluator]{ param($m) $inject }, 1)
[System.IO.File]::WriteAllText($ViewPath, $html, (New-Object System.Text.UTF8Encoding $false))

# 顺手清掉更早的临时页面（保留这次刚写的）
Get-ChildItem $RuntimeDir -Filter 'view_*.html' -ErrorAction SilentlyContinue |
  Where-Object { $_.FullName -ne $ViewPath } |
  Remove-Item -Force -ErrorAction SilentlyContinue
Remove-Item (Join-Path $RuntimeDir 'view.html') -Force -ErrorAction SilentlyContinue

# ---------------------------------------------------------------- 4.5 派生后台转码
# 关键：不在这里等转码。窗口先弹出，转码交给隐藏进程逐个做，做完一个就能播一个
if ($pendingCount -gt 0 -and $ffmpeg) {
  try {
    $psExe = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    if (-not (Test-Path -LiteralPath $psExe)) { $psExe = 'powershell.exe' }
    $wargs = @(
      '-NoProfile', '-ExecutionPolicy', 'Bypass',
      '-WindowStyle', 'Hidden',
      '-File', ('"' + (Join-Path $ToolDir 'start-viewer.ps1') + '"'),
      '-Folder', ('"' + $Folder + '"'),
      '-Worker'
    )
    if ($Recursive) { $wargs += '-Recursive' }
    Start-Process -FilePath $psExe -ArgumentList $wargs -WindowStyle Hidden | Out-Null
  } catch { }
}

# ---------------------------------------------------------------- 5. 找 Edge
$edgeCandidates = @(
  "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe",
  "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe",
  "$env:LOCALAPPDATA\Microsoft\Edge\Application\msedge.exe"
)
$edge = $edgeCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $edge) { Fail "没找到 Microsoft Edge。" }

# ---------------------------------------------------------------- 6. 启动
$ver = [DateTime]::Now.Ticks
$pageUrl = ([System.Uri]::new($ViewPath)).AbsoluteUri + "?v=$ver"
if (-not $NoPin) { $pageUrl += "&pin=1" }

$edgeArgs = @(
  "--app=$pageUrl",
  "--user-data-dir=$ProfileDir",
  '--no-first-run',
  '--no-default-browser-check',
  '--disable-features=msEdgeSidebarV2',
  "--window-size=$Size",
  '--allow-file-access-from-files'
)

$proc = Start-Process -FilePath $edge -PassThru -ArgumentList $edgeArgs

# ---------------------------------------------------------------- 7. 置顶
if (-not $NoPin) {
  Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
using System.Collections.Generic;

public class KanPin {
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc cb, IntPtr p);
  public delegate bool EnumWindowsProc(IntPtr h, IntPtr p);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
  [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr h, int i);

  [StructLayout(LayoutKind.Sequential)]
  public struct RECT { public int L, T, R, B; }

  public static IntPtr[] All() {
    var list = new List<IntPtr>();
    EnumWindows((h, p) => { if (IsWindowVisible(h)) list.Add(h); return true; }, IntPtr.Zero);
    return list.ToArray();
  }
  public static uint PidOf(IntPtr h) { uint p; GetWindowThreadProcessId(h, out p); return p; }
  public static bool IsTopmost(IntPtr h) { return (GetWindowLong(h, -20) & 0x8) != 0; }
  public static bool Pin(IntPtr h)   { return SetWindowPos(h, new IntPtr(-1), 0,0,0,0, 0x0001|0x0002|0x0010); }
  public static bool Unpin(IntPtr h) { return SetWindowPos(h, new IntPtr(-2), 0,0,0,0, 0x0001|0x0002|0x0010); }

  // 按进程 PID 找它开的、够大的可见窗口
  public static IntPtr FindByPid(uint pid, int minW, int minH) {
    IntPtr found = IntPtr.Zero;
    EnumWindows((h, p) => {
      if (!IsWindowVisible(h)) return true;
      if (PidOf(h) != pid) return true;
      RECT r; GetWindowRect(h, out r);
      if ((r.R - r.L) >= minW && (r.B - r.T) >= minH) { found = h; return false; }
      return true;
    }, IntPtr.Zero);
    return found;
  }
}
'@
  # 注意：「-ErrorAction SilentlyContinue」绝对不能单独写一行。
  # 写成独立语句时 PowerShell 会去执行名为「-ErrorAction」的命令 →
  # CommandNotFoundException，而本脚本第 26 行是 $ErrorActionPreference='Stop'，
  # 该异常会直接终止整个脚本 —— 下面的 Pin 调用一次都执行不到，
  # 表现就是「窗口起来了，但从来没置顶」。这行原先就是这么写的，是置顶失效的根因。
  $hwnd = [IntPtr]::Zero
  for ($i = 0; $i -lt 60; $i++) {
    Start-Sleep -Milliseconds 250
    $h = [KanPin]::FindByPid($proc.Id, 420, 260)
    if ($h -ne [IntPtr]::Zero) { $hwnd = $h; break }
  }

  # 若 PID 方式没命中（Edge 可能转交给常驻进程），退回按标题找
  if ($hwnd -eq [IntPtr]::Zero) {
    for ($i = 0; $i -lt 30; $i++) {
      Start-Sleep -Milliseconds 250
      foreach ($h in [KanPin]::All()) {
        $sb = New-Object System.Text.StringBuilder 512
        [void][KanPin]::GetWindowText($h, $sb, 512)
        if ($sb.ToString() -match '浮窗') {
          $r = New-Object KanPin+RECT
          if ([KanPin]::GetWindowRect($h, [ref]$r)) {
            if (($r.R - $r.L) -ge 420) { $hwnd = $h; break }
          }
        }
      }
      if ($hwnd -ne [IntPtr]::Zero) { break }
    }
  }

  $pinned = $false
  if ($hwnd -ne [IntPtr]::Zero) {
    Start-Sleep -Milliseconds 400
    [void][KanPin]::Pin($hwnd)
    Start-Sleep -Milliseconds 150
    $pinned = [KanPin]::IsTopmost($hwnd)
  }

  # 守护交给 serve.ps1（见那边的 KPPin）：它与窗口同生命周期、能响应页面的置顶开关，
  # 而且知道用户是否手动取消了置顶。
  #
  # 这里只在「本机服务没起来」时才拉起独立守护兜底。
  # 为什么不能无条件拉：独立守护只会补 Pin、不知道用户意图，
  # 用户点「取消置顶」后会被它 1 秒内补回来，表现就是「取消不掉」。
  if ($ApiPort -le 0) {
    try {
      $guard = Join-Path $ToolDir '守护置顶.ps1'
      if (Test-Path -LiteralPath $guard) {
        $gArgs = @(
          '-NoProfile', '-ExecutionPolicy', 'Bypass',
          '-WindowStyle', 'Hidden',
          '-File', ('"' + $guard + '"'),
          '-TitleMatch', ('"' + '浮窗 · ' + (Split-Path -Leaf $Folder) + '"')
        )
        if ($hwnd -ne [IntPtr]::Zero) {
          $gArgs += @('-Handle', ('0x' + $hwnd.ToInt64().ToString('X')))
        }
        Start-Process -FilePath 'powershell.exe' -ArgumentList $gArgs -WindowStyle Hidden | Out-Null
      }
    } catch { }
  }

  $imgN = @($items | Where-Object { $_.kind -eq 'img' }).Count
  $vidN = @($items | Where-Object { $_.kind -eq 'vid' }).Count

  Write-Host ""
  Write-Host "  浮窗" -ForegroundColor Cyan
  Write-Host "  $Folder" -ForegroundColor DarkGray
  Write-Host "  $($items.Count) 个：图片 $imgN，视频 $vidN" -ForegroundColor Green
  if ($pendingCount -gt 0) { Write-Host "  $pendingCount 个视频正在后台转码，转好一个就能看一个（不影响现在看照片）" -ForegroundColor Green }
  if ($pinned) { Write-Host "  已置顶，会浮在 CAD / D5 上面" -ForegroundColor Green }
  elseif ($hwnd -ne [IntPtr]::Zero) { Write-Host "  窗口已开，但置顶未生效" -ForegroundColor Yellow }
  else { Write-Host "  窗口已开，未能自动置顶（可再跑一次 -Pin）" -ForegroundColor Yellow }
  Write-Host ""
  Write-Host "  空格 播放/暂停　←→ 切换　滚轮 放大　拖拽 平移　双击 100%" -ForegroundColor DarkGray
  Write-Host "  Ctrl+V 粘贴文件进来　Delete 删当前文件（进回收站）　Esc 暂停并最小化" -ForegroundColor DarkGray
  Write-Host "  F 全屏　1 适应窗口　0 原始比例　R 重扫文件夹" -ForegroundColor DarkGray
  Write-Host "  Q 左转90°　E 右转90°　Backspace 方向复位（方向会保留到下一张）" -ForegroundColor DarkGray
  Write-Host ""
} else {
  Write-Host ""
  Write-Host "  浮窗 · 已打开（未置顶）　$($items.Count) 个文件" -ForegroundColor Cyan
  Write-Host ""
}
