# Daisy Shortcut

A lightweight, zero-delay native macOS menu-bar utility combining three everyday input shortcuts into a single low-resource background app (~5–15 MB RAM, ~0% idle CPU).

## Features
1. **Configurable Key → Switch Language** — Switch between all enabled macOS keyboard input sources instantaneously via Carbon `TISSelectInputSource` (without macOS HUD delay). Supports Right Command (default), Right Option, Left Command, Left Option, Left Control, Left Fn, Caps Lock, and Function keys (`F1`–`F20`). Normal modifier combinations (`Cmd+C`, `Cmd+V`, `Cmd+Click`, etc.) remain unaffected.
2. **Red Close Button → Quit Instance (Last Window)** — Clicking the top-left red close button quits the application instance only when closing its last remaining window (multi-window safe; `Finder` excluded).
3. **Top Button → Gestures / Custom Action** — Direct `IOHIDManager` + HID++ 2.0 (`ReprogControlsV4`) integration for Logitech POP Mouse without needing Logi Options+. Defaults to **Gestures** (or can be reassigned to Back, Forward, Mission Control, App Exposé, Show Desktop, Close Tab, Refresh, Copy, Paste, or Switch Language):
   - **Click** → Mission Control
   - **Hold + Move Up** → Mission Control
   - **Hold + Move Down** → App Exposé
   - **Hold + Move Left / Right** → Switch between desktops (follows **Natural Mouse Scrolling** direction)
4. **SmartWheel Button → Custom Action** — Assign the Logitech POP Mouse SmartWheel (middle click) button to **Back** (`⌘[`, default), Forward (`⌘]`), Mission Control, App Exposé, Show Desktop, Close Tab, Refresh, Copy, Paste, Switch Language, or standard Middle Click.
5. **Natural Mouse Scrolling** — Toggle mouse scroll wheel direction independently of Trackpad Natural scrolling; desktop swipe direction follows this setting automatically.

## Build & Install
```bash
./scripts/build_and_install.sh
```
Installs **`/Applications/Daisy Shortcut.app`**. Grant **Accessibility** and **Input Monitoring** permissions once in **System Settings → Privacy & Security**.
