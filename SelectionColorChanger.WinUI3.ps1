#requires -Version 7.0

<#
.SYNOPSIS
    Modern WinUI 3 edition of Selection Colors.

.DESCRIPTION
    The application source is embedded in this PowerShell script. On first run,
    the script creates a temporary .NET project, restores/builds it, and caches
    the self-contained WinUI 3 application under LOCALAPPDATA.

    Requirements:
      - Windows 10 22H2 (build 19045) or Windows 11
      - PowerShell 7
      - .NET 8 SDK (used only to build the embedded application on first run)
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
    throw 'Selection Colors WinUI 3 is supported on Windows only.'
}

$windowsBuild = [Environment]::OSVersion.Version.Build
if ($windowsBuild -lt 19045) {
    throw "Windows 10 22H2 (build 19045) or newer is required. Detected build: $windowsBuild."
}

if ([Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne [Runtime.InteropServices.Architecture]::X64) {
    throw 'The WinUI 3 edition currently targets x64 Windows.'
}

$dotnet = Get-Command dotnet -ErrorAction SilentlyContinue
if ($null -eq $dotnet) {
    throw 'The .NET 8 SDK is required for the first launch. Install it from https://dotnet.microsoft.com/download/dotnet/8.0 and run this script again.'
}

$sdkList = & dotnet --list-sdks 2>$null
$hasNet8Sdk = $false
foreach ($sdk in $sdkList) {
    if ($sdk -match '^8\.') {
        $hasNet8Sdk = $true
        break
    }
}
if (-not $hasNet8Sdk) {
    throw 'The .NET 8 SDK was not found. Install the .NET 8 SDK and run this script again.'
}

$cacheRoot = Join-Path $env:LOCALAPPDATA 'SelectionColorChanger\WinUI3\0.1.0'
$projectPath = Join-Path $cacheRoot 'SelectionColorChanger.WinUI3.csproj'
$publishPath = Join-Path $cacheRoot 'publish'
$executablePath = Join-Path $publishPath 'SelectionColorChanger.WinUI3.exe'

$projectSource = @'
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <OutputType>WinExe</OutputType>
    <TargetFramework>net8.0-windows10.0.19041.0</TargetFramework>
    <SupportedOSPlatformVersion>10.0.19045.0</SupportedOSPlatformVersion>
    <UseWinUI>true</UseWinUI>
    <WindowsPackageType>None</WindowsPackageType>
    <WindowsAppSDKSelfContained>true</WindowsAppSDKSelfContained>
    <EnableMsixTooling>false</EnableMsixTooling>
    <Nullable>enable</Nullable>
    <ImplicitUsings>enable</ImplicitUsings>
    <AssemblyName>SelectionColorChanger.WinUI3</AssemblyName>
    <RootNamespace>SelectionColorChanger</RootNamespace>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Microsoft.WindowsAppSDK" Version="1.8.260921001" />
  </ItemGroup>
</Project>
'@

$appXaml = @'
<Application
    x:Class="SelectionColorChanger.App"
    xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
    xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
    <Application.Resources />
</Application>
'@

$appCode = @'
using Microsoft.UI.Xaml;

namespace SelectionColorChanger;

public partial class App : Application
{
    private Window? _window;

    public App()
    {
        InitializeComponent();
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        _window = new MainWindow();
        _window.Activate();
    }
}
'@

$programCode = @'
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using System;
using System.Threading;

namespace SelectionColorChanger;

internal static class Program
{
    [STAThread]
    private static void Main(string[] args)
    {
        WinRT.ComWrappersSupport.InitializeComWrappers();
        Application.Start(_ =>
        {
            var queue = DispatcherQueue.GetForCurrentThread();
            SynchronizationContext.SetSynchronizationContext(
                new DispatcherQueueSynchronizationContext(queue));
            new App();
        });
    }
}
'@

$windowCode = @'
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using System;
using System.Runtime.InteropServices;
using Microsoft.Win32;
using Windows.UI;

namespace SelectionColorChanger;

public sealed class MainWindow : Window
{
    private const int ColorHighlight = 13;
    private const int ColorHotlight = 26;

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool SetSysColors(int count, int[] elements, int[] colors);

    private static readonly Color DefaultFill = Color.FromArgb(255, 0, 102, 204);
    private static readonly Color DefaultOutline = Color.FromArgb(255, 0, 120, 215);

    private Color _fill;
    private Color _outline;
    private Color _initialFill;
    private Color _initialOutline;

    private readonly StackPanel _root;
    private readonly TextBlock _fillDetails;
    private readonly TextBlock _outlineDetails;
    private readonly Border _fillSwatch;
    private readonly Border _outlineSwatch;
    private readonly TextBlock _status;

    public MainWindow()
    {
        Title = "Selection Colors";

        var scroll = new ScrollViewer();
        var page = new Grid
        {
            Padding = new Thickness(24),
            RequestedTheme = ElementTheme.Dark
        };
        _root = new StackPanel { Spacing = 16 };
        page.Children.Add(_root);
        scroll.Content = page;
        Content = scroll;

        _root.Children.Add(new TextBlock
        {
            Text = "Selection Colors",
            FontSize = 26,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold
        });
        _root.Children.Add(new TextBlock
        {
            Text = "Customize the Windows selection rectangle fill and outline.",
            Opacity = 0.72,
            TextWrapping = TextWrapping.Wrap
        });

        _fill = ReadColor("HotTrackingColor", DefaultFill);
        _outline = ReadColor("Hilight", DefaultOutline);
        _initialFill = _fill;
        _initialOutline = _outline;

        (_fillSwatch, _fillDetails) = AddColorCard("Selection Color", _fill, async color =>
        {
            var selected = await PickColorAsync("Selection Color", color);
            if (selected is Color next)
            {
                _fill = next;
                UpdateColorCard(_fillSwatch, _fillDetails, _fill);
                SetStatus("Selection color changed. Apply to save it.");
            }
        });

        (_outlineSwatch, _outlineDetails) = AddColorCard("Selection Outline", _outline, async color =>
        {
            var selected = await PickColorAsync("Selection Outline", color);
            if (selected is Color next)
            {
                _outline = next;
                UpdateColorCard(_outlineSwatch, _outlineDetails, _outline);
                SetStatus("Outline color changed. Apply to save it.");
            }
        });

        var actions = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 8,
            HorizontalAlignment = HorizontalAlignment.Right
        };

        var reset = new Button { Content = "Reset", MinWidth = 92 };
        reset.Click += (_, _) =>
        {
            _fill = DefaultFill;
            _outline = DefaultOutline;
            RefreshCards();
            SetStatus("Default colors selected. Apply to save them.");
        };

        var cancel = new Button { Content = "Cancel", MinWidth = 92 };
        cancel.Click += (_, _) => Close();

        var apply = new Button
        {
            Content = "Apply",
            MinWidth = 112
        };
        apply.Click += async (_, _) => await ApplyAsync();

        actions.Children.Add(reset);
        actions.Children.Add(cancel);
        actions.Children.Add(apply);
        _root.Children.Add(actions);

        _status = new TextBlock
        {
            Opacity = 0.72,
            TextWrapping = TextWrapping.Wrap
        };
        _root.Children.Add(_status);
        RefreshCards();
        SetStatus("Current Windows colors loaded.");
    }

    private (Border Swatch, TextBlock Details) AddColorCard(
        string title,
        Color color,
        Func<Color, System.Threading.Tasks.Task> onPick)
    {
        var card = new StackPanel { Spacing = 9 };
        var cardFrame = new Border
        {
            Padding = new Thickness(16),
            CornerRadius = new CornerRadius(9),
            Background = new SolidColorBrush(Color.FromArgb(255, 39, 39, 42)),
            Child = card
        };

        card.Children.Add(new TextBlock
        {
            Text = title,
            FontSize = 17,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold
        });

        var swatch = new Border
        {
            Height = 62,
            CornerRadius = new CornerRadius(7),
            BorderThickness = new Thickness(1),
            BorderBrush = new SolidColorBrush(Color.FromArgb(255, 80, 80, 84)),
            Background = new SolidColorBrush(color)
        };
        card.Children.Add(swatch);

        var details = new TextBlock { FontFamily = new FontFamily("Consolas") };
        card.Children.Add(details);

        var change = new Button
        {
            Content = "Change color...",
            HorizontalAlignment = HorizontalAlignment.Left,
            MinWidth = 132
        };
        change.Click += async (_, _) =>
        {
            var current = swatch.Background is SolidColorBrush brush ? brush.Color : color;
            await onPick(current);
        };
        card.Children.Add(change);

        _root.Children.Add(cardFrame);
        UpdateColorCard(swatch, details, color);
        return (swatch, details);
    }

    private static void UpdateColorCard(Border swatch, TextBlock details, Color color)
    {
        swatch.Background = new SolidColorBrush(color);
        details.Text = $"{ToHex(color)}    RGB {color.R} {color.G} {color.B}";
    }

    private void RefreshCards()
    {
        UpdateColorCard(_fillSwatch, _fillDetails, _fill);
        UpdateColorCard(_outlineSwatch, _outlineDetails, _outline);
    }

    private async System.Threading.Tasks.Task<Color?> PickColorAsync(string title, Color initial)
    {
        var picker = new ColorPicker
        {
            Color = initial,
            IsAlphaEnabled = false,
            IsColorPreviewVisible = true,
            IsMoreButtonVisible = true,
            ColorSpectrumShape = ColorSpectrumShape.Ring,
            MinWidth = 330
        };

        var dialog = new ContentDialog
        {
            Title = title,
            Content = picker,
            PrimaryButtonText = "OK",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Primary,
            XamlRoot = _root.XamlRoot
        };

        var result = await dialog.ShowAsync();
        return result == ContentDialogResult.Primary ? picker.Color : null;
    }

    private async System.Threading.Tasks.Task ApplyAsync()
    {
        try
        {
            using var key = Registry.CurrentUser.CreateSubKey(@"Control Panel\Colors");
            if (key is null)
                throw new InvalidOperationException("Could not open HKCU\\Control Panel\\Colors.");

            key.SetValue("HotTrackingColor", ToRgbString(_fill), RegistryValueKind.String);
            key.SetValue("Hilight", ToRgbString(_outline), RegistryValueKind.String);

            int[] elements = { ColorHotlight, ColorHighlight };
            int[] values = { ToColorRef(_fill), ToColorRef(_outline) };

            if (!SetSysColors(2, elements, values))
            {
                int error = Marshal.GetLastWin32Error();
                throw new System.ComponentModel.Win32Exception(error);
            }

            _initialFill = _fill;
            _initialOutline = _outline;
            SetStatus("Colors saved and applied to the current Windows session.");
            await ShowMessageAsync("Selection colors were saved and applied.");
        }
        catch (Exception ex)
        {
            await ShowMessageAsync($"Could not apply the colors:\n{ex.Message}", true);
        }
    }

    private async System.Threading.Tasks.Task ShowMessageAsync(string message, bool isError = false)
    {
        var dialog = new ContentDialog
        {
            Title = isError ? "Selection Colors - Error" : "Selection Colors",
            Content = message,
            CloseButtonText = "OK",
            XamlRoot = _root.XamlRoot
        };
        await dialog.ShowAsync();
    }

    private void SetStatus(string message) => _status.Text = message;

    private static Color ReadColor(string name, Color fallback)
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(@"Control Panel\Colors", false);
            var value = key?.GetValue(name) as string;
            if (string.IsNullOrWhiteSpace(value))
                return fallback;

            var parts = value.Split(' ', StringSplitOptions.RemoveEmptyEntries);
            if (parts.Length != 3 ||
                !byte.TryParse(parts[0], out byte r) ||
                !byte.TryParse(parts[1], out byte g) ||
                !byte.TryParse(parts[2], out byte b))
                return fallback;

            return Color.FromArgb(255, r, g, b);
        }
        catch
        {
            return fallback;
        }
    }

    private static string ToHex(Color color) =>
        $"#{color.R:X2}{color.G:X2}{color.B:X2}";

    private static string ToRgbString(Color color) =>
        $"{color.R} {color.G} {color.B}";

    private static int ToColorRef(Color color) =>
        color.R | (color.G << 8) | (color.B << 16);
}
'@

New-Item -ItemType Directory -Path $cacheRoot -Force | Out-Null
Set-Content -LiteralPath $projectPath -Value $projectSource -Encoding utf8NoBOM
Set-Content -LiteralPath (Join-Path $cacheRoot 'App.xaml') -Value $appXaml -Encoding utf8NoBOM
Set-Content -LiteralPath (Join-Path $cacheRoot 'App.xaml.cs') -Value $appCode -Encoding utf8NoBOM
Set-Content -LiteralPath (Join-Path $cacheRoot 'Program.cs') -Value $programCode -Encoding utf8NoBOM
Set-Content -LiteralPath (Join-Path $cacheRoot 'MainWindow.cs') -Value $windowCode -Encoding utf8NoBOM

if (-not (Test-Path -LiteralPath $executablePath)) {
    Write-Host 'Building the embedded WinUI 3 application (first launch)...'
    & dotnet publish $projectPath -c Release -r win-x64 --self-contained true -o $publishPath --nologo
    if ($LASTEXITCODE -ne 0) {
        throw "WinUI 3 build failed with exit code $LASTEXITCODE."
    }
}

if (-not (Test-Path -LiteralPath $executablePath)) {
    throw "The WinUI 3 executable was not produced: $executablePath"
}

Start-Process -FilePath $executablePath -Wait
