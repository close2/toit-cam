// Copyright (C) 2026 Toit contributors. All rights reserved.
// Use of this source code is governed by a Zero-Clause BSD license that can be
// found in the TESTS_LICENSE file.

import expect show *
import esp32-cam show *

class MockSensor implements Sensor:
  configure-calls/int := 0
  init-calls/int := 0

  name -> string: return "MOCK"
  i2c-address -> int: return 0x30
  init -> none: init-calls++
  configure --frame-size/FrameSize --format/int --jpeg-quality/int -> none:
    configure-calls++
  pclk-invert -> bool: return false
  vsync-invert -> bool: return false
  href-invert -> bool: return false
  byte-swap format/int -> bool: return false
  byte-stride format/int -> int: return format == PIXEL-FORMAT-GRAYSCALE ? 2 : 1
  warmup-frames -> int: return 1
  set-jpeg-quality quality/int -> none:
  set-vertical-flip enable/bool -> none:
  set-horizontal-mirror enable/bool -> none:
  set-colorbar enable/bool -> none:
  set-brightness level/int -> none:
  set-contrast level/int -> none:
  set-saturation level/int -> none:
  set-auto-exposure enable/bool -> none:
  set-auto-gain enable/bool -> none:
  set-auto-white-balance enable/bool -> none:

main:
  test-frame
  test-camera-validation
  print "camera-test passed."

test-frame -> none:
  payload := #[1, 2, 3, 4]
  frame := Frame payload 320 240 PIXEL-FORMAT-JPEG 123_456
  expect-equals payload frame.bytes
  expect-equals 320 frame.width
  expect-equals 240 frame.height
  expect-equals PIXEL-FORMAT-JPEG frame.format
  expect-equals 123_456 frame.timestamp-us

test-camera-validation -> none:
  // Host-safe custom pins with xclk=null so host validation is exercised first.
  pins := PinConfig --data=[5, 18, 19, 21, 36, 39, 34, 35] --pclk=22 --vsync=25 --href=23 --siod=26 --sioc=27

  expect-throw "INVALID_ARGUMENT":
    Camera --pins=pins --xclk-frequency=0 --sensor=MockSensor
  expect-throw "INVALID_ARGUMENT":
    Camera --pins=pins --xclk-frequency=-100 --sensor=MockSensor
  expect-throw "INVALID_ARGUMENT":
    Camera --pins=pins --xclk-frequency=40_000_001 --sensor=MockSensor
  expect-throw "INVALID_ARGUMENT":
    Camera --pins=pins --format=99 --sensor=MockSensor
  expect-throw "INVALID_ARGUMENT":
    Camera --pins=pins --jpeg-quality=-1 --sensor=MockSensor
  expect-throw "INVALID_ARGUMENT":
    Camera --pins=pins --jpeg-quality=64 --sensor=MockSensor
  expect-throw "INVALID_ARGUMENT":
    Camera --pins=pins --buffer-count=0 --sensor=MockSensor
  expect-throw "INVALID_ARGUMENT":
    Camera --pins=pins --buffer-count=4 --sensor=MockSensor
  expect-throw "INVALID_ARGUMENT":
    Camera --pins=pins --buffer-size=8 --sensor=MockSensor
  expect-throw "INVALID_ARGUMENT":
    Camera --pins=pins --frame-size=FRAMESIZE-QVGA --format=PIXEL-FORMAT-RGB565 --buffer-size=1024 --sensor=MockSensor
  expect-throw "INVALID_ARGUMENT":
    Camera --pins=pins --frame-size=(FrameSize 322 240 "BAD-ALIGN") --sensor=MockSensor
  expect-throw "INVALID_ARGUMENT":
    Camera --pins=pins --frame-size=(FrameSize 800 800 "TOO-WIDE" --aspect-ratio=99)

  // Valid raw buffer-size and 40 MHz XCLK pass validation before hitting host DVP primitive.
  mock-raw := MockSensor
  expect-throw "PRIMITIVE_LOOKUP_FAILED":
    Camera --pins=pins --xclk-frequency=40_000_000 --frame-size=FRAMESIZE-QVGA --format=PIXEL-FORMAT-RGB565 --buffer-size=(320 * 240 * 2) --sensor=mock-raw
  expect-equals 1 mock-raw.init-calls

  // Valid arguments pass Toit validation and invoke sensor.init + sensor.configure
  // before hitting host PRIMITIVE_LOOKUP_FAILED on dvp.Port.
  mock := MockSensor
  expect-throw "PRIMITIVE_LOOKUP_FAILED":
    Camera --pins=pins --sensor=mock
  expect-equals 1 mock.init-calls
  expect-equals 1 mock.configure-calls
