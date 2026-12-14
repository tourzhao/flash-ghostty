const terminal = @import("../terminal/main.zig");

/// OSC 133 labels the primary prompt separately from PS2 and wrapped rows.
/// A row can keep its hint after being erased, and a right prompt can set
/// the same hint. Only draw a divider for a prompt starting at the left edge.
pub fn commandDivider(
    screen: terminal.ScreenSet.Key,
    row: terminal.page.Row,
    cells: []const terminal.page.Cell,
) bool {
    return screen == .primary and
        row.semantic_prompt == .prompt and
        !row.wrap_continuation and
        cells.len > 0 and
        cells[0].semantic_content == .prompt and
        cells[0].hasText();
}

// TODO: Test neverExtendBg function

/// Returns true if the row of this pin should never have its background
/// color extended for filling padding space in the renderer. This is
/// a set of heuristics that help making our padding look better.
pub fn neverExtendBg(
    row: terminal.page.Row,
    cells: []const terminal.page.Cell,
    styles: []const terminal.Style,
    palette: *const terminal.color.Palette,
    default_background: terminal.color.RGB,
) bool {
    // Any semantic prompts should not have their background extended
    // because prompts often contain special formatting (such as
    // powerline) that looks bad when extended.
    switch (row.semantic_prompt) {
        .prompt, .prompt_continuation => return true,
        .none => {},
    }

    for (0.., cells) |x, *cell| {
        // If any cell has a default background color then we don't
        // extend because the default background color probably looks
        // good enough as an extension.
        switch (cell.content_tag) {
            // If it is a background color cell, we check the color.
            .bg_color_palette, .bg_color_rgb => {
                const s: terminal.Style = if (cell.hasStyling()) styles[x] else .{};
                const bg = s.bg(cell, palette) orelse return true;
                if (bg.eql(default_background)) return true;
            },

            // If its a codepoint cell we can check the style.
            .codepoint, .codepoint_grapheme => {
                // For codepoint containing, we also never extend bg
                // if any cell has a powerline glyph because these are
                // perfect-fit.
                switch (cell.codepoint()) {
                    // Powerline
                    0xE0B0...0xE0C8,
                    0xE0CA,
                    0xE0CC...0xE0D2,
                    0xE0D4,
                    => return true,

                    else => {},
                }

                // Never extend a cell that has a default background.
                // A default background is applied if there is no background
                // on the style or the explicitly set background
                // matches our default background.
                const s: terminal.Style = if (cell.hasStyling()) styles[x] else .{};
                const bg = s.bg(cell, palette) orelse return true;
                if (bg.eql(default_background)) return true;
            },
        }
    }

    return false;
}

fn expectCommandDividers(state: *const terminal.RenderState, expected: []const usize) !void {
    const testing = @import("std").testing;
    const rows = state.row_data.slice();
    var count: usize = 0;
    for (rows.items(.raw), rows.items(.cells), 0..) |row, cells, y| {
        if (!commandDivider(state.screen, row, cells.slice().items(.raw))) continue;
        try testing.expect(count < expected.len);
        try testing.expectEqual(expected[count], y);
        count += 1;
    }
    try testing.expectEqual(expected.len, count);
}

test "FLASH-Ghostty command dividers distinguish prompts from output and continuations" {
    const testing = @import("std").testing;
    const alloc = testing.allocator;
    var t = try terminal.Terminal.init(testing.io, alloc, .{ .cols = 12, .rows = 8 });
    defer t.deinit(alloc);
    var stream = t.vtStream();
    defer stream.deinit();
    var state: terminal.RenderState = .empty;
    defer state.deinit(alloc);

    stream.nextSlice("$ output\r\n" ++
        "\x1b]133;A;cl=line\x07$ \x1b]133;B\x07a very long command\r\n" ++
        "\x1b]133;P;k=s\x07> \x1b]133;B\x07more\r\n" ++
        "\x1b]133;C\x07$ output\r\n" ++
        "\x1b[9G\x1b]133;P;k=r\x07rhs\r\n" ++
        "\x1b]133;D;0\x07\x1b]133;A\x07$ \x1b]133;B\x07");
    try state.update(alloc, &t);
    try expectCommandDividers(&state, &.{ 1, 6 });

    stream.nextSlice("\r\x1b[2K");
    try state.update(alloc, &t);
    try expectCommandDividers(&state, &.{1});
}

test "FLASH-Ghostty command dividers follow scrollback, reflow and alternate screen" {
    const testing = @import("std").testing;
    const alloc = testing.allocator;
    var t = try terminal.Terminal.init(testing.io, alloc, .{ .cols = 12, .rows = 4 });
    defer t.deinit(alloc);
    var stream = t.vtStream();
    defer stream.deinit();
    var state: terminal.RenderState = .empty;
    defer state.deinit(alloc);

    stream.nextSlice("one\r\n\x1b]133;A\x07$ \x1b]133;B\x07echo abc\r\n\x1b]133;C\x07abc\r\ntwo\r\nend");
    try state.update(alloc, &t);
    try expectCommandDividers(&state, &.{0});
    t.scrollViewport(.top);
    try state.update(alloc, &t);
    try expectCommandDividers(&state, &.{1});

    try t.resize(alloc, .{ .cols = 6, .rows = 6 });
    try state.update(alloc, &t);
    try expectCommandDividers(&state, &.{1});
    stream.nextSlice("\x1b[?1049h\x1b[2;1H\x1b]133;A\x07$ ");
    try state.update(alloc, &t);
    try expectCommandDividers(&state, &.{});
    stream.nextSlice("\x1b[?1049l");
    try state.update(alloc, &t);
    try expectCommandDividers(&state, &.{1});
}
