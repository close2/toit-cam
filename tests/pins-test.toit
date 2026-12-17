// Copyright (C) 2026 Toit contributors. All rights reserved.
// Use of this source code is governed by a Zero-Clause BSD license that can be
// found in the TESTS_LICENSE file.

import expect show *
import system

import esp32-cam.pins show PinConfig
import esp32-cam.sensor show *

main:
  test-presets
  test-validation
  test-architecture-validation
  test-immutability
  test-frame-sizes
  print "pins-test passed."

test-immutability -> none:
  raw-data := [1, 2, 3, 4, 5, 6, 7, 8]
  cfg := PinConfig --data=raw-data --pclk=9 --vsync=10 --href=11 --siod=12 --sioc=13
  raw-data[0] = 42
  expect-equals 1 cfg.data[0]
  returned := cfg.data
  returned[0] = 99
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

test-architecture-validation -> none:
  PinConfig.AI-THINKER.validate-for-architecture system.ARCHITECTURE-ESP32
  PinConfig.XIAO-ESP32S3.validate-for-architecture system.ARCHITECTURE-ESP32S3
  PinConfig.ESP32S3-EYE.validate-for-architecture system.ARCHITECTURE-ESP32S3

  // ESP32 SPI flash pins (6..11) throw PERMISSION_DENIED.
  esp32-flash := PinConfig --data=[6, 18, 19, 21, 36, 39, 34, 35] --pclk=22 --vsync=25 --href=23 --siod=26 --sioc=27
  expect-throw "PERMISSION_DENIED": esp32-flash.validate-for-architecture system.ARCHITECTURE-ESP32

  // ESP32 non-existent pin 20 and input-only pin 34 as output throw INVALID_ARGUMENT.
  esp32-bad-gpio := PinConfig --data=[5, 18, 19, 20, 36, 39, 34, 35] --pclk=22 --vsync=25 --href=23 --siod=26 --sioc=27
  expect-throw "INVALID_ARGUMENT": esp32-bad-gpio.validate-for-architecture system.ARCHITECTURE-ESP32

  esp32-input-only-out := PinConfig --data=[5, 18, 19, 21, 36, 39, 13, 35] --pclk=22 --vsync=25 --href=23 --xclk=34 --siod=26 --sioc=27
  expect-throw "INVALID_ARGUMENT": esp32-input-only-out.validate-for-architecture system.ARCHITECTURE-ESP32

  // ESP32-S3 SPI flash/PSRAM pins (26..32) throw PERMISSION_DENIED; 22..25 throw INVALID_ARGUMENT.
  s3-flash := PinConfig --data=[15, 17, 18, 16, 14, 12, 11, 26] --pclk=13 --vsync=38 --href=47 --xclk=10 --siod=40 --sioc=39
  expect-throw "PERMISSION_DENIED": s3-flash.validate-for-architecture system.ARCHITECTURE-ESP32S3
  s3-bad-gpio := PinConfig --data=[15, 17, 18, 16, 14, 12, 11, 48] --pclk=13 --vsync=38 --href=47 --xclk=22 --siod=40 --sioc=39
  expect-throw "INVALID_ARGUMENT": s3-bad-gpio.validate-for-architecture system.ARCHITECTURE-ESP32S3

test-frame-sizes -> none:
  expect-equals (640 * 480 * 2) (FRAMESIZE-VGA.default-buffer-size PIXEL-FORMAT-RGB565)
  expect-equals (640 * 480) (FRAMESIZE-VGA.default-buffer-size PIXEL-FORMAT-GRAYSCALE)
  jpeg-vga := FRAMESIZE-VGA.default-buffer-size PIXEL-FORMAT-JPEG
  expect jpeg-vga >= (640 * 480 / 5)
  expect-equals 0 (jpeg-vga & 63)
  expect-equals "VGA (640x480)" "$FRAMESIZE-VGA"
