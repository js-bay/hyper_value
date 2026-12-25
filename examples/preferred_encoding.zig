// doc:begin
const std = @import("std");
const hyper_value = @import("hyper_value");

fn RuntimeValue(comptime Spec: type) type {
    // Explicit compile-time policy: stay 8-byte compact whenever Spec fits nan_box64,
    // and downgrade cleanly to .tagged_union when pointers, usize, >8 variants, or wide fields exist.
    return hyper_value.Value(Spec, .{
        .encoding = hyper_value.preferredEncoding(Spec),
    });
}

const CompactVal = RuntimeValue(union(enum) {
    float: f64,
    int32: i32,
    nil,
});

const PointerVal = RuntimeValue(union(enum) {
    float: f64,
    ptr: *const u32,
    extra: u64,
});

pub fn main() void {
    const a = CompactVal.init(.{ .int32 = 42 });
    const target: u32 = 7;
    const b = PointerVal.init(.{ .ptr = &target });

    std.debug.assert(CompactVal.encoding == .nan_box64 and @sizeOf(CompactVal) == 8);
    std.debug.assert(PointerVal.encoding == .tagged_union);
    std.debug.assert(a.as(.int32).? == 42);
    std.debug.assert(b.as(.ptr).?.* == 7);
}
// doc:end

test "example: preferred_encoding" {
    main();
    try std.testing.expectEqual(hyper_value.Encoding.nan_box64, CompactVal.encoding);
    try std.testing.expectEqual(hyper_value.Encoding.tagged_union, PointerVal.encoding);
    try std.testing.expect(CompactVal.init(.nil).eql(CompactVal.init(.nil)));
    try std.testing.expect(PointerVal.init(.{ .extra = std.math.maxInt(u64) }).validate());
}
