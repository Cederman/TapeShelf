// SPDX-License-Identifier: GPL-2.0-or-later
// Exercise the real private parser without opening hardware or exporting test APIs.
#include "../Vendor/libevc/evc.c"
#include <assert.h>

static void lines(evc *e, int id, int count) {
    uint8_t input[4 + LINE_BYTES] = {0xff, 0, 0, id == 1 ? 0x80 : 0xc0};
    memset(input + 4, id, LINE_BYTES);
    for (int i = 0; i < count; ++i) {
        size_t split = (size_t)i % sizeof(input);
        parse_video(e, input, split);
        parse_video(e, input + split, sizeof(input) - split);
    }
}

int main(void) {
    evc e = {.std = EVC_STD_PAL, .line_pos = -1};
    e.frame = calloc(MAX_HEIGHT, LINE_BYTES);
    assert(e.frame);
    set_geometry(&e);
    for (int i = 0; i < 25; ++i) {
        lines(&e, 1, 290);
        lines(&e, 2, 290);
    }
    assert(e.st.frames == 25 && e.st.incomplete_frames == 0);
    assert(e.st.f1_lines == 7250 && e.st.f2_lines == 7250);
    assert(e.st.f1_runs == 25 && e.st.f2_runs == 24);
    assert(e.st.long_runs == 0 && e.st.short_runs == 0);
    for (int row = 0; row < MAX_HEIGHT; row++)
        assert(e.frame[row * LINE_BYTES] == (row % 2) + 1);
    // Repeated same-ID groups form one long run. No invented second field.
    lines(&e, 1, 290);
    lines(&e, 1, 290);
    assert(e.st.frames == 25);
    lines(&e, 2, 290);
    assert(e.st.long_runs == 1 && e.st.frames == 26);
    lines(&e, 1, 250);
    lines(&e, 2, 280);
    lines(&e, 1, 1);
    assert(e.st.short_runs == 2 && e.st.incomplete_frames == 1 && e.st.frames == 27);
    const uint8_t empty[] = {0xff, 0, 0, 0x80, 0xff, 0, 0, 0x90};
    for (size_t i = 0; i < sizeof(empty); i++) parse_video(&e, empty + i, 1);
    assert(e.st.empty_lines == 1 && e.run_lines == 1 && e.line_pos == -1);
    const uint8_t low[] = {0xff, 0, 0, 0x40, 0xff, 0, 0, 0x50};
    parse_video(&e, low, sizeof(low));
    assert(e.st.low_tag_lines == 0 && e.field == 1 && e.line_pos == -1);
    e.probing_blue = 1;
    for (size_t i = 0; i < sizeof(low); i++) parse_video(&e, low + i, 1);
    assert(e.st.low_tag_lines == 1 && e.field == 2 && e.st.empty_lines == 2);
    const uint8_t lowFirst[] = {0xff, 0, 0, 0x00};
    parse_video(&e, lowFirst, sizeof(lowFirst));
    assert(e.field == 1 && e.line_pos == 0 && e.st.low_tag_lines == 2);
    puts("PASS low-bit line tags and split empty line only in the opt-in decoder test.");
    free(e.frame);
    puts("PASS simulated PAL weaving, padded lines, repeated field IDs, short fields and a split empty line.");
}
