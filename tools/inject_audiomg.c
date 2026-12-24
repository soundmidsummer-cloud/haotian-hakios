/*
 * libhakios-audiomg.dylib: Pure-C, zero-Foundation, zero-ObjC MobileGestalt Exclaves
 * disable hook injected into audiomxd at launch.
 *
 * Why a separate pure-C dylib instead of libhakios-calls.dylib or HakiosAudio.driver alone:
 * - HakiosAudio.driver is dlopen()ed by CoreAudio HAL *after* MediaExperience.framework
 *   has already run its dispatch_once for ExclaveCapability / AudioExclaveMicInputCapability,
 *   caching TRUE and stalling VoiceMemos before Codec StartIO is ever called.
 * - Injecting Foundation/ObjC (libhakios-calls.dylib) into audiomxd breaks CoreAudio HAL
 *   speaker bringup on iOS 26.6.2 (23G90).
 * - Linking ONLY CoreFoundation matches HakiosAudio.driver's exact dependency footprint,
 *   runs before main() / MediaExperience dispatch_once, and uses zero hardcoded OS offsets.
 */
#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <libkern/OSCacheControl.h>
#include <mach/mach.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
#if __has_feature(ptrauth_calls)
#include <ptrauth.h>
#endif

static void
say(const char *fmt, ...)
{
	char line[320];
	int n = snprintf(line, sizeof(line), "hakios-audiomg: %s[%d]: ", getprogname(), getpid());
	va_list ap;

	va_start(ap, fmt);
	n += vsnprintf(line + n, sizeof(line) - (size_t)n, fmt, ap);
	va_end(ap);
	if (n > (int)sizeof(line) - 2) {
		n = (int)sizeof(line) - 2;
	}
	line[n++] = '\n';
	int fd = open("/dev/console", O_WRONLY | O_NOCTTY | O_NONBLOCK);
	if (fd >= 0) {
		(void)write(fd, line, (size_t)n);
		close(fd);
	}
}

typedef CFTypeRef (*mg_copy_fn)(CFStringRef, void *);
typedef CFTypeRef (*mg_copy_err_fn)(CFStringRef, void *, int *);
typedef Boolean (*mg_bool_fn)(CFStringRef);
typedef int32_t (*mg_s32_fn)(CFStringRef, int32_t);
typedef Boolean (*mg_valid_fn)(CFStringRef);

static mg_copy_err_fn g_orig_copy_err;
static mg_copy_fn g_got_copy;
static mg_copy_err_fn g_got_copy_err;
static mg_bool_fn g_got_bool;
static mg_s32_fn g_got_s32;
static mg_valid_fn g_got_valid;
static unsigned g_logged_mask;

static bool
key_eq(CFStringRef key, CFStringRef want)
{
	return key != NULL && CFGetTypeID(key) == CFStringGetTypeID() && CFEqual(key, want);
}

static bool
is_false_key(CFStringRef key, unsigned *bit_out)
{
	if (key_eq(key, CFSTR("AudioExclaveMicInputCapability"))) { *bit_out = 1u << 0; return true; }
	if (key_eq(key, CFSTR("ExclaveCapability"))) { *bit_out = 1u << 1; return true; }
	if (key_eq(key, CFSTR("DeviceSupportsAOP"))) { *bit_out = 1u << 2; return true; }
	if (key_eq(key, CFSTR("IsVirtualDevice"))) { *bit_out = 1u << 3; return true; }
	return false;
}

static void
log_once(unsigned bit, const char *what)
{
	if ((__atomic_fetch_or(&g_logged_mask, bit, __ATOMIC_RELAXED) & bit) == 0) {
		say("MG %s", what);
	}
}

static CFTypeRef
patch_cf(CFStringRef key, CFTypeRef res, int *err)
{
	unsigned bit = 0;

	if (is_false_key(key, &bit)) {
		log_once(bit, bit == 1u ? "AudioExclaveMicInputCapability -> NO" :
		    bit == 2u ? "ExclaveCapability -> NO" :
		    bit == 4u ? "DeviceSupportsAOP -> NO" : "IsVirtualDevice -> NO");
		if (res != NULL) CFRelease(res);
		if (err != NULL) *err = 0;
		return CFRetain(kCFBooleanFalse);
	}
	if (key_eq(key, CFSTR("MicrophoneCount"))) {
		int32_t cur = 0;
		if (res == NULL || CFGetTypeID(res) != CFNumberGetTypeID() ||
		    !CFNumberGetValue((CFNumberRef)res, kCFNumberSInt32Type, &cur) || cur <= 0) {
			const int32_t v = 4;
			log_once(1u << 4, "MicrophoneCount -> 4");
			if (res != NULL) CFRelease(res);
			if (err != NULL) *err = 0;
			return CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &v);
		}
	}
	return res;
}

static Boolean
hook_bool_tramp(CFStringRef key)
{
	unsigned bit = 0;

	if (is_false_key(key, &bit)) {
		log_once(bit, bit == 1u ? "AudioExclaveMicInputCapability -> NO" :
		    bit == 2u ? "ExclaveCapability -> NO" :
		    bit == 4u ? "DeviceSupportsAOP -> NO" : "IsVirtualDevice -> NO");
		return 0;
	}
	CFTypeRef res = g_orig_copy_err ? g_orig_copy_err(key, NULL, NULL) : NULL;
	Boolean yes = (res != NULL && res == kCFBooleanTrue);
	if (res != NULL) CFRelease(res);
	return yes;
}

static CFTypeRef
hook_got_copy(CFStringRef key, void *arg1)
{
	CFTypeRef res = g_got_copy ? g_got_copy(key, arg1) : NULL;
	return patch_cf(key, res, NULL);
}

static CFTypeRef
hook_got_copy_err(CFStringRef key, void *arg1, int *err)
{
	CFTypeRef res = g_got_copy_err ? g_got_copy_err(key, arg1, err) : NULL;
	return patch_cf(key, res, err);
}

static Boolean
hook_got_bool(CFStringRef key)
{
	unsigned bit = 0;

	if (is_false_key(key, &bit)) {
		log_once(bit, bit == 1u ? "AudioExclaveMicInputCapability -> NO" :
		    bit == 2u ? "ExclaveCapability -> NO" :
		    bit == 4u ? "DeviceSupportsAOP -> NO" : "IsVirtualDevice -> NO");
		return 0;
	}
	return g_got_bool ? g_got_bool(key) : 0;
}

static int32_t
hook_got_s32(CFStringRef key, int32_t def)
{
	int32_t res = g_got_s32 ? g_got_s32(key, def) : def;
	if (key_eq(key, CFSTR("MicrophoneCount")) && res <= 0) {
		log_once(1u << 4, "MicrophoneCount -> 4");
		return 4;
	}
	return res;
}

static Boolean
hook_got_valid(CFStringRef key)
{
	unsigned bit = 0;

	if (is_false_key(key, &bit) || key_eq(key, CFSTR("MicrophoneCount"))) {
		return 1;
	}
	return g_got_valid ? g_got_valid(key) : 0;
}

static bool
patch_branch(const char *name, const void *to)
{
	void *at = dlsym(RTLD_DEFAULT, name);
	uint64_t where, target;
	uint32_t words[4];
	vm_address_t page;
	vm_size_t len;

	if (at == NULL) return false;
#if __has_feature(ptrauth_calls)
	where = (uint64_t)(uintptr_t)ptrauth_strip(at, ptrauth_key_function_pointer);
	target = (uint64_t)(uintptr_t)ptrauth_strip(to, ptrauth_key_function_pointer);
#else
	where = (uint64_t)(uintptr_t)at;
	target = (uint64_t)(uintptr_t)to;
#endif
	if (((const volatile uint32_t *)(uintptr_t)where)[0] == 0x58000050u &&
	    ((const volatile uint32_t *)(uintptr_t)where)[1] == 0xd61f0200u) {
		return true;
	}
	{
		Dl_info i0, i1;
		if (dladdr((void *)(uintptr_t)where, &i0) && dladdr((void *)(uintptr_t)(where + 12u), &i1) &&
		    i0.dli_saddr != i1.dli_saddr) {
			say("skip %s (<16 bytes, overlaps %s)", name, i1.dli_sname ? i1.dli_sname : "?");
			return false;
		}
	}
	words[0] = 0x58000050u; /* ldr x16, #8 */
	words[1] = 0xd61f0200u; /* br x16 */
	words[2] = (uint32_t)target;
	words[3] = (uint32_t)(target >> 32);
	page = (vm_address_t)(where & ~(uint64_t)(vm_page_size - 1));
	len = (vm_size_t)(((where + sizeof(words) + vm_page_size - 1) & ~(uint64_t)(vm_page_size - 1)) - page);
	if (vm_protect(mach_task_self(), page, len, 0, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY) != KERN_SUCCESS) {
		return false;
	}
	memcpy((void *)(uintptr_t)where, words, sizeof(words));
	vm_protect(mach_task_self(), page, len, 0, VM_PROT_READ | VM_PROT_EXECUTE);
	sys_icache_invalidate((void *)(uintptr_t)where, sizeof(words));
	return true;
}

static unsigned
rebind_image(const struct mach_header_64 *h, intptr_t slide)
{
	const struct load_command *lc = (const void *)(h + 1);
	const struct segment_command_64 *linkedit = NULL;
	const struct symtab_command *symtab = NULL;
	const struct dysymtab_command *dysymtab = NULL;
	unsigned rebound = 0;

	for (uint32_t i = 0; i < h->ncmds; ++i, lc = (const void *)((const uint8_t *)lc + lc->cmdsize)) {
		if (lc->cmd == LC_SEGMENT_64 && !strcmp(((const struct segment_command_64 *)lc)->segname, SEG_LINKEDIT)) {
			linkedit = (const void *)lc;
		} else if (lc->cmd == LC_SYMTAB) {
			symtab = (const void *)lc;
		} else if (lc->cmd == LC_DYSYMTAB) {
			dysymtab = (const void *)lc;
		}
	}
	if (!linkedit || !symtab || !dysymtab) return 0;

	const uintptr_t base = (uintptr_t)slide + (uintptr_t)(linkedit->vmaddr - linkedit->fileoff);
	const struct nlist_64 *syms = (const void *)(base + symtab->symoff);
	const char *strs = (const char *)(base + symtab->stroff);
	const uint32_t *indirect = (const void *)(base + dysymtab->indirectsymoff);
	static const char *const names[5] = {
		"_MGCopyAnswer", "_MGCopyAnswerWithError", "_MGGetBoolAnswer",
		"_MGGetSInt32Answer", "_MGIsQuestionValid",
	};
	void *const hooks[5] = {
		(void *)hook_got_copy, (void *)hook_got_copy_err, (void *)hook_got_bool,
		(void *)hook_got_s32, (void *)hook_got_valid,
	};
	void **const reals[5] = {
		(void **)&g_got_copy, (void **)&g_got_copy_err, (void **)&g_got_bool,
		(void **)&g_got_s32, (void **)&g_got_valid,
	};
	const size_t ps = (size_t)getpagesize();

	lc = (const void *)(h + 1);
	for (uint32_t i = 0; i < h->ncmds; ++i, lc = (const void *)((const uint8_t *)lc + lc->cmdsize)) {
		if (lc->cmd != LC_SEGMENT_64) continue;
		const struct segment_command_64 *seg = (const void *)lc;
		const struct section_64 *sect = (const void *)(seg + 1);
		for (uint32_t s = 0; s < seg->nsects; ++s, ++sect) {
			const uint32_t type = sect->flags & SECTION_TYPE;
			if (type != S_NON_LAZY_SYMBOL_POINTERS && type != S_LAZY_SYMBOL_POINTERS) continue;
			const bool is_auth_got = strcmp(sect->sectname, "__auth_got") == 0;
			void **slots = (void **)((uintptr_t)slide + (uintptr_t)sect->addr);
			for (uint64_t k = 0; k < sect->size / sizeof(void *); ++k) {
				const uint32_t idx = indirect[sect->reserved1 + k];
				if (idx & (INDIRECT_SYMBOL_ABS | INDIRECT_SYMBOL_LOCAL)) continue;
				const char *sym = strs + syms[idx].n_un.n_strx;
				for (unsigned n = 0; n < 5; ++n) {
					if (strcmp(sym, names[n]) != 0) continue;
#if __has_feature(ptrauth_calls)
					void *signed_hook = is_auth_got
					    ? ptrauth_auth_and_resign(hooks[n], ptrauth_key_function_pointer, 0,
					        ptrauth_key_asia, &slots[k])
					    : hooks[n];
#else
					void *signed_hook = hooks[n];
#endif
					if (slots[k] == signed_hook) continue;
					const uintptr_t page = (uintptr_t)&slots[k] & ~(uintptr_t)(ps - 1);
					if (mprotect((void *)page, ps, PROT_READ | PROT_WRITE) != 0 &&
					    vm_protect(mach_task_self(), page, (vm_size_t)ps, false,
					        VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY) != KERN_SUCCESS) {
						continue;
					}
					if (*reals[n] == NULL) {
#if __has_feature(ptrauth_calls)
						*reals[n] = is_auth_got
						    ? ptrauth_auth_and_resign(slots[k], ptrauth_key_asia, &slots[k],
						        ptrauth_key_function_pointer, 0)
						    : slots[k];
#else
						*reals[n] = slots[k];
#endif
					}
					slots[k] = signed_hook;
					rebound++;
				}
			}
		}
	}
	return rebound;
}

static void
image_added(const struct mach_header *h, intptr_t slide)
{
	Dl_info info;

	if (h == NULL || h->magic != MH_MAGIC_64 || !dladdr(h, &info) || info.dli_fname == NULL) {
		return;
	}
	if (strstr(info.dli_fname, "MediaExperience.framework/") != NULL ||
	    strstr(info.dli_fname, "VirtualAudio.plugin/") != NULL ||
	    strstr(info.dli_fname, "AudioSession") != NULL ||
	    strstr(info.dli_fname, "CoreAudio") != NULL ||
	    strstr(info.dli_fname, "AudioToolbox") != NULL) {
		unsigned n = rebind_image((const struct mach_header_64 *)h, slide);
		if (n > 0) {
			say("GOT rebound %u slot(s) in %s", n, info.dli_fname);
		}
	}
}

__attribute__((constructor)) static void
audiomg_init(void)
{
	if (strcmp(getprogname(), "audiomxd") != 0 && strcmp(getprogname(), "mediaserverd") != 0) {
		return;
	}
	g_orig_copy_err = (mg_copy_err_fn)dlsym(RTLD_DEFAULT, "MGCopyAnswerWithError");
	if (g_orig_copy_err != NULL) {
		bool b = patch_branch("MGGetBoolAnswer", (const void *)hook_bool_tramp);
		say("pure-C Exclaves mic disable active (bool=%d)", b ? 1 : 0);
	}
	_dyld_register_func_for_add_image(image_added);
}
