// Copyright (C) 2026 Toit contributors. All rights reserved.
// Use of this source code is governed by an MIT-style license that can be
// found in the LICENSE file.

import io
import monitor
import serial
import system

import .ov2640-regs
import .sccb
import .sensor

/**
Pure-Toit driver for the OmniVision OV2640 2MP CMOS image sensor.
*/
class Ov2640 implements Sensor:
  /** 7-bit I2C/SCCB slave address of the OV2640. */
  static I2C-ADDRESS ::= 0x30

  /** Expected product ID read from `REG_PID` (`0x0A`) in sensor bank (`0x01`). */
  static PID ::= 0x26

  static MODE-UXGA_ ::= 0
  static MODE-SVGA_ ::= 1
  static MODE-CIF_ ::= 2

  regs_/SccbRegisters ::= ?
  sensor-mutex_/monitor.Mutex ::= monitor.Mutex
  pid_/int := 0
  ver_/int := 0
  sde-ctrl_/int := 0
  brightness-level_/int := 0
  contrast-level_/int := 0
  colorbar_/bool := false

  constructor device/serial.Device:
    regs_ = SccbRegisters device --reg-addr-width=1 --bank-register=OV2640-BANK-SEL

  constructor.from-registers regs/SccbRegisters:
    regs_ = regs

  name -> string:
    return "OV2640"

  i2c-address -> int:
    return I2C-ADDRESS

  /** Exposed primarily for tests and advanced register diagnostics. */
  registers -> SccbRegisters:
    return regs_

  /** Hardware PID read during $init. */
  product-id -> int:
    return pid_

  /** Hardware version read during $init. */
  version -> int:
    return ver_

  pclk-invert -> bool:
    return false

  vsync-invert -> bool:
    return false

  href-invert -> bool:
    return false

  byte-swap format/int -> bool:
    return false

  byte-stride format/int -> int:
    return format == PIXEL-FORMAT-GRAYSCALE ? 2 : 1

  warmup-frames -> int:
    return 2

  /**
  Validates OV2640 sensor parameters without performing SCCB transactions.
  */
  static validate-config --frame-size/FrameSize --format/int --jpeg-quality/int -> none:
    validate-and-get-ratio_ --frame-size=frame-size --format=format --jpeg-quality=jpeg-quality

  static validate-and-get-ratio_ --frame-size/FrameSize --format/int --jpeg-quality/int -> List:
    if not (PIXEL-FORMAT-JPEG <= format <= PIXEL-FORMAT-GRAYSCALE):
      throw "INVALID_ARGUMENT"
    if not (0 <= jpeg-quality <= 63):
      throw "INVALID_ARGUMENT"
    if not (0 <= frame-size.aspect-ratio < OV2640-RATIO-COUNT):
      throw "INVALID_ARGUMENT"
    base := frame-size.aspect-ratio * 8
    offset-x := io.BIG-ENDIAN.uint16 OV2640-RATIO-TABLE base
    offset-y := io.BIG-ENDIAN.uint16 OV2640-RATIO-TABLE (base + 2)
    max-x := io.BIG-ENDIAN.uint16 OV2640-RATIO-TABLE (base + 4)
    max-y := io.BIG-ENDIAN.uint16 OV2640-RATIO-TABLE (base + 6)
    if (frame-size.width & 3) != 0 or (frame-size.height & 3) != 0:
      throw "INVALID_ARGUMENT"
    if frame-size.width > max-x or frame-size.height > max-y:
      throw "INVALID_ARGUMENT"
    return [offset-x, offset-y, max-x, max-y]

  init -> none:
    sensor-mutex_.do:
      regs_.write-u8 OV2640-COM7 OV2640-COM7-SRST --bank=OV2640-BANK-SENSOR
      regs_.invalidate-bank
      sleep --ms=10

      pid_ = regs_.read-u8 OV2640-PID-REG --bank=OV2640-BANK-SENSOR
      if pid_ != PID:
        throw "OV2640_NOT_FOUND (pid=0x$(pid_.to-string --radix=16))"
      ver_ = regs_.read-u8 OV2640-VER-REG --bank=OV2640-BANK-SENSOR

      regs_.write-reg-value-pairs OV2640-SETTINGS-CIF
      sde-ctrl_ = 0
      brightness-level_ = 0
      contrast-level_ = 0
      colorbar_ = false

  /** Configures sensor resolution, aspect ratio, format, and JPEG quality. */
  configure --frame-size/FrameSize --format/int --jpeg-quality/int -> none:
    ratio := validate-and-get-ratio_ --frame-size=frame-size --format=format --jpeg-quality=jpeg-quality
    offset-x := ratio[0]
    offset-y := ratio[1]
    max-x := ratio[2]
    max-y := ratio[3]

    mode/int := MODE-UXGA_
    if frame-size.width <= (max-x / 4) and frame-size.height <= (min 296 (max-y / 4)):
      mode = MODE-CIF_
      max-x /= 4
      max-y /= 4
      offset-x /= 4
      offset-y /= 4
      if max-y > 296: max-y = 296
    else if frame-size.width <= (max-x / 2) and frame-size.height <= (max-y / 2):
      mode = MODE-SVGA_
      max-x /= 2
      max-y /= 2
      offset-x /= 2
      offset-y /= 2

    sensor-mutex_.do:
      set-window_ mode offset-x offset-y max-x max-y frame-size.width frame-size.height format
      set-pixformat_ format

      // Apply standard OV2640 image pipeline defaults (matching esp32-camera).
      regs_.update-u8 OV2640-COM9 --mask=0xe0 --value=0x00 --bank=OV2640-BANK-SENSOR  // Gain ceiling 2x.
      regs_.update-u8 OV2640-DSP-CTRL3 --mask=0xc0 --value=0x40 --bank=OV2640-BANK-DSP  // BPC off, WPC on.
      regs_.update-u8 OV2640-DSP-CTRL1 --mask=0x02 --value=0x02 --bank=OV2640-BANK-DSP  // Lens correction on.

      if format == PIXEL-FORMAT-JPEG:
        regs_.write-u8 OV2640-DSP-QS jpeg-quality --bank=OV2640-BANK-DSP

      if colorbar_:
        regs_.update-u8 OV2640-COM7 --mask=OV2640-COM7-COLOR-BAR --value=OV2640-COM7-COLOR-BAR --bank=OV2640-BANK-SENSOR

  set-window_
      mode/int
      offset-x/int
      offset-y/int
      max-x/int
      max-y/int
      width/int
      height/int
      format/int -> none:
    mx := max-x / 4
    my := max-y / 4
    w := width / 4
    h := height / 4

    clk-2x/int := 0
    clk-div/int := 0
    pclk-auto/int := 0
    pclk-div/int := 8

    if format == PIXEL-FORMAT-JPEG:
      clk-2x = 0
      clk-div = 0
      pclk-auto = 0
      pclk-div = (mode == MODE-UXGA_) ? 12 : 8
    else:
      clk-2x = (system.architecture == system.ARCHITECTURE-ESP32) ? 0 : 1
      clk-div = (mode == MODE-CIF_) ? 3 : 7
      pclk-auto = 1
      pclk-div = (mode == MODE-UXGA_) ? 12 : 8

    clk-val := ((clk-2x & 1) << 7) | (clk-div & 0x3f)
    pclk-val := ((pclk-auto & 1) << 7) | (pclk-div & 0x7f)

    mode-regs := OV2640-SETTINGS-TO-UXGA
    if mode == MODE-CIF_:
      mode-regs = OV2640-SETTINGS-TO-CIF
    else if mode == MODE-SVGA_:
      mode-regs = OV2640-SETTINGS-TO-SVGA

    regs_.write-u8 OV2640-DSP-R-BYPASS OV2640-DSP-R-BYPASS-BYPASS --bank=OV2640-BANK-DSP

    regs_.write-reg-value-pairs mode-regs

    regs_.write-u8 OV2640-DSP-HSIZE (mx & 0xff) --bank=OV2640-BANK-DSP
    regs_.write-u8 OV2640-DSP-VSIZE (my & 0xff) --bank=OV2640-BANK-DSP
    regs_.write-u8 OV2640-DSP-XOFFL (offset-x & 0xff) --bank=OV2640-BANK-DSP
    regs_.write-u8 OV2640-DSP-YOFFL (offset-y & 0xff) --bank=OV2640-BANK-DSP
    vhyx := ((my >> 1) & 0x80) | ((offset-y >> 4) & 0x70) | ((mx >> 5) & 0x08) | ((offset-x >> 8) & 0x07)
    regs_.write-u8 OV2640-DSP-VHYX vhyx --bank=OV2640-BANK-DSP
    regs_.write-u8 OV2640-DSP-TEST ((mx >> 2) & 0x80) --bank=OV2640-BANK-DSP
    regs_.write-u8 OV2640-DSP-ZMOW (w & 0xff) --bank=OV2640-BANK-DSP
    regs_.write-u8 OV2640-DSP-ZMOH (h & 0xff) --bank=OV2640-BANK-DSP
    regs_.write-u8 OV2640-DSP-ZMHH (((h >> 6) & 0x04) | ((w >> 8) & 0x03)) --bank=OV2640-BANK-DSP

    regs_.write-u8 OV2640-CLKRC clk-val --bank=OV2640-BANK-SENSOR

    regs_.write-u8 OV2640-DSP-R-DVP-SP pclk-val --bank=OV2640-BANK-DSP
    regs_.write-u8 OV2640-DSP-R-BYPASS OV2640-DSP-R-BYPASS-EN --bank=OV2640-BANK-DSP

    sleep --ms=10

  set-pixformat_ format/int -> none:
    if format == PIXEL-FORMAT-JPEG:
      regs_.write-reg-value-pairs OV2640-SETTINGS-JPEG3
    else if format == PIXEL-FORMAT-RGB565:
      regs_.write-reg-value-pairs OV2640-SETTINGS-RGB565
    else if format == PIXEL-FORMAT-YUV422 or format == PIXEL-FORMAT-GRAYSCALE:
      regs_.write-reg-value-pairs OV2640-SETTINGS-YUV422
    else:
      throw "INVALID_ARGUMENT"
    sleep --ms=10

  /** Sets JPEG quantization factor (`0..63`, lower gives higher quality). */
  set-jpeg-quality quality/int -> none:
    if not 0 <= quality <= 63: throw "INVALID_ARGUMENT"
    sensor-mutex_.do:
      regs_.write-u8 OV2640-DSP-QS quality --bank=OV2640-BANK-DSP

  /** Enables or disables vertical image flip. */
  set-vertical-flip enable/bool -> none:
    mask := OV2640-REG04-VFLIP | OV2640-REG04-VREF-EN
    sensor-mutex_.do:
      regs_.update-u8 OV2640-REG04 --mask=mask --value=(enable ? mask : 0) --bank=OV2640-BANK-SENSOR

  /** Enables or disables horizontal image mirror. */
  set-horizontal-mirror enable/bool -> none:
    sensor-mutex_.do:
      regs_.update-u8 OV2640-REG04 --mask=OV2640-REG04-HFLIP --value=(enable ? OV2640-REG04-HFLIP : 0) --bank=OV2640-BANK-SENSOR

  /** Enables or disables the internal color-bar test pattern. */
  set-colorbar enable/bool -> none:
    sensor-mutex_.do:
      colorbar_ = enable
      regs_.update-u8 OV2640-COM7 --mask=OV2640-COM7-COLOR-BAR --value=(enable ? OV2640-COM7-COLOR-BAR : 0) --bank=OV2640-BANK-SENSOR

  /** Sets image brightness in `-2..2` while preserving contrast and saturation. */
  set-brightness level/int -> none:
    if not -2 <= level <= 2: throw "INVALID_ARGUMENT"
    sensor-mutex_.do:
      brightness-level_ = level
      sde-ctrl_ |= 0x04
      apply-brightness-contrast-locked_

  /** Sets image contrast in `-2..2` while preserving brightness and saturation. */
  set-contrast level/int -> none:
    if not -2 <= level <= 2: throw "INVALID_ARGUMENT"
    sensor-mutex_.do:
      contrast-level_ = level
      sde-ctrl_ |= 0x04
      apply-brightness-contrast-locked_

  apply-brightness-contrast-locked_ -> none:
    gain := 0x20 + contrast-level_ * 4
    offset := 0x20 + brightness-level_ * 16 - contrast-level_ * 10
    reg09 := offset.abs & 0xff
    reg0a := offset < 0 ? 0x0e : 0x06
    regs_.write-reg-value-pairs #[
      OV2640-DSP-BPADDR, 0x00,
      OV2640-DSP-BPDATA, sde-ctrl_,
      OV2640-DSP-BPADDR, 0x07,
      OV2640-DSP-BPDATA, 0x20,
      OV2640-DSP-BPDATA, gain,
      OV2640-DSP-BPDATA, reg09,
      OV2640-DSP-BPDATA, reg0a,
    ] --bank=OV2640-BANK-DSP

  /** Sets color saturation in `-2..2` while preserving brightness and contrast. */
  set-saturation level/int -> none:
    if not -2 <= level <= 2: throw "INVALID_ARGUMENT"
    sensor-mutex_.do:
      sde-ctrl_ |= 0x02
      uv := 0x48 + level * 0x10
      regs_.write-reg-value-pairs #[
        OV2640-DSP-BPADDR, 0x00,
        OV2640-DSP-BPDATA, sde-ctrl_,
        OV2640-DSP-BPADDR, 0x03,
        OV2640-DSP-BPDATA, uv,
        OV2640-DSP-BPDATA, uv,
      ] --bank=OV2640-BANK-DSP

  /** Enables or disables automatic exposure control (AEC). */
  set-auto-exposure enable/bool -> none:
    sensor-mutex_.do:
      regs_.update-u8 OV2640-COM8 --mask=OV2640-COM8-AEC-EN --value=(enable ? OV2640-COM8-AEC-EN : 0) --bank=OV2640-BANK-SENSOR

  /** Enables or disables automatic gain control (AGC). */
  set-auto-gain enable/bool -> none:
    sensor-mutex_.do:
      regs_.update-u8 OV2640-COM8 --mask=OV2640-COM8-AGC-EN --value=(enable ? OV2640-COM8-AGC-EN : 0) --bank=OV2640-BANK-SENSOR

  /** Enables or disables automatic white balance (AWB). */
  set-auto-white-balance enable/bool -> none:
    sensor-mutex_.do:
      regs_.update-u8 OV2640-DSP-CTRL1 --mask=0x08 --value=(enable ? 0x08 : 0) --bank=OV2640-BANK-DSP

  /** Places the sensor into software standby mode (`COM2` bit 4). */
  power-down -> none:
    sensor-mutex_.do:
      regs_.update-u8 OV2640-COM2 --mask=OV2640-COM2-STANDBY --value=OV2640-COM2-STANDBY --bank=OV2640-BANK-SENSOR
