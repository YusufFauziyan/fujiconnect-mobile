# Photo Transfer

The Transfer page keeps two sources strictly apart:

1. **From this device** — files you import with the file picker or drag and drop.
2. **From camera** — photos listed by a connected camera adapter.

Photos from a camera are always labeled **Camera** in the library; local imports are labeled **Local**.

## Importing

- Accepted: JPEG, PNG, WebP, HEIC/HEIF, up to 150 MB each.
- Files are checked by extension and type. Anything else is rejected with a reason.
- Duplicates (same name, size and modification time) are skipped.
- A thumbnail and camera metadata (EXIF) are extracted on your device.

## Saving and sharing

Select photos to **download** the originals, or use **Share** to open the system share sheet. On iPhone, choose **Save Image** to put them in the Photos app.

## Direct camera transfer over USB

On a computer, FujiConnect can read the camera's card over a **USB cable**:

1. Install gphoto2 once: `brew install gphoto2` (macOS; Linux: your package manager).
2. Start FujiConnect with `pnpm dev`. It starts a small **USB bridge** on this computer automatically.
3. Connect the camera with a USB data cable, turn it on, and set its USB / PC connection mode to **card reader**.
4. Tap **Connect camera** on Home (one tap). Then open **Camera photos**.

In the camera gallery:

- All photos appear at once, grouped by day. Only the small thumbnails on screen are loaded.
- **Tap a photo** to open it full screen. The viewer shows a compressed preview (2048 px); the full original is copied only when you tap **Download** or **Import**. Swipe or use the arrow keys for the next photo. Below the photo you see its exposure (aperture, shutter speed, ISO, focal length, exposure compensation) and lens. **Pinch, double-tap or scroll to zoom**, and drag to look around; when you zoom in, the full-resolution original loads for sharp detail.
- **Pick a date** to show one day only (days with photos are bold); the × button shows all days again.
- **Tap a day's heading** to collapse or expand it; **Select all** next to it selects that whole day.
- **Original or Compressed:** in Select mode (and the button in the viewer) choose whether Import and Download copy the full original exactly as it is on the card, or a compressed JPEG of about 2–4 MB (full resolution where possible).
- **Resize the grid** with the zoom buttons or by pinching (two fingers, or a trackpad pinch). The size is remembered.
- **Select** lets you mark several photos, then **Import** them into the library or **Download** them.

After a page reload FujiConnect reconnects to a USB camera by itself.

The bridge listens on `127.0.0.1` only and answers only pages on this computer. Photos go camera → this computer → the library in your browser; nothing is uploaded. If the camera stops answering, the bridge resets the USB port and retries.

> [!NOTE]
> Over USB the camera only shares its card: live view, shutter and settings over USB are not supported yet. Phones cannot use the bridge. Over Wi-Fi, transfer works only through the bridge on a computer (experimental; see [Camera Pairing](/docs/camera-pairing)), because browsers cannot open the raw TCP connection Fujifilm cameras use. Over Wi-Fi the viewer shows the camera's own resized copy, turned upright; over USB, thumbnails of portrait photos may appear sideways in the camera list. Imported photos are shown upright.
