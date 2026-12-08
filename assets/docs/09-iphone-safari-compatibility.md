# iPhone Safari Compatibility

FujiConnect is designed first for Safari on iPhone (tested at the iPhone 14 Pro Max size, 430 × 932).

## What works

- The full interface, light and dark themes, safe areas around the Dynamic Island and home indicator.
- Local photo import, HEIC previews, the offline library (IndexedDB), the share sheet ("Save Image").
- Installing to the Home Screen as a standalone app that works offline.

## Install to the Home Screen

1. Open FujiConnect in Safari.
2. Tap **Share** (the square with an arrow).
3. Tap **Add to Home Screen**, then **Add**.

## Known limitations

> [!WARNING]
> No browser on iPhone or iPad supports Web Bluetooth: Apple requires every iOS browser to use WebKit. Installing FujiConnect to the Home Screen does not change this.

- Safari may clear website data for sites you have not used for several weeks. Request **persistent storage** in Settings, and keep originals elsewhere.
- Downloading several files at once may prompt you for each file; the share sheet is usually faster.
