# SPDX-FileCopyrightText: © 2024 Tiny Tapeout
# SPDX-License-Identifier: Apache-2.0

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, Timer


async def write_reg(dut, addr, data):
    dut.ui_in.value = data
    dut.uio_in.value = 0x20 | 0x10 | addr
    await ClockCycles(dut.clk, 2)

    dut.uio_in.value = 0x20 | addr
    await ClockCycles(dut.clk, 2)


async def read_reg(dut, addr):
    dut.uio_in.value = 0x20 | 0x08 | addr
    await Timer(5, unit="ns")

    data = int(dut.uo_out.value)

    await ClockCycles(dut.clk, 2)
    dut.uio_in.value = 0x20 | addr
    await ClockCycles(dut.clk, 2)

    return data


@cocotb.test()
async def test_project(dut):
    dut._log.info("Start")

    # Set the clock period to 20 ns (50 MHz)
    clock = Clock(dut.clk, 20, unit="ns")
    cocotb.start_soon(clock.start())

    # Reset
    dut._log.info("Reset")
    dut.ena.value = 1
    dut.ui_in.value = 0
    dut.uio_in.value = 0x20
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)
    dut.rst_n.value = 1

    dut._log.info("Test project behavior")

    await ClockCycles(dut.clk, 2)

    # Reset values
    assert await read_reg(dut, 5) == 0x60
    assert await read_reg(dut, 1) == 0x00
    assert await read_reg(dut, 2) == 0x01
    assert int(dut.uio_oe.value) == 0xC0
    assert int(dut.uio_out.value) & 0xC0 == 0x40

    # Scratch register
    dut._log.info("Scratch")

    await write_reg(dut, 7, 0xA5)
    assert await read_reg(dut, 7) == 0xA5

    # Divisor and DLAB
    dut._log.info("Divisor")

    await write_reg(dut, 3, 0x80)
    await write_reg(dut, 0, 0x1B)
    await write_reg(dut, 1, 0x00)

    assert await read_reg(dut, 0) == 0x1B
    assert await read_reg(dut, 1) == 0x00

    # 8N1
    await write_reg(dut, 3, 0x03)
    assert await read_reg(dut, 3) == 0x03

    bit_cycles = 27 * 16

    # THRE interrupt
    dut._log.info("THRE interrupt")

    await write_reg(dut, 1, 0x02)

    assert int(dut.uio_out.value) & 0x80
    assert await read_reg(dut, 2) == 0x02
    assert not (int(dut.uio_out.value) & 0x80)

    # TX
    dut._log.info("TX")

    await write_reg(dut, 0, 0x55)

    assert not (int(dut.uio_out.value) & 0x40)
    assert int(dut.uio_out.value) & 0x80
    assert await read_reg(dut, 2) == 0x02

    await ClockCycles(dut.clk, bit_cycles * 10 + 2)

    assert await read_reg(dut, 5) == 0x60
    assert int(dut.uio_out.value) & 0x40

    # RX interrupt
    dut._log.info("RX")

    await write_reg(dut, 1, 0x01)

    data = 0xA5

    # Start bit
    dut.uio_in.value = 0x00
    await ClockCycles(dut.clk, bit_cycles)

    # Data bits
    for i in range(8):
        dut.uio_in.value = ((data >> i) & 1) << 5
        await ClockCycles(dut.clk, bit_cycles)

    # Stop bit
    dut.uio_in.value = 0x20
    await ClockCycles(dut.clk, bit_cycles)

    assert (await read_reg(dut, 5)) & 0x01
    assert int(dut.uio_out.value) & 0x80
    assert await read_reg(dut, 2) == 0x04

    assert await read_reg(dut, 0) == data
    assert not ((await read_reg(dut, 5)) & 0x01)
    assert not (int(dut.uio_out.value) & 0x80)
    assert await read_reg(dut, 2) == 0x01

    dut._log.info("Test completed")
