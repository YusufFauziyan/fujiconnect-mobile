# Known issues and camera behaviour

What the Fujifilm X-T30 III (firmware with secure Bluetooth pairing, remote version `0x2000b`)
actually does with this app, gathered from device traces. Phone: iPhone on an iOS beta, app run with
`flutter run --profile`. Dates are when the trace was taken.

**Status meanings**

| Status | Meaning |
| --- | --- |
| Verified | A device trace shows the fix working. |
| Unverified | Fix shipped, but no trace yet shows it working on the camera. |
| Open | Not fixed. A workaround may exist. |
| Experiment | A build tests a hypothesis; the result is not in yet. |

Update this file whenever a trace confirms or refutes something. Keep the evidence lines short and
factual.

## Summary

| # | Issue | Status |
| --- | --- | --- |
| 1 | Second photo header read in a session is never answered | Verified |
| 2 | Any unanswered request leaves the session dead | Mitigated (auto reconnect) |
| 3 | Camera refuses new sessions after a stall | Open (workaround) |
| 4 | Camera Wi-Fi start answers "not ready" on the first request | Verified |
| 5 | Concurrent connects tear each other down | Verified |
| 6 | iOS cannot join the camera network by itself | Verified (workaround) |
| 7 | Device Busy right after opening a session | Verified |
| 8 | Leaving remote mode killed the session | Unverified |
| 9 | Remote start right after connect reset the connection | Open |
| 10 | Live view pauses after a shot | Open |
| 11 | Bluetooth unresponsive after the app is killed mid-session | Open (workaround) |
| 12 | Exposure step direction (S/F/EV) unknown | Open |
| 13 | Background retries blocked the user's buttons | Unverified |
| 14 | "Null check operator used on a null value" in the viewer | Verified |
| 15 | Debug builds crash on launch on the iOS beta | Open (use profile) |
| 16 | Pull to refresh on camera photos killed the session | Fixed (feature removed) |
| 17 | Portrait photos landscape in the viewer (double rotation) | Unverified |
| 18 | Portrait tiles turned one by one, again after every reconnect | Unverified |
| 19 | Thumbnails slow to appear | Mitigated (Unverified) |
| 20 | Flash when a photo opens from the grid | Unverified |
| 21 | Camera closed the Bluetooth link after a Wi-Fi stall | Open |

## 1. Second photo header read in a session is never answered

**Symptom.** Thumbnails stop loading partway; then remote start and everything else time out.

**Evidence (2026-12-07).** In each of three sessions exactly two GetPartialObject (`0x101b`) header
reads were sent: the first was answered, the second never was.

- Session A: `DSCF0998.JPG` (0x95a) answered 8192 B; `DSCF0997.JPG` (0x959) no answer.
- Session B: same pair, with D226 = 2 re-sent right before the second read: still no answer.
- Earlier sessions: 0x958 and 0x956 timed out the same way.

So it is not file-specific (both are ordinary JPEGs) and not the missing D226 set.

**Ruled out.** RAW/MOV files (names logged: both JPEG); a cached D226 value.

**Hypothesis under test.** Downloads (`getPhoto`) read many chunks fine and always send an
uncached GetObjectInfo for the handle first; the failing header reads used cached info. The web
bridge's `getThumb` has the same rule ("GetThumb blocks forever unless GetObjectInfo came first",
libfuji). Header reads now use `_readHead`: D226 = 2 → uncached GetObjectInfo → GetPartialObject
of 4096 B (the web bridge's size).

**Containment.** After one unanswered header read, `_headReadsStall` turns orientation and EXIF
reads off for the life of the client. Cost: portrait thumbnails stay sideways and EXIF is empty.

**Result (2026-12-07, later build).** Verified: one session answered 20+ header reads in a row
(DSCF0998 down to DSCF0979, 4096 B each, orientations 1 and 8 read). Not isolated which of the two
changes did it (uncached GetObjectInfo before the read, or 4096 B instead of 8192 B); keep both.
The `_headReadsStall` containment stays as a safety net.

## 2. Any unanswered request leaves the session dead

The camera does not answer late; once it skips an answer it answers nothing more on that socket.
`_send` now aborts the session on a timeout (`Camera stopped answering …; reconnecting.`), and
`AppState` reconnects in the background. Do not raise timeouts as a fix.

## 3. Camera refuses new sessions after a stall

After issue 1, 8 or 9 the camera answers `Connection refused` on port 55740 even though its access
point is up. Sometimes it recovers by itself after a minute; otherwise restart camera Wi-Fi from the
app (Bluetooth still connected), or power-cycle the camera. Possible improvement (not built): when
background reconnects keep getting `Connection refused`, re-trigger camera Wi-Fi over Bluetooth.

## 4. Camera Wi-Fi start answers "not ready" on the first request (Verified)

Writing `03 00` to `600655e6` makes IND1 (`a68e3f66`) report `00 80` (first byte 0: not
triggered). A second write about 6 s later gets `01 80` (access point up). `startWifi` re-sends the
trigger every 6 s and also reads IND1 itself, up to 20 s. The SSID is shown only after `01`. If it
never reaches `01`, the camera is usually not on the shooting screen (menu or playback open).

## 5. Concurrent connects tear each other down (Verified)

The socket close handler used to trigger auto-reconnect during the handshake retries, starting a
second `connect()` that closed the first one's socket, forever. Fixed with a single-flight
`connect()` and by ignoring socket closes while a connect is in progress. The web bridge has the
same rule (`/wifi/connect` is single-flight).

## 6. iOS cannot join the camera network by itself (Verified workaround)

Without the Hotspot Configuration entitlement, `WiFiForIoTPlugin.connect` fails ("Connection
invalid"). The user joins the camera network in Settings → Wi-Fi; the app retries quietly every 2 s
for up to 3 minutes (`_retryInBackground`) and connects as soon as the phone is on the network.
`Connection refused` from 192.168.0.1 during this time is expected.

## 7. Device Busy right after opening a session (Verified)

GetFilterProps (`0x9050`) answered `0x2019` (Device Busy) five times in a row right after
OpenSession, then OK. `_check` retries Device Busy up to 20 × 250 ms.

## 8. Leaving remote mode killed the session (Unverified)

**Evidence (2026-12-07).** The app closed the live-view and event sockets, then sent
TerminateOpenCapture (`0x1018`, parameter = InitiateOpenCapture's transaction id). The camera never
answered and then refused new sessions.

**Fix.** `stopRemote` now follows libfuji `fuji_end_liveview`: poll events → TerminateOpenCapture →
close the sockets → back to gallery. Also, "socket closed by the camera" is logged only when the
camera closed it, not when the app did.

## 9. Remote start right after connect reset the connection (Open)

**Evidence (2026-12-07).** "Go live" pressed about a second after the gallery listed its photos:
the first remote-mode command, SetDevicePropValue DF00 = 6, got a TCP reset. An earlier remote start
made after the gallery had been loading for a while worked. Workaround: let the gallery load for
10–15 s first. Not yet confirmed which state the camera needs.

## 10. Live view pauses after a shot (Open)

After a capture the live-view stream can stop. The full-screen remote shows a "Live view paused by
the camera" overlay after 3 s without frames; its Resume button stops and restarts remote mode (so
it depends on issue 8). The camera's IMAGE DISP setting may play a part (not checked).

## 11. Bluetooth unresponsive after the app is killed mid-session (Open)

After the app was killed while the camera's Wi-Fi session was open (for example by `flutter run`
restarting it), the next Bluetooth connect succeeded but the pre-Wi-Fi shutter-release write timed
out and the camera dropped the link. Connecting again then timed out. Power-cycling the camera fixed
it every time.

## 12. Exposure step direction unknown (Open)

The remote's S/F/EV value strips set a value by sending 0x902c/0x902d/0x902e steps, one per 1/3
stop, assuming `up` moves right along the scale (slower→faster shutter, wider→narrower aperture,
−→+ EV). Not checked on the camera; flip per control in `remote_screen.dart` if wrong. ISO is set
directly (SetDevicePropValue 0xD02A, fuji-cam-wifi-tool) and does not depend on this.

## 13. Background retries blocked the user's buttons (Unverified)

Auto-reconnect used to run about 20 attempts while holding `wifiBusy`, so "Turn on camera Wi-Fi"
did nothing until they finished. Background retries now never hold `wifiBusy`, are quiet in the
log, and any user tap cancels them.

## 14. "Null check operator used on a null value" in the viewer (Verified)

Caused by returning a `SynchronousFuture` into `Future.wait`. Cached values are returned with
`Future.value`. Test: `ptpip_test.dart` "Future.wait survives an already-completed turns future".

## 15. Debug builds crash on launch on the iOS beta (Open)

`flutter run` in debug mode crashes with EXC_BAD_ACCESS on the current iOS beta. Use
`flutter run --profile`. Profile mode has no hot reload.

## 16. Pull to refresh on camera photos killed the session (Fixed: feature removed)

**Evidence (2026-12-07), first version.** While gallery jobs were running, `refreshPhotos` called
`connect()`, which closed the socket with GetObjectInfo still unanswered; the new socket's init read
the old answer (`Camera refused the connection (type 268959746)`) and the camera then refused
sessions. Unhandled `CancelledPtpJob` errors from unawaited thumbnail futures were fixed then too.

**Evidence (2026-12-07), second version.** Refresh then re-ran `_configXAppGallery` on the open
session. The camera answered GetDevicePropValue DF28 (4 B), then never answered
SetDevicePropValue DF28 = 3 (tid 0xd1), so the session aborted.

**Fix.** Pull to refresh is gone from camera photos (the phone library keeps it). New photos show
up after a reconnect or after leaving remote mode, which both re-list the card legitimately.

**Hypothesis (untested).** libfuji and the web bridge run the gallery setup only right after
setting DF01 (client state) to XApp gallery: at connect and when leaving remote mode. A refresh
would probably need the same DF01 set first, or only a re-read of D621 (object handles). Try that
with a device trace before bringing refresh back.

## 17. Portrait photos landscape in the viewer (Unverified)

The original and the camera's resized copy carry an EXIF orientation tag, which the image decoder
applies; the app turned them again by the orientation read from the header, so portraits ended up
landscape. `uprightTurns` now returns 0 for bytes with their own orientation tag (≠ 1). Camera
thumbnails (GetThumb) have no tag and are still turned by the app. Relies on the decoder honouring
EXIF orientation; confirm on device.

## 18. Portrait tiles turned one by one (Unverified)

Tiles showed the sideways thumbnail first and turned when the orientation arrived, and every
reconnect or remote switch cleared the caches so it happened again. Now the orientation read is
queued with the thumbnail, a tile stays empty until its orientation is known (or failed), and
finished thumbnails/orientations survive reconnects and new shots while the card still lists every
handle seen before (a missing handle, such as a deletion or another card, clears them).

## 19. Thumbnails slow to appear (Mitigated, Unverified)

Since issue 18 a tile waits for five round trips: GetObjectInfo, GetThumb, then the header read
(D226 = 2, GetObjectInfo, GetPartialObject 4096 B). GetThumb (160x120) is already the smallest
image the camera offers, so a smaller thumbnail is not an option.

**Mitigation.** Orientations are remembered on the phone (`shared_preferences`, key
`orientations`, up to 5000), keyed by file name, size and capture date. When the thumbnail job has
cached the photo's info, a known photo resolves its orientation with no request, so a card seen
before costs two round trips per tile. The first view of a photo is unchanged. Orientations read
after header reads were switched off (`headReadsOff`) are never stored.

**Not tried (ideas, each needs a device trace):**
- Skip D226 = 2 when this session already set it to 2. That saves one trip per tile. Issue 1 ruled
  out D226 caching as the cause of the stall, but the verified header-read order always re-sends
  it.
- Log the 142 B ObjectInfo of a portrait photo (for example 0x93e, orientation 8) and of a landscape
  photo. If ImagePixWidth and ImagePixHeight (offsets 26 and 30) differ, portrait versus landscape
  comes for free. The direction (6 or 8) would still need the header read.

## 20. Flash when a photo opens from the grid (Unverified)

The user reported a "glitch" when a photo is opened from a thumbnail, without more detail. The
likely cause: the viewer swapped the thumbnail for a new `Image.memory` of the camera-resized copy,
which paints nothing until it has decoded, so one empty frame showed. The viewer now decodes the
copy (`precacheImage`) before the page switches to it. Second possible cause, not addressed: the
160x120 thumbnail and the resized copy may differ in framing, so the photo can jump in size.

## 21. Camera closed the Bluetooth link after a Wi-Fi stall (Open)

**Evidence (2026-12-07).** Shortly after the DF28 stall (issue 16) the app logged "The camera
closed the Bluetooth link." The cause is not known (camera timeout or Wi-Fi teardown). Restarting
camera Wi-Fi then needs a Bluetooth reconnect, and possibly a camera power cycle (issue 3).

## Wire cheat sheet

Containers are little-endian: `u32 length, u16 type, u16 code, u32 transaction, u32 params…`.
Type 1 = command, 2 = data, 3 = response. Response code `0x2001` = OK.

| Code | Meaning |
| --- | --- |
| 0x1008 | GetObjectInfo |
| 0x100a | GetThumb |
| 0x100e | InitiateCapture |
| 0x1015 / 0x1016 | Get / SetDevicePropValue |
| 0x1018 / 0x101c | TerminateOpenCapture / InitiateOpenCapture |
| 0x101b | GetPartialObject (handle, offset, length) |
| 0x902c / 0x902d / 0x902e | Step shutter / aperture / EV |
| 0x9050 | Fuji GetFilterProps |
| 0x2002 | General Error |
| 0x2009 | Invalid Object Handle |
| 0x2019 | Device Busy |

| Property | Meaning |
| --- | --- |
| D212 | Events list (polled for camera state and exposure) |
| D226 | CompressSmall (2 = original bytes, 1 = resized copy) |
| DF28 | Remote photo view ex version (gallery setup reads it, then writes it back) |
| D621 | Filtered object handles (u32 count, then handles) |
| DF00 | Camera state (6 = remote access) |
| DF01 | Client state (20 = XApp gallery, 22 = XApp live view) |
| D02A | ISO (bit 31 = auto) |

Ports: 55740 commands, 55741 events, 55742 live view. Camera address 192.168.0.1.
