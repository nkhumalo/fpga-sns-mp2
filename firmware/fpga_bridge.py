# firmware/fpga_bridge.py
# Runs on RP2350B (pico2-ice): Bridges Mac USB CDC serial <-> iCE40UP5K SPI Worker
from machine import Pin, SPI
import ice, sys, time, struct, micropython, gc

def boot_fpga(bitstream_path="mp2_fpga.bin"):
    cs = Pin(5, Pin.OUT, value=1)
    spi = SPI(0, baudrate=1_000_000, polarity=0, phase=0, sck=Pin(6), mosi=Pin(7), miso=Pin(4))
    cs.value(0); spi.write(b"\xb9"); cs.value(1)
    spi.deinit()

    cdone = Pin(40, Pin.IN)
    fpga = ice.fpga(
        cdone=cdone, clock=Pin(21), creset=Pin(31),
        cram_cs=Pin(5), cram_mosi=Pin(4), cram_sck=Pin(6), frequency=12
    )
    fpga.start()
    with open(bitstream_path, "br") as f:
        fpga.cram(f)
    return cdone.value()

def run_session():
    gc.collect()
    cdone_val = boot_fpga()
    cs = Pin(5, Pin.OUT, value=1)
    spi = SPI(0, baudrate=1_000_000, polarity=0, phase=0, sck=Pin(6), mosi=Pin(7), miso=Pin(4))
    cs.value(0); spi.write(b"\xb9"); cs.value(1)
    time.sleep_ms(5)

    sys.stdout.write(f"READY:{cdone_val}\n")
    micropython.kbd_intr(-1)
    tx_zeros = bytearray(512)
    rx_buf = bytearray(512)
    rx_mv = memoryview(rx_buf)

    try:
        while True:
            hdr = sys.stdin.buffer.read(5)
            if not hdr or hdr[0] == 0xFF:
                break

            cmd = hdr[0]
            length = struct.unpack(">I", hdr[1:5])[0]

            if cmd in (0x01, 0x02, 0x03):
                cs.value(0)
                spi.write(bytes([cmd]))
                rem = length
                while rem > 0:
                    chunk = min(rem, 512)
                    data = sys.stdin.buffer.read(chunk)
                    spi.write(data)
                    rem -= len(data)
                cs.value(1)
                sys.stdout.buffer.write(b"K")

            elif cmd == 0x04:
                sbuf = bytearray(6)
                sbuf[0] = 0x04
                cs.value(0)
                spi.write_readinto(sbuf, sbuf)
                cs.value(1)
                sys.stdout.buffer.write(sbuf[1:6])

            elif cmd == 0x05:
                cs.value(0)
                spi.write(b"\x05")
                rem = length
                while rem > 0:
                    chunk = min(rem, 512)
                    spi.write_readinto(memoryview(tx_zeros)[:chunk], rx_mv[:chunk])
                    sys.stdout.buffer.write(rx_mv[:chunk])
                    rem -= chunk
                cs.value(1)
    finally:
        micropython.kbd_intr(3)
        spi.deinit()