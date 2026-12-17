// Copyright (C) 2026 Toit contributors. All rights reserved.
// Use of this source code is governed by a Zero-Clause BSD license that can be
// found in the TESTS_LICENSE file.

import expect show *
import monitor
import serial

import esp32-cam.sccb show SccbRegisters

class MockSccbDevice implements serial.Device:
  ops/List := []
  next-read/ByteArray := #[0x00]
  fail-writes/bool := false
  yield-on-io/bool := false

  registers -> serial.Registers:
    return SccbRegisters this

  read amount/int -> ByteArray:
    if yield-on-io: yield
    ops.add ["R", amount]
    if next-read.size >= amount:
      return next-read[0..amount].copy
    out := ByteArray amount
    out.replace 0 next-read
    return out

  write bytes/ByteArray -> none:
    if yield-on-io: yield
    if fail-writes: throw "BUS_ERROR"
    ops.add ["W", bytes.copy]

main:
  test-stop-separated-read
  test-bank-caching
  test-failed-bank-write
  test-concurrent-serialization
  test-concurrent-atomic-bank-and-widths
  test-16bit-addressing
  test-update-and-tables
  print "sccb-test passed."

test-stop-separated-read -> none:
  dev := MockSccbDevice
  dev.next-read = #[0x26]
  regs := SccbRegisters dev

  val := regs.read-u8 0x0a
  expect-equals 0x26 val
  // Must issue two completely separate transactions (write addr + STOP, then read).
  expect-equals 2 dev.ops.size
  expect-equals "W" dev.ops[0][0]
  expect-equals #[0x0a] dev.ops[0][1]
  expect-equals "R" dev.ops[1][0]
  expect-equals 1 dev.ops[1][1]

  dev.ops.clear
  regs.write-u8 0x12 0x80
  expect-equals 1 dev.ops.size
  expect-equals "W" dev.ops[0][0]
  expect-equals #[0x12, 0x80] dev.ops[0][1]

test-bank-caching -> none:
  dev := MockSccbDevice
  regs := SccbRegisters dev --bank-register=0xff

  expect-null regs.current-bank
  regs.select-bank 1
  expect-equals 1 regs.current-bank
  expect-equals 1 dev.ops.size
  expect-equals #[0xff, 0x01] dev.ops[0][1]

  // Repeating select-bank for the already-active bank writes nothing.
  regs.select-bank 1
  expect-equals 1 dev.ops.size

  // Writing 0xFF directly keeps bank cache synchronized.
  regs.write-u8 0xff 0x00
  expect-equals 0 regs.current-bank
  expect-equals 2 dev.ops.size
  regs.select-bank 0
  expect-equals 2 dev.ops.size

  // Invalidating clears cached bank so the next select writes again.
  regs.invalidate-bank
  expect-null regs.current-bank
  regs.select-bank 0
  expect-equals 3 dev.ops.size
  expect-equals #[0xff, 0x00] dev.ops[2][1]

  // Empty write-bytes payload must throw INVALID_ARGUMENT.
  expect-throw "INVALID_ARGUMENT": regs.write-bytes 0x12 #[]

  // Invalid bank arguments throw.
  expect-throw "INVALID_ARGUMENT": regs.select-bank 256
  expect-throw "INVALID_ARGUMENT": regs.write-bytes 0xff #[1, 2]  // Crosses 0x100 boundary.
  no-bank := SccbRegisters dev --no-banked
  expect-throw "INVALID_STATE": no-bank.select-bank 0

  // Multi-byte write covering bank-register (0xff) synchronizes current-bank.
  dev.ops.clear
  regs.write-bytes 0xfe #[0xaa, 0x01]
  expect-equals 1 regs.current-bank
  regs.select-bank 1
  expect-equals 1 dev.ops.size  // Bank 1 already cached.

test-failed-bank-write -> none:
  dev := MockSccbDevice
  regs := SccbRegisters dev --bank-register=0xff
  regs.select-bank 1
  expect-equals 1 regs.current-bank

  dev.fail-writes = true
  expect-throw "BUS_ERROR": regs.select-bank 0
  expect-null regs.current-bank

  dev.fail-writes = false
  regs.select-bank 1
  expect-equals 1 regs.current-bank

test-concurrent-serialization -> none:
  dev := MockSccbDevice
  dev.next-read = #[0xaa]
  dev.yield-on-io = true
  regs := SccbRegisters dev --bank-register=0xff

  latch-a := monitor.Latch
  latch-b := monitor.Latch
  task::
    try:
      5.repeat:
        regs.update-u8 0x12 --mask=0x0f --value=0x05
    finally:
      latch-a.set true
  task::
    try:
      5.repeat:
        regs.read-u8 0x0a
    finally:
      latch-b.set true
  latch-a.get
  latch-b.get

  // Verify every read-modify-write triplet [W addr, R 1, W addr+val] remained atomic.
  i := 0
  while i < dev.ops.size:
    expect-equals "W" dev.ops[i][0]
    addr-len := (dev.ops[i][1] as ByteArray).size
    expect-equals 1 addr-len
    reg := (dev.ops[i][1] as ByteArray)[0]
    expect-equals "R" dev.ops[i + 1][0]
    if reg == 0x12:
      expect-equals "W" dev.ops[i + 2][0]
      expect-equals 2 (dev.ops[i + 2][1] as ByteArray).size
      i += 3
    else:
      expect-equals 0x0a reg
      i += 2

test-concurrent-atomic-bank-and-widths -> none:
  dev := MockSccbDevice
  dev.next-read = #[0x55]
  dev.yield-on-io = true
  regs := SccbRegisters dev --bank-register=0xff

  latch-0 := monitor.Latch
  latch-1 := monitor.Latch
  task::
    try:
      5.repeat:
        regs.write-u8 0x10 0xaa --bank=0
        regs.read-u8 0x10 --bank=0
    finally:
      latch-0.set true
  task::
    try:
      5.repeat:
        regs.update-u8 0x20 --mask=0x0f --value=0x05 --bank=1
        regs.write-reg-value-pairs #[0x21, 0x77] --bank=1
    finally:
      latch-1.set true
  latch-0.get
  latch-1.get

  // Every bus access targeting 0x10 must occur while active bank == 0,
  // and 0x20/0x21 must occur while active bank == 1.
  active-bank := -1
  dev.ops.do: | op |
    if op[0] == "W":
      bytes := op[1] as ByteArray
      if bytes[0] == 0xff:
        active-bank = bytes[1]
      else if bytes[0] == 0x10:
        expect-equals 0 active-bank
      else if bytes[0] == 0x20 or bytes[0] == 0x21:
        expect-equals 1 active-bank

  // Width writer overrides allocate fresh buffers and never share state across yields.
  dev.ops.clear
  regs16 := SccbRegisters dev --reg-addr-width=2
  l1 := monitor.Latch
  l2 := monitor.Latch
  task::
    try:
      regs16.write-u16-be 0x3000 0x1234
      regs16.write-u16-le 0x3002 0x5678
    finally:
      l1.set true
  task::
    try:
      regs16.write-u32-be 0x3010 0x89abcdef
      regs16.write-32-le 0x3020 -2
    finally:
      l2.set true
  l1.get
  l2.get

  writes := dev.ops.map: it[1]
  expect (writes.contains #[0x30, 0x00, 0x12, 0x34])
  expect (writes.contains #[0x30, 0x02, 0x78, 0x56])
  expect (writes.contains #[0x30, 0x10, 0x89, 0xab, 0xcd, 0xef])
  expect (writes.contains #[0x30, 0x20, 0xfe, 0xff, 0xff, 0xff])

test-16bit-addressing -> none:
  dev := MockSccbDevice
  dev.next-read = #[0x56, 0x40]
  regs := SccbRegisters dev --reg-addr-width=2

  chip-id := regs.read-u16-be 0x300a
  expect-equals 0x5640 chip-id
  expect-equals 2 dev.ops.size
  expect-equals "W" dev.ops[0][0]
  expect-equals #[0x30, 0x0a] dev.ops[0][1]
  expect-equals "R" dev.ops[1][0]
  expect-equals 2 dev.ops[1][1]

  dev.ops.clear
  regs.write-u8 0x3008 0x42
  expect-equals 1 dev.ops.size
  expect-equals #[0x30, 0x08, 0x42] dev.ops[0][1]

test-update-and-tables -> none:
  dev := MockSccbDevice
  dev.next-read = #[0xa5]
  regs := SccbRegisters dev

  regs.update-u8 0x04 --mask=0x50 --value=0x40
  // (0xa5 & ~0x50) | (0x40 & 0x50) = 0xa5 | 0x40 = 0xe5.
  // read-u8 issues 2 ops (W addr, R 1), write-u8 issues 1 op (W addr+val) => 3 total.
  expect-equals 3 dev.ops.size
  expect-equals #[0x04] dev.ops[0][1]
  expect-equals #[0x04, 0xe5] dev.ops[2][1]

  dev.ops.clear
  regs.write-reg-value-pairs #[
    0xff, 0x01,
    0xff, 0x01,  // Redundant bank switch deduplicated by select-bank.
    0x11, 0x00,
    0xff, 0x00,
    0x05, 0x00,
  ]
  expect-equals 4 dev.ops.size
  expect-equals #[0xff, 0x01] dev.ops[0][1]
  expect-equals #[0x11, 0x00] dev.ops[1][1]
  expect-equals #[0xff, 0x00] dev.ops[2][1]
  expect-equals #[0x05, 0x00] dev.ops[3][1]

  expect-throw "INVALID_ARGUMENT": regs.write-reg-value-pairs #[0x01]
  expect-throw "INVALID_ARGUMENT": SccbRegisters dev --reg-addr-width=3
