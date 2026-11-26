const std = @import("std");

pub const png_signature = [8]u8{ 0x89, 'P', 'N', 'G', '\r', '\n', 0x1A, '\n' };

pub const EncodeError = error{
    InvalidDimensions,
    InvalidBufferLength,
    OutOfMemory,
    WriteFailed,
};

pub const VerifyError = error{
    Truncated,
    BadSignature,
    BadCrc,
    MissingIhdr,
    MissingIdat,
    MissingIend,
    InvalidIhdr,
};

pub const PngInfo = struct {
    width: u32,
    height: u32,
    bit_depth: u8,
    color_type: u8,
    chunk_count: usize,
    idat_bytes: usize,
};

/// Zero-dependency pure-Zig RGBA8 PNG encoder using RFC 2083 Sub filter + zlib deflate.
pub fn encodeRgba(
    allocator: std.mem.Allocator,
    width: u32,
    height: u32,
    rgba_pixels: []const u8,
) EncodeError![]u8 {
    if (width == 0 or height == 0) return error.InvalidDimensions;

    const row_bytes = std.math.mul(usize, @as(usize, width), 4) catch return error.InvalidDimensions;
    const expected_len = std.math.mul(usize, row_bytes, @as(usize, height)) catch return error.InvalidDimensions;
    if (rgba_pixels.len != expected_len) return error.InvalidBufferLength;

    // 1. Compress PNG-filtered scanlines into a valid RFC 1950 zlib stream.
    // Heap-allocate flate.Compress (~224KB) and its 64KB sliding window to keep stack usage tiny.
    const flate = std.compress.flate;
    var zlib_out: std.Io.Writer.Allocating = try .initCapacity(allocator, @max(4096, expected_len / 8));
    defer zlib_out.deinit();

    const window_buf = try allocator.alloc(u8, flate.max_window_len);
    defer allocator.free(window_buf);

    const comp = try allocator.create(flate.Compress);
    defer allocator.destroy(comp);

    comp.* = try flate.Compress.init(&zlib_out.writer, window_buf, .zlib, flate.Compress.Options.level_3);

    const filtered_row = try allocator.alloc(u8, row_bytes + 1);
    defer allocator.free(filtered_row);

    var y: usize = 0;
    while (y < height) : (y += 1) {
        const src = rgba_pixels[y * row_bytes .. (y + 1) * row_bytes];
        filtered_row[0] = 1; // Filter type 1: Sub (bpp = 4 for 8-bit RGBA)
        var i: usize = 0;
        while (i < 4 and i < row_bytes) : (i += 1) {
            filtered_row[1 + i] = src[i];
        }
        while (i < row_bytes) : (i += 1) {
            filtered_row[1 + i] = src[i] -% src[i - 4];
        }
        try comp.writer.writeAll(filtered_row);
    }
    try comp.finish();

    const compressed = zlib_out.written();

    // 2. Assemble PNG container: signature + IHDR + IDAT + IEND.
    const total_cap = 8 + (12 + 13) + (12 + compressed.len) + 12;
    var out: std.ArrayList(u8) = try .initCapacity(allocator, total_cap);
    errdefer out.deinit(allocator);

    out.appendSliceAssumeCapacity(&png_signature);

    // IHDR (13 bytes)
    var ihdr: [13]u8 = undefined;
    std.mem.writeInt(u32, ihdr[0..4], width, .big);
    std.mem.writeInt(u32, ihdr[4..8], height, .big);
    ihdr[8] = 8; // bit depth = 8
    ihdr[9] = 6; // color type = 6 (RGBA)
    ihdr[10] = 0; // compression = deflate
    ihdr[11] = 0; // filter = adaptive
    ihdr[12] = 0; // interlace = none
    try appendChunk(allocator, &out, "IHDR", &ihdr);

    // IDAT
    try appendChunk(allocator, &out, "IDAT", compressed);

    // IEND
    try appendChunk(allocator, &out, "IEND", &.{});

    return out.toOwnedSlice(allocator);
}

/// Encode RGBA8 pixels to PNG and write atomically/directly to `path` via `std.Io`.
pub fn writeRgbaFile(
    allocator: std.mem.Allocator,
    io: std.Io,
    path: []const u8,
    width: u32,
    height: u32,
    rgba_pixels: []const u8,
) !void {
    const png_bytes = try encodeRgba(allocator, width, height, rgba_pixels);
    defer allocator.free(png_bytes);
    try std.Io.Dir.cwd().writeFile(io, .{
        .sub_path = path,
        .data = png_bytes,
    });
}

fn appendChunk(
    allocator: std.mem.Allocator,
    out: *std.ArrayList(u8),
    chunk_type: *const [4]u8,
    payload: []const u8,
) error{OutOfMemory}!void {
    var len_buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &len_buf, @intCast(payload.len), .big);
    try out.appendSlice(allocator, &len_buf);
    try out.appendSlice(allocator, chunk_type);
    try out.appendSlice(allocator, payload);

    var crc = std.hash.Crc32.init();
    crc.update(chunk_type);
    crc.update(payload);
    var crc_buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &crc_buf, crc.final(), .big);
    try out.appendSlice(allocator, &crc_buf);
}

/// Validate a PNG byte stream's signature, chunk framing, every CRC-32, IHDR, IDAT, and IEND.
pub fn verifyPngChunks(data: []const u8) VerifyError!PngInfo {
    if (data.len < 8 + 12) return error.Truncated;
    if (!std.mem.eql(u8, data[0..8], &png_signature)) return error.BadSignature;

    var pos: usize = 8;
    var saw_ihdr = false;
    var saw_idat = false;
    var saw_iend = false;
    var info = PngInfo{
        .width = 0,
        .height = 0,
        .bit_depth = 0,
        .color_type = 0,
        .chunk_count = 0,
        .idat_bytes = 0,
    };

    while (pos < data.len) {
        if (pos + 12 > data.len) return error.Truncated;
        const length = std.mem.readInt(u32, data[pos..][0..4], .big);
        const chunk_type = data[pos + 4 ..][0..4];
        const payload_start = pos + 8;
        const payload_end = std.math.add(usize, payload_start, length) catch return error.Truncated;
        const crc_end = std.math.add(usize, payload_end, 4) catch return error.Truncated;
        if (crc_end > data.len) return error.Truncated;

        const payload = data[payload_start..payload_end];
        const expected_crc = std.mem.readInt(u32, data[payload_end..][0..4], .big);

        var crc = std.hash.Crc32.init();
        crc.update(chunk_type);
        crc.update(payload);
        if (crc.final() != expected_crc) return error.BadCrc;

        if (std.mem.eql(u8, chunk_type, "IHDR")) {
            if (payload.len != 13 or info.chunk_count != 0) return error.InvalidIhdr;
            info.width = std.mem.readInt(u32, payload[0..4], .big);
            info.height = std.mem.readInt(u32, payload[4..8], .big);
            info.bit_depth = payload[8];
            info.color_type = payload[9];
            if (info.width == 0 or info.height == 0) return error.InvalidIhdr;
            saw_ihdr = true;
        } else if (std.mem.eql(u8, chunk_type, "IDAT")) {
            saw_idat = true;
            info.idat_bytes += payload.len;
        } else if (std.mem.eql(u8, chunk_type, "IEND")) {
            saw_iend = true;
            info.chunk_count += 1;
            pos = crc_end;
            break;
        }

        info.chunk_count += 1;
        pos = crc_end;
    }

    if (!saw_ihdr) return error.MissingIhdr;
    if (!saw_idat) return error.MissingIdat;
    if (!saw_iend) return error.MissingIend;
    return info;
}

test "png encodes valid RFC 2083 RGBA8 stream and round-trips pixel-for-pixel" {
    const alloc = std.testing.allocator;
    const w: u32 = 37;
    const h: u32 = 23;
    const pixels = try alloc.alloc(u8, w * h * 4);
    defer alloc.free(pixels);

    for (0..h) |y| {
        for (0..w) |x| {
            const idx = (y * w + x) * 4;
            pixels[idx + 0] = @intCast((x * 7 + y * 3) & 0xFF);
            pixels[idx + 1] = @intCast((x * 13 + y * 11) & 0xFF);
            pixels[idx + 2] = @intCast((x * 5 + y * 17) & 0xFF);
            pixels[idx + 3] = if ((x + y) % 5 == 0) 128 else 255;
        }
    }

    const encoded = try encodeRgba(alloc, w, h, pixels);
    defer alloc.free(encoded);

    const info = try verifyPngChunks(encoded);
    try std.testing.expectEqual(w, info.width);
    try std.testing.expectEqual(h, info.height);
    try std.testing.expectEqual(@as(u8, 8), info.bit_depth);
    try std.testing.expectEqual(@as(u8, 6), info.color_type);
    try std.testing.expectEqual(@as(usize, 3), info.chunk_count);
    try std.testing.expect(info.idat_bytes > 0);

    // Extract IDAT payload and inflate via std.compress.flate.Decompress to prove exact lossless round-trip!
    const idat_len = std.mem.readInt(u32, encoded[8 + 25 ..][0..4], .big);
    const idat_payload = encoded[8 + 25 + 8 ..][0..idat_len];

    var reader: std.Io.Reader = .fixed(idat_payload);
    const dec_buf = try alloc.alloc(u8, std.compress.flate.max_window_len);
    defer alloc.free(dec_buf);
    var decomp: std.compress.flate.Decompress = .init(&reader, .zlib, dec_buf);

    var inflated: std.Io.Writer.Allocating = .init(alloc);
    defer inflated.deinit();
    _ = try decomp.reader.streamRemaining(&inflated.writer);

    const raw = inflated.written();
    const row_bytes = w * 4;
    try std.testing.expectEqual(@as(usize, h * (row_bytes + 1)), raw.len);

    // Reverse Sub filter and verify every single RGBA byte matches!
    const reconstructed = try alloc.alloc(u8, w * h * 4);
    defer alloc.free(reconstructed);
    for (0..h) |y| {
        const scan = raw[y * (row_bytes + 1) .. (y + 1) * (row_bytes + 1)];
        try std.testing.expectEqual(@as(u8, 1), scan[0]);
        const dst = reconstructed[y * row_bytes .. (y + 1) * row_bytes];
        for (0..row_bytes) |i| {
            dst[i] = if (i < 4) scan[1 + i] else scan[1 + i] +% dst[i - 4];
        }
    }
    try std.testing.expectEqualSlices(u8, pixels, reconstructed);

    // Verify CRC corruption is caught.
    const corrupted = try alloc.dupe(u8, encoded);
    defer alloc.free(corrupted);
    corrupted[encoded.len - 1] ^= 0xFF;
    try std.testing.expectError(error.BadCrc, verifyPngChunks(corrupted));
}

test "png rejects invalid dimensions and mismatched lengths" {
    const alloc = std.testing.allocator;
    try std.testing.expectError(error.InvalidDimensions, encodeRgba(alloc, 0, 10, &.{}));
    try std.testing.expectError(error.InvalidDimensions, encodeRgba(alloc, 10, 0, &.{}));
    try std.testing.expectError(error.InvalidBufferLength, encodeRgba(alloc, 4, 4, "short"));
}
