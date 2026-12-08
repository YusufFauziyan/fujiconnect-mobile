# AGENTS.md: FujiConnect mobile

Instructions for AI coding agents (and humans) working on the Flutter app in `mobile/`. The web app
and its bridge live in `../web` (see `../web/AGENTS.md`); they are the reference implementation for
every camera protocol detail here.

**Read [docs/KNOWN_ISSUES.md](docs/KNOWN_ISSUES.md) before touching `lib/protocol/` or the
Wi-Fi/remote code in `lib/app_state.dart`.** It records what the X-T30 III actually does on the wire,
which fixes are verified on hardware, and which are still open.

## Commands

Run from `mobile/`.

| Task | Command |
| --- | --- |
| Dependencies | `flutter pub get` |
| Format (110 columns) | `dart format -l 110 lib test` |
| Lint | `flutter analyze` |
| Unit tests | `flutter test` |
| Run on an iPhone over USB | `flutter run --profile -d <device id>` (ids: `flutter devices`) |
| Android debug build | `flutter build apk --debug` |

**Definition of done**, in this order:

```bash
dart format -l 110 lib test && flutter analyze && flutter test && flutter build apk --debug
```

`dart format` without `-l 110` reflows whole files to 80 columns; always pass `-l 110`.

On iOS use `--profile`, not debug: debug builds crash at launch (EXC_BAD_ACCESS) on the current
iOS beta. Profile mode has no hot reload, so every change needs a rebuild (about a minute).

## Non-negotiable rules

1. **English only** in code, comments, UI text, logs and docs.
2. **No invented protocol details.** Every PTP/IP operation, property code, Bluetooth UUID and byte
   must trace to a source listed in [README.md](README.md#protocol-sources) or to a captured trace
   from a real camera. Say which in a comment. Mark guesses as guesses (`ponytail:` comments name
   the known ceiling of a simplification).
3. **Verified vs not.** A fix is "verified" only when a device trace shows it working. Unit tests
   against the mock camera in `test/ptpip_test.dart` do not count as camera verification. Keep the
   status column in `docs/KNOWN_ISSUES.md` honest.
4. **Privacy.** Never log, store or print the camera Wi-Fi password, the user's identity or contact
   details. Photos stay on the phone unless the user saves or shares them.
5. **No Fujifilm branding**, and keep the "not affiliated with FUJIFILM" notice.
6. **One camera session at a time.** The camera is single-client and fragile: never run two
   connects, never send on a socket while another request awaits its answer. See the invariants
   below.

## Project map

```
lib/protocol/ptpip.dart     Wi-Fi client: PTP/IP with USB-style containers, XApp gallery flow,
                            downloads, remote mode (live view, capture, exposure). Port of
                            ../web/bridge/fuji-ptpip.ts.
lib/protocol/ble_fuji.dart  Bluetooth: pairing, shutter, camera Wi-Fi start (IND1 handling).
                            Port of ../web/src/lib/services/camera/fujifilm-ble.ts.
lib/protocol/exif.dart      JPEG EXIF parsing (orientation, exposure metadata).
lib/protocol/gdrive.dart    Public Google Drive folders via an API key (never log URLs: they
                            carry the key). Read-only: nothing is written to Drive.
lib/protocol/photo_editor.dart  Adjustments, filter presets, native render arguments.
lib/app_state.dart          Shared state: Bluetooth link, Wi-Fi session lifecycle, background
                            reconnect, photo/thumbnail/orientation caches, the log.
lib/screens/connect_screen.dart  Bluetooth + "Turn on camera Wi-Fi" flow, log view.
lib/screens/photos_screen.dart   Camera / phone / Drive grids, viewers (filmstrip, EXIF, swipe up
                                 to edit), People filter, downloads, compression.
lib/screens/edit_photo_screen.dart  Editor: Filters, Adjust, Crop, Erase. The preview is the
                                 native render (a smaller one while a slider is held).
lib/screens/crop_editor.dart, erase_editor.dart, drive_screen.dart  Editor tools, Drive bar.
lib/screens/remote_screen.dart   Remote tab launch pad + full-screen LiveCameraScreen.
lib/screens/settings_screen.dart Download defaults (compressed/original, size %, quality).
ios/Runner/AppDelegate.swift     Native side: photo library, JPEG compression, the filter
                                 pipeline (PIPELINE block, checked on a Mac with
                                 tool/ricoh_check.sh), MI-GAN eraser, People (FACES block, SFace;
                                 tool/faces_check.sh). Face data stays on the phone, out of backups.
test/ptpip_test.dart        Packet framing, decoding, and a full session against a mock camera.
docs/KNOWN_ISSUES.md        Camera behaviour, issue log, debugging workflow.
```

## Wi-Fi session invariants (do not break)

These exist because breaking them killed real sessions. Details and evidence are in
`docs/KNOWN_ISSUES.md`.

- **Single-flight connect.** `FujiPtpIpClient.connect()` returns the in-flight connect if one runs.
  The socket's close handler does nothing while a connect is in progress (connect retries itself).
- **All camera traffic goes through the job queue** (`_enqueue`). Gallery jobs are low priority and
  are paused while remote mode runs (`galleryPaused`).
- **A request the camera does not answer kills the session on purpose.** `_send` aborts the reader
  on timeout, which reports the session closed; `AppState` then retries in the background. Do not
  "fix" this by raising timeouts: the camera never answers late, it stays silent forever.
- **Background retries never hold `wifiBusy`** and are cancelled by any user tap
  (`_cancelBackground`). User actions must never wait behind automatic retries.
- **Device Busy (0x2019) is retried** inside `_check` (20 × 250 ms).
- **Camera Wi-Fi start** re-sends the Bluetooth trigger every 6 s and polls IND1 until its first
  byte is 1. Never show the SSID before that.
- **Remote stop order** follows libfuji: poll events → TerminateOpenCapture → close live-view and
  event sockets → back to gallery.
- **Header reads** (orientation, EXIF) use the same order as downloads: D226 = 2 → uncached
  GetObjectInfo → GetPartialObject. After one stall they are switched off (`_headReadsStall`).
  Orientations are remembered on the phone by name, size and date, so known photos skip them.
- **No gallery setup mid-session.** `_configXAppGallery` runs only at connect and when leaving
  remote mode (right after DF01 is set). Re-running it on an open session stalled the camera, so
  camera photos have no pull to refresh (issue 16).

## Debugging on a device

1. Run with logs captured: `flutter run --profile -d <id> 2>&1 | tee run.log`.
2. Every log line also goes to the console as `[log] LEVEL scope: message`. `DEBUG wifi` lines are
   the full hex trace (`→` sent, `←` received); the in-app log hides debug lines.
3. Find the last command before a stall:
   `grep -n "stopped answering" run.log`, then read the 20–30 lines above it.
4. Decode a command: bytes 6–7 (little-endian) are the operation code, bytes 8–11 the transaction
   id, then u32 parameters. Example: `1800000001001b10…` is GetPartialObject (0x101b).
5. After a stall the camera usually refuses new sessions (`Connection refused` on 55740) until its
   Wi-Fi is restarted from the app or the camera is power-cycled.

## Conventions

- Keep diffs small; reuse helpers in `ptpip.dart` (`_check`, `_setProp16`, `_getObjectInfo`,
  `_enqueue`) instead of new ones.
- Important events go to the log at `info`/`warn` (`_note` in the client, `_add` in `AppState`);
  wire detail goes to `debug` (`_log`). Do not flood `info`.
- Never return a `SynchronousFuture` from code that may end up in `Future.wait` (it crashed the
  viewer with "Null check operator used on a null value"); use `Future.value`.
