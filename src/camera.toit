// Copyright (C) 2026 Toit contributors. All rights reserved.
// Use of this source code is governed by an MIT-style license that can be
// found in the LICENSE file.

import esp32.dvp
import gpio
import gpio.pwm
import i2c
import monitor
import system

import .ov2640
import .pins
import .sensor

/**
An immutable captured camera frame delivered by $Camera.capture.

When leased inside $Camera.capture, $bytes points directly into the underlying
DMA frame buffer without copying and becomes empty (length `0`) once the block
returns. Do not retain references to $bytes or slices thereof after the block
exits.
*/
class Frame:
  bytes/ByteArray ::= ?
  width/int ::= ?
  height/int ::= ?
  format/int ::= ?
  timestamp-us/int ::= ?

  constructor .bytes .width .height .format .timestamp-us:

/**
High-level parallel DVP ESP32 camera controller.

Manages power sequencing (`pwdn` / `reset`), `XCLK` generation via `gpio.pwm`,
SCCB initialization via `i2c.Bus`, $Sensor configuration, and DMA frame
capture via $dvp.Port.
*/
class Camera:
  pins_/PinConfig ::= ?
  frame-size_/FrameSize := ?
  format_/int := ?
  jpeg-quality_/int := ?
  buffer-count_/int := ?
  custom-buffer-size_/int? := null
  grab-latest_/bool := ?

  capture-mutex_/monitor.Mutex ::= monitor.Mutex
  state-mutex_/monitor.Mutex ::= monitor.Mutex
  capture-task_/Task? := null
  pwdn-pin_/gpio.Pin? := null
  reset-pin_/gpio.Pin? := null
  flash-pin_/gpio.Pin? := null
  xclk-pwm_/pwm.Pwm? := null
  xclk-channel_/pwm.PwmChannel? := null
  i2c-bus_/i2c.Bus? := null
  owns-i2c_/bool := false
  i2c-device_/i2c.Device? := null
  sensor_/Sensor? := null
  dvp_/dvp.Port? := null

  running_/bool := false
  needs-warmup_/bool := true
  closed_/bool := false

  /**
  Initializes the camera hardware, configures the image sensor, and allocates
    DMA frame buffers.

  Throws `"INVALID_ARGUMENT"` for out-of-range settings before reserving any
    GPIO, PWM, or DVP hardware resources. Registers a VM finalizer so $close is
    invoked automatically if the instance is garbage collected.
  */
  constructor
      --pins/PinConfig
      --frame-size/FrameSize=FRAMESIZE-VGA
      --format/int=PIXEL-FORMAT-JPEG
      --jpeg-quality/int=12
      --buffer-count/int=2
      --buffer-size/int?=null
      --xclk-frequency/int=20_000_000
      --grab-latest/bool=true
      --i2c-bus/i2c.Bus?=null
      --sensor/Sensor?=null:
    pins_ = pins
    pins.validate-for-architecture system.architecture
    if not (1 <= xclk-frequency <= 40_000_000): throw "INVALID_ARGUMENT"
    validate-params_ frame-size format jpeg-quality buffer-count buffer-size
    if sensor == null:
      Ov2640.validate-config --frame-size=frame-size --format=format --jpeg-quality=jpeg-quality

    frame-size_ = frame-size
    format_ = format
    jpeg-quality_ = jpeg-quality
    buffer-count_ = buffer-count
    custom-buffer-size_ = buffer-size
    grab-latest_ = grab-latest

    initialized := false
    try:
      if pins.pwdn != null:
        pwdn-pin_ = gpio.Pin pins.pwdn --output
        pwdn-pin_.set 1
        sleep --ms=10
        pwdn-pin_.set 0
        sleep --ms=10

      if pins.reset != null:
        reset-pin_ = gpio.Pin pins.reset --output
        reset-pin_.set 0
        sleep --ms=10
        reset-pin_.set 1
        sleep --ms=10

      if pins.flash-led != null:
        flash-pin_ = gpio.Pin pins.flash-led --output
        flash-pin_.set 0

      if pins.xclk != null:
        xclk-pwm_ = pwm.Pwm --frequency=xclk-frequency
        xclk-channel_ = xclk-pwm_.start pins.xclk --duty-factor=0.5

      sleep --ms=10

      if sensor != null:
        sensor_ = sensor
      else:
        if i2c-bus != null:
          i2c-bus_ = i2c-bus
          owns-i2c_ = false
        else:
          i2c-bus_ = i2c.Bus --sda=pins.siod --scl=pins.sioc --frequency=100_000
          owns-i2c_ = true
        i2c-device_ = i2c-bus_.device Ov2640.I2C-ADDRESS --disable-ack-check=true
        sensor_ = Ov2640 i2c-device_

      sensor_.init
      sensor_.configure --frame-size=frame-size --format=format --jpeg-quality=jpeg-quality

      dvp_ = create-dvp-port_ frame-size format jpeg-quality buffer-count buffer-size grab-latest
      add-finalizer this:: close
      initialized = true
    finally:
      if not initialized:
        close

  static validate-params_
      frame-size/FrameSize
      format/int
      jpeg-quality/int
      buffer-count/int
      buffer-size/int? -> none:
    if not (PIXEL-FORMAT-JPEG <= format <= PIXEL-FORMAT-GRAYSCALE):
      throw "INVALID_ARGUMENT"
    if not (0 <= jpeg-quality <= 63):
      throw "INVALID_ARGUMENT"
    if not (1 <= buffer-count <= 3):
      throw "INVALID_ARGUMENT"
    if buffer-size != null:
      if buffer-size < 16: throw "INVALID_ARGUMENT"
      if format != PIXEL-FORMAT-JPEG:
        expected-raw := frame-size.default-buffer-size format
        if buffer-size != expected-raw: throw "INVALID_ARGUMENT"
    if (frame-size.width & 3) != 0 or (frame-size.height & 3) != 0:
      throw "INVALID_ARGUMENT"

  static same-frame-size_ a/FrameSize b/FrameSize -> bool:
    return a.width == b.width and a.height == b.height and a.aspect-ratio == b.aspect-ratio

  create-dvp-port_
      frame-size/FrameSize
      format/int
      jpeg-quality/int
      buffer-count/int
      buffer-size/int?
      grab-latest/bool -> dvp.Port:
    effective-size := buffer-size or (frame-size.default-buffer-size format --jpeg-quality=jpeg-quality)
    return dvp.Port
        --data=pins_.data
        --pclk=pins_.pclk
        --vsync=pins_.vsync
        --href=pins_.href
        --buffer-size=effective-size
        --buffer-count=buffer-count
        --jpeg=(format == PIXEL-FORMAT-JPEG)
        --grab-latest=grab-latest
        --pclk-invert=sensor_.pclk-invert
        --vsync-invert=sensor_.vsync-invert
        --href-invert=sensor_.href-invert
        --byte-swap=(sensor_.byte-swap format)
        --byte-stride=(sensor_.byte-stride format)

  /** Underlying $Sensor driver instance. */
  sensor -> Sensor:
    if closed_: throw "CLOSED"
    return sensor_

  /** Current configured $FrameSize. */
  frame-size -> FrameSize:
    return frame-size_

  /** Current configured `PIXEL-FORMAT-*`. */
  format -> int:
    return format_

  /** Cumulative dropped frames reported by the underlying DVP engine. */
  dropped-frames -> int:
    if closed_: throw "CLOSED"
    if not dvp_: return 0
    return dvp_.dropped-frames

  /** Starts DVP frame acquisition. */
  start -> none:
    state-mutex_.do:
      start-locked_

  start-locked_ -> none:
    if closed_: throw "CLOSED"
    if running_: return
    port := dvp_
    if not port: throw "INVALID_STATE"
    port.start
    running_ = true
    needs-warmup_ = true

  /** Stops DVP frame acquisition and frees transient internal DMA buffers. */
  stop -> none:
    state-mutex_.do:
      stop-locked_

  stop-locked_ -> none:
    if closed_: throw "CLOSED"
    if not running_: return
    running_ = false
    port := dvp_
    if port: port.stop

  /**
  Leases the next captured $Frame cleanly to $block without copying the frame
    payload.

  Callers must NOT escape `frame` or `frame.bytes` beyond the dynamic extent of
    $block; `frame.bytes` is neutered to length `0` when $block exits.
  Throws `"INVALID_STATE"` if $start has not been called, if invoked
    re-entrantly from within an active $capture block, or if $stop interrupts
    the wait; throws `"CLOSED"` if $close has been called.
  */
  capture [block] -> any:
    if capture-task_ == Task.current: throw "INVALID_STATE"
    capture-mutex_.do:
      if closed_: throw "CLOSED"
      capture-task_ = Task.current
      try:
        return capture-locked_ block
      finally:
        capture-task_ = null
    unreachable

  capture-locked_ [block] -> any:
    port/dvp.Port? := null
    warmup := 0
    state-mutex_.do:
      if closed_: throw "CLOSED"
      port = dvp_
      if not running_ or not port: throw "INVALID_STATE"
      if needs-warmup_:
        warmup = sensor_.warmup-frames
    if warmup > 0:
      warmup.repeat:
        port.read-frame: | _ _ | null
      state-mutex_.do:
        if not closed_ and port == dvp_:
          needs-warmup_ = false
    return port.read-frame: | bytes timestamp-us |
      block.call (Frame bytes frame-size_.width frame-size_.height format_ timestamp-us)

  /**
  Captures and returns a standalone heap-owned `ByteArray` copy of a single
    frame.

  If streaming is already started, copies the next frame from the live stream.
    If stopped, transiently starts DVP, discards sensor warm-up frames, copies
    the frame, and stops DVP again so internal DMA RAM is released while idle.
  */
  take-picture -> ByteArray:
    if capture-task_ == Task.current: throw "INVALID_STATE"
    capture-mutex_.do:
      if closed_: throw "CLOSED"
      transient := false
      state-mutex_.do:
        if closed_: throw "CLOSED"
        if not running_:
          start-locked_
          transient = true
      capture-task_ = Task.current
      try:
        return capture-locked_: | frame/Frame | frame.bytes.copy
      finally:
        capture-task_ = null
        if transient:
          critical-do --no-respect-deadline:
            state-mutex_.do:
              if not closed_:
                stop-locked_
    unreachable

  /**
  Reconfigures resolution, format, or buffer layout cleanly while pausing DVP.

  Validates parameters before closing the active $dvp.Port and performs a
    best-effort rollback to the previous configuration if reconfiguration fails.
  */
  reconfigure
      --frame-size/FrameSize=frame-size_
      --format/int=format_
      --jpeg-quality/int=jpeg-quality_
      --buffer-size/int?=null
      --buffer-count/int=buffer-count_
      --grab-latest/bool=grab-latest_ -> none:
    if capture-task_ == Task.current: throw "INVALID_STATE"
    if closed_: throw "CLOSED"
    validate-params_ frame-size format jpeg-quality buffer-count buffer-size
    if sensor_ == null or sensor_ is Ov2640:
      Ov2640.validate-config --frame-size=frame-size --format=format --jpeg-quality=jpeg-quality

    next-custom-buffer-size/int? := null
    if buffer-size != null:
      next-custom-buffer-size = buffer-size
    else if format == format_ and (same-frame-size_ frame-size frame-size_):
      next-custom-buffer-size = custom-buffer-size_

    capture-mutex_.do:
      if closed_: throw "CLOSED"
      was-running := false
      state-mutex_.do:
        if closed_: throw "CLOSED"
        was-running = running_
        running_ = false
        if dvp_:
          dvp_.close
          dvp_ = null

      new-port/dvp.Port? := null
      succeeded := false
      try:
        sensor_.configure --frame-size=frame-size --format=format --jpeg-quality=jpeg-quality
        state-mutex_.do:
          if closed_: throw "CLOSED"
          new-port = create-dvp-port_ frame-size format jpeg-quality buffer-count next-custom-buffer-size grab-latest
          if closed_:
            catch: new-port.close
            new-port = null
            throw "CLOSED"
          dvp_ = new-port
          frame-size_ = frame-size
          format_ = format
          jpeg-quality_ = jpeg-quality
          buffer-count_ = buffer-count
          custom-buffer-size_ = next-custom-buffer-size
          grab-latest_ = grab-latest
          needs-warmup_ = true
          if was-running:
            start-locked_
          succeeded = true
      finally:
        critical-do --no-respect-deadline:
          if closed_:
            if new-port and new-port != dvp_:
              catch: new-port.close
          else if not succeeded:
            state-mutex_.do:
              if not closed_:
                if new-port and new-port != dvp_:
                  catch: new-port.close
                if dvp_:
                  catch: dvp_.close
                  dvp_ = null
                running_ = false
                catch:
                  sensor_.configure --frame-size=frame-size_ --format=format_ --jpeg-quality=jpeg-quality_
                  rollback-port := create-dvp-port_ frame-size_ format_ jpeg-quality_ buffer-count_ custom-buffer-size_ grab-latest_
                  if closed_:
                    catch: rollback-port.close
                  else:
                    dvp_ = rollback-port
                    if was-running:
                      start-locked_

  /** Sets the optional onboard flash LED GPIO level (`0` or `1`). */
  set-flash-led enable/bool -> none:
    if closed_: throw "CLOSED"
    if not flash-pin_: throw "UNSUPPORTED"
    flash-pin_.set (enable ? 1 : 0)

  /** Closes the camera and releases all owned GPIOs, PWM channels, I2C, and DVP. */
  close -> none:
    if closed_: return
    critical-do --no-respect-deadline:
      if closed_: return
      closed_ = true
      running_ = false
      remove-finalizer this
      if dvp_:
        dvp_.close
        dvp_ = null
      if i2c-device_:
        i2c-device_.close
        i2c-device_ = null
      if i2c-bus_ and owns-i2c_:
        i2c-bus_.close
        i2c-bus_ = null
      if xclk-channel_:
        xclk-channel_.close
        xclk-channel_ = null
      if xclk-pwm_:
        xclk-pwm_.close
        xclk-pwm_ = null
      if flash-pin_:
        flash-pin_.close
        flash-pin_ = null
      if reset-pin_:
        reset-pin_.close
        reset-pin_ = null
      if pwdn-pin_:
        pwdn-pin_.close
        pwdn-pin_ = null
