# ESP32-CAM Driver Architecture & Implementation Plan for Toit

## Overview & Design Philosophy

This document proposes an idiomatic ("Toity") design for supporting ESP32 camera modules (starting with OV2640 boards such as AI-Thinker ESP32-CAM and ESP32-S3 camera boards) in Toit.

Rather than wrapping Espressif's monolithic `espressif/esp32-camera` C component directly, the recommended design splits responsibilities cleanly along Toit's standard hardware/software boundary — following the same pattern as `spi`, `i2c`, `i2s`, and `rmt`:

- **Keep only the timing-critical DMA data plane in the Toit VM** as a small, sensor-agnostic 8-bit parallel DVP capture resource (`src/resources/dvp_esp32.cc`).
- **Keep the entire control plane, clock generation, and sensor drivers in pure Toit**, reusing `lib/i2c.toit`, `lib/gpio/pwm.toit`, `lib/gpio/gpio.toit`, and `lib/serial/registers.toit`.

### Why Not Wrap `espressif/esp32-camera` or Use an External C Service?

| Approach | Pros | Cons |
| --- | --- | --- |
| **Thin VM DVP resource + Pure-Toit sensor package (Recommended)** | Reuses Toit's `i2c.Bus`, `gpio.pwm`, and `GpioPinReserver` pools (no pin/bus conflicts on boards sharing I2C with an IMU/PMIC/display); ~4–6 KB VM flash cost; adding new sensors (`OV3660`, `OV5640`, `GC2145`) requires zero firmware rebuilds. | Requires writing and maintaining a ~550–650 LOC C++ DVP HAL resource for classic ESP32 (`I2S0`) and ESP32-S3 (`LCD_CAM`/`GDMA`). |
| **Wrap `espressif/esp32-camera` in VM** | Existing C sensor register tables. | Hijacks I2C and LEDC outside Toit's `ResourcePool` / `GpioPinReserver`; bloats firmware flash (~60–90 KB of C sensor drivers/tables); sensor quirks cannot be fixed in Toit packages. |
| **External C service via `include/toit/toit.h` (`toit_msg_*`)** | Zero changes to upstream Toit VM. | Requires a custom firmware envelope for every user; loses shared `i2c.Bus`/`gpio.pwm` integration; forces per-frame `malloc`/copy across process messaging (`toit_msg_request_reply`). |

---

## Architecture Split: Control Plane vs. Data Plane

```
+-------------------------------------------------------------------+
| User / Application Code                                           |
|   import esp32-cam                                                |
+-------------------------------------------------------------------+
| toit-cam Package (Pure Toit, package `esp32-cam`)                 |
|  - Camera & Frame lifecycle, PinConfig presets                    |
|  - Sensor interface & Ov2640 driver (flash #[...] reg tables)     |
|  - SccbRegisters (STOP-separated I2C reads via i2c.Bus)           |
+-----------------------------+-------------------------------------+
| Toit Standard Library       | Thin DVP Stdlib Wrapper             |
|  - gpio.pwm.Pwm (XCLK)      |  - lib/esp32/dvp.toit               |
|  - i2c.Bus (SCCB control)   |  - Raw int pins, ResourceState_,    |
|  - gpio (PWDN/RESET/Flash)  |    zero-copy Frame leasing          |
+-----------------------------+-------------------------------------+
                              | Primitives (#primitive.dvp.*)
+-----------------------------v-------------------------------------+
| Toit VM Native Resource (src/resources/dvp_esp32.cc)              |
|  - Gated by CONFIG_TOIT_ENABLE_DVP                                |
|  - Classic ESP32: I2S0 parallel slave + internal DMA bounce ring  |
|  - ESP32-S3: LCD_CAM + GDMA direct-to-PSRAM                       |
|  - (Future ESP32-P4: esp_cam_ctlr_new_dvp)                        |
+-------------------------------------------------------------------+
```

### 1. Control & Clock Plane — 100% Existing Toit Stdlib (Zero VM Changes)

- **XCLK (10–24 MHz):** `lib/gpio/pwm.toit` (`src/resources/pwm_esp32.cc`) already supports frequencies up to `APB_CLK / 2 = 40 MHz`. Instantiating `pwm.Pwm --frequency=20_000_000` and starting a channel with `--duty-factor=0.5` reserves the LEDC timer/channel and GPIO pin through Toit's standard `ResourcePool` and `GpioPinReserver`.
- **SCCB / Sensor Control:** Uses `i2c.Bus`, allowing the same bus to be shared safely with other I2C peripherals on the board (e.g., IMUs, PMICs, port expanders, displays).
  - **SCCB Repeated-START Quirk:** `i2c.Registers` (`lib/i2c.toit`) calls `device.read-address`, which performs a combined write+read transfer with a **Repeated START**. Classic OmniVision SCCB sensors such as **OV2640** require a full **STOP** condition between writing the 8-bit register address and reading the register value (otherwise reads return `0x00` or `0xFF`).
  - **Pure-Toit Fix:** Implement a ~25-line `SccbRegisters extends serial.Registers` class in `toit-cam` that issues `device.write #[reg]` followed by `device.read count`, and opens the device with `--disable-ack-check` (already exposed by `i2c.Bus.device`) where SCCB hardware requires it.
- **Power-Down (`pwdn`), `reset`, and Flash LED:** Managed via standard `gpio` pins in Toit.

### 2. Data Plane — Thin Built-in VM DVP Resource (`src/resources/dvp_esp32.cc`)

- Sensor-agnostic 8-bit parallel DVP capture resource gated by `CONFIG_TOIT_ENABLE_DVP` in `toolchains/idf/components/toit/Kconfig`.
- Knows nothing about OV2640, SCCB, or XCLK — only:
  - Data pins (`--data` list of 8 raw `int` GPIO numbers, easily scaling to 10/16-bit widths later) plus `pclk`, `vsync`, and `href` raw `int` GPIO numbers
  - Signal polarity flags (`pclk` invert, `vsync` invert, `href` invert) and byte-swap
  - Capture mode: fixed-size raw frame vs. VSYNC-delimited JPEG frame
  - Ring of `buffer-count` (`1..3`) frame buffers and overflow/queue policy (`--grab-latest`)
- **Pin Convention (`int`, not `gpio.Pin`):** Consistent with Toit commit `#3087` (which deprecated `gpio.Pin` arguments across `spi`, `i2c`, `pwm`, etc. and introduced `GpioPinReserver` / `GpioPins` in `src/resources/gpio_esp32.h`) and recent peripherals like `i2c.Target` and `spi.BufferTarget`, `dvp.Port` takes raw `int` GPIO numbers directly and reserves/releases all DVP pins transactionally in C++. Meanwhile, `PinConfig` in `toit-cam` holds static raw `int` board presets.
- Integrates with `EventQueueResource` (`src/event_sources/ev_queue_esp32.h`), guarding `DVP_EVENT_QUEUE_SIZE` with `#ifdef CONFIG_TOIT_ENABLE_DVP` (`0` when disabled) so builds without DVP add zero slots to `MAX_QUEUE_SET_SIZE`.

### 3. Driver & Board Package — Pure Toit (`toit-cam`)

- `Sensor` interface + `Ov2640` implementation using compact `#[...]` flash-resident `ByteArray` register tables (stored in snapshot flash at 2 bytes per register pair rather than heap lists).
- `PinConfig` presets for common boards (`AI-THINKER`, `WROVER-KIT`, `ESP-EYE`, `M5STACK-PSRAM`, `M5STACK-WIDE`, `XIAO-ESP32S3`, `FREENOVE-ESP32S3`, `ESP32S3-EYE`).
- High-level `Camera` and `Frame` abstractions handling power sequencing, sensor probing, resolution/format reconfiguration, warm-up frame discard, single-shot snapshots, and zero-copy streaming.
- Adding `OV3660`, `OV5640`, or `GC2145` later is a pure-Toit package change with no firmware rebuild.

---

## Key Technical Details & Pitfalls Addressed

### 1. ESP-IDF 5.4.2 SoC Coverage

In Toit's bundled ESP-IDF v5.4.2 (`third_party/esp-idf/components/esp_driver_cam/CMakeLists.txt`), Espressif's new `esp_cam_ctlr` driver only builds when `CONFIG_SOC_LCDCAM_CAM_SUPPORTED`, `CONFIG_SOC_ISP_DVP_SUPPORTED`, or `CONFIG_SOC_MIPI_CSI_SUPPORTED` is enabled — which in IDF 5.4.2 is **only ESP32-P4** (`components/soc/esp32p4/include/soc/soc_caps.h`), not classic ESP32 or ESP32-S3.

Therefore `src/resources/dvp_esp32.cc` uses an internal HAL with target-specific backends:

- **Classic ESP32 (`#if CONFIG_IDF_TARGET_ESP32` — e.g., AI-Thinker ESP32-CAM):**
  - Uses `I2S0` in parallel LCD/camera slave mode (`conf2.lcd_en = 1`, `conf2.camera_en = 1`).
  - Must acquire `I2S_NUM_0` through `i2s_platform_acquire_occupation(I2S_CTLR_HP, 0, "toit_dvp")` (`components/esp_driver_i2s/i2s_platform.c`) and release it on teardown so it coexists cleanly with `i2s.Bus`.
  - **Bounce ring sizing & lazy allocation:** Classic ESP32 `I2S0` DMA cannot write directly to PSRAM and pads 8-bit parallel samples in the FIFO (`SM_0A0B_0B0C` 2× expansion or `SM_0A00_0B00` 4× expansion). At 20 MHz PCLK, an active `HREF` burst produces DMA traffic at 2×–4× the pixel byte rate, so an 8 KB ring overflows too easily under flash/ISR jitter. Allocate a **`24–32 KB`** ring of internal `MALLOC_CAP_DMA` bounce buffers **lazily in `start` and free it in `stop`** (so idle applications do not permanently lose precious internal DMA SRAM needed by Wi-Fi/SPI).
  - **Core 0 affinity (Toit-specific):** Unlike stock ESP-IDF where Wi-Fi defaults to Core 0, Toit explicitly pins Wi-Fi and NimBLE/BT tasks to **Core 1** (`toolchains/esp32/sdkconfig.defaults`) while running the VM thread on **Core 0** at `tskIDLE_PRIORITY + 1` (`src/os_esp32.cc`). Therefore, pin the bounce-drain `dvp_task` (above `tskIDLE_PRIORITY + 1`) and the `I2S0`/`VSYNC` ISRs to **Core 0** (with `CONFIG_FREERTOS_UNICORE` fallback) so camera capture stays isolated from Wi-Fi/BLE interrupts on Core 1 during simultaneous MJPEG streaming.

- **ESP32-S3 (`#elif CONFIG_IDF_TARGET_ESP32S3`):**
  - Uses the `LCD_CAM` camera peripheral (`SOC_LCDCAM_SUPPORTED`) paired with GDMA (`gdma_new_ahb_channel`).
  - EDMA writes packed 8-bit DVP bytes **directly into PSRAM frame buffers with zero CPU copy**.
  - **Cache-line alignment & `esp_cache_msync` safety:** On ESP32-S3, PSRAM GDMA buffers **must** have both their start address and allocation size aligned to the PSRAM data cache-line size (queried via `esp_cache_get_alignment(MALLOC_CAP_SPIRAM | MALLOC_CAP_DMA, &align)` and allocated via `heap_caps_aligned_alloc`, matching `src/resources/spi_esp32.cc` and IDF's `esp_cam_ctlr_dvp`). If adjacent FreeRTOS heap metadata shared a cache line with an unaligned buffer, `esp_cache_msync(..., ESP_CACHE_MSYNC_FLAG_DIR_M2C)` would discard dirty CPU cache lines and corrupt heap headers. Additionally, call `esp_cache_msync(..., ESP_CACHE_MSYNC_FLAG_DIR_M2C)` both before initial DMA arming / after frame completion **and when releasing a frame back to DMA** (`release_frame`), ensuring dirty CPU lines cannot evict into a subsequent incoming DMA frame (and add `esp_mm` to `TOIT_COMPONENT_REQUIRES` when `CONFIG_TOIT_ENABLE_DVP` is enabled on cache-backed targets in `toolchains/idf/components/toit/CMakeLists.txt`).

- **ESP32-P4 (future Phase 2+):**
  - Can delegate directly to IDF's `esp_cam_ctlr_new_dvp`.

### 2. PSRAM & Classic ESP32 Rev-1 Silicon

- Unlike `esp32s2`, `esp32s3`, and `esp32p4`, the default `toolchains/esp32/sdkconfig` has `# CONFIG_SPIRAM is not set`.
- Additionally, `src/os_esp32.cc` disables SPIRAM at boot when `cpu_revision < 300` unless `CONFIG_SPIRAM_CACHE_WORKAROUND=y` is enabled — and most AI-Thinker ESP32-CAM modules ship with rev 1.0 `ESP32-D0WDQ6` silicon.
- **Requirement:** Ensure the SPIRAM ESP32 envelope/sdkconfig sets `CONFIG_SPIRAM=y`, `CONFIG_SPIRAM_CACHE_WORKAROUND=y`, `CONFIG_SPIRAM_IGNORE_NOTFOUND=y`, and `CONFIG_TOIT_SPIRAM_HEAP=y`.
- In `dvp_esp32.cc`, allocate frame slots with `MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT` and fall back to `MALLOC_CAP_8BIT` internal RAM when PSRAM is absent so small `QQVGA`/`QVGA` captures still work without PSRAM.

### 3. VSYNC Framing, JPEG Boundaries & Teardown Safety

- **Clean frame start & sync:** Wait for a VSYNC blanking edge before arming frame 0 so the first delivered buffer never starts mid-frame.
- **JPEG validation & trimming:** In JPEG mode, scan/validate the SOI (`0xFF 0xD8`) and EOI (`0xFF 0xD9`) markers and report the exact encoded byte length, discarding truncated/overflowed frames and resetting DMA cleanly on overflow.
- **Shutdown & cancellation safety:** Follow the `SpiBufferTargetResource` pattern (`src/resources/spi_esp32.cc`) with a spinlock-guarded state machine, `EventQueueResource` notification, and `critical-do --no-respect-deadline:` in Toit `close` so DMA/ISRs/worker task are guaranteed quiescent before freeing frame buffers.

### 4. Zero-Copy, Memory-Safe Frame Leasing

Copying 40–150 KB per frame at 15–30 fps wastes PSRAM bandwidth and stresses GC. Instead, `camera.capture` / `dvp.Port.read-frame` leases the native frame buffer directly to Toit via a **non-disposing external `ByteArray`**:

1. `acquire_frame` allocates an external `ByteArray` via `process->object_heap()->allocate_external_byte_array(frame_len, frame_ptr, /*dispose=*/false, /*clear_content=*/false)` (`src/heap.h`).
2. Because `dispose` is `false`, `ByteArray::has_owned_external_memory()` (`src/objects.h`) returns `false`. Call sites that can steal external storage (`src/resources/tls.cc`, `src/messaging.cc`) only neuter buffers when `has_owned_external_memory()` is true, so they copy safely rather than taking ownership of or `free()`ing DMA memory.
3. **VM async primitive invariant:** No Toit C++ primitive retains raw `Blob` pointers across a return/yield (since on-heap `ByteArray`s can move during GC); async TX drivers such as `spi_esp32.cc` (`transfer_start`) and `i2c_esp32.cc` (`device_transfer_start`) `memcpy` TX `Blob` data synchronously before returning. Thus synchronous consumers like `stream.write frame.bytes` inside `capture:` are always safe.
4. **In-lease guard & neutering:**
   - Track an `in-lease_` flag on `dvp.Port` so nested `read-frame:` calls fail immediately instead of racing on the slot.
   - Document explicitly on `dvp.Port.read-frame` and `Camera.capture` that `frame` and `frame.bytes` must **not** be escaped to background `task::`s.
   - In `finally:`, `release_frame` neuters the `ByteArray` before returning the slot to DMA by setting its external length to `0` and pointing its external address at a static 1-byte sentinel (or `null`, avoiding `memcpy(dst, NULL, 0)` C UB in any downstream consumers). Even if user code keeps a reference to `frame.bytes` or a `ByteArraySlice_` after the block exits, `Object::byte_content` (`src/objects.cc`, which verifies `0 <= from <= to <= *length` before computing `content + from`) and `ByteArray::Bytes::is_valid_index` (`src/primitive_core.cc`) reject any out-of-scope access cleanly.
5. `camera.take-picture -> ByteArray` wraps `capture` with `return it.bytes.copy` for callers that want a standalone, long-lived `ByteArray`.

---

## Proposed Toit API

### Low-Level Stdlib DVP Port (`import esp32.dvp`)

```toit
import esp32.dvp

port := dvp.Port
    --data=[5, 18, 19, 21, 36, 39, 34, 35]
    --pclk=22
    --vsync=25
    --href=23
    --buffer-size=65536
    --buffer-count=2
    --jpeg=true
    --grab-latest=true

port.start
try:
  port.read-frame: | bytes/ByteArray timestamp-us/int |
    // `bytes` is a zero-copy external ByteArray view valid only for this block.
    process-frame bytes timestamp-us
finally:
  port.close
```

### High-Level Package API (`import esp32-cam`)

```toit
import esp32-cam

main:
  camera := esp32-cam.Camera
      --pins=esp32-cam.PinConfig.AI-THINKER
      --frame-size=esp32-cam.FRAMESIZE-VGA
      --format=esp32-cam.PIXEL-FORMAT-JPEG
      --jpeg-quality=12        // 0..63 (lower = higher quality).
      --buffer-count=2         // Double-buffered for MJPEG streaming.
      --xclk-frequency=20_000_000
  try:
    // Sensor controls perform fallible I2C/SCCB writes, so explicit `set-*` methods are used.
    camera.sensor.set-vertical-flip true
    camera.sensor.set-horizontal-mirror true

    // 1. Simple snapshot (auto-starts/stops DVP if currently stopped, freeing internal DMA RAM):
    jpeg /ByteArray := camera.take-picture

    // 2. Zero-copy streaming (frame buffer leased for the duration of the block):
    camera.start
    while true:
      camera.capture: | frame/esp32-cam.Frame |
        // frame.bytes, frame.width, frame.height, frame.format, frame.timestamp-us
        stream.write-frame frame.bytes
  finally:
    camera.close
```

- Calling `camera.take-picture` while stopped transiently starts DVP, waits for a clean frame, copies the bytes, and stops DVP (freeing the classic ESP32 internal DMA bounce ring between periodic snapshots); when already started, it grabs and copies the next frame from the live stream.
- For boards sharing the I2C bus with other peripherals, `Camera` also accepts `--i2c-bus=shared-bus` (and `--sensor=...` for custom sensors); `Camera.close` only closes resources it created and leaves injected buses open.

---

## Phased Implementation Roadmap

### Phase 1: Native DVP Capture Resource (Toit Repo)
1. **Build & Event Queue Wiring:**
   - Add `CONFIG_TOIT_ENABLE_DVP` to `toolchains/idf/components/toit/Kconfig` and wire `esp_mm` in `toolchains/idf/components/toit/CMakeLists.txt` when enabled on cache-backed targets.
   - Reserve `DVP_EVENT_QUEUE_SIZE` (`2` when `CONFIG_TOIT_ENABLE_DVP` is enabled, `0` otherwise) in `src/event_sources/ev_queue_esp32.h` and include it in `MAX_QUEUE_SET_SIZE` in `src/event_sources/ev_queue_esp32.cc`.
   - Add `MODULE_DVP` primitives (`init`, `close`, `create`, `destroy`, `start`, `stop`, `acquire_frame`, `release_frame`, `dropped_frames`) in `src/primitive.h`.
2. **DVP HAL Implementation (`src/resources/dvp_esp32.cc`):**
   - Implement `GpioPinReserver` / `GpioPins`, `EventQueueResource`, frame ring, VSYNC alignment, JPEG SOI/EOI validation, and non-disposing external `ByteArray` leasing + neutering.
   - Implement classic ESP32 (`I2S0` + `i2s_platform_acquire_occupation` + lazy `24–32 KB` Core-0 internal DMA bounce ring) and ESP32-S3 (`LCD_CAM` + `gdma_new_ahb_channel` + cache-line-aligned PSRAM buffers + `esp_cache_msync` on acquire & release) backends.
3. **Toit Stdlib Wrapper & Envelopes:**
   - Add `lib/esp32/dvp.toit` with raw `int` GPIO pins (`--data` list + `--pclk`, `--vsync`, `--href`), `ResourceState_`, `monitor.Mutex`, `in-lease_` nesting guard, and `critical-do --no-respect-deadline:` teardown.
   - Verify host SDK, ESP32 (with `CONFIG_SPIRAM=y` + `CONFIG_SPIRAM_CACHE_WORKAROUND=y`), and ESP32-S3 envelope builds and partition budgets.

### Phase 2: Pure-Toit Driver Package (`toit-cam`)
1. **Core Abstractions (`src/sccb.toit`, `src/sensor.toit`, `src/pins.toit`):**
   - `SccbRegisters` (STOP-separated read transactions + bank register cache for 8-bit banked sensors, plus 16-bit big-endian register address support for future OV3660/OV5640).
   - `FrameSize`, `PixelFormat`, `Sensor` interface, and `PinConfig` presets.
2. **OV2640 Driver (`src/ov2640.toit`, `src/ov2640-regs.toit`):**
   - Chip ID verification (`PID = 0x26`), soft reset, PLL/clock divider setup matched to XCLK, UXGA/SVGA base modes + DSP windowing/scaling across standard frame sizes, output formats (`JPEG`, `RGB565`, `YUV422`, `GRAYSCALE`), JPEG quality (`QS`), `set-vertical-flip`/`set-horizontal-mirror`, brightness/contrast/saturation, AEC/AGC/AWB, and internal colorbar test pattern.
3. **High-Level `Camera` & `Frame` (`src/camera.toit`):**
   - Power-up sequence (`pwdn`/`reset` + XCLK stabilization before SCCB probe), optional shared `--i2c-bus`, automatic warm-up frame discard after format/resolution changes, and single-shot (`take-picture` auto start/stop) vs. streaming (`start`/`capture`/`stop`) lifecycle.

### Phase 3: Tests & Hardware Qualification
1. **Unit & VM Tests:**
   - Host tests with a mock I2C device verifying `SccbRegisters` bank switching, STOP-separated read sequencing, and OV2640 register writes.
   - VM/ESP32 tests verifying DVP GPIO pool conflicts, `in-lease_` nested-capture rejection, clean close/reopen, and external `ByteArray` + `ByteArraySlice_` neutering safety.
2. **Hardware Qualification & Examples:**
   - `examples/colorbar-self-test.toit` — Deterministic validation capturing OV2640's internal colorbar in `RGB565` and `JPEG` (`0xFF 0xD8`..`0xFF 0xD9`).
   - `examples/snapshot.toit` — Single-shot capture with optional flash LED control.
   - `examples/mjpeg-server.toit` — Zero-copy HTTP `multipart/x-mixed-replace` MJPEG stream server reporting FPS and `dropped-frames`.
- **Hardening & verification notes:** `SccbRegisters` serializes multi-op transactions via a `monitor.Mutex`, allocates per-call address buffers, and invalidates `current-bank` prior to bank writes; `Camera` serializes `start`/`stop`/`capture`/`take-picture`/`reconfigure` with rollback and a VM finalizer; `examples/mjpeg-server.toit` enforces HTTP request timeouts, `404`/`503` responses, `no-delay`/`keep-alive`, and per-frame write timeouts.

### Implementation Status (Verified)
- **ESP-IDF v6.1.1 upgrade PR:** https://github.com/toitlang/toit/pull/3436
- **Stdlib `esp32.dvp` + 20 MHz `pwm` PR:** https://github.com/toitlang/toit/pull/3437 (verified via host/health tests, 8 ESP32 envelopes, QEMU, and classic ESP32 HIL GPIO-matrix loopback).
- **Classic ESP32 Core 1 & `SM_0A0B_0B0C` refinement:** In the final `esp32.dvp` implementation, classic ESP32 `I2S0` uses `SM_0A0B_0B0C` (`rx_fifo_mod = 0`) with `0xff` sentinel word counting and `sample2` tail extraction so exact-length raw and unpadded frames capture cleanly, and pins `dvp_worker` + its `I2S0` DMA ISR to Core 1 on multicore ESP32 (`APP_CPU`) to isolate it from Core 0 interrupts.
- **Pure-Toit `esp32-cam` package:** Implemented in `package.yaml`, `src/`, `tests/`, and `examples/` and verified with host unit tests and `--snapshot -O2` builds.

---

## Settled Design Decisions

1. **Stdlib module name (`esp32.dvp`):** Use `import esp32.dvp` (`lib/esp32/dvp.toit`, `src/resources/dvp_esp32.cc`, `MODULE_DVP`). This accurately reflects a sensor-agnostic parallel DVP bus port (analogous to `esp32.espnow`) and avoids colliding with future MIPI-CSI support on ESP32-P4 or confusing users looking for the high-level camera package.
2. **`Kconfig` defaults (`CONFIG_TOIT_ENABLE_DVP`):** Default `n` on the base non-SPIRAM `esp32` target (preserving tight IRAM/flash budgets on non-camera nodes) and `y` on `esp32-spiram` and `esp32s3` (plus `esp32s2`/`esp32p4` once enabled). Almost all classic ESP32 camera boards carry PSRAM with rev-1 silicon and already require the `esp32-spiram` envelope (`CONFIG_SPIRAM_CACHE_WORKAROUND=y`).
3. **Package organization:** Bundle `Ov2640` (and future sensors) inside a single `esp32-cam` package with modular sub-exports (`esp32-cam.ov2640`, `esp32-cam.sccb`, `esp32-cam.sensor`). Because Toit's compiler tree-shakes unused classes and global `#[...]` tables at snapshot compile time, keeping sensors together costs zero flash bytes per unused sensor while providing single-package ergonomics (`jag pkg install esp32-cam`).
4. **v1 hardware scope:** Target **classic ESP32 (`I2S0`) + ESP32-S3 (`LCD_CAM`/`GDMA`) + `OV2640`** first, leaving ESP32-P4 (`esp_cam_ctlr`) and `OV3660`/`OV5640` for v1.1 while keeping `SccbRegisters` ready for 16-bit register addresses.
