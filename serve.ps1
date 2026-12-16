<#
  浮窗 —— 本机轻量服务（仅监听 127.0.0.1，不对外）

  只做四件事，全部由「浮窗」窗口里的页面调用：
    GET  /state      文件夹指纹（页面轮询它来判断有没有新删新增）
    GET  /list       当前文件夹的完整清单（含转码缓存判断）
    POST /upload     把页面里粘贴的文件写进文件夹
    POST /delete     把指定文件删到回收站
    POST /minimize   最小化「浮窗」窗口
    POST /bye        页面关闭时收工

  由 start-viewer.ps1 以隐藏进程派生，窗口关掉后 5 分钟无请求自动退出。
#>
param(
  [Parameter(Mandatory=$true)][string]$Folder,
  [Parameter(Mandatory=$true)][int]$Port,
  [string]$Ffmpeg = "",
  [switch]$Recursive
)

$ErrorActionPreference = 'Continue'
$ToolDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RuntimeDir = Join-Path $env:LOCALAPPDATA 'KanPian'
$CacheDir = Join-Path $RuntimeDir 'cache'

$Folder = (Resolve-Path -LiteralPath $Folder -ErrorAction SilentlyContinue).Path
if (-not $Folder) { exit 0 }
$FolderBase = Split-Path -Leaf $Folder

$imgExt   = @('.jpg','.jpeg','.jfif','.png','.webp','.gif','.bmp','.avif','.svg','.ico','.apng')
$vidExt   = @('.mp4','.webm','.ogv','.m4v','.mov','.mkv')
$unsupExt = @('.heic','.heif','.tif','.tiff','.psd','.psb','.ai','.eps','.raw','.cr2','.cr3','.nef','.arw','.dng','.orf','.rw2','.raf','.3fr')
$allExt   = $imgExt + $vidExt + $unsupExt

# ---------------------------------------------------------------- 工具函数
function Get-Scanned {
  $scan = @(Get-ChildItem -LiteralPath $Folder -File -Recurse:$Recursive -ErrorAction SilentlyContinue |
    Where-Object {
      $allExt -contains $_.Extension.ToLower() -and
      $_.Name -notmatch '^\s*[.~]' -and
      $_.Name -notmatch '^(Thumbs\.db|desktop\.ini)$'
    })
  ,$scan
}

function Get-Fingerprint($scan) {
  $sb = New-Object System.Text.StringBuilder
  foreach ($f in $scan) {
    [void]$sb.Append($f.Name).Append('|').Append($f.Length).Append('|').Append($f.LastWriteTimeUtc.Ticks).Append(';')
  }
  $sha = [System.Security.Cryptography.SHA1]::Create()
  $hash = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($sb.ToString()))
  ([System.BitConverter]::ToString($hash)).Replace('-','').Substring(0,16)
}

function Get-CachePath($f) {
  $key = "{0}_{1}_{2}" -f $f.BaseName, $f.Length, $f.LastWriteTimeUtc.Ticks
  $key = $key -replace '[^A-Za-z0-9_\-]','_'
  Join-Path $CacheDir ($key + '.mp4')
}

function RelOf($full) {
  $r = $full
  if ($r.StartsWith($Folder)) { $r = $r.Substring($Folder.Length).TrimStart('\') }
  ($r -replace '\\','/')
}

function Build-Manifest {
  $scan = Get-Scanned
  $items = New-Object System.Collections.ArrayList
  $pending = 0
  foreach ($f in $scan) {
    $e = $f.Extension.ToLower()
    $kind = if ($imgExt -contains $e) { 'img' } elseif ($vidExt -contains $e) { 'vid' } else { 'unsup' }
    $playPath = $f.FullName
    $isConverted = $false
    $isPending = $false
    if ($kind -eq 'vid' -and $Ffmpeg) {
      $cp = Get-CachePath $f
      if (Test-Path -LiteralPath $cp) { $playPath = $cp; $isConverted = $true }
      else { $isPending = $true; $pending++ }
    }
    [void]$items.Add([ordered]@{
      name = $f.Name
      path = (RelOf $f.FullName)
      ext  = $e.TrimStart('.')
      kind = $kind
      url  = ([System.Uri]::new($playPath)).AbsoluteUri
      converted    = $isConverted
      pending      = $isPending
      needsConvert = ($kind -eq 'vid' -and -not $Ffmpeg)
    })
  }
  [ordered]@{
    root      = $Folder
    generated = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    count     = $items.Count
    pending   = $pending
    items     = $items
  }
}

function SafeName([string]$name) {
  $name = [System.IO.Path]::GetFileName($name)
  if (-not $name) { return $null }
  foreach ($c in [System.IO.Path]::GetInvalidFileNameChars()) { $name = $name.Replace([string]$c, '_') }
  $name = $name.Trim().TrimEnd('.')
  if (-not $name) { return $null }
  $name
}

# HttpListener 的 $req.QueryString 用系统 ANSI 码页（本机 936）解百分号编码，
# 浏览器 encodeURIComponent 发的是 UTF-8，直接用会把中文名解成乱码。
# 所以从 RawUrl 自己按 UTF-8 解。
function Get-Q([string]$rawUrl, [string]$key) {
  if (-not $rawUrl) { return '' }
  $i = $rawUrl.IndexOf('?')
  if ($i -lt 0) { return '' }
  foreach ($pair in $rawUrl.Substring($i + 1).Split('&')) {
    if (-not $pair) { continue }
    $eq = $pair.IndexOf('=')
    if ($eq -lt 0) { continue }
    $k = [System.Uri]::UnescapeDataString($pair.Substring(0, $eq))
    if ($k -ne $key) { continue }
    return [System.Uri]::UnescapeDataString($pair.Substring($eq + 1))
  }
  return ''
}

# ---------------------------------------------------------------- 最小化窗口
$winReady = $false
function Init-Win {
  if ($script:winReady) { return $true }
  try {
    Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public class KPWin {
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr p);
  delegate bool EnumProc(IntPtr h, IntPtr p);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetWindowTextW(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] static extern int GetWindowTextLengthW(IntPtr h);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int n);
  static string Title(IntPtr h) {
    int n = GetWindowTextLengthW(h);
    if (n <= 0) return "";
    var sb = new StringBuilder(n + 2);
    GetWindowTextW(h, sb, sb.Capacity);
    return sb.ToString();
  }
  public static IntPtr Find(string prefix) {
    IntPtr found = IntPtr.Zero;
    EnumWindows(delegate(IntPtr h, IntPtr p) {
      if (!IsWindowVisible(h)) return true;
      var t = Title(h);
      if (t != null && t.StartsWith(prefix)) { found = h; return false; }
      return true;
    }, IntPtr.Zero);
    return found;
  }
  public static bool Minimize(string prefix) {
    IntPtr h = Find(prefix);
    if (h == IntPtr.Zero) return false;
    return ShowWindow(h, 6);
  }
}
'@
    $script:winReady = $true
    return $true
  } catch { return $false }
}

# ---------------------------------------------------------------- 空闲自杀
# 用纯 C# 的定时器调用 HttpListener.Stop()，避免在计时器线程里跑脚本
try {
  Add-Type -AssemblyName System -ErrorAction SilentlyContinue
  Add-Type -AssemblyName System.Net.Http -ErrorAction SilentlyContinue
  Add-Type -TypeDefinition @'
using System;
using System.Threading;
using System.Net;
public class KPKill {
  static Timer _t;
  static HttpListener _l;
  public static void Bind(HttpListener l) { _l = l; }
  public static void Arm(int ms) {
    if (_t == null) _t = new Timer(delegate(object s) { try { if (_l != null) _l.Stop(); } catch {} }, null, ms, Timeout.Infinite);
    else _t.Change(ms, Timeout.Infinite);
  }
  public static void Disarm() { if (_t != null) _t.Change(Timeout.Infinite, Timeout.Infinite); }
}
'@
} catch {
  [System.IO.File]::WriteAllText((Join-Path $env:TEMP 'serve_err.log'), $_.Exception.Message, (New-Object System.Text.UTF8Encoding $false))
  exit 0
}

$http = New-Object System.Net.HttpListener
$http.Prefixes.Add("http://127.0.0.1:$Port/")
try { $http.Start() } catch { exit 0 }
[KPKill]::Bind($http)
[KPKill]::Arm(300000)     # 5 分钟没有请求 → 自己退出（页面每 2 秒会来一次，窗口开着就不会退）

function Send-Json($ctx, $obj, [int]$code = 200) {
  try {
    $res = $ctx.Response
    $res.Headers['Access-Control-Allow-Origin'] = '*'
    $res.Headers['Cache-Control'] = 'no-store'
    $json = $obj | ConvertTo-Json -Depth 8 -Compress
    $json = $json -replace "`u{2028}", '\u2028' -replace "`u{2029}", '\u2029'
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
    $res.StatusCode = $code
    $res.ContentType = 'application/json; charset=utf-8'
    $res.ContentLength64 = $bytes.Length
    $res.OutputStream.Write($bytes, 0, $bytes.Length)
    $res.Close()
  } catch { }
}

function Send-Text($ctx, [string]$text, [int]$code = 200) {
  try {
    $res = $ctx.Response
    $res.Headers['Access-Control-Allow-Origin'] = '*'
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($text)
    $res.StatusCode = $code
    $res.ContentType = 'text/plain; charset=utf-8'
    $res.ContentLength64 = $bytes.Length
    $res.OutputStream.Write($bytes, 0, $bytes.Length)
    $res.Close()
  } catch { }
}

# ---------------------------------------------------------------- 主循环
while ($true) {
  $ctx = $null
  try {
    $ctx = $http.GetContext()
  } catch {
    break     # 被空闲定时器 Stop 了，或被外部关闭
  }
  if (-not $ctx) { continue }

  try {
    [KPKill]::Arm(300000)
    $req = $ctx.Request
    $path = $req.Url.AbsolutePath

    # CORS 预检
    if ($req.HttpMethod -eq 'OPTIONS') {
      $res = $ctx.Response
      $res.Headers['Access-Control-Allow-Origin'] = '*'
      $res.Headers['Access-Control-Allow-Headers'] = '*'
      $res.Headers['Access-Control-Allow-Methods'] = 'GET,POST,OPTIONS'
      $res.Headers['Access-Control-Max-Age'] = '600'
      $res.StatusCode = 204
      $res.Close()
      continue
    }

    # 没有 Content-Length 也没有 chunked 的 POST：把请求体读干净，避免 411
    if ($req.HttpMethod -eq 'POST' -and $req.ContentLength64 -le 0 -and -not $req.Headers['Transfer-Encoding']) {
      try { $req.InputStream.CopyTo([System.IO.Stream]::Null) } catch { }
    }

    switch ($path) {
      '/state' {
        $scan = Get-Scanned
        $vidN = @($scan | Where-Object { $vidExt -contains $_.Extension.ToLower() }).Count
        Send-Json $ctx ([ordered]@{
          ok    = $true
          fp    = (Get-Fingerprint $scan)
          count = $scan.Count
          vids  = $vidN
          root  = $Folder
          t     = (Get-Date).ToString('HH:mm:ss')
        })
      }
      '/list' {
        Send-Json $ctx (Build-Manifest)
      }
      '/minimize' {
        $okMin = Init-Win
        $done = $false
        if ($okMin) { $done = [KPWin]::Minimize('浮窗 · ' + $FolderBase) }
        if (-not $done -and $okMin) { $done = [KPWin]::Minimize('浮窗') }
        Send-Json $ctx ([ordered]@{ ok = $done })
      }
      '/delete' {
        $rel = Get-Q $req.RawUrl 'rel'
        $okDel = $false
        $msg = ''
        if (-not $rel) {
          $msg = '缺少 rel'
        } else {
          $abs = Join-Path $Folder ($rel -replace '/','\')
          try {
            $fi = Get-Item -LiteralPath $abs -ErrorAction Stop
            if ($fi.PSIsContainer) { $msg = '这是文件夹，不删' }
            elseif (-not $fi.FullName.StartsWith($Folder)) { $msg = '越界路径' }
            else {
              Add-Type -AssemblyName Microsoft.VisualBasic -ErrorAction Stop
              [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile(
                $fi.FullName, 'OnlyErrorDialogs', 'SendToRecycleBin')
              $okDel = $true
            }
          } catch { $msg = $_.Exception.Message }
        }
        Send-Json $ctx ([ordered]@{ ok = $okDel; error = $msg })
      }
      '/upload' {
        $name = Get-Q $req.RawUrl 'name'
        $okUp = $false
        $msg = ''
        $saved = ''
        $size = 0
        $nm = SafeName $name
        if (-not $nm) {
          $msg = '文件名不合法'
        } else {
          try {
            $dst = Join-Path $Folder $nm
            if (Test-Path -LiteralPath $dst) {
              $base = [System.IO.Path]::GetFileNameWithoutExtension($nm)
              $ext  = [System.IO.Path]::GetExtension($nm)
              for ($i = 2; $i -lt 999; $i++) {
                $try = Join-Path $Folder ("{0}_{1}{2}" -f $base, $i, $ext)
                if (-not (Test-Path -LiteralPath $try)) { $dst = $try; break }
              }
            }
            $fs = [System.IO.File]::Create($dst)
            try { $req.InputStream.CopyTo($fs) } finally { $fs.Close() }
            $size = (Get-Item -LiteralPath $dst).Length
            if ($size -le 0) { Remove-Item -LiteralPath $dst -Force -ErrorAction SilentlyContinue; $msg = '空文件' }
            else { $okUp = $true; $saved = (RelOf $dst) }
          } catch { $msg = $_.Exception.Message }
        }
        Send-Json $ctx ([ordered]@{ ok = $okUp; error = $msg; saved = $saved; size = $size })
      }
      '/bye' {
        # 保留接口但不主动退出：同一文件夹的多个浮窗共用一个服务
        Send-Json $ctx ([ordered]@{ ok = $true })
      }
      default {
        Send-Text $ctx 'not found' 404
      }
    }
  } catch {
    try { $ctx.Response.Abort() } catch { }
  }
}

[KPKill]::Disarm()
try { $http.Stop(); $http.Close() } catch { }
exit 0
