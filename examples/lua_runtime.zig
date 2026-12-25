// doc:begin
const std = @import("std");
const hyper_value = @import("hyper_value");

const LuaRef = packed struct(u48) {
    gen: u16,
    slot: u32,
};

const LuaVal = hyper_value.Value(union(enum) {
    number: f64,
    int48: i48,
    boolean: bool,
    nil,
    table: LuaRef,
    closure: LuaRef,
}, .{ .encoding = .nan_box64 });

pub fn main() void {
    const max_i = LuaVal.init(.{ .int48 = std.math.maxInt(i48) });
    const tbl = LuaVal.init(.{ .table = .{ .gen = 7, .slot = 1024 } });

    std.debug.assert(max_i.as(.int48).? == std.math.maxInt(i48));
    std.debug.assert(tbl.tag() == .table);
}
// doc:end

test "example: lua_runtime" {
    main();
    const min_i = LuaVal.init(.{ .int48 = std.math.minInt(i48) });
    try std.testing.expectEqual(std.math.minInt(i48), min_i.as(.int48).?);
    const f = LuaVal.init(.{ .number = -0.0 });
    try std.testing.expect(f.is(.number));
    try std.testing.expect(LuaVal.eql(f, LuaVal.init(.{ .number = 0.0 })));
}
