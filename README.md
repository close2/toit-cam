<img src="assets/icon.svg" width="64" height="64" alt="">

# toit-cam (`esp32-cam`)

Idiomatic, pure-Toit parallel DVP camera driver for ESP32 and ESP32-S3 built on
Toit's stdlib `esp32.dvp`, `gpio.pwm`, `i2c`, and `serial.Registers`.

## Architecture

- **Data plane (`esp32.dvp` in Toit VM):** Handles `I2S0` (classic ESP32) or
  `LCD_CAM` + GDMA (ESP32-S3), `VSYNC` framing, optional byte swap / byte stride,
  JPEG `SOI`/`EOI` validation, and zero-copy external `ByteArray` leasing.
- **Control & clock plane (`esp32-cam`, pure Toit):**
  - `src/pins.toit` — `PinConfig` validation + board presets (`AI-THINKER`,
    `WROVER-KIT`, `ESP-EYE`, `M5STACK-PSRAM`, `M5STACK-WIDE`, `XIAO-ESP32S3`,
    `ESP32S3-EYE`, `FREENOVE-ESP32S3`).
  - `src/sccb.toit` — `SccbRegisters` (`serial.Registers` subclass issuing
    full `STOP`-separated I2C read transactions and bank register caching, with
    16-bit register address support).
  - `src/sensor.toit` — `FrameSize`, `PIXEL-FORMAT-*`, and `Sensor` interface.
  - `src/ov2640.toit` & `src/ov2640_regs.toit` — OV2640 driver using
    flash-resident `#[...]` register tables.
  - `src/camera.toit` — `Camera` & `Frame` managing `pwdn`/`reset`, 20 MHz
    `pwm.Pwm` XCLK, `i2c.Bus` ownership, warm-up discard, zero-copy `capture`,
    and dual-mode `take-picture`.

## Quickstart

### Single-Shot Snapshot

```toit
import esp32-cam show *

main:
  camera := Camera
      --pins=PinConfig.AI-THINKER
      --frame-size=FRAMESIZE-VGA
      --format=PIXEL-FORMAT-JPEG
      --jpeg-quality=12
      --fb-count=1
  try:
    jpeg := camera.take-picture
    print "Captured $jpeg.size bytes"
  finally:
    camera.close
```

`take-picture` transiently starts DVP, discards sensor warm-up frames, copies
the frame, and stops DVP again when idle (freeing classic ESP32 internal DMA
bounce memory between captures). When already started via `camera.start`, it
grabs and copies the next frame from the live stream.

### Zero-Copy Streaming

```toit
import esp32-cam show *

main:
  camera := Camera
      --pins=PinConfig.XIAO-ESP32S3
      --frame-size=FRAMESIZE-SVGA
      --format=PIXEL-FORMAT-JPEG
      --fb-count=2
      --grab-latest=true
  camera.start
  try:
    while true:
      camera.capture: | frame/Frame |
        // `frame.bytes` is leased directly from the DMA slot and neutered
        // to length 0 when this block returns. Copy if retaining beyond the block.
        stream.write frame.bytes
  finally:
    camera.close
```

## Board Presets

- `PinConfig.AI-THINKER`
- `PinConfig.WROVER-KIT`
- `PinConfig.ESP-EYE`
- `PinConfig.M5STACK-PSRAM`
- `PinConfig.M5STACK-WIDE`
- `PinConfig.XIAO-ESP32S3`
- `PinConfig.ESP32S3-EYE`
- `PinConfig.FREENOVE-ESP32S3`

## Tests & Examples

Run the host unit tests against the Toit SDK:

```bash
toit run --project-root . tests/sccb_test.toit
toit run --project-root . tests/ov2640_test.toit
toit run --project-root . tests/pins_test.toit
```

Compile the hardware examples:

```bash
toit compile --snapshot -O2 --project-root . -o /tmp/colorbar.snapshot examples/colorbar_self_test.toit
toit compile --snapshot -O2 --project-root . -o /tmp/snapshot.snapshot examples/snapshot.toit
toit compile --snapshot -O2 --project-root . -o /tmp/mjpeg.snapshot examples/mjpeg_server.toit
```
