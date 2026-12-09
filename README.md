# FujiConnect

**A companion app for Fujifilm X cameras: Bluetooth remote, Wi-Fi photo transfer, live view, and an
on-device photo editor with film-style filters and an AI object eraser.**

FujiConnect talks to the camera directly, with no computer or cloud service in between. Photos stay
on your phone.

| Platform | Status |
| --- | --- |
| iOS | Available: `.ipa` on the [Releases page](https://github.com/YusufFauziyan/fujiconnect-mobile/releases) |
| Android | In progress |

> FujiConnect is an independent project. It is not affiliated with, endorsed by or sponsored by
> FUJIFILM Corporation. Camera features are experimental (see [Known issues](docs/KNOWN_ISSUES.md)).

## Screenshots

| Connect (light) | Connect (dark) | Photos | Remote | More |
| :---: | :---: | :---: | :---: | :---: |
| <img src="assets/ss/home-light.PNG" width="180" alt="Connect tab, light mode"> | <img src="assets/ss/home-dark.PNG" width="180" alt="Connect tab, dark mode"> | <img src="assets/ss/photos.PNG" width="180" alt="Photos tab with the phone library grouped by day"> | <img src="assets/ss/remote.PNG" width="180" alt="Remote tab before a camera is connected"> | <img src="assets/ss/more.PNG" width="180" alt="More sheet: appearance, settings, documentation, diagnostics"> |

## Features

- **Bluetooth:** pairs with the camera, releases the shutter, and asks the camera to turn on its
  Wi-Fi.
- **Wi-Fi photo transfer:** browse the camera's card (upright thumbnails, fast camera-resized
  previews) and save originals or compressed copies to Photos.
- **Photo viewer** (camera, phone library and Google Drive alike): swipe between photos, a
  thumbnail strip along the bottom, photo details (camera, lens, exposure, size), share and save.
  Swipe up to open the editor, swipe down to close.
- **Google Drive preview:** paste the link of a public Google Drive folder to browse its photos and
  subfolders, with the same sorting, day groups and multi-select as the phone library. Photos are
  saved to the phone only; nothing is ever written to Drive. No Google sign-in needed.
- **Downloaded:** camera and Drive thumbnails show **Downloaded** when the photo is already on
  the phone (saved by FujiConnect, or found in the library with the same capture time and file
  name). **Select all** skips them, so nothing downloads twice.
- **People:** tap the face button in the phone library or a Drive folder to find the faces on the
  phone and group the photos by person. If the scan splits someone into two people (blurred, dark or
  side-on shots), long-press one of them and tap the other to merge them; **Undo merges** splits
  them again. Merges are kept on the phone.
- **Remote shooting:** live view, shutter, shutter speed, aperture, exposure compensation and ISO.
- **Photo editor (iOS):**
  - **Filters:** Ricoh, Aceng Flash, Dreamy, Film Flash, G7x, Flash Glow, Vivid, Portrait, Warm
    Film, Cool Crisp and Noir, with a strength slider. The portrait filters find the person and
    their skin on the device and edit each region on its own (for example, Aceng Flash lights the
    subject like an on-camera flash, darkens the background a little and softens the skin). Dreamy
    gives a soft pastel look: milky fade, peach-pink light, lavender skies and a gentle glow.
  - **Adjust:** light, contrast, colour, highlights, shadows, curve and more. Each slider stops at 0
    with a light tap, and changes stay on top of the chosen filter. The photo shows the real result
    while you drag.
  - **Crop:** free or fixed ratios. Drag a corner or the frame with one finger, or pinch with two
    fingers to resize and move it.
  - **Erase:** brush over an object and the on-device MI-GAN model fills the area in. Pinch with
    two fingers to zoom in on small objects. Works on the cropped view.
  - Undo and redo. **Save** offers share, save as a copy, save as a compressed copy, or replace the
    original.
- **Light and dark mode**, built-in documentation, diagnostic logs, and a link to this repository
  (the GitHub logo in **More**).

## Install

### iOS

The `.ipa` is not on the App Store, so it is installed by sideloading.

1. Download the latest `FujiConnect-<version>.ipa` from the
   [Releases page](https://github.com/YusufFauziyan/fujiconnect-mobile/releases).
2. Install it with a sideloading tool such as [Sideloadly](https://sideloadly.io) or
   [AltStore](https://altstore.io):
   1. Connect the iPhone to your computer with a cable.
   2. Open the tool, choose the `.ipa`, and sign in with your Apple ID.
   3. Start the install.
3. On the iPhone, open **Settings → General → VPN & Device Management** and trust your Apple ID.
4. On iOS 16 and later, turn on **Settings → Privacy & Security → Developer Mode** and restart the
   phone when asked.

Requirements and limits:

- iOS 13 or later. The filters and the object eraser need iOS 15 or later.
- An app signed with a free Apple ID stops opening after 7 days. Reinstall it, or sign it with a
  paid Apple Developer account.
- A free Apple ID cannot sign the Hotspot Configuration entitlement. The app then cannot join the
  camera's Wi-Fi by itself, so join it in Settings → Wi-Fi (see [Usage](#usage)).

You can also build and install the app yourself; see [Build](#build).

### Android

In progress. An APK will be published on the Releases page when it is ready.

## Usage

### 1. Pair over Bluetooth

1. On the camera, turn on Bluetooth and start pairing (the menu name differs by model).
2. In FujiConnect, open **Connect** and tap **Find camera**.
3. Choose the camera and confirm the pairing on the camera.

The phone appears on the camera under the name shown on the Connect tab (`fujicn-xxxxx`).

### 2. Connect to the camera's Wi-Fi

1. Tap **Turn on camera Wi-Fi**. The camera starts its own network, and the app shows the network
   name and password.
2. The app tries to join the network. If it can't, open **Settings → Wi-Fi** on the phone and join
   the network yourself. The app keeps retrying for up to 3 minutes and connects as soon as the phone
   is on the camera's network.
3. Press **OK** on the camera if it asks.

While the phone is on the camera's network, it has no internet. Disconnect in the app to return to
your usual Wi-Fi.

### 3. Browse and save photos

1. Open **Photos**. It shows the camera's card while the camera is connected; the **Phone** chip
   shows the phone's own library instead.
2. Tap a photo to view it. Swipe left and right, or tap a thumbnail in the strip at the bottom.
   Tap **ⓘ** for the photo's details. Swipe up to edit it, swipe down to close.
3. Tap **Select** to pick several, then save or share them.
4. Save originals or compressed copies to Photos. Set the default compression in **More →
   Settings**.

### 4. Preview a Google Drive folder

1. In Google Drive, share the folder as **Anyone with the link** and copy the link.
2. In **Photos**, tap **Preview Google Drive**, paste the link and tap the go button.
3. Open subfolders from the chips under the address bar; the breadcrumb leads back up.
4. Sort, select and view photos as in the phone library. Save, share or edit them; saving always
   goes to the phone. The app remembers the last link. Tap **×** on the folder chip to close Drive.

Only public folders work. Private folders need Google sign-in, which the app does not have yet.

### 5. Find people

1. In the phone library or a Drive folder, tap the round face button next to the sort button.
2. The first time, the app scans the photos for faces; a bar shows the progress. People appear in
   a row of round photos as they are found (swipe it sideways when there are many).
3. Tap a person to show only their photos, or **All** for every photo with a face.
4. One person shown twice? Long-press one, then tap the other to merge them. **Undo merges** in
   the same menu splits them again.

Everything runs on the phone: Apple's Vision finds the faces and the bundled SFace model (8-bit,
iOS 16 or later) tells them apart. Results are remembered, so later visits only scan new photos. Side-on, covered or very blurry
faces count under **All** but can't be matched to a person, someone seen in only one photo is
not listed as a person (the photo stays under **All**), and people who look very alike may
share a group.

### 6. Edit a photo

1. Open a photo and tap the edit button (the sliders icon), or swipe up on the photo.
2. Use the four tabs:
   - **Filters:** pick a look and set its strength.
   - **Adjust:** fine-tune the tones, also on top of a filter. Sliders stop at 0.
   - **Crop:** set the frame. Pinch with two fingers to resize it.
   - **Erase:** paint over an object to remove it. Pinch with two fingers to zoom in, and tap **1×**
     to zoom back out. Paint over the object's shadow too.
3. Long-press the photo to compare it with the original.
4. Tap **Save** to share the edited photo, save it as a copy or a compressed copy, or replace the
   original.

### 7. Shoot remotely

1. With the Wi-Fi session open, go to **Remote**.
2. Use live view to frame the shot, then set shutter speed, aperture, exposure compensation or ISO,
   and press the shutter. Values that are set by a dial on the camera can't be changed from the app.

### More

The **⋯** button opens appearance (light or dark), settings, the built-in documentation, and
diagnostic logs. Attach the logs when you report a camera problem. The GitHub logo in its corner
opens this repository.

## Development

### Build

```bash
flutter pub get
flutter run                      # on a connected phone
flutter build apk --release      # Android
flutter build ios --release      # iOS (needs signing, see below)
flutter build ipa --release --export-method development   # iOS .ipa for the Releases page
```

Before you build, check these:

- **Google Drive API key:** the key is not in the repository. Put it in
  `assets/secrets/drive_api_key.txt` (one line, git-ignored). Create it in Google Cloud: enable the
  Google Drive API, create an API key, and restrict it to the Drive API and the iOS bundle
  `dev.fujiconnect.fujiconnect`. Without the file, the app builds but the Google Drive screen says
  the key is missing.

- **Android:** builds need JDK 17 or 21. Gradle 8.14 does not run on newer JDKs. On this Mac the
  JDK is set with `flutter config --jdk-dir=/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home`.
- **iOS:** the iOS platform must be installed in Xcode (Settings → Components).
- **iOS entitlement:** joining the camera's Wi-Fi uses `NEHotspotConfiguration`, which needs the
  Hotspot Configuration entitlement (`ios/Runner/Runner.entitlements`). A free Apple ID may not be
  able to sign it, and its apps expire after 7 days. The Apple Developer Program removes both
  limits.

Before you hand in a change, these must pass:

```bash
dart format -l 110 lib test && flutter analyze && flutter test && flutter build apk --debug
```

### Layout

```
lib/protocol/ptpip.dart         Wi-Fi client (PTP/IP with USB-style framing), port of web/bridge/fuji-ptpip.ts
lib/protocol/ble_fuji.dart      Bluetooth pairing, shutter and Wi-Fi start, port of web/.../fujifilm-ble.ts
lib/protocol/gdrive.dart        public Google Drive folders (API key), photo EXIF from Drive
lib/protocol/photo_editor.dart  adjustments, filter presets and their native render arguments
lib/app_state.dart              shared state: Bluetooth link, Wi-Fi session, thumbnails, log
lib/screens/photos_screen.dart  Photos: camera / phone / Drive grids, viewers, People, selection
lib/screens/edit_photo_screen.dart  editor (Filters, Adjust, Crop, Erase), live native preview
lib/screens/crop_editor.dart, erase_editor.dart, drive_screen.dart  editor tools, Drive address bar
lib/theme.dart                  colour tokens from web/src/routes/layout.css
ios/Runner/AppDelegate.swift    native side: photo library, filter pipeline, MI-GAN eraser, People
test/                           packets and a mock-camera session, editor presets, Drive parsing
tool/                           Mac checks of the native pipeline (ricoh_check.sh, faces_check.sh)
                                and the model conversions (migan_convert.py, sface_convert.py)
```

The filters can be checked on a Mac without a phone: `tool/ricoh_check.sh <photo> <out.jpg>` renders
a photo through the same Swift pipeline (`ARGS_JSON=<file>` picks another look), and
`tool/faces_check.sh <folder> <sheet.png>` draws the People grouping of a folder of JPEGs.

### Protocol sources

These ports must stay traceable to their sources. Do not invent commands.

- **libfuji and libpict** by Daniel C, MIT. Handshake, framing, XApp gallery, download and live view.
- **furble** by Guo-Rong Koh, MIT. Bluetooth UUIDs, pairing and shutter.
- **Fuji Bridge** by Thomas Marchand, MIT. Init retry, Bluetooth function code 3, camera-resized
  previews.
- **fuji-cam-wifi-tool** by hkr, public domain. Exposure property codes and encodings.
- fudge is GPL, so do not copy code from it.

### Camera notes from the X-T30 III

The full issue log with device evidence is in [docs/KNOWN_ISSUES.md](docs/KNOWN_ISSUES.md). Agents
start at [AGENTS.md](AGENTS.md).

- **Matching names:** the Wi-Fi client name must equal the Bluetooth identity (`fujicn-xxxxx`), or
  the camera keeps waiting.
- **First init:** the camera often drops the first init, so the client retries on a new socket.
- **Thumbnails:** GetThumb hangs unless a fresh GetObjectInfo comes first.
- **Orientation:** thumbnails and resized copies are never rotated. The app reads the original's
  first 4 KB for its EXIF orientation.

### Privacy and licences

- **Privacy:** the camera's Wi-Fi password is used only for the join call and is never stored or
  logged. Photos stay on the phone, and are saved to Photos only when you tap save.
- **Fonts:** Geist and Playfair Display are under the SIL Open Font License 1.1.
- **MI-GAN** (object eraser) by Picsart AI Research, MIT. Model in `assets/models/`, conversion in
  `tool/migan_convert.py`.
- **SFace** (People: telling faces apart) from the OpenCV Model Zoo, Apache 2.0. Model in
  `assets/models/`, conversion in `tool/sface_convert.py`, grouping check in `tool/faces_check.sh`.
  Faces are found and compared on the phone; the face data is kept out of backups.
- **flutter_blue_plus:** its licence is free for personal and non-profit use only. Commercial use
  needs a paid licence.
