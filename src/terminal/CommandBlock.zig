//! A temporary view of a command marked by the shell. Never retain pins or
//! text across a terminal lock. Only the checked row/identity pair escapes.
const std = @import("std");
const Terminal = @import("Terminal.zig");
const Screen = @import("Screen.zig");
const Pin = @import("PageList.zig").Pin;
const Selection = @import("Selection.zig");
const PageFormatter = @import("formatter.zig").PageFormatter;
const testing = std.testing;
const Block = @This();

prompt: Pin,
end: Pin,
identity: u64,
rows_before: usize,
rows_after: usize,

fn startsPrompt(row: *const @import("page.zig").Row) bool {
    // Reflow can repeat the primary row hint on soft-wrapped segments.
    return row.semantic_prompt == .prompt and !row.wrap_continuation;
}

/// Flag the input, leaving the prompt usable by ordinary prompt navigation.
/// Stop at the first output row so a stray terminator cannot cancel an
/// earlier command. Very long pasted drafts share the command scan limit.
pub fn cancelInput(screen: *Screen) void {
    var rows = screen.cursor.page_pin.rowIterator(.left_up, null);
    for (0..max_rows + 1) |_| {
        const pin = rows.next() orelse break;
        const row = pin.rowAndCell().row;
        if (row.semantic_prompt == .none) break;
        if (startsPrompt(row)) {
            row.command_cancelled = true;
            break;
        }
    }
}

/// Hover reads only the visible rows and a short look-behind. Extracting
/// potentially large output is reserved for explicit user actions.
pub fn at(t: *Terminal, start: Pin, limit: usize) ?Block {
    const screen = t.screens.active;
    if (t.screens.active_key != .primary or !screen.semantic_prompt.seen or
        t.flags.mouse_event != .none) return null;

    var p = start;
    p.x = 0;
    var left = limit;
    while (!startsPrompt(p.rowAndCell().row)) {
        if (left == 0) return null;
        left -= 1;
        p = p.up(1) orelse return null;
    }
    const rows_before = limit - left;

    // Require a following prompt. This excludes a draft, running interactive
    // program or password prompt even if its command text has already echoed.
    var end = start;
    end.x = 0;
    while (end.down(1)) |next| {
        if (startsPrompt(next.rowAndCell().row)) break;
        if (left == 0) return null;
        left -= 1;
        end = next;
    } else return null;
    return fromRange(p, end, rows_before, limit - left - rows_before);
}

fn fromRange(p: Pin, last: Pin, rows_before: usize, rows_after: usize) ?Block {
    // Erased prompts can leave a row hint. Exclude PS2s and right prompts.
    const first = p.rowAndCell();
    if (first.row.command_cancelled or first.cell.semantic_content != .prompt or
        !first.cell.hasText()) return null;
    var end = last;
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
        .rows_after = rows_after,
    };
}

pub fn latest(t: *Terminal) ?Block {
    const screen = t.screens.active;
    if (!t.cursorIsAtPrompt() or !screen.semantic_prompt.seen or
        t.flags.mouse_event != .none) return null;

    // Skip the current editor and walk earlier blocks only once. All
    // cancelled and empty prompts share the same backward scan budget.
    const cursor = screen.cursor.page_pin;
    var rows = cursor.rowIterator(.left_up, cursor.up(max_rows));
    var end: ?Pin = null;
    var distance: usize = 0;
    while (rows.next()) |row| {
        if (!startsPrompt(row.rowAndCell().row)) {
            distance += 1;
            continue;
        }
        if (end) |last| {
            if (fromRange(row, last, distance, 0)) |block| return block;
        }
        end = row.up(1) orelse return null;
        distance = 0;
    }
    return null;
}

pub const max_rows = 65536;
const max_cells = 8 * 1024 * 1024;

pub const Text = struct {
    command: [:0]const u8,
    output: ?[:0]const u8,

    pub fn deinit(self: Text, alloc: std.mem.Allocator) void {
        alloc.free(self.command);
        if (self.output) |out| alloc.free(out);
    }
};

/// Keep the copy limit independent of the current viewport width. History
/// pages may have different column counts while reflow is pending.
fn checkOutputSize(self: Block, first: Pin, budget: usize) !void {
    var remaining = budget;
    var pages = first.pageIterator(.right_down, self.end);
    while (pages.next()) |chunk| {
        const count = @as(usize, chunk.end - chunk.start) * chunk.node.cols();
        if (count > remaining) return error.BlockTooLarge;
        remaining -= count;
    }
}

/// The first output cell is known. Skip padding from the other end so
/// only the formatter visits the body of a long output.
fn outputEnd(self: Block, start: Pin) Pin {
    var rows = self.end.rowIterator(.left_up, start);
    while (rows.next()) |row| {
        const cells = row.cells(.all);
        var x = cells.len;
        while (x > 0) {
            x -= 1;
            if (cells[x].semantic_content == .output and cells[x].hasText()) return row.right(x);
        }
    }
    unreachable; // start itself is a nonempty output cell.
}

/// Preserve actual line breaks, combine soft wraps, and omit PS1, PS2,
/// right prompts and the blank padding rows between commands.
pub fn read(self: Block, screen: *Screen, alloc: std.mem.Allocator, include_output: bool) !Text {
    var command: std.Io.Writer.Allocating = .init(alloc);
    defer command.deinit();
    var output_start: ?Pin = null;
    var rows = self.prompt.rowIterator(.right_down, self.end);
    var cells_left: usize = max_cells;
    var pending_breaks: usize = 0;
    while (rows.next()) |row| {
        const cells = row.cells(.all);
        if (cells.len > cells_left) return error.BlockTooLarge;
        var line: PageFormatter = .init(row.node.page(), .{ .emit = .plain, .unwrap = true, .trim = false });
        line.start_y = row.y;
        line.end_y = row.y;
        for (cells, 0..) |*cell, x| {
            if (!cell.hasText()) continue;
            switch (cell.semantic_content) {
                .prompt => {},
                .input => {
                    if (line.end_x == null) line.start_x = @intCast(x);
                    line.end_x = @intCast(x);
                },
                .output => {
                    output_start = row.right(x);
                    break;
                },
            }
        }
        if (line.end_x != null) {
            // Only commit line breaks between input cells. A PS2-only
            // line inside a here-doc counts, leading PS1 and trailing
            // prompt spacing do not. Soft wraps never add a break.
            if (pending_breaks > 0) try command.writer.splatByteAll('\n', pending_breaks);
            pending_breaks = 0;
            try line.format(&command.writer);
        }
        if (output_start != null) {
            if (include_output) try self.checkOutputSize(row, cells_left);
            break;
        }
        cells_left -= cells.len;
        if (command.writer.end != 0 and !row.rowAndCell().row.wrap) pending_breaks += 1;
    }
    const input = try command.toOwnedSliceSentinel(0);
    errdefer alloc.free(input);
    return .{
        .command = input,
        .output = if (include_output and output_start != null)
            try screen.selectionString(alloc, .{
                .sel = Selection.init(output_start.?, self.outputEnd(output_start.?), false),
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

test "command blocks: output across pages, copy budget and trailing blank rows" {
    const alloc = testing.allocator;
    var t = try Terminal.init(testing.io, alloc, .{
        .cols = 120,
        .rows = 10,
        .max_scrollback_bytes = 4 * 1024 * 1024,
    });
    defer t.deinit(alloc);
    var stream = t.vtStream();
    defer stream.deinit();
    stream.nextSlice("\x1b]133;A\x07$ \x1b]133;B\x07echo 中\r\n\x1b]133;C\x07");
    const count: usize = t.screens.active.cursor.page_pin.node.capacity().rows;
    for (0..count) |_| stream.nextSlice("abc\r\n");
    stream.nextSlice("\r\n  end  \r\n\r\n\r\n\x1b]133;D;0\x07\x1b]133;A\x07$ \x1b]133;B\x07draft");
    const block = latest(&t).?;
    try testing.expect(block.prompt.node != block.end.node);
    const cells = (block.rows_before + block.rows_after + 1) * 120;
    try block.checkOutputSize(block.prompt, cells);
    try testing.expectError(error.BlockTooLarge, block.checkOutputSize(block.prompt, cells - 1));

    const data = try block.read(t.screens.active, alloc, true);
    defer data.deinit(alloc);
    try testing.expectEqualStrings("echo 中", data.command);
    const output = data.output.?;
    try testing.expectEqual(count * 4 + "\n  end  ".len, output.len);
    for (0..count) |i| try testing.expectEqualStrings("abc\n", output[i * 4 ..][0..4]);
    try testing.expectEqualStrings("\n  end  ", output[count * 4 ..]);
    const command = try block.read(t.screens.active, alloc, false);
    defer command.deinit(alloc);
    try testing.expectEqualStrings(data.command, command.command);
    try testing.expect(command.output == null);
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

test "command blocks: zsh cancellation and empty prompts preserve the last executed command" {
    const alloc = testing.allocator;
    var t = try Terminal.init(testing.io, alloc, .{ .cols = 32, .rows = 12 });
    defer t.deinit(alloc);
    var stream = t.vtStream();
    defer stream.deinit();

    const prompt = "\x1b]133;A;cl=line\x07dir\r\n\x1b]133;P;k=s\x07> \x1b]133;B\x07";
    const cancel = "\r\n\x1b]133;D\x07\r\n" ++ prompt;
    stream.nextSlice(prompt ++ "echo ok\r\n\x1b]133;C\x07ok\r\n\x1b]133;D;0\x07\r\n" ++ prompt);
    const executed = latest(&t).?;
    stream.nextSlice("echo skipped" ++ cancel);
    try testing.expectEqual(executed.identity, latest(&t).?.identity);
    try testing.expect(at(&t, executed.end.down(1).?, 12) == null);
    stream.nextSlice(cancel ++ "draft");
    const block = latest(&t).?;
    const data = try block.read(t.screens.active, alloc, true);
    defer data.deinit(alloc);
    try testing.expectEqualStrings("echo ok", data.command);
    try testing.expectEqualStrings("ok", data.output.?);
}

test "command blocks: skip a cancelled first prompt and allow a silent command without reported status" {
    const alloc = testing.allocator;
    var t = try Terminal.init(testing.io, alloc, .{ .cols = 20, .rows = 8 });
    defer t.deinit(alloc);
    var stream = t.vtStream();
    defer stream.deinit();
    const prompt = "\x1b]133;A\x07$ \x1b]133;B\x07";
    stream.nextSlice(prompt ++ "skip\r\n\x1b]133;D\x07" ++ prompt);
    try testing.expect(latest(&t) == null);
    stream.nextSlice("true\r\n\x1b]133;C\x07\x1b]133;D\x07" ++ prompt);
    const data = try latest(&t).?.read(t.screens.active, alloc, true);
    defer data.deinit(alloc);
    try testing.expectEqualStrings("true", data.command);
    try testing.expect(data.output == null);
}

test "command blocks: preserve consecutive empty continuation lines and ignore right prompts and wraps" {
    const alloc = testing.allocator;
    var t = try Terminal.init(testing.io, alloc, .{ .cols = 12, .rows = 16 });
    defer t.deinit(alloc);
    var stream = t.vtStream();
    defer stream.deinit();
    const prompt = "\x1b]133;A\x07dir\r\n\x1b]133;P;k=s\x07$ \x1b]133;B\x07";
    const ps2 = "\r\n\x1b]133;P;k=s\x07> \x1b]133;B\x07";
    stream.nextSlice(prompt ++ "cat <<'EOF'" ++ ps2 ++ "a" ++ ps2 ++
        "\x1b[8G\x1b]133;P;k=r\x07info\x1b]133;B\x07" ++ ps2 ++ ps2 ++
        "b" ++ ps2 ++ "EOF\r\n\x1b]133;C\x07a\r\n\r\n\r\nb\r\n\x1b]133;D;0\x07\r\n" ++ prompt);
    const data = try latest(&t).?.read(t.screens.active, alloc, true);
    defer data.deinit(alloc);
    try testing.expectEqualStrings("cat <<'EOF'\na\n\n\nb\nEOF", data.command);
    try testing.expectEqualStrings("a\n\n\nb", data.output.?);
}

test "command blocks: retain execution and cancellation across column reflow" {
    const alloc = testing.allocator;
    var t = try Terminal.init(testing.io, alloc, .{ .cols = 24, .rows = 12 });
    defer t.deinit(alloc);
    var stream = t.vtStream();
    defer stream.deinit();
    const prompt = "\x1b]133;A;redraw=0\x07$ \x1b]133;B\x07";
    stream.nextSlice(prompt ++ "echo long-command\r\n\x1b]133;C\x07long-command\r\n\x1b]133;D;0\x07" ++
        prompt ++ "echo abandoned\r\n\x1b]133;D\x07" ++ prompt);
    for ([_]u16{ 8, 32 }) |width| {
        try t.resize(alloc, .{ .cols = width, .rows = 12 });
        const block = latest(&t) orelse return error.MissingCommand;
        const data = try block.read(t.screens.active, alloc, true);
        defer data.deinit(alloc);
        try testing.expectEqualStrings("echo long-command", data.command);
        try testing.expectEqualStrings("long-command", data.output.?);
    }
}

test "command blocks: shells using only prompt markers or explicit exit status" {
    const alloc = testing.allocator;
    var t = try Terminal.init(testing.io, alloc, .{ .cols = 32, .rows = 6 });
    defer t.deinit(alloc);
    var stream = t.vtStream();
    defer stream.deinit();
    const prompt = "\x1b]133;A\x07$ \x1b]133;B\x07";
    stream.nextSlice(prompt ++ "first\r\n" ++ prompt);
    const first = try latest(&t).?.read(t.screens.active, alloc, false);
    defer first.deinit(alloc);
    try testing.expectEqualStrings("first", first.command);
    stream.nextSlice("second\r\n\x1b]133;D;1\x07" ++ prompt);
    const second = try latest(&t).?.read(t.screens.active, alloc, false);
    defer second.deinit(alloc);
    try testing.expectEqualStrings("second", second.command);
}
