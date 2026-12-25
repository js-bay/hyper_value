// doc:begin
const std = @import("std");
const hyper_value = @import("hyper_value");

const Handle = packed struct(u48) {
    gen: u24,
    idx: u24,
};

const Val = hyper_value.Value(union(enum) {
    float: f64,
    int32: i32,
    boolean: bool,
    nil,
    handle: Handle,
}, .{ .encoding = .nan_box64 });

pub fn main() void {
    const f = Val.init(.{ .float = 0.0 });
    const h = Val.init(.{ .handle = .{ .gen = 1, .idx = 42 } });

    std.debug.assert(f.is(.float) and f.as(.float).? == 0.0);
    std.debug.assert(Val.fromBits(h.toBits()).?.as(.handle).?.idx == 42);

    switch (h.view()) {
        .handle => |x| std.debug.assert(x.idx == 42),
        .float => |d| _ = d,
        else => {},
    }
}
// doc:end

test "example: schema_basic" {
    main();
    const n = Val.init(.nil);
    try std.testing.expect(n.is(.nil));
    try std.testing.expect(n.validate());
    const b = Val.init(.{ .boolean = true });
    try std.testing.expectEqual(true, b.as(.boolean).?);
    const i = Val.init(.{ .int32 = -17 });
    try std.testing.expectEqual(@as(i32, -17), i.as(.int32).?);

    var map = std.HashMap(Val, u8, Val.HashContext, std.hash_map.default_max_load_percentage).init(std.testing.allocator);
    defer map.deinit();
    try map.put(Val.init(.{ .float = std.math.nan(f64) }), 1);
    try map.put(Val.init(.{ .float = -0.0 }), 2);
    try std.testing.expectEqual(@as(u8, 1), map.get(Val.init(.{ .float = std.math.nan(f64) })).?);
    try std.testing.expectEqual(@as(u8, 2), map.get(Val.init(.{ .float = 0.0 })).?);
}
