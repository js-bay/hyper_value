// doc:begin
const std = @import("std");
const hyper_value = @import("hyper_value");

const WideSpec = union(enum) {
    number: f64,
    counter: usize,
    wide: u64,
    object: *const u32,
    pair: struct { x: f64, y: i32 },
    v6,
    v7,
    v8,
    v9,
    v10,
};

// WideSpec contains a pointer, usize, u64, non-packed struct, and >8 non-float variants,
// so callers explicitly pick .tagged_union at compile time.
const WideVal = hyper_value.Value(WideSpec, .{ .encoding = .tagged_union });

pub fn main() void {
    const target: u32 = 99;
    const a = WideVal.init(.{ .object = &target });
    const b = WideVal.init(.{ .pair = .{ .x = -0.0, .y = 7 } });
    const c = WideVal.init(.{ .pair = .{ .x = 0.0, .y = 7 } });

    std.debug.assert(a.tag() == .object and a.as(.object).?.* == 99);
    std.debug.assert(b.eql(c) and b.hash() == c.hash());
}
// doc:end

test "example: tagged_union_fallback" {
    main();
    try std.testing.expect(!hyper_value.nan_box64.supports(WideSpec));
    try std.testing.expect(!@hasDecl(WideVal, "fromBits"));
    const x = WideVal.init(.{ .wide = std.math.maxInt(u64) });
    try std.testing.expectEqual(std.math.maxInt(u64), x.as(.wide).?);
}
