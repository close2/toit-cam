// Copyright (C) 2026 Toit contributors. All rights reserved.
// Use of this source code is governed by an MIT-style license that can be
// found in the LICENSE file.

import io
import monitor
import serial

/**
SCCB (Serial Camera Control Bus) register accessor built on $serial.Registers.

Unlike standard `i2c.Registers` (which issues a combined write+read with a
Repeated START), $SccbRegisters terminates register-address writes with a full
I2C `STOP` before reading response bytes — required by OmniVision sensors such
as OV2640. Supports 8-bit banked register spaces (such as `0xFF` on OV2640) as
well as 16-bit big-endian register addresses for sensors such as OV3660/OV5640.
*/
class SccbRegisters extends serial.Registers:
  device_/serial.Device ::= ?
  reg-addr-width_/int ::= ?
  bank-register_/int? ::= ?
  current-bank_/int? := null
  mutex_/monitor.Mutex ::= monitor.Mutex

  /**
  Constructs an SCCB register accessor for $device_.

  By default (`--reg-addr-width=1`), banked register access is enabled via
    $bank-register (`0xFF`). Passing `--no-banked` disables bank caching and
    causes $select-bank to throw `"INVALID_STATE"`.
  */
  constructor device/serial.Device
      --reg-addr-width/int=1
      --bank-register/int=0xff
      --banked/bool=(reg-addr-width == 1):
    if reg-addr-width != 1 and reg-addr-width != 2:
      throw "INVALID_ARGUMENT"
    if banked and not (0 <= bank-register <= 0xff):
      throw "INVALID_ARGUMENT"
    device_ = device
    reg-addr-width_ = reg-addr-width
    bank-register_ = banked ? bank-register : null
    super --byte-size=0

  encode-address_ register/int -> ByteArray:
    if reg-addr-width_ == 1:
      if not 0 <= register <= 0xff: throw "INVALID_ARGUMENT"
      return #[register]
    if not 0 <= register <= 0xffff: throw "INVALID_ARGUMENT"
    buf := ByteArray 2
    io.BIG-ENDIAN.put-uint16 buf 0 register
    return buf

  /**
  Reads $count bytes from $register using a `STOP`-separated write+read pair.

  If $bank is non-null, selects the bank atomically before reading.
  */
  read-bytes register/int count/int --bank/int?=null -> ByteArray:
    mutex_.do:
      if bank != null: select-bank-locked_ bank
      return read-bytes-locked_ register count
    unreachable

  read-bytes-locked_ register/int count/int -> ByteArray:
    if count <= 0: throw "INVALID_ARGUMENT"
    device_.write (encode-address_ register)
    return device_.read count

  /**
  Writes $data to $register in a single I2C transaction and keeps the bank
    cache synchronized when the bank register is written directly.

  If $bank is non-null, selects the bank atomically before writing.
  */
  write-bytes register/int data/ByteArray --bank/int?=null -> none:
    mutex_.do:
      if bank != null: select-bank-locked_ bank
      write-bytes-locked_ register data

  write-bytes-locked_ register/int data/ByteArray -> none:
    if data.is-empty: throw "INVALID_ARGUMENT"
    if reg-addr-width_ == 1 and register + data.size > 0x100:
      throw "INVALID_ARGUMENT"
    addr := encode-address_ register
    payload := ByteArray (reg-addr-width_ + data.size)
    payload.replace 0 addr
    payload.replace reg-addr-width_ data
    is-bank-write := reg-addr-width_ == 1 and bank-register_ != null and
        register <= bank-register_ and bank-register_ < register + data.size
    if is-bank-write:
      // Invalidate before writing so a failed bus write cannot leave a stale bank cached.
      current-bank_ = null
    device_.write payload
    if is-bank-write:
      current-bank_ = data[bank-register_ - register] & 0xff

  /**
  Reads an unsigned 8-bit integer from $register, optionally selecting $bank
    atomically.
  */
  read-u8 register/int --bank/int?=null -> int:
    return (read-bytes register 1 --bank=bank)[0]

  /**
  Writes $value as an unsigned 8-bit integer to $register without shared
    superclass buffers, optionally selecting $bank atomically.
  */
  write-u8 register/int value/int --bank/int?=null -> none:
    write-bytes register #[value & 0xff] --bank=bank

  /** Writes $value as a signed 8-bit integer to $register. */
  write-i8 register/int value/int -> none:
    if not -128 <= value <= 127: throw "OUT_OF_BOUNDS"
    write-bytes register #[value & 0xff]

  /** Writes $value as an unsigned 16-bit little-endian integer to $register. */
  write-u16-le register/int value/int -> none:
    buf := ByteArray 2
    io.LITTLE-ENDIAN.put-uint16 buf 0 value
    write-bytes register buf

  /** Writes $value as a signed 16-bit little-endian integer to $register. */
  write-i16-le register/int value/int -> none:
    buf := ByteArray 2
    io.LITTLE-ENDIAN.put-int16 buf 0 value
    write-bytes register buf

  /** Writes $value as an unsigned 16-bit big-endian integer to $register. */
  write-u16-be register/int value/int -> none:
    buf := ByteArray 2
    io.BIG-ENDIAN.put-uint16 buf 0 value
    write-bytes register buf

  /** Writes $value as a signed 16-bit big-endian integer to $register. */
  write-i16-be register/int value/int -> none:
    buf := ByteArray 2
    io.BIG-ENDIAN.put-int16 buf 0 value
    write-bytes register buf

  /** Writes $value as an unsigned 24-bit little-endian integer to $register. */
  write-u24-le register/int value/int -> none:
    buf := ByteArray 3
    io.LITTLE-ENDIAN.put-uint24 buf 0 value
    write-bytes register buf

  /** Writes $value as a signed 24-bit little-endian integer to $register. */
  write-i24-le register/int value/int -> none:
    buf := ByteArray 3
    io.LITTLE-ENDIAN.put-int24 buf 0 value
    write-bytes register buf

  /** Writes $value as an unsigned 24-bit big-endian integer to $register. */
  write-u24-be register/int value/int -> none:
    buf := ByteArray 3
    io.BIG-ENDIAN.put-uint24 buf 0 value
    write-bytes register buf

  /** Writes $value as a signed 24-bit big-endian integer to $register. */
  write-i24-be register/int value/int -> none:
    buf := ByteArray 3
    io.BIG-ENDIAN.put-int24 buf 0 value
    write-bytes register buf

  /** Writes $value as a signed 32-bit little-endian integer to $register. */
  write-32-le register/int value/int -> none:
    buf := ByteArray 4
    io.LITTLE-ENDIAN.put-int32 buf 0 value
    write-bytes register buf

  /** Writes $value as an unsigned 32-bit little-endian integer to $register. */
  write-u32-le register/int value/int -> none:
    buf := ByteArray 4
    io.LITTLE-ENDIAN.put-uint32 buf 0 value
    write-bytes register buf

  /** Writes $value as a signed 32-bit big-endian integer to $register. */
  write-i32-be register/int value/int -> none:
    buf := ByteArray 4
    io.BIG-ENDIAN.put-int32 buf 0 value
    write-bytes register buf

  /** Writes $value as an unsigned 32-bit big-endian integer to $register. */
  write-u32-be register/int value/int -> none:
    buf := ByteArray 4
    io.BIG-ENDIAN.put-uint32 buf 0 value
    write-bytes register buf

  /** Returns the currently cached bank, or `null` if unknown or `--no-banked`. */
  current-bank -> int?:
    mutex_.do:
      return current-bank_
    unreachable

  /**
  Selects $bank via the configured bank register if it differs from $current-bank.
  */
  select-bank bank/int -> none:
    mutex_.do:
      select-bank-locked_ bank

  select-bank-locked_ bank/int -> none:
    if bank-register_ == null: throw "INVALID_STATE"
    if not 0 <= bank <= 0xff: throw "INVALID_ARGUMENT"
    if current-bank_ != bank:
      write-bytes-locked_ bank-register_ #[bank]

  /** Clears the cached register bank (for example after a soft reset). */
  invalidate-bank -> none:
    mutex_.do:
      current-bank_ = null

  /**
  Performs a masked read-modify-write update of an 8-bit register, optionally
    selecting $bank atomically.
  */
  update-u8 register/int --mask/int --value/int --bank/int?=null -> none:
    mutex_.do:
      if bank != null: select-bank-locked_ bank
      current := (read-bytes-locked_ register 1)[0]
      write-bytes-locked_ register #[(current & ~mask) | (value & mask)]

  /**
  Writes a flat flash-resident table of `[reg0, val0, reg1, val1, ...]` pairs,
    optionally selecting an initial $bank atomically.
  */
  write-reg-value-pairs table/ByteArray --bank/int?=null -> none:
    if (table.size & 1) != 0: throw "INVALID_ARGUMENT"
    mutex_.do:
      if bank != null: select-bank-locked_ bank
      for i := 0; i < table.size; i += 2:
        reg := table[i]
        val := table[i + 1]
        if reg-addr-width_ == 1 and bank-register_ != null and reg == bank-register_:
          select-bank-locked_ val
        else:
          write-bytes-locked_ reg #[val]
