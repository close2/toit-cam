// Copyright (C) 2026 Toit contributors. All rights reserved.
// Use of this source code is governed by an MIT-style license that can be
// found in the LICENSE file.

/**
Pixel format constants, frame resolutions, and the abstract $Sensor interface
implemented by camera sensor drivers such as OV2640.
*/

/** Compressed JPEG pixel format (`0xFF 0xD8` .. `0xFF 0xD9`). */
PIXEL-FORMAT-JPEG ::= 0
/** Uncompressed 16-bit big-endian RGB565 pixel format (2 bytes per pixel). */
PIXEL-FORMAT-RGB565 ::= 1
/** Uncompressed 16-bit YUV422 pixel format (2 bytes per pixel). */
PIXEL-FORMAT-YUV422 ::= 2
/** Uncompressed 8-bit luminance-only grayscale pixel format (1 byte per pixel). */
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

/**
Immutable frame geometry descriptor specifying pixel dimensions and aspect ratio.
*/
class FrameSize:
  width/int ::= ?
  height/int ::= ?
  name/string ::= ?
  aspect-ratio/int ::= ?

  constructor .width .height .name --.aspect-ratio=ASPECT-RATIO-4X3:
    if width <= 0 or height <= 0: throw "INVALID_ARGUMENT"

  /** Returns the output byte count per pixel for uncompressed $format values. */
  bytes-per-pixel format/int -> int:
    if format == PIXEL-FORMAT-RGB565 or format == PIXEL-FORMAT-YUV422:
      return 2
    if format == PIXEL-FORMAT-GRAYSCALE:
      return 1
    throw "INVALID_ARGUMENT"

  /**
  Computes the default native capture buffer size for $format and $jpeg-quality.
  */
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

/**
Hardware abstraction implemented by camera sensor drivers (such as `Ov2640`).
*/
interface Sensor:
  name -> string
  i2c-address -> int

  /** Probes and initializes the sensor over SCCB. */
  init -> none
  /** Configures output resolution, pixel format, and JPEG quality. */
  configure --frame-size/FrameSize --format/int --jpeg-quality/int -> none

  /** Whether `PCLK` should be inverted by `esp32.dvp`. */
  pclk-invert -> bool
  /** Whether `VSYNC` should be inverted by `esp32.dvp`. */
  vsync-invert -> bool
  /** Whether `HREF` should be inverted by `esp32.dvp`. */
  href-invert -> bool
  /** Whether byte pairs should be swapped by `esp32.dvp` for $format. */
  byte-swap format/int -> bool
  /** Bus byte stride expected by `esp32.dvp` for $format (`1` or `2`). */
  byte-stride format/int -> int
  /** Number of initial frames to discard after starting capture or reconfiguring. */
  warmup-frames -> int

  /**
  Sets the sensor's JPEG quantization factor (`0..63`, lower is higher quality).

  When controlling a sensor through `Camera`, prefer `Camera.set-jpeg-quality` so
    the underlying DMA frame buffer size is adjusted automatically if needed.
  */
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
  /** Places the sensor into low-power standby when closing the camera. */
  power-down -> none
