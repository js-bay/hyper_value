const std = @import("std");
const hyper_value = @import("hyper_value");
const build_meta = @import("build_meta");

const nb = hyper_value.nan_box64;

const SampleTag = enum(u3) {
    a = 0,
    b = 1,
};

const SampleSpec = union(enum) {
    float: f64,
    int32: i32,
    flag: bool,
    nil,
};

const SampleBoxed = hyper_value.Value(SampleSpec, .{ .encoding = .nan_box64 });
const SampleNative = hyper_value.Value(SampleSpec, .{ .encoding = .tagged_union });

const SampleWord = hyper_value.Word(SampleTag, .{
    .positive_zero = .{ .tag = .a, .payload = 0 },
});

const DocRow = struct {
    name: []const u8,
    signature: []const u8,
    summary: []const u8,
};

const top_level_docs = [_]DocRow{
    .{ .name = "nan_box64", .signature = "struct", .summary = "Bit masks, NaN helpers, and `Spec` checks for `.nan_box64`" },
    .{ .name = "WordOptions", .signature = "fn (comptime TagType: type) type", .summary = "Options for `Word` (optional `+0.0` redirect so `raw == 0` can mean empty)" },
    .{ .name = "Word", .signature = "fn (comptime TagType: type, comptime options: WordOptions(TagType)) type", .summary = "Low-level `packed struct(u64)` with fixed `0xFFF8..0xFFFF` tag prefixes" },
    .{ .name = "Encoding", .signature = "enum", .summary = "Storage backend choice: `.nan_box64` or `.tagged_union` (no `.auto`)" },
    .{ .name = "ValueOptions", .signature = "struct", .summary = "Required compile-time options for `Value(Spec, options)` (`encoding` has no default)" },
    .{ .name = "Value", .signature = "fn (comptime Spec: type, comptime options: ValueOptions) type", .summary = "Typed value wrapper over `Spec` using the chosen encoding" },
    .{ .name = "preferredEncoding", .signature = "fn (comptime Spec: type) Encoding", .summary = "Returns `.nan_box64` if `Spec` fits, otherwise `.tagged_union`" },
};

const nan_box64_docs = [_]DocRow{
    .{ .name = "TAG_BASE", .signature = "u64", .summary = "First boxed prefix (values below are unboxed `f64`)" },
    .{ .name = "TAG_MASK", .signature = "u64", .summary = "Upper 16-bit prefix mask" },
    .{ .name = "PAYLOAD_MASK", .signature = "u64", .summary = "Low 48-bit payload mask" },
    .{ .name = "EXPONENT_MASK", .signature = "u64", .summary = "IEEE-754 11-bit exponent mask" },
    .{ .name = "MANTISSA_MASK", .signature = "u64", .summary = "IEEE-754 52-bit mantissa mask" },
    .{ .name = "CANONICAL_NAN", .signature = "u64", .summary = "Canonical positive quiet NaN stored for all incoming NaNs" },
    .{ .name = "NEGATIVE_ZERO", .signature = "u64", .summary = "IEEE-754 `-0.0` bit pattern" },
    .{ .name = "PayloadReject", .signature = "enum", .summary = "Why a payload field type cannot fit in `.nan_box64`" },
    .{ .name = "RejectReason", .signature = "union(enum)", .summary = "Why a `Spec` cannot use `.nan_box64` (`formatComptime()` formats errors)" },
    .{ .name = "isNanBits", .signature = "fn (bits: u64) bool", .summary = "True if raw `f64` bits encode any quiet or signaling NaN" },
    .{ .name = "rejectReason", .signature = "fn (comptime Spec: type) ?RejectReason", .summary = "Checks if `Spec` fits `.nan_box64` (ignores target pointer width)" },
    .{ .name = "supports", .signature = "fn (comptime Spec: type) bool", .summary = "True when `Spec` fits `.nan_box64`" },
};

const value_common_api_docs = [_]DocRow{
    .{ .name = "encoding", .signature = "Encoding", .summary = "Active backend (`.nan_box64` or `.tagged_union`)" },
    .{ .name = "Tag", .signature = "type", .summary = "`std.meta.Tag(Spec)` enum" },
    .{ .name = "View", .signature = "type", .summary = "Your `Spec` `union(enum)` type" },
    .{ .name = "HashContext", .signature = "struct", .summary = "`std.HashMap` context using `eql()` and `hash()` (needed for NaN and `-0.0` keys)" },
    .{ .name = "init", .signature = "fn (spec: Spec) Self", .summary = "Wrap a `Spec` value, normalizing direct float NaNs" },
    .{ .name = "is", .signature = "fn (self: Self, comptime t: Tag) bool", .summary = "True when `self` holds variant `t`" },
    .{ .name = "tag", .signature = "fn (self: Self) Tag", .summary = "Active tag (`.nan_box64` and flat `.tagged_union` panic in `Debug`/`ReleaseSafe` and trap in `ReleaseFast`/`ReleaseSmall` on invalid storage)" },
    .{ .name = "as", .signature = "fn (self: Self, comptime t: Tag) ?Payload", .summary = "Payload for variant `t`, or `null` if the tag differs or validation fails" },
    .{ .name = "validate", .signature = "fn (self: Self) bool", .summary = "Checks validity (`.nan_box64`: full raw bits; flat `.tagged_union`: tag, padding/enum/pointer, NaNs; aggregate `.tagged_union`: direct float NaNs on an already-typed `Spec`, not raw bytes)" },
    .{ .name = "tryView", .signature = "fn (self: Self) ?Spec", .summary = "Returns `Spec`, or `null` if `validate()` fails (use `fromBits()` for raw bytes)" },
    .{ .name = "view", .signature = "fn (self: Self) Spec", .summary = "Returns `Spec` for `switch` (asserts `validate()` in `Debug`/`ReleaseSafe`)" },
    .{ .name = "eql", .signature = "fn (a: Self, b: Self) bool", .summary = "SameValueZero equality (`+0.0 == -0.0`, `NaN == NaN`, different variants are `false`)" },
    .{ .name = "hash", .signature = "fn (self: Self) u64", .summary = "Endian-independent hash matching `eql()` (2-round Wyhash-style mix for scalars, Wyhash for aggregates)" },
};

const value_nan_box64_only_docs = [_]DocRow{
    .{ .name = "fromBits", .signature = "fn (raw: u64) ?Self", .summary = "Validates arbitrary `u64` bits against `Spec` and returns `null` if invalid" },
    .{ .name = "toBits", .signature = "fn (self: Self) u64", .summary = "Raw 64-bit value for FFI or serialization" },
    .{ .name = "bitEql", .signature = "fn (a: Self, b: Self) bool", .summary = "Exact 64-bit equality (`+0.0 != -0.0`, canonical `NaN == NaN`)" },
};

const word_api_docs = [_]DocRow{
    .{ .name = "Tag", .signature = "type", .summary = "Caller-supplied 3-bit exhaustive `TagType` enum" },
    .{ .name = "has_empty_sentinel", .signature = "bool", .summary = "`true` when `WordOptions.positive_zero != null`" },
    .{ .name = "positive_zero_bits", .signature = "?u64", .summary = "Encoded 64-bit word used for `+0.0`, or `null` when `positive_zero` is disabled" },
    .{ .name = "Kind", .signature = "union(enum)", .summary = "Classification union: `.f64: f64`, `.tagged: Tag`, `.invalid` (plus `.empty` when `positive_zero != null`)" },
    .{ .name = "prefix", .signature = "fn (comptime t: Tag) u64", .summary = "Upper 16-bit prefix (`0xFFF8..0xFFFF` shifted into `[63:48]`) for tag `t`" },
    .{ .name = "fromU48", .signature = "fn (comptime t: Tag, value: u48) Self", .summary = "Box a 48-bit unsigned payload under tag `t`" },
    .{ .name = "fromU32", .signature = "fn (comptime t: Tag, value: u32) Self", .summary = "Box a 32-bit unsigned payload with upper 16 payload bits zeroed" },
    .{ .name = "fromI32", .signature = "fn (comptime t: Tag, value: i32) Self", .summary = "Box a signed `i32` payload (zero-extended into 48 bits)" },
    .{ .name = "fromPayload", .signature = "fn (comptime t: Tag, comptime T: type, value: T) Self", .summary = "Box a typed payload (`void`, `bool`, `<=48b` int/enum/packed struct) under tag `t`" },
    .{ .name = "fromF64", .signature = "fn (f: f64) Self", .summary = "Encode an `f64`, canonicalizing NaNs via integer bit inspection (never touches `FE_INVALID`) and optionally redirecting `+0.0`" },
    .{ .name = "isF64", .signature = "fn (self: Self) bool", .summary = "`true` when `self` holds an unboxed `f64`" },
    .{ .name = "asF64", .signature = "fn (self: Self) f64", .summary = "Decode as `f64`, canonicalizing any non-canonical NaN bits" },
    .{ .name = "is", .signature = "fn (self: Self, comptime t: Tag) bool", .summary = "`true` when bits `63..48` match `prefix(t)` (does not validate payload bits)" },
    .{ .name = "tag", .signature = "fn (self: Self) ?Tag", .summary = "Decode active tag, or `null` for `f64`, empty, or unassigned prefix" },
    .{ .name = "classify", .signature = "fn (self: Self) Kind", .summary = "Losslessly classify bits into `.f64`, `.tagged`, `.invalid` (and `.empty` when configured)" },
    .{ .name = "asU48", .signature = "fn (self: Self) u48", .summary = "Extract raw low 48 payload bits without checking the tag" },
    .{ .name = "asPayload", .signature = "fn (self: Self, comptime t: Tag, comptime T: type) ?T", .summary = "Return decoded `T` when tag is `t` and all payload bits are valid for `T`; otherwise `null`" },
    .{ .name = "empty", .signature = "fn () Self", .summary = "Return the `raw == 0` empty sentinel (requires `positive_zero != null`)" },
    .{ .name = "isEmpty", .signature = "fn (self: Self) bool", .summary = "Check `raw == 0` (requires `positive_zero != null`)" },
    .{ .name = "isPresent", .signature = "fn (self: Self) bool", .summary = "Check `raw != 0` without checking tag or payload bits (requires `positive_zero != null`)" },
};

fn comptimeVerifyDecls(comptime Container: type, comptime rows: []const DocRow, comptime container_label: []const u8) void {
    const info = @typeInfo(Container);
    const decl_names = switch (info) {
        .@"struct" => |s| s.decl_names,
        .@"enum" => |e| e.decl_names,
        else => @compileError("unsupported container type in docgen"),
    };
    if (decl_names.len != rows.len) {
        @compileError(std.fmt.comptimePrint(
            "{s} has {d} pub decls, but docgen lists {d}",
            .{ container_label, decl_names.len, rows.len },
        ));
    }
    for (decl_names) |decl_name| {
        var found = false;
        for (rows) |row| {
            if (std.mem.eql(u8, decl_name, row.name)) {
                found = true;
                break;
            }
        }
        if (!found) {
            @compileError(container_label ++ " declaration missing from docgen: " ++ decl_name);
        }
    }
}

comptime {
    @setEvalBranchQuota(15_000);
    comptimeVerifyDecls(hyper_value, &top_level_docs, "hyper_value");
    comptimeVerifyDecls(nb, &nan_box64_docs, "hyper_value.nan_box64");
    comptimeVerifyDecls(SampleWord, &word_api_docs, "hyper_value.Word");

    // Verify dual-backend Value API parity (both flat and aggregate tagged_union paths) + nan_box64-only transport extension.
    const SampleWideNative = hyper_value.Value(union(enum) { num: f64, pair: struct { x: f64, y: i32 } }, .{ .encoding = .tagged_union });
    comptimeVerifyDecls(SampleNative, &value_common_api_docs, "hyper_value.Value(.tagged_union)");
    comptimeVerifyDecls(SampleWideNative, &value_common_api_docs, "hyper_value.Value(.tagged_union wide)");
    comptimeVerifyDecls(SampleBoxed, &(value_common_api_docs ++ value_nan_box64_only_docs), "hyper_value.Value(.nan_box64)");

    // Enforce critical public signature invariants directly at compile time.
    const vo_info = @typeInfo(hyper_value.ValueOptions).@"struct";
    if (vo_info.field_names.len != 1 or !std.mem.eql(u8, vo_info.field_names[0], "encoding") or vo_info.field_attrs[0].default_value_ptr != null) {
        @compileError("ValueOptions must require encoding with no default");
    }
    if (@typeInfo(@TypeOf(SampleBoxed.tag)).@"fn".return_type.? != SampleBoxed.Tag) {
        @compileError("Value.tag must return non-optional Tag");
    }
    if (@typeInfo(@TypeOf(SampleNative.tag)).@"fn".return_type.? != SampleNative.Tag) {
        @compileError("Value(.tagged_union).tag must return non-optional Tag");
    }
    if (@hasDecl(SampleNative, "fromBits") or @hasDecl(SampleNative, "toBits") or @hasDecl(SampleNative, "bitEql")) {
        @compileError("Value(.tagged_union) must not declare nan_box64 transport methods");
    }
    if (hyper_value.preferredEncoding(SampleSpec) != .nan_box64) {
        @compileError("preferredEncoding must return .nan_box64 for SampleSpec");
    }
    if (hyper_value.preferredEncoding(union(enum) { sz: usize }) != .tagged_union) {
        @compileError("preferredEncoding must return .tagged_union for usize Spec");
    }
}

fn appendHex64(out: *std.ArrayList(u8), gpa: std.mem.Allocator, value: u64) !void {
    var raw: [16]u8 = undefined;
    _ = try std.fmt.bufPrint(&raw, "{X:0>16}", .{value});
    try out.appendSlice(gpa, "0x");
    try out.appendSlice(gpa, raw[0..4]);
    try out.append(gpa, '_');
    try out.appendSlice(gpa, raw[4..8]);
    try out.append(gpa, '_');
    try out.appendSlice(gpa, raw[8..12]);
    try out.append(gpa, '_');
    try out.appendSlice(gpa, raw[12..16]);
}

fn renderBitLayout(gpa: std.mem.Allocator) ![]u8 {
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(gpa);

    try out.appendSlice(gpa, "```text\nUnboxed f64 (raw < ");
    try appendHex64(&out, gpa, nb.TAG_BASE);
    try out.appendSlice(gpa, "):\n  Normal doubles, +/-inf, subnormals, -0.0 (");
    try appendHex64(&out, gpa, nb.NEGATIVE_ZERO);
    try out.appendSlice(gpa, "), and canonical NaN (");
    try appendHex64(&out, gpa, nb.CANONICAL_NAN);
    try out.appendSlice(gpa, ")\n\nBoxed word (0xFFF8..0xFFFF):\n  [63:48]  16-bit prefix = 0xFFF8 + tag (0..7)   (sign=1, exp=0x7FF, quiet bit 51=1)\n  [47:0]   48-bit payload\n```");
    return out.toOwnedSlice(gpa);
}

fn renderInstallSteps(gpa: std.mem.Allocator) ![]u8 {
    return std.fmt.allocPrint(
        gpa,
        \\Fetch the package into `build.zig.zon`:
        \\
        \\```sh
        \\zig fetch --save git+https://github.com/js-bay/hyper_value.git#v{s}
        \\```
        \\
        \\Wire the module in `build.zig`:
        \\
        \\```zig
        \\const {s} = b.dependency("{s}", .{{
        \\    .target = target,
        \\    .optimize = optimize,
        \\}}).module("{s}");
        \\
        \\exe.root_module.addImport("{s}", {s});
        \\```
    ,
        .{
            build_meta.pkg_version,
            build_meta.pkg_name,
            build_meta.pkg_name,
            build_meta.pkg_name,
            build_meta.pkg_name,
            build_meta.pkg_name,
        },
    );
}

fn extractDocSnippet(source: []const u8) ![]const u8 {
    const begin_marker = "// doc:begin\n";
    const end_marker = "\n// doc:end";
    const start = std.mem.indexOf(u8, source, begin_marker) orelse return error.MissingDocBeginMarker;
    const after_begin = start + begin_marker.len;
    const end = std.mem.indexOfPos(u8, source, after_begin, end_marker) orelse return error.MissingDocEndMarker;
    return std.mem.trimEnd(u8, source[after_begin..end], "\n\r ");
}

fn renderExampleFromSource(gpa: std.mem.Allocator, rel_path: []const u8, source: []const u8) ![]u8 {
    const snippet = try extractDocSnippet(source);
    return std.fmt.allocPrint(
        gpa,
        "```zig\n{s}\n```\n\nTested runnable source: [`{s}`]({s})",
        .{ snippet, rel_path, rel_path },
    );
}

fn renderPayloadRulesTable(gpa: std.mem.Allocator) ![]u8 {
    const rule_rows = [_]struct { category: []const u8, nan_box64_status: []const u8, union_status: []const u8 }{
        .{ .category = "`void` / `bool`", .nan_box64_status = "Supported (non-float slots `<= 8`)", .union_status = "Supported (unbounded variants)" },
        .{ .category = "Fixed-width integer (`i8`, `i32`, `u48`, `i48`, ...)", .nan_box64_status = "Supported if `<= 48` bits", .union_status = "Supported (any bit width including `u64`/`i128`)" },
        .{ .category = "Platform integers (`usize`, `isize`, `c_char`, `c_*`)", .nan_box64_status = "Rejected (`nan_box64.supports` is target-independent)", .union_status = "Supported" },
        .{ .category = "`f64` variants", .nan_box64_status = "0 or 1 `f64` variant (NaNs canonicalized)", .union_status = "0 or more `f16`/`f32`/`f64`/`f128` (rejects `f80`)" },
        .{ .category = "Exhaustive `enum`", .nan_box64_status = "Supported if backing integer `<= 48` bits", .union_status = "Supported (any exhaustive or non-exhaustive enum)" },
        .{ .category = "`packed struct`", .nan_box64_status = "Supported if fixed backing integer `<= 48` bits and all fields recursively supported", .union_status = "Supported" },
        .{ .category = "Normal `struct`, `[N]T`, `?T`, nested `union(enum)`", .nan_box64_status = "Rejected", .union_status = "Supported recursively (skips padding, normalized float equality)" },
        .{ .category = "Single-item pointers (`*T`, `?*T`)", .nan_box64_status = "Rejected (avoids truncating TBI/PAC/wide pointers)", .union_status = "Supported (compared/hashed by address identity)" },
        .{ .category = "Slices (`[]T`), multi/C pointers (`[*]T`, `[*c]T`), untagged unions, comptime numbers", .nan_box64_status = "Rejected", .union_status = "Rejected (ambiguous value vs identity equality or unsized)" },
    };

    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "| Payload category | `.nan_box64` | `.tagged_union` |\n| --- | --- | --- |");
    for (rule_rows) |r| {
        const line = try std.fmt.allocPrint(gpa, "\n| {s} | {s} | {s} |", .{ r.category, r.nan_box64_status, r.union_status });
        defer gpa.free(line);
        try out.appendSlice(gpa, line);
    }
    return out.toOwnedSlice(gpa);
}

fn renderDesignExclusions(gpa: std.mem.Allocator) ![]u8 {
    const exclusions = [_]struct { topic: []const u8, reason: []const u8 }{
        .{ .topic = "No `.auto` or silent defaults", .reason = "You pick `.nan_box64` or `.tagged_union` at compile time, so schema changes never silently double your struct size." },
        .{ .topic = "No raw pointers in `.nan_box64`", .reason = "Tagged pointers (ARM64 TBI/PAC) and wide capability pointers do not safely fit in 48 bits; use handle indices or `.tagged_union`." },
        .{ .topic = "No slice payloads", .reason = "`.tagged_union` rejects `[]T` because pointer+length vs deep-bytes equality depends on your app." },
        .{ .topic = "No allocators, I/O, or `libc`", .reason = "Every operation is pure value/bit logic with `link_libc = false`." },
    };

    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(gpa);
    for (exclusions, 0..) |item, i| {
        if (i > 0) try out.append(gpa, '\n');
        const line = try std.fmt.allocPrint(gpa, "- **{s}**: {s}", .{ item.topic, item.reason });
        defer gpa.free(line);
        try out.appendSlice(gpa, line);
    }
    return out.toOwnedSlice(gpa);
}

fn renderTopLevelList(gpa: std.mem.Allocator) ![]u8 {
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(gpa);
    for (top_level_docs, 0..) |row, i| {
        if (i > 0) try out.append(gpa, '\n');
        const line = try std.fmt.allocPrint(gpa, "- `{s}` (`{s}`) — {s}", .{ row.name, row.signature, row.summary });
        defer gpa.free(line);
        try out.appendSlice(gpa, line);
    }
    return out.toOwnedSlice(gpa);
}

fn renderNanBox64Table(gpa: std.mem.Allocator) ![]u8 {
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "| Symbol | Type / Signature | Value / Role |\n| --- | --- | --- |");

    inline for (nan_box64_docs) |row| {
        try out.append(gpa, '\n');
        const decl_val = @field(nb, row.name);
        if (@TypeOf(decl_val) == u64) {
            try out.appendSlice(gpa, "| `");
            try out.appendSlice(gpa, row.name);
            try out.appendSlice(gpa, "` | `u64` | `");
            try appendHex64(&out, gpa, decl_val);
            try out.appendSlice(gpa, "` — ");
            try out.appendSlice(gpa, row.summary);
            try out.appendSlice(gpa, " |");
        } else {
            const line = try std.fmt.allocPrint(gpa, "| `{s}` | `{s}` | {s} |", .{ row.name, row.signature, row.summary });
            defer gpa.free(line);
            try out.appendSlice(gpa, line);
        }
    }
    return out.toOwnedSlice(gpa);
}

fn renderOptionsTable(gpa: std.mem.Allocator) ![]u8 {
    const value_opt_info = @typeInfo(hyper_value.ValueOptions).@"struct";
    const enc_info = @typeInfo(hyper_value.Encoding).@"enum";
    const word_opt_info = @typeInfo(hyper_value.WordOptions(SampleTag)).@"struct";

    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "| Type | Field / Variants | Default / Details |\n| --- | --- | --- |");

    inline for (value_opt_info.field_names, value_opt_info.field_types, 0..) |fname, FT, idx| {
        const default_desc = if (value_opt_info.field_attrs[idx].defaultValue(FT)) |d|
            @tagName(d)
        else
            "**required** (no default)";
        const line = try std.fmt.allocPrint(
            gpa,
            "\n| `ValueOptions` | `{s}: Encoding` | {s} — explicit compile-time encoding choice |",
            .{ fname, default_desc },
        );
        defer gpa.free(line);
        try out.appendSlice(gpa, line);
    }

    try out.appendSlice(gpa, "\n| `Encoding` | ");
    inline for (enc_info.field_names, 0..) |ename, i| {
        if (i > 0) try out.appendSlice(gpa, ", ");
        try out.append(gpa, '`');
        try out.append(gpa, '.');
        try out.appendSlice(gpa, ename);
        try out.append(gpa, '`');
    }
    try out.appendSlice(gpa, " | `.nan_box64` (`0xFFF8..0xFFFF`) or `.tagged_union` (native `union(enum)` fallback) |");

    inline for (word_opt_info.field_names, word_opt_info.field_types, 0..) |fname, FT, idx| {
        const def_str = if (word_opt_info.field_attrs[idx].defaultValue(FT)) |d|
            (if (d == null) "`null`" else "configured")
        else
            "**required**";
        const line = try std.fmt.allocPrint(
            gpa,
            "\n| `WordOptions(TagType)` | `{s}` (`?struct {{ tag: TagType, payload: u48 = 0 }}`) | {s} — redirects `+0.0` so `raw == 0` stays free for `empty()` |",
            .{ fname, def_str },
        );
        defer gpa.free(line);
        try out.appendSlice(gpa, line);
    }

    return out.toOwnedSlice(gpa);
}

fn renderDocRowsTable(gpa: std.mem.Allocator, rows: []const DocRow) ![]u8 {
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "| Member | Signature / Type | Description |\n| --- | --- | --- |");
    for (rows) |row| {
        const line = try std.fmt.allocPrint(gpa, "\n| `{s}` | `{s}` | {s} |", .{ row.name, row.signature, row.summary });
        defer gpa.free(line);
        try out.appendSlice(gpa, line);
    }
    return out.toOwnedSlice(gpa);
}

fn renderCliCommands(gpa: std.mem.Allocator) ![]u8 {
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(gpa);

    try out.appendSlice(gpa, "```sh\n");
    for (build_meta.build_steps) |entry| {
        const tab = std.mem.indexOfScalar(u8, entry, '\t') orelse continue;
        const cmd = entry[0..tab];
        try out.appendSlice(gpa, cmd);
        try out.append(gpa, '\n');
    }
    try out.appendSlice(gpa, "```\n\n| Command | Purpose |\n| --- | --- |");
    for (build_meta.build_steps) |entry| {
        const tab = std.mem.indexOfScalar(u8, entry, '\t') orelse continue;
        const cmd = entry[0..tab];
        const desc = entry[tab + 1 ..];
        const line = try std.fmt.allocPrint(gpa, "\n| `{s}` | {s} |", .{ cmd, desc });
        defer gpa.free(line);
        try out.appendSlice(gpa, line);
    }
    return out.toOwnedSlice(gpa);
}

fn replaceAll(gpa: std.mem.Allocator, haystack: []const u8, needle: []const u8, replacement: []const u8) ![]u8 {
    return std.mem.replaceOwned(u8, gpa, haystack, needle, replacement);
}

fn generateReadme(gpa: std.mem.Allocator, io: std.Io) ![]u8 {
    const cwd = std.Io.Dir.cwd();
    const template = try cwd.readFileAlloc(io, "docs/README.template.md", gpa, .limited(1024 * 1024));
    defer gpa.free(template);

    const ex_schema_src = try cwd.readFileAlloc(io, "examples/schema_basic.zig", gpa, .limited(256 * 1024));
    defer gpa.free(ex_schema_src);
    const ex_lua_src = try cwd.readFileAlloc(io, "examples/lua_runtime.zig", gpa, .limited(256 * 1024));
    defer gpa.free(ex_lua_src);
    const ex_tagged_src = try cwd.readFileAlloc(io, "examples/tagged_union_fallback.zig", gpa, .limited(256 * 1024));
    defer gpa.free(ex_tagged_src);
    const ex_preferred_src = try cwd.readFileAlloc(io, "examples/preferred_encoding.zig", gpa, .limited(256 * 1024));
    defer gpa.free(ex_preferred_src);
    const ex_word_src = try cwd.readFileAlloc(io, "examples/word_sentinel.zig", gpa, .limited(256 * 1024));
    defer gpa.free(ex_word_src);

    const bit_layout = try renderBitLayout(gpa);
    defer gpa.free(bit_layout);
    const install_steps = try renderInstallSteps(gpa);
    defer gpa.free(install_steps);
    const ex_schema = try renderExampleFromSource(gpa, "examples/schema_basic.zig", ex_schema_src);
    defer gpa.free(ex_schema);
    const ex_lua = try renderExampleFromSource(gpa, "examples/lua_runtime.zig", ex_lua_src);
    defer gpa.free(ex_lua);
    const ex_tagged = try renderExampleFromSource(gpa, "examples/tagged_union_fallback.zig", ex_tagged_src);
    defer gpa.free(ex_tagged);
    const ex_preferred = try renderExampleFromSource(gpa, "examples/preferred_encoding.zig", ex_preferred_src);
    defer gpa.free(ex_preferred);
    const ex_word = try renderExampleFromSource(gpa, "examples/word_sentinel.zig", ex_word_src);
    defer gpa.free(ex_word);
    const payload_rules = try renderPayloadRulesTable(gpa);
    defer gpa.free(payload_rules);
    const design_exclusions = try renderDesignExclusions(gpa);
    defer gpa.free(design_exclusions);
    const top_level_list = try renderTopLevelList(gpa);
    defer gpa.free(top_level_list);
    const nb_table = try renderNanBox64Table(gpa);
    defer gpa.free(nb_table);
    const options_table = try renderOptionsTable(gpa);
    defer gpa.free(options_table);
    const value_common_table = try renderDocRowsTable(gpa, &value_common_api_docs);
    defer gpa.free(value_common_table);
    const value_nb_table = try renderDocRowsTable(gpa, &value_nan_box64_only_docs);
    defer gpa.free(value_nb_table);
    const word_table = try renderDocRowsTable(gpa, &word_api_docs);
    defer gpa.free(word_table);
    const cli_commands = try renderCliCommands(gpa);
    defer gpa.free(cli_commands);

    const replacements = [_]struct { key: []const u8, val: []const u8 }{
        .{ .key = "{{GENERATED_HEADER}}", .val = "<!-- Generated by `zig build docs` from docs/README.template.md, src/root.zig, build.zig, build.zig.zon, and examples/*.zig. Do not edit by hand. -->" },
        .{ .key = "{{MIN_ZIG_VERSION}}", .val = build_meta.min_zig_version },
        .{ .key = "{{BIT_LAYOUT}}", .val = bit_layout },
        .{ .key = "{{INSTALL_STEPS}}", .val = install_steps },
        .{ .key = "{{EXAMPLE_SCHEMA_BASIC}}", .val = ex_schema },
        .{ .key = "{{EXAMPLE_LUA_RUNTIME}}", .val = ex_lua },
        .{ .key = "{{EXAMPLE_TAGGED_UNION}}", .val = ex_tagged },
        .{ .key = "{{EXAMPLE_PREFERRED_ENCODING}}", .val = ex_preferred },
        .{ .key = "{{EXAMPLE_WORD_SENTINEL}}", .val = ex_word },
        .{ .key = "{{PAYLOAD_RULES_TABLE}}", .val = payload_rules },
        .{ .key = "{{DESIGN_EXCLUSIONS}}", .val = design_exclusions },
        .{ .key = "{{TOP_LEVEL_LIST}}", .val = top_level_list },
        .{ .key = "{{NAN_BOX64_TABLE}}", .val = nb_table },
        .{ .key = "{{OPTIONS_TABLE}}", .val = options_table },
        .{ .key = "{{VALUE_COMMON_API_TABLE}}", .val = value_common_table },
        .{ .key = "{{VALUE_NAN_BOX64_ONLY_TABLE}}", .val = value_nb_table },
        .{ .key = "{{WORD_API_TABLE}}", .val = word_table },
        .{ .key = "{{CLI_COMMANDS}}", .val = cli_commands },
    };

    var current = try gpa.dupe(u8, template);
    errdefer gpa.free(current);
    for (replacements) |rep| {
        if (std.mem.indexOf(u8, current, rep.key) == null) {
            std.debug.print("docgen error: missing placeholder {s} in docs/README.template.md\n", .{rep.key});
            return error.MissingPlaceholder;
        }
        const next = try replaceAll(gpa, current, rep.key, rep.val);
        gpa.free(current);
        current = next;
    }

    if (std.mem.indexOf(u8, current, "{{") != null) {
        std.debug.print("docgen error: unresolved placeholder remains in generated README.md\n", .{});
        return error.UnresolvedPlaceholder;
    }

    return current;
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);

    var check_only = false;
    for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--check")) {
            check_only = true;
        } else {
            std.debug.print("usage: docgen [--check]\n", .{});
            return error.InvalidArgument;
        }
    }

    const rendered = try generateReadme(gpa, init.io);
    defer gpa.free(rendered);

    const cwd = std.Io.Dir.cwd();
    if (check_only) {
        const existing = cwd.readFileAlloc(init.io, "README.md", gpa, .limited(2 * 1024 * 1024)) catch |err| {
            std.debug.print("docgen --check: failed to read README.md ({s}); run `zig build docs`\n", .{@errorName(err)});
            return err;
        };
        defer gpa.free(existing);
        if (!std.mem.eql(u8, existing, rendered)) {
            std.debug.print("docgen --check: README.md is out of date; run `zig build docs`\n", .{});
            return error.DocsOutOfDate;
        }
        return;
    }

    try cwd.writeFile(init.io, .{ .sub_path = "README.md", .data = rendered });
}

test "docgen extractDocSnippet trims doc markers cleanly" {
    const sample =
        \\// doc:begin
        \\const x = 1;
        \\// doc:end
        \\test "ignored" {}
    ;
    const got = try extractDocSnippet(sample);
    try std.testing.expectEqualStrings("const x = 1;", got);
}
