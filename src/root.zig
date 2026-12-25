//! HyperValue: Language-agnostic Zig value representation library.
//!
//! Two layers:
//! - `Value(Spec, options)`: high-level semantic tagged-union value over an explicit compile-time `Encoding` (`.nan_box64` or `.tagged_union`).
//! - `Word(TagType, options)`: low-level 64-bit Quiet-NaN word with fixed `0xFFF8..0xFFFF` prefixes for frozen FFI/ABI boundaries.

const std = @import("std");
const builtin = @import("builtin");

inline fn coldInvalidTag(comptime msg: []const u8) noreturn {
    @branchHint(.cold);
    if (builtin.mode == .debug or builtin.mode == .safe) {
        @panic(msg);
    }
    @trap();
}

/// Low-level 64-bit IEEE-754 negative Quiet-NaN encoding constants and `Spec` capability checks.
pub const nan_box64 = struct {
    pub const TAG_BASE: u64 = 0xFFF8_0000_0000_0000;
    pub const TAG_MASK: u64 = 0xFFFF_0000_0000_0000;
    pub const PAYLOAD_MASK: u64 = 0x0000_FFFF_FFFF_FFFF;

    pub const EXPONENT_MASK: u64 = 0x7FF0_0000_0000_0000;
    pub const MANTISSA_MASK: u64 = 0x000F_FFFF_FFFF_FFFF;

    /// Canonical IEEE-754 positive Quiet-NaN bit pattern.
    pub const CANONICAL_NAN: u64 = 0x7FF8_0000_0000_0000;

    /// Negative zero representation in IEEE-754.
    pub const NEGATIVE_ZERO: u64 = 0x8000_0000_0000_0000;

    /// Detailed reason a payload field type cannot fit in `nan_box64`.
    pub const PayloadReject = enum {
        platform_width_type,
        integer_too_wide,
        non_exhaustive_enum,
        empty_enum,
        enum_backing_too_wide,
        non_packed_struct,
        packed_struct_too_wide,
        pointer_not_supported,
        comptime_numeric_type,
        unsupported_type,

        pub fn message(self: PayloadReject) []const u8 {
            return switch (self) {
                .platform_width_type => "uses a platform-dependent integer width (usize/isize/c_*); use fixed-width integers (<=48b) or .tagged_union",
                .integer_too_wide => "integer payload exceeds 48 bits; use <=48 bits or .tagged_union",
                .non_exhaustive_enum => "non-exhaustive enum payload cannot be validated safely; use exhaustive enum or .tagged_union",
                .empty_enum => "0-variant enum cannot be represented",
                .enum_backing_too_wide => "enum backing integer exceeds 48 bits; use <=48 bits or .tagged_union",
                .non_packed_struct => "non-packed struct payload requires .tagged_union (or packed struct <=48 bits)",
                .packed_struct_too_wide => "packed struct payload exceeds 48 bits; use <=48 bits or .tagged_union",
                .pointer_not_supported => "raw pointer payload cannot fit safely in 48 bits (TBI/PAC/wide pointers); store handle IDs or use .tagged_union",
                .comptime_numeric_type => "comptime numeric types cannot be stored at runtime",
                .unsupported_type => "payload type requires .tagged_union (nan_box64 supports void, bool, fixed-width ints <=48b, exhaustive enums <=48b, and packed structs <=48b)",
            };
        }

        pub fn wordMessage(self: PayloadReject) []const u8 {
            return switch (self) {
                .platform_width_type => "uses a platform-dependent integer width (usize/isize/c_*); use fixed-width integers (<=48b)",
                .integer_too_wide => "integer payload exceeds 48 bits",
                .non_exhaustive_enum => "non-exhaustive enum payload cannot be validated safely; use an exhaustive enum",
                .empty_enum => "0-variant enum cannot be represented",
                .enum_backing_too_wide => "enum backing integer exceeds 48 bits",
                .non_packed_struct => "non-packed struct payload is not supported; use a packed struct <=48 bits or Word.fromU48()/asU48()",
                .packed_struct_too_wide => "packed struct payload exceeds 48 bits",
                .pointer_not_supported => "raw pointer payload cannot fit safely in 48 bits (TBI/PAC/wide pointers); store a handle ID via u48",
                .comptime_numeric_type => "comptime numeric types cannot be stored at runtime",
                .unsupported_type => "unsupported payload type (Word supports void, bool, fixed-width ints <=48b, exhaustive enums <=48b, and packed structs <=48b)",
            };
        }
    };

    /// Structured reason a `Spec` cannot use `.nan_box64`.
    pub const RejectReason = union(enum) {
        not_tagged_union,
        empty_union,
        multiple_f64_variants,
        too_many_non_float_variants: usize,
        unsupported_payload: struct {
            field_name: []const u8,
            kind: PayloadReject,
        },

        pub fn formatComptime(comptime self: RejectReason) []const u8 {
            return switch (self) {
                .not_tagged_union => "requires a tagged union(enum) Spec",
                .empty_union => "Spec must declare at least one variant",
                .multiple_f64_variants => "Spec may declare at most one f64 variant; use .tagged_union for multiple floats",
                .too_many_non_float_variants => |n| std.fmt.comptimePrint(
                    "Spec declares {d} non-f64 variants (nan_box64 supports at most 8); use .tagged_union or consolidate sub-variants",
                    .{n},
                ),
                .unsupported_payload => |p| std.fmt.comptimePrint(
                    "variant '{s}' {s}",
                    .{ p.field_name, p.kind.message() },
                ),
            };
        }
    };

    pub inline fn isNanBits(bits: u64) bool {
        return (bits << 1) > (EXPONENT_MASK << 1);
    }

    /// Return `null` if `Spec` can be encoded as `nan_box64`, or the structured rejection reason.
    /// Result depends solely on resolved `Spec` types, never on target architecture or pointer width.
    pub fn rejectReason(comptime Spec: type) ?RejectReason {
        return comptime blk: {
            @setEvalBranchQuota(16_384);
            const union_info = switch (@typeInfo(Spec)) {
                .@"union" => |info| info,
                else => break :blk .not_tagged_union,
            };
            if (union_info.tag_type == null) break :blk .not_tagged_union;
            if (union_info.field_names.len == 0) break :blk .empty_union;

            var f64_count: usize = 0;
            var non_float_count: usize = 0;

            for (union_info.field_names, union_info.field_types) |fname, FT| {
                if (FT == f64) {
                    f64_count += 1;
                    if (f64_count > 1) break :blk .multiple_f64_variants;
                } else {
                    if (rejectNanBox64PayloadType(FT)) |kind| {
                        break :blk .{ .unsupported_payload = .{ .field_name = fname, .kind = kind } };
                    }
                    non_float_count += 1;
                }
            }
            if (non_float_count > 8) {
                break :blk .{ .too_many_non_float_variants = non_float_count };
            }
            break :blk null;
        };
    }

    /// Return `true` iff `Spec` is compatible with `.nan_box64`.
    pub fn supports(comptime Spec: type) bool {
        return comptime rejectReason(Spec) == null;
    }
};

/// Compile-time options for `Word`.
pub fn WordOptions(comptime TagType: type) type {
    return struct {
        /// Optional tagged representation for `+0.0` (`0` bits).
        /// When `null` (default), `+0.0` stays an unboxed IEEE-754 `f64` (`raw == 0`), keeping `+0.0` distinct from integer zero.
        /// When non-null, `+0.0` is stored as `{ tag, payload }`, freeing `raw == 0` for `empty()`, `isEmpty()`, and `isPresent()`.
        /// Note: when non-null, `fromF64(0.0).isF64()` is `false`.
        positive_zero: ?struct {
            tag: TagType,
            payload: u48 = 0,
        } = null,
    };
}

/// Low-level 64-bit NaN-boxed word for a caller-supplied exhaustive tag enum (`0..7`).
pub fn Word(comptime TagType: type, comptime options: WordOptions(TagType)) type {
    const enum_info = switch (@typeInfo(TagType)) {
        .@"enum" => |info| info,
        else => @compileError("hyper_value.Word requires an enum TagType"),
    };
    if (enum_info.mode == .nonexhaustive) {
        @compileError("hyper_value.Word requires an exhaustive enum TagType");
    }
    if (enum_info.field_values.len == 0) {
        @compileError("hyper_value.Word requires at least one variant in TagType");
    }
    const tag_int_info = switch (@typeInfo(enum_info.tag_type)) {
        .int => |info| info,
        else => @compileError("hyper_value.Word TagType must have an integer backing type"),
    };
    if (tag_int_info.signedness != .unsigned or tag_int_info.bits > 3) {
        @compileError("hyper_value.Word TagType backing integer must be unsigned with at most 3 bits (0..7)");
    }

    const assigned_mask: u8 = blk: {
        var mask: u8 = 0;
        for (enum_info.field_values) |val| {
            mask |= @as(u8, 1) << @as(u3, val);
        }
        break :blk mask;
    };

    const pz_bits: ?u64 = if (options.positive_zero) |pz|
        nan_box64.TAG_BASE | (@as(u64, @backingInt(pz.tag)) << 48) | @as(u64, pz.payload)
    else
        null;

    return packed struct(u64) {
        const Self = @This();

        pub const Tag = TagType;
        pub const has_empty_sentinel: bool = options.positive_zero != null;
        pub const positive_zero_bits: ?u64 = pz_bits;

        pub const Kind = if (has_empty_sentinel)
            union(enum) {
                empty,
                f64: f64,
                tagged: TagType,
                invalid,
            }
        else
            union(enum) {
                f64: f64,
                tagged: TagType,
                invalid,
            };

        raw: u64,

        /// Return the 64-bit upper prefix (`0xFFF8..0xFFFF` shifted into bits 63..48) for `t`.
        pub inline fn prefix(comptime t: TagType) u64 {
            return nan_box64.TAG_BASE | (@as(u64, @backingInt(t)) << 48);
        }

        /// Box a 48-bit unsigned payload under tag `t`.
        pub inline fn fromU48(comptime t: TagType, value: u48) Self {
            return .{ .raw = prefix(t) | @as(u64, value) };
        }

        /// Box a 32-bit unsigned payload under tag `t` (upper 16 payload bits are zero).
        pub inline fn fromU32(comptime t: TagType, value: u32) Self {
            return .{ .raw = prefix(t) | @as(u64, value) };
        }

        /// Box a signed 32-bit integer under tag `t` (zero-extended into 48 payload bits).
        pub inline fn fromI32(comptime t: TagType, value: i32) Self {
            return fromU32(t, @bitCast(value));
        }

        /// Box a typed payload under tag `t`, enforcing the same 48-bit type rules as `.nan_box64` (`f64` must use `fromF64()`).
        pub inline fn fromPayload(comptime t: TagType, comptime T: type, value: T) Self {
            comptime {
                @setEvalBranchQuota(16_384);
                if (T == f64) {
                    @compileError("hyper_value.Word.fromPayload: use Word.fromF64() for IEEE-754 f64 values");
                }
                if (rejectNanBox64PayloadType(T)) |reason| {
                    @compileError(std.fmt.comptimePrint(
                        "hyper_value.Word.fromPayload(.{s}, {s}): {s}",
                        .{ @tagName(t), @typeName(T), reason.wordMessage() },
                    ));
                }
            }
            return fromU48(t, encodePayload(T, value));
        }

        /// Encode an IEEE-754 `f64`, canonicalizing all NaNs to `CANONICAL_NAN` and applying `WordOptions.positive_zero` if configured.
        /// Uses pure integer bit inspection so encoding never touches FPU exception flags (e.g. `FE_INVALID` on signaling NaNs).
        pub inline fn fromF64(f: f64) Self {
            const bits: u64 = @bitCast(f);
            if (has_empty_sentinel and bits == 0) {
                return .{ .raw = positive_zero_bits.? };
            }
            if (nan_box64.isNanBits(bits)) {
                return .{ .raw = nan_box64.CANONICAL_NAN };
            }
            return .{ .raw = bits };
        }

        /// Return true when `self` holds an unboxed IEEE-754 `f64` (including +/-inf, subnormals, -0.0, and canonical NaN).
        pub inline fn isF64(self: Self) bool {
            if (has_empty_sentinel) {
                return (self.raw -% 1) < (nan_box64.TAG_BASE - 1);
            }
            return self.raw < nan_box64.TAG_BASE;
        }

        /// Unconditionally reinterpret `self.raw` as an IEEE-754 `f64`, canonicalizing any NaN bit pattern to `CANONICAL_NAN`
        /// (boxed words decode as `CANONICAL_NAN`, and `empty()` decodes as `+0.0`).
        pub inline fn asF64(self: Self) f64 {
            const bits = self.raw;
            const out_bits = if (nan_box64.isNanBits(bits)) nan_box64.CANONICAL_NAN else bits;
            return @bitCast(out_bits);
        }

        /// Return true when bits 63..48 match `prefix(t)`. Does not validate payload bits.
        pub inline fn is(self: Self, comptime t: TagType) bool {
            return (self.raw & nan_box64.TAG_MASK) == prefix(t);
        }

        /// Decode the tag of `self`, or `null` when `self` is an `f64`, empty, or an unassigned prefix.
        pub inline fn tag(self: Self) ?TagType {
            const upper: u16 = @truncate(self.raw >> 48);
            if (upper < (nan_box64.TAG_BASE >> 48)) return null;
            const idx: u3 = @truncate(upper);
            if (((assigned_mask >> idx) & 1) == 0) return null;
            return @fromBackingInt(@intCast(idx));
        }

        /// Losslessly classify `self` into `.empty`, `.f64`, `.tagged`, or `.invalid`.
        pub inline fn classify(self: Self) Kind {
            if (has_empty_sentinel and self.raw == 0) return .empty;
            if (self.raw < nan_box64.TAG_BASE) return .{ .f64 = self.asF64() };
            if (self.tag()) |t| return .{ .tagged = t };
            return .invalid;
        }

        /// Extract the low 48 payload bits without checking the tag.
        pub inline fn asU48(self: Self) u48 {
            return @truncate(self.raw);
        }

        /// Decode the payload as `T` when `self` carries tag `t` and all payload bits are valid for `T`; otherwise `null`.
        pub inline fn asPayload(self: Self, comptime t: TagType, comptime T: type) ?T {
            comptime {
                @setEvalBranchQuota(16_384);
                if (T == f64) {
                    @compileError("hyper_value.Word.asPayload: use Word.isF64() and Word.asF64() for IEEE-754 f64 values");
                }
                if (rejectNanBox64PayloadType(T)) |reason| {
                    @compileError(std.fmt.comptimePrint(
                        "hyper_value.Word.asPayload(.{s}, {s}): {s}",
                        .{ @tagName(t), @typeName(T), reason.wordMessage() },
                    ));
                }
            }
            if (!self.is(t)) return null;
            const p = self.asU48();
            if (!validatePayloadBits(T, p)) return null;
            return decodePayload(T, p);
        }

        /// Return the empty sentinel (`raw == 0`). Requires `WordOptions.positive_zero != null`.
        pub inline fn empty() Self {
            if (!has_empty_sentinel) {
                @compileError("hyper_value.Word.empty() requires WordOptions.positive_zero != null so raw 0 does not alias +0.0");
            }
            return .{ .raw = 0 };
        }

        /// Return true when `self` is the empty sentinel (`raw == 0`). Requires `WordOptions.positive_zero != null`.
        pub inline fn isEmpty(self: Self) bool {
            if (!has_empty_sentinel) {
                @compileError("hyper_value.Word.isEmpty() requires WordOptions.positive_zero != null");
            }
            return self.raw == 0;
        }

        /// Return true when `self` is non-zero (`raw != 0`). Does not verify that a tagged prefix is declared or that payload bits are valid; use `classify()` and `asPayload()`. Requires `WordOptions.positive_zero != null`.
        pub inline fn isPresent(self: Self) bool {
            if (!has_empty_sentinel) {
                @compileError("hyper_value.Word.isPresent() requires WordOptions.positive_zero != null");
            }
            return self.raw != 0;
        }
    };
}

/// Explicit representation backend for `Value(Spec, options)`.
/// Call sites must choose an encoding explicitly; minor releases may add variants, so switches over `Encoding` should include an `else` branch.
pub const Encoding = enum {
    nan_box64,
    tagged_union,
};

/// Compile-time options for `Value`. `encoding` is required with no default.
pub const ValueOptions = struct {
    encoding: Encoding,
};

/// Return the most compact supported `Encoding` for `Spec` (`.nan_box64` when `nan_box64.supports(Spec)` is true, otherwise `.tagged_union`).
/// Pass the result explicitly to `Value(Spec, .{ .encoding = preferredEncoding(Spec) })` when a schema wants automatic compact selection without hidden defaults.
pub fn preferredEncoding(comptime Spec: type) Encoding {
    return if (comptime nan_box64.supports(Spec)) .nan_box64 else .tagged_union;
}

fn isPlatformWidthType(comptime T: type) bool {
    return T == usize or T == isize or
        T == c_char or
        T == c_short or T == c_ushort or
        T == c_int or T == c_uint or
        T == c_long or T == c_ulong or
        T == c_longlong or T == c_ulonglong or
        T == c_longdouble;
}

fn rejectNanBox64PayloadType(comptime T: type) ?nan_box64.PayloadReject {
    if (isPlatformWidthType(T)) return .platform_width_type;
    return switch (@typeInfo(T)) {
        .void, .bool => null,
        .int => |info| if (info.bits > 48) .integer_too_wide else null,
        .@"enum" => |info| blk: {
            if (info.mode == .nonexhaustive) break :blk .non_exhaustive_enum;
            if (info.field_values.len == 0) break :blk .empty_enum;
            if (isPlatformWidthType(info.tag_type)) break :blk .platform_width_type;
            const backing = @typeInfo(info.tag_type).int;
            if (backing.bits > 48) break :blk .enum_backing_too_wide;
            break :blk null;
        },
        .@"struct" => |info| blk: {
            if (info.layout != .@"packed") break :blk .non_packed_struct;
            const backing = info.backing_integer orelse break :blk .non_packed_struct;
            if (isPlatformWidthType(backing)) break :blk .platform_width_type;
            if (@bitSizeOf(T) > 48) break :blk .packed_struct_too_wide;
            inline for (info.field_types) |FT| {
                if (rejectNanBox64PayloadType(FT)) |reason| break :blk reason;
            }
            break :blk null;
        },
        .comptime_int, .comptime_float => .comptime_numeric_type,
        .pointer => .pointer_not_supported,
        else => .unsupported_type,
    };
}

fn validatePayloadBits(comptime T: type, bits: u48) bool {
    const bit_width = @bitSizeOf(T);
    if (bit_width < 48) {
        if ((bits >> @intCast(bit_width)) != 0) return false;
    }
    return switch (@typeInfo(T)) {
        .void => true,
        .bool => bits <= 1,
        .int => true,
        .@"enum" => |info| blk: {
            const raw_val = decodeIntPayload(info.tag_type, bits);
            inline for (info.field_values) |v| {
                if (raw_val == @as(info.tag_type, v)) break :blk true;
            }
            break :blk false;
        },
        .@"struct" => |info| blk: {
            inline for (info.field_names, info.field_types) |field_name, field_type| {
                const f_bits_len = comptime @bitSizeOf(field_type);
                if (f_bits_len == 0) continue;
                const offset = comptime @bitOffsetOf(T, field_name);
                const shifted: u48 = bits >> @intCast(offset);
                const mask: u48 = if (f_bits_len == 48) std.math.maxInt(u48) else (@as(u48, 1) << @intCast(f_bits_len)) - 1;
                const field_bits: u48 = shifted & mask;
                if (!validatePayloadBits(field_type, field_bits)) {
                    break :blk false;
                }
            }
            break :blk true;
        },
        else => unreachable,
    };
}

fn encodeIntPayload(comptime T: type, value: T) u48 {
    const info = @typeInfo(T).int;
    if (info.bits == 0) return 0;
    return if (info.signedness == .signed)
        @as(u48, @as(@Int(.unsigned, info.bits), @bitCast(value)))
    else
        @as(u48, value);
}

fn decodeIntPayload(comptime T: type, bits: u48) T {
    const info = @typeInfo(T).int;
    if (info.bits == 0) return 0;
    return if (info.signedness == .signed)
        @bitCast(@as(@Int(.unsigned, info.bits), @truncate(bits)))
    else
        @truncate(bits);
}

fn encodePayload(comptime T: type, value: T) u48 {
    return switch (@typeInfo(T)) {
        .void => 0,
        .bool => @intFromBool(value),
        .int => encodeIntPayload(T, value),
        .@"enum" => |info| encodeIntPayload(info.tag_type, @backingInt(value)),
        .@"struct" => |info| encodeIntPayload(info.backing_integer.?, @bitCast(value)),
        else => unreachable,
    };
}

fn decodePayload(comptime T: type, bits: u48) T {
    return switch (@typeInfo(T)) {
        .void => {},
        .bool => (bits & 1) != 0,
        .int => decodeIntPayload(T, bits),
        .@"enum" => |info| @fromBackingInt(decodeIntPayload(info.tag_type, bits)),
        .@"struct" => |info| @bitCast(decodeIntPayload(info.backing_integer.?, bits)),
        else => unreachable,
    };
}

fn specFieldIndex(comptime Spec: type, comptime t: std.meta.Tag(Spec)) usize {
    const union_info = @typeInfo(Spec).@"union";
    @setEvalBranchQuota(union_info.field_names.len * 64 + 4096);
    inline for (union_info.field_names, 0..) |name, idx| {
        if (@field(std.meta.Tag(Spec), name) == t) return idx;
    }
    unreachable;
}

fn ValueHashContext(comptime Self: type) type {
    return struct {
        pub fn hash(_: @This(), key: Self) u64 {
            return key.hash();
        }

        pub fn eql(_: @This(), a: Self, b: Self) bool {
            return a.eql(b);
        }
    };
}

fn NanBox64Value(comptime Spec: type) type {
    if (comptime nan_box64.rejectReason(Spec)) |reason| {
        @compileError(std.fmt.comptimePrint(
            "hyper_value.Value({s}, .{{ .encoding = .nan_box64 }}): {s}",
            .{ @typeName(Spec), reason.formatComptime() },
        ));
    }

    const union_info = @typeInfo(Spec).@"union";
    const SpecTag = std.meta.Tag(Spec);
    const field_count = union_info.field_names.len;

    const layout = comptime blk: {
        var found_float_idx: ?usize = null;
        var slot_by_field: [field_count]?u3 = @splat(null);
        var field_by_slot: [8]?usize = @splat(null);
        var next_slot: usize = 0;

        for (union_info.field_types, 0..) |FT, idx| {
            if (FT == f64) {
                found_float_idx = idx;
            } else {
                const slot: u3 = @intCast(next_slot);
                slot_by_field[idx] = slot;
                field_by_slot[next_slot] = idx;
                next_slot += 1;
            }
        }

        break :blk .{
            .float_idx = found_float_idx,
            .non_float_count = next_slot,
            .slot_by_field = slot_by_field,
            .field_by_slot = field_by_slot,
        };
    };

    const CoreTag = enum(u3) {
        t0 = 0,
        t1 = 1,
        t2 = 2,
        t3 = 3,
        t4 = 4,
        t5 = 5,
        t6 = 6,
        t7 = 7,
    };
    const CoreWord = Word(CoreTag, .{});

    return struct {
        const Self = @This();

        /// Active representation backend for this instantiated type.
        pub const encoding: Encoding = .nan_box64;
        pub const Tag = SpecTag;
        pub const View = Spec;

        pub const HashContext = ValueHashContext(Self);

        /// Internal opaque storage word; use `fromBits()`/`toBits()` rather than accessing `bits` directly.
        bits: u64,

        inline fn core(self: Self) CoreWord {
            return .{ .raw = self.bits };
        }

        inline fn slotTag(comptime field_idx: usize) CoreTag {
            return @fromBackingInt(layout.slot_by_field[field_idx].?);
        }

        inline fn equalityBits(self: Self) u64 {
            return if (comptime layout.float_idx != null)
                (if (self.bits == nan_box64.NEGATIVE_ZERO) 0 else self.bits)
            else
                self.bits;
        }

        /// Construct a value from any `Spec` variant, canonicalizing any `f64` NaN to `CANONICAL_NAN`.
        pub inline fn init(spec: Spec) Self {
            switch (spec) {
                inline else => |payload_val, tag_val| {
                    const idx = comptime specFieldIndex(Spec, tag_val);
                    if (comptime layout.float_idx) |f_idx| {
                        if (idx == f_idx) {
                            return .{ .bits = CoreWord.fromF64(payload_val).raw };
                        }
                    }
                    const FT = union_info.field_types[idx];
                    return .{ .bits = CoreWord.fromU48(slotTag(idx), encodePayload(FT, payload_val)).raw };
                },
            }
        }

        /// Validate untrusted raw 64-bit representation and return `null` on unassigned tags, non-canonical boxed NaNs, unboxed bits in a float-less schema, or invalid enum/bool/padding bits.
        pub fn fromBits(raw: u64) ?Self {
            const w = CoreWord{ .raw = raw };
            if (w.isF64()) {
                if (comptime layout.float_idx == null) return null;
                if (nan_box64.isNanBits(raw) and raw != nan_box64.CANONICAL_NAN) return null;
                return .{ .bits = raw };
            }
            const raw_slot: u3 = @truncate(raw >> 48);
            if (raw_slot >= layout.non_float_count) return null;
            const p = w.asU48();
            inline for (0..layout.non_float_count) |slot| {
                if (raw_slot == slot) {
                    const f_idx = layout.field_by_slot[slot].?;
                    const FT = union_info.field_types[f_idx];
                    if (!validatePayloadBits(FT, p)) return null;
                    return .{ .bits = raw };
                }
            }
            unreachable;
        }

        /// Return the 64-bit transport word for FFI or serialization. Only declared when `encoding == .nan_box64`.
        pub inline fn toBits(self: Self) u64 {
            return self.bits;
        }

        /// Return true if `self` holds a valid representation under `Spec`.
        pub fn validate(self: Self) bool {
            return fromBits(self.bits) != null;
        }

        /// Return true if `self` holds variant `t`.
        pub inline fn is(self: Self, comptime t: SpecTag) bool {
            const idx = comptime specFieldIndex(Spec, t);
            if (comptime layout.float_idx) |f_idx| {
                if (idx == f_idx) {
                    return self.core().isF64();
                }
            }
            return self.core().is(slotTag(idx));
        }

        const can_arith_tag: bool = blk: {
            for (0..layout.non_float_count) |slot| {
                const f_idx = layout.field_by_slot[slot].?;
                const expected_val: comptime_int = @as(comptime_int, slot) + @as(comptime_int, @intFromBool(if (layout.float_idx) |fi| slot >= fi else false));
                const actual_tag = @field(SpecTag, union_info.field_names[f_idx]);
                if (@as(comptime_int, @backingInt(actual_tag)) != expected_val) break :blk false;
            }
            break :blk true;
        };

        const can_packed_tag: bool = blk: {
            const backing_info = @typeInfo(@typeInfo(SpecTag).@"enum".tag_type).int;
            break :blk backing_info.bits <= 8 and backing_info.signedness == .unsigned;
        };

        const packed_tag_u64: u64 = blk: {
            var acc: u64 = 0;
            for (0..layout.non_float_count) |slot| {
                const f_idx = layout.field_by_slot[slot].?;
                const actual_tag = @field(SpecTag, union_info.field_names[f_idx]);
                if (can_packed_tag) {
                    acc |= @as(u64, @as(u8, @intCast(@backingInt(actual_tag)))) << @intCast(slot * 8);
                }
            }
            break :blk acc;
        };

        const slot_tag_table: [layout.non_float_count]SpecTag = blk: {
            var res: [layout.non_float_count]SpecTag = undefined;
            for (0..layout.non_float_count) |slot| {
                res[slot] = @field(SpecTag, union_info.field_names[layout.field_by_slot[slot].?]);
            }
            break :blk res;
        };

        inline fn slotToSpecTag(raw_slot: u3) SpecTag {
            if (comptime can_arith_tag) {
                const idx_val = @as(usize, raw_slot) + @intFromBool(if (comptime layout.float_idx) |fi| @as(usize, raw_slot) >= fi else false);
                return @fromBackingInt(@intCast(idx_val));
            }
            if (comptime can_packed_tag) {
                const shift: u6 = @as(u6, raw_slot) * 8;
                const raw_byte: u8 = @truncate(packed_tag_u64 >> shift);
                return @fromBackingInt(@intCast(raw_byte));
            }
            return slot_tag_table[raw_slot];
        }

        /// Return the active variant tag of a valid `Value`. Panics in `Debug`/`ReleaseSafe` and traps in `ReleaseFast`/`ReleaseSmall` if internal storage holds invalid prefix/unboxed bits; use `validate()` or `tryView()` on untrusted data.
        pub inline fn tag(self: Self) SpecTag {
            const upper: u16 = @truncate(self.bits >> 48);
            if (comptime layout.float_idx) |f_idx| {
                if (upper < (nan_box64.TAG_BASE >> 48)) {
                    return comptime @field(SpecTag, union_info.field_names[f_idx]);
                }
                const raw_slot: u3 = @truncate(upper);
                if (raw_slot >= layout.non_float_count) {
                    coldInvalidTag("hyper_value.Value.tag: invalid tag prefix");
                }
                return slotToSpecTag(raw_slot);
            } else {
                const slot_u16 = upper -% (nan_box64.TAG_BASE >> 48);
                if (slot_u16 >= layout.non_float_count) {
                    coldInvalidTag("hyper_value.Value.tag: unboxed bits or invalid tag prefix");
                }
                return slotToSpecTag(@truncate(slot_u16));
            }
        }

        /// Extract the validated payload for variant `t`, or `null` if `self` holds another variant or invalid bits.
        pub inline fn as(self: Self, comptime t: SpecTag) ?union_info.field_types[specFieldIndex(Spec, t)] {
            if (!self.is(t)) return null;
            const idx = comptime specFieldIndex(Spec, t);
            if (comptime layout.float_idx) |f_idx| {
                if (idx == f_idx) {
                    if (nan_box64.isNanBits(self.bits) and self.bits != nan_box64.CANONICAL_NAN) return null;
                    return self.core().asF64();
                }
            }
            const FT = union_info.field_types[idx];
            const p = self.core().asU48();
            if (!validatePayloadBits(FT, p)) return null;
            return decodePayload(FT, p);
        }

        /// Safely decode `self` into `Spec`, returning `null` if tag, NaN canonicalization, or payload bits are invalid.
        pub inline fn tryView(self: Self) ?Spec {
            if (self.core().isF64()) {
                if (comptime layout.float_idx) |f_idx| {
                    if (nan_box64.isNanBits(self.bits) and self.bits != nan_box64.CANONICAL_NAN) return null;
                    return @unionInit(Spec, union_info.field_names[f_idx], self.core().asF64());
                }
                return null;
            }
            const raw_slot: u3 = @truncate(self.bits >> 48);
            if (raw_slot >= layout.non_float_count) return null;
            const p = self.core().asU48();
            inline for (0..layout.non_float_count) |slot| {
                if (raw_slot == slot) {
                    const f_idx = layout.field_by_slot[slot].?;
                    const name = union_info.field_names[f_idx];
                    const FT = union_info.field_types[f_idx];
                    if (!validatePayloadBits(FT, p)) return null;
                    return @unionInit(Spec, name, decodePayload(FT, p));
                }
            }
            unreachable;
        }

        /// Decode `self` into `Spec` for exhaustive switching. Assumes `self` holds valid representation; use `tryView()` for untrusted inputs.
        pub inline fn view(self: Self) Spec {
            std.debug.assert(self.validate());
            const upper: u16 = @truncate(self.bits >> 48);
            if (comptime layout.float_idx) |f_idx| {
                if (upper < (nan_box64.TAG_BASE >> 48)) {
                    return @unionInit(Spec, union_info.field_names[f_idx], @bitCast(self.bits));
                }
            }
            const raw_slot: u3 = @truncate(upper);
            const p: u48 = @truncate(self.bits);
            const N = layout.non_float_count;
            if (comptime N == 0) unreachable;
            if (comptime N == 1) {
                const f_idx = layout.field_by_slot[0].?;
                return @unionInit(Spec, union_info.field_names[f_idx], decodePayload(union_info.field_types[f_idx], p));
            }
            return switch (raw_slot) {
                inline 0...(N - 2) => |slot| blk: {
                    const f_idx = layout.field_by_slot[slot].?;
                    break :blk @unionInit(Spec, union_info.field_names[f_idx], decodePayload(union_info.field_types[f_idx], p));
                },
                else => blk: {
                    const f_idx = layout.field_by_slot[N - 1].?;
                    break :blk @unionInit(Spec, union_info.field_names[f_idx], decodePayload(union_info.field_types[f_idx], p));
                },
            };
        }

        /// Exact representation equality (`+0.0 != -0.0`, canonical `NaN == NaN`). Only declared when `encoding == .nan_box64`.
        pub inline fn bitEql(a: Self, b: Self) bool {
            return a.bits == b.bits;
        }

        /// Container value equality using SameValueZero for floats (`+0.0 == -0.0`, `NaN == NaN`) and exact match for distinct variants.
        pub inline fn eql(a: Self, b: Self) bool {
            if (comptime layout.float_idx != null) {
                return a.bits == b.bits or (a.bits | b.bits) == nan_box64.NEGATIVE_ZERO;
            }
            return a.bits == b.bits;
        }

        /// Endian-independent two-round Wyhash-style mix within `nan_box64` that matches `eql()`.
        pub inline fn hash(self: Self) u64 {
            const h1 = wyhashMixWords(self.equalityBits() ^ 0xa076_1d64_78bd_642f, 0xe703_7ed1_a0b4_28db);
            return wyhashMixWords(h1 ^ 0x8ebc_6af0_9c88_c6e3, 0x5899_65cc_7537_4cc3);
        }
    };
}

fn rejectTaggedUnionPayloadType(comptime T: type) ?[]const u8 {
    return switch (@typeInfo(T)) {
        .void, .bool, .int, .@"enum" => null,
        .float => |info| switch (info.bits) {
            16, 32, 64, 128 => null,
            else => "unsupported float bit width (supported: f16, f32, f64, f128)",
        },
        .pointer => |info| switch (info.size) {
            .one => null,
            .slice => "slice payloads have ambiguous value vs pointer equality and are rejected by .tagged_union",
            .many, .c => "multi/C pointers are rejected by .tagged_union; use a single pointer *T or handle ID",
        },
        .optional => |info| rejectTaggedUnionPayloadType(info.child),
        .array => |info| rejectTaggedUnionPayloadType(info.child),
        .@"struct" => |info| blk: {
            inline for (info.field_types) |FT| {
                if (rejectTaggedUnionPayloadType(FT)) |msg| break :blk msg;
            }
            break :blk null;
        },
        .@"union" => |info| blk: {
            if (info.tag_type == null) break :blk "untagged unions are rejected by .tagged_union";
            inline for (info.field_types) |FT| {
                if (rejectTaggedUnionPayloadType(FT)) |msg| break :blk msg;
            }
            break :blk null;
        },
        .comptime_int, .comptime_float => "comptime numeric types cannot be stored at runtime",
        else => "unsupported payload type in .tagged_union",
    };
}

fn canonicalFloatBits(comptime F: type, raw: @Int(.unsigned, @typeInfo(F).float.bits)) @Int(.unsigned, @typeInfo(F).float.bits) {
    const bits = @typeInfo(F).float.bits;
    const exp_bits: u16 = switch (bits) {
        16 => 5,
        32 => 8,
        64 => 11,
        128 => 15,
        else => unreachable,
    };
    const mant_bits = bits - 1 - exp_bits;
    const U = @Int(.unsigned, bits);
    const exp_mask: U = ((@as(U, 1) << exp_bits) - 1) << mant_bits;
    const quiet_bit: U = @as(U, 1) << (mant_bits - 1);
    if ((raw << 1) > (exp_mask << 1)) {
        return exp_mask | quiet_bit;
    }
    return raw;
}

fn isNonCanonicalFloatNan(comptime F: type, val: F) bool {
    const bits = @typeInfo(F).float.bits;
    const U = @Int(.unsigned, bits);
    const raw: U = @bitCast(val);
    return raw != canonicalFloatBits(F, raw);
}

fn normalizedFloatEqualityBits(comptime F: type, val: F) @Int(.unsigned, @typeInfo(F).float.bits) {
    const bits = @typeInfo(F).float.bits;
    const U = @Int(.unsigned, bits);
    const raw: U = @bitCast(val);
    const neg_zero: U = @as(U, 1) << (bits - 1);
    if (raw == neg_zero) return 0;
    return canonicalFloatBits(F, raw);
}

inline fn wyhashMixWords(a: u64, b: u64) u64 {
    const product = @as(u128, a) *% b;
    return @as(u64, @truncate(product)) ^ @as(u64, @truncate(product >> 64));
}

fn directFloatEqualityBits(comptime F: type, val: F) @Int(.unsigned, @typeInfo(F).float.bits) {
    const bits = @typeInfo(F).float.bits;
    const U = @Int(.unsigned, bits);
    const raw: U = @bitCast(val);
    const neg_zero: U = @as(U, 1) << (bits - 1);
    return if (raw == neg_zero) 0 else raw;
}

fn canonicalizeFloat(comptime F: type, val: F) F {
    const bits = @typeInfo(F).float.bits;
    const U = @Int(.unsigned, bits);
    return @bitCast(canonicalFloatBits(F, @as(U, @bitCast(val))));
}

fn taggedPayloadEql(comptime T: type, a: T, b: T) bool {
    return switch (@typeInfo(T)) {
        .void => true,
        .bool, .int, .@"enum", .pointer => a == b,
        .float => normalizedFloatEqualityBits(T, a) == normalizedFloatEqualityBits(T, b),
        .optional => |info| blk: {
            if (a) |va| {
                if (b) |vb| break :blk taggedPayloadEql(info.child, va, vb);
                break :blk false;
            }
            break :blk b == null;
        },
        .array => |info| blk: {
            for (a, b) |ea, eb| {
                if (!taggedPayloadEql(info.child, ea, eb)) break :blk false;
            }
            break :blk true;
        },
        .@"struct" => |info| blk: {
            inline for (info.field_names, info.field_types) |fname, FT| {
                if (!taggedPayloadEql(FT, @field(a, fname), @field(b, fname))) break :blk false;
            }
            break :blk true;
        },
        .@"union" => blk: {
            const ta = std.meta.activeTag(a);
            const tb = std.meta.activeTag(b);
            if (ta != tb) break :blk false;
            switch (a) {
                inline else => |va, t| {
                    break :blk taggedPayloadEql(@TypeOf(va), va, @field(b, @tagName(t)));
                },
            }
        },
        else => unreachable,
    };
}

fn feedUnsignedToHasher(comptime bits: u16, val: @Int(.unsigned, bits), hasher: *std.hash.Wyhash) void {
    if (bits == 0) return;
    const byte_len = comptime (@as(u32, bits) + 7) / 8;
    var buf: [byte_len]u8 = undefined;
    var tmp: @Int(.unsigned, bits) = val;
    for (&buf) |*b| {
        b.* = @truncate(tmp);
        if (bits > 8) tmp >>= 8;
    }
    hasher.update(&buf);
}

fn hashTaggedPayload(comptime T: type, val: T, hasher: *std.hash.Wyhash) void {
    switch (@typeInfo(T)) {
        .void => {},
        .bool => hasher.update(&.{@intFromBool(val)}),
        .int => |info| {
            if (info.bits == 0) return;
            const U = @Int(.unsigned, info.bits);
            feedUnsignedToHasher(info.bits, @as(U, @bitCast(val)), hasher);
        },
        .@"enum" => |info| {
            const backing = info.tag_type;
            const int_info = @typeInfo(backing).int;
            if (int_info.bits == 0) return;
            const U = @Int(.unsigned, int_info.bits);
            feedUnsignedToHasher(int_info.bits, @as(U, @bitCast(@as(backing, @backingInt(val)))), hasher);
        },
        .float => |info| {
            feedUnsignedToHasher(info.bits, normalizedFloatEqualityBits(T, val), hasher);
        },
        .pointer => {
            feedUnsignedToHasher(@bitSizeOf(usize), @intFromPtr(val), hasher);
        },
        .optional => |info| {
            if (val) |inner| {
                hasher.update(&.{1});
                hashTaggedPayload(info.child, inner, hasher);
            } else {
                hasher.update(&.{0});
            }
        },
        .array => |info| {
            for (val) |elem| {
                hashTaggedPayload(info.child, elem, hasher);
            }
        },
        .@"struct" => |info| {
            inline for (info.field_names, info.field_types) |fname, FT| {
                hashTaggedPayload(FT, @field(val, fname), hasher);
            }
        },
        .@"union" => {
            const t = std.meta.activeTag(val);
            hashTaggedPayload(@TypeOf(t), t, hasher);
            switch (val) {
                inline else => |inner| hashTaggedPayload(@TypeOf(inner), inner, hasher),
            }
        },
        else => unreachable,
    }
}

fn isOneShotHashScalar(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .void, .bool, .pointer => true,
        .int => |info| info.bits <= 64,
        .float => |info| info.bits <= 64,
        .@"enum" => |info| @typeInfo(info.tag_type).int.bits <= 64,
        else => false,
    };
}

fn scalarToHashU64(comptime T: type, val: T) u64 {
    return switch (@typeInfo(T)) {
        .void => 0,
        .bool => @intFromBool(val),
        .int => |info| blk: {
            if (info.bits == 0) break :blk 0;
            const U = @Int(.unsigned, info.bits);
            break :blk @as(u64, @as(U, @bitCast(val)));
        },
        .@"enum" => |info| blk: {
            const backing = info.tag_type;
            const int_info = @typeInfo(backing).int;
            if (int_info.bits == 0) break :blk 0;
            const U = @Int(.unsigned, int_info.bits);
            break :blk @as(u64, @as(U, @bitCast(@as(backing, @backingInt(val)))));
        },
        .float => normalizedFloatEqualityBits(T, val),
        .pointer => @intFromPtr(val),
        else => unreachable,
    };
}

fn directScalarToHashU64(comptime T: type, val: T) u64 {
    return switch (@typeInfo(T)) {
        .float => directFloatEqualityBits(T, val),
        else => scalarToHashU64(T, val),
    };
}

fn decodeFlatPayload(comptime T: type, raw: u64) T {
    return switch (@typeInfo(T)) {
        .void => {},
        .bool => raw != 0,
        .int => |info| blk: {
            if (info.bits == 0) break :blk 0;
            const U = @Int(.unsigned, info.bits);
            break :blk @as(T, @bitCast(@as(U, @truncate(raw))));
        },
        .@"enum" => |info| @fromBackingInt(decodeFlatPayload(info.tag_type, raw)),
        .float => |info| blk: {
            const U = @Int(.unsigned, info.bits);
            break :blk @as(T, @bitCast(@as(U, @truncate(raw))));
        },
        .pointer => @ptrFromInt(@as(usize, @truncate(raw))),
        else => unreachable,
    };
}

fn validateFlatPayload(comptime T: type, raw: u64) bool {
    return switch (@typeInfo(T)) {
        .void => raw == 0,
        .bool => raw <= 1,
        .int => |info| if (info.bits >= 64) true else (raw >> @intCast(info.bits)) == 0,
        .@"enum" => |info| blk: {
            const backing = info.tag_type;
            const b_bits = @typeInfo(backing).int.bits;
            if (b_bits < 64 and (raw >> @intCast(b_bits)) != 0) break :blk false;
            const decoded_int = decodeFlatPayload(backing, raw);
            if (info.mode == .nonexhaustive) break :blk true;
            inline for (info.field_values) |v| {
                if (decoded_int == @as(backing, v)) break :blk true;
            }
            break :blk false;
        },
        .float => |info| blk: {
            if (info.bits < 64 and (raw >> @intCast(info.bits)) != 0) break :blk false;
            break :blk !isNonCanonicalFloatNan(T, decodeFlatPayload(T, raw));
        },
        .pointer => |info| blk: {
            if (@bitSizeOf(usize) < 64 and (raw >> @intCast(@bitSizeOf(usize))) != 0) break :blk false;
            if (!info.attrs.@"allowzero" and raw == 0) break :blk false;
            const ptr_align: usize = info.attrs.@"align" orelse switch (@typeInfo(info.child)) {
                .@"opaque", .void, .noreturn => 1,
                else => @alignOf(info.child),
            };
            if (ptr_align > 1 and (raw & (ptr_align - 1)) != 0) break :blk false;
            break :blk true;
        },
        else => false,
    };
}

fn TaggedUnionValue(comptime Spec: type) type {
    @setEvalBranchQuota(16_384);
    const union_info = switch (@typeInfo(Spec)) {
        .@"union" => |info| info,
        else => @compileError(std.fmt.comptimePrint(
            "hyper_value.Value({s}, .{{ .encoding = .tagged_union }}): requires a tagged union(enum) Spec",
            .{@typeName(Spec)},
        )),
    };
    if (union_info.tag_type == null) {
        @compileError(std.fmt.comptimePrint(
            "hyper_value.Value({s}, .{{ .encoding = .tagged_union }}): requires a tagged union(enum) Spec",
            .{@typeName(Spec)},
        ));
    }
    if (union_info.field_names.len == 0) {
        @compileError(std.fmt.comptimePrint(
            "hyper_value.Value({s}, .{{ .encoding = .tagged_union }}): Spec must declare at least one variant",
            .{@typeName(Spec)},
        ));
    }
    inline for (union_info.field_names, union_info.field_types) |fname, FT| {
        if (rejectTaggedUnionPayloadType(FT)) |msg| {
            @compileError(std.fmt.comptimePrint(
                "hyper_value.Value({s}, .{{ .encoding = .tagged_union }}): variant '{s}' {s}",
                .{ @typeName(Spec), fname, msg },
            ));
        }
    }

    const SpecTag = std.meta.Tag(Spec);
    const field_count = union_info.field_names.len;
    const all_one_shot_scalars = blk: {
        if (@bitSizeOf(SpecTag) > 64) break :blk false;
        for (union_info.field_types) |FT| {
            if (!isOneShotHashScalar(FT)) break :blk false;
        }
        break :blk true;
    };
    const float_scan = blk: {
        var f_count: usize = 0;
        var f_idx: ?usize = null;
        var f_bits: u16 = 0;
        for (union_info.field_types, 0..) |FT, idx| {
            switch (@typeInfo(FT)) {
                .float => |info| {
                    f_count += 1;
                    f_idx = idx;
                    f_bits = info.bits;
                },
                else => {},
            }
        }
        break :blk .{ .count = f_count, .idx = f_idx, .bits = f_bits };
    };
    const FlatStorage = extern struct {
        payload: u64,
        tag: u64,
    };
    const use_flat_storage = all_one_shot_scalars and float_scan.count <= 1 and
        @sizeOf(FlatStorage) <= @sizeOf(Spec) and @alignOf(FlatStorage) <= @alignOf(Spec);
    const flat_tags_identity: bool = blk: {
        for (union_info.field_names, 0..) |name, idx| {
            if (@as(comptime_int, @backingInt(@field(SpecTag, name))) != @as(comptime_int, idx)) break :blk false;
        }
        break :blk true;
    };
    const flat_tag_table: [field_count]SpecTag = blk: {
        var res: [field_count]SpecTag = undefined;
        for (union_info.field_names, 0..) |name, idx| {
            res[idx] = @field(SpecTag, name);
        }
        break :blk res;
    };

    return if (use_flat_storage) struct {
        const Self = @This();

        /// Active representation backend for this instantiated type.
        pub const encoding: Encoding = .tagged_union;
        pub const Tag = SpecTag;
        pub const View = Spec;

        /// `std.HashMap` context wiring SameValueZero `eql()` and `hash()`.
        pub const HashContext = ValueHashContext(Self);

        /// Internal opaque flat storage; use `init()`, `view()`, `as()`, and `tag()` rather than accessing `flat` directly.
        flat: FlatStorage,

        inline fn indexToTag(idx: u64) SpecTag {
            if (comptime flat_tags_identity) {
                return @fromBackingInt(@intCast(idx));
            }
            return flat_tag_table[@intCast(idx)];
        }

        /// Construct a value from any `Spec` variant, canonicalizing direct float NaN payloads.
        pub inline fn init(spec: Spec) Self {
            switch (spec) {
                inline else => |payload_val, tag_val| {
                    const idx = comptime specFieldIndex(Spec, tag_val);
                    const FT = @TypeOf(payload_val);
                    const raw_p: u64 = if (comptime @typeInfo(FT) == .float)
                        @as(@Int(.unsigned, @typeInfo(FT).float.bits), @bitCast(canonicalizeFloat(FT, payload_val)))
                    else
                        scalarToHashU64(FT, payload_val);
                    return .{ .flat = .{ .payload = raw_p, .tag = idx } };
                },
            }
        }

        /// Validate tag range, payload padding/enum/pointer constraints, and canonical float NaNs.
        pub fn validate(self: Self) bool {
            if (self.flat.tag >= field_count) return false;
            inline for (0..field_count) |idx| {
                if (self.flat.tag == idx) {
                    return validateFlatPayload(union_info.field_types[idx], self.flat.payload);
                }
            }
            unreachable;
        }

        /// Return `true` when `self` holds variant `t`.
        pub inline fn is(self: Self, comptime t: SpecTag) bool {
            return self.flat.tag == comptime specFieldIndex(Spec, t);
        }

        /// Return the active variant tag. Panics in `Debug`/`ReleaseSafe` and traps in `ReleaseFast`/`ReleaseSmall` if internal storage holds an invalid tag.
        pub inline fn tag(self: Self) SpecTag {
            if (self.flat.tag >= field_count) {
                coldInvalidTag("hyper_value.Value.tag: invalid tag");
            }
            return indexToTag(self.flat.tag);
        }

        /// Extract the validated payload for variant `t`, or `null` if `self` holds another variant or fails payload validation.
        pub inline fn as(self: Self, comptime t: SpecTag) ?union_info.field_types[specFieldIndex(Spec, t)] {
            const idx = comptime specFieldIndex(Spec, t);
            if (self.flat.tag != idx) return null;
            const FT = union_info.field_types[idx];
            if (!validateFlatPayload(FT, self.flat.payload)) return null;
            return decodeFlatPayload(FT, self.flat.payload);
        }

        /// Safely decode `self` into `Spec`, returning `null` if tag or payload invariants fail.
        pub inline fn tryView(self: Self) ?Spec {
            if (!self.validate()) return null;
            return self.decodeViewUnchecked();
        }

        inline fn decodeViewUnchecked(self: Self) Spec {
            const p = self.flat.payload;
            if (comptime field_count == 1) {
                return @unionInit(Spec, union_info.field_names[0], decodeFlatPayload(union_info.field_types[0], p));
            }
            const raw_tag = self.flat.tag;
            if (raw_tag >= field_count) unreachable;
            const TagIdx = std.math.IntFittingRange(0, field_count - 1);
            return switch (@as(TagIdx, @intCast(raw_tag))) {
                inline 0...(field_count - 2) => |idx| @unionInit(Spec, union_info.field_names[idx], decodeFlatPayload(union_info.field_types[idx], p)),
                else => @unionInit(Spec, union_info.field_names[field_count - 1], decodeFlatPayload(union_info.field_types[field_count - 1], p)),
            };
        }

        /// Decode `self` into `Spec` for exhaustive switching. Asserts validity in `Debug`/`ReleaseSafe`; use `tryView()` for untrusted inputs.
        pub inline fn view(self: Self) Spec {
            std.debug.assert(self.validate());
            return self.decodeViewUnchecked();
        }

        /// Branch-free SameValueZero equality (`+0.0 == -0.0`, `NaN == NaN`, distinct variants always `false`).
        pub inline fn eql(a: Self, b: Self) bool {
            const ap = a.flat.payload;
            const bp = b.flat.payload;
            const at = a.flat.tag;
            const bt = b.flat.tag;
            const same = (ap ^ bp) | (at ^ bt);
            if (comptime float_scan.idx) |f_idx| {
                const neg: u64 = @as(u64, 1) << @intCast(float_scan.bits - 1);
                const zpair = ((ap | bp) ^ neg) | (at ^ f_idx) | (bt ^ f_idx);
                return (@intFromBool(same == 0) | @intFromBool(zpair == 0)) != 0;
            }
            return same == 0;
        }

        /// Endian-independent two-round Wyhash-style mix within `.tagged_union` that matches `eql()`.
        pub inline fn hash(self: Self) u64 {
            const payload = if (comptime float_scan.idx) |f_idx| blk: {
                const neg_z = @as(u64, @intFromBool(self.flat.tag == f_idx)) << @intCast(float_scan.bits - 1);
                break :blk if (self.flat.payload == neg_z) 0 else self.flat.payload;
            } else self.flat.payload;
            const h1 = wyhashMixWords(
                payload ^ 0xa076_1d64_78bd_642f,
                (self.flat.tag << 1) ^ 0xe703_7ed1_a0b4_28db,
            );
            return wyhashMixWords(h1 ^ self.flat.tag ^ 0x8ebc_6af0_9c88_c6e3, 0x5899_65cc_7537_4cc3);
        }
    } else struct {
        const Self = @This();

        /// Active representation backend for this instantiated type.
        pub const encoding: Encoding = .tagged_union;
        pub const Tag = SpecTag;
        pub const View = Spec;

        /// `std.HashMap` context wiring SameValueZero `eql()` and `hash()`.
        pub const HashContext = ValueHashContext(Self);

        /// Internal opaque storage; use `init()`, `view()`, `as()`, and `tag()` rather than accessing `value` directly.
        value: Spec,

        /// Construct a value from any `Spec` variant, canonicalizing direct float NaN payloads.
        pub inline fn init(spec: Spec) Self {
            switch (spec) {
                inline else => |payload_val, tag_val| {
                    const FT = @TypeOf(payload_val);
                    if (comptime @typeInfo(FT) == .float) {
                        return .{ .value = @unionInit(Spec, @tagName(tag_val), canonicalizeFloat(FT, payload_val)) };
                    }
                    return .{ .value = spec };
                },
            }
        }

        /// Validate whether a constructed native value satisfies representation invariants (direct float NaNs are canonical).
        pub fn validate(self: Self) bool {
            switch (self.value) {
                inline else => |payload_val| {
                    const FT = @TypeOf(payload_val);
                    if (comptime @typeInfo(FT) == .float) {
                        return !isNonCanonicalFloatNan(FT, payload_val);
                    }
                    return true;
                },
            }
        }

        /// Return true if `self` holds variant `t`.
        pub inline fn is(self: Self, comptime t: SpecTag) bool {
            return std.meta.activeTag(self.value) == t;
        }

        /// Return the active variant tag of `self`.
        pub inline fn tag(self: Self) SpecTag {
            return std.meta.activeTag(self.value);
        }

        /// Extract the validated payload for variant `t`, or `null` if `self` holds another variant or a non-canonical direct float NaN.
        pub inline fn as(self: Self, comptime t: SpecTag) ?union_info.field_types[specFieldIndex(Spec, t)] {
            if (!self.is(t)) return null;
            const val = @field(self.value, @tagName(t));
            const FT = @TypeOf(val);
            if (comptime @typeInfo(FT) == .float) {
                if (isNonCanonicalFloatNan(FT, val)) return null;
            }
            return val;
        }

        /// Decode `self` into `Spec`, returning `null` if a direct float variant holds a non-canonical NaN.
        pub inline fn tryView(self: Self) ?Spec {
            if (!self.validate()) return null;
            return self.value;
        }

        /// Decode `self` into `Spec` for exhaustive switching. Assumes a validly typed `Spec` whose direct float NaNs are canonical (`init()` guarantees this); not a raw-byte deserialization boundary.
        pub inline fn view(self: Self) Spec {
            std.debug.assert(self.validate());
            return self.value;
        }

        /// Container value equality using SameValueZero for floats (`+0.0 == -0.0`, `NaN == NaN`) and recursive structural match for aggregates.
        /// Assumes direct scalar float variants hold canonical NaNs (guaranteed by `init()` and checked by `validate()`).
        pub inline fn eql(a: Self, b: Self) bool {
            const ta = std.meta.activeTag(a.value);
            const tb = std.meta.activeTag(b.value);
            if (ta != tb) return false;
            switch (a.value) {
                inline else => |va, t| {
                    const FT = @TypeOf(va);
                    if (comptime @typeInfo(FT) == .float) {
                        const bits = @typeInfo(FT).float.bits;
                        const U = @Int(.unsigned, bits);
                        const ra: U = @bitCast(va);
                        const rb: U = @bitCast(@field(b.value, @tagName(t)));
                        const neg_zero: U = @as(U, 1) << (bits - 1);
                        return ra == rb or (ra | rb) == neg_zero;
                    }
                    return taggedPayloadEql(FT, va, @field(b.value, @tagName(t)));
                },
            }
        }

        /// Endian-independent Wyhash within `.tagged_union` that matches `eql()`.
        pub inline fn hash(self: Self) u64 {
            const t = std.meta.activeTag(self.value);
            if (comptime all_one_shot_scalars) {
                var words: [2]u64 = .{
                    std.mem.nativeToLittle(u64, scalarToHashU64(@TypeOf(t), t)),
                    0,
                };
                switch (self.value) {
                    inline else => |val| {
                        const FT = @TypeOf(val);
                        if (FT != void) {
                            words[1] = std.mem.nativeToLittle(u64, directScalarToHashU64(FT, val));
                        }
                    },
                }
                return std.hash.Wyhash.hash(0, std.mem.asBytes(&words));
            }
            switch (self.value) {
                inline else => |val| {
                    const FT = @TypeOf(val);
                    if (comptime isOneShotHashScalar(FT) and @bitSizeOf(@TypeOf(t)) <= 64) {
                        const words: [2]u64 = .{
                            std.mem.nativeToLittle(u64, scalarToHashU64(@TypeOf(t), t)),
                            std.mem.nativeToLittle(u64, directScalarToHashU64(FT, val)),
                        };
                        return std.hash.Wyhash.hash(0, std.mem.asBytes(&words));
                    }
                    var hasher = std.hash.Wyhash.init(0);
                    hashTaggedPayload(@TypeOf(t), t, &hasher);
                    hashTaggedPayload(FT, val, &hasher);
                    return hasher.final();
                },
            }
        }
    };
}

/// High-level semantic value container over a `union(enum)` specification with an explicit compile-time `Encoding`.
///
/// Use `.encoding = .nan_box64` when compact 8-byte representation and `fromBits`/`toBits`/`bitEql` are needed and `nan_box64.supports(Spec)` is true.
/// Use `.encoding = .tagged_union` when targeting platforms/policies without 64-bit NaN-boxing or schemas with wide integers, pointers, aggregates, >8 variants, or multiple floats.
pub fn Value(comptime Spec: type, comptime options: ValueOptions) type {
    return switch (options.encoding) {
        .nan_box64 => NanBox64Value(Spec),
        .tagged_union => TaggedUnionValue(Spec),
    };
}
