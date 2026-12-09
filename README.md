# SelectionColorChanger

A pair of single-file PowerShell desktop utilities for changing the Windows selection fill and outline colors.

Both editions update the current user's `HKCU\\Control Panel\\Colors` values (`HotTrackingColor` and `Hilight`) and apply the corresponding Win32 system color slots with `SetSysColors`.

> **Development transparency:** AI assistance was used during development, including OpenAI Codex and ChatGPT. The code is maintained and reviewed as part of this project.

## Editions

| Script | UI technology | PowerShell | Intended systems |
|---|---|---:|---|
| `SelectionColorChanger.ps1` | WPF + classic Windows Forms ColorDialog | 5.1+ | Windows 10 / 11 |
| `SelectionColorChanger.WinUI3.ps1` | WinUI 3 ColorPicker | 7.0+ | Windows 10 22H2 (build 19045) / 11 |

### Classic edition

The classic edition is the lightweight compatibility option. It keeps the WPF interface and uses the standard Windows color dialog.

**Requirements**
- Windows 10 or Windows 11
- Windows PowerShell 5.1+
- STA mode

Run it with:

```powershell
powershell.exe -STA -File .\\SelectionColorChanger.ps1
```

### WinUI 3 edition

The modern edition uses the native WinUI 3 `ColorPicker` control, including its ring spectrum and built-in color input controls.

The C# application source and project definition are embedded in `SelectionColorChanger.WinUI3.ps1`. On first launch, the script creates a build workspace under:

```text
%LOCALAPPDATA%\\SelectionColorChanger\\WinUI3
```

It restores and builds a self-contained WinUI 3 application, then caches the result there. No separate C# source file, project file, DLL, or EXE needs to be downloaded from this repository.

**Requirements**
- x64 Windows 10 22H2 (build 19045) or Windows 11
- PowerShell 7
- .NET 8 SDK (needed to build the embedded application on first launch)
- Internet access on first launch to restore the Windows App SDK NuGet package

Run it with:

```powershell
pwsh -File .\\SelectionColorChanger.WinUI3.ps1
```

The first launch takes longer because the application is built and its dependencies are restored. Later launches use the cached application.

## Features

- Separate **Selection Color** (fill) and **Selection Outline** controls.
- HEX and RGB readouts.
- Reset to the project's default colors:
  - Fill: `#0066CC` (`0 102 204`)
  - Outline: `#0078D7` (`0 120 215`)
- Apply changes to the current Windows session.
- Cancel without applying pending changes.
- Error reporting when registry writes or native system-color application fail.

## System color mapping

| UI setting | Registry value | Win32 system color |
|---|---|---|
| Selection Color (fill) | `HotTrackingColor` | `COLOR_HOTLIGHT` |
| Selection Outline | `Hilight` | `COLOR_HIGHLIGHT` |

**Important:** These are Windows system color slots, not Explorer-only settings. Other applications may use them for hyperlinks or selected UI elements. Some applications may need to be restarted before their appearance updates.

## Disclaimer

This utility changes values in the current user's registry and calls the Win32 `SetSysColors` API. Review the selected colors before applying them.
