// Copyright (C) 2026 Toit contributors. All rights reserved.
// Use of this source code is governed by a Zero-Clause BSD license that can be
// found in the LICENSE file.

/**
Zero-copy HTTP `multipart/x-mixed-replace` MJPEG streaming server over standard
Toit `net` TCP sockets.

Open `http://<device-ip>:8080/` in a browser or video player to view the live
stream. Uses $Camera.capture so each JPEG frame is written directly out of the
native DMA buffer without an extra heap copy.
*/

import net

import ..src.esp32_cam show *

PORT ::= 8080
BOUNDARY ::= "frame"

main:
  camera := Camera
      --pins=PinConfig.AI-THINKER
      --frame-size=FRAMESIZE-VGA
      --format=PIXEL-FORMAT-JPEG
      --jpeg-quality=12
      --fb-count=2
      --grab-latest=true
  camera.start
  network := net.open
  server := network.tcp-listen PORT
  print "MJPEG stream listening on http://$network.address:$PORT/"

  try:
    while socket := server.accept:
      catch --trace:
        serve-client socket camera
  finally:
    server.close
    camera.close

serve-client socket/any camera/Camera -> none:
  try:
    // Drain the initial HTTP request headers.
    socket.in.read
    out := socket.out
    out.write "HTTP/1.1 200 OK\r\n"
    out.write "Content-Type: multipart/x-mixed-replace; boundary=$BOUNDARY\r\n"
    out.write "Cache-Control: no-cache\r\n"
    out.write "Connection: close\r\n\r\n"

    frames := 0
    window-start := Time.monotonic-us
    while true:
      camera.capture: | frame/Frame |
        out.write "--$BOUNDARY\r\nContent-Type: image/jpeg\r\nContent-Length: $frame.bytes.size\r\n\r\n"
        out.write frame.bytes
        out.write "\r\n" --flush=true

      frames++
      elapsed := Time.monotonic-us - window-start
      if elapsed >= 5_000_000:
        fps := (frames * 1_000_000) / elapsed
        print "MJPEG: ~$fps fps (dropped=$camera.dropped-frames)"
        frames = 0
        window-start = Time.monotonic-us
  finally:
    socket.close
