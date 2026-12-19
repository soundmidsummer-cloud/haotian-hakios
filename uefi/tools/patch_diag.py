from pathlib import Path

p = Path('E:/uefi/repo/boot/opencore/Platform/OpenDuet/Sm8750Usb.h')
s = p.read_text(encoding='utf-8')

# 1. compile-time diag switch
old = """enum sm8750_usb_status {
"""
new = """/* Test-only build (diagnostic kit): before the normal bring-up, force the USB30 GDSC off and the eUSB2 repeater
 * unenabled, so the GDSC power-on and the repeater write/tune/poll branches are exercised on silicon. Off in the
 * normal build; a diagnostic one compiles this file with SM8750_USB_DIAG=1. */
#ifndef SM8750_USB_DIAG
#define SM8750_USB_DIAG 0
#endif

enum sm8750_usb_status {
"""
assert old in s
s = s.replace(old, new, 1)

# 2. GDSC force-off hook
old = """	if (cfg & SM8750_GDSC_CFG_POWER_UP) {
		SM8750_LOG("SM8750 USB: USB30 primary GDSC was already on, CFG_GDSCR", cfg);
"""
new = """#if SM8750_USB_DIAG
	if (cfg & SM8750_GDSC_CFG_POWER_UP) {
		SM8750_LOG("SM8750 USB: DIAG forcing USB30 primary GDSC off, CFG_GDSCR", cfg);
		error = sm8750_update(sm8750.gcc, sm8750.gcc_size, SM8750_GCC_USB30_PRIM_GDSCR, SM8750_GDSC_RETAIN_FF,
		                      SM8750_GDSC_SW_COLLAPSE, NULL, &bad);
		if (error) {
			SM8750_LOG("SM8750 USB: DIAG GDSC collapse did not read back, read", bad);
			return SM8750_ERR_GDSC_READBACK;
		}
		if (sm8750_poll(sm8750.gcc, sm8750.gcc_size, SM8750_GCC_USB30_PRIM_CFG_GDSCR, SM8750_GDSC_CFG_POWER_DOWN,
		                SM8750_GDSC_CFG_POWER_DOWN, 5000, &last) != 1) {
			SM8750_LOG("SM8750 USB: DIAG GDSC did not power down, CFG_GDSCR", last);
			return SM8750_ERR_GDSC_TIMEOUT;
		}
		SM8750_LOG("SM8750 USB: DIAG USB30 primary GDSC forced off, CFG_GDSCR", last);
		error = sm8750_read(sm8750.gcc, sm8750.gcc_size, SM8750_GCC_USB30_PRIM_CFG_GDSCR, &cfg);
		if (error) {
			return error;
		}
	}
#endif
	if (cfg & SM8750_GDSC_CFG_POWER_UP) {
		SM8750_LOG("SM8750 USB: USB30 primary GDSC was already on, CFG_GDSCR", cfg);
"""
assert old in s
s = s.replace(old, new, 1)

# 3. repeater force-off hook
old = """	if ((status & SM8750_RPTR_STATUS_OK) && (ctl & SM8750_RPTR_EN)) {
		SM8750_LOG("SM8750 USB: eUSB2 repeater already enabled and OK, left as the bootloader set it, EN_CTL1|STATUS",
		           ((uint64_t)ctl << 8) | status);
		return SM8750_OK;
	}
"""
new = """#if SM8750_USB_DIAG
	/* test-only: put the repeater back to unenabled so the write / tune / clear / poll branch runs here */
	SM8750_LOG("SM8750 USB: DIAG forcing eUSB2 repeater off, EN_CTL1|STATUS", ((uint64_t)ctl << 8) | status);
	error = sm8750_repeater_write(s, apid, SM8750_RPTR_EN_CTL1, 0);
	if (!error) {
		error = sm8750_spmi_read_reg(s, apid, SM8750_RPTR_EN_CTL1, &ctl);
	}
	if (!error) {
		error = sm8750_spmi_read_reg(s, apid, SM8750_RPTR_STATUS, &status);
	}
	if (error) {
		SM8750_LOG("SM8750 USB: DIAG forcing the eUSB2 repeater off failed, error code", (uint32_t)error);
		return error;
	}
	SM8750_LOG("SM8750 USB: DIAG eUSB2 repeater forced off, EN_CTL1|STATUS", ((uint64_t)ctl << 8) | status);
#endif
	if ((status & SM8750_RPTR_STATUS_OK) && (ctl & SM8750_RPTR_EN)) {
		SM8750_LOG("SM8750 USB: eUSB2 repeater already enabled and OK, left as the bootloader set it, EN_CTL1|STATUS",
		           ((uint64_t)ctl << 8) | status);
		return SM8750_OK;
	}
"""
assert old in s
s = s.replace(old, new, 1)

p.write_text(s, encoding='utf-8')

# --- harness compile-time adaptation ---
p = Path('E:/uefi/repo/boot/opencore/Utilities/tests/sm8750/test_sm8750_usb.c')
s = p.read_text(encoding='utf-8')
old = """	check(logged("eUSB2 repeater already enabled and OK"), "success: an already-up repeater is left alone");
	check(spmi_rw_writes == 0, "success: no SPMI write when the repeater is already enabled and OK");
"""
new = """#if SM8750_USB_DIAG
	check(logged("DIAG forcing USB30 primary GDSC off"), "diag: GDSC was forced off before the power-on branch");
	check(logged("DIAG USB30 primary GDSC forced off"), "diag: GDSC reported power down");
	check(logged("DIAG forcing eUSB2 repeater off"), "diag: repeater was forced off before initialisation");
	check(logged("DIAG eUSB2 repeater forced off"), "diag: repeater reported unenabled");
	check(logged("eUSB2 repeater is not up, initializing it"), "diag: the repeater initialisation branch ran");
	check(logged("eUSB2 repeater initialized and OK"), "diag: the repeater was initialized and is OK");
	check(spmi_rw_writes > 0, "diag: SPMI writes were used to force and re-initialise the repeater");
#else
	check(logged("eUSB2 repeater already enabled and OK"), "success: an already-up repeater is left alone");
	check(spmi_rw_writes == 0, "success: no SPMI write when the repeater is already enabled and OK");
#endif
"""
assert old in s
s = s.replace(old, new, 1)
p.write_text(s, encoding='utf-8')
print('patched diag hooks')
