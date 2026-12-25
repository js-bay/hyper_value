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
    .positive_zero = .{ .tag = .int32 },
});

const SmallKind = enum(u4) {
    none = 0,
    a = 1,
    b = 2,
};

const HandleBits = packed struct(u48) {
    gen: u24,
    idx: u24,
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

test "Quiet-NaN bit 51 invariant holds for all 8 tag prefixes" {
    const W = hyper_value.Word(AllTags, .{});
    const quiet_bit: u64 = 1 << 51;
    inline for (@typeInfo(AllTags).@"enum".field_values) |val| {
        const t: AllTags = @fromBackingInt(@as(u3, val));
        const p = W.prefix(t);
        try std.testing.expect((p & quiet_bit) != 0);
        try std.testing.expect(p >= nb.TAG_BASE);
    }
    try std.testing.expectEqual(@as(u64, 0xFFF8_0000_0000_0000), W.prefix(.t0));
    try std.testing.expectEqual(@as(u64, 0xFFFF_0000_0000_0000), W.prefix(.t7));
}

test "default Word preserves +0.0 as double and distinguishes 0 int vs 0.0 float" {
    const pos_zero = LuaWord.fromF64(0.0);
    const neg_zero = LuaWord.fromF64(-0.0);
    const int_zero = LuaWord.fromI32(.int32, 0);

    try std.testing.expectEqual(@as(u64, 0), pos_zero.raw);
    try std.testing.expect(pos_zero.isF64());
    try std.testing.expect(pos_zero.classify() == .f64);
    try std.testing.expect(pos_zero.tag() == null);
    try std.testing.expect(!pos_zero.is(.int32));
    try std.testing.expectEqual(@as(f64, 0.0), pos_zero.asF64());
    try std.testing.expect(!std.math.isNegativeZero(pos_zero.asF64()));

    try std.testing.expectEqual(nb.NEGATIVE_ZERO, neg_zero.raw);
    try std.testing.expect(neg_zero.isF64());
    try std.testing.expect(std.math.isNegativeZero(neg_zero.asF64()));

    try std.testing.expect(!int_zero.isF64());
    try std.testing.expect(int_zero.is(.int32));
    try std.testing.expectEqual(LuaTag.int32, int_zero.tag().?);
    try std.testing.expectEqual(@as(?i32, 0), int_zero.asPayload(.int32, i32));
}

test "double encoding handles infinities, subnormals, and sNaN canonicalization" {
    const pi = LuaWord.fromF64(3.141592653589793);
    try std.testing.expect(pi.isF64());
    try std.testing.expectEqual(3.141592653589793, pi.asF64());

    const inf = LuaWord.fromF64(std.math.inf(f64));
    try std.testing.expect(inf.isF64());
    try std.testing.expect(std.math.isPositiveInf(inf.asF64()));

    const ninf = LuaWord.fromF64(-std.math.inf(f64));
    try std.testing.expect(ninf.isF64());
    try std.testing.expect(std.math.isNegativeInf(ninf.asF64()));

    const subnormal = LuaWord.fromF64(@bitCast(@as(u64, 1)));
    try std.testing.expect(subnormal.isF64());
    try std.testing.expectEqual(@as(u64, 1), subnormal.raw);

    const qnan = LuaWord.fromF64(std.math.nan(f64));
    try std.testing.expect(qnan.isF64());
    try std.testing.expect(std.math.isNan(qnan.asF64()));
    try std.testing.expectEqual(nb.CANONICAL_NAN, qnan.raw);

    const pos_snan = LuaWord.fromF64(@bitCast(@as(u64, 0x7FF0_0000_0000_0001)));
    try std.testing.expectEqual(nb.CANONICAL_NAN, pos_snan.raw);
    try std.testing.expect(pos_snan.isF64());

    const neg_snan = LuaWord.fromF64(@bitCast(@as(u64, 0xFFF0_0000_0000_0001)));
    try std.testing.expectEqual(nb.CANONICAL_NAN, neg_snan.raw);
    try std.testing.expect(neg_snan.isF64());

    const raw_neg_snan = LuaWord{ .raw = 0xFFF0_0000_0000_0001 };
    try std.testing.expect(raw_neg_snan.isF64());
    try std.testing.expectEqual(nb.CANONICAL_NAN, @as(u64, @bitCast(raw_neg_snan.asF64())));
}

test "sparse enum tags, u32/u48/i32 payloads, and classify decode cleanly" {
    const nil_val = LuaWord.fromU48(.nil, 0);
    const obj_val = LuaWord.fromU48(.object, 0xABCD_1234_5678);
    const u32_val = LuaWord.fromU32(.handle, 0xDEAD_BEEF);
    const int_min = LuaWord.fromI32(.int32, std.math.minInt(i32));
    const int_max = LuaWord.fromI32(.int32, std.math.maxInt(i32));
    const unassigned = LuaWord{ .raw = 0xFFFB_0000_0000_0001 };

    try std.testing.expectEqual(LuaTag.nil, nil_val.tag().?);
    try std.testing.expect(nil_val.is(.nil));
    try std.testing.expect(!nil_val.isF64());

    try std.testing.expectEqual(LuaTag.object, obj_val.tag().?);
    try std.testing.expectEqual(@as(u48, 0xABCD_1234_5678), obj_val.asU48());
    try std.testing.expectEqual(@as(?u32, 0xDEAD_BEEF), u32_val.asPayload(.handle, u32));
    try std.testing.expectEqual(@as(u48, 0xDEAD_BEEF), u32_val.asU48());

    try std.testing.expectEqual(std.math.minInt(i32), int_min.asPayload(.int32, i32).?);
    try std.testing.expectEqual(std.math.maxInt(i32), int_max.asPayload(.int32, i32).?);

    // Dirty upper 16 payload bits fail checked decode even though prefix matches.
    const dirty_i32 = LuaWord{ .raw = LuaWord.prefix(.int32) | 0xDEAD_0000_0005 };
    try std.testing.expect(dirty_i32.is(.int32));
    try std.testing.expect(dirty_i32.asPayload(.int32, i32) == null);
    try std.testing.expectEqual(@as(i32, 5), LuaWord.fromPayload(.int32, i32, 5).asPayload(.int32, i32).?);

    const bool_ok = LuaWord.fromPayload(.boolean, bool, true);
    try std.testing.expectEqual(@as(?bool, true), bool_ok.asPayload(.boolean, bool));
    try std.testing.expect((LuaWord{ .raw = LuaWord.prefix(.boolean) | 2 }).asPayload(.boolean, bool) == null);

    try std.testing.expect(!unassigned.isF64());
    try std.testing.expect(unassigned.tag() == null);
    try std.testing.expectEqual(LuaWord.Kind.invalid, unassigned.classify());
}

test "sentinel mode reserves raw 0 as empty, normalizes +0.0, and checks classify" {
    const e = SentinelWord.empty();
    try std.testing.expect(e.isEmpty());
    try std.testing.expect(!e.isPresent());
    try std.testing.expect(!e.isF64());
    try std.testing.expect(e.tag() == null);
    try std.testing.expectEqual(SentinelWord.Kind.empty, e.classify());
    try std.testing.expectEqual(@as(f64, 0.0), e.asF64());

    const pz = SentinelWord.fromF64(0.0);
    try std.testing.expect(pz.isPresent());
    try std.testing.expect(pz.classify() == .tagged);
    try std.testing.expect(!pz.isEmpty());
    try std.testing.expect(!pz.isF64());
    try std.testing.expect(pz.is(.int32));
    try std.testing.expectEqual(@as(?i32, 0), pz.asPayload(.int32, i32));
    try std.testing.expect(std.math.isNan(pz.asF64()));

    const nz = SentinelWord.fromF64(-0.0);
    try std.testing.expect(nz.isPresent());
    try std.testing.expect(nz.classify() == .f64);
    try std.testing.expect(nz.isF64());
    try std.testing.expect(std.math.isNegativeZero(nz.asF64()));

    const unassigned = SentinelWord{ .raw = 0xFFFF_0000_0000_0001 };
    try std.testing.expect(unassigned.isPresent());
    try std.testing.expectEqual(SentinelWord.Kind.invalid, unassigned.classify());
}

test "auto-sized enum (u2) works as TagType" {
    const SmallTag = enum { int32, flag, unit };
    const SmallWord = hyper_value.Word(SmallTag, .{});

    const v = SmallWord.fromU48(.unit, 99);
    try std.testing.expect(v.is(.unit));
    try std.testing.expectEqual(SmallTag.unit, v.tag().?);
    try std.testing.expectEqual(@as(u48, 99), v.asU48());
}

test "Word sparse sentinel C ABI golden bit patterns" {
    const AbiTag = enum(u3) {
        int32 = 0,
        boolean = 1,
        special = 2,
        handle = 3,
        heap_obj = 4,
        // Slot 5 (0xFFFD) intentionally omitted so classify() rejects it.
        sso_0_5 = 6,
        sso_6 = 7,
    };
    const AbiWord = hyper_value.Word(AbiTag, .{
        .positive_zero = .{ .tag = .int32, .payload = 0 },
    });

    try std.testing.expectEqual(@as(u64, 0xFFF8_0000_0000_0000), AbiWord.prefix(.int32));
    try std.testing.expectEqual(@as(u64, 0xFFF9_0000_0000_0000), AbiWord.prefix(.boolean));
    try std.testing.expectEqual(@as(u64, 0xFFFA_0000_0000_0000), AbiWord.prefix(.special));
    try std.testing.expectEqual(@as(u64, 0xFFFB_0000_0000_0000), AbiWord.prefix(.handle));
    try std.testing.expectEqual(@as(u64, 0xFFFC_0000_0000_0000), AbiWord.prefix(.heap_obj));
    try std.testing.expectEqual(AbiWord.Kind.invalid, (AbiWord{ .raw = 0xFFFD_0000_0000_0000 }).classify());
    try std.testing.expectEqual(@as(u64, 0xFFFE_0000_0000_0000), AbiWord.prefix(.sso_0_5));
    try std.testing.expectEqual(@as(u64, 0xFFFF_0000_0000_0000), AbiWord.prefix(.sso_6));

    const Special = enum(u1) { a = 0, b = 1 };
    try std.testing.expectEqual(@as(u64, 0), AbiWord.empty().raw);
    try std.testing.expectEqual(@as(u64, 0xFFF8_0000_0000_0000), AbiWord.fromF64(0.0).raw);
    try std.testing.expectEqual(nb.NEGATIVE_ZERO, AbiWord.fromF64(-0.0).raw);
    try std.testing.expectEqual(@as(u64, 0xFFFA_0000_0000_0001), AbiWord.fromPayload(.special, Special, .b).raw);
    try std.testing.expectEqual(@as(?Special, .b), (AbiWord{ .raw = 0xFFFA_0000_0000_0001 }).asPayload(.special, Special));
    try std.testing.expect((AbiWord{ .raw = 0xFFFA_0000_0000_0002 }).asPayload(.special, Special) == null);
    try std.testing.expectEqual(@as(u64, 0xFFF8_0000_7FFF_FFFF), AbiWord.fromI32(.int32, std.math.maxInt(i32)).raw);
    try std.testing.expectEqual(@as(u64, 0xFFF8_0000_8000_0000), AbiWord.fromI32(.int32, std.math.minInt(i32)).raw);
}

fn checkSchemaRoundtripFor(comptime enc: hyper_value.Encoding) !void {
    const V = hyper_value.Value(SchemaSpec, .{ .encoding = enc });
    const vf = V.init(.{ .float = 0.0 });
    const vnf = V.init(.{ .float = -0.0 });
    const vnan = V.init(.{ .float = std.math.nan(f64) });
    const vi = V.init(.{ .int32 = -12345 });
    const vs = V.init(.{ .small = -32768 });
    const vu = V.init(.{ .u48_id = 0xDEAD_BEEF_CAFE });
    const vb = V.init(.{ .boolean = true });
    const vn = V.init(.nil);
    const vk = V.init(.{ .kind = .b });
    const vp = V.init(.{ .packed_enum = .{ .kind = .a, .flag = true, .low = 0x3A5 } });

    try std.testing.expect(vf.is(.float));
    try std.testing.expectEqual(V.Tag.float, vf.tag());
    try std.testing.expectEqual(@as(f64, 0.0), vf.as(.float).?);
    try std.testing.expect(!vf.is(.int32));

    // SameValueZero equality & hash consistency.
    try std.testing.expect(vf.eql(vnf));
    try std.testing.expectEqual(vf.hash(), vnf.hash());
    try std.testing.expect(vnan.eql(vnan));
    try std.testing.expectEqual(vnan.hash(), V.init(.{ .float = @bitCast(@as(u64, 0x7FF0_0000_0000_0009)) }).hash());

    if (comptime enc == .nan_box64) {
        try std.testing.expect(!vf.bitEql(vnf));
        try std.testing.expect(vnan.bitEql(vnan));
        // Negative signed integers must zero-extend without dirtying upper 16 payload bits.
        try std.testing.expectEqual(@as(u64, @as(u32, @bitCast(@as(i32, -12345)))), vi.toBits() & nb.PAYLOAD_MASK);
    }

    try std.testing.expect(std.math.isNegativeZero(vnf.as(.float).?));
    try std.testing.expectEqual(@as(i32, -12345), vi.as(.int32).?);
    try std.testing.expectEqual(@as(i16, -32768), vs.as(.small).?);
    try std.testing.expectEqual(@as(u48, 0xDEAD_BEEF_CAFE), vu.as(.u48_id).?);
    try std.testing.expectEqual(true, vb.as(.boolean).?);
    try std.testing.expect(vn.is(.nil) and vn.as(.nil) != null);
    try std.testing.expectEqual(SmallKind.b, vk.as(.kind).?);
    try std.testing.expectEqual(PackedWithEnum{ .kind = .a, .flag = true, .low = 0x3A5 }, vp.as(.packed_enum).?);

    switch (vp.view()) {
        .packed_enum => |p| try std.testing.expectEqual(SmallKind.a, p.kind),
        else => return error.TestUnexpectedResult,
    }
    switch (vn.view()) {
        .nil => {},
        else => return error.TestUnexpectedResult,
    }
}

test "Schema Value roundtrips all supported variant types and SameValueZero equality/hash" {
    if (comptime runEncoding(.nan_box64)) try checkSchemaRoundtripFor(.nan_box64);
    if (comptime runEncoding(.tagged_union)) try checkSchemaRoundtripFor(.tagged_union);
}

fn checkSparseSignedFor(comptime enc: hyper_value.Encoding) !void {
    const SparseTag = enum(u8) {
        float = 10,
        a = 20,
        b = 30,
    };
    const SparseUnion = union(SparseTag) {
        float: f64,
        a: i32,
        b: i32,
    };
    const SparseSchema = hyper_value.Value(SparseUnion, .{ .encoding = enc });

    const SignedTag = enum(i8) {
        float = -1,
        a = 2,
        b = 1,
    };
    const SignedUnion = union(SignedTag) {
        float: f64,
        a: i32,
        b: i32,
    };
    const SignedSchema = hyper_value.Value(SignedUnion, .{ .encoding = enc });

    const sa = SparseSchema.init(.{ .a = 111 });
    const sb = SparseSchema.init(.{ .b = 222 });
    const sf = SparseSchema.init(.{ .float = 1.5 });
    try std.testing.expectEqual(SparseTag.a, sa.tag());
    try std.testing.expectEqual(SparseTag.b, sb.tag());
    try std.testing.expectEqual(@as(i32, 111), sa.as(.a).?);
    try std.testing.expectEqual(@as(i32, 222), sb.as(.b).?);
    try std.testing.expect(sa.as(.b) == null);
    try std.testing.expectEqual(SparseUnion{ .a = 111 }, sa.view());
    try std.testing.expectEqual(SparseUnion{ .b = 222 }, sb.view());
    try std.testing.expectEqual(SparseUnion{ .float = 1.5 }, sf.view());

    const ga = SignedSchema.init(.{ .a = -42 });
    const gb = SignedSchema.init(.{ .b = 99 });
    try std.testing.expectEqual(SignedTag.a, ga.tag());
    try std.testing.expectEqual(SignedTag.b, gb.tag());
    try std.testing.expectEqual(SignedUnion{ .a = -42 }, ga.view());
    try std.testing.expectEqual(SignedUnion{ .b = 99 }, gb.view());

    if (comptime enc == .nan_box64) {
        // Float-only Spec (0 non-float variants).
        const FloatOnly = hyper_value.Value(union(enum) { float: f64 }, .{ .encoding = .nan_box64 });
        const fo = FloatOnly.init(.{ .float = 2.5 });
        try std.testing.expect(fo.is(.float));
        try std.testing.expectEqual(@as(f64, 2.5), fo.as(.float).?);
        try std.testing.expect(FloatOnly.fromBits(nb.TAG_BASE) == null);
    }
}

test "Schema Value handles explicit, sparse, signed, and reordered union(enum(T)) tags" {
    if (comptime runEncoding(.nan_box64)) try checkSparseSignedFor(.nan_box64);
    if (comptime runEncoding(.tagged_union)) try checkSparseSignedFor(.tagged_union);
}

test "Schema Value fromBits and tryView reject corrupt tags, enums, bools, and dirty padding" {
    if (!comptime runEncoding(.nan_box64)) return;

    const DirtySpec = hyper_value.Value(union(enum) {
        float: f64,
        flag: bool,
        nil,
        small: i16,
        kind: SmallKind,
        packed_enum: PackedWithEnum,
    }, .{ .encoding = .nan_box64 });

    const flag_bits = DirtySpec.init(.{ .flag = true }).toBits() & nb.TAG_MASK;
    try std.testing.expect(DirtySpec.fromBits(flag_bits | 2) == null);
    try std.testing.expect(DirtySpec.fromBits(flag_bits | 0x100) == null);

    const nil_bits = DirtySpec.init(.nil).toBits() & nb.TAG_MASK;
    try std.testing.expect(DirtySpec.fromBits(nil_bits | 1) == null);

    const small_bits = DirtySpec.init(.{ .small = 1 }).toBits() & nb.TAG_MASK;
    try std.testing.expect(DirtySpec.fromBits(small_bits | 0x1_0000) == null);

    const kind_bits = DirtySpec.init(.{ .kind = .none }).toBits() & nb.TAG_MASK;
    try std.testing.expect(DirtySpec.fromBits(kind_bits | 0xF) == null);

    const packed_bits = DirtySpec.init(.{ .packed_enum = .{ .kind = .none, .flag = false, .low = 0 } }).toBits() & nb.TAG_MASK;
    // Bits 3..0 hold SmallKind (=0xF invalid); must fail validation without UB.
    try std.testing.expect(DirtySpec.fromBits(packed_bits | 0x000F) == null);
    try std.testing.expect(DirtySpec.fromBits(packed_bits | 0x1_0000) == null);

    // Unassigned prefix and non-canonical NaN bits are rejected.
    try std.testing.expect(DirtySpec.fromBits(0xFFFF_0000_0000_0000) == null);
    try std.testing.expect(DirtySpec.fromBits(0x7FF0_0000_0000_0001) == null);

    // Corrupt instance bypassed via raw field still returns null on tryView/as/validate.
    const corrupt = DirtySpec{ .bits = kind_bits | 0xF };
    try std.testing.expect(!corrupt.validate());
    try std.testing.expect(corrupt.tryView() == null);
    try std.testing.expect(corrupt.as(.kind) == null);

    // Non-canonical NaN bits must also fail tryView/as(.float)/validate.
    const corrupt_snan = DirtySpec{ .bits = 0x7FF0_0000_0000_0001 };
    try std.testing.expect(!corrupt_snan.validate());
    try std.testing.expect(corrupt_snan.tryView() == null);
    try std.testing.expect(corrupt_snan.as(.float) == null);

    const corrupt_neg_nan = DirtySpec{ .bits = 0xFFF0_0000_0000_0001 };
    try std.testing.expect(!corrupt_neg_nan.validate());
    try std.testing.expect(corrupt_neg_nan.tryView() == null);
    try std.testing.expect(corrupt_neg_nan.as(.float) == null);
}

fn checkLuaSimulationFor(comptime enc: hyper_value.Encoding) !void {
    const LuaRef = packed struct(u48) {
        gen: u16,
        slot: u32,
    };

    const LuaVal = hyper_value.Value(union(enum) {
        float: f64,
        integer: i48,
        boolean: bool,
        nil,
        light_userdata: u48,
        string: LuaRef,
        table: LuaRef,
        closure: LuaRef,
        userdata: LuaRef,
    }, .{ .encoding = enc });

    const f_zero = LuaVal.init(.{ .float = 0.0 });
    const f_neg_zero = LuaVal.init(.{ .float = -0.0 });
    const i_zero = LuaVal.init(.{ .integer = 0 });
    const i_min = LuaVal.init(.{ .integer = std.math.minInt(i48) });
    const i_max = LuaVal.init(.{ .integer = std.math.maxInt(i48) });
    const nil_v = LuaVal.init(.nil);
    const tbl = LuaVal.init(.{ .table = .{ .gen = 7, .slot = 1024 } });
    const fn_v = LuaVal.init(.{ .closure = .{ .gen = 9, .slot = 2048 } });

    try std.testing.expect(f_zero.is(.float));
    try std.testing.expect(!f_zero.is(.integer));
    try std.testing.expect(i_zero.is(.integer));
    try std.testing.expect(!i_zero.is(.float));
    try std.testing.expect(std.math.isNegativeZero(f_neg_zero.as(.float).?));
    try std.testing.expectEqual(std.math.minInt(i48), i_min.as(.integer).?);
    try std.testing.expectEqual(std.math.maxInt(i48), i_max.as(.integer).?);
    try std.testing.expect(nil_v.is(.nil));
    try std.testing.expect(tbl.is(.table) and !tbl.is(.closure));
    try std.testing.expectEqual(LuaRef{ .gen = 7, .slot = 1024 }, tbl.as(.table).?);
    try std.testing.expectEqual(LuaRef{ .gen = 9, .slot = 2048 }, fn_v.as(.closure).?);

    switch (i_min.view()) {
        .integer => |x| try std.testing.expectEqual(std.math.minInt(i48), x),
        else => return error.TestUnexpectedResult,
    }
    switch (tbl.view()) {
        .table => |r| try std.testing.expectEqual(@as(u32, 1024), r.slot),
        else => return error.TestUnexpectedResult,
    }
}

test "Schema Value simulates Lua 5.3+ value system (f64 + i48 + nil + GC refs)" {
    if (comptime runEncoding(.nan_box64)) try checkLuaSimulationFor(.nan_box64);
    if (comptime runEncoding(.tagged_union)) try checkLuaSimulationFor(.tagged_union);
}

fn checkJsSimulationFor(comptime enc: hyper_value.Encoding) !void {
    const JsVal = hyper_value.Value(union(enum) {
        number_f64: f64,
        int32: i32,
        boolean: bool,
        undefined,
        null_value,
        symbol: u32,
        object: HandleBits,
        string: HandleBits,
        function: HandleBits,
    }, .{ .encoding = enc });

    const u = JsVal.init(.undefined);
    const n = JsVal.init(.null_value);
    const sym = JsVal.init(.{ .symbol = 42 });
    const obj = JsVal.init(.{ .object = .{ .gen = 3, .idx = 99 } });
    const d = JsVal.init(.{ .number_f64 = 3.5 });

    try std.testing.expect(u.is(.undefined) and !u.is(.null_value));
    try std.testing.expect(n.is(.null_value) and !n.is(.undefined));
    try std.testing.expectEqual(@as(u32, 42), sym.as(.symbol).?);
    try std.testing.expectEqual(HandleBits{ .gen = 3, .idx = 99 }, obj.as(.object).?);
    try std.testing.expectEqual(@as(f64, 3.5), d.as(.number_f64).?);

    switch (u.view()) {
        .undefined => {},
        else => return error.TestUnexpectedResult,
    }
}

test "Schema Value simulates JS-style value system (undefined + null + i32 + handles)" {
    if (comptime runEncoding(.nan_box64)) try checkJsSimulationFor(.nan_box64);
    if (comptime runEncoding(.tagged_union)) try checkJsSimulationFor(.tagged_union);
}

test "exhaustive 16-bit prefix scan across boundary 48-bit payloads" {
    const boundary_low48 = [_]u48{
        0,
        1,
        2,
        0x7FFF_FFFF,
        0x8000_0000,
        0xFFFF_FFFF,
        @as(u48, 1) << 47,
        nb.PAYLOAD_MASK - 1,
        nb.PAYLOAD_MASK,
    };

    const SparseTag = enum(u3) {
        int32 = 0,
        boolean = 1,
        nil = 2,
        handle = 4,
        object = 6,
    };
    const SparseWord = hyper_value.Word(SparseTag, .{});
    const FullWord = hyper_value.Word(AllTags, .{});

    for (0..65536) |prefix| {
        const hi: u64 = @as(u64, @intCast(prefix)) << 48;
        for (boundary_low48) |low| {
            const raw = hi | @as(u64, low);
            const fw = FullWord{ .raw = raw };
            const sw = SparseWord{ .raw = raw };
            const cw = SentinelWord{ .raw = raw };

            if (prefix < 0xFFF8) {
                try std.testing.expect(fw.isF64());
                try std.testing.expect(fw.classify() == .f64);
                try std.testing.expect(fw.tag() == null);
                try std.testing.expect(sw.isF64());
                try std.testing.expect(sw.tag() == null);

                const d = fw.asF64();
                if (std.math.isNan(d)) {
                    try std.testing.expectEqual(nb.CANONICAL_NAN, @as(u64, @bitCast(d)));
                } else {
                    try std.testing.expectEqual(raw, @as(u64, @bitCast(d)));
                    try std.testing.expectEqual(raw, FullWord.fromF64(d).raw);
                }

                if (raw == 0) {
                    try std.testing.expect(cw.isEmpty());
                    try std.testing.expect(!cw.isPresent());
                    try std.testing.expect(cw.classify() == .empty);
                    try std.testing.expect(!cw.isF64());
                } else {
                    try std.testing.expect(cw.isPresent());
                    try std.testing.expect(cw.classify() == .f64);
                    try std.testing.expect(!cw.isEmpty());
                    try std.testing.expect(cw.isF64());
                }
            } else {
                const expected_slot: u3 = @intCast(prefix - 0xFFF8);
                try std.testing.expect(!fw.isF64());
                try std.testing.expect(fw.classify() == .tagged);
                try std.testing.expectEqual(@as(AllTags, @fromBackingInt(expected_slot)), fw.tag().?);
                try std.testing.expectEqual(low, fw.asU48());
                try std.testing.expectEqual(nb.CANONICAL_NAN, @as(u64, @bitCast(fw.asF64())));

                try std.testing.expect(!sw.isF64());
                const expected_sparse: ?SparseTag = switch (expected_slot) {
                    0 => .int32,
                    1 => .boolean,
                    2 => .nil,
                    4 => .handle,
                    6 => .object,
                    else => null,
                };
                try std.testing.expectEqual(expected_sparse, sw.tag());
                try std.testing.expectEqual(expected_sparse != null, sw.classify() == .tagged);

                try std.testing.expect(!cw.isF64());
                try std.testing.expect(cw.isPresent());
            }
        }
    }
}

comptime {
    _ = @import("contract_tests.zig");
    _ = @import("fuzz_tests.zig");
}
