# Daisy Shortcut

A lightweight, zero-delay native macOS menu-bar utility combining three everyday input shortcuts into a single low-resource background app (~5–15 MB RAM, ~0% idle CPU).

## Features
1. **Right `⌘` (Command) → English / Korean Toggle** — Solo-tap Right Command to switch input sources instantaneously via Carbon `TISSelectInputSource` (without macOS HUD delay). Normal `Cmd+C`, `Cmd+V`, `Cmd+Click` shortcuts remain unaffected.
2. **Red Close Button → Quit Instance (Last Window)** — Clicking the top-left red close button quits the application instance only when closing its last remaining window (multi-window safe; `Finder` excluded).
3. **Logitech POP Mouse Gesture Button → Window Navigation** — Direct `IOHIDManager` + HID++ 2.0 (`ReprogControlsV4`) integration without needing Logi Options+:
   - **Click** → Mission Control
   - **Hold + Move Up** → Mission Control
   - **Hold + Move Down** → App Exposé
   - **Hold + Move Left / Right** → Switch between desktops

## Build & Install
```bash
./scripts/build_and_install.sh
```
Installs **`/Applications/Daisy Shortcut.app`**. Grant **Accessibility** and **Input Monitoring** permissions once in **System Settings → Privacy & Security**.
