# Privacy and Security

## Your photos

- Stored only in this browser's IndexedDB, on this device.
- Never uploaded. Downloading and sharing are always your explicit action.
- Deleting from FujiConnect does not touch originals in your camera or Photos app.

## What is stored locally

| Data                         | Where        | Purpose            |
| ---------------------------- | ------------ | ------------------ |
| Photos, thumbnails, metadata | IndexedDB    | Your library       |
| Settings, theme              | localStorage | Preferences        |
| Connection logs (optional)   | localStorage | Diagnostics        |
| Last connection, camera IP   | localStorage | Home and reconnect |

## What is never stored or collected

- Wi-Fi passwords or camera credentials — FujiConnect never asks for them.
- Analytics, tracking or third-party requests. The app makes no external network calls.

## Diagnostics

Reports are generated on your device. Copying or exporting them is always your choice.

## Security

- Serve FujiConnect over HTTPS in production (required for the service worker and Web Bluetooth).
- Imported files are validated by type, extension and size before they are stored.
- User input such as the camera address is validated before use.
