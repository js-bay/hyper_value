const std = @import("std");
const hyper_value = @import("hyper_value");

const BenchTag = enum(u3) {
    int32 = 0,
    boolean = 1,
    nil = 2,
    handle = 3,
};

const BenchWord = hyper_value.Word(BenchTag, .{});

const BenchSpec = union(enum) {
    float: f64,
    int32: i32,
    boolean: bool,
    nil,
    handle: u48,
};

const BenchSchemaBoxed = hyper_value.Value(BenchSpec, .{ .encoding = .nan_box64 });
const BenchSchemaUnion = hyper_value.Value(BenchSpec, .{ .encoding = .tagged_union });

const TrackingAllocator = struct {
    backing: std.mem.Allocator,
    live_bytes: usize = 0,
    peak_bytes: usize = 0,
    alloc_count: usize = 0,

    fn allocator(self: *TrackingAllocator) std.mem.Allocator {
        return .{
            .ptr = self,
            .vtable = &.{
                .alloc = alloc,
                .resize = resize,
                .remap = remap,
                .free = free,
            },
        };
    }

    fn recordAlloc(self: *TrackingAllocator, n: usize) void {
        self.live_bytes += n;
        if (self.live_bytes > self.peak_bytes) self.peak_bytes = self.live_bytes;
        self.alloc_count += 1;
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const self: *TrackingAllocator = @ptrCast(@alignCast(ctx));
        const res = self.backing.rawAlloc(len, alignment, ret_addr) orelse return null;
        self.recordAlloc(len);
        return res;
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        const self: *TrackingAllocator = @ptrCast(@alignCast(ctx));
        if (!self.backing.rawResize(memory, alignment, new_len, ret_addr)) return false;
        if (new_len >= memory.len) {
            self.live_bytes += new_len - memory.len;
            if (self.live_bytes > self.peak_bytes) self.peak_bytes = self.live_bytes;
        } else {
            self.live_bytes -= memory.len - new_len;
        }
        return true;
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        const self: *TrackingAllocator = @ptrCast(@alignCast(ctx));
        const res = self.backing.rawRemap(memory, alignment, new_len, ret_addr) orelse return null;
        if (new_len >= memory.len) {
            self.live_bytes += new_len - memory.len;
            if (self.live_bytes > self.peak_bytes) self.peak_bytes = self.live_bytes;
        } else {
            self.live_bytes -= memory.len - new_len;
        }
        return res;
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        const self: *TrackingAllocator = @ptrCast(@alignCast(ctx));
        self.backing.rawFree(memory, alignment, ret_addr);
        self.live_bytes -= memory.len;
    }
};

const BenchSummary = struct {
    elapsed_ns: u64,
    checksum: u64,
};

const EqlHashSummary = struct {
    elapsed_ns: u64,
    eql_hits: u64,
    hash_mix: u64,
};

fn nowTs(io: std.Io) std.Io.Clock.Timestamp {
    return std.Io.Clock.Timestamp.now(io, .awake);
}

fn elapsedNs(io: std.Io, start: std.Io.Clock.Timestamp) u64 {
    const ns = start.durationTo(nowTs(io)).raw.nanoseconds;
    return if (ns <= 0) 0 else @intCast(ns);
}

inline fn xorshift64(state: u64) u64 {
    var x = state;
    x ^= x << 13;
    x ^= x >> 7;
    x ^= x << 17;
    return x;
}

fn formatFootprint(buf: []u8, elem_bytes: usize, total_bytes: usize) []const u8 {
    if (total_bytes == 0) {
        return std.fmt.bufPrint(buf, "{d} B", .{elem_bytes}) catch "?";
    }
    if (total_bytes >= 1024 * 1024) {
        const mib = @as(f64, @floatFromInt(total_bytes)) / (1024.0 * 1024.0);
        return std.fmt.bufPrint(buf, "{d}B / {d:.1} MiB", .{ elem_bytes, mib }) catch "?";
    }
    if (total_bytes >= 1024) {
        const kib = @as(f64, @floatFromInt(total_bytes)) / 1024.0;
        return std.fmt.bufPrint(buf, "{d}B / {d:.1} KiB", .{ elem_bytes, kib }) catch "?";
    }
    return std.fmt.bufPrint(buf, "{d}B / {d} B", .{ elem_bytes, total_bytes }) catch "?";
}

fn printHeader() void {
    std.debug.print("\nhyper_value benchmark suite\n", .{});
    std.debug.print("{s:<36} {s:>18} {s:>12} {s:>14} {s:>18}\n", .{
        "Workload",
        "Size / Peak Heap",
        "Iterations",
        "Latency",
        "Throughput",
    });
}

fn printRow(name: []const u8, footprint: []const u8, iters: u64, elapsed_ns: u64) void {
    const ns_per_op = @as(f64, @floatFromInt(elapsed_ns)) / @as(f64, @floatFromInt(iters));
    const ops_per_sec = if (elapsed_ns > 0)
        @as(f64, @floatFromInt(iters)) / (@as(f64, @floatFromInt(elapsed_ns)) / 1_000_000_000.0)
    else
        0.0;
    std.debug.print("{s:<36} {s:>18} {d:>12} {d:>11.3} ns {d:>12.0} ops/s\n", .{
        name,
        footprint,
        iters,
        ns_per_op,
        ops_per_sec,
    });
}

fn runWordI32(io: std.Io, iters: u64) BenchSummary {
    var acc: i64 = 0;
    const start = nowTs(io);
    var i: u64 = 0;
    while (i < iters) : (i += 1) {
        var raw: i32 = @truncate(@as(i64, @intCast(i)));
        std.mem.doNotOptimizeAway(&raw);
        const w = BenchWord.fromI32(.int32, raw);
        if (w.asPayload(.int32, i32)) |v| acc +%= v;
    }
    const elapsed = elapsedNs(io, start);
    std.mem.doNotOptimizeAway(acc);
    return .{ .elapsed_ns = elapsed, .checksum = @bitCast(acc) };
}

fn runWordF64(io: std.Io, iters: u64) BenchSummary {
    var acc: f64 = 0;
    const start = nowTs(io);
    var i: u64 = 0;
    while (i < iters) : (i += 1) {
        var f: f64 = @as(f64, @floatFromInt(i & 0xFFFF)) * 0.25;
        std.mem.doNotOptimizeAway(&f);
        const w = BenchWord.fromF64(f);
        if (w.isF64()) acc += w.asF64();
    }
    const elapsed = elapsedNs(io, start);
    std.mem.doNotOptimizeAway(acc);
    return .{ .elapsed_ns = elapsed, .checksum = @bitCast(acc) };
}

fn runWordU48(io: std.Io, iters: u64) BenchSummary {
    var acc: u64 = 0;
    const start = nowTs(io);
    var i: u64 = 0;
    while (i < iters) : (i += 1) {
        var v = i;
        std.mem.doNotOptimizeAway(&v);
        const p: u48 = @truncate(v);
        const w = BenchWord.fromU48(.handle, p);
        if (w.tag()) |t| acc +%= @backingInt(t) + w.asU48();
    }
    const elapsed = elapsedNs(io, start);
    std.mem.doNotOptimizeAway(acc);
    return .{ .elapsed_ns = elapsed, .checksum = acc };
}

fn runValueInitView(comptime V: type, io: std.Io, iters: u64) BenchSummary {
    var acc: i64 = 0;
    const start = nowTs(io);
    var i: u64 = 0;
    while (i < iters) : (i += 1) {
        var raw: i32 = @truncate(@as(i64, @intCast(i)));
        std.mem.doNotOptimizeAway(&raw);
        const sv = V.init(.{ .int32 = raw });
        switch (sv.view()) {
            .int32 => |x| acc +%= x,
            .handle => |h| acc +%= @intCast(h),
            else => {},
        }
    }
    const elapsed = elapsedNs(io, start);
    std.mem.doNotOptimizeAway(acc);
    return .{ .elapsed_ns = elapsed, .checksum = @bitCast(acc) };
}

fn runNumericArrayPass(
    comptime V: type,
    allocator: std.mem.Allocator,
    io: std.Io,
    len: usize,
    passes: u64,
) !BenchSummary {
    const items = try allocator.alloc(V, len);
    defer allocator.free(items);

    for (items, 0..) |*slot, idx| {
        const mod = idx % 8;
        slot.* = if (mod == 0)
            V.init(.nil)
        else if (mod < 5)
            V.init(.{ .float = @as(f64, @floatFromInt((idx & 1023) + 1)) * 0.125 })
        else
            V.init(.{ .int32 = @as(i32, @intCast(idx & 0x7FFF)) - 16384 });
    }

    var acc: f64 = 0;
    const start = nowTs(io);
    var p: u64 = 0;
    while (p < passes) : (p += 1) {
        for (items) |*slot| {
            switch (slot.view()) {
                .float => |f| {
                    acc += f;
                    slot.* = V.init(.{ .float = f + 0.25 });
                },
                .int32 => |n| {
                    acc += @floatFromInt(n);
                    slot.* = V.init(.{ .int32 = n +% 1 });
                },
                .nil => {
                    acc += 1.0;
                },
                .boolean => |b| {
                    if (b) acc += 0.5;
                },
                .handle => |h| {
                    acc += @floatFromInt(h & 0xFF);
                },
            }
        }
    }
    const elapsed = elapsedNs(io, start);
    std.mem.doNotOptimizeAway(acc);
    std.mem.doNotOptimizeAway(items.ptr);
    return .{ .elapsed_ns = elapsed, .checksum = @bitCast(acc) };
}

fn runSlotDispatch(
    comptime V: type,
    allocator: std.mem.Allocator,
    io: std.Io,
    slot_count: usize,
    iters: u64,
) !BenchSummary {
    std.debug.assert(slot_count > 0 and (slot_count & (slot_count - 1)) == 0);
    const slots = try allocator.alloc(V, slot_count);
    defer allocator.free(slots);

    var seed: u64 = 0xD1B5_4A32_D192_ED03;
    for (slots, 0..) |*slot, idx| {
        seed = xorshift64(seed);
        slot.* = switch (seed % 5) {
            0 => V.init(.{ .float = @as(f64, @floatFromInt((idx & 255) + 1)) * 0.5 }),
            1 => V.init(.{ .int32 = @as(i32, @intCast(idx & 0xFFFF)) - 32768 }),
            2 => V.init(.{ .boolean = (seed & 8) != 0 }),
            3 => V.init(.nil),
            4 => V.init(.{ .handle = @truncate(seed) }),
            else => unreachable,
        };
    }

    const mask: u64 = @intCast(slot_count - 1);
    var rng: u64 = 0x9E37_79B9_7F4A_7C15;
    var i_acc: i64 = 0;
    var f_acc: f64 = 0;
    const start = nowTs(io);
    var i: u64 = 0;
    while (i < iters) : (i += 1) {
        rng = xorshift64(rng);
        const idx: usize = @intCast(rng & mask);
        switch (slots[idx].view()) {
            .float => |f| f_acc += f,
            .int32 => |n| i_acc +%= n,
            .boolean => |b| i_acc +%= @intFromBool(b),
            .nil => i_acc +%= 7,
            .handle => |h| i_acc +%= @intCast(h & 0xFFFF),
        }
    }
    const elapsed = elapsedNs(io, start);
    std.mem.doNotOptimizeAway(i_acc);
    std.mem.doNotOptimizeAway(f_acc);
    const f_bits: u64 = @bitCast(f_acc);
    const i_bits: u64 = @bitCast(i_acc);
    return .{ .elapsed_ns = elapsed, .checksum = f_bits ^ i_bits };
}

fn KeyCorpus(comptime V: type) type {
    return struct {
        keys: []V,
        probes: []V,

        fn deinit(self: @This(), allocator: std.mem.Allocator) void {
            allocator.free(self.probes);
            allocator.free(self.keys);
        }
    };
}

fn buildKeyCorpus(comptime V: type, allocator: std.mem.Allocator, count: usize) !KeyCorpus(V) {
    std.debug.assert(count >= 8 and (count & (count - 1)) == 0);
    const keys = try allocator.alloc(V, count);
    errdefer allocator.free(keys);
    const probes = try allocator.alloc(V, count);
    errdefer allocator.free(probes);

    keys[0] = V.init(.{ .float = 0.0 });
    keys[1] = V.init(.{ .float = -0.0 });
    keys[2] = V.init(.{ .float = std.math.nan(f64) });
    keys[3] = V.init(.{ .float = @bitCast(@as(u64, 0x7FF0_0000_0000_0001)) });
    keys[4] = V.init(.nil);
    keys[5] = V.init(.{ .boolean = true });
    keys[6] = V.init(.{ .boolean = false });

    for (keys[7..], 7..) |*slot, idx| {
        const u_mix: u64 = @as(u64, @intCast(idx)) *% 0x9E37_79B9_7F4A_7C15;
        slot.* = switch (idx % 3) {
            0 => V.init(.{ .float = @as(f64, @floatFromInt(idx)) * 0.375 - 128.0 }),
            1 => V.init(.{ .int32 = @bitCast(@as(u32, @truncate(u_mix))) }),
            2 => V.init(.{ .handle = @truncate(u_mix) }),
            else => unreachable,
        };
    }

    const mask: u64 = @intCast(count - 1);
    var seed: u64 = 0x243F_6A88_85A3_08D3;
    for (probes, 0..) |*slot, idx| {
        seed = xorshift64(seed);
        const pick: usize = @intCast(seed & mask);
        slot.* = switch (idx % 16) {
            0 => V.init(.{ .float = -0.0 }),
            1 => V.init(.{ .float = @bitCast(@as(u64, 0xFFF0_0000_0000_0005)) }),
            2 => V.init(.{ .float = 0.0 }),
            else => keys[pick],
        };
    }

    return .{ .keys = keys, .probes = probes };
}

fn runEqlHash(
    comptime V: type,
    allocator: std.mem.Allocator,
    io: std.Io,
    key_count: usize,
    iters: u64,
) !EqlHashSummary {
    const corpus = try buildKeyCorpus(V, allocator, key_count);
    defer corpus.deinit(allocator);

    const mask: u64 = @intCast(key_count - 1);
    var eql_hits: u64 = 0;
    var hash_mix: u64 = 0;
    const start = nowTs(io);
    var i: u64 = 0;
    while (i < iters) : (i += 1) {
        const a = corpus.keys[@intCast(i & mask)];
        const b = corpus.probes[@intCast((i *% 2654435761) & mask)];
        if (a.eql(b)) eql_hits += 1;
        hash_mix ^= a.hash();
    }
    const elapsed = elapsedNs(io, start);
    std.mem.doNotOptimizeAway(eql_hits);
    std.mem.doNotOptimizeAway(hash_mix);
    return .{
        .elapsed_ns = elapsed,
        .eql_hits = eql_hits,
        .hash_mix = hash_mix,
    };
}

fn runHashMapLookup(
    comptime V: type,
    allocator: std.mem.Allocator,
    io: std.Io,
    key_count: usize,
    iters: u64,
) !BenchSummary {
    const corpus = try buildKeyCorpus(V, allocator, key_count);
    defer corpus.deinit(allocator);

    const Map = std.HashMap(V, u32, V.HashContext, std.hash_map.default_max_load_percentage);
    var map = Map.init(allocator);
    defer map.deinit();
    try map.ensureTotalCapacity(@intCast(key_count));

    for (corpus.keys, 0..) |k, idx| {
        try map.put(k, @intCast(idx));
    }

    const mask: u64 = @intCast(key_count - 1);
    var rng: u64 = 0x517C_C1B7_2722_0A95;
    var acc: u64 = 0;
    const start = nowTs(io);
    var i: u64 = 0;
    while (i < iters) : (i += 1) {
        rng = xorshift64(rng);
        const key = corpus.probes[@intCast(rng & mask)];
        if (map.get(key)) |val| acc +%= val;
    }
    const elapsed = elapsedNs(io, start);
    std.mem.doNotOptimizeAway(acc);
    return .{ .elapsed_ns = elapsed, .checksum = acc };
}

fn benchValueSuite(
    comptime V: type,
    comptime label: []const u8,
    backing_alloc: std.mem.Allocator,
    io: std.Io,
    tight_iters: u64,
    array_len: usize,
    array_passes: u64,
    slot_count: usize,
    dispatch_iters: u64,
    key_count: usize,
    eql_iters: u64,
    map_iters: u64,
) !void {
    var fp_buf: [32]u8 = undefined;

    {
        const res = runValueInitView(V, io, tight_iters);
        const fp = formatFootprint(&fp_buf, @sizeOf(V), 0);
        printRow(label ++ ": init + view", fp, tight_iters, res.elapsed_ns);
    }
    {
        var tracker = TrackingAllocator{ .backing = backing_alloc };
        const res = try runNumericArrayPass(V, tracker.allocator(), io, array_len, array_passes);
        const fp = formatFootprint(&fp_buf, @sizeOf(V), tracker.peak_bytes);
        printRow(label ++ ": numeric array", fp, @as(u64, array_len) * array_passes, res.elapsed_ns);
    }
    {
        var tracker = TrackingAllocator{ .backing = backing_alloc };
        const res = try runSlotDispatch(V, tracker.allocator(), io, slot_count, dispatch_iters);
        const fp = formatFootprint(&fp_buf, @sizeOf(V), tracker.peak_bytes);
        printRow(label ++ ": slot dispatch", fp, dispatch_iters, res.elapsed_ns);
    }
    {
        var tracker = TrackingAllocator{ .backing = backing_alloc };
        const res = try runEqlHash(V, tracker.allocator(), io, key_count, eql_iters);
        const fp = formatFootprint(&fp_buf, @sizeOf(V), tracker.peak_bytes);
        printRow(label ++ ": eql + hash", fp, eql_iters, res.elapsed_ns);
    }
    {
        var tracker = TrackingAllocator{ .backing = backing_alloc };
        const res = try runHashMapLookup(V, tracker.allocator(), io, key_count, map_iters);
        const fp = formatFootprint(&fp_buf, @sizeOf(V), tracker.peak_bytes);
        printRow(label ++ ": HashMap lookup", fp, map_iters, res.elapsed_ns);
    }
}

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const io = init.io;

    const tight_iters: u64 = 50_000_000;
    const array_len: usize = 2_097_152;
    const array_passes: u64 = 8;
    const slot_count: usize = 4096;
    const dispatch_iters: u64 = 20_000_000;
    const key_count: usize = 65536;
    const eql_iters: u64 = 10_000_000;
    const map_iters: u64 = 10_000_000;

    printHeader();

    var fp_buf: [32]u8 = undefined;
    const word_fp = formatFootprint(&fp_buf, @sizeOf(BenchWord), 0);

    printRow("Word: fromI32 + asPayload(i32)", word_fp, tight_iters, runWordI32(io, tight_iters).elapsed_ns);
    printRow("Word: fromF64 + asF64", word_fp, tight_iters, runWordF64(io, tight_iters).elapsed_ns);
    printRow("Word: fromU48 + tag + asU48", word_fp, tight_iters, runWordU48(io, tight_iters).elapsed_ns);

    inline for (.{
        .{ BenchSchemaBoxed, "Value(nan_box64)" },
        .{ BenchSchemaUnion, "Value(tagged_union)" },
    }) |entry| {
        try benchValueSuite(
            entry[0],
            entry[1],
            allocator,
            io,
            tight_iters,
            array_len,
            array_passes,
            slot_count,
            dispatch_iters,
            key_count,
            eql_iters,
            map_iters,
        );
    }

    std.debug.print(
        "\nType layout summary: Word={d}B (align {d}), Value(nan_box64)={d}B (align {d}), Value(tagged_union)={d}B (align {d})\n",
        .{
            @sizeOf(BenchWord),
            @alignOf(BenchWord),
            @sizeOf(BenchSchemaBoxed),
            @alignOf(BenchSchemaBoxed),
            @sizeOf(BenchSchemaUnion),
            @alignOf(BenchSchemaUnion),
        },
    );
}

test "benchmark workloads produce matching results across encodings" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    try std.testing.expectEqual(@as(usize, 8), @sizeOf(BenchWord));
    try std.testing.expectEqual(@as(usize, 8), @sizeOf(BenchSchemaBoxed));
    try std.testing.expect(@sizeOf(BenchSchemaUnion) > @sizeOf(BenchSchemaBoxed));

    try std.testing.expect(runWordI32(io, 64).checksum != 0);
    try std.testing.expect(runWordF64(io, 64).checksum != 0);
    try std.testing.expect(runWordU48(io, 64).checksum != 0);

    const boxed_init = runValueInitView(BenchSchemaBoxed, io, 128);
    const union_init = runValueInitView(BenchSchemaUnion, io, 128);
    try std.testing.expectEqual(boxed_init.checksum, union_init.checksum);

    var t_boxed = TrackingAllocator{ .backing = allocator };
    var t_union = TrackingAllocator{ .backing = allocator };

    const boxed_array = try runNumericArrayPass(BenchSchemaBoxed, t_boxed.allocator(), io, 64, 3);
    const union_array = try runNumericArrayPass(BenchSchemaUnion, t_union.allocator(), io, 64, 3);
    try std.testing.expectEqual(boxed_array.checksum, union_array.checksum);
    try std.testing.expectEqual(@as(usize, 64 * @sizeOf(BenchSchemaBoxed)), t_boxed.peak_bytes);
    try std.testing.expectEqual(@as(usize, 64 * @sizeOf(BenchSchemaUnion)), t_union.peak_bytes);
    try std.testing.expectEqual(@as(usize, 0), t_boxed.live_bytes);
    try std.testing.expectEqual(@as(usize, 0), t_union.live_bytes);

    const boxed_dispatch = try runSlotDispatch(BenchSchemaBoxed, allocator, io, 64, 256);
    const union_dispatch = try runSlotDispatch(BenchSchemaUnion, allocator, io, 64, 256);
    try std.testing.expectEqual(boxed_dispatch.checksum, union_dispatch.checksum);

    const boxed_eql = try runEqlHash(BenchSchemaBoxed, allocator, io, 64, 256);
    const union_eql = try runEqlHash(BenchSchemaUnion, allocator, io, 64, 256);
    try std.testing.expectEqual(boxed_eql.eql_hits, union_eql.eql_hits);
    try std.testing.expect(boxed_eql.eql_hits > 0);

    t_boxed.peak_bytes = 0;
    t_union.peak_bytes = 0;
    const boxed_map = try runHashMapLookup(BenchSchemaBoxed, t_boxed.allocator(), io, 64, 256);
    const union_map = try runHashMapLookup(BenchSchemaUnion, t_union.allocator(), io, 64, 256);
    try std.testing.expectEqual(boxed_map.checksum, union_map.checksum);
    try std.testing.expect(boxed_map.checksum > 0);
    try std.testing.expect(t_union.peak_bytes > t_boxed.peak_bytes);
}
