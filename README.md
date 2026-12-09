# SelectionColorChanger

A PowerShell + WPF desktop utility (**Selection Studio**) for viewing and customizing the Windows selection rectangle fill and outline colors. It updates `HKCU\Control Panel\Colors` (`HotTrackingColor` and `Hilight`) and applies changes live via `SetSysColors` and system broadcast notifications (`WM_SETTINGCHANGE` and `WM_SYSCOLORCHANGE`).

> **Note:** This script was created with the help of **Gemini**.

## Features

- **Dark-Mode WPF Interface:** Styled with XAML resources and immersive dark title bar support (`DwmSetWindowAttribute`).
- **Separate Fill & Outline Controls:**
  - **Selection Color (Fill):** Maps to `HotTrackingColor` (`COLOR_HOTLIGHT`), defaulting to `#0066CC` (`0 102 204`).
  - **Selection Outline (Border):** Maps to `Hilight` (`COLOR_HIGHLIGHT`), defaulting to `#0078D7` (`0 120 215`).
- **System Color Picker:** Uses `System.Windows.Forms.ColorDialog` with full color selection and live HEX/RGB readouts.
- **Seamless Application & Rollback:** Writes RGB values to the current user's registry with rollback protection on write failure, calls `SetSysColors`, and notifies open windows.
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

> Some applications or UI surfaces may only pick up system color changes after restarting `explorer.exe` or signing back in.

## Disclaimer

This tool modifies `HKCU\Control Panel\Colors` and calls Win32 system color APIs. Use it at your own risk and verify your desired colors before applying.
