# src/phase3_fpga_mp2.py
# End-to-End Physical Hardware Execution: Mac (PySCF) <-> RP2350B <-> iCE40UP5K FPGA
import time
import struct
import binascii
import serial
import numpy as np
from pyscf import gto, scf, mp


def quantize_int16(tensor):
    tensor = np.asarray(tensor)
    max_val = np.max(np.abs(tensor))
    if max_val == 0:
        return np.zeros_like(tensor, dtype=np.int16), 1.0
    scale = 32767.0 / max_val
    return np.round(tensor * scale).astype(np.int16), scale


def sim_mac_stage(tensor_int16, mo_int16, tensor_scale, mo_scale):
    accum_int32 = np.tensordot(
        tensor_int16.astype(np.int32),
        mo_int16.astype(np.int32),
        axes=([0], [0])
    )
    max_acc = np.max(np.abs(accum_int32))
    shift_bits = max(0, int(np.ceil(np.log2(max_acc / 32767.0)))) if max_acc > 0 else 0

    shifted = np.right_shift(accum_int32, shift_bits)
    clamped = np.clip(shifted, -32768, 32767).astype(np.int16)
    new_scale = (tensor_scale * mo_scale) / (2 ** shift_bits)
    return clamped, new_scale, shift_bits


def sync_file_to_rp2350(ser, local_path, remote_name):
    with open(local_path, "rb") as f:
        payload = f.read()
    ser.write(f'import binascii; f = open("{remote_name}", "wb")\x04'.encode())
    ser.read_until(b"\x04>")
    for i in range(0, len(payload), 2048):
        b64 = binascii.b2a_base64(payload[i:i+2048]).decode().strip()
        ser.write(f'f.write(binascii.a2b_base64("{b64}"))\x04'.encode())
        ser.read_until(b"\x04>")
    ser.write(b"f.close()\x04")
    ser.read_until(b"\x04>")


def run_fpga_mp2(port="/dev/cu.usbmodem101"):
    # 1. PySCF Baseline RHF + Reference MP2 on Water Dimer
    mol = gto.M(
        atom="""
        O -1.4  0.0  0.0
        H -1.8  0.7  0.0
        H -1.8 -0.7  0.0
        O  1.4  0.0  0.0
        H  1.8  0.0  0.7
        H  1.8  0.0 -0.7
        """,
        basis="sto-3g",
        verbose=0,
    )
    mf = scf.RHF(mol).run()
    pt = mp.MP2(mf).run()

    nocc = mol.nelectron // 2
    eri_ao = mol.intor("int2e")
    mo_occ = mf.mo_coeff[:, :nocc]
    mo_vir = mf.mo_coeff[:, nocc:]

    # 2. Quantize Tensors & Determine Stage Shifts (Vir-First: V, O, V, O)
    eri_q, eri_scale = quantize_int16(eri_ao)
    mo_occ_q, occ_scale = quantize_int16(mo_occ)
    mo_vir_q, vir_scale = quantize_int16(mo_vir)

    t1, s1, sh1 = sim_mac_stage(eri_q, mo_vir_q, eri_scale, vir_scale)
    t2, s2, sh2 = sim_mac_stage(t1,    mo_occ_q, s1,        occ_scale)
    t3, s3, sh3 = sim_mac_stage(t2,    mo_vir_q, s2,        vir_scale)
    aibj_sim, final_scale, sh4 = sim_mac_stage(t3, mo_occ_q, s3, occ_scale)

    eri_bytes = eri_q.astype(">i2").tobytes()
    bram_words = np.concatenate([mo_occ_q.flatten(), mo_vir_q.flatten()])
    bram_bytes = bram_words.astype(">i2").tobytes()
    shift_bytes = bytes([sh1, sh2, sh3, sh4])

    # 3. Connect to pico2-ice RP2350B, Sync Bridge, & Run on Physical iCE40UP5K!
    with serial.Serial(port, 115200, timeout=5) as ser:
        ser.write(b"\x03\x03\x01")
        time.sleep(0.2)
        ser.reset_input_buffer()

        # Always sync latest fpga_bridge.py (and mp2_fpga.bin if missing)
        sync_file_to_rp2350(ser, "firmware/fpga_bridge.py", "fpga_bridge.py")
        ser.write(b'import os; print("HAS_BIN" if "mp2_fpga.bin" in os.listdir() else "NO_BIN")\x04')
        chk = ser.read_until(b"\x04>").decode(errors="ignore")
        if "NO_BIN" in chk:
            print("Uploading mp2_fpga.bin to RP2350B...")
            sync_file_to_rp2350(ser, "mp2_fpga.bin", "mp2_fpga.bin")

        # Launch bridge session on RP2350B
        ser.reset_input_buffer()
        ser.write(b"import sys; sys.modules.pop('fpga_bridge', None); import fpga_bridge; fpga_bridge.run_session()\x04")

        ready_line = ser.readline().decode(errors="ignore").strip()
        if "READY:1" not in ready_line:
            extra = ser.read_all().decode(errors="ignore")
            raise RuntimeError(f"FPGA failed to become READY. Got: {ready_line}\n{extra}")
        print(f"Hardware Link: {ready_line}")

        t_io_start = time.perf_counter()

        # Cmd 0x01: Stream 38,416 int16s (76.8 KB) into SPRAM Bank A
        ser.write(struct.pack(">BI", 0x01, len(eri_bytes)) + eri_bytes)
        assert ser.read(1) == b"K", "SPRAM load ACK failed"

        # Cmd 0x02: Stream 196 int16s (392 B) into MO Block RAM
        ser.write(struct.pack(">BI", 0x02, len(bram_bytes)) + bram_bytes)
        assert ser.read(1) == b"K", "BRAM load ACK failed"

        # Cmd 0x03: Send shifts [sh1, sh2, sh3, sh4] & trigger 4-pass FSM!
        ser.write(struct.pack(">BI", 0x03, 4) + shift_bytes)
        assert ser.read(1) == b"K", "FSM start ACK failed"

        # Poll Cmd 0x04 until FPGA raises done bit (0x02)
        while True:
            ser.write(struct.pack(">BI", 0x04, 0))
            stat_pkt = ser.read(5)
            status = stat_pkt[0]
            hw_cycles = struct.unpack(">I", stat_pkt[1:5])[0]
            if status & 0x02:
                break

        # Cmd 0x05: Read back 1,600 finished int16s (3,200 B) from SPRAM Bank A!
        out_nbytes = 1600 * 2
        ser.write(struct.pack(">BI", 0x05, out_nbytes))
        raw_out = bytearray()
        while len(raw_out) < out_nbytes:
            raw_out.extend(ser.read(out_nbytes - len(raw_out)))

        t_total_ms = (time.perf_counter() - t_io_start) * 1000.0

        # Exit session cleanly
        ser.write(struct.pack(">BI", 0xFF, 0))
        time.sleep(0.05)
        ser.write(b"\x02")

    # 4. Unpack Physical Silicon Results & Compute MP2 Spin Components
    aibj_fpga = np.frombuffer(raw_out, dtype=">i2").astype(np.int16).reshape(4, 10, 4, 10)
    bit_mismatches = int(np.sum(aibj_fpga != aibj_sim))

    iajb_fpga = (aibj_fpga.transpose(1, 0, 3, 2).astype(np.float64)) / final_scale

    e_occ = mf.mo_energy[:nocc]
    e_vir = mf.mo_energy[nocc:]
    denom = (
        e_occ[:, None, None, None] - e_vir[None, :, None, None]
        + e_occ[None, None, :, None] - e_vir[None, None, None, :]
    )

    e_os_fpga = float(np.sum((iajb_fpga ** 2) / denom))
    e_ss_fpga = float(np.sum(iajb_fpga * (iajb_fpga - iajb_fpga.swapaxes(1, 3)) / denom))
    e_tot_fpga = e_os_fpga + e_ss_fpga

    fpga_compute_ms = (hw_cycles / 12_000_000.0) * 1000.0

    print("\n PHYSICAL iCE40UP5K SILICON MP2 RESULTS ")
    print(f"Stage Bit-Shifts (V,O,V,O) : [{sh1}, {sh2}, {sh3}, {sh4}]")
    print(f"Bit-Exact Check vs Sim     : {1600 - bit_mismatches}/1600 exact matches (mismatches: {bit_mismatches})")
    print(f"Exact Hardware Clock Cycles: {hw_cycles:,} cycles @ 12.0 MHz")
    print(f"Pure FPGA Compute Time     : {fpga_compute_ms:.3f} ms (Total USB+SPI+FPGA: {t_total_ms:.1f} ms)")
    print(f"PySCF Float64 MP2 Energy   : {pt.e_corr:.8f} Ha")
    print(f"Physical FPGA MP2 Energy   : {e_tot_fpga:.8f} Ha (OS: {e_os_fpga:.6f}, SS: {e_ss_fpga:.6f})")
    print(f"Absolute Chemical Error    : {abs(pt.e_corr - e_tot_fpga) * 1000:.4f} mHa")


if __name__ == "__main__":
    run_fpga_mp2()