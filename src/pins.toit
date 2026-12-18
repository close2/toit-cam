// Copyright (C) 2026 Toit contributors. All rights reserved.
// Use of this source code is governed by an MIT-style license that can be
// found in the LICENSE file.

import system

/**
Immutable GPIO pin mapping and validation for parallel DVP ESP32 camera boards.
*/
class PinConfig:
  static MAX-GPIO-NUM_ ::= 48

  data_/List ::= ?

  /** Returns a defensive copy of parallel data lines `[D0..D7]` (`Y2..Y9`). */
  data -> List:
    return data_.copy

  /** Pixel clock input GPIO. */
  pclk/int ::= ?

  /** Vertical sync input GPIO. */
  vsync/int ::= ?

  /** Horizontal reference / data enable input GPIO. */
  href/int ::= ?

  /** Optional camera master clock output GPIO driven by PWM (`null` if external). */
  xclk/int? ::= ?

  /** SCCB / I2C SDA GPIO. */
  siod/int ::= ?

  /** SCCB / I2C SCL GPIO. */
  sioc/int ::= ?

  /** Optional active-high power-down control GPIO. */
  pwdn/int? ::= ?

  /** Optional active-low hardware reset GPIO. */
  reset/int? ::= ?

  /** Optional onboard flash LED GPIO. */
  flash-led/int? ::= ?

  /**
  Constructs an architecture-neutral camera pin configuration after validating
    pin count, GPIO bounds, and uniqueness across all signals.
  */
  constructor
      --data/List
      --.pclk/int
      --.vsync/int
      --.href/int
      --.xclk/int?=null
      --.siod/int
      --.sioc/int
      --.pwdn/int?=null
      --.reset/int?=null
      --.flash-led/int?=null:
    data_ = data.copy
    validate_

  validate_ -> none:
    if data_.size != 8: throw "INVALID_ARGUMENT"
    seen := {}
    data_.do: | pin |
      if pin is not int: throw "INVALID_ARGUMENT"
      check-pin-basic_ (pin as int) seen
    check-pin-basic_ pclk seen
    check-pin-basic_ vsync seen
    check-pin-basic_ href seen
    if xclk != null: check-pin-basic_ xclk seen
    check-pin-basic_ siod seen
    check-pin-basic_ sioc seen
    if pwdn != null: check-pin-basic_ pwdn seen
    if reset != null: check-pin-basic_ reset seen
    if flash-led != null: check-pin-basic_ flash-led seen

  static check-pin-basic_ pin/int seen/Set -> none:
    if not 0 <= pin <= MAX-GPIO-NUM_: throw "INVALID_ARGUMENT"
    if seen.contains pin: throw "INVALID_ARGUMENT"
    seen.add pin

  /**
  Validates this pin mapping against $arch (for example
    $system.ARCHITECTURE-ESP32 or $system.ARCHITECTURE-ESP32S3).

  Throws `"PERMISSION_DENIED"` when a mapped GPIO touches SPI flash pins
    (`6..11` on ESP32, `26..32` on ESP32-S3) or, unless $allow-psram-pins is
    true, PSRAM pins (`16..17` on ESP32, octal PSRAM `33..37` on ESP32-S3).
  Throws `"INVALID_ARGUMENT"` for non-existent pins or output roles assigned to
    input-only GPIOs (`34..39` on ESP32).
  */
  validate-for-architecture arch/string --allow-psram-pins/bool=false -> none:
    data_.do: | pin | check-arch-pin_ (pin as int) arch --output=false --allow-psram-pins=allow-psram-pins
    check-arch-pin_ pclk arch --output=false --allow-psram-pins=allow-psram-pins
    check-arch-pin_ vsync arch --output=false --allow-psram-pins=allow-psram-pins
    check-arch-pin_ href arch --output=false --allow-psram-pins=allow-psram-pins
    if xclk != null: check-arch-pin_ xclk arch --output=true --allow-psram-pins=allow-psram-pins
    check-arch-pin_ siod arch --output=true --allow-psram-pins=allow-psram-pins
    check-arch-pin_ sioc arch --output=true --allow-psram-pins=allow-psram-pins
    if pwdn != null: check-arch-pin_ pwdn arch --output=true --allow-psram-pins=allow-psram-pins
    if reset != null: check-arch-pin_ reset arch --output=true --allow-psram-pins=allow-psram-pins
    if flash-led != null: check-arch-pin_ flash-led arch --output=true --allow-psram-pins=allow-psram-pins

  static check-arch-pin_ pin/int arch/string --output/bool --allow-psram-pins/bool -> none:
    if arch == system.ARCHITECTURE-ESP32:
      if 6 <= pin <= 11: throw "PERMISSION_DENIED"
      if not allow-psram-pins and (16 <= pin <= 17): throw "PERMISSION_DENIED"
      if pin > 39 or pin == 20 or pin == 24 or (28 <= pin <= 31):
        throw "INVALID_ARGUMENT"
      if output and (34 <= pin <= 39):
        throw "INVALID_ARGUMENT"
    else if arch == system.ARCHITECTURE-ESP32S3:
      if 26 <= pin <= 32: throw "PERMISSION_DENIED"
      if not allow-psram-pins and (33 <= pin <= 37): throw "PERMISSION_DENIED"
      if 22 <= pin <= 25:
        throw "INVALID_ARGUMENT"

  /** AI-Thinker ESP32-CAM (OV2640 + PSRAM + microSD + flash LED on GPIO 4). */
  static AI-THINKER ::= PinConfig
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

  /** Espressif ESP-WROVER-KIT v4.1 camera header. */
  static WROVER-KIT ::= PinConfig
      --data=[4, 5, 18, 19, 36, 39, 34, 35]
      --pclk=22
      --vsync=25
      --href=23
      --xclk=21
      --siod=26
      --sioc=27

  /** Espressif ESP-EYE. */
  static ESP-EYE ::= PinConfig
      --data=[34, 13, 14, 35, 39, 38, 37, 36]
      --pclk=25
      --vsync=5
      --href=27
      --xclk=4
      --siod=18
      --sioc=23

  /** M5Stack Camera with PSRAM. */
  static M5STACK-PSRAM ::= PinConfig
      --data=[32, 35, 34, 5, 39, 18, 36, 19]
      --pclk=21
      --vsync=22
      --href=26
      --xclk=27
      --siod=25
      --sioc=23
      --reset=15

  /** M5Stack Camera Wide (FISHEYE / M5CameraB). */
  static M5STACK-WIDE ::= PinConfig
      --data=[32, 35, 34, 5, 39, 18, 36, 19]
      --pclk=21
      --vsync=25
      --href=26
      --xclk=27
      --siod=22
      --sioc=23
      --reset=15

  /** Seeed Studio XIAO ESP32S3 Sense. */
  static XIAO-ESP32S3 ::= PinConfig
      --data=[15, 17, 18, 16, 14, 12, 11, 48]
      --pclk=13
      --vsync=38
      --href=47
      --xclk=10
      --siod=40
      --sioc=39

  /** Espressif ESP32-S3-EYE. */
  static ESP32S3-EYE ::= PinConfig
      --data=[11, 9, 8, 10, 12, 18, 17, 16]
      --pclk=13
      --vsync=6
      --href=7
      --xclk=15
      --siod=4
      --sioc=5

  /** Freenove ESP32-S3 WROOM CAM. */
  static FREENOVE-ESP32S3 ::= PinConfig
      --data=[11, 9, 8, 10, 12, 18, 17, 16]
      --pclk=13
      --vsync=6
      --href=7
      --xclk=15
      --siod=4
      --sioc=5
