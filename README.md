# LiteDisplay

A tiny, native macOS menu-bar app for MacBook Pro XDR displays. One file of Swift, no dependencies, no Xcode project.

- **Brightness slider, even in nits**: 0 → 500 nits normal range, then XDR boost up to your chosen maximum (≈1000 nits).
- **Extra dim**: a black click-through overlay (like Dimify) for going far below the panel's minimum.
- **Warmth**: blue-light shift.
- **Brightness keys** drive the whole range with an on-screen nits bar (needs Accessibility permission). Shift+Option = fine steps.
- Menu follows changes live. Quitting restores your display.

## Requirements
Apple Silicon MacBook Pro 14"/16" (XDR display), macOS 14+, Swift toolchain (Xcode Command Line Tools).
Built-in display only for now.

## Download
Grab **LiteDisplay-0.3-arm64.zip** from the [latest release](../../releases/latest), unzip, and move LiteDisplay.app to Applications.
It is not notarized (no paid Apple developer account), so macOS blocks the first launch. On macOS 15 (Sequoia) and later, right-click → Open no longer works for this.
Instead: try to open the app once, then go to **System Settings → Privacy & Security**, scroll to **Security**, click **Open Anyway** (it appears for about an hour after the blocked launch) and authenticate.
Or run `xattr -cr /Applications/LiteDisplay.app` once before opening it. Then allow Accessibility (menu → "Enable brightness keys…") for the brightness keys.

## Build from source
```sh
./build.sh install     # builds .build/LiteDisplay.app and copies it to ~/Applications
```
The app is ad-hoc signed by default, so macOS asks for Accessibility permission again after every rebuild.
To keep the permission, sign with a stable identity: `SIGN_ID="My Certificate" ./build.sh install`.

## How it works
Gamma table (`CGSetDisplayTransferByTable`, which accepts values above 1.0 on XDR panels) scales brightness; a 2×2 px
EDR-white window makes macOS open XDR headroom; hardware brightness uses the private `DisplayServices` framework;
brightness keys are intercepted with a `CGEventTap`.

## Caveats
- Uses a **private macOS API** (`DisplayServicesSetBrightness`); a macOS update can break it. Not for the App Store.
- Nit values are estimates (500-nit SDR peak assumed), not measurements.
- Don't run it alongside other apps that change gamma (other display tools such as BetterDisplay or Lunar, Vorssaint's extra brightness, …).
- Provided as-is, no warranty. Use at your own risk.

## License
MIT
