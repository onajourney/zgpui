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

const HistorySnapshot = struct {
    text: []u8,
    anchor: usize,
    head: usize,
};

const DEFAULT_MAX_UNDO: usize = 128;

/// Unicode-correct editable text buffer with UTF-8 sanitization, cursor/selection,
/// IME preedit/commit, bounded undo/redo history, diagnostic spans, and keystroke dispatch.
pub const TextEditor = struct {
    allocator: std.mem.Allocator,
    buf: std.ArrayList(u8) = .empty,
    anchor: usize = 0,
    head: usize = 0,

    ime_buf: std.ArrayList(u8) = .empty,
    undo_stack: std.ArrayList(HistorySnapshot) = .empty,
    redo_stack: std.ArrayList(HistorySnapshot) = .empty,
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

    /// Replace full buffer content (UTF-8 sanitized), clearing undo/redo and placing cursor at end.
    pub fn setText(self: *TextEditor, str: []const u8) !void {
        self.clearStack(&self.undo_stack);
        self.clearStack(&self.redo_stack);
        self.buf.clearRetainingCapacity();
        self.ime_buf.clearRetainingCapacity();
        try appendSanitizedUtf8(self.allocator, &self.buf, str);
        self.anchor = self.buf.items.len;
        self.head = self.buf.items.len;
        self.clampDiagnostics();
    }

    /// 0-based (line, column-in-scalars) position of cursor `head`.
    pub fn cursorLineCol(self: *const TextEditor) struct { line: usize, col: usize } {
        const s = self.buf.items[0..@min(self.head, self.buf.items.len)];
        var line: usize = 0;
        var line_start: usize = 0;
        for (s, 0..) |b, i| {
            if (b == '\n') {
                line += 1;
                line_start = i + 1;
            }
        }
        return .{ .line = line, .col = countScalars(s[line_start..]) };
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

    /// Move cursor to `byte_idx` snapped safely to a valid UTF-8 codepoint boundary.
    pub fn setCursor(self: *TextEditor, byte_idx: usize, extend_selection: bool) void {
        const snapped = snapToBoundary(self.buf.items, byte_idx);
        self.head = snapped;
        if (!extend_selection) {
            self.anchor = snapped;
        }
    }

    pub fn selectAll(self: *TextEditor) void {
        self.anchor = 0;
        self.head = self.buf.items.len;
    }

    pub fn moveLeft(self: *TextEditor, extend_selection: bool) void {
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
        var pos = self.head;
        // Skip non-word chars backward
        while (pos > 0) {
            const prev = prevScalarBoundary(self.buf.items, pos);
            const cp = decodeScalarAt(self.buf.items, prev);
            if (isWordChar(cp)) break;
            pos = prev;
        }
        // Skip word chars backward
        while (pos > 0) {
            const prev = prevScalarBoundary(self.buf.items, pos);
            const cp = decodeScalarAt(self.buf.items, prev);
            if (!isWordChar(cp)) break;
            pos = prev;
        }
        self.head = pos;
        if (!extend_selection) self.anchor = self.head;
    }

    pub fn moveWordRight(self: *TextEditor, extend_selection: bool) void {
        const s = self.buf.items;
        var pos = self.head;
        // Skip non-word chars forward
        while (pos < s.len) {
            const cp = decodeScalarAt(s, pos);
            if (isWordChar(cp)) break;
            pos = nextScalarBoundary(s, pos);
        }
        // Skip word chars forward
        while (pos < s.len) {
            const cp = decodeScalarAt(s, pos);
            if (!isWordChar(cp)) break;
            pos = nextScalarBoundary(s, pos);
        }
        self.head = pos;
        if (!extend_selection) self.anchor = self.head;
    }

    pub fn moveHome(self: *TextEditor, extend_selection: bool) void {
        const s = self.buf.items;
        var pos = self.head;
        while (pos > 0 and s[pos - 1] != '\n') {
            pos -= 1;
        }
        self.head = snapToBoundary(s, pos);
        if (!extend_selection) self.anchor = self.head;
    }

    pub fn moveEnd(self: *TextEditor, extend_selection: bool) void {
        const s = self.buf.items;
        var pos = self.head;
        while (pos < s.len and s[pos] != '\n') {
            pos += 1;
        }
        self.head = snapToBoundary(s, pos);
        if (!extend_selection) self.anchor = self.head;
    }

    pub fn moveUp(self: *TextEditor, extend_selection: bool) void {
        const s = self.buf.items;
        var line_start = self.head;
        while (line_start > 0 and s[line_start - 1] != '\n') line_start -= 1;
        const col_scalars = countScalars(s[line_start..self.head]);

        if (line_start == 0) {
            self.head = 0;
        } else {
            const prev_line_end = line_start - 1;
            var prev_line_start = prev_line_end;
            while (prev_line_start > 0 and s[prev_line_start - 1] != '\n') prev_line_start -= 1;
            self.head = advanceScalars(s, prev_line_start, prev_line_end, col_scalars);
        }
        if (!extend_selection) self.anchor = self.head;
    }

    pub fn moveDown(self: *TextEditor, extend_selection: bool) void {
        const s = self.buf.items;
        var line_start = self.head;
        while (line_start > 0 and s[line_start - 1] != '\n') line_start -= 1;
        const col_scalars = countScalars(s[line_start..self.head]);

        var line_end = self.head;
        while (line_end < s.len and s[line_end] != '\n') line_end += 1;
        if (line_end >= s.len) {
            self.head = s.len;
        } else {
            const next_line_start = line_end + 1;
            var next_line_end = next_line_start;
            while (next_line_end < s.len and s[next_line_end] != '\n') next_line_end += 1;
            self.head = advanceScalars(s, next_line_start, next_line_end, col_scalars);
        }
        if (!extend_selection) self.anchor = self.head;
    }

    /// Insert UTF-8 text at cursor (replacing selection if present). Sanitizes invalid UTF-8.
    pub fn insertText(self: *TextEditor, str: []const u8) !void {
        if (str.len == 0 and !self.hasSelection()) return;

        var clean: std.ArrayList(u8) = .empty;
        defer clean.deinit(self.allocator);
        try appendSanitizedUtf8(self.allocator, &clean, str);

        try self.pushUndo();
        self.ime_buf.clearRetainingCapacity();

        const r = self.selectionRange();
        const removed_len = r.end - r.start;
        try self.buf.replaceRange(self.allocator, r.start, removed_len, clean.items);
        const new_pos = r.start + clean.items.len;
        self.head = new_pos;
        self.anchor = new_pos;
        self.adjustDiagnosticsForEdit(r.start, removed_len, clean.items.len);
    }

    pub fn deleteSelection(self: *TextEditor) !bool {
        if (!self.hasSelection()) return false;
        try self.pushUndo();
        const r = self.selectionRange();
        const removed_len = r.end - r.start;
        self.buf.replaceRangeAssumeCapacity(r.start, removed_len, &.{});
        self.head = r.start;
        self.anchor = r.start;
        self.adjustDiagnosticsForEdit(r.start, removed_len, 0);
        return true;
    }

    pub fn backspace(self: *TextEditor) !void {
        if (self.hasSelection()) {
            _ = try self.deleteSelection();
            return;
        }
        if (self.head == 0) return;
        try self.pushUndo();
        const prev = prevGraphemeBoundary(self.buf.items, self.head);
        const removed_len = self.head - prev;
        self.buf.replaceRangeAssumeCapacity(prev, removed_len, &.{});
        self.head = prev;
        self.anchor = prev;
        self.adjustDiagnosticsForEdit(prev, removed_len, 0);
    }

    pub fn deleteForward(self: *TextEditor) !void {
        if (self.hasSelection()) {
            _ = try self.deleteSelection();
            return;
        }
        if (self.head >= self.buf.items.len) return;
        try self.pushUndo();
        const next = nextGraphemeBoundary(self.buf.items, self.head);
        const removed_len = next - self.head;
        self.buf.replaceRangeAssumeCapacity(self.head, removed_len, &.{});
        self.anchor = self.head;
        self.adjustDiagnosticsForEdit(self.head, removed_len, 0);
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
        const prev_len = self.undo_stack.items[self.undo_stack.items.len - 1].text.len;
        try self.buf.ensureTotalCapacity(self.allocator, prev_len);

        const cur_snap = try self.makeSnapshot();
        errdefer self.allocator.free(cur_snap.text);

        try self.pushBounded(&self.redo_stack, cur_snap);
        // No fallible operations after ownership transfer to `redo_stack`.
        const prev = self.undo_stack.pop().?;
        defer self.allocator.free(prev.text);

        self.buf.clearRetainingCapacity();
        self.buf.appendSliceAssumeCapacity(prev.text);
        self.anchor = snapToBoundary(self.buf.items, prev.anchor);
        self.head = snapToBoundary(self.buf.items, prev.head);
        self.ime_buf.clearRetainingCapacity();
        self.clampDiagnostics();
        return true;
    }

    pub fn redo(self: *TextEditor) !bool {
        if (self.redo_stack.items.len == 0) return false;
        const next_len = self.redo_stack.items[self.redo_stack.items.len - 1].text.len;
        try self.buf.ensureTotalCapacity(self.allocator, next_len);

        const cur_snap = try self.makeSnapshot();
        errdefer self.allocator.free(cur_snap.text);

        try self.pushBounded(&self.undo_stack, cur_snap);
        // No fallible operations after ownership transfer to `undo_stack`.
        const next = self.redo_stack.pop().?;
        defer self.allocator.free(next.text);

        self.buf.clearRetainingCapacity();
        self.buf.appendSliceAssumeCapacity(next.text);
        self.anchor = snapToBoundary(self.buf.items, next.anchor);
        self.head = snapToBoundary(self.buf.items, next.head);
        self.ime_buf.clearRetainingCapacity();
        self.clampDiagnostics();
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

    fn makeSnapshot(self: *const TextEditor) !HistorySnapshot {
        const copy = try self.allocator.dupe(u8, self.buf.items);
        return .{
            .text = copy,
            .anchor = self.anchor,
            .head = self.head,
        };
    }

    fn pushUndo(self: *TextEditor) !void {
        const snap = try self.makeSnapshot();
        errdefer self.allocator.free(snap.text);
        self.clearStack(&self.redo_stack);
        try self.pushBounded(&self.undo_stack, snap);
    }

    fn pushBounded(self: *TextEditor, stack: *std.ArrayList(HistorySnapshot), snap: HistorySnapshot) !void {
        if (stack.items.len >= self.max_undo) {
            const oldest = stack.orderedRemove(0);
            self.allocator.free(oldest.text);
            stack.appendAssumeCapacity(snap);
            return;
        }
        try stack.append(self.allocator, snap);
    }

    fn clearStack(self: *TextEditor, stack: *std.ArrayList(HistorySnapshot)) void {
        for (stack.items) |snap| {
            self.allocator.free(snap.text);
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

fn isCombiningOrExtend(cp: u21) bool {
    return (cp >= 0x0300 and cp <= 0x036F) or // Combining Diacritical Marks
        (cp >= 0x1AB0 and cp <= 0x1AFF) or // Combining Diacritical Marks Extended
        (cp >= 0x1DC0 and cp <= 0x1DFF) or // Combining Diacritical Marks Supplement
        (cp >= 0x20D0 and cp <= 0x20FF) or // Combining Marks for Symbols
        (cp >= 0xFE00 and cp <= 0xFE0F) or // Variation Selectors
        (cp >= 0xFE20 and cp <= 0xFE2F) or // Combining Half Marks
        (cp >= 0x1F3FB and cp <= 0x1F3FF); // Emoji skin tone modifiers
}

const ZWJ: u21 = 0x200D;

/// Step backward by one extended grapheme cluster (combining marks + emoji ZWJ aware).
/// Always returns a valid UTF-8 scalar boundary <= idx.
fn prevGraphemeBoundary(s: []const u8, idx: usize) usize {
    if (idx == 0) return 0;
    var p = prevScalarBoundary(s, idx);
    while (p > 0) {
        const cur_cp = decodeScalarAt(s, p);
        const before = prevScalarBoundary(s, p);
        const before_cp = decodeScalarAt(s, before);

        if (isCombiningOrExtend(cur_cp)) {
            p = before;
            continue;
        }
        if (before_cp == ZWJ) {
            p = before;
            if (p > 0) p = prevScalarBoundary(s, p);
            continue;
        }
        break;
    }
    return p;
}

/// Step forward by one extended grapheme cluster (combining marks + emoji ZWJ aware).
/// Always returns a valid UTF-8 scalar boundary >= idx.
fn nextGraphemeBoundary(s: []const u8, idx: usize) usize {
    if (idx >= s.len) return s.len;
    var p = nextScalarBoundary(s, idx);
    while (p < s.len) {
        const cp = decodeScalarAt(s, p);
        if (isCombiningOrExtend(cp)) {
            p = nextScalarBoundary(s, p);
            continue;
        }
        if (cp == ZWJ) {
            p = nextScalarBoundary(s, p);
            if (p < s.len) p = nextScalarBoundary(s, p);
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

fn countScalars(slice: []const u8) usize {
    var count: usize = 0;
    var i: usize = 0;
    while (i < slice.len) {
        i = nextScalarBoundary(slice, i);
        count += 1;
    }
    return count;
}

fn advanceScalars(s: []const u8, start: usize, end: usize, n: usize) usize {
    var p = start;
    var rem = n;
    while (p < end and rem > 0) : (rem -= 1) {
        p = nextScalarBoundary(s, p);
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
