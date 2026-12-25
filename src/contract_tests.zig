//! Contract, HashMap, zero-float, zero-bit field, and dual-backend differential tests.

const std = @import("std");
const hyper_value = @import("hyper_value");
const test_options = @import("test_options");

const nb = hyper_value.nan_box64;

fn runEncoding(comptime enc: hyper_value.Encoding) bool {
    return if (test_options.encoding) |name| std.mem.eql(u8, name, @tagName(enc)) else true;
}

const Kind = enum(u4) {
    none = 0,
    one = 1,
    two = 2,
};

const SignedKind = enum(i4) {
    neg = -2,
    zero = 0,
    pos = 3,
};

const SharedSpec = union(enum) {
    float: f64,
    int32: i32,
    u48_val: u48,
    boolean: bool,
    nil,
    kind: Kind,
    skind: SignedKind,
};

const TrailingZeroBit = packed struct(u48) {
    payload: u48,
    marker: u0,
};

const ZeroBitEnum = enum(u0) {
    only = 0,
};

const EmptyPacked = packed struct(u0) {};

const ZeroBitSpec = union(enum) {
    float: f64,
    trailing_u0: TrailingZeroBit,
    pure_u0: u0,
    z_enum: ZeroBitEnum,
    z_struct: EmptyPacked,
};

const FloatLessSpec = union(enum) {
    id: u32,
    int48: i48,
    kind: Kind,
    empty,
};

const NestedStruct = struct {
    flag: bool,
    score: f64,
    small: f32,
    raw: u17,
};

const NestedUnion = union(enum) {
    scalar: f64,
    pair: NestedStruct,
    ptr: ?*const u32,
};

const WideSpec = union(enum) {
    float: f64,
    float32: f32,
    float16: f16,
    float128: f128,
    wide_u64: u64,
    wide_i128: i128,
    native_usize: usize,
    ptr: ?*const u32,
    nested: NestedUnion,
    bytes: [5]u8,
    v9,
    v10,
};

test "nan_box64 capability check rejects invalid Spec variants with exact reasons" {
    try std.testing.expect(nb.supports(SharedSpec));
    try std.testing.expect(nb.supports(ZeroBitSpec));
    try std.testing.expect(nb.supports(FloatLessSpec));

    try std.testing.expectEqual(nb.RejectReason.not_tagged_union, nb.rejectReason(u64).?);
    try std.testing.expectEqual(nb.RejectReason.not_tagged_union, nb.rejectReason(union { a: u32, b: f64 }).?);
    try std.testing.expectEqual(nb.RejectReason.empty_union, nb.rejectReason(union(enum) {}).?);
    try std.testing.expectEqual(nb.RejectReason.multiple_f64_variants, nb.rejectReason(union(enum) { a: f64, b: f64 }).?);

    const NineVariants = union(enum) { v0, v1, v2, v3, v4, v5, v6, v7, v8 };
    try std.testing.expectEqual(nb.RejectReason{ .too_many_non_float_variants = 9 }, nb.rejectReason(NineVariants).?);
    const TwelveVariants = union(enum) { v0, v1, v2, v3, v4, v5, v6, v7, v8, v9, v10, v11 };
    try std.testing.expectEqual(nb.RejectReason{ .too_many_non_float_variants = 12 }, nb.rejectReason(TwelveVariants).?);

    try std.testing.expectEqual(
        nb.RejectReason{ .unsupported_payload = .{ .field_name = "ch", .kind = .platform_width_type } },
        nb.rejectReason(union(enum) { ch: c_char }).?,
    );
    try std.testing.expectEqual(
        nb.RejectReason{ .unsupported_payload = .{ .field_name = "sz", .kind = .platform_width_type } },
        nb.rejectReason(union(enum) { sz: usize }).?,
    );
    try std.testing.expectEqual(
        nb.RejectReason{ .unsupported_payload = .{ .field_name = "big", .kind = .integer_too_wide } },
        nb.rejectReason(union(enum) { big: u49 }).?,
    );
    try std.testing.expectEqual(
        nb.RejectReason{ .unsupported_payload = .{ .field_name = "ptr", .kind = .pointer_not_supported } },
        nb.rejectReason(union(enum) { ptr: *const u8 }).?,
    );
    try std.testing.expectEqual(
        nb.RejectReason{ .unsupported_payload = .{ .field_name = "st", .kind = .non_packed_struct } },
        nb.rejectReason(union(enum) { st: NestedStruct }).?,
    );
    try std.testing.expectEqual(
        nb.RejectReason{ .unsupported_payload = .{ .field_name = "ne", .kind = .non_exhaustive_enum } },
        nb.rejectReason(union(enum) { ne: enum(u4) { a = 0, _ } }).?,
    );
}

test "Value encoding visibility: fromBits/toBits/bitEql exist only on nan_box64" {
    if (comptime runEncoding(.nan_box64)) {
        const Boxed = hyper_value.Value(SharedSpec, .{ .encoding = .nan_box64 });
        try std.testing.expect(@sizeOf(Boxed) == 8);
        try std.testing.expect(Boxed.encoding == .nan_box64);
        try std.testing.expect(@hasDecl(Boxed, "fromBits"));
        try std.testing.expect(@hasDecl(Boxed, "toBits"));
        try std.testing.expect(@hasDecl(Boxed, "bitEql"));
        try std.testing.expect(@hasDecl(Boxed, "HashContext"));
    }
    if (comptime runEncoding(.tagged_union)) {
        const Native = hyper_value.Value(SharedSpec, .{ .encoding = .tagged_union });
        try std.testing.expect(Native.encoding == .tagged_union);
        try std.testing.expect(!@hasDecl(Native, "fromBits"));
        try std.testing.expect(!@hasDecl(Native, "toBits"));
        try std.testing.expect(!@hasDecl(Native, "bitEql"));
        try std.testing.expect(@hasDecl(Native, "HashContext"));
    }
}

fn verifyHashMapBehavior(comptime V: type) !void {
    var map = std.HashMap(V, u32, V.HashContext, std.hash_map.default_max_load_percentage).init(std.testing.allocator);
    defer map.deinit();

    const pos_zero = V.init(.{ .float = 0.0 });
    const neg_zero = V.init(.{ .float = -0.0 });
    const qnan = V.init(.{ .float = @bitCast(@as(u64, 0x7FF8_0000_0000_0123)) });
    const snan = V.init(.{ .float = @bitCast(@as(u64, 0x7FF0_0000_0000_0001)) });
    const neg_nan = V.init(.{ .float = @bitCast(@as(u64, 0xFFF8_0000_0000_0042)) });
    const int_zero = V.init(.{ .int32 = 0 });

    // SameValueZero equality & hash consistency.
    try std.testing.expect(pos_zero.eql(neg_zero));
    try std.testing.expectEqual(pos_zero.hash(), neg_zero.hash());
    try std.testing.expect(qnan.eql(qnan));
    try std.testing.expect(qnan.eql(snan));
    try std.testing.expect(qnan.eql(neg_nan));
    try std.testing.expectEqual(qnan.hash(), snan.hash());
    try std.testing.expectEqual(qnan.hash(), neg_nan.hash());
    try std.testing.expect(!pos_zero.eql(int_zero));

    // Alternating +0.0 / -0.0 must reuse a single HashMap entry.
    try map.put(pos_zero, 10);
    try map.put(neg_zero, 20);
    try map.put(int_zero, 30);
    try std.testing.expectEqual(@as(usize, 2), map.count());
    try std.testing.expectEqual(@as(u32, 20), map.get(pos_zero).?);
    try std.testing.expectEqual(@as(u32, 20), map.get(neg_zero).?);
    try std.testing.expectEqual(@as(u32, 30), map.get(int_zero).?);

    // NaNs insert and look up reliably without duplicate keys.
    try map.put(qnan, 40);
    try map.put(snan, 50);
    try map.put(neg_nan, 60);
    try std.testing.expectEqual(@as(usize, 3), map.count());
    try std.testing.expectEqual(@as(u32, 60), map.get(qnan).?);
    try std.testing.expect(map.remove(snan));
    try std.testing.expect(map.get(neg_nan) == null);
    try std.testing.expectEqual(@as(usize, 2), map.count());
}

test "HashContext SameValueZero handles NaN and +0.0/-0.0 keys cleanly in HashMap" {
    if (comptime runEncoding(.nan_box64)) {
        try verifyHashMapBehavior(hyper_value.Value(SharedSpec, .{ .encoding = .nan_box64 }));
    }
    if (comptime runEncoding(.tagged_union)) {
        try verifyHashMapBehavior(hyper_value.Value(SharedSpec, .{ .encoding = .tagged_union }));
    }
}

test "nan_box64 supports zero-float Schemas and rejects all unboxed bit patterns" {
    if (!comptime runEncoding(.nan_box64)) return;

    const V = hyper_value.Value(FloatLessSpec, .{ .encoding = .nan_box64 });
    const a = V.init(.{ .id = 0xCAFE_BABE });
    const b = V.init(.{ .int48 = -1234567890 });
    const c = V.init(.{ .kind = .two });
    const d = V.init(.empty);

    try std.testing.expectEqual(FloatLessSpec{ .id = 0xCAFE_BABE }, a.view());
    try std.testing.expectEqual(FloatLessSpec{ .int48 = -1234567890 }, b.view());
    try std.testing.expectEqual(FloatLessSpec{ .kind = .two }, c.view());
    try std.testing.expectEqual(FloatLessSpec.empty, d.view());
    try std.testing.expect(V.fromBits(a.toBits()).?.eql(a));

    // Zero-float schemas must reject every bit pattern below TAG_BASE including 0, -0.0, 1.0, and NaNs.
    try std.testing.expect(V.fromBits(0) == null);
    try std.testing.expect(V.fromBits(nb.NEGATIVE_ZERO) == null);
    try std.testing.expect(V.fromBits(@bitCast(@as(f64, 1.0))) == null);
    try std.testing.expect(V.fromBits(nb.CANONICAL_NAN) == null);
    try std.testing.expect(V.fromBits(nb.TAG_BASE - 1) == null);

    const bogus = V{ .bits = 0 };
    try std.testing.expect(!bogus.validate());
    try std.testing.expect(bogus.tryView() == null);
    try std.testing.expect(bogus.as(.empty) == null);
}

test "nan_box64 handles zero-bit and trailing u0 fields at offset 48 without illegal shift" {
    if (!comptime runEncoding(.nan_box64)) return;

    const V = hyper_value.Value(ZeroBitSpec, .{ .encoding = .nan_box64 });
    const t0 = V.init(.{ .trailing_u0 = .{ .payload = 0xABCD_1234_5678, .marker = 0 } });
    const t1 = V.init(.{ .pure_u0 = 0 });
    const t2 = V.init(.{ .z_enum = .only });
    const t3 = V.init(.{ .z_struct = .{} });

    try std.testing.expectEqual(@as(u48, 0xABCD_1234_5678), V.fromBits(t0.toBits()).?.as(.trailing_u0).?.payload);
    try std.testing.expectEqual(@as(u0, 0), V.fromBits(t1.toBits()).?.as(.pure_u0).?);
    try std.testing.expectEqual(ZeroBitEnum.only, V.fromBits(t2.toBits()).?.as(.z_enum).?);
    try std.testing.expectEqual(EmptyPacked{}, V.fromBits(t3.toBits()).?.as(.z_struct).?);
    try std.testing.expect(V.fromBits(t1.toBits() | 1) == null);
}

test "tagged_union supports wide payloads, pointers, aggregates, >8 variants, and multi-float normalization" {
    if (!comptime runEncoding(.tagged_union)) return;

    const V = hyper_value.Value(WideSpec, .{ .encoding = .tagged_union });
    var target_a: u32 = 1;
    var target_b: u32 = 1;

    const n64 = V.init(.{ .float = @bitCast(@as(u64, 0x7FF0_0000_0000_0001)) });
    const n32 = V.init(.{ .float32 = @bitCast(@as(u32, 0xFFC0_0001)) });
    const n16 = V.init(.{ .float16 = @bitCast(@as(u16, 0xFC01)) });
    const n128 = V.init(.{ .float128 = @bitCast(@as(u128, (@as(u128, 0x7FFF) << 112) | 1)) });

    try std.testing.expect(n64.validate() and std.math.isNan(n64.as(.float).?));
    try std.testing.expectEqual(nb.CANONICAL_NAN, @as(u64, @bitCast(n64.as(.float).?)));
    try std.testing.expect(n32.eql(V.init(.{ .float32 = std.math.nan(f32) })));
    try std.testing.expect(n16.eql(V.init(.{ .float16 = std.math.nan(f16) })));
    try std.testing.expect(n128.eql(V.init(.{ .float128 = std.math.nan(f128) })));

    // Corrupt direct float NaN bypassed via raw field still detected by validate/tryView/as.
    const corrupt = V{ .value = .{ .float = @bitCast(@as(u64, 0x7FF0_0000_0000_0009)) } };
    try std.testing.expect(!corrupt.validate());
    try std.testing.expect(corrupt.tryView() == null);
    try std.testing.expect(corrupt.as(.float) == null);

    // Pointers compare by identity, not dereference.
    const pa = V.init(.{ .ptr = &target_a });
    const pb = V.init(.{ .ptr = &target_b });
    try std.testing.expect(!pa.eql(pb));
    try std.testing.expect(pa.eql(V.init(.{ .ptr = &target_a })));
    try std.testing.expect(!pa.eql(V.init(.{ .ptr = null })));

    // Nested struct + nested union + uninitialized padding + non-byte integer + NaN/-0.0 equality/hash.
    const st_a = V.init(.{
        .nested = .{ .pair = .{ .flag = true, .score = -0.0, .small = @bitCast(@as(u32, 0x7F80_0001)), .raw = 0x1_0005 } },
    });
    const st_b = V.init(.{
        .nested = .{ .pair = .{ .flag = true, .score = 0.0, .small = @bitCast(@as(u32, 0xFFC0_0009)), .raw = 0x1_0005 } },
    });
    try std.testing.expect(st_a.eql(st_b));
    try std.testing.expectEqual(st_a.hash(), st_b.hash());

    const bytes_a = V.init(.{ .bytes = .{ 1, 2, 3, 4, 5 } });
    const bytes_b = V.init(.{ .bytes = .{ 1, 2, 3, 4, 5 } });
    try std.testing.expect(bytes_a.eql(bytes_b));
    try std.testing.expectEqual(bytes_a.hash(), bytes_b.hash());

    try std.testing.expectEqual(V.Tag.v10, V.init(.v10).tag());
}

test "preferredEncoding selects nan_box64 when supported and tagged_union otherwise" {
    try std.testing.expectEqual(hyper_value.Encoding.nan_box64, hyper_value.preferredEncoding(SharedSpec));
    try std.testing.expectEqual(hyper_value.Encoding.nan_box64, hyper_value.preferredEncoding(FloatLessSpec));
    try std.testing.expectEqual(hyper_value.Encoding.nan_box64, hyper_value.preferredEncoding(ZeroBitSpec));
    try std.testing.expectEqual(hyper_value.Encoding.tagged_union, hyper_value.preferredEncoding(WideSpec));
    try std.testing.expectEqual(hyper_value.Encoding.tagged_union, hyper_value.preferredEncoding(union(enum) { sz: usize, f: f64 }));
    try std.testing.expectEqual(hyper_value.Encoding.tagged_union, hyper_value.preferredEncoding(union(enum) { ch: c_char }));

    if (comptime runEncoding(.nan_box64)) {
        const Compact = hyper_value.Value(SharedSpec, .{ .encoding = hyper_value.preferredEncoding(SharedSpec) });
        try std.testing.expectEqual(hyper_value.Encoding.nan_box64, Compact.encoding);
        try std.testing.expectEqual(@as(usize, 8), @sizeOf(Compact));
        try std.testing.expectEqual(@as(i32, 9), Compact.init(.{ .int32 = 9 }).as(.int32).?);
    }
    if (comptime runEncoding(.tagged_union)) {
        const Wide = hyper_value.Value(WideSpec, .{ .encoding = hyper_value.preferredEncoding(WideSpec) });
        try std.testing.expectEqual(hyper_value.Encoding.tagged_union, Wide.encoding);
        try std.testing.expectEqual(@as(u64, std.math.maxInt(u64)), Wide.init(.{ .wide_u64 = std.math.maxInt(u64) }).as(.wide_u64).?);
    }
}

test "differential contract: nan_box64 and tagged_union agree on all observable semantics" {
    if (!comptime (runEncoding(.nan_box64) and runEncoding(.tagged_union))) return;

    const Boxed = hyper_value.Value(SharedSpec, .{ .encoding = .nan_box64 });
    const Native = hyper_value.Value(SharedSpec, .{ .encoding = .tagged_union });

    const cases = [_]SharedSpec{
        .{ .float = 0.0 },
        .{ .float = -0.0 },
        .{ .float = 1.5 },
        .{ .float = std.math.inf(f64) },
        .{ .float = -std.math.inf(f64) },
        .{ .float = @bitCast(@as(u64, 0x7FF0_0000_0000_0001)) },
        .{ .float = @bitCast(@as(u64, 0xFFF8_0000_0000_0077)) },
        .{ .int32 = 0 },
        .{ .int32 = std.math.minInt(i32) },
        .{ .int32 = std.math.maxInt(i32) },
        .{ .u48_val = 0xABCD_EF01_2345 },
        .{ .boolean = false },
        .{ .boolean = true },
        .nil,
        .{ .kind = .two },
        .{ .skind = .neg },
        .{ .skind = .pos },
    };

    for (cases) |c1| {
        const b1 = Boxed.init(c1);
        const n1 = Native.init(c1);
        try std.testing.expect(b1.validate());
        try std.testing.expect(n1.validate());
        try std.testing.expectEqual(b1.tag(), n1.tag());
        try std.testing.expect(b1.tryView() != null and n1.tryView() != null);

        for (cases) |c2| {
            const b2 = Boxed.init(c2);
            const n2 = Native.init(c2);
            try std.testing.expectEqual(b1.eql(b2), n1.eql(n2));
            if (b1.eql(b2)) {
                try std.testing.expectEqual(b1.hash(), b2.hash());
                try std.testing.expectEqual(n1.hash(), n2.hash());
            }
        }
    }
}

noinline fn optimizedWordFromF64(comptime W: type, raw: *u64) W {
    @setFloatMode(.optimized);
    std.mem.doNotOptimizeAway(raw);
    return W.fromF64(@bitCast(raw.*));
}

noinline fn optimizedInit(comptime V: type, comptime F: type, raw: *const @Int(.unsigned, @typeInfo(F).float.bits)) V {
    @setFloatMode(.optimized);
    var copy = raw.*;
    std.mem.doNotOptimizeAway(&copy);
    return V.init(.{ .float = @bitCast(copy) });
}

test "NaN canonicalization holds at runtime when called from @setFloatMode(.optimized)" {
    const DefaultW = hyper_value.Word(enum(u3) { a = 0 }, .{});
    const SentinelW = hyper_value.Word(enum(u3) { a = 0 }, .{ .positive_zero = .{ .tag = .a, .payload = 0 } });
    const Boxed64 = hyper_value.Value(union(enum) { float: f64, tag: u32 }, .{ .encoding = .nan_box64 });
    const Flat64 = hyper_value.Value(union(enum) { float: f64, tag: u32 }, .{ .encoding = .tagged_union });
    const Flat32 = hyper_value.Value(union(enum) { float: f32, tag: u64 }, .{ .encoding = .tagged_union });
    const Flat16 = hyper_value.Value(union(enum) { float: f16, tag: u64 }, .{ .encoding = .tagged_union });
    const Wide128 = hyper_value.Value(union(enum) { float: f128, pair: struct { a: u64, b: u64 } }, .{ .encoding = .tagged_union });

    const spoofs64 = [_]u64{
        0xFFF8_0000_0000_0001,
        0x7FF8_0000_0000_0001,
        0x7FF0_0000_0000_0001,
        0xFFFF_FFFF_FFFF_FFFF,
    };
    for (spoofs64) |bits| {
        var r = bits;
        try std.testing.expectEqual(nb.CANONICAL_NAN, optimizedWordFromF64(DefaultW, &r).raw);
        try std.testing.expectEqual(nb.CANONICAL_NAN, optimizedWordFromF64(SentinelW, &r).raw);
        const b = optimizedInit(Boxed64, f64, &r);
        try std.testing.expect(b.validate());
        try std.testing.expectEqual(nb.CANONICAL_NAN, b.toBits());
        const n = optimizedInit(Flat64, f64, &r);
        try std.testing.expect(n.validate());
        try std.testing.expectEqual(nb.CANONICAL_NAN, @as(u64, @bitCast(n.as(.float).?)));
    }

    // Preserve +/-0.0, +/-inf, and subnormals under .optimized callers.
    const preserved64 = [_]u64{
        0x8000_0000_0000_0000, // -0.0
        0x7FF0_0000_0000_0000, // +inf
        0xFFF0_0000_0000_0000, // -inf
        0x0000_0000_0000_0001, // subnormal
    };
    for (preserved64) |bits| {
        var r = bits;
        try std.testing.expectEqual(bits, optimizedWordFromF64(DefaultW, &r).raw);
        try std.testing.expectEqual(bits, optimizedWordFromF64(SentinelW, &r).raw);
        try std.testing.expectEqual(bits, optimizedInit(Boxed64, f64, &r).toBits());
        try std.testing.expectEqual(bits, @as(u64, @bitCast(optimizedInit(Flat64, f64, &r).as(.float).?)));
    }
    var pos_zero: u64 = 0;
    try std.testing.expectEqual(@as(u64, 0), optimizedWordFromF64(DefaultW, &pos_zero).raw);
    try std.testing.expectEqual(SentinelW.positive_zero_bits.?, optimizedWordFromF64(SentinelW, &pos_zero).raw);

    // f32, f16 (flat), and f128 (non-flat native union) NaN canonicalization.
    var s32: u32 = 0x7FC0_0001;
    try std.testing.expectEqual(@as(u32, 0x7FC0_0000), @as(u32, @bitCast(optimizedInit(Flat32, f32, &s32).as(.float).?)));
    var s16: u16 = 0x7E01;
    try std.testing.expectEqual(@as(u16, 0x7E00), @as(u16, @bitCast(optimizedInit(Flat16, f16, &s16).as(.float).?)));
    var s128: u128 = (@as(u128, 0x7FFF_8000_0000_0000) << 64) | 1;
    const expected128: u128 = @as(u128, 0x7FFF_8000_0000_0000) << 64;
    try std.testing.expectEqual(expected128, @as(u128, @bitCast(optimizedInit(Wide128, f128, &s128).as(.float).?)));
}

test "large unsigned SpecTag backing enums compile and roundtrip cleanly across targets" {
    const SpecU32 = union(enum(u32)) { float: f64, hi = 0x8000_0001 };
    const SpecU64 = union(enum(u64)) { float: f64, hi = 0x8000_0000_0000_0001 };
    const SpecU128 = union(enum(u128)) { float: f64, hi = (@as(u128, 1) << 100) + 7 };

    inline for (.{ SpecU32, SpecU64, SpecU128 }) |S| {
        inline for (.{ hyper_value.Encoding.nan_box64, hyper_value.Encoding.tagged_union }) |enc| {
            const V = hyper_value.Value(S, .{ .encoding = enc });
            const a = V.init(.{ .float = 2.5 });
            const b = V.init(.{ .hi = {} });
            try std.testing.expectEqual(std.meta.Tag(S).float, a.tag());
            try std.testing.expectEqual(std.meta.Tag(S).hi, b.tag());
            try std.testing.expectEqual(std.meta.Tag(S).hi, b.view());
            try std.testing.expect(!a.eql(b));
        }
    }
}

test "hash avoids flat tagged_union zero-product tag collapse and NanBox64 high-stride bias" {
    const FlatSpec = union(enum) { a: u64, b: u64, c: u64, d: u64, e: u64, f: u64, g: u64, h: u64 };
    const FlatVal = hyper_value.Value(FlatSpec, .{ .encoding = .tagged_union });
    const magic: u64 = 0xa076_1d64_78bd_642f;
    const flat_hashes = [_]u64{
        FlatVal.init(.{ .a = magic }).hash(),
        FlatVal.init(.{ .b = magic }).hash(),
        FlatVal.init(.{ .c = magic }).hash(),
        FlatVal.init(.{ .d = magic }).hash(),
        FlatVal.init(.{ .e = magic }).hash(),
        FlatVal.init(.{ .f = magic }).hash(),
        FlatVal.init(.{ .g = magic }).hash(),
        FlatVal.init(.{ .h = magic }).hash(),
    };
    for (flat_hashes, 0..) |h1, i| {
        for (flat_hashes[i + 1 ..]) |h2| {
            try std.testing.expect(h1 != h2);
        }
    }

    const BoxSpec = union(enum) { handle: packed struct(u48) { low: u32, high: u16 }, nil };
    const BoxVal = hyper_value.Value(BoxSpec, .{ .encoding = .nan_box64 });
    var buckets: [4096]bool = @splat(false);
    var used: usize = 0;
    for (0..4096) |i| {
        const h = BoxVal.init(.{ .handle = .{ .low = 0, .high = @intCast(i) } }).hash();
        const b: usize = @intCast(h & 4095);
        if (!buckets[b]) {
            buckets[b] = true;
            used += 1;
        }
    }
    // Ideal occupancy for 4096 balls in 4096 bins is ~(1 - 1/e) * 4096 ≈ 2589.
    try std.testing.expect(used > 2350);
}

fn sampleFlatFn() void {}

test "validateFlatPayload rejects dirty narrow float upper bits and invalid pointers" {
    const FnPtr = *const fn () void;
    const Spec16 = union(enum) { f16v: f16, ptr: *align(8) u64, wide: u64, fnp: FnPtr };
    const V16 = hyper_value.Value(Spec16, .{ .encoding = .tagged_union });
    const Spec32 = union(enum) { f32v: f32, ptr: *align(8) u64, wide: u64 };
    const V32 = hyper_value.Value(Spec32, .{ .encoding = .tagged_union });
    var target: u64 align(8) = 42;
    const ok_ptr = V16.init(.{ .ptr = &target });
    try std.testing.expect(ok_ptr.validate());
    try std.testing.expectEqual(@as(u64, 42), ok_ptr.as(.ptr).?.*);

    const ok_fn = V16.init(.{ .fnp = &sampleFlatFn });
    try std.testing.expect(ok_fn.validate());
    try std.testing.expect(ok_fn.as(.fnp).? == &sampleFlatFn);

    if (@hasField(V16, "flat")) {
        // Dirty high bits on f16 / f32 payloads must fail validation on flat storage.
        var dirty_f16 = V16.init(.{ .f16v = 1.0 });
        dirty_f16.flat.payload |= (@as(u64, 1) << 20);
        try std.testing.expect(!dirty_f16.validate());
        try std.testing.expect(dirty_f16.tryView() == null);

        var dirty_f32 = V32.init(.{ .f32v = 1.0 });
        dirty_f32.flat.payload |= (@as(u64, 1) << 40);
        try std.testing.expect(!dirty_f32.validate());
        try std.testing.expect(dirty_f32.tryView() == null);

        // Null or unaligned non-allowzero pointers must fail validation on flat storage.
        var null_ptr = ok_ptr;
        null_ptr.flat.payload = 0;
        try std.testing.expect(!null_ptr.validate());
        try std.testing.expect(null_ptr.tryView() == null);

        var unaligned_ptr = ok_ptr;
        unaligned_ptr.flat.payload = @intFromPtr(&target) + 1;
        try std.testing.expect(!unaligned_ptr.validate());
        try std.testing.expect(unaligned_ptr.tryView() == null);

        // High bits above usize width on 32-bit targets must fail validation.
        if (@bitSizeOf(usize) < 64) {
            var high_ptr = ok_ptr;
            high_ptr.flat.payload |= (@as(u64, 1) << 32);
            try std.testing.expect(!high_ptr.validate());
            try std.testing.expect(high_ptr.tryView() == null);
        }

        // Unaligned function pointers must fail validation when target ABI aligns functions > 1.
        if (@alignOf(fn () void) > 1) {
            var bad_fn = ok_fn;
            bad_fn.flat.payload |= 1;
            try std.testing.expect(!bad_fn.validate());
            try std.testing.expect(bad_fn.tryView() == null);
        }
    }
}

test "edge variant counts (N=0/1/2/8 nan_box64 and 1/2/10 flat tagged_union)" {
    const F0 = hyper_value.Value(union(enum) { float: f64 }, .{ .encoding = .nan_box64 });
    const f0 = F0.init(.{ .float = -0.0 });
    try std.testing.expectEqual(std.meta.Tag(F0.View).float, f0.tag());
    try std.testing.expect(f0.view() == .float);
    try std.testing.expect(f0.eql(F0.init(.{ .float = 0.0 })));
    try std.testing.expectEqual(f0.hash(), F0.init(.{ .float = 0.0 }).hash());

    const B1 = hyper_value.Value(union(enum) { float: f64, a: u32 }, .{ .encoding = .nan_box64 });
    try std.testing.expectEqual(@as(u32, 7), B1.init(.{ .a = 7 }).view().a);

    const B2 = hyper_value.Value(union(enum) { a: u16, b: bool }, .{ .encoding = .nan_box64 });
    try std.testing.expectEqual(@as(u16, 9), B2.init(.{ .a = 9 }).view().a);
    try std.testing.expect(B2.init(.{ .b = true }).view().b);

    const B8 = hyper_value.Value(union(enum) { v0: u8, v1: u8, v2: u8, v3: u8, v4: u8, v5: u8, v6: u8, v7: u48 }, .{ .encoding = .nan_box64 });
    const b8_last = B8.init(.{ .v7 = 0xABCD });
    try std.testing.expectEqual(@as(u48, 0xABCD), b8_last.view().v7);
    try std.testing.expectEqual(std.meta.Tag(B8.View).v7, b8_last.tag());

    const Flat1 = hyper_value.Value(union(enum(u64)) { a: u64 }, .{ .encoding = .tagged_union });
    try std.testing.expectEqual(@as(u64, 123), Flat1.init(.{ .a = 123 }).view().a);

    const Flat2 = hyper_value.Value(union(enum) { f: f32, u: u64 }, .{ .encoding = .tagged_union });
    try std.testing.expect(Flat2.init(.{ .f = -0.0 }).eql(Flat2.init(.{ .f = 0.0 })));
    try std.testing.expectEqual(@as(u64, 55), Flat2.init(.{ .u = 55 }).view().u);

    const Flat10 = hyper_value.Value(union(enum) {
        f: f16,
        a: u64,
        b: i64,
        c: u32,
        d: i32,
        e: bool,
        g: void,
        h: u8,
        i: i8,
        j: u16,
    }, .{ .encoding = .tagged_union });
    try std.testing.expect(Flat10.init(.{ .f = -0.0 }).eql(Flat10.init(.{ .f = 0.0 })));
    try std.testing.expectEqual(@as(u16, 999), Flat10.init(.{ .j = 999 }).view().j);
    try std.testing.expectEqual(@as(i64, -7), Flat10.init(.{ .b = -7 }).view().b);
}

test "max-width integer payload (u65535) hashes without u16 byte_len overflow" {
    const MaxIntSpec = union(enum) { wide: u65535 };
    const V = hyper_value.Value(MaxIntSpec, .{ .encoding = .tagged_union });
    const a = V.init(.{ .wide = 0 });
    const b = V.init(.{ .wide = 0 });
    try std.testing.expect(a.eql(b));
    try std.testing.expectEqual(a.hash(), b.hash());
}
