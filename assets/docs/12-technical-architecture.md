# Technical Architecture

FujiConnect is a frontend-first SvelteKit application, prerendered to static files and installable as a PWA. There is no server component today.

## Layers

```
routes/            pages (UI only)
lib/components/    reusable UI
lib/stores/        reactive state: connection, photos, settings, logs
lib/services/
  connection/      ConnectionAdapter implementations
  camera/          CameraAdapter implementations (MockCameraAdapter)
  storage/         IndexedDB + import pipeline
  diagnostics/     environment detection
lib/types/         contracts (camera.ts)
```

Pages depend only on the `CameraAdapter` and `ConnectionAdapter` interfaces. The `ConnectionManager` owns the lifecycle: connect, per-attempt timeout, retries with exponential backoff, automatic reconnect after a drop, cancel and disconnect.

## Why there is no real camera adapter

Fujifilm cameras speak a proprietary variant of **PTP/IP over raw TCP** (port `55740`; the camera is commonly `192.168.0.1` in its own network). Browsers cannot open raw TCP sockets. Open-source work exists — for example [libfuji](https://github.com/petabyt/libfuji), [fudge](https://github.com/petabyt/fudge) and [ptp-ip](https://github.com/malc0mn/ptp-ip) — but behaviour differs between models and firmware, and none of it has been verified by this project.

Fujifilm also publishes an official [Camera Control SDK](https://www.fujifilm-x.com/en-us/special/camera-control-sdk/) for computers. Its terms state that using it voids the camera's limited warranty.

> [!WARNING]
> Following the project rules, no `FujifilmCameraAdapter` exists. Undocumented endpoints, packet formats or commands are never invented.

## A future native bridge

A real integration needs a component that can open TCP sockets on the camera's network:

- a **native iOS companion** exposing the camera to the web app, or
- a **local companion service** (for example Rust with Axum and Tokio) running on a computer on the same network.

Either would implement `CameraAdapter`. Note the constraints: a server hosted on the internet cannot reach a camera on your local Wi-Fi; an HTTPS page cannot call a plain `http://` local service (mixed content); and local-network access prompts and CORS must be handled.
