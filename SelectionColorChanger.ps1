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
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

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

function Convert-WpfColorToDrawingColor {
    param([System.Windows.Media.Color]$Color)
    return [System.Drawing.Color]::FromArgb(255, [int]$Color.R, [int]$Color.G, [int]$Color.B)
}

function Convert-DrawingColorToWpfColor {
    param([System.Drawing.Color]$Color)
    return [System.Windows.Media.Color]::FromRgb([byte]$Color.R, [byte]$Color.G, [byte]$Color.B)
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

function Invoke-SystemColorPicker {
    param([System.Windows.Media.Color]$InitialWpfColor)

    $dialog = New-Object System.Windows.Forms.ColorDialog
    $dialog.FullOpen = $true
    $dialog.AnyColor = $true
    $dialog.Color = Convert-WpfColorToDrawingColor -Color $InitialWpfColor

    try {
        if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            return @{
                Picked = $true
                Color  = Convert-DrawingColorToWpfColor -Color $dialog.Color
            }
        }
    }
    finally {
        $dialog.Dispose()
    }

    return @{ Picked = $false }
}

#endregion
#region Event Handlers

$editFillButton.Add_Click({
    $pick = Invoke-SystemColorPicker -InitialWpfColor $script:State.CurrentFill
    if ($pick.Picked) {
        $script:State.CurrentFill = $pick.Color
        Sync-ColorUi
    }
})

$editBorderButton.Add_Click({
    $pick = Invoke-SystemColorPicker -InitialWpfColor $script:State.CurrentBorder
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