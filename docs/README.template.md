{{GENERATED_HEADER}}

# hyper_value

A small Zig (`{{MIN_ZIG_VERSION}}+`) library for storing dynamic values in 8 bytes when your types fit in IEEE-754 Quiet-NaN space (`.nan_box64`), or falling back to a normal Zig `union(enum)` (`.tagged_union`). It also ships a low-level 64-bit `Word(TagType, options)` for fixed C ABIs. No allocator, no `libc`, and no language-specific types.

## Why encoding is explicit

There is no `.auto` option or hidden default on `ValueOptions.encoding`. You pick `.nan_box64` or `.tagged_union` at compile time, and both expose the same `init`, `is`, `tag`, `as`, `view`, `eql`, `hash`, and `HashContext` API. That way, adding a 9th variant or a pointer to a schema cannot quietly double your struct size from 8 bytes to 16 bytes.

If you want 8-byte packing whenever a schema fits and `.tagged_union` otherwise, call `hyper_value.preferredEncoding(Spec)` explicitly. You can wrap it once in your own project to avoid repeating it:

```zig
pub fn Value(comptime Spec: type) type {
    return hyper_value.Value(Spec, .{
        .encoding = hyper_value.preferredEncoding(Spec),
    });
}
```

In `.nan_box64`, up to 8 non-float variants sit in the negative Quiet-NaN range `0xFFF8..0xFFFF`, while `f64` values live below `TAG_BASE`:

{{BIT_LAYOUT}}

- Float entry points (`Value(.nan_box64).init`, `Value(.tagged_union).init` on direct float fields, and `Word.fromF64` / `Word.asF64`) normalize every NaN to `CANONICAL_NAN` so arbitrary NaN arithmetic cannot forge a `0xFFF8..0xFFFF` tag. `fromBits()` checks that raw `0xFFF8..0xFFFF` inputs match a declared tag and valid payload bits.
- `-0.0` is below `TAG_BASE`, so it stays an unboxed `f64`.
- `eql()` follows SameValueZero rules (`+0.0 == -0.0`, `NaN == NaN`, different variants are never equal). Always pass `V.HashContext` to `std.HashMap` instead of using `std.AutoHashMap`, because `std.AutoHashMap` compares raw fields instead of calling `V.eql()` and `V.hash()`.

## Benchmarks

Numbers are in `ns/op` (lower is better), built with Zig `0.17.0` (`-OReleaseFast`). C libraries were imported via `zig translate-c -DNDEBUG -OReleaseFast` and run inside the same harness.

Test machines:
- **ARM64**: Apple M6 (12 cores), 16 GiB RAM, macOS 27.2.1 (Darwin 27.2.0 `arm64`)
- **x86_64**: Intel Core i7-11700 @ 2.50GHz (8C/16T, max 4.90 GHz), 32 GiB RAM, Arch Linux (Linux 6.18.13-arch1-1 `x86_64`)

| Workload | Machine | `hv(.nan_box64)` | `hv(.tagged_union)` | `QuickJS-NG` (8B / 16B) | `nanbox` (8B) | `Wren` (8B) |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Mixed array scan (`f64`, `i32`, `bool`, `nil`) | ARM64 | **0.650** | 0.706 | 0.781 / 0.791 | 0.814 | — |
| Mixed array scan (`f64`, `i32`, `bool`, `nil`) | x86_64 | **0.906** | 1.308 | 1.054 / 1.189 | 1.093 | — |
| Random 4K dispatch (`f64`, `i32`, `bool`, `nil`) | ARM64 | **1.439** | 1.505 | 2.663 / 2.561 | 1.500 | — |
| Random 4K dispatch (`f64`, `i32`, `bool`, `nil`) | x86_64 | **5.878** | 6.413 | 6.544 / 6.384 | 5.998 | — |
| Float + bool + nil array | ARM64 | 0.812 | 0.853 | 0.801 / 0.824 | 0.838 | **0.764** |
| Float + bool + nil array | x86_64 | 0.864 | 1.114 | 1.066 / 1.061 | 0.884 | **0.857** |
| Object array (50% deref) | ARM64 | 0.684 (`u48`) | 0.663 (`*Obj`) | — / **0.602** (`*Obj`) | 0.993 (`*Obj`) | — |
| Object array (50% deref) | x86_64 | 1.513 (`u48`) | 1.385 (`*Obj`) | — / 1.552 (`*Obj`) | **1.371** (`*Obj`) | — |
| Object 4K dispatch (50% deref) | ARM64 | 3.680 (`u48`) | 3.859 (`*Obj`) | — / 3.800 (`*Obj`) | 3.808 (`*Obj`) | **3.558** (`*Obj`) |
| Object 4K dispatch (50% deref) | x86_64 | **4.960** (`u48`) | 6.844 (`*Obj`) | — / 6.620 (`*Obj`) | 6.709 (`*Obj`) | 6.336 (`*Obj`) |
| Wide `Vec2` (alloc + 4 passes + free) | ARM64 | — | **1.083** (24B) | — / 1.797 | 1.951 | — |
| Wide `Vec2` (4 passes only) | x86_64 | — | 0.948 (24B) | — / **0.895** | 0.921 | — |

- **Memory**: `.nan_box64` is fixed at **8 bytes** (half of 16-byte tagged values; `9.3 MiB` vs `17.3 MiB` in the object array test).
- **Trade-offs**: In the float-only array test, Wren is slightly faster because it skips NaN canonicalization. In pre-allocated wide-struct passes on x86_64 (D2), a 24B inline layout moves more bytes than an 8B/16B value pointing into a contiguous slab, though inline avoids heap allocation overhead (D1).
- **Compiled size** (`src/check_core.zig`, `-fstrip`): `wasm32-freestanding` **3.7 KB** (`.wasm`), `aarch64-macos` **4.6 KB** (`ReleaseFast`) / **6.0 KB** (`ReleaseSmall`, `__DATA = 0 B`, only `_memcpy`), `x86_64-linux-musl` **5.4 KB**.

Full results (including Suite A1, B2, C/D pairs, internal `zig build bench`, and fairness notes) are in [`docs/benchmarks.md`](docs/benchmarks.md).

## Install

{{INSTALL_STEPS}}

## Choosing an encoding

{{EXAMPLE_SCHEMA_BASIC}}

`Value(.nan_box64)` also allows schemas with zero `f64` variants (`1..8` non-float variants). In that mode, `fromBits()` and `validate()` reject every bit pattern below `TAG_BASE`. For runtimes like Lua that want inline 48-bit integers:

{{EXAMPLE_LUA_RUNTIME}}

When a `Spec` does not fit in `.nan_box64`, or when a build explicitly prefers a native layout, use `.encoding = .tagged_union`:

{{EXAMPLE_TAGGED_UNION}}

To pack into 8 bytes whenever `Spec` fits and fall back to `.tagged_union` otherwise, pass `hyper_value.preferredEncoding(Spec)`:

{{EXAMPLE_PREFERRED_ENCODING}}

## Low-level `Word(TagType, options)` (for fixed C ABIs)

Use `Word` when you need exact `0xFFF8..0xFFFF` prefixes across C headers, or when you want to reserve `raw == 0` as an empty sentinel via `WordOptions.positive_zero`:

{{EXAMPLE_WORD_SENTINEL}}

If `WordOptions.positive_zero` is set, `fromF64(0.0).isF64()` is `false` because `+0.0` is stored under that tag and payload; check `.classify()` or `.tag()` before reading an `f64`. With the default `null`, `+0.0` stays an unboxed `f64` (`raw == 0`), and `empty()`, `isEmpty()`, and `isPresent()` do not compile.

## Supported `Value(Spec, options)` payloads

{{PAYLOAD_RULES_TABLE}}

## What this library leaves out

{{DESIGN_EXCLUSIONS}}

## API Reference

Top-level exports in `hyper_value`:

{{TOP_LEVEL_LIST}}

Constants and checks in `hyper_value.nan_box64`:

{{NAN_BOX64_TABLE}}

Compile-time options (`ValueOptions`, `Encoding`, `WordOptions`):

{{OPTIONS_TABLE}}

Methods and types shared by both `.nan_box64` and `.tagged_union`:

{{VALUE_COMMON_API_TABLE}}

Bit-level helpers declared only when `Value.encoding == .nan_box64`:

{{VALUE_NAN_BOX64_ONLY_TABLE}}

Methods, constants, and types on `Word(TagType, options)`:

{{WORD_API_TABLE}}

## Development

Everything runs through Zig steps in `build.zig`. `README.md` is generated from `docs/README.template.md`, `tools/docgen.zig`, and `examples/*.zig` (`zig build docs` / `zig build check-docs`). `zig build test` covers both encodings unless you filter with `-Dencoding=`.

{{CLI_COMMANDS}}

## License

MIT
