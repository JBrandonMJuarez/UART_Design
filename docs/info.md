<!---

This file is used to generate your project datasheet. Please fill in the information below and delete any unused
sections.

You can also include images in this folder and reference them in the markdown. Each image must be less than
512 kb in size, and the combined size of all images must be less than 1 MB.
-->

## How it works

This project implements a classic **8250-compatible UART (Universal Asynchronous Receiver-Transmitter)** in Verilog without internal FIFOs. It provides standard serial communication capabilities (TX and RX) along with a parallel 8-bit register-mapped interface for configuration, data transmission, data reception, and interrupt generation.

The register interface is mapped using the following pins:
- **Data Write Bus (`ui_in[7:0]`):** 8-bit parallel input bus used to write configuration values and transmit data bytes into the UART registers.
- **Data Read Bus (`uo_out[7:0]`):** 8-bit parallel output bus used to read received bytes and status registers.
- **Register Address (`uio[2:0]`):** 3-bit address bus (`ADDR0` to `ADDR2`) to select the internal 8250 registers (THR/RBR, IER, IIR, LCR, MCR, LSR, MSR, SCR, and Divisor Latch).
- **Control Signals:** `uio[3]` acts as active-high Read enable (`RD`), and `uio[4]` acts as active-high Write enable (`WR`).
- **Serial & Interrupt Signals:** `uio[5]` is the serial receive input (`RX`), `uio[6]` is the serial transmit output (`TX`), and `uio[7]` is the active-high interrupt request output (`IRQ`).

## How to test

1. **Clock and Reset:** Supply a 50 MHz clock to `clk` and assert `rst_n` low (`0`) for a few clock cycles, then release it high (`1`). Ensure `RD` (`uio[3]`) and `WR` (`uio[4]`) are initialized to `0`.
2. **Baud Rate Configuration:** Set `ADDR[2:0]` (`uio[2:0]`) to `3'b011` (Line Control Register, LCR), place `0x80` on `ui_in[7:0]` to set the Divisor Latch Access Bit (DLAB), and pulse `WR` (`uio[4]`) high. Write the desired baud rate divisor to addresses `0x0` (DLL) and `0x1` (DLM), then clear DLAB by writing the desired frame format (e.g., `0x03` for 8N1) to LCR (`0x3`).
3. **Transmitting Data:** Set `ADDR[2:0]` to `3'b000` (Transmitter Holding Register, THR), place the byte to send on `ui_in[7:0]`, and pulse `WR` high. Monitor the serialized output on `TX` (`uio[6]`).
4. **Receiving Data:** Send a serial frame into `RX` (`uio[5]`). Poll the Line Status Register (LSR at `ADDR = 3'b101`) by asserting `RD` (`uio[3]`) and checking bit 0 (`uo_out[0]`, Data Ready), or wait for `IRQ` (`uio[7]`) to go high if interrupts are enabled. Read the received byte from `ADDR = 3'b000` (RBR) on `uo_out[7:0]`.

## External hardware

- **USB-to-UART Serial Adapter (3.3V TTL):** Connect the adapter's RX pin to `TX` (`uio[6]`) and TX pin to `RX` (`uio[5]`) to communicate with a PC terminal.
- **Microcontroller or Logic Analyzer:** Required to drive the 8-bit parallel data bus, 3-bit address lines, and `RD`/`WR` control strobes.
