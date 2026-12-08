# Camera Pairing

Fujifilm cameras pair with phones over **Bluetooth Low Energy**, then switch to **Wi-Fi** for transfers and remote control.

## Bluetooth in the browser

- **Safari and every browser on iPhone/iPad:** no Web Bluetooth. FujiConnect shows this method as _Browser Not Supported_.
- **Chrome and Edge on desktop, Chrome on Android:** Web Bluetooth is available over HTTPS (or `localhost`).

## Bluetooth shutter remote (Experimental)

Where Web Bluetooth exists, FujiConnect can pair with a Fujifilm camera and use it as a **shutter remote**: full shutter release and half-press focus. The photo is saved on the camera's card.

1. On the camera, turn Bluetooth on and start **pairing registration** (menu names differ by model).
2. In **Connect → Bluetooth**, tap **Scan for camera** and choose the camera.
3. Tap **Connect**. If a pairing code appears, confirm it on the camera and on your computer or phone.
4. Open **Remote** and press the shutter button.

The protocol is ported from the open-source [furble](https://github.com/gkoh/furble) project (MIT licence). Two variants exist:

- **Secure** (firmware from about mid-2025): the operating system bonds with the camera, then FujiConnect acknowledges the camera's status and identifies itself.
- **Basic** (older firmware): the camera advertises a pairing token. Reading it needs Chrome's advertisement API; if FujiConnect reports that the token is missing, enable _Experimental Web Platform features_ in `chrome://flags`.

> [!WARNING]
> Experimental. furble lists many X and GFX bodies as confirmed, but not every model and firmware has been verified. Bluetooth gives shutter and focus only: live view, exposure settings and photo transfer need Wi-Fi, which only the local bridge on a computer can reach. Connection steps and camera responses are written to **Diagnostics → Logs**.

## Turning on the camera's Wi-Fi (Experimental)

Some cameras have no menu item for Wi-Fi: the official app switches it on over Bluetooth when you open photos. FujiConnect can do the same. With the camera connected over Bluetooth, open **Remote** and tap **Turn on camera Wi-Fi**. The camera starts its own network and FujiConnect shows its name and password, so this computer can join it. The password is shown only on that screen and is never stored.

When the local bridge runs (`pnpm dev` on a Mac), FujiConnect then joins that network by itself and opens a photo session: press **OK** on the camera if it asks. Internet pauses while the computer is on the camera's network; **Disconnect** forgets the camera network and returns to your usual Wi-Fi.

These steps are ported from the open-source [libfuji](https://github.com/petabyt/libfuji) project (MIT licence). Browsing photos over Wi-Fi is experimental and not yet verified on every camera. Once the Wi-Fi session is open, **Start remote shooting** shows live view and lets you release the shutter and change shutter speed, aperture, exposure compensation and ISO (experimental, ported from libfuji and fuji-cam-wifi-tool). Values set by a dial on the camera cannot be changed from the web, and photo browsing pauses while remote mode is on.

Choose **Simulation Mode** in **Connect** to walk through the full lifecycle: connecting, retries, timeouts, a simulated signal loss and automatic reconnection.
