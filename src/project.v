/*
 * Copyright (c) 2024 Your Name
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none

module tt_um_UART8250 (
    input  wire [7:0] ui_in,
    output wire [7:0] uo_out,
    input  wire [7:0] uio_in,
    output wire [7:0] uio_out,
    output wire [7:0] uio_oe,
    input  wire       ena,
    input  wire       clk,
    input  wire       rst_n
);
    // ui_in: escritura; uo_out: lectura.
    // uio[2:0]: dirección; [3]: RD; [4]: WR; [5]: RX; [6]: TX; [7]: IRQ.
    wire [31:0] read_data;
    wire read_valid;
    wire tx, irq;

    uart8250 uart (
        .clk_in(clk),
        .rst_in(~rst_n),
        .mem_read_in(uio_in[3]),
        .mem_write_in(uio_in[4]),
        .mem_addr_in(uio_in[2:0]),
        .mem_writedata_in({24'b0, ui_in}),
        .mem_readdata_out(read_data),
        .mem_readdatavalid_out(read_valid),
        .tx_out(tx),
        .rx_in(uio_in[5]),
        .irq_out(irq)
    );

    assign uo_out  = read_data[7:0];
    assign uio_out = {irq, tx, 6'b0};
    assign uio_oe  = 8'b11000000;

    wire _unused = &{ena, uio_in[7:6], read_data[31:8],
                     read_valid, 1'b0};
endmodule

// UART 8250 MMIO

module uart8250
(
    input  wire        clk_in,
    input  wire        rst_in,

    input  wire        mem_read_in,
    input  wire        mem_write_in,
    input  wire [2:0]  mem_addr_in,
    input  wire [31:0] mem_writedata_in,

    output reg  [31:0] mem_readdata_out,
    output wire        mem_readdatavalid_out,

    output reg         tx_out,
    input  wire        rx_in,
    output wire        irq_out
);

    parameter CLK_FREQ     = 50_000_000;
    parameter DEFAULT_BAUD = 115200;

    // Registros 8250

    reg [7:0] IER;
    reg [7:0] LCR;
    reg [7:0] MCR;
    reg [7:0] scratch;
    reg [7:0] divlow;
    reg [7:0] divhigh;

    reg [7:0] rbr_reg;

    reg rx_data_ready;
    reg rx_overrun;

    wire dlab;

    assign dlab = LCR[7];

    wire [15:0] divisor;

    assign divisor = {divhigh, divlow};

    // Temporización

    wire [31:0] baud_tick_count;

    assign baud_tick_count =
        (divisor == 16'h0000) ?
        (CLK_FREQ / (16 * DEFAULT_BAUD)) :
        ({16'h0000, divisor} * 32'd16);

    // Accesos MMIO

    wire write_thr_level;

    assign write_thr_level =
        mem_write_in &&
        (mem_addr_in == 3'd0) &&
        !dlab;

    // Flanco de escritura en THR

    reg write_thr_level_d;

    wire write_thr_pulse;

    assign write_thr_pulse =
        write_thr_level &&
        !write_thr_level_d;

    wire read_rbr;

    assign read_rbr =
        mem_read_in &&
        (mem_addr_in == 3'd0) &&
        !dlab;

    wire read_lsr;

    assign read_lsr =
        mem_read_in &&
        (mem_addr_in == 3'd5);

    assign mem_readdatavalid_out = mem_read_in;

    // Flancos de lectura

    reg read_rbr_level_d;
    reg read_lsr_level_d;

    wire read_rbr_pulse = read_rbr && !read_rbr_level_d;
    wire read_lsr_pulse = read_lsr && !read_lsr_level_d;

    // Receptor 8N1 y sincronización de RX

    reg rx_meta;
    reg rx_sync;

    always @(posedge clk_in or posedge rst_in) begin
        if (rst_in) begin
            rx_meta <= 1'b1;
            rx_sync <= 1'b1;
        end else begin
            rx_meta <= rx_in;
            rx_sync <= rx_meta;
        end
    end

    localparam RX_IDLE  = 2'd0;
    localparam RX_START = 2'd1;
    localparam RX_DATA  = 2'd2;
    localparam RX_STOP  = 2'd3;

    reg [1:0]  rx_state;
    reg [31:0] rx_counter;
    reg [7:0]  rx_shifter;
    reg [2:0]  rx_bit_index;

    wire [31:0] rx_half_bit_count = baud_tick_count >> 1;

    // Recepción con STOP válido
    wire rx_byte_valid =
        (rx_state == RX_STOP) &&
        (rx_counter >= (baud_tick_count - 1)) &&
        rx_sync;

    // Detección de overrun
    wire rx_overrun_event =
        rx_byte_valid && rx_data_ready && !read_rbr_pulse;

    always @(posedge clk_in or posedge rst_in) begin
        if (rst_in) begin
            rx_state     <= RX_IDLE;
            rx_counter   <= 32'd0;
            rx_shifter   <= 8'h00;
            rx_bit_index <= 3'd0;
        end else begin
            case (rx_state)
                RX_IDLE: begin
                    rx_counter   <= 32'd0;
                    rx_bit_index <= 3'd0;
                    if (!rx_sync)
                        rx_state <= RX_START;
                end

                RX_START: begin
                    if (rx_counter >= (rx_half_bit_count - 1)) begin
                        rx_counter <= 32'd0;
                        if (!rx_sync)
                            rx_state <= RX_DATA;
                        else
                            rx_state <= RX_IDLE; // START falso
                    end else begin
                        rx_counter <= rx_counter + 1'b1;
                    end
                end

                RX_DATA: begin
                    if (rx_counter >= (baud_tick_count - 1)) begin
                        rx_counter <= 32'd0;
                        rx_shifter[rx_bit_index] <= rx_sync;
                        if (rx_bit_index == 3'd7)
                            rx_state <= RX_STOP;
                        else
                            rx_bit_index <= rx_bit_index + 1'b1;
                    end else begin
                        rx_counter <= rx_counter + 1'b1;
                    end
                end

                RX_STOP: begin
                    if (rx_counter >= (baud_tick_count - 1)) begin
                        rx_counter <= 32'd0;
                        rx_state <= RX_IDLE;
                    end else begin
                        rx_counter <= rx_counter + 1'b1;
                    end
                end

                default: begin
                    rx_state   <= RX_IDLE;
                    rx_counter <= 32'd0;
                end
            endcase
        end
    end

    // LSR registrado

    reg [7:0] lsr_reg;

    // Registro THR

    reg [7:0] thr_reg;
    reg       thr_full;

    // Estados del transmisor

    localparam TX_IDLE  = 2'd0;
    localparam TX_START = 2'd1;
    localparam TX_DATA  = 2'd2;
    localparam TX_STOP  = 2'd3;

    reg [1:0]  tx_state;

    reg [31:0] tx_counter;

    reg [7:0]  tx_shifter;

    reg [2:0]  tx_bit_index;

    reg        tx_busy;

    // Transferencia de THR a TSR

    wire tx_take_thr_idle;
    wire tx_take_thr_stop;
    wire tx_take_thr;

    assign tx_take_thr_idle =
        (tx_state == TX_IDLE) &&
        thr_full;

    assign tx_take_thr_stop =
        (tx_state == TX_STOP) &&
        (tx_counter >= (baud_tick_count - 1)) &&
        thr_full;

    assign tx_take_thr =
        tx_take_thr_idle |
        tx_take_thr_stop;

    // Escritura en THR

    wire thr_write_accept;

    assign thr_write_accept =
        write_thr_pulse &&
        (
            !thr_full ||
            tx_take_thr
        );

    // Interrupciones 8250
    wire read_iir = mem_read_in && (mem_addr_in == 3'd2);
    reg read_iir_d;
    wire read_iir_pulse = read_iir && !read_iir_d;

    reg thre_irq_pending;
    wire irq_line = IER[2] && (|lsr_reg[4:1]);
    wire irq_rx   = IER[0] && rx_data_ready;
    wire irq_thre = IER[1] && thre_irq_pending;

    wire [7:0] iir_current = irq_line ? 8'h06 :
                             irq_rx   ? 8'h04 :
                             irq_thre ? 8'h02 : 8'h01;
    // Retener IIR durante la lectura
    reg [7:0] iir_latched;
    wire [7:0] iir_read = (read_iir && read_iir_d) ?
                          iir_latched : iir_current;
    assign irq_out = !rst_in && !iir_current[0];

    wire enable_thre_irq = mem_write_in && (mem_addr_in == 3'd1) &&
                           !dlab && !IER[1] && mem_writedata_in[1];

    always @(posedge clk_in or posedge rst_in) begin
        if (rst_in) begin
            read_iir_d      <= 1'b0;
            iir_latched     <= 8'h01;
            thre_irq_pending <= 1'b0;
        end else begin
            read_iir_d <= read_iir;
            if (read_iir_pulse)
                iir_latched <= iir_current;

            // Limpiar interrupción THRE al escribir THR
            if (thr_write_accept)
                thre_irq_pending <= 1'b0;
            // Activar THRE al vaciar THR o habilitar la interrupción
            else if (tx_take_thr || (enable_thre_irq && !thr_full))
                thre_irq_pending <= 1'b1;
            else if (read_iir_pulse && (iir_current == 8'h02))
                thre_irq_pending <= 1'b0;
        end
    end

    // Lectura MMIO asíncrona

    always @(*) begin

        case (mem_addr_in)

            3'd0:
                mem_readdata_out =
                    {24'h000000, dlab ? divlow : rbr_reg};

            3'd1:
                mem_readdata_out =
                    {24'h000000, dlab ? divhigh : IER};

            3'd2:
                mem_readdata_out =
                    {24'h000000, iir_read};

            3'd3:
                mem_readdata_out =
                    {24'h000000, LCR};

            3'd4:
                mem_readdata_out =
                    {24'h000000, MCR};

            3'd5:
                mem_readdata_out =
                    {24'h000000, lsr_reg};

            3'd6:
                mem_readdata_out =
                    {24'h000000, 8'h30};

            3'd7:
                mem_readdata_out =
                    {24'h000000, scratch};

            default:
                mem_readdata_out =
                    32'h00000000;

        endcase

    end

    // Registros y recepción

    always @(posedge clk_in or posedge rst_in) begin

        if (rst_in) begin

            IER           <= 8'h00;
            LCR           <= 8'h00;
            MCR           <= 8'h00;

            scratch       <= 8'h00;

            divlow        <= 8'h00;
            divhigh       <= 8'h00;

            rbr_reg       <= 8'h00;

            rx_data_ready <= 1'b0;
            rx_overrun    <= 1'b0;

            read_rbr_level_d <= 1'b0;
            read_lsr_level_d <= 1'b0;

        end else begin

            read_rbr_level_d <= read_rbr;
            read_lsr_level_d <= read_lsr;

            // Lectura de RBR y LSR

            if (read_rbr_pulse)
                rx_data_ready <= 1'b0;

            if (read_lsr_pulse)
                rx_overrun <= 1'b0;

            // Almacenar byte recibido

            if (rx_byte_valid) begin
                rbr_reg       <= rx_shifter;
                rx_data_ready <= 1'b1;
                if (rx_overrun_event)
                    rx_overrun <= 1'b1;
            end

            // Escritura MMIO

            if (mem_write_in) begin

                case (mem_addr_in)

                    3'd0: begin

                        if (dlab)
                            divlow <= mem_writedata_in[7:0];

                        // THR se escribe en el bloque TX.

                    end

                    3'd1: begin

                        if (dlab)
                            divhigh <= mem_writedata_in[7:0];
                        else
                            IER <= mem_writedata_in[7:0];

                    end

                    3'd3:
                        LCR <= mem_writedata_in[7:0];

                    3'd4:
                        MCR <= mem_writedata_in[7:0];

                    3'd7:
                        scratch <= mem_writedata_in[7:0];

                    default:
                        ;

                endcase

            end

        end

    end

    // Transmisor y THR

    always @(posedge clk_in or posedge rst_in) begin

        if (rst_in) begin

            thr_reg          <= 8'h00;
            thr_full         <= 1'b0;

            write_thr_level_d <= 1'b0;

            tx_state         <= TX_IDLE;
            tx_counter       <= 32'd0;
            tx_shifter       <= 8'h00;
            tx_bit_index     <= 3'd0;

            tx_busy          <= 1'b0;

            tx_out           <= 1'b1;

        end else begin

            // Flanco de escritura

            write_thr_level_d <= write_thr_level;

            // Arbitraje THR

            case ({tx_take_thr, thr_write_accept})

                // Sin cambios

                2'b00: begin

                    thr_full <= thr_full;

                end

                // Escritura en THR

                2'b01: begin

                    thr_reg  <= mem_writedata_in[7:0];
                    thr_full <= 1'b1;

                end

                // Transferencia a TSR

                2'b10: begin

                    thr_full <= 1'b0;

                end

                // Transferencia y escritura simultáneas

                2'b11: begin

                    thr_reg  <= mem_writedata_in[7:0];
                    thr_full <= 1'b1;

                end

            endcase

            // FSM TX

            case (tx_state)

                TX_IDLE: begin

                    tx_out     <= 1'b1;

                    tx_busy    <= 1'b0;

                    tx_counter <= 32'd0;

                    // THR a TSR

                    if (thr_full) begin

                        tx_shifter <= thr_reg;

                        tx_bit_index <= 3'd0;

                        tx_counter <= 32'd0;

                        tx_out <= 1'b0;

                        tx_busy <= 1'b1;

                        tx_state <= TX_START;

                    end

                end

                TX_START: begin

                    tx_busy <= 1'b1;

                    if (tx_counter >= (baud_tick_count - 1)) begin

                        tx_counter <= 32'd0;

                        // Primer bit de datos

                        tx_out <= tx_shifter[0];

                        tx_shifter <=
                            {1'b0, tx_shifter[7:1]};

                        tx_bit_index <= 3'd0;

                        tx_state <= TX_DATA;

                    end else begin

                        tx_counter <=
                            tx_counter + 1'b1;

                    end

                end

                // Datos, LSB primero

                TX_DATA: begin

                    tx_busy <= 1'b1;

                    if (tx_counter >= (baud_tick_count - 1)) begin

                        tx_counter <= 32'd0;

                        if (tx_bit_index == 3'd7) begin

                            tx_out <= 1'b1;

                            tx_state <= TX_STOP;

                        end else begin

                            // Siguiente bit

                            tx_bit_index <=
                                tx_bit_index + 1'b1;

                            tx_out <=
                                tx_shifter[0];

                            tx_shifter <=
                                {1'b0, tx_shifter[7:1]};

                        end

                    end else begin

                        tx_counter <=
                            tx_counter + 1'b1;

                    end

                end

                TX_STOP: begin

                    tx_out  <= 1'b1;

                    tx_busy <= 1'b1;

                    if (tx_counter >= (baud_tick_count - 1)) begin

                        tx_counter <= 32'd0;

                        if (thr_full) begin

                            // THR a TSR

                            tx_shifter <= thr_reg;

                            tx_bit_index <= 3'd0;

                            // Iniciar siguiente trama

                            tx_out <= 1'b0;

                            tx_busy <= 1'b1;

                            tx_state <= TX_START;

                        end else begin

                            // THR vacío

                            tx_busy <= 1'b0;

                            tx_state <= TX_IDLE;

                            tx_out <= 1'b1;

                        end

                    end else begin

                        tx_counter <=
                            tx_counter + 1'b1;

                    end

                end

                default: begin

                    tx_state <= TX_IDLE;

                    tx_counter <= 32'd0;

                    tx_shifter <= 8'h00;

                    tx_bit_index <= 3'd0;

                    tx_busy <= 1'b0;

                    tx_out <= 1'b1;

                    // Conservar THR

                end

            endcase

        end

    end

    // LSR registrado

    always @(posedge clk_in or posedge rst_in) begin

        if (rst_in) begin

            lsr_reg <= 8'h60;

        end else begin

            lsr_reg[7] <= 1'b0;

            lsr_reg[4] <= 1'b0;     // BI
            lsr_reg[3] <= 1'b0;     // FE
            lsr_reg[2] <= 1'b0;     // PE

            // DR y OE
            lsr_reg[1] <= rx_overrun_event ? 1'b1 :
                          (read_lsr_pulse ? 1'b0 : rx_overrun);
            lsr_reg[0] <= rx_byte_valid ? 1'b1 :
                          (read_rbr_pulse ? 1'b0 : rx_data_ready);

            // THRE [5]

            case ({tx_take_thr, thr_write_accept})

                2'b00:
                    lsr_reg[5] <= !thr_full;

                2'b01:
                    lsr_reg[5] <= 1'b0;

                2'b10:
                    lsr_reg[5] <= 1'b1;

                2'b11:
                    lsr_reg[5] <= 1'b0;

            endcase

            // TEMT [6]

            if (thr_write_accept) begin

                lsr_reg[6] <= 1'b0;

            end else if (tx_take_thr) begin

                lsr_reg[6] <= 1'b0;

            end else begin

                lsr_reg[6] <=
                    (!thr_full && !tx_busy);

            end

        end

    end

endmodule
