#requires -Version 5.1

param(
    [switch]$HiddenRelaunch
)

#region Platform and initialization

if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
    [Console]::Error.WriteLine('Selection Studio is supported on Windows only.')
    exit 1
}

if (-not $HiddenRelaunch) {
    try {
        $powershellPath = (Get-Process -Id $PID -ErrorAction Stop).Path
        $relaunchArguments = @(
            '-NoProfile'
            '-STA'
            '-File'
            ('"{0}"' -f $PSCommandPath)
            '-HiddenRelaunch'
        )

        Start-Process -FilePath $powershellPath -ArgumentList $relaunchArguments -WindowStyle Hidden -ErrorAction Stop
        exit 0
    }
    catch {
        [Console]::Error.WriteLine("Failed to start Selection Studio in hidden mode: $($_.Exception.Message)")
        exit 1
    }
}

$win32Source = @"
using System;
using System.Runtime.InteropServices;

public static class SelectionStudioNative {
    public const int COLOR_HIGHLIGHT = 13;
    public const int COLOR_HOTLIGHT = 26;
    public const int DWMWA_USE_IMMERSIVE_DARK_MODE = 20;

    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool SetSysColors(int cElements, int[] lpaElements, int[] lpaRgbValues);

    [DllImport("dwmapi.dll")]
    public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

    public static int ToColorRef(byte r, byte g, byte b) {
        return r | (g << 8) | (b << 16);
    }
}
"@

if (-not ('SelectionStudioNative' -as [type])) {
    Add-Type -TypeDefinition $win32Source -Language CSharp -ErrorAction Stop
}


Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase

$wheelSource = @"
using System;
using System.Windows.Media;
using System.Windows.Media.Imaging;

public static class SelectionStudioColorWheel {
    private static BitmapSource cachedBitmap;
    private static int cachedSize;

    public static BitmapSource Create(int size) {
        lock (typeof(SelectionStudioColorWheel)) {
            if (cachedBitmap != null && cachedSize == size) return cachedBitmap;
        }

        int stride = size * 4;
        byte[] pixels = new byte[size * stride];
        double center = (size - 1) / 2.0;
        double radius = center - 1.0;

        for (int y = 0; y < size; y++) {
            double dy = y - center;
            for (int x = 0; x < size; x++) {
                double dx = x - center;
                double distance = Math.Sqrt(dx * dx + dy * dy);
                if (distance > radius) continue;

                double hue = (Math.Atan2(dy, dx) * 180.0 / Math.PI + 360.0) % 360.0;
                double saturation = Math.Min(1.0, distance / radius);
                double chroma = saturation;
                double section = hue / 60.0;
                double secondary = chroma * (1.0 - Math.Abs((section % 2.0) - 1.0));
                double red = 0, green = 0, blue = 0;

                if (section < 1) { red = chroma; green = secondary; }
                else if (section < 2) { red = secondary; green = chroma; }
                else if (section < 3) { green = chroma; blue = secondary; }
                else if (section < 4) { green = secondary; blue = chroma; }
                else if (section < 5) { red = secondary; blue = chroma; }
                else { red = chroma; blue = secondary; }

                int offset = y * stride + x * 4;
                pixels[offset] = (byte)Math.Round(blue * 255.0);
                pixels[offset + 1] = (byte)Math.Round(green * 255.0);
                pixels[offset + 2] = (byte)Math.Round(red * 255.0);
                pixels[offset + 3] = 255;
            }
        }

        BitmapSource bitmap = BitmapSource.Create(
            size, size, 96, 96, PixelFormats.Bgra32, null, pixels, stride
        );
        bitmap.Freeze();
        lock (typeof(SelectionStudioColorWheel)) {
            cachedBitmap = bitmap;
            cachedSize = size;
        }
        return bitmap;
    }
}
"@

if (-not ('SelectionStudioColorWheel' -as [type])) {
    Add-Type -TypeDefinition $wheelSource -Language CSharp -ErrorAction Stop
}

if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne [System.Threading.ApartmentState]::STA) {
    Write-Error "Run this script in STA mode: powershell.exe -STA -File `"$PSCommandPath`""
    exit 1
}

#endregion
#region Registry
$script:ColorsKeyPath = 'Control Panel\Colors'
# HotTrackingColor -> Selection Color (fill), Hilight -> Selection Outline (border)
$script:DefaultFill   = [System.Windows.Media.Color]::FromRgb(0, 102, 204)
$script:DefaultBorder = [System.Windows.Media.Color]::FromRgb(0, 120, 215)

$script:State = @{
    InitialFill   = $script:DefaultFill
    InitialBorder = $script:DefaultBorder
    CurrentFill   = $script:DefaultFill
    CurrentBorder = $script:DefaultBorder
}

#endregion
#region Registry

function Read-SystemSelectionColors {
    $fill = $script:DefaultFill
    $border = $script:DefaultBorder
    $key = $null

    try {
        $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($script:ColorsKeyPath, $false)
        if ($null -ne $key) {
            $fill = Convert-RgbStringToWpfColor -Text ($key.GetValue('HotTrackingColor', $null)) -Fallback $script:DefaultFill
            $border = Convert-RgbStringToWpfColor -Text ($key.GetValue('Hilight', $null)) -Fallback $script:DefaultBorder
        }
    }
    catch {
        Write-Warning "Failed to read registry colors: $($_.Exception.Message)"
    }
    finally {
        if ($null -ne $key) { $key.Dispose() }
    }

    return @{
        Fill   = $fill
        Border = $border
    }
}

#endregion
#region Color

function Convert-RgbStringToWpfColor {
    param(
        [object]$Text,
        [System.Windows.Media.Color]$Fallback
    )

    if ($Text -is [string] -and $Text -match '^\s*(\d{1,3})\s+(\d{1,3})\s+(\d{1,3})\s*$') {
        $r = [int]$Matches[1]
        $g = [int]$Matches[2]
        $b = [int]$Matches[3]
        if ($r -le 255 -and $g -le 255 -and $b -le 255) {
            return [System.Windows.Media.Color]::FromRgb([byte]$r, [byte]$g, [byte]$b)
        }
    }
    return $Fallback
}

function Convert-WpfColorToRgbString {
    param([System.Windows.Media.Color]$Color)
    return "$($Color.R) $($Color.G) $($Color.B)"
}

function Convert-WpfColorToHexString {
    param([System.Windows.Media.Color]$Color)
    return ('#{0:X2}{1:X2}{2:X2}' -f $Color.R, $Color.G, $Color.B)
}

#endregion
#region System apply

function Set-SelectionColorsToSystem {
    param(
        [System.Windows.Media.Color]$FillColor,
        [System.Windows.Media.Color]$BorderColor
    )

    $fillRgb = Convert-WpfColorToRgbString -Color $FillColor
    $borderRgb = Convert-WpfColorToRgbString -Color $BorderColor

    $previous = Read-SystemSelectionColors
    $prevFillRgb = Convert-WpfColorToRgbString -Color $previous.Fill
    $prevBorderRgb = Convert-WpfColorToRgbString -Color $previous.Border

    $writeKey = $null
    try {
        $writeKey = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($script:ColorsKeyPath)
        if ($null -eq $writeKey) {
            throw 'Unable to open HKCU\Control Panel\Colors for writing.'
        }

        $writeKey.SetValue('HotTrackingColor', $fillRgb, [Microsoft.Win32.RegistryValueKind]::String)
        $writeKey.SetValue('Hilight', $borderRgb, [Microsoft.Win32.RegistryValueKind]::String)
    }
    catch {
        $errText = $_.Exception.Message
        try {
            if ($null -ne $writeKey) {
                $writeKey.SetValue('HotTrackingColor', $prevFillRgb, [Microsoft.Win32.RegistryValueKind]::String)
                $writeKey.SetValue('Hilight', $prevBorderRgb, [Microsoft.Win32.RegistryValueKind]::String)
            }
        }
        catch {
        }
        return @{
            Success = $false
            Message = "Failed to write registry values: $errText"
        }
    }
    finally {
        if ($null -ne $writeKey) { $writeKey.Dispose() }
    }

    try {
        $elements = [int[]]@(
            [SelectionStudioNative]::COLOR_HOTLIGHT,
            [SelectionStudioNative]::COLOR_HIGHLIGHT
        )
        $rgbRefs = [int[]]@(
            [SelectionStudioNative]::ToColorRef($FillColor.R, $FillColor.G, $FillColor.B),
            [SelectionStudioNative]::ToColorRef($BorderColor.R, $BorderColor.G, $BorderColor.B)
        )

        $applied = [SelectionStudioNative]::SetSysColors(2, $elements, $rgbRefs)
        if (-not $applied) {
            $nativeError = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
            $errorMessage = ([System.ComponentModel.Win32Exception]::new($nativeError)).Message
            return @{
                Success = $false
                Message = "Registry values were saved, but Windows could not apply the system colors: $errorMessage (Win32 error $nativeError)."
            }
        }
    }
    catch {
        return @{
            Success = $false
            Message = "Registry values were saved, but applying the system colors failed: $($_.Exception.Message)"
        }
    }

    return @{
        Success = $true
        Message = 'Colors were saved and applied to the current Windows session.'
    }
}

#endregion
#region Layout

[xml]$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Selection Studio"
        ShowInTaskbar="True"
        Width="680"
        Height="430"
        MinWidth="580"
        MinHeight="390"
        WindowStartupLocation="CenterScreen"
        FontFamily="Segoe UI"
        FontSize="13">
    <Window.Resources>
        <SolidColorBrush x:Key="WindowBgBrush" Color="#1E1E1E"/>
        <SolidColorBrush x:Key="SurfaceBrush" Color="#282828"/>
        <SolidColorBrush x:Key="BorderBrushDark" Color="#3D3D3D"/>
        <SolidColorBrush x:Key="TextPrimaryBrush" Color="#F2F2F2"/>
        <SolidColorBrush x:Key="TextSecondaryBrush" Color="#A8A8A8"/>
        <SolidColorBrush x:Key="AccentBrush" Color="#4CC2FF"/>
        <SolidColorBrush x:Key="AccentHoverBrush" Color="#68CCFF"/>
        <SolidColorBrush x:Key="AccentTextBrush" Color="#121214"/>
        <SolidColorBrush x:Key="ButtonBgBrush" Color="#333333"/>
        <SolidColorBrush x:Key="ButtonHoverBrush" Color="#404040"/>
        <SolidColorBrush x:Key="StatusSavedBrush" Color="#6CCB5F"/>
        <SolidColorBrush x:Key="StatusPendingBrush" Color="#FCE100"/>

        <Style x:Key="CardStyle" TargetType="Border">
            <Setter Property="Background" Value="{StaticResource SurfaceBrush}"/>
            <Setter Property="BorderBrush" Value="{StaticResource BorderBrushDark}"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="CornerRadius" Value="8"/>
            <Setter Property="Padding" Value="16"/>
        </Style>

        <Style x:Key="SecondaryButtonStyle" TargetType="Button">
            <Setter Property="Background" Value="{StaticResource ButtonBgBrush}"/>
            <Setter Property="Foreground" Value="{StaticResource TextPrimaryBrush}"/>
            <Setter Property="BorderBrush" Value="{StaticResource BorderBrushDark}"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="14,6"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="Bd"
                                Background="{TemplateBinding Background}"
                                BorderBrush="{TemplateBinding BorderBrush}"
                                BorderThickness="{TemplateBinding BorderThickness}"
                                CornerRadius="5"
                                Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Bd" Property="Background" Value="{StaticResource ButtonHoverBrush}"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter Property="Opacity" Value="0.5"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style x:Key="PrimaryButtonStyle" TargetType="Button" BasedOn="{StaticResource SecondaryButtonStyle}">
            <Setter Property="Background" Value="{StaticResource AccentBrush}"/>
            <Setter Property="Foreground" Value="{StaticResource AccentTextBrush}"/>
            <Setter Property="BorderBrush" Value="{StaticResource AccentBrush}"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="Bd"
                                Background="{TemplateBinding Background}"
                                BorderBrush="{TemplateBinding BorderBrush}"
                                BorderThickness="{TemplateBinding BorderThickness}"
                                CornerRadius="5"
                                Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Bd" Property="Background" Value="{StaticResource AccentHoverBrush}"/>
                                <Setter TargetName="Bd" Property="BorderBrush" Value="{StaticResource AccentHoverBrush}"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter Property="Opacity" Value="0.5"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
    </Window.Resources>

    <Window.Background>
        <StaticResource ResourceKey="WindowBgBrush"/>
    </Window.Background>
    <Window.Foreground>
        <StaticResource ResourceKey="TextPrimaryBrush"/>
    </Window.Foreground>

    <Grid Margin="18">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <StackPanel Grid.Row="0" Margin="0,0,0,14">
            <TextBlock Text="Selection Studio" FontSize="19" FontWeight="SemiBold"/>
            <TextBlock Text="Windows selection rectangle fill and outline colors"
                       FontSize="12" Foreground="{StaticResource TextSecondaryBrush}" Margin="0,2,0,0"/>
        </StackPanel>

        <Grid Grid.Row="1">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="14"/>
                <ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>

            <Border Grid.Column="0" Style="{StaticResource CardStyle}">
                <Grid>
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="64"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                        <RowDefinition Height="Auto"/>
                    </Grid.RowDefinitions>

                    <TextBlock Grid.Row="0" Text="Selection Color" FontSize="15" FontWeight="SemiBold" Margin="0,0,0,10"/>

                    <Border Grid.Row="1" CornerRadius="6" BorderThickness="1" BorderBrush="{StaticResource BorderBrushDark}">
                        <Border.Background>
                            <SolidColorBrush x:Name="FillSwatchBrush" Color="#0066CC"/>
                        </Border.Background>
                    </Border>

                    <StackPanel Grid.Row="2" Orientation="Horizontal" Margin="0,12,0,4">
                        <TextBlock Text="HEX:" Width="44" Foreground="{StaticResource TextSecondaryBrush}"/>
                        <TextBlock x:Name="FillHexText" Text="#0066CC" FontWeight="SemiBold"/>
                        <TextBlock Text="RGB:" Width="40" Margin="18,0,0,0" Foreground="{StaticResource TextSecondaryBrush}"/>
                        <TextBlock x:Name="FillRgbText" Text="0 102 204"/>
                    </StackPanel>

                    <TextBlock x:Name="FillBaselineText" Grid.Row="3"
                               Text="Registry baseline: #0066CC (0 102 204)"
                               FontSize="12" Foreground="{StaticResource TextSecondaryBrush}"/>

                    <Button x:Name="EditFillButton" Grid.Row="5" Content="Change Color..."
                            Style="{StaticResource SecondaryButtonStyle}" HorizontalAlignment="Left"/>
                </Grid>
            </Border>

            <Border Grid.Column="2" Style="{StaticResource CardStyle}">
                <Grid>
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="64"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                        <RowDefinition Height="Auto"/>
                    </Grid.RowDefinitions>

                    <TextBlock Grid.Row="0" Text="Selection Outline" FontSize="15" FontWeight="SemiBold" Margin="0,0,0,10"/>

                    <Border Grid.Row="1" CornerRadius="6" BorderThickness="1" BorderBrush="{StaticResource BorderBrushDark}">
                        <Border.Background>
                            <SolidColorBrush x:Name="BorderSwatchBrush" Color="#0078D7"/>
                        </Border.Background>
                    </Border>

                    <StackPanel Grid.Row="2" Orientation="Horizontal" Margin="0,12,0,4">
                        <TextBlock Text="HEX:" Width="44" Foreground="{StaticResource TextSecondaryBrush}"/>
                        <TextBlock x:Name="BorderHexText" Text="#0078D7" FontWeight="SemiBold"/>
                        <TextBlock Text="RGB:" Width="40" Margin="18,0,0,0" Foreground="{StaticResource TextSecondaryBrush}"/>
                        <TextBlock x:Name="BorderRgbText" Text="0 120 215"/>
                    </StackPanel>

                    <TextBlock x:Name="BorderBaselineText" Grid.Row="3"
                               Text="Registry baseline: #0078D7 (0 120 215)"
                               FontSize="12" Foreground="{StaticResource TextSecondaryBrush}"/>

                    <Button x:Name="EditBorderButton" Grid.Row="5" Content="Change Color..."
                            Style="{StaticResource SecondaryButtonStyle}" HorizontalAlignment="Left"/>
                </Grid>
            </Border>
        </Grid>

        <DockPanel Grid.Row="2" Margin="0,14,0,0">
            <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
                <Button x:Name="ResetButton" Content="Reset" Style="{StaticResource SecondaryButtonStyle}" Margin="0,0,8,0"/>
                <Button x:Name="CancelButton" Content="Cancel" Style="{StaticResource SecondaryButtonStyle}" Margin="0,0,8,0"/>
                <Button x:Name="ApplyButton" Content="Apply" Style="{StaticResource PrimaryButtonStyle}"/>
            </StackPanel>

            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                <Ellipse x:Name="StatusDot" Width="8" Height="8" Margin="0,0,8,0" Fill="{StaticResource StatusSavedBrush}"/>
                <TextBlock x:Name="StatusText" Text="Saved" VerticalAlignment="Center"/>
            </StackPanel>
        </DockPanel>
    </Grid>
</Window>
"@

$reader = New-Object System.Xml.XmlNodeReader $xaml
$window = [System.Windows.Markup.XamlReader]::Load($reader)

$fillSwatchBrush    = $window.FindName('FillSwatchBrush')
$borderSwatchBrush  = $window.FindName('BorderSwatchBrush')
$fillHexText        = $window.FindName('FillHexText')
$fillRgbText        = $window.FindName('FillRgbText')
$fillBaselineText   = $window.FindName('FillBaselineText')
$borderHexText      = $window.FindName('BorderHexText')
$borderRgbText      = $window.FindName('BorderRgbText')
$borderBaselineText = $window.FindName('BorderBaselineText')
$editFillButton     = $window.FindName('EditFillButton')
$editBorderButton   = $window.FindName('EditBorderButton')
$resetButton        = $window.FindName('ResetButton')
$cancelButton       = $window.FindName('CancelButton')
$applyButton        = $window.FindName('ApplyButton')
$statusDot          = $window.FindName('StatusDot')
$statusText         = $window.FindName('StatusText')

function Enable-DarkTitleBar {
    param([System.Windows.Window]$TargetWindow)
    if ($null -eq $TargetWindow) { return }
    try {
        $interop = New-Object System.Windows.Interop.WindowInteropHelper($TargetWindow)
        if ($interop.Handle -ne [IntPtr]::Zero) {
            $attrVal = 1
            [void][SelectionStudioNative]::DwmSetWindowAttribute(
                $interop.Handle,
                [SelectionStudioNative]::DWMWA_USE_IMMERSIVE_DARK_MODE,
                [ref]$attrVal,
                4
            )

            # The hidden PowerShell relaunch can affect the first native show request.
            # Explicitly show the WPF window after it has loaded so its taskbar button
            # is created immediately rather than waiting for user interaction.
            [void][SelectionStudioNative]::ShowWindow($interop.Handle, 5)
        }
    }
    catch {
    }
}

function Sync-ColorUi {
    $fillSwatchBrush.Color = $script:State.CurrentFill
    $borderSwatchBrush.Color = $script:State.CurrentBorder

    $fillHexText.Text = Convert-WpfColorToHexString -Color $script:State.CurrentFill
    $fillRgbText.Text = Convert-WpfColorToRgbString -Color $script:State.CurrentFill

    $borderHexText.Text = Convert-WpfColorToHexString -Color $script:State.CurrentBorder
    $borderRgbText.Text = Convert-WpfColorToRgbString -Color $script:State.CurrentBorder

    $fillBaselineText.Text = "Registry baseline: $(Convert-WpfColorToHexString $script:State.InitialFill) ($(Convert-WpfColorToRgbString $script:State.InitialFill))"
    $borderBaselineText.Text = "Registry baseline: $(Convert-WpfColorToHexString $script:State.InitialBorder) ($(Convert-WpfColorToRgbString $script:State.InitialBorder))"

    $hasChanges = ($script:State.CurrentFill.ToString() -ne $script:State.InitialFill.ToString()) -or
                  ($script:State.CurrentBorder.ToString() -ne $script:State.InitialBorder.ToString())

    if ($hasChanges) {
        $statusText.Text = 'Unsaved changes'
        $statusDot.Fill = $window.Resources['StatusPendingBrush']
    }
    else {
        $statusText.Text = 'Saved'
        $statusDot.Fill = $window.Resources['StatusSavedBrush']
    }
}

function Convert-HsvToWpfColor {
    param(
        [double]$Hue,
        [double]$Saturation,
        [double]$Value
    )

    $h = (($Hue % 360.0) + 360.0) % 360.0
    $s = [Math]::Max(0.0, [Math]::Min(1.0, $Saturation))
    $v = [Math]::Max(0.0, [Math]::Min(1.0, $Value))

    $chroma = $v * $s
    $x = $chroma * (1.0 - [Math]::Abs((($h / 60.0) % 2.0) - 1.0))
    $m = $v - $chroma

    switch ([int][Math]::Floor($h / 60.0)) {
        0 { $r = $chroma; $g = $x; $b = 0.0 }
        1 { $r = $x; $g = $chroma; $b = 0.0 }
        2 { $r = 0.0; $g = $chroma; $b = $x }
        3 { $r = 0.0; $g = $x; $b = $chroma }
        4 { $r = $x; $g = 0.0; $b = $chroma }
        default { $r = $chroma; $g = 0.0; $b = $x }
    }

    return [System.Windows.Media.Color]::FromRgb(
        [byte][Math]::Round(($r + $m) * 255.0),
        [byte][Math]::Round(($g + $m) * 255.0),
        [byte][Math]::Round(($b + $m) * 255.0)
    )
}

function Convert-WpfColorToHsv {
    param([System.Windows.Media.Color]$Color)

    $r = $Color.R / 255.0
    $g = $Color.G / 255.0
    $b = $Color.B / 255.0
    $maximum = [Math]::Max($r, [Math]::Max($g, $b))
    $minimum = [Math]::Min($r, [Math]::Min($g, $b))
    $delta = $maximum - $minimum

    $h = 0.0
    if ($delta -gt 0.000001) {
        if ($maximum -eq $r) {
            $h = 60.0 * ((($g - $b) / $delta) % 6.0)
        }
        elseif ($maximum -eq $g) {
            $h = 60.0 * ((($b - $r) / $delta) + 2.0)
        }
        else {
            $h = 60.0 * ((($r - $g) / $delta) + 4.0)
        }
    }

    if ($h -lt 0.0) { $h += 360.0 }
    $s = if ($maximum -le 0.000001) { 0.0 } else { $delta / $maximum }

    return @{
        H = $h
        S = $s
        V = $maximum
    }
}

function New-ColorWheelBitmap {
    param([int]$Size = 224)
    return [SelectionStudioColorWheel]::Create($Size)
}

function Invoke-WpfColorPicker {
    param(
        [System.Windows.Media.Color]$InitialWpfColor,
        [System.Windows.Window]$OwnerWindow,
        [scriptblock]$PreviewCallback
    )

    [xml]$pickerXaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Choose Color"
        Width="570"
        Height="475"
        MinWidth="570"
        MinHeight="475"
        ResizeMode="NoResize"
        WindowStartupLocation="CenterOwner"
        Background="#1E1E1E"
        Foreground="#F2F2F2"
        FontFamily="Segoe UI"
        FontSize="13">
    <Window.Resources>
        <SolidColorBrush x:Key="SurfaceBrush" Color="#282828"/>
        <SolidColorBrush x:Key="BorderBrushDark" Color="#414141"/>
        <SolidColorBrush x:Key="MutedBrush" Color="#A8A8A8"/>
        <SolidColorBrush x:Key="AccentBrush" Color="#4CC2FF"/>
        <Style x:Key="ValueBox" TargetType="TextBox">
            <Setter Property="Background" Value="#202020"/>
            <Setter Property="Foreground" Value="#F2F2F2"/>
            <Setter Property="BorderBrush" Value="#484848"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="7,5"/>
            <Setter Property="MinWidth" Value="58"/>
            <Setter Property="CaretBrush" Value="#F2F2F2"/>
            <Setter Property="SelectionBrush" Value="#356B91"/>
        </Style>
        <Style x:Key="ActionButton" TargetType="Button">
            <Setter Property="Background" Value="#333333"/>
            <Setter Property="Foreground" Value="#F2F2F2"/>
            <Setter Property="BorderBrush" Value="#484848"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="17,7"/>
            <Setter Property="Cursor" Value="Hand"/>
        </Style>
        <Style x:Key="PrimaryButton" TargetType="Button" BasedOn="{StaticResource ActionButton}">
            <Setter Property="Background" Value="#4CC2FF"/>
            <Setter Property="Foreground" Value="#101418"/>
            <Setter Property="BorderBrush" Value="#4CC2FF"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
        </Style>
    </Window.Resources>
    <Grid Margin="18">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <StackPanel Grid.Row="0" Margin="0,0,0,13">
            <TextBlock Text="Choose Color" FontSize="18" FontWeight="SemiBold"/>
            <TextBlock Text="Select visually or enter precise color values"
                       Foreground="{StaticResource MutedBrush}" FontSize="12" Margin="0,2,0,0"/>
        </StackPanel>

        <Grid Grid.Row="1">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="244"/>
                <ColumnDefinition Width="18"/>
                <ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>

            <StackPanel Grid.Column="0" HorizontalAlignment="Center">
                <Canvas x:Name="WheelCanvas" Width="224" Height="224" Background="Transparent">
                    <Image x:Name="WheelImage" Width="224" Height="224" IsHitTestVisible="False"/>
                    <Ellipse x:Name="WheelMarker" Width="14" Height="14"
                             Stroke="White" StrokeThickness="2" Fill="#22000000"
                             IsHitTestVisible="False"/>
                </Canvas>
                <TextBlock Text="HUE" FontSize="10" Foreground="{StaticResource MutedBrush}"
                           Margin="0,7,0,1" HorizontalAlignment="Left"/>
                <Slider x:Name="HueSlider" Width="224" Minimum="0" Maximum="360"
                        Value="0" TickFrequency="1" IsSnapToTickEnabled="False"/>
                <TextBlock Text="SATURATION" FontSize="10" Foreground="{StaticResource MutedBrush}"
                           Margin="0,4,0,1" HorizontalAlignment="Left"/>
                <Slider x:Name="SaturationSlider" Width="224" Minimum="0" Maximum="1"
                        Value="1" TickFrequency="0.01" IsSnapToTickEnabled="False"/>
                <TextBlock Text="VALUE" FontSize="10" Foreground="{StaticResource MutedBrush}"
                           Margin="0,4,0,1" HorizontalAlignment="Left"/>
                <Slider x:Name="ValueSlider" Width="224" Minimum="0" Maximum="1"
                        Value="1" TickFrequency="0.01" IsSnapToTickEnabled="False"/>
            </StackPanel>

            <StackPanel Grid.Column="2">
                <Grid Margin="0,0,0,15">
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="10"/>
                        <ColumnDefinition Width="*"/>
                    </Grid.ColumnDefinitions>
                    <StackPanel Grid.Column="0">
                        <TextBlock Text="OLD" FontSize="10" Foreground="{StaticResource MutedBrush}" Margin="0,0,0,5"/>
                        <Border Height="42" CornerRadius="5" BorderBrush="{StaticResource BorderBrushDark}" BorderThickness="1">
                            <Border.Background><SolidColorBrush x:Name="OldColorBrush" Color="#000000"/></Border.Background>
                        </Border>
                    </StackPanel>
                    <StackPanel Grid.Column="2">
                        <TextBlock Text="NEW" FontSize="10" Foreground="{StaticResource MutedBrush}" Margin="0,0,0,5"/>
                        <Border Height="42" CornerRadius="5" BorderBrush="{StaticResource BorderBrushDark}" BorderThickness="1">
                            <Border.Background><SolidColorBrush x:Name="NewColorBrush" Color="#000000"/></Border.Background>
                        </Border>
                    </StackPanel>
                </Grid>

                <TextBlock Text="RGB" FontWeight="SemiBold" Margin="0,0,0,7"/>
                <Grid Margin="0,0,0,14">
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="8"/>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="8"/>
                        <ColumnDefinition Width="*"/>
                    </Grid.ColumnDefinitions>
                    <StackPanel Grid.Column="0">
                        <TextBlock Text="R" Foreground="{StaticResource MutedBrush}" FontSize="11" Margin="0,0,0,4"/>
                        <TextBox x:Name="RedBox" Style="{StaticResource ValueBox}"/>
                    </StackPanel>
                    <StackPanel Grid.Column="2">
                        <TextBlock Text="G" Foreground="{StaticResource MutedBrush}" FontSize="11" Margin="0,0,0,4"/>
                        <TextBox x:Name="GreenBox" Style="{StaticResource ValueBox}"/>
                    </StackPanel>
                    <StackPanel Grid.Column="4">
                        <TextBlock Text="B" Foreground="{StaticResource MutedBrush}" FontSize="11" Margin="0,0,0,4"/>
                        <TextBox x:Name="BlueBox" Style="{StaticResource ValueBox}"/>
                    </StackPanel>
                </Grid>

                <TextBlock Text="HSV" FontWeight="SemiBold" Margin="0,0,0,7"/>
                <Grid Margin="0,0,0,14">
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="8"/>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="8"/>
                        <ColumnDefinition Width="*"/>
                    </Grid.ColumnDefinitions>
                    <StackPanel Grid.Column="0">
                        <TextBlock Text="H°" Foreground="{StaticResource MutedBrush}" FontSize="11" Margin="0,0,0,4"/>
                        <TextBox x:Name="HueBox" Style="{StaticResource ValueBox}"/>
                    </StackPanel>
                    <StackPanel Grid.Column="2">
                        <TextBlock Text="S" Foreground="{StaticResource MutedBrush}" FontSize="11" Margin="0,0,0,4"/>
                        <TextBox x:Name="SaturationBox" Style="{StaticResource ValueBox}"/>
                    </StackPanel>
                    <StackPanel Grid.Column="4">
                        <TextBlock Text="V" Foreground="{StaticResource MutedBrush}" FontSize="11" Margin="0,0,0,4"/>
                        <TextBox x:Name="BrightnessBox" Style="{StaticResource ValueBox}"/>
                    </StackPanel>
                </Grid>

                <TextBlock Text="HEX · sRGB" FontWeight="SemiBold" Margin="0,0,0,7"/>
                <TextBox x:Name="HexBox" Style="{StaticResource ValueBox}" FontFamily="Consolas"
                         FontSize="14" MaxLength="7" Text="#000000"/>
                <TextBlock Text="RGB: 0–255   ·   HSV: H 0–360, S/V 0–1"
                           FontSize="10" Foreground="{StaticResource MutedBrush}" Margin="0,8,0,0"/>
            </StackPanel>
        </Grid>

        <StackPanel Grid.Row="2" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,15,0,0">
            <Button x:Name="CancelPickerButton" Content="Cancel" Style="{StaticResource ActionButton}" Margin="0,0,8,0" IsCancel="True"/>
            <Button x:Name="AcceptPickerButton" Content="OK" Style="{StaticResource PrimaryButton}" IsDefault="True"/>
        </StackPanel>
    </Grid>
</Window>
"@

    $pickerReader = New-Object System.Xml.XmlNodeReader $pickerXaml
    $pickerWindow = [System.Windows.Markup.XamlReader]::Load($pickerReader)
    if ($null -ne $OwnerWindow) {
        $pickerWindow.Owner = $OwnerWindow
    }

    $wheelCanvas = $pickerWindow.FindName('WheelCanvas')
    $wheelImage = $pickerWindow.FindName('WheelImage')
    $wheelMarker = $pickerWindow.FindName('WheelMarker')
    $hueSlider = $pickerWindow.FindName('HueSlider')
    $saturationSlider = $pickerWindow.FindName('SaturationSlider')
    $valueSlider = $pickerWindow.FindName('ValueSlider')
    $oldColorBrush = $pickerWindow.FindName('OldColorBrush')
    $newColorBrush = $pickerWindow.FindName('NewColorBrush')
    $redBox = $pickerWindow.FindName('RedBox')
    $greenBox = $pickerWindow.FindName('GreenBox')
    $blueBox = $pickerWindow.FindName('BlueBox')
    $hueBox = $pickerWindow.FindName('HueBox')
    $saturationBox = $pickerWindow.FindName('SaturationBox')
    $brightnessBox = $pickerWindow.FindName('BrightnessBox')
    $hexBox = $pickerWindow.FindName('HexBox')
    $acceptPickerButton = $pickerWindow.FindName('AcceptPickerButton')

    $initialHsv = Convert-WpfColorToHsv -Color $InitialWpfColor
    $script:PickerContext = @{
        Color = $InitialWpfColor
        Hue = [double]$initialHsv.H
        Saturation = [double]$initialHsv.S
        Value = [double]$initialHsv.V
        Updating = $false
    }
    $wheelRadius = 104.0

    $wheelImage.Source = New-ColorWheelBitmap -Size 224
    $oldColorBrush.Color = $InitialWpfColor

    function Set-PickerMarker {
        $angle = $script:PickerContext.Hue * [Math]::PI / 180.0
        $distance = $script:PickerContext.Saturation * $wheelRadius
        $x = 112.0 + ([Math]::Cos($angle) * $distance) - 7.0
        $y = 112.0 + ([Math]::Sin($angle) * $distance) - 7.0
        [System.Windows.Controls.Canvas]::SetLeft($wheelMarker, $x)
        [System.Windows.Controls.Canvas]::SetTop($wheelMarker, $y)
    }

    function Set-PickerColor {
        param([System.Windows.Media.Color]$Color)

        $script:PickerContext.Updating = $true
        $script:PickerContext.Color = $Color
        $hsv = Convert-WpfColorToHsv -Color $Color
        $script:PickerContext.Hue = [double]$hsv.H
        $script:PickerContext.Saturation = [double]$hsv.S
        $script:PickerContext.Value = [double]$hsv.V

        $newColorBrush.Color = $Color
        $redBox.Text = [string]$Color.R
        $greenBox.Text = [string]$Color.G
        $blueBox.Text = [string]$Color.B
        $hueBox.Text = $script:PickerContext.Hue.ToString('0.0', [Globalization.CultureInfo]::InvariantCulture)
        $saturationBox.Text = $script:PickerContext.Saturation.ToString('0.000', [Globalization.CultureInfo]::InvariantCulture)
        $brightnessBox.Text = $script:PickerContext.Value.ToString('0.000', [Globalization.CultureInfo]::InvariantCulture)
        $hexBox.Text = Convert-WpfColorToHexString -Color $Color

        $fullValueColor = Convert-HsvToWpfColor -Hue $script:PickerContext.Hue -Saturation 1.0 -Value 1.0
        $saturationStartColor = Convert-HsvToWpfColor -Hue $script:PickerContext.Hue -Saturation 0.0 -Value $script:PickerContext.Value
        $saturationColor = Convert-HsvToWpfColor -Hue $script:PickerContext.Hue -Saturation 1.0 -Value $script:PickerContext.Value
        $hueStops = [System.Windows.Media.GradientStopCollection]::new()
        $hueStops.Add([System.Windows.Media.GradientStop]::new([System.Windows.Media.Colors]::Red, 0.0))
        $hueStops.Add([System.Windows.Media.GradientStop]::new([System.Windows.Media.Colors]::Yellow, 1.0 / 6.0))
        $hueStops.Add([System.Windows.Media.GradientStop]::new([System.Windows.Media.Colors]::Lime, 2.0 / 6.0))
        $hueStops.Add([System.Windows.Media.GradientStop]::new([System.Windows.Media.Colors]::Cyan, 3.0 / 6.0))
        $hueStops.Add([System.Windows.Media.GradientStop]::new([System.Windows.Media.Colors]::Blue, 4.0 / 6.0))
        $hueStops.Add([System.Windows.Media.GradientStop]::new([System.Windows.Media.Colors]::Magenta, 5.0 / 6.0))
        $hueStops.Add([System.Windows.Media.GradientStop]::new([System.Windows.Media.Colors]::Red, 1.0))
        $hueSlider.Background = [System.Windows.Media.LinearGradientBrush]::new($hueStops, 0.0)
        $saturationSlider.Background = [System.Windows.Media.LinearGradientBrush]::new(
            $saturationStartColor, $saturationColor,
            [System.Windows.Point]::new(0, 0), [System.Windows.Point]::new(1, 0)
        )
        $valueSlider.Background = [System.Windows.Media.LinearGradientBrush]::new(
            [System.Windows.Media.Colors]::Black, $fullValueColor,
            [System.Windows.Point]::new(0, 0), [System.Windows.Point]::new(1, 0)
        )

        $hueSlider.Value = $script:PickerContext.Hue
        $saturationSlider.Value = $script:PickerContext.Saturation
        $valueSlider.Value = $script:PickerContext.Value
        Set-PickerMarker
        $script:PickerContext.Updating = $false

        if ($null -ne $PreviewCallback) {
            & $PreviewCallback $Color
        }
    }

    function Set-PickerWheelPosition {
        param([System.Windows.Point]$Position)

        $dx = $Position.X - 112.0
        $dy = $Position.Y - 112.0
        $distance = [Math]::Sqrt(($dx * $dx) + ($dy * $dy))
        if ($distance -gt $wheelRadius) {
            $scale = $wheelRadius / $distance
            $dx *= $scale
            $dy *= $scale
            $distance = $wheelRadius
        }

        $script:PickerContext.Hue = ([Math]::Atan2($dy, $dx) * 180.0 / [Math]::PI + 360.0) % 360.0
        $script:PickerContext.Saturation = [Math]::Min(1.0, $distance / $wheelRadius)
        $selected = Convert-HsvToWpfColor -Hue $script:PickerContext.Hue -Saturation $script:PickerContext.Saturation -Value $script:PickerContext.Value
        Set-PickerColor -Color $selected
    }

    function Update-PickerFromNumericFields {
        param([ValidateSet('RGB', 'HSV')][string]$Mode)

        if ($Mode -eq 'RGB') {
            $r = 0
            $g = 0
            $b = 0
            $valid = [int]::TryParse($redBox.Text, [ref]$r) -and
                     [int]::TryParse($greenBox.Text, [ref]$g) -and
                     [int]::TryParse($blueBox.Text, [ref]$b)

            if ($valid) {
                $r = [Math]::Max(0, [Math]::Min(255, $r))
                $g = [Math]::Max(0, [Math]::Min(255, $g))
                $b = [Math]::Max(0, [Math]::Min(255, $b))
                Set-PickerColor -Color ([System.Windows.Media.Color]::FromRgb([byte]$r, [byte]$g, [byte]$b))
                return
            }
        }
        else {
            $h = 0.0
            $s = 0.0
            $v = 0.0
            $culture = [Globalization.CultureInfo]::InvariantCulture
            $styles = [Globalization.NumberStyles]::Float
            $valid = [double]::TryParse($hueBox.Text, $styles, $culture, [ref]$h) -and
                     [double]::TryParse($saturationBox.Text, $styles, $culture, [ref]$s) -and
                     [double]::TryParse($brightnessBox.Text, $styles, $culture, [ref]$v)

            if ($valid) {
                $h = [Math]::Max(0.0, [Math]::Min(360.0, $h))
                $s = [Math]::Max(0.0, [Math]::Min(1.0, $s))
                $v = [Math]::Max(0.0, [Math]::Min(1.0, $v))
                Set-PickerColor -Color (Convert-HsvToWpfColor -Hue $h -Saturation $s -Value $v)
                return
            }
        }

        Set-PickerColor -Color $script:PickerContext.Color
    }

    function Update-PickerFromHexField {
        if ($hexBox.Text -match '^#?([0-9A-Fa-f]{6})$') {
            $value = [Convert]::ToInt32($Matches[1], 16)
            $color = [System.Windows.Media.Color]::FromRgb(
                [byte](($value -shr 16) -band 255),
                [byte](($value -shr 8) -band 255),
                [byte]($value -band 255)
            )
            Set-PickerColor -Color $color
        }
        else {
            Set-PickerColor -Color $script:PickerContext.Color
        }
    }

    $wheelCanvas.Add_PreviewMouseLeftButtonDown({
        Set-PickerWheelPosition -Position $_.GetPosition($wheelCanvas)
        [void]$wheelCanvas.CaptureMouse()
    })
    $wheelCanvas.Add_MouseMove({
        if ($wheelCanvas.IsMouseCaptured -and $_.LeftButton -eq [System.Windows.Input.MouseButtonState]::Pressed) {
            Set-PickerWheelPosition -Position $_.GetPosition($wheelCanvas)
        }
    })
    $wheelCanvas.Add_MouseLeftButtonUp({
        if ($wheelCanvas.IsMouseCaptured) {
            [void]$wheelCanvas.ReleaseMouseCapture()
        }
    })

    $hueSlider.Add_ValueChanged({
        if (-not $script:PickerContext.Updating) {
            $script:PickerContext.Hue = [double]$hueSlider.Value
            Set-PickerColor -Color (Convert-HsvToWpfColor -Hue $script:PickerContext.Hue -Saturation $script:PickerContext.Saturation -Value $script:PickerContext.Value)
        }
    })
    $saturationSlider.Add_ValueChanged({
        if (-not $script:PickerContext.Updating) {
            $script:PickerContext.Saturation = [double]$saturationSlider.Value
            Set-PickerColor -Color (Convert-HsvToWpfColor -Hue $script:PickerContext.Hue -Saturation $script:PickerContext.Saturation -Value $script:PickerContext.Value)
        }
    })
    $valueSlider.Add_ValueChanged({
        if (-not $script:PickerContext.Updating) {
            $script:PickerContext.Value = [double]$valueSlider.Value
            Set-PickerColor -Color (Convert-HsvToWpfColor -Hue $script:PickerContext.Hue -Saturation $script:PickerContext.Saturation -Value $script:PickerContext.Value)
        }
    })

    foreach ($field in @($redBox, $greenBox, $blueBox)) {
        $field.Add_LostFocus({ Update-PickerFromNumericFields -Mode 'RGB' })
    }
    foreach ($field in @($hueBox, $saturationBox, $brightnessBox)) {
        $field.Add_LostFocus({ Update-PickerFromNumericFields -Mode 'HSV' })
    }
    $hexBox.Add_TextChanged({
        if (-not $script:PickerContext.Updating -and $hexBox.Text -match '^#?([0-9A-Fa-f]{6})

    $acceptPickerButton.Add_Click({
        $pickerWindow.DialogResult = $true
    })

    $pickerWindow.Add_Loaded({
        Enable-DarkTitleBar -TargetWindow $pickerWindow
    })

    Set-PickerColor -Color $InitialWpfColor
    $dialogResult = $pickerWindow.ShowDialog()

    $resultColor = $script:PickerContext.Color
    if ($dialogResult -ne $true -and $null -ne $PreviewCallback) {
        & $PreviewCallback $InitialWpfColor
    }
    Remove-Variable -Name PickerContext -Scope Script -ErrorAction SilentlyContinue

    if ($dialogResult -eq $true) {
        return @{
            Picked = $true
            Color = $resultColor
        }
    }

    return @{ Picked = $false }
}

#endregion
#region Event Handlers

$editFillButton.Add_Click({
    $pick = Invoke-WpfColorPicker -InitialWpfColor $script:State.CurrentFill -OwnerWindow $window -PreviewCallback {
        param($PreviewColor)
        $script:State.CurrentFill = $PreviewColor
        Sync-ColorUi
    }
    if ($pick.Picked) {
        $script:State.CurrentFill = $pick.Color
        Sync-ColorUi
    }
})

$editBorderButton.Add_Click({
    $pick = Invoke-WpfColorPicker -InitialWpfColor $script:State.CurrentBorder -OwnerWindow $window -PreviewCallback {
        param($PreviewColor)
        $script:State.CurrentBorder = $PreviewColor
        Sync-ColorUi
    }
    if ($pick.Picked) {
        $script:State.CurrentBorder = $pick.Color
        Sync-ColorUi
    }
})

$resetButton.Add_Click({
    $script:State.CurrentFill = $script:DefaultFill
    $script:State.CurrentBorder = $script:DefaultBorder
    Sync-ColorUi
})

$cancelButton.Add_Click({
    $script:State.CurrentFill = $script:State.InitialFill
    $script:State.CurrentBorder = $script:State.InitialBorder
    Sync-ColorUi
    $window.Close()
})

$applyButton.Add_Click({
    $applyResult = Set-SelectionColorsToSystem `
        -FillColor $script:State.CurrentFill `
        -BorderColor $script:State.CurrentBorder

    if ($applyResult.Success) {
        $script:State.InitialFill = $script:State.CurrentFill
        $script:State.InitialBorder = $script:State.CurrentBorder
        Sync-ColorUi
        $statusText.Text = $applyResult.Message

        [void][System.Windows.MessageBox]::Show(
            $window,
            $applyResult.Message,
            'Selection Studio',
            [System.Windows.MessageBoxButton]::OK,
            [System.Windows.MessageBoxImage]::Information
        )
    }
    else {
        [void][System.Windows.MessageBox]::Show(
            $window,
            $applyResult.Message,
            'Selection Studio - Error',
            [System.Windows.MessageBoxButton]::OK,
            [System.Windows.MessageBoxImage]::Error
        )
    }
})

$window.Add_Loaded({
    Enable-DarkTitleBar -TargetWindow $window
})

#endregion

$loadedColors = Read-SystemSelectionColors
$script:State.InitialFill   = $loadedColors.Fill
$script:State.InitialBorder = $loadedColors.Border
$script:State.CurrentFill   = $loadedColors.Fill
$script:State.CurrentBorder = $loadedColors.Border

Sync-ColorUi
[void]$window.ShowDialog()) {
            Update-PickerFromHexField
        }
    })
    $hexBox.Add_LostFocus({ Update-PickerFromHexField })

    $acceptPickerButton.Add_Click({
        $pickerWindow.DialogResult = $true
    })

    $pickerWindow.Add_Loaded({
        Enable-DarkTitleBar -TargetWindow $pickerWindow
    })

    Set-PickerColor -Color $InitialWpfColor
    $dialogResult = $pickerWindow.ShowDialog()

    $resultColor = $script:PickerContext.Color
    Remove-Variable -Name PickerContext -Scope Script -ErrorAction SilentlyContinue

    if ($dialogResult -eq $true) {
        return @{
            Picked = $true
            Color = $resultColor
        }
    }

    return @{ Picked = $false }
}

#endregion
#region Event Handlers

$editFillButton.Add_Click({
    $pick = Invoke-WpfColorPicker -InitialWpfColor $script:State.CurrentFill -OwnerWindow $window
    if ($pick.Picked) {
        $script:State.CurrentFill = $pick.Color
        Sync-ColorUi
    }
})

$editBorderButton.Add_Click({
    $pick = Invoke-WpfColorPicker -InitialWpfColor $script:State.CurrentBorder -OwnerWindow $window
    if ($pick.Picked) {
        $script:State.CurrentBorder = $pick.Color
        Sync-ColorUi
    }
})

$resetButton.Add_Click({
    $script:State.CurrentFill = $script:DefaultFill
    $script:State.CurrentBorder = $script:DefaultBorder
    Sync-ColorUi
})

$cancelButton.Add_Click({
    $script:State.CurrentFill = $script:State.InitialFill
    $script:State.CurrentBorder = $script:State.InitialBorder
    Sync-ColorUi
    $window.Close()
})

$applyButton.Add_Click({
    $applyResult = Set-SelectionColorsToSystem `
        -FillColor $script:State.CurrentFill `
        -BorderColor $script:State.CurrentBorder

    if ($applyResult.Success) {
        $script:State.InitialFill = $script:State.CurrentFill
        $script:State.InitialBorder = $script:State.CurrentBorder
        Sync-ColorUi
        $statusText.Text = $applyResult.Message

        [void][System.Windows.MessageBox]::Show(
            $window,
            $applyResult.Message,
            'Selection Studio',
            [System.Windows.MessageBoxButton]::OK,
            [System.Windows.MessageBoxImage]::Information
        )
    }
    else {
        [void][System.Windows.MessageBox]::Show(
            $window,
            $applyResult.Message,
            'Selection Studio - Error',
            [System.Windows.MessageBoxButton]::OK,
            [System.Windows.MessageBoxImage]::Error
        )
    }
})

$window.Add_Loaded({
    Enable-DarkTitleBar -TargetWindow $window
})

#endregion

$loadedColors = Read-SystemSelectionColors
$script:State.InitialFill   = $loadedColors.Fill
$script:State.InitialBorder = $loadedColors.Border
$script:State.CurrentFill   = $loadedColors.Fill
$script:State.CurrentBorder = $loadedColors.Border

Sync-ColorUi
[void]$window.ShowDialog()