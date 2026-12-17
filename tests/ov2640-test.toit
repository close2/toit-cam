// Copyright (C) 2026 Toit contributors. All rights reserved.
// Use of this source code is governed by a Zero-Clause BSD license that can be
// found in the TESTS_LICENSE file.

import expect show *
import serial

import esp32-cam.ov2640 show Ov2640
import esp32-cam.ov2640-regs show *
import esp32-cam.sccb show SccbRegisters
import esp32-cam.sensor show *

class MockOv2640Device implements serial.Device:
  banks/List := [ByteArray 256, ByteArray 256]
  current-bank/int := 0
  pending-reg/int? := null
  transactions/List := []

  registers -> serial.Registers:
    return SccbRegisters this

  write bytes/ByteArray -> none:
    if bytes.size == 1:
      pending-reg = bytes[0]
      transactions.add ["ADDR", bytes[0]]
      return
    reg := bytes[0]
    for i := 1; i < bytes.size; i++:
      r := (reg + i - 1) & 0xff
      v := bytes[i]
      if r == 0xff:
        current-bank = v
      else:
        banks[current-bank][r] = v
      transactions.add ["WR", current-bank, r, v]

  read amount/int -> ByteArray:
    out := ByteArray amount
    for i := 0; i < amount; i++:
      r := ((pending-reg or 0) + i) & 0xff
      out[i] = banks[current-bank][r]
    transactions.add ["RD", current-bank, pending-reg, out[0]]
    return out

main:
  test-pid-verification
  test-init-and-configure
  test-custom-frame-validation
  test-image-controls
  print "ov2640-test passed."

test-pid-verification -> none:
  dev := MockOv2640Device
  dev.banks[OV2640-BANK-SENSOR][OV2640-PID-REG] = 0x36
  ov := Ov2640 dev
  expect-throw "OV2640_NOT_FOUND (pid=0x36)": ov.init

test-init-and-configure -> none:
  dev := MockOv2640Device
  dev.banks[OV2640-BANK-SENSOR][OV2640-PID-REG] = Ov2640.PID
  dev.banks[OV2640-BANK-SENSOR][OV2640-VER-REG] = 0x42
  ov := Ov2640 dev

  ov.init
  expect-equals Ov2640.PID ov.product-id
  expect-equals 0x42 ov.version
  // Verify soft-reset invalidated bank cache so BANK_SENSOR was selected again.
  bank-writes := dev.transactions.filter:
    it[0] == "WR" and it[2] == OV2640-BANK-SEL
  expect bank-writes.size >= 2

  // Sensor defaults polarity & warmup.
  expect-not ov.pclk-invert
  expect-not ov.vsync-invert
  expect-not ov.href-invert
  expect-equals 2 ov.warmup-frames

  // QVGA RGB565 (CIF base mode).
  ov.configure --frame-size=FRAMESIZE-QVGA --format=PIXEL-FORMAT-RGB565 --jpeg-quality=12
  expect-equals 1 (ov.byte-stride PIXEL-FORMAT-RGB565)
  expect-not (ov.byte-swap PIXEL-FORMAT-RGB565)
  expect-equals (320 / 4) dev.banks[OV2640-BANK-DSP][OV2640-DSP-ZMOW]
  expect-equals (240 / 4) dev.banks[OV2640-BANK-DSP][OV2640-DSP-ZMOH]
  expect-equals 0x08 dev.banks[OV2640-BANK-DSP][OV2640-DSP-IMAGE-MODE]

  // VGA Grayscale (SVGA base mode, uses YUV422 output with byte-stride == 2).
  ov.configure --frame-size=FRAMESIZE-VGA --format=PIXEL-FORMAT-GRAYSCALE --jpeg-quality=12
  expect-equals 2 (ov.byte-stride PIXEL-FORMAT-GRAYSCALE)
  expect-equals (640 / 4) dev.banks[OV2640-BANK-DSP][OV2640-DSP-ZMOW]
  expect-equals (480 / 4) dev.banks[OV2640-BANK-DSP][OV2640-DSP-ZMOH]
  expect-equals 0x00 dev.banks[OV2640-BANK-DSP][OV2640-DSP-IMAGE-MODE]

  // UXGA JPEG (UXGA base mode + QS quality).
  ov.configure --frame-size=FRAMESIZE-UXGA --format=PIXEL-FORMAT-JPEG --jpeg-quality=15
  expect-equals 1 (ov.byte-stride PIXEL-FORMAT-JPEG)
  expect-equals 0x12 dev.banks[OV2640-BANK-DSP][OV2640-DSP-IMAGE-MODE]
  expect-equals 15 dev.banks[OV2640-BANK-DSP][OV2640-DSP-QS]
  expect-equals 0x00 dev.banks[OV2640-BANK-SENSOR][OV2640-CLKRC]
  expect-equals 12 dev.banks[OV2640-BANK-DSP][OV2640-DSP-R-DVP-SP]
  expect-equals ((1200 / 4) & 0xff) dev.banks[OV2640-BANK-DSP][OV2640-DSP-ZMOH]
  expect-equals (((1200 / 4) >> 6) & 0x04) | (((1600 / 4) >> 8) & 0x03) dev.banks[OV2640-BANK-DSP][OV2640-DSP-ZMHH]

test-custom-frame-validation -> none:
  dev := MockOv2640Device
  dev.banks[OV2640-BANK-SENSOR][OV2640-PID-REG] = Ov2640.PID
  ov := Ov2640 dev
  ov.init

  // Invalid JPEG quality, aspect ratios, odd alignment, and bounds exceeding ratio.
  expect-throw "INVALID_ARGUMENT":
    ov.configure --frame-size=FRAMESIZE-VGA --format=PIXEL-FORMAT-RGB565 --jpeg-quality=64
  expect-throw "INVALID_ARGUMENT":
    ov.configure --frame-size=(FrameSize 320 240 "BAD-RATIO" --aspect-ratio=99) --format=PIXEL-FORMAT-JPEG --jpeg-quality=12
  expect-throw "INVALID_ARGUMENT":
    ov.configure --frame-size=(FrameSize 322 240 "BAD-W") --format=PIXEL-FORMAT-JPEG --jpeg-quality=12
  expect-throw "INVALID_ARGUMENT":
    ov.configure --frame-size=(FrameSize 320 242 "BAD-H") --format=PIXEL-FORMAT-JPEG --jpeg-quality=12
  expect-throw "INVALID_ARGUMENT":
    ov.configure --frame-size=(FrameSize 800 800 "TOO-WIDE" --aspect-ratio=ASPECT-RATIO-9X16) --format=PIXEL-FORMAT-JPEG --jpeg-quality=12

  // 352x240 in 9:16 (max_x = 676) exceeds SVGA (338) so it must select UXGA mode (HSIZE = 676 / 4 = 169).
  tall-crop := FrameSize 352 240 "TALL-CROP" --aspect-ratio=ASPECT-RATIO-9X16
  ov.configure --frame-size=tall-crop --format=PIXEL-FORMAT-RGB565 --jpeg-quality=12
  expect-equals 169 dev.banks[OV2640-BANK-DSP][OV2640-DSP-HSIZE]
  expect-equals (352 / 4) dev.banks[OV2640-BANK-DSP][OV2640-DSP-ZMOW]

test-image-controls -> none:
  dev := MockOv2640Device
  dev.banks[OV2640-BANK-SENSOR][OV2640-PID-REG] = Ov2640.PID
  ov := Ov2640 dev
  ov.init

  ov.set-vertical-flip true
  expect-equals 0x50 (dev.banks[OV2640-BANK-SENSOR][OV2640-REG04] & 0x50)
  ov.set-horizontal-mirror true
  expect-equals 0xd0 (dev.banks[OV2640-BANK-SENSOR][OV2640-REG04] & 0xd0)
  ov.set-vertical-flip false
  expect-equals 0x80 (dev.banks[OV2640-BANK-SENSOR][OV2640-REG04] & 0xd0)

  ov.set-colorbar true
  expect-equals OV2640-COM7-COLOR-BAR (dev.banks[OV2640-BANK-SENSOR][OV2640-COM7] & OV2640-COM7-COLOR-BAR)
  // Reconfiguring format/resolution preserves colorbar until disabled or re-initialized.
  ov.configure --frame-size=FRAMESIZE-VGA --format=PIXEL-FORMAT-JPEG --jpeg-quality=12
  expect-equals OV2640-COM7-COLOR-BAR (dev.banks[OV2640-BANK-SENSOR][OV2640-COM7] & OV2640-COM7-COLOR-BAR)
  ov.set-colorbar false
  expect-equals 0 (dev.banks[OV2640-BANK-SENSOR][OV2640-COM7] & OV2640-COM7-COLOR-BAR)

  ov.set-auto-exposure false
  expect-equals 0 (dev.banks[OV2640-BANK-SENSOR][OV2640-COM8] & OV2640-COM8-AEC-EN)
  ov.set-auto-gain false
  expect-equals 0 (dev.banks[OV2640-BANK-SENSOR][OV2640-COM8] & OV2640-COM8-AGC-EN)
  ov.set-auto-white-balance false
  expect-equals 0 (dev.banks[OV2640-BANK-DSP][OV2640-DSP-CTRL1] & 0x08)
  ov.set-auto-white-balance true
  expect-equals 0x08 (dev.banks[OV2640-BANK-DSP][OV2640-DSP-CTRL1] & 0x08)

  ov.set-saturation 1
  ov.set-brightness 1
  ov.set-contrast 2

  // Verify BPADDR writes preserved both saturation (0x02) and contrast/brightness (0x04) bits.
  bp-writes := []
  pending-bp := 0
  dev.transactions.do:
    if it[0] == "WR" and it[1] == OV2640-BANK-DSP:
      if it[2] == OV2640-DSP-BPADDR:
        pending-bp = it[3]
      else if it[2] == OV2640-DSP-BPDATA:
        bp-writes.add [pending-bp, it[3]]
  // Final BPADDR 0x00 write from set-contrast after set-saturation + set-brightness must be 0x06.
  ctrl-writes := bp-writes.filter: it[0] == 0x00
  expect ctrl-writes.size >= 3
  expect-equals 0x02 ctrl-writes[ctrl-writes.size - 3][1]
  expect-equals 0x06 ctrl-writes[ctrl-writes.size - 2][1]
  expect-equals 0x06 ctrl-writes[ctrl-writes.size - 1][1]

  // Verify combined contrast=2 (+0x08 gain) + brightness=1 (+0x10 offset - 2*10 = 0x1c) BPDATA stream.
  expect-equals 0x20 bp-writes[bp-writes.size - 4][1]
  expect-equals 0x28 bp-writes[bp-writes.size - 3][1]
  expect-equals 0x1c bp-writes[bp-writes.size - 2][1]
  expect-equals 0x06 bp-writes[bp-writes.size - 1][1]

  // Verify negative offset produces sign bit (0x0e).
  ov.set-brightness -2
  ov.set-contrast 2
  expect-equals 0x0e dev.banks[OV2640-BANK-DSP][OV2640-DSP-BPDATA]

  // Re-init must reset SDE and colorbar state.
  ov.set-colorbar true
  ov.init
  expect-equals 0 (dev.banks[OV2640-BANK-SENSOR][OV2640-COM7] & OV2640-COM7-COLOR-BAR)
  dev.transactions.clear
  ov.set-contrast 0
  expect-equals 0x04 (dev.transactions.filter:
    it[0] == "WR" and it[1] == OV2640-BANK-DSP and it[2] == OV2640-DSP-BPDATA).first[3]

  // Static config validation & from-registers constructor.
  Ov2640.validate-config --frame-size=FRAMESIZE-VGA --format=PIXEL-FORMAT-JPEG --jpeg-quality=12
  expect-throw "INVALID_ARGUMENT":
    Ov2640.validate-config --frame-size=FRAMESIZE-VGA --format=99 --jpeg-quality=12
  expect-throw "INVALID_ARGUMENT":
    Ov2640.validate-config --frame-size=(FrameSize 800 800 "BAD" --aspect-ratio=ASPECT-RATIO-9X16) --format=PIXEL-FORMAT-JPEG --jpeg-quality=12
  custom := Ov2640.from-registers (SccbRegisters dev)
  expect-equals "OV2640" custom.name

  expect-throw "INVALID_ARGUMENT": ov.set-brightness -3
  expect-throw "INVALID_ARGUMENT": ov.set-contrast 3
  expect-throw "INVALID_ARGUMENT": ov.set-saturation 3
  expect-throw "INVALID_ARGUMENT": ov.set-jpeg-quality 64
