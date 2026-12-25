//! Freestanding compilation and linking verification target (`wasm32-freestanding`, etc.).
//! Forces semantic analysis and code generation for `Word`, `Value(.nan_box64)`,
//! `Value(.tagged_union)`, and 0-float schemas without any allocator, OS, or libc symbols.

const std = @import("std");
const hyper_value = @import("hyper_value");

const CoreTag = enum(u3) {
    int32 = 0,
    boolean = 1,
    nil = 2,
    handle = 3,
};

const CoreWord = hyper_value.Word(CoreTag, .{});
const SentinelWord = hyper_value.Word(CoreTag, .{
    .positive_zero = .{ .tag = .int32 },
});

const SmallKind = enum(u3) {
    zero = 0,
    one = 1,
    two = 2,
};

const BoxedSpec = union(enum) {
    float: f64,
    int32: i32,
    flag: bool,
    nil,
    kind: SmallKind,
};

const FloatLessSpec = union(enum) {
    id: u32,
    tag_only,
    kind: SmallKind,
};

const Point = struct {
    x: f64,
    y: i32,
};

const WideSpec = union(enum) {
    float: f64,
    wide: u64,
    native_idx: usize,
    ptr: ?*const u32,
    point: Point,
    bytes: [4]u8,
    extra_1,
    extra_2,
    extra_3,
    extra_4,
};

const BoxedVal = hyper_value.Value(BoxedSpec, .{ .encoding = .nan_box64 });
const BoxedAsUnion = hyper_value.Value(BoxedSpec, .{ .encoding = .tagged_union });
const FloatLessVal = hyper_value.Value(FloatLessSpec, .{ .encoding = .nan_box64 });
const WideVal = hyper_value.Value(WideSpec, .{ .encoding = .tagged_union });

export fn hyper_value_core_check(raw_a: u64, raw_b: u64, ptr_arg: ?*const u32) u64 {
    var acc: u64 = 0;

    const wa = CoreWord{ .raw = raw_a };
    if (wa.isF64()) acc +%= @bitCast(wa.asF64());
    if (wa.tag() != null) acc ^= wa.asU48();

    const ws = SentinelWord.fromF64(0.0);
    if (ws.isPresent() and !SentinelWord.empty().isPresent()) {
        if (ws.asPayload(.int32, i32)) |v| {
            acc +%= @as(u64, @as(u32, @bitCast(v))) +% 1;
        }
    }

    if (BoxedVal.fromBits(raw_a)) |va| {
        acc ^= va.toBits();
        acc ^= va.hash();
        acc +%= @backingInt(va.tag());
        if (va.tryView()) |decoded| {
            const vb = BoxedVal.init(decoded);
            const vu = BoxedAsUnion.init(decoded);
            if (va.eql(vb) and va.validate() and vu.validate()) {
                acc ^= vu.hash();
            }
            if (va.as(.int32)) |i| {
                acc +%= @as(u64, @as(u32, @bitCast(i)));
            }
        }
    }

    if (FloatLessVal.fromBits(raw_b)) |fl| {
        acc ^= fl.hash() ^ fl.toBits();
    }

    const wv_ptr = WideVal.init(.{ .ptr = ptr_arg });
    const wv_pt = WideVal.init(.{ .point = .{ .x = -0.0, .y = 7 } });
    const wv_f = WideVal.init(.{ .float = @bitCast(raw_a) });
    if (!wv_ptr.eql(wv_pt) and wv_f.validate()) {
        acc ^= wv_ptr.hash() ^ wv_pt.hash() ^ @backingInt(wv_f.tag());
    }

    return acc;
}
