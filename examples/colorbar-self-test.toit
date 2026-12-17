// Copyright (C) 2026 Toit contributors. All rights reserved.
// Use of this source code is governed by a Zero-Clause BSD license that can be
// found in the EXAMPLES_LICENSE file.

/**
Deterministic hardware self-test using the OV2640's internal color-bar test
pattern (no lens or lighting required).

Captures a QVGA `RGB565` frame and a VGA `JPEG` frame, verifying dimensions,
non-constant pixel variance across color bars, and `0xFF 0xD8`..`0xFF 0xD9` JPEG
framing.
*/

import esp32-cam show *

main:
  camera := Camera
      --pins=PinConfig.AI-THINKER
      --frame-size=FRAMESIZE-QVGA
      --format=PIXEL-FORMAT-RGB565
      --buffer-count=1
  try:
    camera.sensor.set-colorbar true

    rgb := camera.take-picture
    expected := FRAMESIZE-QVGA.width * FRAMESIZE-QVGA.height * 2
    if rgb.size != expected:
      throw "UNEXPECTED_RGB565_SIZE: $rgb.size != $expected"

    distinct-words := {}
    for x := 0; x < FRAMESIZE-QVGA.width; x += 8:
      idx := x * 2
      word := (rgb[idx] << 8) | rgb[idx + 1]
      distinct-words.add word
    if distinct-words.size < 4:
      throw "COLORBAR_PATTERN_INVALID: distinct=$distinct-words.size"
    print "RGB565 colorbar ok: $rgb.size bytes ($distinct-words.size bar colors)"

    camera.reconfigure
        --frame-size=FRAMESIZE-VGA
        --format=PIXEL-FORMAT-JPEG
        --jpeg-quality=12
        --buffer-count=2
    jpeg := camera.take-picture
    if jpeg.size < 100 or jpeg[0] != 0xff or jpeg[1] != 0xd8 or
        jpeg[jpeg.size - 2] != 0xff or jpeg[jpeg.size - 1] != 0xd9:
      throw "INVALID_JPEG_FRAME: size=$jpeg.size"
    print "JPEG colorbar ok: $jpeg.size bytes"
  finally:
    camera.close
