// Copyright (C) 2026 Toit contributors. All rights reserved.
// Use of this source code is governed by an MIT-style license that can be
// found in the LICENSE file.

import io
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
  device_/serial.Device
  reg-addr-width_/int
  bank-register_/int?
  current-bank_/int? := null
  addr-1_/ByteArray ::= ByteArray 1
  addr-2_/ByteArray ::= ByteArray 2

  constructor .device_/serial.Device
      --reg-addr-width/int=1
      --bank-register/int=0xff
      --banked/bool=(reg-addr-width == 1):
    if reg-addr-width != 1 and reg-addr-width != 2:
      throw "INVALID_ARGUMENT"
    if banked and not (0 <= bank-register <= 0xff):
      throw "INVALID_ARGUMENT"
    reg-addr-width_ = reg-addr-width
    bank-register_ = banked ? bank-register : null
    super --byte-size=0

  encode-address_ register/int -> ByteArray:
    if reg-addr-width_ == 1:
      if not 0 <= register <= 0xff: throw "INVALID_ARGUMENT"
      addr-1_[0] = register
      return addr-1_
    if not 0 <= register <= 0xffff: throw "INVALID_ARGUMENT"
    io.BIG-ENDIAN.put-uint16 addr-2_ 0 register
    return addr-2_

  /**
  Reads $count bytes from $register using a `STOP`-separated write+read pair.
  */
  read-bytes register/int count/int -> ByteArray:
    if count <= 0: throw "INVALID_ARGUMENT"
    device_.write (encode-address_ register)
    return device_.read count

  /**
  Writes $data to $register in a single I2C transaction and keeps the bank
    cache synchronized when $bank-register_ is written directly.
  */
  write-bytes register/int data/ByteArray -> none:
    addr := encode-address_ register
    payload := ByteArray (reg-addr-width_ + data.size)
    payload.replace 0 addr
    payload.replace reg-addr-width_ data
    device_.write payload
    if reg-addr-width_ == 1 and bank-register_ != null and
        register == bank-register_ and data.size == 1:
      current-bank_ = data[0] & 0xff

  /** Returns the currently cached bank, or `null` if unknown. */
  current-bank -> int?:
    return current-bank_

  /**
  Selects $bank via $bank-register_ if it differs from the cached bank.
  */
  select-bank bank/int -> none:
    if bank-register_ == null: throw "INVALID_STATE"
    if not 0 <= bank <= 0xff: throw "INVALID_ARGUMENT"
    if current-bank_ != bank:
      write-u8 bank-register_ bank

  /** Clears the cached register bank (for example after a soft reset). */
  invalidate-bank -> none:
    current-bank_ = null

  /** Performs a masked read-modify-write update of an 8-bit register. */
  update-u8 register/int --mask/int --value/int -> none:
    current := read-u8 register
    write-u8 register ((current & ~mask) | (value & mask))

  /**
  Writes a flat flash-resident table of `[reg0, val0, reg1, val1, ...]` pairs.
  */
  write-reg-value-pairs table/ByteArray -> none:
    if (table.size & 1) != 0: throw "INVALID_ARGUMENT"
    for i := 0; i < table.size; i += 2:
      reg := table[i]
      val := table[i + 1]
      if reg-addr-width_ == 1 and bank-register_ != null and reg == bank-register_:
        select-bank val
      else:
        write-u8 reg val
