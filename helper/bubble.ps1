# dsh-wuwa-bubble WPF 对话气泡窗（由 DSH 插件的 Host 进程启动）
# 只读 StatePath；按钮操作追加到 ActionPath。窗口独立、置顶、无边框、不抢焦点。
param(
    [Parameter(Mandatory = $true)][string]$StatePath,
    [Parameter(Mandatory = $true)][string]$ActionPath,
    [string]$ReadyPath = '',
    [string]$LogPath = '',
    [string]$InstanceId = ''
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Xaml

try {
    Add-Type @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class DshWuwaNative {
    [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr hWnd, int nIndex);
    [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr hWnd, int nIndex, int dwNewLong);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr hWnd);
    [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool GetCursorPos(out DshPoint p);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr hWnd, out DshRect r);
    [DllImport("user32.dll")] private static extern IntPtr MonitorFromWindow(IntPtr hWnd, uint flags);
    [DllImport("user32.dll", EntryPoint = "GetMonitorInfoW")] private static extern bool GetMonitorInfo(IntPtr hWnd, ref DshMonitorInfo mi);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetClassName(IntPtr hWnd, StringBuilder sb, int n);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowTextLength(IntPtr hWnd);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, StringBuilder sb, int n);
    [StructLayout(LayoutKind.Sequential)] public struct DshRect { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] public struct DshPoint { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)] public struct DshMonitorInfo { public int cbSize; public DshRect rcMonitor; public DshRect rcWork; public uint dwFlags; }
    private delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] private static extern bool EnumWindows(EnumWindowsProc cb, IntPtr lParam);
    public static IntPtr FindDshWindow() {
        IntPtr first = IntPtr.Zero;
        EnumWindows(delegate(IntPtr h, IntPtr l) {
            int len = GetWindowTextLength(h);
            if (len <= 0) return true;
            StringBuilder sb = new StringBuilder(len + 2);
            GetWindowText(h, sb, sb.Capacity);
            string t = sb.ToString();
            if (t.IndexOf("DeepSeek Harness", StringComparison.OrdinalIgnoreCase) >= 0) {
                if (IsWindowVisible(h)) { first = h; return false; }
                if (first == IntPtr.Zero) first = h;
            }
            return true;
        }, IntPtr.Zero);
        return first;
    }
    public static bool ActivateDshWindow() {
        IntPtr h = FindDshWindow();
        if (h == IntPtr.Zero) return false;
        if (IsIconic(h)) ShowWindow(h, 9); else ShowWindow(h, 5);
        ShowWindow(h, 5);
        BringWindowToTop(h);
        SetForegroundWindow(h);
        return true;
    }
    public static bool IsFullscreenAppForeground() {
        IntPtr h = GetForegroundWindow();
        if (h == IntPtr.Zero) return false;
        StringBuilder tb = new StringBuilder(512);
        GetWindowText(h, tb, tb.Capacity);
        string title = tb.ToString();
        if (title.IndexOf("DeepSeek Harness", StringComparison.OrdinalIgnoreCase) >= 0 ||
            title.IndexOf("Wuwa Tappo", StringComparison.OrdinalIgnoreCase) >= 0 ||
            title.IndexOf("DSH Wuwa", StringComparison.OrdinalIgnoreCase) >= 0) return false;
        StringBuilder cb = new StringBuilder(256);
        GetClassName(h, cb, cb.Capacity);
        string cls = cb.ToString();
        if (cls == "Progman" || cls == "WorkerW" || cls == "Shell_TrayWnd" || cls == "Shell_SecondaryTrayWnd") return false;
        DshRect r;
        if (!GetWindowRect(h, out r)) return false;
        IntPtr mon = MonitorFromWindow(h, 2);
        DshMonitorInfo mi = new DshMonitorInfo();
        mi.cbSize = Marshal.SizeOf(typeof(DshMonitorInfo));
        if (!GetMonitorInfo(mon, ref mi)) return false;
        int tol = 4;
        return r.Left <= mi.rcMonitor.Left + tol && r.Top <= mi.rcMonitor.Top + tol &&
               r.Right >= mi.rcMonitor.Right - tol && r.Bottom >= mi.rcMonitor.Bottom - tol;
    }
}
'@
} catch {}

function Write-Log([string]$text) {
    if (-not $LogPath) { return }
    try {
        $stamp = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss.fff')
        [IO.File]::AppendAllText($LogPath, "[$stamp] $text`n", (New-Object System.Text.UTF8Encoding($false)))
    } catch {}
}

try {
    $xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="DSH Wuwa Bubble" Width="230" SizeToContent="Height"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        ResizeMode="NoResize" ShowInTaskbar="False" Topmost="True" ShowActivated="False"
        WindowStartupLocation="Manual" UseLayoutRounding="True" SnapsToDevicePixels="True">
  <Grid Margin="10">
    <Grid.Resources>
      <Style x:Key="PillButton" TargetType="Button">
        <Setter Property="FontFamily" Value="Microsoft YaHei UI"/>
        <Setter Property="FontSize" Value="11.5"/>
        <Setter Property="FontWeight" Value="SemiBold"/>
        <Setter Property="Cursor" Value="Hand"/>
        <Setter Property="Template">
          <Setter.Value>
            <ControlTemplate TargetType="Button">
              <Border x:Name="Bd" Background="{TemplateBinding Background}"
                      BorderBrush="{TemplateBinding BorderBrush}"
                      BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="11">
                <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
              </Border>
              <ControlTemplate.Triggers>
                <Trigger Property="IsMouseOver" Value="True">
                  <Setter TargetName="Bd" Property="Opacity" Value="0.88"/>
                </Trigger>
                <Trigger Property="IsPressed" Value="True">
                  <Setter TargetName="Bd" Property="Opacity" Value="0.72"/>
                </Trigger>
                <Trigger Property="IsEnabled" Value="False">
                  <Setter TargetName="Bd" Property="Opacity" Value="0.48"/>
                </Trigger>
              </ControlTemplate.Triggers>
            </ControlTemplate>
          </Setter.Value>
        </Setter>
      </Style>
    </Grid.Resources>
    <Border x:Name="Card" Background="#FFFFFF" CornerRadius="16" BorderBrush="#E5E7EB" BorderThickness="1"
            Padding="12,10,10,9" SnapsToDevicePixels="True">
      <Border.Effect>
        <DropShadowEffect BlurRadius="16" ShadowDepth="3" Direction="270" Opacity="0.22" Color="#000000"/>
      </Border.Effect>
      <StackPanel>
        <Grid>
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <TextBlock x:Name="TitleText" FontFamily="Microsoft YaHei UI" FontWeight="Bold" FontSize="15.5"
                     Foreground="#111827" TextWrapping="NoWrap" TextTrimming="CharacterEllipsis" VerticalAlignment="Center"/>
          <Border x:Name="StatusBadge" Grid.Column="1" Width="18" Height="18" CornerRadius="9" Cursor="Hand"
                  Background="#DCFCE7" Margin="10,1,0,0" VerticalAlignment="Top">
            <TextBlock x:Name="StatusIcon" Text="✓" FontFamily="Microsoft YaHei UI" FontSize="9" FontWeight="Bold"
                       Foreground="#16A34A" HorizontalAlignment="Center" VerticalAlignment="Center" TextAlignment="Center"/>
          </Border>
        </Grid>
        <TextBlock x:Name="BodyText" Margin="0,4,0,0" FontFamily="Microsoft YaHei UI" FontSize="12.5"
                   Foreground="#4B5563" TextWrapping="Wrap" LineHeight="18" LineStackingStrategy="BlockLineHeight"
                   MaxHeight="54" TextTrimming="CharacterEllipsis"/>
        <StackPanel x:Name="ApprovalButtons" Orientation="Horizontal" Margin="0,8,0,0" Visibility="Collapsed">
          <Button x:Name="DenyButton" Content="拒绝" Width="76" Height="28" Margin="0,0,6,0"
                  Style="{StaticResource PillButton}" Background="#F3F4F6" BorderBrush="#E5E7EB" BorderThickness="1"
                  Foreground="#374151"/>
          <Button x:Name="AllowButton" Content="允许这一次" Width="106" Height="28"
                  Style="{StaticResource PillButton}" Background="#16A34A" BorderBrush="#16A34A" BorderThickness="1"
                  Foreground="#FFFFFF"/>
        </StackPanel>
        <Grid x:Name="FooterRow" Margin="0,3,0,0">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <TextBlock x:Name="MetaText" FontFamily="Microsoft YaHei UI" FontSize="10.5" Foreground="#9CA3AF"
                     VerticalAlignment="Center" TextWrapping="NoWrap" TextTrimming="CharacterEllipsis"/>
        </Grid>
      </StackPanel>
    </Border>
  </Grid>
</Window>
'@

    $win = [System.Windows.Markup.XamlReader]::Parse($xaml)
    $card = $win.FindName('Card')
    $titleText = $win.FindName('TitleText')
    $bodyText = $win.FindName('BodyText')
    $statusBadge = $win.FindName('StatusBadge')
    $statusIcon = $win.FindName('StatusIcon')
    $approvalButtons = $win.FindName('ApprovalButtons')
    $allowButton = $win.FindName('AllowButton')
    $denyButton = $win.FindName('DenyButton')
    $footerRow = $win.FindName('FooterRow')
    $metaText = $win.FindName('MetaText')

    $badgeXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="DSH Wuwa Fish Badge" Width="32" Height="32" SizeToContent="Manual"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        ResizeMode="NoResize" ShowInTaskbar="False" Topmost="True" ShowActivated="False"
        WindowStartupLocation="Manual" UseLayoutRounding="True" SnapsToDevicePixels="True">
  <Grid Margin="4">
    <Image x:Name="FishIcon" Width="24" Height="24" Stretch="Uniform" Cursor="Hand">
      <Image.Effect>
        <DropShadowEffect BlurRadius="12" ShadowDepth="2" Direction="270" Opacity="0.30" Color="#000000"/>
      </Image.Effect>
    </Image>
  </Grid>
</Window>
'@
    $badge = [System.Windows.Markup.XamlReader]::Parse($badgeXaml)
    $fishBubble = $badge.FindName('FishIcon')
    try {
        $iconPath = Join-Path $PSScriptRoot 'deepseek.png'
        $fishBubble.Source = New-Object System.Windows.Media.Imaging.BitmapImage([Uri]$iconPath)
        $fishBubble.Clip = New-Object System.Windows.Media.EllipseGeometry((New-Object System.Windows.Point(12,12)),12,12)
    } catch { Write-Log ('icon load error: ' + $_.Exception.Message) }

    $script:state = $null
    $script:lastStateText = ''
    $script:lastContentKey = ''
    $script:balanceView = $false
    $script:lastStatus = ''
    $script:keepOpenAfterDismiss = $false
    $script:lastBadgeIcon = ''
    $script:lastDismissAt = [DateTime]::MinValue
    $script:lastSoundApprovalId = ''
    $script:lastInteractionAt = [DateTime]::MinValue
    $script:lastExtendAt = [DateTime]::MinValue
    $script:anchorPath = Join-Path (Split-Path -Parent $StatePath) 'anchor.json'
    $script:anchor = $null
    $script:anchorDirty = $false
    $script:lastAnchorSaveAt = [DateTime]::MinValue
    $script:dragging = $false
    $script:dragMoved = $false
    $script:dragStartCursor = $null
    $script:dragStartAnchor = $null
    $script:lastTurnKey = ''
    $script:actionPendingFor = ''
    $script:userOpen = $true
    $script:idleOpen = $false
    $script:prevActive = $false
    $script:gameMode = $false
    $script:lastApprovalId = ''
    $script:app = New-Object System.Windows.Application
    $script:app.ShutdownMode = [System.Windows.ShutdownMode]::OnExplicitShutdown

    $utf8 = New-Object System.Text.UTF8Encoding($false)

    function Fmt-Money($v) {
        if ($null -eq $v) { return '—' }
        return ('{0:N2}' -f [double]$v)
    }

    function Get-CurrencySymbol([string]$currency) {
        $c = ($currency + '').ToUpperInvariant()
        if ($c -eq 'CNY' -or $c -eq 'RMB') { return '¥' }
        if ($c -eq 'USD') { return '$' }
        if (-not $c) { return '¥' }
        return ($c + ' ')
    }

    function Play-NotificationSound([string]$kind) {
        try {
            $wav = Join-Path $env:WINDIR 'Media\Windows Notify System Generic.wav'
            if (Test-Path -LiteralPath $wav) {
                $player = New-Object System.Media.SoundPlayer $wav
                $script:soundPlayer = $player
                $player.Play()
            } elseif ($kind -eq 'approval') {
                [System.Media.SystemSounds]::Exclamation.Play()
            } else {
                [System.Media.SystemSounds]::Asterisk.Play()
            }
        } catch { Write-Log ('sound error: ' + $_.Exception.Message) }
    }

    function Open-Dsh {
        try { if ([DshWuwaNative]::ActivateDshWindow()) { return } } catch { Write-Log ('activate DSH error: ' + $_.Exception.Message) }
        $exe = ''
        try { if ($script:state -and $script:state.dshExe) { $exe = [string]$script:state.dshExe } } catch {}
        if (-not $exe -or -not (Test-Path -LiteralPath $exe)) {
            $guess = Join-Path $env:LOCALAPPDATA 'Programs\DeepSeek Harness\DeepSeek Harness.exe'
            if (Test-Path -LiteralPath $guess) { $exe = $guess }
        }
        if ($exe -and (Test-Path -LiteralPath $exe)) {
            try { Start-Process -FilePath $exe -ErrorAction Stop | Out-Null; Write-Log ('launched DSH: ' + $exe) } catch { Write-Log ('launch DSH error: ' + $_.Exception.Message) }
        } else { Write-Log 'DSH exe path not found' }
    }

    function Get-TargetOpacity {
        # 与 WuwaTappo 游戏模式下的 .pet-dock 透明度一致（当前为 0.2）。
        if ($script:gameMode) { return 0.2 }
        return 1.0
    }

    function Set-ClickThrough($w, [bool]$on) {
        try { $w.IsHitTestVisible = (-not $on) } catch {}
        try {
            $h = (New-Object System.Windows.Interop.WindowInteropHelper($w)).Handle
            if ($h -ne [IntPtr]::Zero) {
                $ex = [DshWuwaNative]::GetWindowLong($h, -20)
                if ($on) { $ex = $ex -bor 0x20 } else { $ex = $ex -band (-bnot 0x20) }
                [void][DshWuwaNative]::SetWindowLong($h, -20, $ex)
            }
        } catch {}
    }

    function Apply-GameOpacity {
        $o = Get-TargetOpacity
        Set-ClickThrough $badge $script:gameMode
        Set-ClickThrough $win $script:gameMode
        try {
            $badge.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
            $badge.Opacity = $o
        } catch {}
        try {
            if ($win.IsVisible) {
                $win.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
                $win.Opacity = $o
            }
        } catch {}
    }

    function Touch-Interaction {
        $now = Get-Date
        $script:lastInteractionAt = $now
        $s = $script:state
        if ($null -ne $s -and $s.active -and ([string]$s.status -eq 'done' -or [string]$s.status -eq 'error')) {
            if (($now - $script:lastExtendAt).TotalMilliseconds -gt 900) {
                $script:lastExtendAt = $now
                try { [IO.File]::AppendAllText($ActionPath, '{"type":"extend_done"}' + "`n", $utf8) } catch {}
            }
        }
    }

    function Get-DefaultAnchor {
        $sw = 1707.0; $sh = 1019.0
        try {
            $pw = [double][System.Windows.SystemParameters]::PrimaryScreenWidth
            $ph = [double][System.Windows.SystemParameters]::PrimaryScreenHeight
            if ($pw -gt 100) { $sw = $pw }
            if ($ph -gt 100) { $sh = $ph }
        } catch {}
        $w = 150.0; $h = 150.0
        return [pscustomobject]@{ x = 18.0; y = [math]::Max(4.0, $sh - $h - 24.0); w = $w; h = $h; screenW = $sw; screenH = $sh }
    }

    function Load-AnchorFile {
        try {
            if (Test-Path -LiteralPath $script:anchorPath) {
                $a = [IO.File]::ReadAllText($script:anchorPath, $utf8) | ConvertFrom-Json
                if ($null -ne $a -and $null -ne $a.x -and $null -ne $a.y -and $null -ne $a.w -and $null -ne $a.h) {
                    $def = Get-DefaultAnchor
                    $sw = [double]$def.screenW; $sh = [double]$def.screenH
                    if ($null -ne $a.screenW -and [double]$a.screenW -gt 100) { $sw = [double]$a.screenW }
                    if ($null -ne $a.screenH -and [double]$a.screenH -gt 100) { $sh = [double]$a.screenH }
                    return [pscustomobject]@{ x = [double]$a.x; y = [double]$a.y; w = [double]$a.w; h = [double]$a.h; screenW = $sw; screenH = $sh }
                }
            }
        } catch { Write-Log ('anchor load error: ' + $_.Exception.Message) }
        return $null
    }

    function Save-Anchor {
        $a = $script:anchor
        if ($null -eq $a) { return }
        try {
            $obj = [ordered]@{ x = [double]$a.x; y = [double]$a.y; w = [double]$a.w; h = [double]$a.h; screenW = [double]$a.screenW; screenH = [double]$a.screenH }
            $text = ($obj | ConvertTo-Json -Compress)
            $tmp = $script:anchorPath + '.tmp'
            [IO.File]::WriteAllText($tmp, $text, $utf8)
            try { [IO.File]::Move($tmp, $script:anchorPath) } catch {
                [IO.File]::WriteAllText($script:anchorPath, $text, $utf8)
                try { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue } catch {}
            }
            $script:anchorDirty = $false
            $script:lastAnchorSaveAt = Get-Date
        } catch { Write-Log ('anchor save error: ' + $_.Exception.Message) }
    }

    function Get-Anchor {
        $s = $script:state
        if ($null -ne $s -and $null -ne $s.pet) {
            $p = $s.pet
            $changed = $false
            if ($null -eq $script:anchor) { $changed = $true }
            else {
                $a = $script:anchor
                if ([double]$a.x -ne [double]$p.x -or [double]$a.y -ne [double]$p.y -or [double]$a.w -ne [double]$p.w -or [double]$a.h -ne [double]$p.h) { $changed = $true }
            }
            if ($changed) {
                $def = Get-DefaultAnchor
                $sw = [double]$def.screenW; $sh = [double]$def.screenH
                if ($null -ne $p.screenW -and [double]$p.screenW -gt 100) { $sw = [double]$p.screenW }
                if ($null -ne $p.screenH -and [double]$p.screenH -gt 100) { $sh = [double]$p.screenH }
                $script:anchor = [pscustomobject]@{ x = [double]$p.x; y = [double]$p.y; w = [double]$p.w; h = [double]$p.h; screenW = $sw; screenH = $sh }
                $script:anchorDirty = $true
            }
            return $p
        }
        if ($null -eq $script:anchor) {
            $script:anchor = Load-AnchorFile
            if ($null -eq $script:anchor) { $script:anchor = Get-DefaultAnchor }
        }
        return $script:anchor
    }

    function Update-AutoCollapse {
        $s = $script:state
        $anchor = Get-Anchor
        if ($null -eq $s -or $null -eq $anchor -or -not $win.IsVisible) { return }
        $elapsed = ((Get-Date) - $script:lastInteractionAt).TotalMilliseconds
        if ([bool]$s.active) {
            $st = [string]$s.status
            if (($st -eq 'done' -or $st -eq 'error') -and $script:userOpen -and $elapsed -ge 30000) {
                $script:userOpen = $false
                Update-View
            }
        } elseif ($script:idleOpen -and $elapsed -ge 10000) {
            $script:idleOpen = $false
            $script:balanceView = $false
            Update-View
        }
    }

    function Is-FromButton($source) {
        $d = $source
        $guard = 0
        while ($null -ne $d -and $guard -lt 10) {
            if ($d -is [System.Windows.Controls.Button]) { return $true }
            try { $d = [System.Windows.Media.VisualTreeHelper]::GetParent($d) } catch { return $false }
            $guard++
        }
        return $false
    }

    function Write-Action([string]$decision) {
        $s = $script:state
        if ($null -eq $s -or $null -eq $s.approval) { return }
        $id = [string]$s.approval.id
        if (-not $id) { return }
        $obj = @{ type = 'approval'; id = $id; decision = $decision }
        $line = ($obj | ConvertTo-Json -Compress)
        try {
            [IO.File]::AppendAllText($ActionPath, $line + "`n", $utf8)
            $script:actionPendingFor = $id
            $allowButton.IsEnabled = $false
            $denyButton.IsEnabled = $false
            Write-Log ('action written: ' + $line)
        } catch { Write-Log ('action write error: ' + $_.Exception.Message) }
    }

    function Set-Badge([string]$icon, [string]$bg, [string]$fg) {
        $script:lastBadgeIcon = $icon
        $statusIcon.Text = $icon
        $statusIcon.Foreground = $fg
        $statusBadge.Background = $bg
        $statusBadge.Visibility = 'Visible'
    }

    function Get-BodyBrush([string]$hex) {
        $c = [System.Windows.Media.ColorConverter]::ConvertFromString($hex)
        return (New-Object System.Windows.Media.SolidColorBrush($c))
    }

    function Position-Window {
        $s = $script:state
        if ($null -eq $s) { return }
        $pet = Get-Anchor
        if ($null -eq $pet) { return }
        $sw = 1707.0; $sh = 1067.0
        if ($null -ne $pet.screenW -and [double]$pet.screenW -gt 100) { $sw = [double]$pet.screenW }
        if ($null -ne $pet.screenH -and [double]$pet.screenH -gt 100) { $sh = [double]$pet.screenH }
        $W = $win.ActualWidth
        $H = $win.ActualHeight
        if ($W -le 0) { $W = 230.0 }
        if ($H -le 0) { $H = 140.0 }
        if ($W -ne $script:lastLoggedW -or $H -ne $script:lastLoggedH) {
            $script:lastLoggedW = $W
            $script:lastLoggedH = $H
            Write-Log ("layout W=" + $W + " H=" + $H + " winWidth=" + $win.Width + " card=" + $card.ActualWidth + " body=" + $bodyText.ActualWidth + "x" + $bodyText.ActualHeight + " title=" + $titleText.ActualWidth)
        }
        $margin = 10.0
        $px = [double]$pet.x; $py = [double]$pet.y; $pw = [double]$pet.w; $ph = [double]$pet.h
        # 桌宠在右侧：气泡右对齐并往左延伸；在左侧：气泡左对齐并往右延伸。
        if (($px + $pw / 2.0) -gt ($sw / 2.0)) { $left = $px + $pw + $margin - $W }
        else { $left = $px - $margin }
        $maxLeft = [math]::Max(4.0, $sw - $W - 4.0)
        if ($left -lt 4.0) { $left = 4.0 }
        if ($left -gt $maxLeft) { $left = $maxLeft }
        # 桌宠图片框顶部有透明留白，让气泡底边稍微压进留白区，视觉上才不会离桌子太远。
        $gap = -18.0
        $top = $py - $gap - ($H - $margin)
        if ($top -lt 4.0) { $top = $py + $ph + $gap - $margin }
        $maxTop = [math]::Max(4.0, $sh - $H - 4.0)
        if ($top -lt 4.0) { $top = 4.0 }
        if ($top -gt $maxTop) { $top = $maxTop }
        $win.Left = $left
        $win.Top = $top
    }

    function Position-Badge {
        $s = $script:state
        if ($null -eq $s) { return }
        $pet = Get-Anchor
        if ($null -eq $pet) { return }
        $sw = 1707.0; $sh = 1019.0
        if ($null -ne $pet.screenW -and [double]$pet.screenW -gt 100) { $sw = [double]$pet.screenW }
        if ($null -ne $pet.screenH -and [double]$pet.screenH -gt 100) { $sh = [double]$pet.screenH }
        $px = [double]$pet.x; $py = [double]$pet.y; $pw = [double]$pet.w; $ph = [double]$pet.h
        $BW = $badge.ActualWidth; if ($BW -le 0) { $BW = 32.0 }
        $BH = $badge.ActualHeight; if ($BH -le 0) { $BH = 32.0 }
        # 小图标贴在桌宠底部数值条的左右两侧，并和数值条竖直居中对齐。
        if (($px + $pw / 2.0) -gt ($sw / 2.0)) { $bx = $px - $BW + 18.0 } else { $bx = $px + $pw - 2.0 }
        $by = $py + $ph - 20.0
        if ($bx -lt 2.0) { $bx = 2.0 }
        $maxBx = [math]::Max(2.0, $sw - $BW - 2.0)
        if ($bx -gt $maxBx) { $bx = $maxBx }
        if ($by -lt 2.0) { $by = 2.0 }
        # 允许窗口底部不可见的阴影/透明边距超出屏幕 4px，让可见图标能与贴底的数值条真正垂直居中对齐。
        $maxBy = [math]::Max(2.0, $sh - $BH + 4.0)
        if ($by -gt $maxBy) { $by = $maxBy }
        $badge.Left = $bx
        $badge.Top = $by
    }

    function Update-View {
        $s = $script:state
        if ($null -eq $s) {
            if ($win.IsVisible) { $win.Hide() }
            if ($badge.IsVisible) { $badge.Hide() }
            return
        }
        if (-not $badge.IsVisible) { $badge.Show() }

        $isActive = [bool]$s.active
        $stNow = [string]$s.status
        if ($isActive -and $stNow -ne $script:lastStatus -and ($stNow -eq 'done' -or $stNow -eq 'error')) {
            $script:balanceView = $false
            $script:lastInteractionAt = Get-Date
            Play-NotificationSound 'done'
        }
        $script:lastStatus = $stNow
        $key = [string]$s.turnKey
        if ($isActive -and $key -ne $script:lastTurnKey) {
            $script:lastTurnKey = $key
            $script:balanceView = $false
            $script:actionPendingFor = ''
            $script:userOpen = $true
        }
        if (-not $isActive -and $script:prevActive) {
            $keepDismiss = $script:keepOpenAfterDismiss
            $script:userOpen = $false
            $script:idleOpen = [bool]$keepDismiss
            $script:balanceView = $false
            $script:keepOpenAfterDismiss = $false
            if ($keepDismiss) { $script:lastInteractionAt = Get-Date }
        }
        $script:prevActive = $isActive
        $approval = $null
        if ($null -ne $s.approval) { $approval = $s.approval }
        $isApproval = ($isActive -and $s.status -eq 'approval' -and $null -ne $approval)
        if ($isApproval) {
            $aid = [string]$approval.id
            if ($aid -ne $script:lastApprovalId) {
                $script:lastApprovalId = $aid
                $script:userOpen = $true
            }
            if ($aid -and $aid -ne $script:lastSoundApprovalId) {
                $script:lastSoundApprovalId = $aid
                Play-NotificationSound 'approval'
            }
            $script:balanceView = $false
        }
        $showBig = $false
        if ($isActive) { $showBig = $script:userOpen } else { $showBig = $script:idleOpen }
        if (-not $showBig) {
            if ($win.IsVisible) { $win.Hide() }
            Position-Badge
            return
        }
        $lastDone = $s.lastDone
        $hasLastDone = ($null -ne $lastDone -and (([string]$lastDone.title) -or ([string]$lastDone.text)))
        $showBalance = (-not $isApproval -and ($script:balanceView -or (-not $isActive -and -not $hasLastDone)))
        if ($showBalance) {
            $b = $s.balance
            $sourceName = ''
            if ($null -ne $b) { $sourceName = [string]$b.source }
            if ($sourceName -eq 'apikey') { $titleText.Text = 'DeepSeek API 余额' }
            elseif ($sourceName -eq 'account') { $titleText.Text = 'DeepSeek 账户余额' }
            else { $titleText.Text = 'DeepSeek 余额' }
            $bodyText.FontSize = 18
            $bodyText.FontWeight = 'Bold'
            $bodyText.Foreground = Get-BodyBrush '#4D6BFE'
            $bodyText.MaxHeight = 54
            if ($null -eq $b -or $null -eq $b.amount) {
                $bodyText.Text = '暂时读不到余额'
                $bodyText.FontSize = 15
            } else {
                $sym = Get-CurrencySymbol ([string]$b.currency)
                $bodyText.Text = $sym + (Fmt-Money $b.amount)
            }
            $Set = Set-Badge '…' '#DBEAFE' '#2563EB'
            $approvalButtons.Visibility = 'Collapsed'
            $footerRow.Visibility = 'Collapsed'
            $bodyText.Visibility = 'Visible'
        } else {
            $bodyText.FontSize = 12.5
            $bodyText.FontWeight = 'Normal'
            $bodyText.Foreground = Get-BodyBrush '#4B5563'
            $bodyText.MaxHeight = 54
            if ($isApproval) {
                $toolName = ''
                if ($null -ne $approval.toolName) { $toolName = [string]$approval.toolName }
                if ($toolName) { $titleText.Text = '需要授权 · ' + $toolName } else { $titleText.Text = '需要授权' }
                $reason = ''
                if ($null -ne $approval.reason) { $reason = [string]$approval.reason }
                if (-not $reason) { $reason = '这个操作需要你的确认。' }
                $bodyText.Text = $reason
                $bodyText.Visibility = 'Visible'
                $approvalButtons.Visibility = 'Visible'
                $footerRow.Visibility = 'Collapsed'
                $allowButton.Content = '允许这一次'
                $denyButton.IsEnabled = ($script:actionPendingFor -ne [string]$approval.id)
                $allowButton.IsEnabled = $denyButton.IsEnabled
                if (-not $allowButton.IsEnabled) { $allowButton.Content = '处理中…' }
                $unused = Set-Badge '!' '#FEF3C7' '#D97706'
            } elseif (-not $isActive) {
                $ld = $lastDone
                $approvalButtons.Visibility = 'Collapsed'
                $footerRow.Visibility = 'Visible'
                $ldTitle = ''
                if ($null -ne $ld.title) { $ldTitle = [string]$ld.title }
                if (-not $ldTitle) { $ldTitle = '已完成' }
                $ldText = ''
                if ($null -ne $ld.text) { $ldText = [string]$ld.text }
                if (-not $ldText -and $null -ne $ld.hint) { $ldText = [string]$ld.hint }
                if (-not $ldText) { $ldText = '任务已完成。' }
                $titleText.Text = $ldTitle
                $bodyText.Text = $ldText
                $bodyText.Visibility = 'Visible'
                $metaText.Visibility = 'Visible'
                if ([string]$ld.status -eq 'error') {
                    $unused = Set-Badge '!' '#FEE2E2' '#DC2626'
                    if ($ld.hint) { $metaText.Text = [string]$ld.hint } else { $metaText.Text = '出错了' }
                } else {
                    $unused = Set-Badge '✓' '#DCFCE7' '#16A34A'
                    $metaText.Text = '已完成'
                }
            } else {
                $approvalButtons.Visibility = 'Collapsed'
                $footerRow.Visibility = 'Visible'
                $st = [string]$s.status
                $title = ''
                if ($null -ne $s.title) { $title = [string]$s.title }
                $text = ''
                if ($null -ne $s.text) { $text = [string]$s.text }
                $hint = ''
                if ($null -ne $s.hint) { $hint = [string]$s.hint }
                if (-not $title) {
                    if ($st -eq 'question') { $title = '等你回答' }
                    elseif ($st -eq 'done') { $title = '已完成' }
                    else { $title = 'DSH 正在处理' }
                }
                if ($st -eq 'question' -and -not $text) { $text = '有个问题在 DSH 里等你回答。' }
                if (-not $text) { $text = $hint }
                if (-not $text) { $text = '正在处理…' }
                $titleText.Text = $title
                $bodyText.Text = $text
                if ($st -eq 'question') {
                    $unused = Set-Badge '?' '#E0E7FF' '#4F46E5'
                    $metaText.Text = '请到 DSH 里回答'
                    $bodyText.Visibility = 'Visible'
                } elseif ($st -eq 'done') {
                    $unused = Set-Badge '✓' '#DCFCE7' '#16A34A'
                    if ($hint) { $metaText.Text = $hint } else { $metaText.Text = '已完成' }
                    $bodyText.Visibility = 'Visible'
                } elseif ($st -eq 'error') {
                    $unused = Set-Badge '!' '#FEE2E2' '#DC2626'
                    if ($hint) { $metaText.Text = $hint } else { $metaText.Text = '出错了' }
                    $bodyText.Visibility = 'Visible'
                } else {
                    $unused = Set-Badge '…' '#DBEAFE' '#2563EB'
                    $metaText.Text = ''
                    if ($hint -and $hint -ne $text) { $metaText.Text = $hint }
                    $bodyText.Visibility = 'Visible'
                    $metaText.Visibility = 'Visible'
                }
            }
        }
        if (-not $win.IsVisible) {
            $win.Show()
            try {
                $targetOpacity = Get-TargetOpacity
                $win.Opacity = $targetOpacity
                $fade = New-Object System.Windows.Media.Animation.DoubleAnimation(0.0, $targetOpacity, [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds(140)))
                $fade.FillBehavior = [System.Windows.Media.Animation.FillBehavior]::Stop
                $win.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $fade)
            } catch {}
        }
        $win.UpdateLayout()
        Position-Window
        Position-Badge
    }

    $card.Add_MouseLeftButtonDown({
        param($sender, $e)
        try {
            if ($e.ClickCount -ge 2) {
                if (Is-FromButton $e.OriginalSource) { return }
                $s = $script:state
                if ($null -ne $s -and $s.status -eq 'approval') { return }
                $script:balanceView = -not $script:balanceView
                $e.Handled = $true
                Update-View
                if ($script:balanceView) {
                    try { [IO.File]::AppendAllText($ActionPath, '{"type":"refresh_balance"}' + "`n", $utf8) } catch {}
                }
            }
        } catch { Write-Log ('dblclick error: ' + $_.Exception.Message) }
    })
    $allowButton.Add_Click({ Write-Action 'allow' })
    $denyButton.Add_Click({ Write-Action 'deny' })
    $win.Add_SizeChanged({ try { Position-Window } catch {} })
    $win.Add_PreviewMouseDown({ try { Touch-Interaction } catch {} })
    $card.Add_MouseMove({ try { Touch-Interaction } catch {} })
    $statusBadge.Add_MouseLeftButtonDown({
        param($sender, $e)
        try {
            $s = $script:state
            if ($null -eq $s) { return }
            $script:lastInteractionAt = Get-Date
            $st = [string]$s.status
            $ld = $s.lastDone
            $hasLd = ($null -ne $ld -and (([string]$ld.title) -or ([string]$ld.text)))
            $canDismiss = (-not $script:balanceView) -and (($s.active -and ($st -eq 'done' -or $st -eq 'error')) -or ((-not $s.active) -and $hasLd))
            if ($e.ClickCount -ge 2) {
                if ($script:lastBadgeIcon -eq '…' -and ((Get-Date) - $script:lastDismissAt).TotalMilliseconds -gt 600) {
                    $e.Handled = $true
                    Open-Dsh
                }
                return
            }
            if (-not $canDismiss) { return }
            $e.Handled = $true
            $script:lastDismissAt = Get-Date
            $script:balanceView = $true
            if ([bool]$s.active) { $script:keepOpenAfterDismiss = $true }
            else {
                $script:keepOpenAfterDismiss = $false
                $script:idleOpen = $true
            }
            Update-View
            [IO.File]::AppendAllText($ActionPath, '{"type":"dismiss_done"}' + "`n", $utf8)
        } catch { Write-Log ('dismiss click error: ' + $_.Exception.Message) }
    })
    $fishBubble.Add_MouseLeftButtonDown({
        param($sender, $e)
        try {
            $e.Handled = $true
            $s = $script:state
            if ($null -eq $s) { return }
            if ($null -ne $s.pet) {
                Touch-Interaction
                if ($s.active) { $script:userOpen = -not $script:userOpen }
                else { $script:idleOpen = -not $script:idleOpen }
                Update-View
                return
            }
            $p = New-Object 'DshWuwaNative+DshPoint'
            if (-not [DshWuwaNative]::GetCursorPos([ref]$p)) { return }
            $a = Get-Anchor
            if ($null -eq $a) { return }
            $script:dragging = $true
            $script:dragMoved = $false
            $script:dragStartCursor = @{ x = [int]$p.X; y = [int]$p.Y }
            $script:dragStartAnchor = @{ x = [double]$a.x; y = [double]$a.y; w = [double]$a.w; h = [double]$a.h; screenW = [double]$a.screenW; screenH = [double]$a.screenH }
            try { [void]$fishBubble.CaptureMouse() } catch {}
        } catch { Write-Log ('fish badge down error: ' + $_.Exception.Message) }
    })
    $fishBubble.Add_MouseMove({
        param($sender, $e)
        try {
            if (-not $script:dragging) { return }
            $s = $script:state
            if ($null -eq $s) { return }
            $p = New-Object 'DshWuwaNative+DshPoint'
            if (-not [DshWuwaNative]::GetCursorPos([ref]$p)) { return }
            $dx = [double]($p.X - $script:dragStartCursor.x)
            $dy = [double]($p.Y - $script:dragStartCursor.y)
            if (-not $script:dragMoved -and ([math]::Abs($dx) + [math]::Abs($dy)) -gt 3) { $script:dragMoved = $true }
            if ($script:dragMoved) {
                $a = $script:anchor
                if ($null -eq $a) { return }
                $start = $script:dragStartAnchor
                $nx = [double]$start.x + $dx
                $ny = [double]$start.y + $dy
                # 桌宠离线时锚点就是一个自由定位点：按小图标的可见边缘限制，而不是按假想的 150px 桌宠框限制。
                $minX = 18.0 - [double]$start.w
                $maxX = [math]::Max($minX, [double]$start.screenW - 18.0)
                $minY = -10.0
                $maxY = [math]::Max($minY, [double]$start.screenH - 42.0)
                if ($nx -lt $minX) { $nx = $minX }
                if ($nx -gt $maxX) { $nx = $maxX }
                if ($ny -lt $minY) { $ny = $minY }
                if ($ny -gt $maxY) { $ny = $maxY }
                $a.x = $nx
                $a.y = $ny
                $script:anchor = $a
                $script:anchorDirty = $true
                Touch-Interaction
                Position-Window
                Position-Badge
            }
        } catch { Write-Log ('drag move error: ' + $_.Exception.Message) }
    })
    $fishBubble.Add_MouseLeftButtonUp({
        param($sender, $e)
        try {
            if (-not $script:dragging) { return }
            $script:dragging = $false
            try { $fishBubble.ReleaseMouseCapture() } catch {}
            $e.Handled = $true
            if ($script:dragMoved) {
                Save-Anchor
                $script:dragMoved = $false
            } else {
                $s = $script:state
                if ($null -ne $s -and $null -eq $s.pet) {
                    Touch-Interaction
                    if ($s.active) { $script:userOpen = -not $script:userOpen }
                    else { $script:idleOpen = -not $script:idleOpen }
                    Update-View
                }
            }
        } catch { Write-Log ('drag up error: ' + $_.Exception.Message) }
    })
    $fishBubble.Add_LostMouseCapture({
        try {
            if ($script:dragging) {
                $script:dragging = $false
                if ($script:dragMoved) { Save-Anchor }
                $script:dragMoved = $false
            }
        } catch {}
    })

    try {
        $win.Add_SourceInitialized({
            try {
                $h = (New-Object System.Windows.Interop.WindowInteropHelper($win)).Handle
                $ex = [DshWuwaNative]::GetWindowLong($h, -20)
                $ex = $ex -bor 0x08000000 -bor 0x00000080
                if ($script:gameMode) { $ex = $ex -bor 0x20 }
                [void][DshWuwaNative]::SetWindowLong($h, -20, $ex)
                $win.IsHitTestVisible = (-not [bool]$script:gameMode)
            } catch { Write-Log ('exstyle error: ' + $_.Exception.Message) }
        })
    } catch {}
    try {
        $badge.Add_SourceInitialized({
            try {
                $h = (New-Object System.Windows.Interop.WindowInteropHelper($badge)).Handle
                $ex = [DshWuwaNative]::GetWindowLong($h, -20)
                $ex = $ex -bor 0x08000000 -bor 0x00000080
                if ($script:gameMode) { $ex = $ex -bor 0x20 }
                [void][DshWuwaNative]::SetWindowLong($h, -20, $ex)
                $badge.IsHitTestVisible = (-not [bool]$script:gameMode)
            } catch { Write-Log ('badge exstyle error: ' + $_.Exception.Message) }
        })
    } catch {}

    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(10)
    $timer.Add_Tick({
        try {
            if (-not (Test-Path -LiteralPath $StatePath)) { return }
            $text = [IO.File]::ReadAllText($StatePath, $utf8)
            if (-not $text -or $text -eq $script:lastStateText) { return }
            $js = $text | ConvertFrom-Json
            if ($InstanceId -and $js.instanceId -and ([string]$js.instanceId -ne $InstanceId)) {
                Write-Log 'instance changed; exiting'
                try { $timer.Stop() } catch {}
                try { $win.Close() } catch {}
                try { $script:app.Shutdown() } catch {}
                return
            }
            $script:lastStateText = $text
            $script:state = $js
            $approvalKey = ''
            if ($null -ne $js.approval) { $approvalKey = ($js.approval | ConvertTo-Json -Compress) }
            $balanceKey = ''
            if ($null -ne $js.balance) { $balanceKey = ($js.balance | ConvertTo-Json -Compress) }
            $lastDoneKey = ''
            if ($null -ne $js.lastDone) { $lastDoneKey = ($js.lastDone | ConvertTo-Json -Compress) }
            $contentKey = [string]$js.active + '|' + [string]$js.turnKey + '|' + [string]$js.status + '|' + [string]$js.title + '|' + [string]$js.text + '|' + [string]$js.hint + '|' + $approvalKey + '|' + $balanceKey + '|' + $lastDoneKey
            if ($contentKey -ne $script:lastContentKey) {
                $script:lastContentKey = $contentKey
                Update-View
            } else {
                Position-Window
                Position-Badge
            }
        } catch { Write-Log ('tick error: ' + $_.Exception.Message) }
    })
    $timer.Start()
    $gameTimer = New-Object System.Windows.Threading.DispatcherTimer
    $gameTimer.Interval = [TimeSpan]::FromMilliseconds(500)
    $gameTimer.Add_Tick({
        try {
            $isGame = $false
            try { $isGame = [DshWuwaNative]::IsFullscreenAppForeground() } catch {}
            if ([bool]$isGame -ne [bool]$script:gameMode) {
                $script:gameMode = [bool]$isGame
                Apply-GameOpacity
                Write-Log ('game mode ' + $(if ($script:gameMode) { 'on' } else { 'off' }))
            }
            if ($script:anchorDirty -and $null -ne $script:anchor -and ((Get-Date) - $script:lastAnchorSaveAt).TotalMilliseconds -ge 1200) {
                Save-Anchor
            }
            Update-AutoCollapse
        } catch {}
    })
    $gameTimer.Start()
    if ($ReadyPath) { try { [IO.File]::WriteAllText($ReadyPath, 'ready', $utf8) } catch {} }
    Write-Log ('helper started pid=' + $PID + ' instance=' + $InstanceId)
    [void]$script:app.Run()
} catch {
    Write-Log ('FATAL: ' + $_.Exception.Message + ' :: ' + $_.ScriptStackTrace)
    exit 1
}
