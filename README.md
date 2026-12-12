# FPGA-Accelerated MP2 & DESRES `sns-mp2` Quantum Chemistry Co-Processor

A custom fixed-point hardware accelerator for the $O(N^5)$ **Four-Index Atomic-to-Molecular Orbital (AO-to-MO) Electron Repulsion Integral Transformation** in second-order Møller–Plesset perturbation theory (**MP2**), implemented in Verilog RTL on the **tinyVision.ai `pico2-ice`** (**RP2350B + Lattice iCE40UP5K-SG48**) and integrated end-to-end with **D. E. Shaw Research's [`sns-mp2`](https://github.com/DEShawResearch/sns-mp2)** neural network.

---

## Key Hardware-Software Co-Design Highlights

1. **Block Floating-Point (`int16` Inputs $\rightarrow$ `int32` `SB_MAC16` Accumulator $\rightarrow$ Dynamic Shifted `int16`):**
   Replaces area-heavy IEEE-754 `float64` FMA units with Lattice's hardwired 16-bit signed DSP block (`SB_MAC16`) and per-pass arithmetic right-shifts (`>>>`), achieving **0.0253 mHa** MP2 correlation energy accuracy on the Water Dimer (>60x better than the 1.6 mHa chemical accuracy threshold).

2. **Exploiting `(pq|rs)` Symmetry + Asymmetric `3+1` Ping-Pong SPRAM:**
   * A full $N=14$ transformation produces $14^4 = 38,416$ words, and contracting occupied orbitals ($O=10$) first produces $27,440$ words ($38,416 + 27,440 = 65,856$ words—exceeding the entire FPGA's $65,536$-word SPRAM capacity).
   * By exploiting $(pq|rs) = (qp|sr)$ symmetry to contract **virtual orbitals ($V=4$) first** (`V -> O -> V -> O`), Pass 1 shrinks $38,416 \rightarrow 10,976$ words, fitting 100% on-chip inside an **asymmetric `3+1` Ping-Pong SRAM architecture** (**Bank A:** three `SB_SPRAM256KA` blocks = 49,152 words; **Bank B:** one `SB_SPRAM256KA` block = 16,384 words) while cutting total MAC operations by **85.3%** ($2,151,296 \rightarrow 317,184$ MACs).

3. **Multi-Molecule Hardware Reuse via Zero-Padded Tensor Contraction:**
   Executes both the 14-orbital Water Dimer ($N=14, O=10, V=4$) and 7-orbital Water Monomers ($N=7, O=5, V=2$) on a **single synthesized bitstream** (`mp2_fpga.bin`) to compute full intermolecular interaction spin components ($\Delta E_{\text{OS}}, \Delta E_{\text{SS}}$) for `sns-mp2`.

---

## Silicon Utilization & Timing (`iCE40UP5K-SG48`)

Synthesized with open-source **Yosys 0.64** + **nextpnr-ice40**:

| Resource | Used / Available | Utilization | Architectural Role |
| :--- | :---: | :---: | :--- |
| **`ICESTORM_SPRAM` (`SB_SPRAM256KA`)** | `4 / 4` | **100%** | 128 KB `3+1` Ping-Pong Tensor SRAM (Bank A: 96 KB, Bank B: 32 KB) |
| **`ICESTORM_DSP` (`SB_MAC16`)** | `1 / 8` | **12%** | Single-cycle `16x16 -> 32-bit` signed Multiply-Accumulate ALU |
| **`ICESTORM_RAM` (`SB_RAM40_4K`)** | `1 / 30` | **3%** | Dual-read Block RAM storing `mo_occ` & `mo_vir` matrices |
| **`ICESTORM_LC` (LUT4 + Flip-Flops)** | `882 / 5280` | **16%** | 4-Pass `tensor_fsm`, barrel shifter, `spi_worker`, 32-bit cycle counter |
| **System Clock (`SB_HFOSC`)** | `12.0 MHz` | **PASS** | `20.83 MHz` $F_{\max}$ (`+35.33 ns` positive timing slack) |

---

## Physical Silicon Verification & DESRES `sns-mp2` Benchmark

Measured live over `Mac (PySCF) <-> USB CDC <-> RP2350B <-> 4-Wire SPI <-> iCE40UP5K`:

| Molecule / Metric | Result | Notes |
| :--- | :---: | :--- |
| **Water Dimer AB (`STO-3G`)** | `0.0253 mHa` error | `407,808` cycles (`33.98 ms` @ 12 MHz), `1600/1600` bit-exact |
| **Water Monomer A (`STO-3G`)** | `0.0076 mHa` error | `407,808` cycles, `1600/1600` bit-exact vs. golden model |
| **Water Monomer B (`STO-3G`)** | `0.0112 mHa` error | `407,808` cycles, `1600/1600` bit-exact vs. golden model |
| **Total Hardware Bit Errors** | **`0 / 4,800`** | 100% deterministic match between RTL silicon & Python model |
| **Live `STO-3G` `SNS-MP2` Drift** | `0.00614 kcal/mol` | `16-bit FPGA` (`+3.81693 kcal/mol`) vs. `Float64` (`+3.81080 kcal/mol`) |
| **DESRES `2xO` `SNS-MP2` (`Float64`)** | `-0.029849 kcal/mol` | Error vs. `CCSD(T)/CBS` (`-0.029775 kcal/mol`): `0.0001 kcal/mol` |
| **DESRES `2xO` `SNS-MP2` (`16b FPGA`)** | `-0.029907 kcal/mol` | Quantization drift: **`0.000058 kcal/mol`** (`< 0.01 kcal/mol`) |

---

## Repository Structure

* `rtl/` — Synthesizable Verilog RTL (`mac16_unit.v`, `spram_pingpong.v`, `mo_bram.v`, `tensor_fsm.v`, `spi_worker.v`, `top.v`, `pico2_ice.pcf`)
* `tb/` — Icarus Verilog unit & full-chip SPI testbenches (`tb_mac16.v`, `tb_pingpong.v`, `tb_tensor_fsm.v`, `tb_top_spi.v`)
* `firmware/` — RP2350B MicroPython USB-to-SPI hardware bridge (`fpga_bridge.py`)
* `src/` — Host Python scripts:
  * `phase1_sim.py` — Bit-accurate fixed-point golden model
  * `phase3_fpga_mp2.py` — Single-dimer execution & verification on `pico2-ice`
  * `phase4_sns_mp2.py` — 3-molecule FPGA execution + DESRES `sns-mp2` neural network benchmark
* `docs/` — Generated Yosys RTL schematic & `nextpnr-ice40` silicon die floorplan SVGs
