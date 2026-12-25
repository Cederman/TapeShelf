// SPDX-License-Identifier: GPL-2.0-or-later
// Exercise the real register operations against a simulated decoder.
#include <assert.h>
#include <libusb.h>
#include <string.h>
static uint32_t htl, pll;
static uint32_t luma, chroma;
static int calls, writes, fail_once, fail_from, ignore_once;
static int LIBUSB_CALL simulate(libusb_device_handle *h, uint8_t type, uint8_t req, uint16_t value,
                                uint16_t addr, unsigned char *data, uint16_t len, unsigned int timeout) {
    assert(h && (value >> 9) == 0x44 && timeout == 1000);
    uint8_t *p;
    if (addr == 0x498 || addr == 0x494) {
        assert(len == 4);
        p = (uint8_t *)(addr == 0x498 ? &htl : &pll);
    } else {
        assert((addr >= 0x414 && addr <= 0x415) || (addr >= 0x420 && addr <= 0x422));
        assert(type == 0xc0 ? (len == 4 && addr % 4 == 0) : len == 1);
        p = (uint8_t *)(addr < 0x420 ? &luma : &chroma) + addr % 4;
    }
    ++calls;
    if (calls == fail_once || (fail_from && calls >= fail_from)) return LIBUSB_ERROR_IO;
    if (type == 0xc0) {
        assert(req == 4);
        memcpy(data, p, 4);
    } else {
        assert(type == 0x40 && req == 0);
        if (calls != ignore_once) memcpy(p, data, len);
        ++writes;
    }
    return len;
}
#define libusb_control_transfer simulate
#include "../Vendor/libevc/evc.c"

int main(void) {
    evc e = {.h=(libusb_device_handle*)(uintptr_t)1, .claimed_video=1, .bcd_device=0x4002,
             .std=EVC_STD_PAL, .input=EVC_INPUT_COMPOSITE, .verbose=-1};
    evc_timing t = {0};
    const uint32_t a = 0x12376543, b = 0x5678abcd;
    htl = a; pll = b;
    assert(evc_timing_read(&e, &t) == 0 && t.htl == a && t.pll == b && !writes);
    e.bcd_device = 0x4001;
    assert(evc_timing_set(&e, 1, &t) == -1 && calls == 2);
    e.bcd_device = 0x4002; e.std = EVC_STD_NTSC;
    assert(evc_timing_set(&e, 1, &t) == -1 && calls == 2);
    e.std = EVC_STD_PAL; e.input = EVC_INPUT_SVIDEO;
    assert(evc_timing_set(&e, 1, &t) == -1 && calls == 2);
    e.input = EVC_INPUT_COMPOSITE;
    assert(evc_timing_set(&e, 1, &t) == 0 && t.alternative && writes == 2);
    assert(htl == 0x12300802 && pll == 0x56781000);
    assert(evc_timing_set(&e, 1, &t) == 0 && t.alternative && writes == 2);
    assert(evc_timing_set(&e, 0, &t) == 0 && !t.alternative && !e.timing_pending);
    assert(htl == a && pll == b && writes == 4);
    for (int i=1; i<=6; ++i) {
        calls = writes = 0; fail_once = i;
        assert(evc_timing_set(&e, 1, &t) == -1);
        assert(htl == a && pll == b && !e.timing_pending);
        assert(i > 2 || !writes);
    }
    calls = fail_once = 0; ignore_once = 4;
    assert(evc_timing_set(&e, 1, &t) == -1 && htl == a && pll == b && !e.timing_pending);
    calls = ignore_once = 0; fail_from = 4;
    assert(evc_timing_set(&e, 1, &t) == -2 && e.timing_pending);
    fail_from = 0;
    assert(evc_timing_set(&e, 0, &t) == 0 && !e.timing_pending && htl == a && pll == b);
    puts("PASS timing comparison, hardware guard, unchanged upper bits, read-back, recovery and all six transfer failures.");
    luma = 0x00108000; chroma = 0x3d008080;
    evc_picture orig = {128,128,128,0}, other = {120,112,118,-4}, read = {0};
    assert(evc_picture_read(&e, &read) == 0 && same_picture(read, orig));
    assert(evc_picture_apply(&e, &other, &read) == 0 && same_picture(read, other));
    assert(luma == 0x001070f8 && chroma == 0x3dfc7676);
    assert(evc_picture_restore(&e, &read) == 0 && same_picture(read, orig));
    for (int i=1; i<=9; ++i) {
        calls = writes = 0; fail_once = i;
        assert(evc_picture_apply(&e, &other, &read) == -1);
        assert(luma == 0x00108000 && chroma == 0x3d008080 && !e.picture_pending);
        assert(i > 2 || !writes);
    }
    calls = writes = fail_once = 0;
    evc_picture reduced = {128,112,128,0};
    assert(evc_picture_apply(&e, &reduced, &read) == 0 && same_picture(read, reduced) && writes == 1);
    assert(evc_picture_apply(&e, &orig, &read) == 0 && !e.picture_pending && writes == 2);
    puts("PASS picture controls, independent contrast, paired saturation, signed hue and brightness, all failure points.");
}
