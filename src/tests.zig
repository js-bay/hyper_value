const std = @import("std");
const hyper_value = @import("hyper_value");

const AllTags = enum(u3) {
    t0 = 0,
    t1 = 1,
    t2 = 2,
    t3 = 3,
    t4 = 4,
    t5 = 5,
    t6 = 6,
    t7 = 7,
};

// Lua-like runtime: +0.0 remains a float, single nil tag, sparse enum fitting in u3.
const LuaTag = enum(u3) {
    int32 = 0,
    boolean = 1,
    nil = 2,
    handle = 4,
    object = 6,
};

const LuaWord = hyper_value.Word(LuaTag, .{});

// C-ABI sentinel runtime: raw 0 reserved as empty, +0.0 normalized to Int32(0).
const SentinelTag = enum(u3) {
    int32 = 0,
    boolean = 1,
    special = 2,
    handle = 3,
};

const SentinelWord = hyper_value.Word(SentinelTag, .{
    .positive_zero = hyper_value.TAG_BASE | 0,
});

test "Quiet-NaN bit 51 invariant holds for all 8 tag prefixes" {
    const W = hyper_value.Word(AllTags, .{});
    const quiet_bit: u64 = 1 << 51;
    inline for (@typeInfo(AllTags).@"enum".field_values) |val| {
        const t: AllTags = @fromBackingInt(@as(u3, val));
        const p = W.prefix(t);
        try std.testing.expect((p & quiet_bit) != 0);
        try std.testing.expect(p >= hyper_value.TAG_BASE);
    }
    try std.testing.expectEqual(@as(u64, 0xFFF8_0000_0000_0000), W.prefix(.t0));
    try std.testing.expectEqual(@as(u64, 0xFFFF_0000_0000_0000), W.prefix(.t7));
}

test "default Word preserves +0.0 as double and distinguishes 0 int vs 0.0 float" {
    const pos_zero = LuaWord.fromDouble(0.0);
    const neg_zero = LuaWord.fromDouble(-0.0);
    const int_zero = LuaWord.boxI32(.int32, 0);

    try std.testing.expectEqual(@as(u64, 0), pos_zero.raw);
    try std.testing.expect(pos_zero.isDouble());
    try std.testing.expect(pos_zero.tag() == null);
    try std.testing.expect(!pos_zero.is(.int32));
    try std.testing.expectEqual(@as(f64, 0.0), pos_zero.asDouble());
    try std.testing.expect(!std.math.isNegativeZero(pos_zero.asDouble()));

    try std.testing.expectEqual(hyper_value.NEGATIVE_ZERO, neg_zero.raw);
    try std.testing.expect(neg_zero.isDouble());
    try std.testing.expect(std.math.isNegativeZero(neg_zero.asDouble()));

    try std.testing.expect(!int_zero.isDouble());
    try std.testing.expect(int_zero.is(.int32));
    try std.testing.expectEqual(LuaTag.int32, int_zero.tag().?);
    try std.testing.expectEqual(@as(i32, 0), int_zero.asI32());
}

test "double encoding handles infinities, subnormals, and sNaN canonicalization" {
    const pi = LuaWord.fromDouble(3.141592653589793);
    try std.testing.expect(pi.isDouble());
    try std.testing.expectEqual(3.141592653589793, pi.asDouble());

    const inf = LuaWord.fromDouble(std.math.inf(f64));
    try std.testing.expect(inf.isDouble());
    try std.testing.expect(std.math.isPositiveInf(inf.asDouble()));

    const ninf = LuaWord.fromDouble(-std.math.inf(f64));
    try std.testing.expect(ninf.isDouble());
    try std.testing.expect(std.math.isNegativeInf(ninf.asDouble()));

    const subnormal = LuaWord.fromDouble(@bitCast(@as(u64, 1)));
    try std.testing.expect(subnormal.isDouble());
    try std.testing.expectEqual(@as(u64, 1), subnormal.raw);

    const qnan = LuaWord.fromDouble(std.math.nan(f64));
    try std.testing.expect(qnan.isDouble());
    try std.testing.expect(std.math.isNan(qnan.asDouble()));
    try std.testing.expectEqual(hyper_value.CANONICAL_NAN, qnan.raw);

    const pos_snan = LuaWord.fromDouble(@bitCast(@as(u64, 0x7FF0_0000_0000_0001)));
    try std.testing.expectEqual(hyper_value.CANONICAL_NAN, pos_snan.raw);
    try std.testing.expect(pos_snan.isDouble());

    const neg_snan = LuaWord.fromDouble(@bitCast(@as(u64, 0xFFF0_0000_0000_0001)));
    try std.testing.expectEqual(hyper_value.CANONICAL_NAN, neg_snan.raw);
    try std.testing.expect(neg_snan.isDouble());

    const raw_neg_snan = LuaWord{ .raw = 0xFFF0_0000_0000_0001 };
    try std.testing.expect(raw_neg_snan.isDouble());
    try std.testing.expectEqual(hyper_value.CANONICAL_NAN, @as(u64, @bitCast(raw_neg_snan.asDouble())));
}

test "sparse enum tags and 48-bit payloads decode cleanly" {
    const nil_val = LuaWord.box(.nil, 0);
    const obj_val = LuaWord.box(.object, 0xABCD_1234_5678);
    const int_min = LuaWord.boxI32(.int32, std.math.minInt(i32));
    const int_max = LuaWord.boxI32(.int32, std.math.maxInt(i32));
    const unassigned = LuaWord{ .raw = 0xFFFB_0000_0000_0001 };

    try std.testing.expectEqual(LuaTag.nil, nil_val.tag().?);
    try std.testing.expect(nil_val.is(.nil));
    try std.testing.expect(!nil_val.isDouble());

    try std.testing.expectEqual(LuaTag.object, obj_val.tag().?);
    try std.testing.expectEqual(@as(u48, 0xABCD_1234_5678), obj_val.payload());

    try std.testing.expectEqual(std.math.minInt(i32), int_min.asI32());
    try std.testing.expectEqual(std.math.maxInt(i32), int_max.asI32());

    try std.testing.expect(!unassigned.isDouble());
    try std.testing.expect(unassigned.tag() == null);
}

test "sentinel mode reserves raw 0 as empty and normalizes +0.0" {
    const e = SentinelWord.empty();
    try std.testing.expect(e.isEmpty());
    try std.testing.expect(!e.isValid());
    try std.testing.expect(!e.isDouble());
    try std.testing.expect(e.tag() == null);

    const pz = SentinelWord.fromDouble(0.0);
    try std.testing.expect(pz.isValid());
    try std.testing.expect(!pz.isEmpty());
    try std.testing.expect(!pz.isDouble());
    try std.testing.expect(pz.is(.int32));
    try std.testing.expectEqual(@as(i32, 0), pz.asI32());

    const nz = SentinelWord.fromDouble(-0.0);
    try std.testing.expect(nz.isDouble());
    try std.testing.expect(std.math.isNegativeZero(nz.asDouble()));
}

test "auto-sized enum (u2) works as TagType" {
    const SmallTag = enum { int32, flag, unit };
    const SmallWord = hyper_value.Word(SmallTag, .{});

    const v = SmallWord.box(.unit, 99);
    try std.testing.expect(v.is(.unit));
    try std.testing.expectEqual(SmallTag.unit, v.tag().?);
    try std.testing.expectEqual(@as(u48, 99), v.payload());
}
