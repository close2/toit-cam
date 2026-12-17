// Copyright (C) 2026 Toit contributors. All rights reserved.
// Use of this source code is governed by an MIT-style license that can be
// found in the LICENSE file.

/**
Pixel format constants, frame resolutions, and the abstract $Sensor interface
implemented by camera sensor drivers such as OV2640.
*/

PIXEL-FORMAT-JPEG ::= 0
PIXEL-FORMAT-RGB565 ::= 1
PIXEL-FORMAT-YUV422 ::= 2
PIXEL-FORMAT-GRAYSCALE ::= 3

ASPECT-RATIO-4X3 ::= 0
ASPECT-RATIO-3X2 ::= 1
ASPECT-RATIO-16X10 ::= 2
ASPECT-RATIO-5X3 ::= 3
ASPECT-RATIO-16X9 ::= 4
ASPECT-RATIO-21X9 ::= 5
ASPECT-RATIO-5X4 ::= 6
ASPECT-RATIO-1X1 ::= 7
ASPECT-RATIO-9X16 ::= 8

class FrameSize:
  width/int
  height/int
  name/string
  aspect-ratio/int

  constructor .width .height .name --.aspect-ratio=ASPECT-RATIO-4X3:
    if width <= 0 or height <= 0: throw "INVALID_ARGUMENT"

  bytes-per-pixel format/int -> int:
    if format == PIXEL-FORMAT-RGB565 or format == PIXEL-FORMAT-YUV422:
      return 2
    if format == PIXEL-FORMAT-GRAYSCALE:
      return 1
    throw "INVALID_ARGUMENT"

  default-buffer-size format/int --jpeg-quality/int=12 -> int:
    if format == PIXEL-FORMAT-JPEG:
      estimate := max 8192 ((width * height) / 5)
      if jpeg-quality < 8:
        estimate = max estimate ((width * height) / 3)
      return (estimate + 63) & ~63
    return width * height * (bytes-per-pixel format)

  stringify -> string:
    return "$name ($(width)x$height)"

FRAMESIZE-96X96 ::= FrameSize 96 96 "96X96" --aspect-ratio=ASPECT-RATIO-1X1
FRAMESIZE-QQVGA ::= FrameSize 160 120 "QQVGA" --aspect-ratio=ASPECT-RATIO-4X3
FRAMESIZE-QCIF ::= FrameSize 176 144 "QCIF" --aspect-ratio=ASPECT-RATIO-5X4
FRAMESIZE-HQVGA ::= FrameSize 240 176 "HQVGA" --aspect-ratio=ASPECT-RATIO-4X3
FRAMESIZE-240X240 ::= FrameSize 240 240 "240X240" --aspect-ratio=ASPECT-RATIO-1X1
FRAMESIZE-QVGA ::= FrameSize 320 240 "QVGA" --aspect-ratio=ASPECT-RATIO-4X3
FRAMESIZE-CIF ::= FrameSize 400 296 "CIF" --aspect-ratio=ASPECT-RATIO-4X3
FRAMESIZE-HVGA ::= FrameSize 480 320 "HVGA" --aspect-ratio=ASPECT-RATIO-3X2
FRAMESIZE-VGA ::= FrameSize 640 480 "VGA" --aspect-ratio=ASPECT-RATIO-4X3
FRAMESIZE-SVGA ::= FrameSize 800 600 "SVGA" --aspect-ratio=ASPECT-RATIO-4X3
FRAMESIZE-XGA ::= FrameSize 1024 768 "XGA" --aspect-ratio=ASPECT-RATIO-4X3
FRAMESIZE-HD ::= FrameSize 1280 720 "HD" --aspect-ratio=ASPECT-RATIO-16X9
FRAMESIZE-SXGA ::= FrameSize 1280 1024 "SXGA" --aspect-ratio=ASPECT-RATIO-5X4
FRAMESIZE-UXGA ::= FrameSize 1600 1200 "UXGA" --aspect-ratio=ASPECT-RATIO-4X3

interface Sensor:
  name -> string
  i2c-address -> int

  init -> none
  configure --frame-size/FrameSize --format/int --jpeg-quality/int -> none

  pclk-invert -> bool
  vsync-invert -> bool
  href-invert -> bool
  byte-swap format/int -> bool
  byte-stride format/int -> int
  warmup-frames -> int

  set-jpeg-quality quality/int -> none
  set-vertical-flip enable/bool -> none
  set-horizontal-mirror enable/bool -> none
  set-colorbar enable/bool -> none
  set-brightness level/int -> none
  set-contrast level/int -> none
  set-saturation level/int -> none
  set-auto-exposure enable/bool -> none
  set-auto-gain enable/bool -> none
  set-auto-white-balance enable/bool -> none
