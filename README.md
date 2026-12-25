# hyper_value

Language-agnostic 64-bit IEEE-754 negative Quiet-NaN boxing core for Zig (`0.17.0+`).

## Design

- **64-bit Negative Quiet-NaN Boxing (`Word`)**: Encodes any IEEE-754 `f64` below `TAG_BASE` (`0xFFF8_0000_0000_0000`) unboxed, and packs up to 8 caller-defined tags (`0..7` in `0xFFF8..0xFFFF`) with 48-bit payloads.
- **No Language Bias**: Does not hardcode JavaScript `undefined`/`null`, `Symbol`/`BigInt`, UTF-8 short strings, or host handle layouts. Each runtime supplies its own `enum` tag set (`0..7`) and interprets its 48-bit payloads.
- **Explicit `+0.0` Policy (`Options`)**:
  - `positive_zero = 0` (default): `+0.0` remains an IEEE-754 double (`raw == 0`), preserving strict float vs integer distinction for runtimes like Lua or Python.
  - `positive_zero = <tagged word>`: normalizes `+0.0` into a caller-chosen tagged word so `raw == 0` stays reserved as an `empty` / invalid-handle sentinel for C ABI bindings.
- **IEEE-754 Safety**: Signaling and negative NaNs are canonicalized to `CANONICAL_NAN` (`0x7FF8_0000_0000_0000`), while `-0.0`, infinities, and subnormals remain distinct from tagged words.
- **Zero Dependencies**: Pure Zig with no `libc` dependency.

## Usage

```zig
const std = @import("std");
const hyper_value = @import("hyper_value");

const Tag = enum(u3) {
    int32 = 0,
    boolean = 1,
    nil = 2,
    object = 3,
};

const Value = hyper_value.Word(Tag, .{});

pub fn example() void {
    const n = Value.fromDouble(0.0);
    const i = Value.boxI32(.int32, 42);
    const obj = Value.box(.object, 0x1234_5678);

    std.debug.assert(n.isDouble());
    std.debug.assert(i.is(.int32) and i.asI32() == 42);
    std.debug.assert(obj.tag().? == .object and obj.payload() == 0x1234_5678);
}
```

## Testing & Benchmarking

```sh
zig build test
zig build bench
zig build test-fmt
```
