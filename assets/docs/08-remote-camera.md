# Remote Camera

The Remote page is laid out like a professional camera remote: live view, shutter, exposure readout, ISO, shutter speed, aperture, exposure compensation, focus mode and capture mode.

## Availability

| Mode            | Status                      |
| --------------- | --------------------------- |
| Real camera     | Requires Camera Integration |
| Simulation Mode | Available, clearly labeled  |

## Simulation Mode

- The live view is a generated scene, watermarked **SIMULATION**. Its brightness follows exposure compensation so the controls visibly respond.
- Tap the live view to move the focus point (AF-S and AF-C). Manual focus disables it.
- The shutter button plays a capture animation and logs the event. **No photo file is created.**

> [!NOTE]
> Battery level is never simulated. It will only be shown when a real camera reports it.
