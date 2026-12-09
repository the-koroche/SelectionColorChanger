# SelectionColorChanger

A single-file PowerShell + WPF utility for viewing and customizing the Windows selection rectangle fill and outline colors.

It stores the selected RGB values in `HKCU\Control Panel\Colors` (`HotTrackingColor` and `Hilight`) and applies them to the current Windows session with the Win32 `SetSysColors` API.

> **Development transparency:** AI assistance was used during development, including OpenAI Codex and ChatGPT. The code is maintained and reviewed as part of this project.

## Features

- Dark-mode WPF interface with an immersive dark title bar.
- Custom color-wheel picker for fill and outline colors.
- Live HEX and RGB readouts.
- Separate **Selection Color** (fill) and **Selection Outline** controls.
- Reset, cancel, and apply actions.
- Registry and Win32 error reporting.
- Automatically relaunches the script in a hidden PowerShell process, so the console window and its taskbar button do not remain visible.

## Requirements

- Windows 10 or Windows 11
- Windows PowerShell 5.1+
- STA mode (the script handles this automatically when launched normally)

## Usage

Run:

```powershell
powershell.exe -File .\SelectionColorChanger.ps1
```

The script starts a hidden STA PowerShell process and opens the WPF application. No additional files, PowerShell 7, .NET SDK, or build step are required.

## System color mapping

| UI setting | Registry value | Win32 system color |
|---|---|---|
| Selection Color (fill) | `HotTrackingColor` | `COLOR_HOTLIGHT` |
| Selection Outline | `Hilight` | `COLOR_HIGHLIGHT` |

**Important:** These are Windows system color slots, not Explorer-only settings. Other applications may use them for hyperlinks or selected UI elements. Some applications may need to be restarted before their appearance updates.

## Disclaimer

This utility changes values in the current user's registry and calls the Win32 `SetSysColors` API. Review the selected colors before applying them.
