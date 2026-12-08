# Troubleshooting

## Connection

| Problem                                         | What to do                                                                                                          |
| ----------------------------------------------- | ------------------------------------------------------------------------------------------------------------------- |
| Wi-Fi method says _Requires Camera Integration_ | Expected: browsers cannot open the raw TCP connection Fujifilm uses.                                                |
| Bluetooth says _Browser Not Supported_          | Expected on iPhone, iPad, Safari and Firefox. Use Chrome or Edge on a computer or Android for the Bluetooth remote. |
| Bluetooth needs HTTPS                           | Open FujiConnect over `https://` (or `localhost` during development).                                               |
| Connection times out                            | Increase the timeout in **Settings → Connection**, then retry.                                                      |

## Photos

| Problem                    | What to do                                                                                         |
| -------------------------- | -------------------------------------------------------------------------------------------------- |
| A file is rejected         | Only JPEG, PNG, WebP and HEIC up to 150 MB are accepted.                                           |
| No preview for a HEIC file | Your browser cannot decode HEIC (only Safari can). The file is still stored and can be downloaded. |
| Photos disappeared         | The browser may have cleared site data. Grant persistent storage in **Settings → Storage**.        |
| Storage is full            | Delete photos in **Library**, or clear the library in **Settings**.                                |

## Collecting details

Open **Diagnostics → Run** to re-test your browser, then **Copy report** or **Export** to share it. Nothing is sent automatically.
