from pathlib import Path

p = Path('E:/uefi/repo/boot/opencore/Platform/OpenDuet/Sm8750Usb.h')
s = p.read_text(encoding='utf-8')
old = """	error = sm8750_spmi_apid(s, ppid, &apid);
	if (error) {
		return error;
	}
	error = sm8750_spmi_read_reg(s, apid, SM8750_RPTR_STATUS, &status);
	if (!error) {
		error = sm8750_spmi_read_reg(s, apid, SM8750_RPTR_EN_CTL1, &ctl);
	}
	if (error) {
		SM8750_LOG("SM8750 USB: eUSB2 repeater does not answer, error code", (uint32_t)error);
		return error;
	}"""
new = """	error = sm8750_spmi_apid(s, ppid, &apid);
	if (error) {
		SM8750_LOG("SM8750 USB: eUSB2 repeater could not be read (SPMI APID), left as the bootloader set it; error code",
		           (uint32_t)error);
		return SM8750_OK;
	}
	error = sm8750_spmi_read_reg(s, apid, SM8750_RPTR_STATUS, &status);
	if (!error) {
		error = sm8750_spmi_read_reg(s, apid, SM8750_RPTR_EN_CTL1, &ctl);
	}
	if (error) {
		SM8750_LOG("SM8750 USB: eUSB2 repeater status could not be read over SPMI, left as the bootloader set it; error code",
		           (uint32_t)error);
		return SM8750_OK;
	}"""
assert old in s
s = s.replace(old, new)
# comment above the section explaining the policy
oldc = """/* Everything here follows Linux drivers/spmi/spmi-pmic-arb.c (v7: core VERSION 0x70020000, APID map at core+0x2000,
 * owner table at cnfg+4*apid, read/write channel at chnls+0x1000*apid, observer channel at obsrvr+0x20*apid, command
 * (opcode << 27) | (low address byte << 4) | byte count) and phy-qcom-eusb2-repeater.c. Only the repeater's own
 * 256-byte window is touched. When the repeater is already on and OK nothing is written. */"""
newc = """/* Everything here follows Linux drivers/spmi/spmi-pmic-arb.c (v7: core VERSION 0x70020000, APID map at core+0x2000,
 * owner table at cnfg+4*apid, read/write channel at chnls+0x1000*apid, observer channel at obsrvr+0x20*apid, command
 * (opcode << 27) | (low address byte << 4) | byte count) and phy-qcom-eusb2-repeater.c. Only the repeater's own
 * 256-byte window is touched. When the repeater is already on and OK nothing is written. If SPMI cannot be read at all,
 * the repeater is left as the bootloader set it and the port still comes up (a boot where the bootloader did not use USB
 * then has no repeater, and the log says why); once read as not up, a failed initialisation is an error of the port. */"""
assert oldc in s
s = s.replace(oldc, newc)
p.write_text(s, encoding='utf-8')

p = Path('E:/uefi/repo/boot/opencore/Utilities/tests/sm8750/test_sm8750_usb.c')
s = p.read_text(encoding='utf-8')
# rewrite test_spmi_failures expectations for read-stage errors being non-fatal
s = s.replace('''	error = bringup_with_spmi(&cfg, &spmi);
	check(error == SM8750_ERR_SPMI_VERSION, "spmi version: a non-v7 arbiter is refused");
	check(logged("SPMI arbiter is not the v7"), "spmi version: logged");
	check((raw(TCSR + 0x2000u) & 1u) == 0u && (raw(GCC + 0x39018u) & 1u) == 0u, "spmi version: rollback undid clocks/GDSC");''',
'''	error = bringup_with_spmi(&cfg, &spmi);
	check(error == SM8750_OK, "spmi version: a non-v7 arbiter leaves the repeater to the bootloader, port still comes up");
	check(logged("SPMI arbiter is not the v7"), "spmi version: logged");
	check(logged("eUSB2 repeater could not be read (SPMI APID)"), "spmi version: logged as left as the bootloader set it");
	check((raw(TCSR + 0x2000u) & 1u) == 1u && (raw(GCC + 0x39018u) & 1u) == 1u && (raw(PHY + 0x54u) & 0x77u) == 0x63u,
	      "spmi version: PHY and clocks still brought up");
	sm8750_usb_shutdown();''')
s = s.replace('''	error = bringup_with_spmi(&cfg, &spmi);
	check(error == SM8750_ERR_SPMI_APID, "spmi apid: no APID of our EE for the PPID is an error");
	check(logged("no SPMI APID of this EE"), "spmi apid: logged");''',
'''	error = bringup_with_spmi(&cfg, &spmi);
	check(error == SM8750_OK, "spmi apid: no APID of our EE leaves the repeater to the bootloader");
	check(logged("no SPMI APID of this EE"), "spmi apid: logged");
	sm8750_usb_shutdown();''')
s = s.replace('''	error = bringup_with_spmi(&cfg, &spmi);
	check(error == SM8750_ERR_SPMI_TIMEOUT, "spmi timeout: a channel that never reports DONE times out");
	check(logged("SPMI"), "spmi timeout: logged");''',
'''	error = bringup_with_spmi(&cfg, &spmi);
	check(error == SM8750_OK, "spmi timeout: a read that times out leaves the repeater to the bootloader");
	check(logged("eUSB2 repeater status could not be read over SPMI"), "spmi timeout: logged");
	sm8750_usb_shutdown();''')
s = s.replace('''	error = bringup_with_spmi(&cfg, &spmi);
	check(error == SM8750_ERR_SPMI_FAIL, "spmi fail: a failed transaction is an error");
	check(logged("SPMI"), "spmi fail: logged");''',
'''	error = bringup_with_spmi(&cfg, &spmi);
	check(error == SM8750_OK, "spmi fail: a failed read leaves the repeater to the bootloader");
	check(logged("eUSB2 repeater status could not be read over SPMI"), "spmi fail: logged");
	sm8750_usb_shutdown();''')
p.write_text(s, encoding='utf-8')
print('ok')
