# Frequently Asked Questions

### Is FujiConnect an official Fujifilm app?

No. It is an independent project, not affiliated with FUJIFILM Corporation.

### Can it replace the official app?

For browsing and organising photos on your phone, partly. For camera control and direct transfer, not yet: those need a native bridge (see [Technical Architecture](/docs/technical-architecture)).

### Why not just use Bluetooth?

Safari and all iPhone browsers have no Web Bluetooth. In Chrome or Edge on a computer or Android, FujiConnect offers an experimental Bluetooth shutter remote. Bluetooth cannot carry live view or photos; those need Wi-Fi.

### Are my photos uploaded anywhere?

No. They are stored in your browser's IndexedDB on this device and never leave it unless you download or share them.

### Which cameras are supported?

The library works with photos from any camera. Camera integration does not exist for any model yet.

### Does Simulation Mode create fake photos?

No. Simulated captures only play an animation and write a log entry.
