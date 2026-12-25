const std = @import("std");
const hyper_value = @import("hyper_value");
const test_options = @import("test_options");
const nb = hyper_value.nan_box64;

fn runEncoding(comptime enc: hyper_value.Encoding) bool {
    return if (test_options.encoding) |name| std.mem.eql(u8, name, @tagName(enc)) else true;
}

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

const SparseTag = enum(u3) {
    int32 = 0,
    boolean = 1,
    nil = 2,
    handle = 4,
    object = 6,
};

const SentinelTag = enum(u3) {
    int32 = 0,
    boolean = 1,
    special = 2,
    handle = 3,
};

const FullWord = hyper_value.Word(AllTags, .{});
const SparseWord = hyper_value.Word(SparseTag, .{});
const SentWord = hyper_value.Word(SentinelTag, .{
    .positive_zero = .{ .tag = .int32 },
});

const SmallKind = enum(u4) {
    none = 0,
    a = 1,
    b = 2,
    c = 3,
};

const PackedWithEnum = packed struct(u16) {
    kind: SmallKind,
    flag: bool,
    low: u11,
};

const SchemaSpec = union(enum) {
    float: f64,
    int32: i32,
    small: i16,
    u48_id: u48,
    boolean: bool,
    nil,
    kind: SmallKind,
    packed_enum: PackedWithEnum,
};

const BoxedVal = hyper_value.Value(SchemaSpec, .{ .encoding = .nan_box64 });
const NativeVal = hyper_value.Value(SchemaSpec, .{ .encoding = .tagged_union });

fn fuzzWordBits(_: void, smith: *std.testing.Smith) !void {
    const raw = smith.value(u64);

    // 1. Dense 8-tag Word: every u64 is either an f64 or a valid tag, never both.
    const fw = FullWord{ .raw = raw };
    const fw_dbl = fw.isF64();
    const fw_tag = fw.tag();
    try std.testing.expect(fw_dbl != (fw_tag != null));
    try std.testing.expect(fw.classify() != .invalid);
    if (fw_dbl) {
        const d = fw.asF64();
        if (std.math.isNan(d)) {
            try std.testing.expectEqual(nb.CANONICAL_NAN, @as(u64, @bitCast(d)));
        } else {
            try std.testing.expectEqual(raw, @as(u64, @bitCast(d)));
        }
        try std.testing.expect(FullWord.fromF64(d).isF64());
    } else {
        const t = fw_tag.?;
        switch (t) {
            inline else => |ct| {
                try std.testing.expect(fw.is(ct));
                try std.testing.expectEqual(FullWord.fromU48(ct, fw.asU48()).raw, raw);
            },
        }
        try std.testing.expectEqual(nb.CANONICAL_NAN, @as(u64, @bitCast(fw.asF64())));
    }

    // 2. Sparse Word: unassigned tags (>= TAG_BASE) are neither f64 nor valid tags.
    const sw = SparseWord{ .raw = raw };
    try std.testing.expect(!(sw.isF64() and sw.tag() != null));
    if (sw.tag()) |t| {
        switch (t) {
            inline else => |ct| try std.testing.expect(sw.is(ct)),
        }
        try std.testing.expect(!sw.isF64());
        try std.testing.expect(sw.classify() == .tagged);
    } else if (raw >= nb.TAG_BASE) {
        try std.testing.expect(!sw.isF64());
        try std.testing.expect(sw.classify() == .invalid);
    }

    // 3. Sentinel Word: raw 0 is empty and invalid; never f64 or tagged.
    const cw = SentWord{ .raw = raw };
    try std.testing.expectEqual(raw == 0, cw.isEmpty());
    try std.testing.expectEqual(raw != 0, cw.isPresent());
    if (raw == 0) {
        try std.testing.expect(!cw.isF64());
        try std.testing.expect(cw.classify() == .empty);
        try std.testing.expect(cw.tag() == null);
    }
}

fn fuzzDoubleCanonicalization(_: void, smith: *std.testing.Smith) !void {
    const bits = smith.value(u64);
    const f: f64 = @bitCast(bits);

    const fw = FullWord.fromF64(f);
    try std.testing.expect(fw.isF64());
    try std.testing.expect(fw.tag() == null);
    if (std.math.isNan(f)) {
        try std.testing.expectEqual(nb.CANONICAL_NAN, fw.raw);
    } else {
        try std.testing.expectEqual(bits, fw.raw);
    }

    const cw = SentWord.fromF64(f);
    try std.testing.expect(cw.isPresent());
    try std.testing.expect(cw.classify() != .empty and cw.classify() != .invalid);
    if (bits == 0) {
        try std.testing.expectEqual(SentWord.positive_zero_bits.?, cw.raw);
        try std.testing.expect(!cw.isF64());
        try std.testing.expect(cw.is(.int32));
    } else {
        try std.testing.expect(cw.isF64());
        try std.testing.expect(cw.tag() == null);
        if (std.math.isNan(f)) {
            try std.testing.expectEqual(nb.CANONICAL_NAN, @as(u64, @bitCast(cw.asF64())));
        } else {
            try std.testing.expectEqual(bits, @as(u64, @bitCast(cw.asF64())));
        }
    }
}

fn fuzzSchemaRoundtripFor(comptime V: type, smith: *std.testing.Smith) !void {
    const spec = smith.value(SchemaSpec);
    const v = V.init(spec);
    const active = std.meta.activeTag(spec);

    try std.testing.expect(v.validate());
    try std.testing.expectEqual(active, v.tag());
    switch (active) {
        inline else => |ca| try std.testing.expect(v.is(ca)),
    }
    inline for (@typeInfo(V.Tag).@"enum".field_values) |val| {
        const t: V.Tag = @fromBackingInt(@as(@typeInfo(V.Tag).@"enum".tag_type, val));
        if (t != active) {
            try std.testing.expect(!v.is(t));
            try std.testing.expect(v.as(t) == null);
        }
    }

    const decoded = v.view();
    try std.testing.expectEqual(active, std.meta.activeTag(decoded));
    switch (spec) {
        .float => |expected| {
            const actual = decoded.float;
            const as_val = v.as(.float).?;
            if (std.math.isNan(expected)) {
                try std.testing.expect(std.math.isNan(actual));
                try std.testing.expectEqual(nb.CANONICAL_NAN, @as(u64, @bitCast(actual)));
                try std.testing.expectEqual(nb.CANONICAL_NAN, @as(u64, @bitCast(as_val)));
                try std.testing.expect(v.eql(v));
                if (comptime V.encoding == .nan_box64) try std.testing.expect(v.bitEql(v));
            } else {
                try std.testing.expectEqual(@as(u64, @bitCast(expected)), @as(u64, @bitCast(actual)));
                try std.testing.expectEqual(@as(u64, @bitCast(expected)), @as(u64, @bitCast(as_val)));
                try std.testing.expect(v.eql(v));
            }
        },
        .int32 => |x| {
            try std.testing.expectEqual(x, decoded.int32);
            try std.testing.expectEqual(x, v.as(.int32).?);
        },
        .small => |x| {
            try std.testing.expectEqual(x, decoded.small);
            try std.testing.expectEqual(x, v.as(.small).?);
        },
        .u48_id => |x| {
            try std.testing.expectEqual(x, decoded.u48_id);
            try std.testing.expectEqual(x, v.as(.u48_id).?);
        },
        .boolean => |x| {
            try std.testing.expectEqual(x, decoded.boolean);
            try std.testing.expectEqual(x, v.as(.boolean).?);
        },
        .nil => try std.testing.expect(v.as(.nil) != null),
        .kind => |x| {
            try std.testing.expectEqual(x, decoded.kind);
            try std.testing.expectEqual(x, v.as(.kind).?);
        },
        .packed_enum => |x| {
            try std.testing.expectEqual(x, decoded.packed_enum);
            try std.testing.expectEqual(x, v.as(.packed_enum).?);
        },
    }
}

fn fuzzSchemaRoundtrip(_: void, smith: *std.testing.Smith) !void {
    if (comptime runEncoding(.nan_box64)) {
        try fuzzSchemaRoundtripFor(BoxedVal, smith);
    }
    if (comptime runEncoding(.tagged_union)) {
        try fuzzSchemaRoundtripFor(NativeVal, smith);
    }
}

fn fuzzDualEncodingContract(_: void, smith: *std.testing.Smith) !void {
    if (!comptime (runEncoding(.nan_box64) and runEncoding(.tagged_union))) return;

    const s1 = smith.value(SchemaSpec);
    const s2 = smith.value(SchemaSpec);
    const b1 = BoxedVal.init(s1);
    const b2 = BoxedVal.init(s2);
    const n1 = NativeVal.init(s1);
    const n2 = NativeVal.init(s2);

    try std.testing.expectEqual(b1.tag(), n1.tag());
    try std.testing.expectEqual(b1.eql(b2), n1.eql(n2));
    if (b1.eql(b2)) {
        try std.testing.expectEqual(b1.hash(), b2.hash());
        try std.testing.expectEqual(n1.hash(), n2.hash());
    }
}

fn fuzzSchemaUntrustedBits(_: void, smith: *std.testing.Smith) !void {
    if (!comptime runEncoding(.nan_box64)) return;

    const raw = smith.value(u64);
    const maybe = BoxedVal.fromBits(raw);
    const unchecked = BoxedVal{ .bits = raw };

    if (maybe) |v| {
        try std.testing.expect(v.validate());
        try std.testing.expectEqual(raw, v.toBits());
        try std.testing.expect(v.tryView() != null);
        _ = v.view();
        _ = v.hash();
    } else {
        try std.testing.expect(!unchecked.validate());
        try std.testing.expect(unchecked.tryView() == null);
    }
}

test "fuzz hyper_value: arbitrary u64 words uphold double/tag invariants" {
    try std.testing.fuzz({}, fuzzWordBits, .{
        .corpus = &.{
            "\x00\x00\x00\x00\x00\x00\x00\x00",
            "\x00\x00\x00\x00\x00\x00\x00\x80",
            "\x01\x00\x00\x00\x00\x00\xf0\x7f",
            "\x01\x00\x00\x00\x00\x00\xf0\xff",
            "\x00\x00\x00\x00\x00\x00\xf8\x7f",
            "\x00\x00\x00\x00\x00\x00\xf8\xff",
            "\xff\xff\xff\xff\xff\xff\xf7\xff",
            "\xff\xff\xff\xff\xff\xff\xff\xff",
        },
    });
}

test "fuzz hyper_value: arbitrary f64 bit patterns never spoof boxed tags" {
    try std.testing.fuzz({}, fuzzDoubleCanonicalization, .{
        .corpus = &.{
            "\x00\x00\x00\x00\x00\x00\x00\x00",
            "\x00\x00\x00\x00\x00\x00\x00\x80",
            "\x00\x00\x00\x00\x00\x00\xf0\x7f",
            "\x00\x00\x00\x00\x00\x00\xf0\xff",
            "\x01\x00\x00\x00\x00\x00\xf0\x7f",
            "\x01\x00\x00\x00\x00\x00\xf0\xff",
            "\xff\xff\xff\xff\xff\xff\xff\xff",
        },
    });
}

test "fuzz hyper_value: Schema Value roundtrips arbitrary variants" {
    try std.testing.fuzz({}, fuzzSchemaRoundtrip, .{
        .corpus = &.{
            "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00",
            "\x01\x00\x00\x00\x00\x00\x00\x00\xff\xff\xff\x7f\x00\x00\x00\x00",
            "\x03\x00\x00\x00\x00\x00\x00\x00\xfe\xca\xef\xbe\xad\xde\x00\x00",
            "\x07\x00\x00\x00\x00\x00\x00\x00\x01\x02\x03\x04\x05\x06\x07\x08",
        },
    });
}

test "fuzz hyper_value: nan_box64 and tagged_union satisfy identical contract" {
    try std.testing.fuzz({}, fuzzDualEncodingContract, .{
        .corpus = &.{
            "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00" ++
                "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x80",
            "\x01\x00\x00\x00\x00\x00\x00\x00\x2a\x00\x00\x00\x00\x00\x00\x00" ++
                "\x01\x00\x00\x00\x00\x00\x00\x00\x2a\x00\x00\x00\x00\x00\x00\x00",
        },
    });
}

test "fuzz hyper_value: Schema Value rejects or accepts arbitrary u64 without UB" {
    try std.testing.fuzz({}, fuzzSchemaUntrustedBits, .{
        .corpus = &.{
            "\x00\x00\x00\x00\x00\x00\x00\x00",
            "\x02\x00\x00\x00\x00\x00\xfc\xff",
            "\x0f\x00\x00\x00\x00\x00\xfe\xff",
            "\xff\xff\xff\xff\xff\xff\xff\xff",
        },
    });
}
