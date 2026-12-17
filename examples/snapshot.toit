// Copyright (C) 2026 Toit contributors. All rights reserved.
// Use of this source code is governed by a Zero-Clause BSD license that can be
// found in the EXAMPLES_LICENSE file.

/**
Captures a single JPEG still image with optional flash illumination.
*/

import esp32-cam show *

main:
  camera := Camera
      --pins=PinConfig.AI-THINKER
      --frame-size=FRAMESIZE-SVGA
      --format=PIXEL-FORMAT-JPEG
      --jpeg-quality=10
      --buffer-count=1
  try:
    camera.set-flash-led true
    sleep --ms=50
    jpeg := camera.take-picture
    print "Captured SVGA JPEG snapshot: $jpeg.size bytes"
  finally:
    catch: camera.set-flash-led false
    camera.close
