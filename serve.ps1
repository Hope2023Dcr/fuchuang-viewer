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

# 探测视频编码，判断浏览器能不能直接播。
#
# 为什么需要它：原来 manifest 只看「缓存文件在不在」，
# 根本没问过视频本身是什么编码。结果 h264 视频（本来就能播）
# 只要有 ffmpeg 就被标成 pending → 页面永远显示「正在转码」→ 干等。
# worker 里虽然有白名单判断，但那是它自己进程内的事，从不回写给 manifest。
#
# 这里做同样的白名单判断，并在进程内缓存结果（按 路径+大小+时间 做键），
# 避免 page 每 2 秒轮询 /state 时反复调 ffmpeg 拖慢响应。
$script:codecCache = @{}

function Test-BrowserPlayable($f) {
  $key = "{0}|{1}|{2}" -f $f.FullName, $f.Length, $f.LastWriteTimeUtc.Ticks
  if ($script:codecCache.ContainsKey($key)) { return $script:codecCache[$key] }

  $canPlay = $false
  if ($Ffmpeg) {
    $prevE = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
      $probe = & $Ffmpeg -hide_banner -i $f.FullName 2>&1 | Out-String
    } catch {
      $probe = ''
    } finally {
      $ErrorActionPreference = $prevE
    }

    $vcodec = ''
    if ($probe -match 'Video:\s*([A-Za-z0-9_]+)') { $vcodec = $Matches[1].ToLower() }
    $tagHint = ''
    if ($probe -match '\b(avc1|hvc1|hev1|mp4v|divx|dx50|xvid|wmv3|vp08|vp09|av01)\b') {
      $tagHint = $Matches[1].ToLower()
    }

    # 浏览器能直接播的编码白名单（与 start-viewer.ps1 的 worker 保持一致）
    $browserOk = @('h264', 'vp8', 'vp9', 'av1', 'theora')
    if ($browserOk -contains $vcodec) { $canPlay = $true }
    elseif ($tagHint -eq 'avc1' -and $vcodec -eq '') { $canPlay = $true }
    elseif ($tagHint -in @('vp08','vp09','av01') -and $vcodec -eq '') { $canPlay = $true }
    # 探不出编码时保守处理：当作不能播，让它去转码（宁可多转一次，别看黑屏）
  }

  $script:codecCache[$key] = $canPlay
  return $canPlay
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
    $isPlayable = $false
    if ($kind -eq 'vid' -and $Ffmpeg) {
      $cp = Get-CachePath $f
      if (Test-Path -LiteralPath $cp) {
        # 有缓存 → 播缓存
        $playPath = $cp; $isConverted = $true; $isPlayable = $true
      } else {
        # 没缓存：先问这个编码浏览器能不能直接播。
        # 能播就直接播原文件 —— 不要标 pending，
        # 否则页面会一直显示「正在转码」而根本没有谁去转（h264 就是这种）。
        if (Test-BrowserPlayable $f) {
          $playPath = $f.FullName; $isPlayable = $true
        } else {
          $isPending = $true; $pending++
        }
      }
    }
    [void]$items.Add([ordered]@{
      name = $f.Name
      path = (RelOf $f.FullName)
      ext  = $e.TrimStart('.')
      kind = $kind
      url  = ([System.Uri]::new($playPath)).AbsoluteUri
      converted    = $isConverted
      pending      = $isPending
      playable     = $isPlayable
      # 没有 ffmpeg 时转不了，页面要如实告诉用户，而不是干等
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

# ---------------------------------------------------------------- 切换文件夹
$script:switching = $false
$script:switchResult = ''
$script:switchTicks = 0

# 换目录后立刻拉起转码 worker。不拉的话新目录里的视频就是黑屏 ——
# 原来那条浏览器选目录的路就是死在这里（后端根本不知道目录变了）。
function Start-TranscodeWorker([string]$dir) {
  $sv = Join-Path $ToolDir 'start-viewer.ps1'
  if (-not (Test-Path -LiteralPath $sv)) { return }
  $psExe = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
  if (-not (Test-Path -LiteralPath $psExe)) { $psExe = 'powershell.exe' }
  $wargs = @(
    '-NoProfile', '-ExecutionPolicy', 'Bypass',
    '-WindowStyle', 'Hidden',
    '-File', ('"' + $sv + '"'),
    '-Folder', ('"' + $dir + '"'),
    '-Worker'
  )
  if ($Recursive) { $wargs += '-Recursive' }
  try { Start-Process -FilePath $psExe -ArgumentList $wargs -WindowStyle Hidden | Out-Null } catch { }
}

# 真正执行切换：改全局目录 → 记住它 → 拉起转码 → 改窗口标题。
# 任何一步漏掉都会出现"换了目录但不对"：漏转码就是视频黑屏，
# 漏改标题就是置顶守护找不到窗口、置顶悄悄失效。
function Switch-Folder([string]$dir) {
  $resolved = $null
  try { $resolved = (Resolve-Path -LiteralPath $dir -ErrorAction Stop).Path } catch { return $false }
  if (-not $resolved) { return $false }
  if (-not (Test-Path -LiteralPath $resolved -PathType Container)) { return $false }

  $script:Folder = $resolved
  $script:FolderBase = Split-Path -Leaf $resolved
  $script:pinPrefix = '浮窗 · ' + $script:FolderBase
  $script:pickStart = $resolved

  # 记住这次选的目录，下次直接开它
  try {
    [System.IO.File]::WriteAllText(
      (Join-Path $RuntimeDir 'last-folder.txt'), $resolved,
      (New-Object System.Text.UTF8Encoding $false))
  } catch { }

  # 新目录的转码 worker 立刻拉起 —— 不拉就还是黑屏
  try { Start-TranscodeWorker $resolved } catch { }

  # 窗口标题跟着改，并用新前缀重新武装置顶守护
  try {
    if (Init-Win) { [void][KPWin]::Retitle($script:pinPrefix) }
    if (Init-Pin) {
      $want = [KPPin]::Wanted
      [void][KPPin]::Set($script:pinPrefix, $want)
    }
  } catch { }
  return $true
}

# 后台线程弹「浏览文件夹」对话框，选完把结果放回 $script:switchResult。
# 不能在 HTTP 线程上同步弹：那样整个服务会僵住，页面轮询全超时。
function Start-PickerThread {
  $psExe = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
  if (-not (Test-Path -LiteralPath $psExe)) { $psExe = 'powershell.exe' }

  # 结果先写临时文件，再回到监听循环里读 —— 跨进程只能这么传
  $resFile = Join-Path $RuntimeDir 'switch-result.txt'
  Remove-Item -LiteralPath $resFile -Force -ErrorAction SilentlyContinue
  $startDir = if ($script:pickStart) { $script:pickStart } else { $script:Folder }

  # 选目录的起始位置：停在「项目集合层」，也就是 盘:\工作文件 这一层。
  #
  # 为什么不能只提一级：项目都是 盘:\工作文件\<项目名>\<子目录> 这个结构，
  # 浮窗通常开在 <子目录>（比如「现场资料」）。
  #   不提   → 停在当前子目录，想换项目得自己往回退；
  #   提一级 → 停在 <项目名>，里面只有「贴图/现场资料」本项目的东西，
  #            换不了项目，等于白提（老板实测反馈：还要再提一级）；
  #   提到 \工作文件 → 所有项目一眼全在，这才是真能「换」的地方。
  #
  # 但不能死提两级 —— 如果当前已经开在项目根（E:\工作文件\某项目），
  # 硬提两级会越到 E:\，反而找不到项目了。
  # 所以规则是：优先停在 \工作文件 这一层；找不到就提一级；再不行就不动。
  try {
    $cands = New-Object System.Collections.ArrayList
    $p = $startDir
    for ($k = 0; $k -lt 3; $k++) {
      $up = Split-Path -Parent $p
      if (-not $up) { break }
      if (-not (Test-Path -LiteralPath $up -PathType Container)) { break }
      $p = $up
      [void]$cands.Add($p)
    }
    # 优先命中名字叫「工作文件」的祖先层（老板的项目都放在这一层）
    $hit = $null
    if ((Split-Path -Leaf $startDir) -eq '工作文件') {
      # 已经就开在集合层上，再往上退反而会丢掉项目列表 → 原地不动
      $hit = $startDir
    } else {
      foreach ($c in $cands) {
        if ((Split-Path -Leaf $c) -eq '工作文件') { $hit = $c; break }
      }
    }
    if ($hit) {
      $startDir = $hit
    } elseif ($cands.Count -ge 2) {
      # 没有「工作文件」这种集合层：退一步，提两级的效果通常仍最有用
      $startDir = $cands[1]
    } elseif ($cands.Count -eq 1) {
      $startDir = $cands[0]
    }
    # 一条候选都没有（已在盘根）→ 保持原样
  } catch { }

  # 起始目录（已是「上一级」）用 Base64 直接编进子进程脚本，不走环境变量。
  # 环境变量在跨进程时对中文路径不可靠 —— 实测传过去后 Test-Path 判假，
  # 对话框就退回「此电脑」根列表，等于没定位。Base64 只含 ASCII，稳。
  $startB64 = ''
  try { $startB64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($startDir)) } catch { }

  # 用 Windows 现代文件夹选择器（IFileOpenDialog + FOS_PICKFOLDERS），
  # 不用 WinForms 的 FolderBrowserDialog。后者是 SHBrowseForFolder 老控件，
  # 实测设了 SelectedPath 也只把窗口开在「此电脑」，深目录根本不展开。
  # 现代选择器还自带地址栏（可直接粘路径）和左侧导航，找目录快得多。
  $code = @'
Add-Type -AssemblyName System.Windows.Forms | Out-Null

$cs = @"
using System;
using System.Runtime.InteropServices;
public class KPicker {
  [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
  [ComImport, Guid("DC1C5A9C-E88A-4dde-A5A1-60F82A20AEF7"), ClassInterface(ClassInterfaceType.None)] class FileOpenDialogRCW { }
  [ComImport, Guid("d57c7288-d4ad-4768-be02-9d969532d960"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IFileOpenDialog {
    [PreserveSig] int Show(IntPtr parent);
    void SetFileTypes(uint cFileTypes, IntPtr rgFilterSpec);
    void SetFileTypeIndex(uint iFileType);
    void GetFileTypeIndex(out uint piFileType);
    void Advise(IntPtr pfde, out uint pdwCookie);
    void Unadvise(uint dwCookie);
    void SetOptions(uint fos);
    void GetOptions(out uint pfos);
    void SetDefaultFolder(IShellItem psi);
    void SetFolder(IShellItem psi);
    void GetFolder(out IShellItem ppsi);
    void GetCurrentSelection(out IShellItem ppsi);
    void SetFileName([MarshalAs(UnmanagedType.LPWStr)] string pszName);
    void GetFileName([MarshalAs(UnmanagedType.LPWStr)] out string pszName);
    void SetTitle([MarshalAs(UnmanagedType.LPWStr)] string pszTitle);
    void SetOkButtonLabel([MarshalAs(UnmanagedType.LPWStr)] string pszText);
    void SetFileNameLabel([MarshalAs(UnmanagedType.LPWStr)] string pszLabel);
    void GetResult(out IShellItem ppsi);
  }
  [ComImport, Guid("43826d1e-e718-42ee-bc55-a1e261c37bfe"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IShellItem {
    void BindToHandler(IntPtr pbc, ref Guid bhid, ref Guid riid, out IntPtr ppv);
    void GetParent(out IShellItem ppsi);
    void GetDisplayName(uint sigdnName, [MarshalAs(UnmanagedType.LPWStr)] out string ppszName);
    void GetAttributes(uint sfgaoMask, out uint psfgaoAttribs);
    void Compare(IShellItem psi, uint hint, out int piOrder);
  }
  const uint FOS_PICKFOLDERS = 0x20;
  const uint FOS_FORCEFILESYSTEM = 0x40;
  const uint SIGDN_FILESYSPATH = 0x80058000;

  public static string Pick(string startDir, string title) {
    var dlg = (IFileOpenDialog)new FileOpenDialogRCW();
    uint opts; dlg.GetOptions(out opts);
    dlg.SetOptions(opts | FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM);
    dlg.SetTitle(title);
    if (!string.IsNullOrEmpty(startDir) && System.IO.Directory.Exists(startDir)) {
      Guid g = new Guid("43826d1e-e718-42ee-bc55-a1e261c37bfe");
      IShellItem item;
      if (SHCreateItemFromParsingName(startDir, IntPtr.Zero, ref g, out item) == 0) dlg.SetFolder(item);
    }
    int hr = dlg.Show(GetForegroundWindow());
    if (hr != 0) return "";
    IShellItem res; dlg.GetResult(out res);
    string path; res.GetDisplayName(SIGDN_FILESYSPATH, out path);
    return path;
  }
  [DllImport("shell32.dll", CharSet=CharSet.Unicode)]
  static extern int SHCreateItemFromParsingName(string pszPath, IntPtr pbc, ref Guid riid, out IShellItem ppv);
}
"@
Add-Type -TypeDefinition $cs -Language CSharp

$start = ''
try { $start = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('__KP_START_B64__')) } catch { }
# 目录选择器拿不到时就退回整盘根，至少不崩
$out = ''
try { $out = [KPicker]::Pick($start, '选择要查看的文件夹') } catch { $out = '' }
[System.IO.File]::WriteAllText($env:KP_OUT, $out, (New-Object System.Text.UTF8Encoding $false))
'@
  $code = $code.Replace('__KP_START_B64__', $startB64)
  $tmpPs = Join-Path $RuntimeDir 'pick.ps1'
  try {
    [System.IO.File]::WriteAllText($tmpPs, $code, (New-Object System.Text.UTF8Encoding $true))
  } catch { $script:switching = $false; return }

  # 结果文件路径仍是纯 ASCII 运行目录，环境变量传它没问题
  $env:KP_OUT = $resFile
  try {
    Start-Process -FilePath $psExe -ArgumentList @(
      '-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA',
      '-WindowStyle', 'Hidden', '-File', ('"' + $tmpPs + '"')
    ) -WindowStyle Hidden | Out-Null
  } catch {
    $script:switching = $false
    return
  }

  # 在监听循环里盯着结果文件；选完/取消后落回 switchResult
  $script:switchWatch = [hashtable]::Synchronized(@{ file = $resFile; ticks = 0 })
}

# 每次请求进来时顺手看一眼选择框有没有结果（不额外起线程，最省事）
function Poll-Picker {
  if (-not $script:switching) { return }
  $resFile = Join-Path $RuntimeDir 'switch-result.txt'
  if (-not (Test-Path -LiteralPath $resFile)) {
    $script:switchTicks++
    # 5 分钟还没结果就当放弃，避免卡住"正在选择"状态
    if ($script:switchTicks -gt 3600) { $script:switching = $false; $script:switchResult = '__CANCEL__'; $script:switchTicks = 0 }
    return
  }
  $script:switchTicks = 0
  $val = ''
  try { $val = [System.IO.File]::ReadAllText($resFile, [System.Text.Encoding]::UTF8) } catch { }
  Remove-Item -LiteralPath $resFile -Force -ErrorAction SilentlyContinue
  $script:switching = $false
  if ([string]::IsNullOrWhiteSpace($val)) {
    $script:switchResult = '__CANCEL__'
  } else {
    $val = $val.Trim()
    if (Switch-Folder $val) { $script:switchResult = $val } else { $script:switchResult = '__CANCEL__' }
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
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern bool SetWindowTextW(IntPtr h, string s);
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
  // 换文件夹后改窗口标题。置顶守护是按标题前缀找窗口的，
  // 标题不跟着变，守护就一直找不到窗口，置顶掉了也不会补。
  public static bool Retitle(string newTitle) {
    // 按当前标题前缀找不到时，退回按 Edge app 窗口的通用特征找
    IntPtr h = Find("浮窗");
    if (h == IntPtr.Zero) return false;
    return SetWindowTextW(h, newTitle);
  }
}
'@
    $script:winReady = $true
    return $true
  } catch { return $false }
}

# ---------------------------------------------------------------- 置顶（含自动守护）
# 为什么不靠独立的「守护置顶.ps1」：那个脚本由启动器在拉完 Edge 后派生，
# 但启动器判定 $pinned 的时刻远早于窗口真正出现（Edge 冷启动要 1~3 秒），
# 条件几乎不成立 → 守护进程一次都没起来过，置顶掉了自然没人补。
# 本服务与窗口同生命周期（窗口关掉 5 分钟无请求即退出），放这里不会漏。
#
# 守护必须在纯 C# 的 Timer 里跑：PowerShell 的 Timer 回调落在非运行空间线程上，
# 在那里执行脚本会失败。所以整个「查 + 补」都封装成 C# 静态方法，
# 回调里只碰 P/Invoke，与 KPKill 同一套路。
$script:pinReady = $false
$script:pickStart = ''
$pinPrefix = '浮窗 · ' + $FolderBase

function Init-Pin {
  if ($script:pinReady) { return $true }
  try {
    Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Threading;
using System.Runtime.InteropServices;
public class KPPin {
  delegate bool EnumProc(IntPtr h, IntPtr p);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr p);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetWindowTextW(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] static extern int GetWindowTextLengthW(IntPtr h);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr h, int i);
  [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint f);

  const int GWL_EX = -20;
  const int EX_TOPMOST = 0x8;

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

  public static bool IsTop(IntPtr h) {
    return h != IntPtr.Zero && (GetWindowLong(h, GWL_EX) & EX_TOPMOST) != 0;
  }

  static bool Pin(IntPtr h)   { return SetWindowPos(h, new IntPtr(-1), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010); }
  static bool Unpin(IntPtr h) { return SetWindowPos(h, new IntPtr(-2), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010); }

  // 当前实际是否置顶（每次都重新找窗口，Edge 换渲染进程会换 HWND）
  public static bool Current(string prefix) { return IsTop(Find(prefix)); }
  public static bool Exists(string prefix)  { return Find(prefix) != IntPtr.Zero; }

  static volatile bool _wanted = true;
  static string _prefix = "";
  static Timer _guard = null;
  static System.DateTime _lastManual = System.DateTime.MinValue;

  // 用户手动切换。返回切换后是否处于置顶。
  public static bool Set(string prefix, bool on) {
    IntPtr h = Find(prefix);
    _prefix = prefix;
    _wanted = on;
    _lastManual = System.DateTime.UtcNow;
    if (h == IntPtr.Zero) return false;
    if (on) Pin(h); else Unpin(h);
    // 取消置顶后系统可能仍残留 topmost 标志，强制再抹一次
    if (!on) { Unpin(h); }
    return IsTop(h);
  }

  // 用户刚手动操作过的宽限期：这段时间内守护不要插手，
  // 否则取消置顶会被下一轮守护立刻补回来，用户会觉得按钮失灵。
  static bool InManualGrace() {
    return (System.DateTime.UtcNow - _lastManual).TotalMilliseconds < 3000;
  }

  // 守护：想置顶就补回来；用户手动取消后不动它。
  public static void StartGuard(string prefix, int ms) {
    _prefix = prefix;
    _wanted = true;
    if (_guard != null) return;          // 同一进程只起一个
    _guard = new Timer(delegate(object s) {
      try {
        if (!_wanted) return;
        if (InManualGrace()) return;
        IntPtr h = Find(_prefix);
        if (h != IntPtr.Zero && !IsTop(h)) Pin(h);
      } catch { }
    }, null, ms, ms);
  }

  public static bool Wanted { get { return _wanted; } }
}
'@
    $script:pinReady = $true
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

# 单例：端口被占说明同一文件夹已有服务在跑，直接退出。
# 不加这个检查会出现两个 serve.ps1 各带一份守护，互相把置顶设置覆盖回去，
# 表现就是「点了取消置顶又被补上」「掉了补不回来」。
# 注意上面 $http.Start() 已能挡住重复，但 Start 之后要再核一次端口归属，
# 防止复用端口文件时连到旧进程。
# 注意：New-Object 不接受「构造参数 + 字符串拼接」这种写法
# （New-Object X($a, 'b' + $c) 会把 $c 当成 PSReference 参数而报错，
#  这里是致命错误 —— 整个服务起不来，窗口打开后一片空白）。
# 必须用 ::new() 或 -ArgumentList 显式传数组。
$mtxName = 'Global\FuchuangServe_' + $Port
$singletonMtx = [System.Threading.Mutex]::new($false, $mtxName)
$singletonOwned = $false
try { $singletonOwned = $singletonMtx.WaitOne(0) } catch { $singletonOwned = $true }
if (-not $singletonOwned) {
  try { $http.Stop(); $http.Close() } catch { }
  try { $singletonMtx.Dispose() } catch { }
  exit 0
}

[KPKill]::Bind($http)
[KPKill]::Arm(300000)     # 5 分钟没有请求 → 自己退出（页面每 2 秒会来一次，窗口开着就不会退）

# 起守护：每 800ms 检查一次，掉了就补。窗口没出现时只是空转，无副作用。
if (Init-Pin) {
  try { [KPPin]::StartGuard($pinPrefix, 800) } catch { }
}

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
        # 顺手看一眼目录选择框有没有结果：借用页面每 2 秒一次的轮询来收结果，
        # 不用额外线程、也不会漏掉用户选完的那一刻。
        Poll-Picker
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
      '/switch' {
        # GET /switch            弹系统目录选择框（异步），页面随后轮询 /switch/poll
        # GET /switch?path=...   直接切到指定目录（供右键菜单等外部调用）
        #
        # 为什么必须走服务端选目录，而不是页面里的 <input webkitdirectory>：
        # 那个是让浏览器在本地读目录 —— ① Edge 会弹「是否将 N 个文件上传到此站点」；
        # ② 后端根本不知道目录变了，转码 worker 不启动 → 视频全黑。
        # 交给服务端选，浏览器只是旁观者，两个毛病一起消失。
        #
        # 为什么必须异步：这里是 HTTP 监听循环，同步等用户点鼠标的话，
        # 页面每 2 秒的 /state 轮询会全部超时，界面看起来像卡死。
        $newPath = Get-Q $req.RawUrl 'path'
        if ($newPath) {
          $resolved = $null
          try { $resolved = (Resolve-Path -LiteralPath $newPath -ErrorAction Stop).Path } catch { }
          if (-not $resolved -or -not (Test-Path -LiteralPath $resolved -PathType Container)) {
            Send-Json $ctx ([ordered]@{ ok = $false; err = '目录不存在'; root = $Folder })
          } else {
            Switch-Folder $resolved
            Send-Json $ctx ([ordered]@{ ok = $true; root = $Folder; manifest = (Build-Manifest) })
          }
        } elseif ($script:switching) {
          Send-Json $ctx ([ordered]@{ ok = $false; busy = $true; root = $Folder })
        } else {
          $script:switching = $true
          $script:switchResult = ''
          Start-PickerThread
          Send-Json $ctx ([ordered]@{ ok = $true; picking = $true; root = $Folder })
        }
      }
      '/switch/poll' {
        if ($script:switching) {
          Send-Json $ctx ([ordered]@{ ok = $false; pending = $true; root = $Folder })
        } elseif ($script:switchResult -eq '__CANCEL__') {
          $script:switchResult = ''
          Send-Json $ctx ([ordered]@{ ok = $false; cancelled = $true; root = $Folder })
        } elseif ($script:switchResult) {
          $script:switchResult = ''
          Send-Json $ctx ([ordered]@{ ok = $true; cancelled = $false; root = $Folder; manifest = (Build-Manifest) })
        } else {
          Send-Json $ctx ([ordered]@{ ok = $false; idle = $true; root = $Folder })
        }
      }
      '/pin' {
        # GET /pin            查当前状态
        # GET /pin?on=1|0     置顶 / 取消置顶
        # 每次都用实测结果回答，页面据此决定按钮亮还是灰 —— 不靠猜。
        $okPin = Init-Pin
        $on = Get-Q $req.RawUrl 'on'
        $state = $false
        if ($okPin) {
          if ($on -eq '1' -or $on -eq '0') {
            [void][KPPin]::Set($pinPrefix, ($on -eq '1'))
            Start-Sleep -Milliseconds 60
          }
          $state = [KPPin]::Current($pinPrefix)
        }
        Send-Json $ctx ([ordered]@{
          ok     = ($okPin -and [KPPin]::Exists($pinPrefix))
          pinned = $state
          wanted = $(if ($on -eq '1') { $true } elseif ($on -eq '0') { $false } else { $state })
        })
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
try { $singletonMtx.ReleaseMutex() } catch { }
try { $singletonMtx.Dispose() } catch { }
exit 0
