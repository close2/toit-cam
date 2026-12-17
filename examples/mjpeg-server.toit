// Copyright (C) 2026 Toit contributors. All rights reserved.
// Use of this source code is governed by a Zero-Clause BSD license that can be
// found in the EXAMPLES_LICENSE file.

/**
Zero-copy HTTP `multipart/x-mixed-replace` MJPEG streaming server over standard
Toit `net` TCP sockets.

Open `http://<device-ip>:8080/` in a browser or video player to view the live
stream. Uses $Camera.capture so each JPEG frame is written directly out of the
native DMA buffer without an extra heap copy.
*/

import net

import esp32-cam show *

PORT ::= 8080
BOUNDARY ::= "frame"
MAX-REQUEST-BYTES ::= 4096
IO-TIMEOUT-MS ::= 5_000

active-stream/bool := false

main:
  camera := Camera
      --pins=PinConfig.AI-THINKER
      --frame-size=FRAMESIZE-VGA
      --format=PIXEL-FORMAT-JPEG
      --jpeg-quality=12
      --buffer-count=2
      --grab-latest=true
  try:
    camera.start
    network := net.open
    try:
      server := network.tcp-listen PORT
      try:
        print "MJPEG stream listening on http://$network.address:$PORT/"
        while socket := server.accept:
          client := socket
          task::
            catch --trace:
              serve-client client camera
      finally:
        server.close
    finally:
      network.close
  finally:
    camera.close

read-request-path reader/any -> string?:
  request-buf := ""
  with-timeout --ms=IO-TIMEOUT-MS:
    while request-buf.size < MAX-REQUEST-BYTES:
      chunk := reader.read
      if not chunk: break
      request-buf += chunk.to-string-non-throwing
      if (request-buf.index-of "\r\n\r\n") >= 0 or (request-buf.index-of "\n\n") >= 0:
        break
  line-end := request-buf.index-of "\n"
  if line-end < 0: return null
  if (request-buf.index-of "\r\n\r\n") < 0 and (request-buf.index-of "\n\n") < 0:
    return null
  first-line := request-buf[..line-end].trim
  parts := first-line.split " "
  if parts.size < 2: return null
  if parts[0] != "GET": return null
  return parts[1]

serve-client socket/any camera/Camera -> none:
  claimed-stream := false
  try:
    socket.no-delay = true
    socket.keep-alive = true

    path := read-request-path socket.in
    out := socket.out
    if not path or path != "/":
      with-timeout --ms=IO-TIMEOUT-MS:
        out.write "HTTP/1.1 404 Not Found\r\nContent-Length: 9\r\nConnection: close\r\n\r\nNot Found" --flush=true
      return

    if active-stream:
      with-timeout --ms=IO-TIMEOUT-MS:
        out.write "HTTP/1.1 503 Service Unavailable\r\nContent-Length: 4\r\nConnection: close\r\n\r\nBusy" --flush=true
      return

    active-stream = true
    claimed-stream = true

    with-timeout --ms=IO-TIMEOUT-MS:
      out.write "HTTP/1.1 200 OK\r\n"
      out.write "Content-Type: multipart/x-mixed-replace; boundary=$BOUNDARY\r\n"
      out.write "Cache-Control: no-cache\r\n"
      out.write "Connection: close\r\n\r\n"

    frames := 0
    window-start := Time.monotonic-us
    while true:
      camera.capture: | frame/Frame |
        with-timeout --ms=IO-TIMEOUT-MS:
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
    critical-do --no-respect-deadline:
      if claimed-stream:
        active-stream = false
      socket.close
