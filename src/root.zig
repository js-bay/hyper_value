//! HyperValue: Language-agnostic 64-bit IEEE-754 negative Quiet-NaN boxing core.
//!
//! Layout of a boxed 64-bit word:
//! - `[63:48]`: 16-bit prefix in `0xFFF8..0xFFFF` (guarantees IEEE-754 sign=1, exponent=0x7FF, quiet-NaN bit 51=1).
//! - `[47:0]`:  48-bit caller-defined payload.
//!
//! All words below `TAG_BASE` (`0x0000..0xFFF7`) represent unboxed IEEE-754 doubles, `+/-inf`, subnormals, `-0.0`, and canonicalized positive Quiet-NaN (`0x7FF8_0000_0000_0000`).

const std = @import("std");

pub const TAG_BASE: u64 = 0xFFF8_0000_0000_0000;
pub const TAG_MASK: u64 = 0xFFFF_0000_0000_0000;
pub const PAYLOAD_MASK: u64 = 0x0000_FFFF_FFFF_FFFF;

pub const EXPONENT_MASK: u64 = 0x7FF0_0000_0000_0000;
pub const MANTISSA_MASK: u64 = 0x000F_FFFF_FFFF_FFFF;

/// Canonical hardware Quiet-NaN representation (positive quiet NaN).
pub const CANONICAL_NAN: u64 = 0x7FF8_0000_0000_0000;

/// Negative zero representation in IEEE-754.
pub const NEGATIVE_ZERO: u64 = 0x8000_0000_0000_0000;

/// Compile-time policy options for `Word`.
pub const Options = struct {
    /// Raw 64-bit word stored when boxing `+0.0`.
    /// When `0` (default), `+0.0` remains an unboxed IEEE-754 double (`raw == 0`), preserving strict float vs integer distinction.
    /// When non-zero (`>= TAG_BASE`), `+0.0` is stored as `positive_zero` so `raw == 0` stays free for an `empty` / invalid-handle sentinel.
    positive_zero: u64 = 0,
};

/// Parameterized 64-bit NaN-boxed word for a caller-supplied tag enum (`0..7`).
pub fn Word(comptime TagType: type, comptime options: Options) type {
    const enum_info = switch (@typeInfo(TagType)) {
        .@"enum" => |info| info,
        else => @compileError("hyper_value.Word requires an enum TagType"),
    };
    const tag_int_info = switch (@typeInfo(enum_info.tag_type)) {
        .int => |info| info,
        else => @compileError("hyper_value.Word TagType must have an integer backing type"),
    };
    if (tag_int_info.signedness != .unsigned or tag_int_info.bits > 3) {
        @compileError("hyper_value.Word TagType backing integer must be unsigned with at most 3 bits (0..7)");
    }
    if (options.positive_zero != 0 and options.positive_zero < TAG_BASE) {
        @compileError("hyper_value.Word Options.positive_zero must be 0 or a tagged Quiet-NaN word (>= TAG_BASE)");
    }

    return packed struct(u64) {
        const Self = @This();

        pub const Tag = TagType;
        pub const has_empty_sentinel: bool = options.positive_zero != 0;
        pub const positive_zero_bits: u64 = options.positive_zero;

        raw: u64,

        /// Return the 64-bit upper prefix (`0xFFF8..0xFFFF` shifted into bits 63..48) for `t`.
        pub inline fn prefix(comptime t: TagType) u64 {
            return TAG_BASE | (@as(u64, @backingInt(t)) << 48);
        }

        /// Box a 48-bit payload under tag `t`.
        pub inline fn box(comptime t: TagType, payload_bits: u48) Self {
            return .{ .raw = prefix(t) | @as(u64, payload_bits) };
        }

        /// Box a 32-bit unsigned payload under tag `t` (upper 16 payload bits are zero).
        pub inline fn box32(comptime t: TagType, payload_bits: u32) Self {
            return .{ .raw = prefix(t) | @as(u64, payload_bits) };
        }

        /// Box a signed 32-bit integer under tag `t`.
        pub inline fn boxI32(comptime t: TagType, value: i32) Self {
            return box32(t, @bitCast(value));
        }

        /// Encode an IEEE-754 double, canonicalizing signaling/negative NaNs to `CANONICAL_NAN`.
        pub inline fn fromDouble(f: f64) Self {
            const bits: u64 = @bitCast(f);
            if (options.positive_zero != 0 and bits == 0) {
                return .{ .raw = options.positive_zero };
            }
            if ((bits & EXPONENT_MASK) == EXPONENT_MASK and (bits & MANTISSA_MASK) != 0) {
                return .{ .raw = CANONICAL_NAN };
            }
            return .{ .raw = bits };
        }

        /// Return true when `self` holds an unboxed IEEE-754 double (including +/-inf, subnormals, -0.0, and canonical NaN).
        pub inline fn isDouble(self: Self) bool {
            if (options.positive_zero != 0) {
                return (self.raw -% 1) < (TAG_BASE - 1);
            }
            return self.raw < TAG_BASE;
        }

        /// Decode `self` as an IEEE-754 double, canonicalizing non-canonical NaN bit patterns.
        pub inline fn asDouble(self: Self) f64 {
            const bits = self.raw;
            if ((bits & EXPONENT_MASK) == EXPONENT_MASK and (bits & MANTISSA_MASK) != 0) {
                return @bitCast(CANONICAL_NAN);
            }
            return @bitCast(bits);
        }

        /// Return true when `self` carries tag `t`.
        pub inline fn is(self: Self, comptime t: TagType) bool {
            return (self.raw & TAG_MASK) == prefix(t);
        }

        /// Decode the tag of `self`, or `null` when `self` is a double, empty, or an unassigned prefix.
        pub inline fn tag(self: Self) ?TagType {
            if (self.raw < TAG_BASE) return null;
            inline for (enum_info.field_values) |val| {
                const t: TagType = @fromBackingInt(@as(enum_info.tag_type, val));
                if (self.is(t)) return t;
            }
            return null;
        }

        /// Extract the 48-bit payload from a tagged word.
        pub inline fn payload(self: Self) u48 {
            return @truncate(self.raw);
        }

        /// Extract the low 32 bits of the payload.
        pub inline fn payload32(self: Self) u32 {
            return @truncate(self.raw);
        }

        /// Decode the low 32 bits of the payload as a signed 32-bit integer.
        pub inline fn asI32(self: Self) i32 {
            return @bitCast(@as(u32, @truncate(self.raw)));
        }

        /// Return the empty sentinel (`raw == 0`). Requires `Options.positive_zero != 0`.
        pub inline fn empty() Self {
            if (options.positive_zero == 0) {
                @compileError("hyper_value.Word.empty() requires Options.positive_zero != 0 so raw 0 does not alias +0.0");
            }
            return .{ .raw = 0 };
        }

        /// Return true when `self` is the empty sentinel (`raw == 0`). Requires `Options.positive_zero != 0`.
        pub inline fn isEmpty(self: Self) bool {
            if (options.positive_zero == 0) {
                @compileError("hyper_value.Word.isEmpty() requires Options.positive_zero != 0");
            }
            return self.raw == 0;
        }

        /// Return true when `self` is not the empty sentinel (`raw != 0`). Requires `Options.positive_zero != 0`.
        pub inline fn isValid(self: Self) bool {
            if (options.positive_zero == 0) {
                @compileError("hyper_value.Word.isValid() requires Options.positive_zero != 0");
            }
            return self.raw != 0;
        }
    };
}
