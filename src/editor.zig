const std = @import("std");
const types = @import("types.zig");

pub const Rgba = types.Rgba;
pub const Key = types.Key;
pub const Keystroke = types.Keystroke;
pub const KeyModifiers = types.KeyModifiers;

pub const Diagnostic = struct {
    start_byte: usize,
    end_byte: usize,
    color: Rgba = Rgba.fromHex(0xE06C75),
    wavy: bool = true,
    message: []const u8 = "",
};

pub const SelectionRange = struct {
    start: usize,
    end: usize,
};

const EditRecord = struct {
    offset: usize,
    removed: []u8,
    inserted: std.ArrayList(u8) = .empty,
    before_anchor: usize,
    before_head: usize,
    after_anchor: usize,
    after_head: usize,

    fn deinit(self: *EditRecord, allocator: std.mem.Allocator) void {
        if (self.removed.len > 0) allocator.free(self.removed);
        self.inserted.deinit(allocator);
    }
};

const DEFAULT_MAX_UNDO: usize = 128;
const MAX_COALESCE_BYTES: usize = 4096;

/// Unicode-correct editable text buffer with UTF-8 sanitization, cursor/selection,
/// IME preedit/commit, bounded O(edit) delta undo/redo history, diagnostic spans, and keystroke dispatch.
pub const TextEditor = struct {
    allocator: std.mem.Allocator,
    buf: std.ArrayList(u8) = .empty,
    anchor: usize = 0,
    head: usize = 0,
    goal_col: ?usize = null,
    can_coalesce: bool = false,

    ime_buf: std.ArrayList(u8) = .empty,
    undo_stack: std.ArrayList(EditRecord) = .empty,
    redo_stack: std.ArrayList(EditRecord) = .empty,
    max_undo: usize = DEFAULT_MAX_UNDO,

    diagnostics: std.ArrayList(Diagnostic) = .empty,

    pub fn init(allocator: std.mem.Allocator) TextEditor {
        return initWithUndoLimit(allocator, DEFAULT_MAX_UNDO);
    }

    pub fn initWithUndoLimit(allocator: std.mem.Allocator, max_undo: usize) TextEditor {
        return .{
            .allocator = allocator,
            .max_undo = @max(@as(usize, 1), max_undo),
        };
    }

    pub fn deinit(self: *TextEditor) void {
        self.clearStack(&self.undo_stack);
        self.clearStack(&self.redo_stack);
        self.undo_stack.deinit(self.allocator);
        self.redo_stack.deinit(self.allocator);
        self.buf.deinit(self.allocator);
        self.ime_buf.deinit(self.allocator);
        self.diagnostics.deinit(self.allocator);
    }

    pub fn text(self: *const TextEditor) []const u8 {
        return self.buf.items;
    }

    pub fn len(self: *const TextEditor) usize {
        return self.buf.items.len;
    }

    /// Total heap bytes currently retained by undo + redo delta history (metadata + delta payload).
    pub fn undoHistoryBytes(self: *const TextEditor) usize {
        var total: usize = (self.undo_stack.capacity + self.redo_stack.capacity) * @sizeOf(EditRecord);
        for (self.undo_stack.items) |rec| {
            total += rec.removed.len + rec.inserted.capacity;
        }
        for (self.redo_stack.items) |rec| {
            total += rec.removed.len + rec.inserted.capacity;
        }
        return total;
    }

    /// Replace full buffer content (UTF-8 sanitized), clearing undo/redo and placing cursor at end.
    pub fn setText(self: *TextEditor, str: []const u8) !void {
        self.clearStack(&self.undo_stack);
        self.clearStack(&self.redo_stack);
        self.buf.clearRetainingCapacity();
        self.ime_buf.clearRetainingCapacity();
        self.anchor = 0;
        self.head = 0;
        self.goal_col = null;
        self.can_coalesce = false;
        errdefer {
            self.anchor = self.buf.items.len;
            self.head = self.buf.items.len;
            self.clampDiagnostics();
        }
        try appendSanitizedUtf8(self.allocator, &self.buf, str);
        self.anchor = self.buf.items.len;
        self.head = self.buf.items.len;
        self.clampDiagnostics();
    }

    /// 0-based (line, column-in-graphemes) position of cursor `head`.
    pub fn cursorLineCol(self: *const TextEditor) struct { line: usize, col: usize } {
        const clamped_head = @min(self.head, self.buf.items.len);
        const s = self.buf.items[0..clamped_head];
        var line: usize = 0;
        var line_start: usize = 0;
        for (s, 0..) |b, i| {
            if (b == '\n') {
                line += 1;
                line_start = i + 1;
            }
        }
        return .{ .line = line, .col = countGraphemes(self.buf.items, line_start, clamped_head) };
    }

    pub fn hasSelection(self: *const TextEditor) bool {
        return self.anchor != self.head;
    }

    pub fn selectionRange(self: *const TextEditor) SelectionRange {
        const a = @min(self.anchor, self.buf.items.len);
        const h = @min(self.head, self.buf.items.len);
        return if (a <= h) .{ .start = a, .end = h } else .{ .start = h, .end = a };
    }

    pub fn selectedText(self: *const TextEditor) []const u8 {
        const r = self.selectionRange();
        return self.buf.items[r.start..r.end];
    }

    /// Move cursor to `byte_idx` snapped safely to a valid extended grapheme cluster boundary.
    pub fn setCursor(self: *TextEditor, byte_idx: usize, extend_selection: bool) void {
        const snapped = snapToGraphemeBoundary(self.buf.items, byte_idx);
        self.head = snapped;
        if (!extend_selection) {
            self.anchor = snapped;
        }
        self.goal_col = null;
        self.can_coalesce = false;
    }

    pub fn selectAll(self: *TextEditor) void {
        self.anchor = 0;
        self.head = self.buf.items.len;
        self.goal_col = null;
        self.can_coalesce = false;
    }

    pub fn moveLeft(self: *TextEditor, extend_selection: bool) void {
        self.goal_col = null;
        self.can_coalesce = false;
        if (!extend_selection and self.hasSelection()) {
            const r = self.selectionRange();
            self.head = r.start;
            self.anchor = r.start;
            return;
        }
        self.head = prevGraphemeBoundary(self.buf.items, self.head);
        if (!extend_selection) self.anchor = self.head;
    }

    pub fn moveRight(self: *TextEditor, extend_selection: bool) void {
        self.goal_col = null;
        self.can_coalesce = false;
        if (!extend_selection and self.hasSelection()) {
            const r = self.selectionRange();
            self.head = r.end;
            self.anchor = r.end;
            return;
        }
        self.head = nextGraphemeBoundary(self.buf.items, self.head);
        if (!extend_selection) self.anchor = self.head;
    }

    pub fn moveWordLeft(self: *TextEditor, extend_selection: bool) void {
        self.goal_col = null;
        self.can_coalesce = false;
        var pos = self.head;
        // Skip non-word grapheme clusters backward
        while (pos > 0) {
            const prev = prevGraphemeBoundary(self.buf.items, pos);
            const cp = decodeScalarAt(self.buf.items, prev);
            if (isWordChar(cp)) break;
            pos = prev;
        }
        // Skip word grapheme clusters backward
        while (pos > 0) {
            const prev = prevGraphemeBoundary(self.buf.items, pos);
            const cp = decodeScalarAt(self.buf.items, prev);
            if (!isWordChar(cp)) break;
            pos = prev;
        }
        self.head = pos;
        if (!extend_selection) self.anchor = self.head;
    }

    pub fn moveWordRight(self: *TextEditor, extend_selection: bool) void {
        self.goal_col = null;
        self.can_coalesce = false;
        const s = self.buf.items;
        var pos = self.head;
        // Skip non-word grapheme clusters forward
        while (pos < s.len) {
            const cp = decodeScalarAt(s, pos);
            if (isWordChar(cp)) break;
            pos = nextGraphemeBoundary(s, pos);
        }
        // Skip word grapheme clusters forward
        while (pos < s.len) {
            const cp = decodeScalarAt(s, pos);
            if (!isWordChar(cp)) break;
            pos = nextGraphemeBoundary(s, pos);
        }
        self.head = pos;
        if (!extend_selection) self.anchor = self.head;
    }

    pub fn moveHome(self: *TextEditor, extend_selection: bool) void {
        self.goal_col = null;
        self.can_coalesce = false;
        const s = self.buf.items;
        self.head = snapToGraphemeBoundary(s, lineStartOf(s, self.head));
        if (!extend_selection) self.anchor = self.head;
    }

    pub fn moveEnd(self: *TextEditor, extend_selection: bool) void {
        self.goal_col = null;
        self.can_coalesce = false;
        const s = self.buf.items;
        self.head = snapToGraphemeBoundary(s, lineContentEnd(s, self.head));
        if (!extend_selection) self.anchor = self.head;
    }

    pub fn moveUp(self: *TextEditor, extend_selection: bool) void {
        self.can_coalesce = false;
        const s = self.buf.items;
        const line_start = lineStartOf(s, self.head);
        const col = self.goal_col orelse countGraphemes(s, line_start, self.head);
        self.goal_col = col;

        if (line_start == 0) {
            self.head = 0;
        } else {
            var prev_line_end = line_start - 1;
            if (prev_line_end > 0 and s[prev_line_end - 1] == '\r') {
                prev_line_end -= 1;
            }
            const prev_line_start = lineStartOf(s, prev_line_end);
            self.head = advanceGraphemes(s, prev_line_start, prev_line_end, col);
        }
        if (!extend_selection) self.anchor = self.head;
    }

    pub fn moveDown(self: *TextEditor, extend_selection: bool) void {
        self.can_coalesce = false;
        const s = self.buf.items;
        const line_start = lineStartOf(s, self.head);
        const col = self.goal_col orelse countGraphemes(s, line_start, self.head);
        self.goal_col = col;

        const line_end = lineContentEnd(s, self.head);
        if (line_end >= s.len) {
            self.head = s.len;
        } else {
            const next_line_start = if (s[line_end] == '\r' and line_end + 1 < s.len and s[line_end + 1] == '\n')
                line_end + 2
            else
                line_end + 1;
            const next_line_end = lineContentEnd(s, next_line_start);
            self.head = advanceGraphemes(s, next_line_start, next_line_end, col);
        }
        if (!extend_selection) self.anchor = self.head;
    }

    /// Insert UTF-8 text at cursor (replacing selection if present). Sanitizes invalid UTF-8.
    pub fn insertText(self: *TextEditor, str: []const u8) !void {
        if (str.len == 0 and !self.hasSelection()) return;

        var clean: std.ArrayList(u8) = .empty;
        defer clean.deinit(self.allocator);
        try appendSanitizedUtf8(self.allocator, &clean, str);

        const r = self.selectionRange();
        const removed_len = r.end - r.start;
        try self.applyEdit(r.start, removed_len, clean.items, true);
        self.ime_buf.clearRetainingCapacity();
    }

    pub fn deleteSelection(self: *TextEditor) !bool {
        if (!self.hasSelection()) return false;
        const r = self.selectionRange();
        try self.applyEdit(r.start, r.end - r.start, &.{}, false);
        return true;
    }

    pub fn backspace(self: *TextEditor) !void {
        if (self.hasSelection()) {
            _ = try self.deleteSelection();
            return;
        }
        if (self.head == 0) return;
        const prev = prevGraphemeBoundary(self.buf.items, self.head);
        try self.applyEdit(prev, self.head - prev, &.{}, false);
    }

    pub fn deleteForward(self: *TextEditor) !void {
        if (self.hasSelection()) {
            _ = try self.deleteSelection();
            return;
        }
        if (self.head >= self.buf.items.len) return;
        const next = nextGraphemeBoundary(self.buf.items, self.head);
        try self.applyEdit(self.head, next - self.head, &.{}, false);
    }

    pub fn setImePreedit(self: *TextEditor, str: []const u8) !void {
        self.ime_buf.clearRetainingCapacity();
        try appendSanitizedUtf8(self.allocator, &self.ime_buf, str);
    }

    pub fn commitIme(self: *TextEditor, str: []const u8) !void {
        self.ime_buf.clearRetainingCapacity();
        if (str.len > 0) {
            try self.insertText(str);
        }
    }

    pub fn imePreedit(self: *const TextEditor) []const u8 {
        return self.ime_buf.items;
    }

    pub fn canUndo(self: *const TextEditor) bool {
        return self.undo_stack.items.len > 0;
    }

    pub fn canRedo(self: *const TextEditor) bool {
        return self.redo_stack.items.len > 0;
    }

    pub fn undo(self: *TextEditor) !bool {
        if (self.undo_stack.items.len == 0) return false;
        const top = &self.undo_stack.items[self.undo_stack.items.len - 1];
        const ins_len = top.inserted.items.len;
        const rem_len = top.removed.len;
        const new_buf_len = self.buf.items.len - ins_len + rem_len;

        // Pre-reserve ALL allocations before mutating buffer or transferring ownership.
        try self.buf.ensureTotalCapacity(self.allocator, new_buf_len);
        if (self.redo_stack.items.len < self.max_undo) {
            try self.redo_stack.ensureUnusedCapacity(self.allocator, 1);
        }

        // Point of no return: strictly infallible!
        const rec = self.undo_stack.pop().?;
        self.buf.replaceRangeAssumeCapacity(rec.offset, ins_len, rec.removed);
        self.adjustDiagnosticsForEdit(rec.offset, ins_len, rem_len);
        self.anchor = snapToGraphemeBoundary(self.buf.items, rec.before_anchor);
        self.head = snapToGraphemeBoundary(self.buf.items, rec.before_head);
        self.ime_buf.clearRetainingCapacity();
        self.goal_col = null;
        self.can_coalesce = false;
        self.pushBoundedAssumeCapacity(&self.redo_stack, rec);
        return true;
    }

    pub fn redo(self: *TextEditor) !bool {
        if (self.redo_stack.items.len == 0) return false;
        const top = &self.redo_stack.items[self.redo_stack.items.len - 1];
        const ins_len = top.inserted.items.len;
        const rem_len = top.removed.len;
        const new_buf_len = self.buf.items.len - rem_len + ins_len;

        // Pre-reserve ALL allocations before mutating buffer or transferring ownership.
        try self.buf.ensureTotalCapacity(self.allocator, new_buf_len);
        if (self.undo_stack.items.len < self.max_undo) {
            try self.undo_stack.ensureUnusedCapacity(self.allocator, 1);
        }

        // Point of no return: strictly infallible!
        const rec = self.redo_stack.pop().?;
        self.buf.replaceRangeAssumeCapacity(rec.offset, rem_len, rec.inserted.items);
        self.adjustDiagnosticsForEdit(rec.offset, rem_len, ins_len);
        self.anchor = snapToGraphemeBoundary(self.buf.items, rec.after_anchor);
        self.head = snapToGraphemeBoundary(self.buf.items, rec.after_head);
        self.ime_buf.clearRetainingCapacity();
        self.goal_col = null;
        self.can_coalesce = false;
        self.pushBoundedAssumeCapacity(&self.undo_stack, rec);
        return true;
    }

    fn remapOffset(pos: usize, edit_start: usize, edit_end: usize, inserted_len: usize) usize {
        if (pos <= edit_start) return pos;
        if (pos >= edit_end) return edit_start + inserted_len + (pos - edit_end);
        return edit_start + inserted_len;
    }

    fn adjustDiagnosticsForEdit(self: *TextEditor, edit_start: usize, removed_len: usize, inserted_len: usize) void {
        const edit_end = edit_start + removed_len;
        for (self.diagnostics.items) |*d| {
            d.start_byte = remapOffset(d.start_byte, edit_start, edit_end, inserted_len);
            d.end_byte = remapOffset(d.end_byte, edit_start, edit_end, inserted_len);
        }
        self.clampDiagnostics();
    }

    fn clampDiagnostics(self: *TextEditor) void {
        const n = self.buf.items.len;
        for (self.diagnostics.items) |*d| {
            const s = snapToBoundary(self.buf.items, @min(d.start_byte, n));
            const e = snapToBoundary(self.buf.items, @min(@max(d.end_byte, s), n));
            d.start_byte = s;
            d.end_byte = e;
        }
    }

    pub fn addDiagnostic(self: *TextEditor, diag: Diagnostic) !void {
        const s = @min(diag.start_byte, self.buf.items.len);
        const e = @max(s, @min(diag.end_byte, self.buf.items.len));
        try self.diagnostics.append(self.allocator, .{
            .start_byte = snapToBoundary(self.buf.items, s),
            .end_byte = snapToBoundary(self.buf.items, e),
            .color = diag.color,
            .wavy = diag.wavy,
            .message = diag.message,
        });
    }

    pub fn clearDiagnostics(self: *TextEditor) void {
        self.diagnostics.clearRetainingCapacity();
    }

    pub fn diagnosticsSlice(self: *const TextEditor) []const Diagnostic {
        return self.diagnostics.items;
    }

    /// Dispatch standard editing & navigation keystrokes.
    /// Returns true if consumed, false if unhandled (so app shortcuts like Ctrl+K bubble cleanly).
    pub fn handleKeystroke(self: *TextEditor, ks: Keystroke) bool {
        const shift = ks.modifiers.shift;
        const ctrl = ks.modifiers.ctrl;
        const alt = ks.modifiers.alt;
        const meta = ks.modifiers.meta;

        switch (ks.key) {
            .left => {
                if (ctrl) self.moveWordLeft(shift) else self.moveLeft(shift);
                return true;
            },
            .right => {
                if (ctrl) self.moveWordRight(shift) else self.moveRight(shift);
                return true;
            },
            .up => {
                self.moveUp(shift);
                return true;
            },
            .down => {
                self.moveDown(shift);
                return true;
            },
            .home => {
                self.moveHome(shift);
                return true;
            },
            .end => {
                self.moveEnd(shift);
                return true;
            },
            .backspace => {
                self.backspace() catch return false;
                return true;
            },
            .delete => {
                self.deleteForward() catch return false;
                return true;
            },
            .enter => {
                if (ctrl or alt or meta) return false;
                self.insertText("\n") catch return false;
                return true;
            },
            .tab => {
                if (ctrl or alt or meta) return false;
                self.insertText("    ") catch return false;
                return true;
            },
            .space => {
                if (ctrl or alt or meta) return false;
                self.insertText(" ") catch return false;
                return true;
            },
            .char => {
                if (ctrl and !alt and !meta) {
                    const lower: u21 = if (ks.codepoint >= 'A' and ks.codepoint <= 'Z')
                        ks.codepoint + 32
                    else
                        ks.codepoint;
                    if (lower == 'a') {
                        self.selectAll();
                        return true;
                    }
                    if (lower == 'z') {
                        if (shift) {
                            _ = self.redo() catch return false;
                        } else {
                            _ = self.undo() catch return false;
                        }
                        return true;
                    }
                    if (lower == 'y') {
                        _ = self.redo() catch return false;
                        return true;
                    }
                    return false;
                }
                if (!ctrl and !alt and !meta and ks.codepoint >= 0x20 and ks.codepoint <= 0x10FFFF) {
                    var enc: [4]u8 = undefined;
                    const n = std.unicode.utf8Encode(ks.codepoint, &enc) catch return false;
                    self.insertText(enc[0..n]) catch return false;
                    return true;
                }
                return false;
            },
            else => return false,
        }
    }

    fn applyEdit(self: *TextEditor, pos: usize, remove_len: usize, ins: []const u8, allow_coalesce: bool) !void {
        const new_buf_len = self.buf.items.len - remove_len + ins.len;
        try self.buf.ensureTotalCapacity(self.allocator, new_buf_len);

        const single_insert = allow_coalesce and remove_len == 0 and isCoalesceableInsert(ins);
        if (single_insert and self.can_coalesce and self.undo_stack.items.len > 0) {
            const last = &self.undo_stack.items[self.undo_stack.items.len - 1];
            if (last.removed.len == 0 and
                last.offset + last.inserted.items.len == pos and
                last.inserted.items.len + ins.len <= MAX_COALESCE_BYTES)
            {
                try last.inserted.ensureUnusedCapacity(self.allocator, ins.len);
                // Strictly infallible from here on.
                self.buf.replaceRangeAssumeCapacity(pos, 0, ins);
                last.inserted.appendSliceAssumeCapacity(ins);
                self.head = pos + ins.len;
                self.anchor = self.head;
                last.after_anchor = self.anchor;
                last.after_head = self.head;
                self.adjustDiagnosticsForEdit(pos, 0, ins.len);
                self.clearStack(&self.redo_stack);
                self.goal_col = null;
                return;
            }
        }

        const removed: []u8 = if (remove_len > 0)
            try self.allocator.dupe(u8, self.buf.items[pos .. pos + remove_len])
        else
            &.{};
        errdefer if (removed.len > 0) self.allocator.free(removed);

        var inserted: std.ArrayList(u8) = .empty;
        errdefer inserted.deinit(self.allocator);
        if (ins.len > 0) {
            try inserted.appendSlice(self.allocator, ins);
        }

        if (self.undo_stack.items.len < self.max_undo) {
            try self.undo_stack.ensureUnusedCapacity(self.allocator, 1);
        }

        // Point of no return: strictly infallible!
        const a0 = self.anchor;
        const h0 = self.head;
        self.buf.replaceRangeAssumeCapacity(pos, remove_len, ins);
        self.head = pos + ins.len;
        self.anchor = self.head;
        self.adjustDiagnosticsForEdit(pos, remove_len, ins.len);
        self.clearStack(&self.redo_stack);
        self.pushBoundedAssumeCapacity(&self.undo_stack, .{
            .offset = pos,
            .removed = removed,
            .inserted = inserted,
            .before_anchor = a0,
            .before_head = h0,
            .after_anchor = self.anchor,
            .after_head = self.head,
        });
        self.goal_col = null;
        self.can_coalesce = single_insert;
    }

    fn pushBoundedAssumeCapacity(self: *TextEditor, stack: *std.ArrayList(EditRecord), rec: EditRecord) void {
        if (stack.items.len >= self.max_undo) {
            var oldest = stack.orderedRemove(0);
            oldest.deinit(self.allocator);
        }
        stack.appendAssumeCapacity(rec);
    }

    fn clearStack(self: *TextEditor, stack: *std.ArrayList(EditRecord)) void {
        for (stack.items) |*rec| {
            rec.deinit(self.allocator);
        }
        stack.clearRetainingCapacity();
    }
};

// ============================================================================
// UTF-8 Sanitization & Grapheme/Scalar Boundary Helpers
// ============================================================================

/// Append `src` into `dst`, replacing any invalid UTF-8 byte sequence with U+FFFD.
pub fn appendSanitizedUtf8(allocator: std.mem.Allocator, dst: *std.ArrayList(u8), src: []const u8) !void {
    const replacement = "\xEF\xBF\xBD";
    var i: usize = 0;
    while (i < src.len) {
        const b0 = src[i];
        if (b0 < 0x80) {
            try dst.append(allocator, b0);
            i += 1;
            continue;
        }
        const seq_len = std.unicode.utf8ByteSequenceLength(b0) catch {
            try dst.appendSlice(allocator, replacement);
            i += 1;
            continue;
        };
        if (i + seq_len > src.len) {
            try dst.appendSlice(allocator, replacement);
            i += 1;
            continue;
        }
        if (std.unicode.utf8Decode(src[i .. i + seq_len])) |_| {
            try dst.appendSlice(allocator, src[i .. i + seq_len]);
            i += seq_len;
        } else |_| {
            try dst.appendSlice(allocator, replacement);
            i += 1;
        }
    }
}

pub fn isUtf8Boundary(s: []const u8, idx: usize) bool {
    if (idx == 0 or idx == s.len) return true;
    if (idx > s.len) return false;
    return (s[idx] & 0xC0) != 0x80;
}

pub fn snapToBoundary(s: []const u8, idx: usize) usize {
    if (idx >= s.len) return s.len;
    var p = idx;
    while (p > 0 and (s[p] & 0xC0) == 0x80) {
        p -= 1;
    }
    return p;
}

fn prevScalarBoundary(s: []const u8, idx: usize) usize {
    if (idx == 0) return 0;
    var p = @min(idx, s.len) - 1;
    while (p > 0 and (s[p] & 0xC0) == 0x80) {
        p -= 1;
    }
    return p;
}

fn nextScalarBoundary(s: []const u8, idx: usize) usize {
    if (idx >= s.len) return s.len;
    const seq_len = std.unicode.utf8ByteSequenceLength(s[idx]) catch 1;
    return @min(s.len, idx + seq_len);
}

fn decodeScalarAt(s: []const u8, idx: usize) u21 {
    if (idx >= s.len) return 0;
    const seq_len = std.unicode.utf8ByteSequenceLength(s[idx]) catch return 0xFFFD;
    if (idx + seq_len > s.len) return 0xFFFD;
    return std.unicode.utf8Decode(s[idx .. idx + seq_len]) catch 0xFFFD;
}

fn isRegionalIndicator(cp: u21) bool {
    return cp >= 0x1F1E6 and cp <= 0x1F1FF;
}

fn isCombiningOrExtend(cp: u21) bool {
    return (cp >= 0x0300 and cp <= 0x036F) or // Combining Diacritical Marks
        (cp >= 0x0483 and cp <= 0x0489) or // Cyrillic combining marks
        (cp >= 0x0591 and cp <= 0x05C7) or // Hebrew points & accents
        (cp >= 0x0610 and cp <= 0x061A) or // Arabic honorifics
        (cp >= 0x064B and cp <= 0x065F) or // Arabic harakat
        cp == 0x0670 or // Arabic letter superscript alef
        (cp >= 0x06D6 and cp <= 0x06ED) or // Arabic Quranic marks
        (cp >= 0x0900 and cp <= 0x0903) or // Devanagari signs
        (cp >= 0x093A and cp <= 0x094F) or // Devanagari vowel signs & virama
        (cp >= 0x0951 and cp <= 0x0957) or // Devanagari stress & vowel signs
        (cp >= 0x0962 and cp <= 0x0963) or // Devanagari vocalic signs
        cp == 0x0E31 or // Thai mai han-akat
        (cp >= 0x0E34 and cp <= 0x0E3A) or // Thai combining vowels
        (cp >= 0x0E47 and cp <= 0x0E4E) or // Thai tone & diacritic marks
        (cp >= 0x1AB0 and cp <= 0x1AFF) or // Combining Diacritical Marks Extended
        (cp >= 0x1DC0 and cp <= 0x1DFF) or // Combining Diacritical Marks Supplement
        cp == 0x200C or // Zero-width non-joiner
        (cp >= 0x20D0 and cp <= 0x20FF) or // Combining Marks for Symbols
        (cp >= 0xFE00 and cp <= 0xFE0F) or // Variation Selectors
        (cp >= 0xFE20 and cp <= 0xFE2F) or // Combining Half Marks
        (cp >= 0x1F3FB and cp <= 0x1F3FF) or // Emoji skin tone modifiers
        (cp >= 0xE0020 and cp <= 0xE007F); // Tag sequences (subdivision flags)
}

const ZWJ: u21 = 0x200D;

fn isCoalesceableInsert(bytes: []const u8) bool {
    if (bytes.len == 0 or bytes.len > 4) return false;
    const seq_len = std.unicode.utf8ByteSequenceLength(bytes[0]) catch return false;
    if (seq_len != bytes.len) return false;
    const cp = std.unicode.utf8Decode(bytes) catch return false;
    return cp != '\n' and cp != '\r';
}

fn lineStartOf(s: []const u8, pos: usize) usize {
    var p = @min(pos, s.len);
    if (p > 0 and p < s.len and s[p] == '\n' and s[p - 1] == '\r') {
        p -= 1;
    }
    while (p > 0 and s[p - 1] != '\n') {
        p -= 1;
    }
    return p;
}

fn lineContentEnd(s: []const u8, pos: usize) usize {
    var p = @min(pos, s.len);
    if (p > 0 and p < s.len and s[p] == '\n' and s[p - 1] == '\r') {
        p -= 1;
    }
    while (p < s.len and s[p] != '\n') {
        if (s[p] == '\r' and p + 1 < s.len and s[p + 1] == '\n') break;
        p += 1;
    }
    return p;
}

/// Snap `idx` to a valid extended grapheme cluster boundary (never inside UTF-8, `\r\n`,
/// combining-mark sequences, emoji ZWJ chains, or regional-indicator flag pairs).
pub fn snapToGraphemeBoundary(s: []const u8, idx: usize) usize {
    const raw = snapToBoundary(s, idx);
    if (raw == 0 or raw >= s.len) return raw;
    if (s[raw] == '\n' and s[raw - 1] == '\r') return raw - 1;

    var p = raw;
    while (p > 0) {
        const cur_cp = decodeScalarAt(s, p);
        const before = prevScalarBoundary(s, p);
        const before_cp = decodeScalarAt(s, before);
        if (before_cp == '\r' or before_cp == '\n') break;

        if (isCombiningOrExtend(cur_cp) or cur_cp == ZWJ) {
            p = before;
            continue;
        }
        if (before_cp == ZWJ) {
            p = before;
            if (p > 0) {
                const prev_of_zwj = prevScalarBoundary(s, p);
                const prev_of_zwj_cp = decodeScalarAt(s, prev_of_zwj);
                if (prev_of_zwj_cp != '\r' and prev_of_zwj_cp != '\n') {
                    p = prev_of_zwj;
                }
            }
            continue;
        }
        break;
    }

    if (p > 0 and isRegionalIndicator(decodeScalarAt(s, p))) {
        var prev_ris: usize = 0;
        var q = p;
        while (q > 0) {
            const b = prevScalarBoundary(s, q);
            if (!isRegionalIndicator(decodeScalarAt(s, b))) break;
            prev_ris += 1;
            q = b;
        }
        if (prev_ris % 2 == 1) {
            p = prevScalarBoundary(s, p);
        }
    }
    return p;
}

/// Step backward by one extended grapheme cluster (CRLF, combining marks, RI flags, and ZWJ aware).
/// Always returns a valid UTF-8 scalar boundary <= idx.
fn prevGraphemeBoundary(s: []const u8, idx: usize) usize {
    if (idx == 0) return 0;
    const end = @min(idx, s.len);
    if (end >= 2 and s[end - 1] == '\n' and s[end - 2] == '\r') return end - 2;
    if (s[end - 1] == '\n' or s[end - 1] == '\r') return end - 1;

    var p = prevScalarBoundary(s, end);
    while (p > 0) {
        const cur_cp = decodeScalarAt(s, p);
        const before = prevScalarBoundary(s, p);
        const before_cp = decodeScalarAt(s, before);
        if (before_cp == '\r' or before_cp == '\n') break;

        if (isCombiningOrExtend(cur_cp) or cur_cp == ZWJ) {
            p = before;
            continue;
        }
        if (before_cp == ZWJ) {
            p = before;
            if (p > 0) {
                const prev_of_zwj = prevScalarBoundary(s, p);
                const prev_of_zwj_cp = decodeScalarAt(s, prev_of_zwj);
                if (prev_of_zwj_cp != '\r' and prev_of_zwj_cp != '\n') {
                    p = prev_of_zwj;
                }
            }
            continue;
        }
        break;
    }

    if (p > 0 and isRegionalIndicator(decodeScalarAt(s, p))) {
        var prev_ris: usize = 0;
        var q = p;
        while (q > 0) {
            const b = prevScalarBoundary(s, q);
            if (!isRegionalIndicator(decodeScalarAt(s, b))) break;
            prev_ris += 1;
            q = b;
        }
        if (prev_ris % 2 == 1) {
            p = prevScalarBoundary(s, p);
        }
    }
    return p;
}

/// Step forward by one extended grapheme cluster (CRLF, combining marks, RI flags, and ZWJ aware).
/// Always returns a valid UTF-8 scalar boundary >= idx.
fn nextGraphemeBoundary(s: []const u8, idx: usize) usize {
    if (idx >= s.len) return s.len;
    if (s[idx] == '\r' and idx + 1 < s.len and s[idx + 1] == '\n') return idx + 2;
    if (s[idx] == '\r' or s[idx] == '\n') return idx + 1;

    var p = nextScalarBoundary(s, idx);
    const first_cp = decodeScalarAt(s, idx);
    if (isRegionalIndicator(first_cp) and p < s.len and isRegionalIndicator(decodeScalarAt(s, p))) {
        var prev_ris: usize = 0;
        var q = idx;
        while (q > 0) {
            const b = prevScalarBoundary(s, q);
            if (!isRegionalIndicator(decodeScalarAt(s, b))) break;
            prev_ris += 1;
            q = b;
        }
        if (prev_ris % 2 == 0) {
            p = nextScalarBoundary(s, p);
        }
    }

    while (p < s.len) {
        const cp = decodeScalarAt(s, p);
        if (isCombiningOrExtend(cp)) {
            p = nextScalarBoundary(s, p);
            continue;
        }
        if (cp == ZWJ) {
            p = nextScalarBoundary(s, p);
            if (p < s.len) {
                const after_zwj = decodeScalarAt(s, p);
                if (after_zwj != '\r' and after_zwj != '\n') {
                    p = nextScalarBoundary(s, p);
                }
            }
            continue;
        }
        break;
    }
    return p;
}

fn isWordChar(cp: u21) bool {
    if (cp == '_') return true;
    if (cp >= 'a' and cp <= 'z') return true;
    if (cp >= 'A' and cp <= 'Z') return true;
    if (cp >= '0' and cp <= '9') return true;
    return cp >= 0x80 and !isCombiningOrExtend(cp) and cp != ZWJ;
}

fn countGraphemes(s: []const u8, start: usize, end: usize) usize {
    var p = @min(start, end);
    var count: usize = 0;
    while (p < end) : (count += 1) {
        p = @min(end, nextGraphemeBoundary(s, p));
    }
    return count;
}

fn advanceGraphemes(s: []const u8, start: usize, end: usize, n: usize) usize {
    var p = @min(start, end);
    var rem = n;
    while (p < end and rem > 0) : (rem -= 1) {
        p = nextGraphemeBoundary(s, p);
    }
    return @min(p, end);
}

// ============================================================================
// Unit Tests
// ============================================================================

test "TextEditor Unicode editing, selection, word motion, IME, undo/redo, and diagnostics" {
    const alloc = std.testing.allocator;
    var ed = TextEditor.initWithUndoLimit(alloc, 16);
    defer ed.deinit();

    // Insert ASCII + 4-byte emoji + combining accent + ZWJ sequence
    try ed.insertText("Hi 🚀 e\u{0301} 👨‍👩‍👧");
    try std.testing.expect(std.unicode.utf8ValidateSlice(ed.text()));
    try std.testing.expect(isUtf8Boundary(ed.text(), ed.head));

    // Move left over ZWJ family emoji in one grapheme step
    const end_len = ed.len();
    ed.moveLeft(true);
    try std.testing.expect(isUtf8Boundary(ed.text(), ed.head));
    try std.testing.expect(ed.hasSelection());
    try std.testing.expectEqualStrings("👨‍👩‍👧", ed.selectedText());
    try std.testing.expectEqual(end_len, ed.anchor);

    // Backspace deletes selection cleanly
    try ed.backspace();
    try std.testing.expectEqualStrings("Hi 🚀 e\u{0301} ", ed.text());

    // Undo restores it; Redo re-deletes it
    try std.testing.expect(try ed.undo());
    try std.testing.expectEqualStrings("Hi 🚀 e\u{0301} 👨‍👩‍👧", ed.text());
    try std.testing.expect(try ed.redo());
    try std.testing.expectEqualStrings("Hi 🚀 e\u{0301} ", ed.text());

    // IME preedit + commit
    try ed.setImePreedit("nihon");
    try std.testing.expectEqualStrings("nihon", ed.imePreedit());
    try ed.commitIme("日本");
    try std.testing.expectEqualStrings("", ed.imePreedit());
    try std.testing.expect(std.mem.endsWith(u8, ed.text(), "日本"));

    // Invalid UTF-8 gets sanitized to U+FFFD without panicking
    try ed.insertText(&.{ 0xFF, 0xFE, '!' });
    try std.testing.expect(std.unicode.utf8ValidateSlice(ed.text()));
    try std.testing.expect(std.mem.endsWith(u8, ed.text(), "\u{FFFD}\u{FFFD}!"));

    // Keystroke handling (Ctrl+A, Shift+Left, Ctrl+Z, Ctrl+Y, Ctrl+K ignored)
    try std.testing.expect(ed.handleKeystroke(.{ .key = .char, .codepoint = 'a', .modifiers = .{ .ctrl = true } }));
    try std.testing.expectEqualStrings(ed.text(), ed.selectedText());
    try std.testing.expect(!ed.handleKeystroke(.{ .key = .char, .codepoint = 'k', .modifiers = .{ .ctrl = true } }));

    // Diagnostics clamp & snap safely
    try ed.addDiagnostic(.{ .start_byte = 4, .end_byte = 10, .wavy = true, .message = "unused var" });
    try std.testing.expectEqual(@as(usize, 1), ed.diagnosticsSlice().len);
    const d = ed.diagnosticsSlice()[0];
    try std.testing.expect(isUtf8Boundary(ed.text(), d.start_byte));
    try std.testing.expect(isUtf8Boundary(ed.text(), d.end_byte));
}

test "TextEditor randomized Unicode fuzz invariants (valid UTF-8 & valid cursor boundaries)" {
    const alloc = std.testing.allocator;
    var ed = TextEditor.initWithUndoLimit(alloc, 32);
    defer ed.deinit();

    var prng = std.Random.DefaultPrng.init(0xBEEF_F00D_7777);
    const rng = prng.random();

    const snippets = [_][]const u8{
        "a",
        "hello ",
        "\n",
        "é",
        "e\u{0301}",
        "🚀",
        "👨‍💻",
        "日本語",
        &.{ 0xFF, 0x80, 'x' },
        &.{ 0xC3 }, // truncated 2-byte sequence
    };

    for (0..500) |_| {
        const op = rng.uintLessThan(u8, 13);
        const shift = rng.boolean();
        switch (op) {
            0, 1 => try ed.insertText(snippets[rng.uintLessThan(usize, snippets.len)]),
            2 => try ed.backspace(),
            3 => try ed.deleteForward(),
            4 => ed.moveLeft(shift),
            5 => ed.moveRight(shift),
            6 => ed.moveWordLeft(shift),
            7 => ed.moveWordRight(shift),
            8 => ed.moveHome(shift),
            9 => ed.moveEnd(shift),
            10 => _ = try ed.undo(),
            11 => _ = try ed.redo(),
            else => {
                const rand_idx = if (ed.len() == 0) 0 else rng.uintLessThan(usize, ed.len() + 3);
                ed.setCursor(rand_idx, shift);
            },
        }
        try std.testing.expect(std.unicode.utf8ValidateSlice(ed.text()));
        try std.testing.expect(ed.head <= ed.len());
        try std.testing.expect(ed.anchor <= ed.len());
        try std.testing.expect(isUtf8Boundary(ed.text(), ed.head));
        try std.testing.expect(isUtf8Boundary(ed.text(), ed.anchor));
    }
}

test "TextEditor delta-undo uses O(edit) memory on 4 MiB buffer and restores diagnostics across undo/redo" {
    const alloc = std.testing.allocator;

    // 1. 4 MiB buffer + 128 single-character keystrokes MUST retain only a few KB (NOT 512 MiB!).
    {
        var ed = TextEditor.init(alloc);
        defer ed.deinit();

        const big = try alloc.alloc(u8, 4 * 1024 * 1024);
        defer alloc.free(big);
        @memset(big, 'a');
        try ed.setText(big);

        for (0..128) |_| {
            try ed.insertText("x");
        }
        try std.testing.expectEqual(@as(usize, 4 * 1024 * 1024 + 128), ed.len());
        try std.testing.expect(ed.undoHistoryBytes() < 8 * 1024);

        // Undo & redo restore exact length and content
        try std.testing.expect(try ed.undo());
        try std.testing.expectEqual(@as(usize, 4 * 1024 * 1024), ed.len());
        try std.testing.expect(try ed.redo());
        try std.testing.expectEqual(@as(usize, 4 * 1024 * 1024 + 128), ed.len());
    }

    // 2. Diagnostics remain glued across insert -> undo -> redo AND delete -> undo -> redo.
    {
        var ed = TextEditor.init(alloc);
        defer ed.deinit();

        try ed.setText("abc def");
        try ed.addDiagnostic(.{ .start_byte = 4, .end_byte = 7, .message = "ident" });

        ed.setCursor(0, false);
        try ed.insertText("XYZ");
        try std.testing.expectEqualStrings("XYZabc def", ed.text());
        try std.testing.expectEqual(@as(usize, 7), ed.diagnosticsSlice()[0].start_byte);
        try std.testing.expectEqual(@as(usize, 10), ed.diagnosticsSlice()[0].end_byte);

        try std.testing.expect(try ed.undo());
        try std.testing.expectEqualStrings("abc def", ed.text());
        try std.testing.expectEqual(@as(usize, 4), ed.diagnosticsSlice()[0].start_byte);
        try std.testing.expectEqual(@as(usize, 7), ed.diagnosticsSlice()[0].end_byte);

        try std.testing.expect(try ed.redo());
        try std.testing.expectEqualStrings("XYZabc def", ed.text());
        try std.testing.expectEqual(@as(usize, 7), ed.diagnosticsSlice()[0].start_byte);
        try std.testing.expectEqual(@as(usize, 10), ed.diagnosticsSlice()[0].end_byte);

        // Delete "XYZ" before diagnostic, then undo -> restored back to [7, 10]
        ed.setCursor(0, false);
        ed.setCursor(3, true);
        _ = try ed.deleteSelection();
        try std.testing.expectEqual(@as(usize, 4), ed.diagnosticsSlice()[0].start_byte);
        try std.testing.expectEqual(@as(usize, 7), ed.diagnosticsSlice()[0].end_byte);
        try std.testing.expect(try ed.undo());
        try std.testing.expectEqual(@as(usize, 7), ed.diagnosticsSlice()[0].start_byte);
        try std.testing.expectEqual(@as(usize, 10), ed.diagnosticsSlice()[0].end_byte);
    }

    // 3. Delta-undo OOM safety under FailingAllocator (0 leaks, 0 double-frees, unchanged on OOM).
    var fail_idx: usize = 0;
    while (fail_idx < 12) : (fail_idx += 1) {
        var fa = std.testing.FailingAllocator.init(alloc, .{ .fail_index = std.math.maxInt(usize) });
        var ed = TextEditor.init(fa.allocator());
        defer ed.deinit();

        try ed.setText("hello world");
        ed.selectAll();
        try ed.insertText("x");

        fa.fail_index = fa.alloc_index + fail_idx;
        _ = ed.undo() catch {};
        _ = ed.insertText("yz") catch {};
        fa.fail_index = std.math.maxInt(usize);
        _ = ed.redo() catch {};
    }
}

test "TextEditor treats CRLF as one atomic newline unit across all motions and edits" {
    const alloc = std.testing.allocator;
    var ed = TextEditor.init(alloc);
    defer ed.deinit();

    // moveEnd stops before \r\n (never between \r and \n)
    try ed.setText("abc\r\ndef");
    ed.setCursor(0, false);
    ed.moveEnd(false);
    try std.testing.expectEqual(@as(usize, 3), ed.head);
    try ed.insertText("X");
    try std.testing.expectEqualStrings("abcX\r\ndef", ed.text());

    // moveRight steps over \r\n in one step; moveLeft steps back over \r\n in one step
    try ed.setText("abc\r\ndef");
    ed.setCursor(3, false);
    ed.moveRight(false);
    try std.testing.expectEqual(@as(usize, 5), ed.head);
    ed.moveLeft(false);
    try std.testing.expectEqual(@as(usize, 3), ed.head);

    // setCursor between \r and \n snaps to \r
    ed.setCursor(4, false);
    try std.testing.expectEqual(@as(usize, 3), ed.head);

    // backspace at start of "def" removes both \r and \n atomically
    ed.setCursor(5, false);
    try ed.backspace();
    try std.testing.expectEqualStrings("abcdef", ed.text());

    // deleteForward at \r removes both \r and \n atomically
    try ed.setText("abc\r\ndef");
    ed.setCursor(3, false);
    try ed.deleteForward();
    try std.testing.expectEqualStrings("abcdef", ed.text());

    // moveHome on line 2 lands at 'd' (5), and moveUp/moveDown never land between \r and \n
    try ed.setText("ab\r\ncdef\r\ngh");
    ed.setCursor(7, false); // on 'e'
    ed.moveHome(false);
    try std.testing.expectEqual(@as(usize, 4), ed.head);
    ed.setCursor(8, false); // end of "cdef"
    ed.moveUp(false);
    try std.testing.expectEqual(@as(usize, 2), ed.head); // end of "ab", BEFORE \r\n
    ed.moveDown(false);
    try std.testing.expectEqual(@as(usize, 8), ed.head); // sticky goal_col preserved back to col 4!
    ed.moveDown(false);
    try std.testing.expectEqual(@as(usize, 12), ed.head); // end of "gh"
}

test "TextEditor moveUp/moveDown snap to grapheme clusters, keep sticky goal_col, and cluster RI flags & marks" {
    const alloc = std.testing.allocator;
    var ed = TextEditor.init(alloc);
    defer ed.deinit();

    // Combining mark on line 2: "abc\ne\u{0301}x" -> col 1 down must land AFTER e\u{0301} (at 'x', byte 7), NOT byte 5!
    try ed.setText("abc\ne\u{0301}x");
    ed.setCursor(1, false);
    ed.moveDown(false);
    try std.testing.expectEqual(@as(usize, 7), ed.head);
    try ed.backspace();
    // Entire e\u{0301} cluster removed cleanly with no orphan U+0301!
    try std.testing.expectEqualStrings("abc\nx", ed.text());

    // setCursor inside a combining mark cluster snaps to cluster start
    try ed.setText("e\u{0301}x");
    ed.setCursor(1, false);
    try std.testing.expectEqual(@as(usize, 0), ed.head);

    // Sticky goal_col across short/empty lines
    try ed.setText("abcdefgh\nab\n\nabcdefgh");
    ed.setCursor(6, false);
    ed.moveDown(false);
    try std.testing.expectEqual(@as(usize, 1), ed.cursorLineCol().line);
    try std.testing.expectEqual(@as(usize, 2), ed.cursorLineCol().col);
    ed.moveDown(false);
    try std.testing.expectEqual(@as(usize, 2), ed.cursorLineCol().line);
    try std.testing.expectEqual(@as(usize, 0), ed.cursorLineCol().col);
    ed.moveDown(false);
    try std.testing.expectEqual(@as(usize, 3), ed.cursorLineCol().line);
    try std.testing.expectEqual(@as(usize, 6), ed.cursorLineCol().col);
    ed.moveUp(false);
    ed.moveUp(false);
    ed.moveUp(false);
    try std.testing.expectEqual(@as(usize, 0), ed.cursorLineCol().line);
    try std.testing.expectEqual(@as(usize, 6), ed.cursorLineCol().col);

    // Horizontal motion clears sticky goal_col
    ed.moveLeft(false);
    try std.testing.expectEqual(@as(usize, 5), ed.cursorLineCol().col);
    ed.moveDown(false);
    ed.moveDown(false);
    ed.moveDown(false);
    try std.testing.expectEqual(@as(usize, 5), ed.cursorLineCol().col);

    // Regional indicator flag pairs (GB12/GB13): backspace removes full flag atomically
    try ed.setText("🇺🇸🇬🇧");
    try ed.backspace();
    try std.testing.expectEqualStrings("🇺🇸", ed.text());
    try ed.backspace();
    try std.testing.expectEqualStrings("", ed.text());

    // Arabic harakat / Hebrew / Devanagari / Thai combining marks delete atomically with base
    try ed.setText("ب\u{064E}");
    try ed.backspace();
    try std.testing.expectEqualStrings("", ed.text());
}
