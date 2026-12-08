# Wi-Fi Connection

FujiConnect lists two Wi-Fi methods:

- **Wi-Fi Direct** — the camera creates its own network and your phone joins it. Fujifilm cameras in this mode are commonly reachable at `192.168.0.1`.
- **Existing Wi-Fi network** — camera and phone share a router (supported by some models).

## Why the connection cannot complete in a browser

Fujifilm's wireless protocol is a variant of PTP/IP that runs over **raw TCP** (command port `55740`, with `55741` for events and `55742` for live view in community implementations). Web pages can only use HTTP(S), WebSocket and WebRTC; they cannot open raw TCP sockets in any browser.

> [!WARNING]
> Joining the camera's Wi-Fi network does not by itself let a web page reach your photos. FujiConnect reports Wi-Fi methods as _Requires Camera Integration_ and explains why when you try.

## Passwords

FujiConnect never asks for or stores Wi-Fi passwords. You join networks in your phone's own Settings app. The only value FujiConnect keeps is the camera IP address you enter, in this browser's local storage.
