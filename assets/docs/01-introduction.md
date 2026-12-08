# Introduction

FujiConnect is a personal companion web app for Fujifilm photographers. It runs in the browser, is built first for Safari on iPhone, and can be installed to the Home Screen.

## What FujiConnect does today

- **Photo Library** — import JPEG, PNG, WebP and HEIC files from your device into a private, searchable library that works offline.
- **Photo Transfer** — local imports with progress, duplicate detection, history, download and the iOS share sheet.
- **Diagnostics** — see exactly what your browser supports, with connection logs and a retry history.
- **Simulation Mode** — explore the connection flow and the full remote camera interface with a simulated camera.

## What it does not do (yet)

> [!WARNING]
> In the browser alone, FujiConnect cannot transfer photos from a camera or show its live view. With the local bridge on a computer, photo transfer (USB or Wi-Fi) and an experimental Wi-Fi remote with live view work. An experimental Bluetooth shutter remote works in Chrome and Edge (not on iPhone); see [Camera Pairing](/docs/camera-pairing). Fujifilm cameras use a proprietary protocol over raw TCP, which no browser can open. See [Technical Architecture](/docs/technical-architecture).

Every screen labels its features as **Available**, **Simulation Only**, **Requires Camera Integration**, **Browser Not Supported** or **Coming Soon**, so you always know what is real.

## Independence

FujiConnect is an independent project. It is not affiliated with, endorsed by or sponsored by FUJIFILM Corporation.
