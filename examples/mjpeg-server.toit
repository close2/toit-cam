// Copyright (C) 2026 Toit contributors. All rights reserved.
// Use of this source code is governed by a Zero-Clause BSD license that can be
// found in the EXAMPLES_LICENSE file.

/**
Zero-copy HTTP `multipart/x-mixed-replace` MJPEG streaming server over standard
Toit `net` TCP sockets.

Open `http://<device-ip>:8080/` in a browser or video player to view the live
stream. Uses $Camera.capture so each JPEG frame is written directly out of the
native DMA buffer without an extra heap copy.

Security note: This example serves plain HTTP intended for trusted local LANs.
Set $AUTH-TOKEN to a non-empty secret string (and pass an
`Authorization: Bearer <token>` header or `/?token=<token>` query parameter)
when exposing the stream beyond a private test network.
*/

import net

import esp32-cam show *

PORT ::= 8080
BOUNDARY ::= "frame"
MAX-REQUEST-BYTES ::= 4096
IO-TIMEOUT-MS ::= 5_000
MAX-CONCURRENT-CLIENTS ::= 4

/** Optional bearer/query token required when non-null. */
AUTH-TOKEN/string? ::= null

active-stream/bool := false
active-clients/int := 0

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
        // WORKAROUND(toitlang/toit#3451): `accept` may return null on a spurious
        // wake-up (empty backlog), so null does not mean the listener was closed:
        // keep waiting. Once #3451 is in your SDK, revert to
        // `while socket := server.accept:` (see close2/toit-pending-changes).
        while true:
          socket := server.accept
          if not socket: continue
          client := socket
          if active-clients >= MAX-CONCURRENT-CLIENTS:
            catch:
              with-timeout --ms=1_000:
                client.out.write "HTTP/1.1 503 Service Unavailable\r\nContent-Length: 4\r\nConnection: close\r\n\r\nBusy" --flush=true
            catch: client.close
            continue
          active-clients++
          task::
            try:
              catch --trace:
                serve-client client camera
            finally:
              critical-do --no-respect-deadline:
                active-clients--
      finally:
        server.close
    finally:
      network.close
  finally:
    camera.close

class ParsedRequest_:
  path/string ::= ?
  authorized/bool ::= ?

  constructor .path .authorized:

read-request reader/any -> ParsedRequest_?:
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

  raw-target := parts[1]
  path := raw-target
  query := ""
  q-idx := raw-target.index-of "?"
  if q-idx >= 0:
    path = raw-target[..q-idx]
    query = raw-target[q-idx + 1..]

  authorized := true
  if AUTH-TOKEN != null:
    authorized = check-auth_ request-buf query AUTH-TOKEN
  return ParsedRequest_ path authorized

check-auth_ request-buf/string query/string token/string -> bool:
  if query == "token=$token" or (query.contains "token=$token&") or (query.ends-with "&token=$token"):
    return true
  lines := request-buf.split "\n"
  lines.do: | line/string |
    trimmed := line.trim
    if trimmed.size > 14 and trimmed[..14].to-ascii-lower == "authorization:":
      value := trimmed[14..].trim
      if value == "Bearer $token": return true
  return false

serve-client socket/any camera/Camera -> none:
  claimed-stream := false
  try:
    socket.no-delay = true
    socket.keep-alive = true

    req := read-request socket.in
    out := socket.out
    if not req:
      return
    if not req.authorized:
      with-timeout --ms=IO-TIMEOUT-MS:
        out.write "HTTP/1.1 401 Unauthorized\r\nContent-Length: 12\r\nConnection: close\r\n\r\nUnauthorized" --flush=true
      return
    if req.path != "/":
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
    capture-timeout := Duration --ms=IO-TIMEOUT-MS
    while true:
      camera.capture --timeout=capture-timeout: | frame/Frame |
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
      catch: socket.close
