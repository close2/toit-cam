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

expect-preset cfg/PinConfig
    --data/List
    --pclk/int
    --vsync/int
    --href/int
    --xclk/int?
    --siod/int
    --sioc/int
    --pwdn/int?=null
    --reset/int?=null
    --flash-led/int?=null -> none:
  expect-equals data cfg.data
  expect-equals pclk cfg.pclk
  expect-equals vsync cfg.vsync
  expect-equals href cfg.href
  expect-equals xclk cfg.xclk
  expect-equals siod cfg.siod
  expect-equals sioc cfg.sioc
  expect-equals pwdn cfg.pwdn
  expect-equals reset cfg.reset
  expect-equals flash-led cfg.flash-led

test-presets -> none:
  expect-preset PinConfig.AI-THINKER
      --data=[5, 18, 19, 21, 36, 39, 34, 35]
      --pclk=22
      --vsync=25
      --href=23
      --xclk=0
      --siod=26
      --sioc=27
      --pwdn=32
      --reset=null
      --flash-led=4
  expect-preset PinConfig.WROVER-KIT
      --data=[4, 5, 18, 19, 36, 39, 34, 35]
      --pclk=22
      --vsync=25
      --href=23
      --xclk=21
      --siod=26
      --sioc=27
  expect-preset PinConfig.ESP-EYE
      --data=[34, 13, 14, 35, 39, 38, 37, 36]
      --pclk=25
      --vsync=5
      --href=27
      --xclk=4
      --siod=18
      --sioc=23
  expect-preset PinConfig.M5STACK-PSRAM
      --data=[32, 35, 34, 5, 39, 18, 36, 19]
      --pclk=21
      --vsync=22
      --href=26
      --xclk=27
      --siod=25
      --sioc=23
      --reset=15
  expect-preset PinConfig.M5STACK-WIDE
      --data=[32, 35, 34, 5, 39, 18, 36, 19]
      --pclk=21
      --vsync=25
      --href=26
      --xclk=27
      --siod=22
      --sioc=23
      --reset=15
  expect-preset PinConfig.XIAO-ESP32S3
      --data=[15, 17, 18, 16, 14, 12, 11, 48]
      --pclk=13
      --vsync=38
      --href=47
      --xclk=10
      --siod=40
      --sioc=39
  expect-preset PinConfig.ESP32S3-EYE
      --data=[11, 9, 8, 10, 12, 18, 17, 16]
      --pclk=13
      --vsync=6
      --href=7
      --xclk=15
      --siod=4
      --sioc=5
  expect-preset PinConfig.FREENOVE-ESP32S3
      --data=[11, 9, 8, 10, 12, 18, 17, 16]
      --pclk=13
      --vsync=6
      --href=7
      --xclk=15
      --siod=4
      --sioc=5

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
  // All ESP32 and ESP32-S3 board presets must pass strict architecture validation.
  PinConfig.AI-THINKER.validate-for-architecture system.ARCHITECTURE-ESP32
  PinConfig.WROVER-KIT.validate-for-architecture system.ARCHITECTURE-ESP32
  PinConfig.ESP-EYE.validate-for-architecture system.ARCHITECTURE-ESP32
  PinConfig.M5STACK-PSRAM.validate-for-architecture system.ARCHITECTURE-ESP32
  PinConfig.M5STACK-WIDE.validate-for-architecture system.ARCHITECTURE-ESP32
  PinConfig.XIAO-ESP32S3.validate-for-architecture system.ARCHITECTURE-ESP32S3
  PinConfig.ESP32S3-EYE.validate-for-architecture system.ARCHITECTURE-ESP32S3
  PinConfig.FREENOVE-ESP32S3.validate-for-architecture system.ARCHITECTURE-ESP32S3

  // ESP32 SPI flash pins (6..11) throw PERMISSION_DENIED.
  esp32-flash := PinConfig --data=[6, 18, 19, 21, 36, 39, 34, 35] --pclk=22 --vsync=25 --href=23 --siod=26 --sioc=27
  expect-throw "PERMISSION_DENIED": esp32-flash.validate-for-architecture system.ARCHITECTURE-ESP32

  // ESP32 PSRAM pins (16..17) throw PERMISSION_DENIED unless --allow-psram-pins=true.
  esp32-psram := PinConfig --data=[16, 18, 19, 21, 36, 39, 34, 35] --pclk=22 --vsync=25 --href=23 --siod=26 --sioc=27
  expect-throw "PERMISSION_DENIED": esp32-psram.validate-for-architecture system.ARCHITECTURE-ESP32
  esp32-psram.validate-for-architecture system.ARCHITECTURE-ESP32 --allow-psram-pins=true

  // ESP32 non-existent pin 20 and input-only pin 34 as output throw INVALID_ARGUMENT.
  esp32-bad-gpio := PinConfig --data=[5, 18, 19, 20, 36, 39, 34, 35] --pclk=22 --vsync=25 --href=23 --siod=26 --sioc=27
  expect-throw "INVALID_ARGUMENT": esp32-bad-gpio.validate-for-architecture system.ARCHITECTURE-ESP32

  esp32-input-only-out := PinConfig --data=[5, 18, 19, 21, 36, 39, 13, 35] --pclk=22 --vsync=25 --href=23 --xclk=34 --siod=26 --sioc=27
  expect-throw "INVALID_ARGUMENT": esp32-input-only-out.validate-for-architecture system.ARCHITECTURE-ESP32

  // ESP32-S3 SPI flash pins (26..32) and octal PSRAM pins (33..37) throw PERMISSION_DENIED; 22..25 throw INVALID_ARGUMENT.
  s3-flash := PinConfig --data=[15, 17, 18, 16, 14, 12, 11, 26] --pclk=13 --vsync=38 --href=47 --xclk=10 --siod=40 --sioc=39
  expect-throw "PERMISSION_DENIED": s3-flash.validate-for-architecture system.ARCHITECTURE-ESP32S3
  s3-psram := PinConfig --data=[15, 17, 18, 16, 14, 12, 11, 33] --pclk=13 --vsync=38 --href=47 --xclk=10 --siod=40 --sioc=39
  expect-throw "PERMISSION_DENIED": s3-psram.validate-for-architecture system.ARCHITECTURE-ESP32S3
  s3-psram.validate-for-architecture system.ARCHITECTURE-ESP32S3 --allow-psram-pins=true
  s3-bad-gpio := PinConfig --data=[15, 17, 18, 16, 14, 12, 11, 48] --pclk=13 --vsync=38 --href=47 --xclk=22 --siod=40 --sioc=39
  expect-throw "INVALID_ARGUMENT": s3-bad-gpio.validate-for-architecture system.ARCHITECTURE-ESP32S3

test-frame-sizes -> none:
  expect-equals (640 * 480 * 2) (FRAMESIZE-VGA.default-buffer-size PIXEL-FORMAT-RGB565)
  expect-equals (640 * 480) (FRAMESIZE-VGA.default-buffer-size PIXEL-FORMAT-GRAYSCALE)
  jpeg-vga := FRAMESIZE-VGA.default-buffer-size PIXEL-FORMAT-JPEG
  expect jpeg-vga >= (640 * 480 / 5)
  expect-equals 0 (jpeg-vga & 63)
  expect-equals "VGA (640x480)" "$FRAMESIZE-VGA"
