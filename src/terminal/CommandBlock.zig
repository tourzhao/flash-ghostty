//! A temporary view of a command marked by the shell. Never retain pins or
//! text across a terminal lock. Only the checked row/identity pair escapes.
const std = @import("std");
const Terminal = @import("Terminal.zig");
const Screen = @import("Screen.zig");
const Pin = @import("PageList.zig").Pin;
const Selection = @import("Selection.zig");
const testing = std.testing;
const Block = @This();

prompt: Pin,
end: Pin,
identity: u64,
rows_before: usize,
rows_after: usize,

/// Hover reads only the visible rows and a short look-behind. Extracting
/// potentially large output is reserved for explicit user actions.
pub fn at(t: *Terminal, start: Pin, limit: usize) ?Block {
    const screen = t.screens.active;
    if (t.screens.active_key != .primary or !screen.semantic_prompt.seen or
        t.flags.mouse_event != .none) return null;

    var p = start;
    p.x = 0;
    var left = limit;
    while (p.rowAndCell().row.semantic_prompt != .prompt) {
        if (left == 0) return null;
        left -= 1;
        p = p.up(1) orelse return null;
    }
    // Erased prompts can leave a row hint. Exclude PS2s and right prompts.
    const first = p.rowAndCell().cell;
    if (first.semantic_content != .prompt or !first.hasText()) return null;
    const rows_before = limit - left;

    // Require a following prompt. This excludes a draft, running interactive
    // program or password prompt even if its command text has already echoed.
    var end = start;
    end.x = 0;
    while (end.down(1)) |next| {
        if (next.rowAndCell().row.semantic_prompt == .prompt) break;
        if (left == 0) return null;
        left -= 1;
        end = next;
    } else return null;
    end.x = end.node.cols() - 1;

    // Revalidate both page layout and command cells on a delayed menu click.
    var hash = std.hash.Wyhash.init(p.node.serial);
    hash.update(std.mem.asBytes(&p.y));
    var has_input = false;
    var row = p;
    while (true) {
        for (row.cells(.all)) |*cell| {
            if (!cell.hasText()) continue;
            if (cell.semantic_content == .input) has_input = true;
            hash.update(std.mem.asBytes(cell));
            if (cell.hasGrapheme()) {
                if (row.grapheme(cell)) |extra| hash.update(std.mem.sliceAsBytes(extra));
            }
        }
        if (row.node == end.node and row.y == end.y) break;
        row = row.down(1) orelse return null;
        if (row.rowAndCell().row.semantic_prompt == .none) break;
    }
    if (!has_input) return null;
    return .{
        .prompt = p,
        .end = end,
        .identity = hash.final(),
        .rows_before = rows_before,
        .rows_after = limit - left - rows_before,
    };
}

pub fn latest(t: *Terminal) ?Block {
    if (!t.cursorIsAtPrompt() or !t.screens.active.semantic_prompt.seen) return null;
    // Skip the current editor, including continuations. Start at the last
    // output row so a long command only requires one bounded backward scan.
    var cursor = t.screens.active.cursor.page_pin;
    cursor.x = 0;
    var it = cursor.promptIterator(.left_up, cursor.up(max_rows));
    const current = it.next() orelse return null;
    return at(t, current.up(1) orelse return null, max_rows);
}

pub const max_rows = 65536;

pub const Text = struct {
    command: [:0]const u8,
    output: ?[:0]const u8,

    pub fn deinit(self: Text, alloc: std.mem.Allocator) void {
        alloc.free(self.command);
        if (self.output) |out| alloc.free(out);
    }
};

/// Preserve actual line breaks, combine soft wraps, and omit PS1, PS2,
/// right prompts and the blank padding rows between commands.
pub fn read(self: Block, screen: *Screen, alloc: std.mem.Allocator, include_output: bool) !Text {
    var command: std.Io.Writer.Allocating = .init(alloc);
    defer command.deinit();
    var output_start: ?Pin = null;
    var output_end: ?Pin = null;
    var row = self.prompt;
    var cells_left: usize = 8 * 1024 * 1024;
    var continuation = false;
    while (true) {
        const cells = row.cells(.all);
        if (cells.len > cells_left) return error.BlockTooLarge;
        cells_left -= cells.len;
        var input_start: ?Pin = null;
        var input_end: ?Pin = null;
        for (cells, 0..) |*cell, x| {
            if (!cell.hasText()) continue;
            const pin = row.right(x);
            switch (cell.semantic_content) {
                .prompt => {},
                .input => {
                    if (input_start == null) input_start = pin;
                    input_end = pin;
                },
                .output => {
                    if (output_start == null) output_start = pin;
                    output_end = pin;
                },
            }
        }
        if (input_start) |from| {
            if (!continuation and command.writer.end != 0) try command.writer.writeByte('\n');
            const line = try screen.selectionString(alloc, .{
                .sel = Selection.init(from, input_end.?, false),
                .trim = false,
            });
            defer alloc.free(line);
            try command.writer.writeAll(line);
        }
        continuation = row.rowAndCell().row.wrap;
        if (!include_output and output_start != null) break;
        if (row.node == self.end.node and row.y == self.end.y) break;
        row = row.down(1) orelse return error.InvalidBlock;
    }
    const input = try command.toOwnedSliceSentinel(0);
    errdefer alloc.free(input);
    return .{
        .command = input,
        .output = if (include_output and output_start != null)
            try screen.selectionString(alloc, .{
                .sel = Selection.init(output_start.?, output_end.?, false),
                .trim = false,
            })
        else
            null,
    };
}

test "command blocks: two-line prompt, wrapped text, output, inline draft and alternate screen" {
    const alloc = testing.allocator;
    var t = try Terminal.init(testing.io, alloc, .{ .cols = 12, .rows = 10 });
    defer t.deinit(alloc);
    var stream = t.vtStream();
    defer stream.deinit();
    stream.nextSlice("login\r\n\x1b]133;A\x07dir\r\n\x1b]133;P;k=s\x07$ \x1b]133;B\x07echo 123456789\r\n" ++
        "\x1b]133;C\x07123456789\r\n  中\r\n\r\n\x1b]133;D;0\x07\x1b]133;A\x07$ \x1b]133;B\x07draft");
    const s = t.screens.active;
    const top = s.pages.getTopLeft(.viewport);
    try testing.expect(at(&t, top, 10) == null);
    const block = at(&t, top.down(4).?, 10).?;
    try testing.expectEqual(3, block.rows_before);
    try testing.expectEqual(2, block.rows_after);
    try testing.expectEqual(block.identity, latest(&t).?.identity);
    try testing.expect(at(&t, top.down(7).?, 10) == null);
    const data = try block.read(s, alloc, true);
    defer data.deinit(alloc);
    try testing.expectEqualStrings("echo 123456789", data.command);
    try testing.expectEqualStrings("123456789\n  中", data.output.?);
    stream.nextSlice("\x1b[?1049h");
    try testing.expect(latest(&t) == null);
    try testing.expect(at(&t, t.screens.active.pages.getTopLeft(.viewport), 10) == null);
}

test "command blocks: right prompt on a continuation does not start a new block" {
    const alloc = testing.allocator;
    var t = try Terminal.init(testing.io, alloc, .{ .cols = 32, .rows = 6 });
    defer t.deinit(alloc);
    var stream = t.vtStream();
    defer stream.deinit();
    stream.nextSlice("\x1b]133;A\x07dir\r\n\x1b]133;P;k=s\x07> \x1b]133;B\x07echo ok" ++
        "\x1b[24G\x1b]133;P;k=r\x07branch\x1b]133;B\x07\r\n\x1b]133;C\x07ok\r\n" ++
        "\x1b]133;D;0\x07\x1b]133;A\x07$ \x1b]133;B\x07draft");
    const s = t.screens.active;
    const first = at(&t, s.pages.getTopLeft(.viewport), 8).?;
    const last = latest(&t).?;
    try testing.expectEqual(first.identity, last.identity);
    const data = try last.read(s, alloc, true);
    defer data.deinit(alloc);
    try testing.expectEqualStrings("echo ok", data.command);
    try testing.expectEqualStrings("ok", data.output.?);
}

test "command blocks: skip continuation prompts, empty output and stale targets" {
    const alloc = testing.allocator;
    var t = try Terminal.init(testing.io, alloc, .{ .cols = 32, .rows = 8 });
    defer t.deinit(alloc);
    var stream = t.vtStream();
    defer stream.deinit();
    stream.nextSlice("\x1b]133;A\x07$ \x1b]133;B\x07echo \\\r\n" ++
        "\x1b]133;P;k=s\x07> \x1b]133;B\x07hey\r\n\x1b]133;C\x07\x1b]133;D;0\x07\x1b]133;A\x07$ \x1b]133;B\x07");
    const block = latest(&t).?;
    const data = try block.read(t.screens.active, alloc, true);
    defer data.deinit(alloc);
    try testing.expectEqualStrings("echo \\\nhey", data.command);
    try testing.expect(data.output == null);
    try testing.expect(at(&t, block.prompt, 0) == null);
    stream.nextSlice("\x1b[1;3H\x1b]133;B\x07x");
    try testing.expect(at(&t, block.prompt, 10).?.identity != block.identity);
    stream.nextSlice("\x1b[2J");
    try testing.expect(at(&t, block.prompt, 10) == null);
}
