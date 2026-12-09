# SelectionColorChanger

A PowerShell + WPF desktop utility (**Selection Studio**) for viewing and customizing the Windows selection rectangle fill and outline colors. It stores the selected RGB values in `HKCU\Control Panel\Colors` (`HotTrackingColor` and `Hilight`) and applies them to the current Windows session with `SetSysColors`.

> **Note:** This script was created with the help of **Gemini** and **ChatGPT**.

## Features

- **Dark-Mode WPF Interface:** Styled with XAML resources and immersive dark title bar support (`DwmSetWindowAttribute`).
- **Separate Fill & Outline Controls:**
  - **Selection Color (Fill):** Maps to `HotTrackingColor` (`COLOR_HOTLIGHT`), defaulting to `#0066CC` (`0 102 204`).
  - **Selection Outline (Border):** Maps to `Hilight` (`COLOR_HIGHLIGHT`), defaulting to `#0078D7` (`0 120 215`).
- **System Color Picker:** Uses `System.Windows.Forms.ColorDialog` with full color selection and live HEX/RGB readouts.
- **Live System Apply:** Writes RGB values to the current user's registry and calls `SetSysColors`. Windows broadcasts `WM_SYSCOLORCHANGE` and repaints affected visible windows as part of that API call.
- **Error Reporting:** Checks the native API result and reports Win32 errors instead of showing a successful apply message when Windows rejects the change.
- **Reset & Cancel Actions:** Reset to Windows defaults, discard unsaved edits on cancel, or track unsaved changes in the status bar.

## Requirements

- Windows with PowerShell 5.1+
- STA (Single-Threaded Apartment) mode (required for WPF and Windows Forms dialogs)

## Usage

Run the script in STA mode from PowerShell:

```powershell
powershell.exe -STA -File .\SelectionColorChanger.ps1

```

1. Adjust **Selection Color** and/or **Selection Outline** using **Change Color...**.
2. Click **Apply** to save to the registry and trigger system color updates.
3. Click **Reset** to restore default colors (`#0066CC` and `#0078D7`) in the editor, or **Cancel** to revert unsaved changes and close.

> **System-wide effect:** `COLOR_HOTLIGHT` is the Win32 system color for hyperlinks, while `COLOR_HIGHLIGHT` is used for selected UI elements. Changing these system color slots may affect other applications too; this utility does not scope the colors exclusively to File Explorer's selection rectangle.

> Some applications or UI surfaces may only pick up system color changes after restarting `explorer.exe` or signing back in.

## Disclaimer

This tool modifies `HKCU\Control Panel\Colors` and calls Win32 system color APIs. Use it at your own risk and verify your desired colors before applying.
