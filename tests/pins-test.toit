// Copyright (C) 2026 Toit contributors. All rights reserved.
// Use of this source code is governed by a Zero-Clause BSD license that can be
// found in the TESTS_LICENSE file.

import expect show *

import esp32-cam.pins show PinConfig
import esp32-cam.sensor show *

main:
  test-presets
  test-validation
  test-immutability
  test-frame-sizes
  print "pins-test passed."

test-immutability -> none:
  raw-data := [1, 2, 3, 4, 5, 6, 7, 8]
  cfg := PinConfig --data=raw-data --pclk=9 --vsync=10 --href=11 --siod=12 --sioc=13
  raw-data[0] = 42
  expect-equals 1 cfg.data[0]

test-presets -> none:
  presets := [
    PinConfig.AI-THINKER,
    PinConfig.WROVER-KIT,
    PinConfig.ESP-EYE,
    PinConfig.M5STACK-PSRAM,
    PinConfig.M5STACK-WIDE,
    PinConfig.XIAO-ESP32S3,
    PinConfig.ESP32S3-EYE,
    PinConfig.FREENOVE-ESP32S3,
  ]
  presets.do: | cfg/PinConfig |
    expect-equals 8 cfg.data.size
    expect cfg.pclk >= 0
    expect cfg.vsync >= 0
    expect cfg.href >= 0

  expect-equals 4 PinConfig.AI-THINKER.flash-led
  expect-equals 32 PinConfig.AI-THINKER.pwdn
  expect-equals 10 PinConfig.XIAO-ESP32S3.xclk

test-validation -> none:
  // Wrong data pin count.
  expect-throw "INVALID_ARGUMENT":
    PinConfig --data=[1, 2, 3, 4, 5, 6, 7] --pclk=8 --vsync=9 --href=10 --siod=11 --sioc=12
  expect-throw "INVALID_ARGUMENT":
    PinConfig --data=[1, 2, 3, 4, 5, 6, 7, 8, 9] --pclk=10 --vsync=11 --href=12 --siod=13 --sioc=14

  // Duplicate inside data list.
  expect-throw "INVALID_ARGUMENT":
    PinConfig --data=[1, 2, 3, 4, 5, 6, 7, 7] --pclk=8 --vsync=9 --href=10 --siod=11 --sioc=12

  // Collision across data and control / LED lines.
  expect-throw "INVALID_ARGUMENT":
    PinConfig --data=[1, 2, 3, 4, 5, 6, 7, 8] --pclk=8 --vsync=9 --href=10 --siod=11 --sioc=12
  expect-throw "INVALID_ARGUMENT":
    PinConfig --data=[1, 2, 3, 4, 5, 6, 7, 8] --pclk=9 --vsync=10 --href=11 --siod=12 --sioc=13 --flash-led=12

  // Out-of-range GPIO numbers.
  expect-throw "INVALID_ARGUMENT":
    PinConfig --data=[1, 2, 3, 4, 5, 6, 7, -1] --pclk=9 --vsync=10 --href=11 --siod=12 --sioc=13
  expect-throw "INVALID_ARGUMENT":
    PinConfig --data=[1, 2, 3, 4, 5, 6, 7, 49] --pclk=9 --vsync=10 --href=11 --siod=12 --sioc=13

test-frame-sizes -> none:
  expect-equals (640 * 480 * 2) (FRAMESIZE-VGA.default-buffer-size PIXEL-FORMAT-RGB565)
  expect-equals (640 * 480) (FRAMESIZE-VGA.default-buffer-size PIXEL-FORMAT-GRAYSCALE)
  jpeg-vga := FRAMESIZE-VGA.default-buffer-size PIXEL-FORMAT-JPEG
  expect jpeg-vga >= (640 * 480 / 5)
  expect-equals 0 (jpeg-vga & 63)
  expect-equals "VGA (640x480)" "$FRAMESIZE-VGA"
