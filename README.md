# MacMirror

**Mirror and touch-control your Mac from any Android tablet (or browser) over local Wi-Fi — like iPhone Mirroring in reverse.**

![MacMirror Hero Banner](docs/hero-banner.jpg)

MacMirror pairs a lightweight native **macOS Swift app** (`ScreenCaptureKit` + `CGEvent` + `Network.framework`) with both a **native Android Kotlin app** (with Bonjour auto-discovery and S Pen / stylus hover support) and a **zero-install Tablet Web App (PWA)** served directly from your Mac.

---

## Features

- **Low-Latency Local Wi-Fi Streaming** — Hardware-accelerated macOS screen capture (`ScreenCaptureKit`) with adaptive frame dropping so latency never queues up.
- **Direct Touch & Trackpad Modes** — Touch directly on Mac windows, buttons, and sliders, or switch to Trackpad Mode anytime from the floating pill.
- **Two Ways to Connect on Your Tablet**:
  1. **Native Android App (`MacMirror.apk`)** — Auto-discovers Macs on Wi-Fi via Bonjour/mDNS (`_macmirror._tcp`), hardware-accelerated `SurfaceView` rendering, `WifiLock`, and **Stylus / S Pen hover & side-button** support.
  2. **Zero-Install Tablet Web App (PWA)** — Scan the QR code on your Mac screen to open full-screen in Chrome/Safari on any tablet.
- **Mac Keyboard & Shortcut Dock** — Use your tablet's soft keyboard (or attached hardware keyboard) plus one-tap **⌘ Cmd / ⌥ Opt / ⌃ Ctrl / ⇧ Shift**, Spotlight, Mission Control, `⌘⇥` App Switcher, `⌘C`/`⌘V`/`⌘Z`, Arrow keys, and Volume controls.
- **PIN Pairing & Local-Only Traffic** — 4-digit pairing PIN (toggleable) and 100% local LAN communication with zero cloud servers or third-party relays.

---

## Screenshots

### 1. Mac App (`MacMirror.app`)
Start mirroring, scan the QR code (or connect automatically from the Android app), choose display & quality, and monitor connected tablets.

![MacMirror macOS App](docs/mac-app.png)

### 2. Android Tablet App — Auto-Discovery & Pairing
Automatically detects Macs running MacMirror on the same Wi-Fi network, or connect manually by IP and PIN.

| Native Android App (`NsdManager`) | Web App / PWA Pairing |
| :---: | :---: |
| ![Android Auto-Discovery](docs/android-discovery.png) | ![Tablet Web Pairing](docs/tablet-pairing.png) |

### 3. Live Touch Control, Floating Pill & Mac Shortcut Dock
Tap the floating status pill (`Mirroring · 6ms ▾`) to toggle **Direct Touch / Trackpad**, **Keyboard**, **Mac Keys**, or **Zoom (`1.0×` / `1.65×` / `2.2×`)**.

![Tablet Touch Controls & Shortcut Dock](docs/tablet-controls.png)

---

## How It Works

```mermaid
flowchart LR
    Mac["MacMirror.app (macOS)\nScreenCaptureKit · NWListener :8420"]
    Tab["Android Tablet App / PWA\nSurfaceView · Canvas Touch Engine"]

    Mac -- "Bonjour _macmirror._tcp + JPEG Video Frames (WS Binary)" --> Tab
    Tab -- "PIN Auth + Touch / Drag / Scroll / Keyboard (WS JSON)" --> Mac
    Mac -- "CGEvent Mouse, Scroll & Key Injection" --> macOS["macOS Desktop & Apps"]
```

---

## Quick Start (Download & Use)

Download the pre-built **`MacMirror.app.zip`** and **`MacMirror.apk`** from the [Releases](../../releases) page:

### 1. Mac Setup
1. Unzip `MacMirror.app.zip` and move **`MacMirror.app`** into **`/Applications`**.
2. Open **`MacMirror.app`** (if macOS warns about an unsigned/unidentified developer, right-click `MacMirror.app` → **Open**, or allow it in **System Settings → Privacy & Security**).
3. Grant the two required macOS permissions:
   - **System Settings → Privacy & Security → Screen & System Audio Recording** → enable **MacMirror** (use **`+`** and pick from **Applications** if not listed).
   - **System Settings → Privacy & Security → Accessibility** → enable **MacMirror** so tablet touches can click, drag, scroll, and type.
4. Quit and reopen **MacMirror**, then click **Start Mirroring**.

### 2. Tablet Setup (Pick Either Option)
- **Option A — Native Android App (Recommended for Android Tablets):**
  1. Install **`MacMirror.apk`** on your Android tablet.
  2. Ensure your Mac and tablet are on the **same Wi-Fi network**.
  3. Open **MacMirror** on your tablet, tap your Mac under **Nearby Macs on Wi-Fi**, and enter the 4-digit PIN shown on your Mac.
- **Option B — Zero-Install Browser / PWA:**
  1. Point your tablet camera at the **QR code** in MacMirror on your Mac (or open `http://<mac-ip>:8420` in Chrome).
  2. Enter the 4-digit PIN and optionally tap **⋮ → Install app / Add to Home screen** for borderless full-screen mode.

---

## Touch & Stylus Gesture Guide

| Gesture | Direct Touch Mode | Trackpad Mode |
| :--- | :--- | :--- |
| **Tap** | Left-click at exact spot | Left-click at cursor |
| **Double-Tap** | Double-click at exact spot | Double-click at cursor |
| **Touch & Drag** | Click-and-drag (move windows, select text) | Move cursor (`Double-tap & hold` to drag) |
| **Long-Press (0.5s)** | Right-click (amber ripple) | Right-click |
| **Two-Finger Tap** | Right-click | Right-click |
| **Two-Finger Drag** | Smooth scroll *(or pan when zoomed)* | Smooth scroll |
| **Stylus / S Pen Hover** | Live Mac cursor tracking | Live Mac cursor tracking |
| **Stylus Side Button** | Right-click | Right-click |

---

## Build from Source

### Requirements
- **macOS App:** macOS 14+, Swift 6 / Xcode Command Line Tools (`swift`)
- **Android App:** JDK 17+, Android SDK (`compileSdk 35`, `minSdk 26`)

### Build the Mac App
```bash
./build_app.sh
cp -R MacMirror.app /Applications/MacMirror.app
open /Applications/MacMirror.app
```

### Build the Android APK
```bash
cd android
# Ensure sdk.dir is set in android/local.properties or ANDROID_HOME is exported
./gradlew assembleDebug   # or: gradle assembleDebug
```
The compiled APK will be at `android/app/build/outputs/apk/debug/app-debug.apk`.

---

## Troubleshooting

- **"The user declined TCCs" / Permission shows orange even after toggling ON:**
  Because local builds use an ad-hoc signature, rebuilding changes the binary hash. Quit **MacMirror**, remove the old entry in **System Settings → Privacy & Security → Screen & System Audio Recording** and **Accessibility** using **`-`**, re-add `/Applications/MacMirror.app` with **`+`**, then reopen **MacMirror**.
- **Tablet doesn't see the Mac automatically:**
  Make sure both devices are on the same Wi-Fi subnet (not Guest/AP-isolated Wi-Fi) and no macOS firewall is blocking incoming connections on port `8420`, or enter the Mac IP shown in the MacMirror window manually.

---

## License

Released under the [MIT License](LICENSE).
