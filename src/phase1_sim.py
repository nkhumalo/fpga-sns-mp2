import numpy as np
from pyscf import gto, scf, mp

# 1. Setup Water Dimer (STO-3G: 14 basis functions, 10 occupied orbitals)
mol = gto.M(
    atom='''
    O -1.4  0.0  0.0
    H -1.8  0.7  0.0
    H -1.8 -0.7  0.0
    O  1.4  0.0  0.0
    H  1.8  0.0  0.7
    H  1.8  0.0 -0.7
    ''',
    basis='sto-3g',
    verbose=0
)

mf = scf.RHF(mol).run() # mean field
pt = mp.MP2(mf).run()  # pertubation theory

mo_coeff = mf.mo_coeff
mo_energy = mf.mo_energy
eri_ao = mol.intor('int2e')  # shape: (14, 14, 14, 14)
nocc = mol.nelectron // 2    # 10 doubly-occupied orbitals

# 2. Dynamic Range Quantization Helper (Float64 <-> Int16)
def quantize_int16(tensor):
    """
    Argument: tensor (np.array of floating pt numbers from electron repulsion)
    Description: scales largest number to 16-bit max. then 
                 proportionately scales other numbers to maintain max precision
                 on the pico-ice fpga 
    Output: tensor with scaled values and the scale used to get tensor
            appropiate for pico-ice fpga
    """
    max_val = np.max(np.abs(tensor))
    print(f"This is max_val:{max_val}.")
    if max_val == 0:
        return np.zeros_like(tensor, dtype=np.int16), 1.0
    scale = 32767.0 / max_val
    return np.round(tensor * scale).astype(np.int16), scale

quantize_test = quantize_int16(np.array([-40.0, 10.5, 0.25]))
print(f"This is a test of the quantize_int16: {quantize_test}")

# Hardware MAC Simulation: 16-bit x 16-bit -> 32-bit signed accumulator, then requantize to 16-bit
def hardware_mac_stage(tensor_int16, mo_int16, tensor_scale, mo_scale, axis):
    """
    Argument(s): tensor_int16 (4D electron repulsion tensor), 
                 mo_int16 (2D MO weight matrix), 
                 tensor_scale (scale factor to obtain fpga appropiate tensor),
                 mo_scale (scale factor to obtain fpga appropiate matrix),
                 axis tensor dimension for dot product)
    Description: multiplies and accumulates two 16-bit integer
    inputs into a 32-bit accumulator (SB_MAC16), then right-shifts the 32-bit
    results back down to 16-bit integers to fit in on-chip SRAM
    Output: tuple[np.ndarray, float, int]
    
    """
    accum_int32 = np.tensordot(         # 16 x 16 int32 stored in accumulator
        tensor_int16.astype(np.int32),
        mo_int16.astype(np.int32),
        axes=([axis], [0])
    )
    #print(f"this is accum32 : {accum_int32}")
    # Move contracted MO index back into position or keep sequential order
    # Note: tensordot appends the new axis at the end; doing 4 times on axis=0 cycles (p,q,r,s) -> (i,j,k,l)!
    
    # Requantize 32-bit accumulator output back to 16-bit SPRAM storage
    # Real FPGA equivalent: arithmetic right-shift (>>> shift_bits), or host/MCU block-floating rescale
    max_acc = np.max(np.abs(accum_int32))
    shift_bits = max(0, int(np.ceil(np.log2(max_acc / 32767.0)))) if max_acc > 0 else 0
    
    requantized_int16 = np.right_shift(accum_int32, shift_bits).astype(np.int16)
    new_scale = (tensor_scale * mo_scale) / (2 ** shift_bits)
    return requantized_int16, new_scale, shift_bits


hardware_test = hardware_mac_stage(np.array([-32767,   8601,    205]), np.array([12, 12, 12]), np.float64(819.175), 1000, 0)



# 3. Execute 4 Sequential O(N^5) Quarter-Transformations (Exact FPGA Pipeline)
# eri_q, eri_scale = quantize_int16(eri_ao)
# mo_q, mo_scale = quantize_int16(mo_coeff)

# # Note: For MP2, we only need (i, a | j, b) where i,j are occupied (10) and a,b are virtual (4)!
# # Slicing MO coefficients into occupied & virtual cuts FPGA compute & RAM by >70%!
# mo_occ_q, occ_scale = quantize_int16(mo_coeff[:, :nocc])
# mo_vir_q, vir_scale = quantize_int16(mo_coeff[:, nocc:])

# # Pass 1: (p,q,r,s) x C_pi -> (q,r,s,i)
# t1, s1, sh1 = hardware_mac_stage(eri_q, mo_occ_q, eri_scale, occ_scale, axis=0)
# # Pass 2: (q,r,s,i) x C_qa -> (r,s,i,a)
# t2, s2, sh2 = hardware_mac_stage(t1, mo_vir_q, s1, vir_scale, axis=0)
# # Pass 3: (r,s,i,a) x C_rj -> (s,i,a,j)
# t3, s3, sh3 = hardware_mac_stage(t2, mo_occ_q, s2, occ_scale, axis=0)
# # Pass 4: (s,i,a,j) x C_sb -> (i,a,j,b)
# iajb_int16, final_scale, sh4 = hardware_mac_stage(t3, mo_vir_q, s3, vir_scale, axis=0)

# eri_iajb_hw = iajb_int16.astype(np.float64) / final_scale

# # 4. Compute MP2 Opposite-Spin (OS) & Same-Spin (SS) Correlation Energies
# e_occ = mo_energy[:nocc]
# e_vir = mo_energy[nocc:]
# # Energy denominator: e_i + e_j - e_a - e_b
# denom = e_occ[:, None, None, None] - e_vir[None, :, None, None] + \
#         e_occ[None, None, :, None] - e_vir[None, None, None, :]

# # Exact Float64 Reference (ia|jb)
# eri_iajb_ref = np.einsum('pi,qa,rj,sb,pqrs->iajb',
#                          mo_coeff[:, :nocc], mo_coeff[:, nocc:],
#                          mo_coeff[:, :nocc], mo_coeff[:, nocc:], eri_ao)

# def calc_mp2_spin_components(iajb, d):
#     # Opposite-Spin: sum_{iajb} (ia|jb)^2 / denom
#     e_os = np.sum((iajb ** 2) / d)
#     # Same-Spin: sum_{iajb} (ia|jb) * [(ia|jb) - (ib|ja)] / denom
#     ibja = np.swapaxes(iajb, 1, 3)
#     e_ss = np.sum(iajb * (iajb - ibja) / d)
#     return e_os, e_ss, e_os + e_ss

# os_ref, ss_ref, tot_ref = calc_mp2_spin_components(eri_iajb_ref, denom)
# os_hw, ss_hw, tot_hw = calc_mp2_spin_components(eri_iajb_hw, denom)

# print(f"Bit-shifts per stage: [{sh1}, {sh2}, {sh3}, {sh4}]")
# print(f"PySCF Native MP2 Total:  {pt.e_corr:.8f} Ha")
# print(f"Float64 Ref  MP2 Total:  {tot_ref:.8f} Ha (OS: {os_ref:.6f}, SS: {ss_ref:.6f})")
# print(f"16-bit FPGA  MP2 Total:  {tot_hw:.8f} Ha (OS: {os_hw:.6f}, SS: {ss_hw:.6f})")
# print(f"Absolute MP2 Error:      {abs(tot_ref - tot_hw)*1000:.4f} mHa")