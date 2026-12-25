// doc:begin
const std = @import("std");
const hyper_value = @import("hyper_value");

const Tag = enum(u3) {
    int32 = 0,
    boolean = 1,
    special = 2,
    handle = 3,
};

const Word = hyper_value.Word(Tag, .{
    .positive_zero = .{ .tag = .int32, .payload = 0 },
});

pub fn main() void {
    const empty = Word.empty();
    const zero = Word.fromF64(0.0);
    const neg = Word.fromI32(.int32, -99);

    std.debug.assert(empty.isEmpty() and !empty.isPresent());
    // zero.raw == prefix(.int32), while +0.0 is redirected to .int32(0)
    std.debug.assert(!zero.isF64() and zero.classify() == .tagged);
    std.debug.assert(zero.asPayload(.int32, i32).? == 0);
    std.debug.assert(neg.asPayload(.int32, i32).? == -99);
}
// doc:end

test "example: word_sentinel" {
    main();
    const empty = Word.empty();
    try std.testing.expect(empty.classify() == .empty);
    const zero = Word.fromF64(0.0);
    try std.testing.expectEqual(Tag.int32, zero.tag().?);
    const neg_zero = Word.fromF64(-0.0);
    try std.testing.expect(neg_zero.isF64());
    try std.testing.expect(Word.fromF64(1.25).isF64());
}
