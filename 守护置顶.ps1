<#
  守护置顶 —— 保证指定的窗口一直浮在最上层

  为什么需要独立文件：浮窗.ps1 只是启动器，把 Edge 拉起来之后就退出了。
  它进程里的守护线程会跟着进程一起消失，所以守护必须由一个常驻的独立进程来做。

  用法（由 浮窗.ps1 自动调用，一般不用手工跑）：
    .\守护置顶.ps1 -Handle 0xD09E6
    .\守护置顶.ps1 -TitleMatch "浮窗 · 现场资料"

  行为：
    每 1 秒检查一次目标窗口是否还是 TopMost，掉了就补回来。
    窗口被关掉（不再可见）就自动退出，不留僵尸进程。
#>
[CmdletBinding()]
param(
  [string]$Handle = "",
  [string]$TitleMatch = "",
  [int]$IntervalMs = 1000,
  [int]$MaxMinutes = 720
)

$ErrorActionPreference = 'SilentlyContinue'

Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Runtime.InteropServices;

public class TopGuard {
  public delegate bool EnumWindowsProc(IntPtr h, IntPtr p);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc cb, IntPtr p);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr h, int i);
  [DllImport("user32.dll", SetLastError=true)] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint f);

  const int GWL_EX = -20;
  const int EX_TOPMOST = 0x8;

  public static bool IsTop(IntPtr h) { return (GetWindowLong(h, GWL_EX) & EX_TOPMOST) != 0; }

  public static bool Pin(IntPtr h) {
    return SetWindowPos(h, new IntPtr(-1), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010);
  }

  public static bool Alive(IntPtr h) { return h != IntPtr.Zero && IsWindowVisible(h); }

  // 按标题重新找窗口：Edge 换标签页/换进程后 HWND 可能变，光靠旧句柄会失联
  public static IntPtr FindByTitle(string needle) {
    IntPtr found = IntPtr.Zero;
    int best = 0;
    EnumWindows((h, p) => {
      if (!IsWindowVisible(h)) return true;
      var sb = new StringBuilder(512);
      GetWindowText(h, sb, 512);
      if (sb.ToString().IndexOf(needle, StringComparison.OrdinalIgnoreCase) < 0) return true;
      RECT r; GetWindowRect(h, out r);
      int area = (r.R - r.L) * (r.B - r.T);
      if (area > best) { best = area; found = h; }
      return true;
    }, IntPtr.Zero);
    return found;
  }

  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
}
'@

# 解析句柄：接受 0x 十六进制 或 十进制
$h = [IntPtr]::Zero
if ($Handle) {
  try {
    if ($Handle -match '^0[xX]') { $h = [IntPtr]::new([Convert]::ToInt64($Handle.Substring(2), 16)) }
    else { $h = [IntPtr]::new([Int64]$Handle) }
  } catch { exit 0 }
}

$deadline = (Get-Date).AddMinutes($MaxMinutes)
$lostCount = 0

while ((Get-Date) -lt $deadline) {
  # 句柄失效就按标题重新找（Edge 内部换渲染进程时会换 HWND）
  if (-not [TopGuard]::Alive($h)) {
    if ($TitleMatch) {
      $nh = [TopGuard]::FindByTitle($TitleMatch)
      if ($nh -ne [IntPtr]::Zero) { $h = $nh; $lostCount = 0 }
      else {
        $lostCount++
        # 连续 30 秒（30 次）都找不到，认为窗口已被关闭，退出
        if ($lostCount -ge 30) { exit 0 }
        Start-Sleep -Milliseconds $IntervalMs
        continue
      }
    } else {
      # 没有标题可回退，窗口没了就退出
      exit 0
    }
  }

  if (-not [TopGuard]::IsTop($h)) { [void][TopGuard]::Pin($h) }

  Start-Sleep -Milliseconds $IntervalMs
}

exit 0
