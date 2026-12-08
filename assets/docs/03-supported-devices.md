# Supported Devices

## Cameras

FujiConnect is designed for **any Fujifilm X Series or GFX camera**. Features that work with files (library, viewer, metadata) work with photos from any camera.

Wi-Fi control and direct transfer are **not implemented for any model**. A Bluetooth **shutter remote** is available as an experimental feature; see [Camera Pairing](/docs/camera-pairing).

## Phones, tablets and computers

| Device / browser                            | App and library | Web Bluetooth |
| ------------------------------------------- | --------------- | ------------- |
| iPhone / iPad (Safari, Chrome, any browser) | Yes             | No            |
| Mac (Safari)                                | Yes             | No            |
| Mac / Windows / Linux (Chrome, Edge)        | Yes             | Yes (HTTPS)   |
| Android (Chrome)                            | Yes             | Yes (HTTPS)   |
| Firefox (any platform)                      | Yes             | No            |

> [!NOTE]
> Over Web Bluetooth FujiConnect can pair with a Fujifilm camera and release the shutter (experimental, ported from furble). It cannot reach live view, settings or photos.

## File formats

JPEG, PNG and WebP preview everywhere. HEIC/HEIF previews where the browser can decode them (Safari). Fujifilm RAF raw files are not supported.
