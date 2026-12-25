# Benchmarks

These numbers measure `hyper_value` in `-OReleaseFast` on two real machines and compare it against three mature C NaN-boxing / tagged-value libraries (`QuickJS-NG`, `zuiderkwast/nanbox`, and `Wren`). Every C header was imported through `zig translate-c -DNDEBUG -OReleaseFast` so all libraries run inside the same Zig harness with matching loops, memory barriers, and checksum verification.

## Test machines

- **ARM64**: Apple M6 (12 cores), 16 GiB RAM, macOS 27.2.1 (Build 26B131, Darwin 27.2.0 `arm64`)
- **x86_64**: 11th Gen Intel Core i7-11700 @ 2.50GHz (8 cores / 16 threads, max 4.90 GHz), 32 GiB RAM (31 GiB usable), Arch Linux (Linux 6.18.13-arch1-1 `x86_64`)
- **Toolchain**: Zig `0.17.0` (`-OReleaseFast`, C headers imported with `zig translate-c -DNDEBUG -OReleaseFast`)

## What each workload measures

- **Suite A1 (box + unbox)**: 50M alternating `i32` and `f64` round-trips inside a tight loop with `std.mem.doNotOptimizeAway(&boxed)` after boxing and a warmup pass beforehand.
- **Suite A2 (mixed array scan)**: 2M elements (`f64`, `i32`, `bool`, `nil`) scanned and updated 8 times (16.8M ops). Tests memory bandwidth and sequential branch behavior.
- **Suite A3 (random dispatch)**: 20M lookups across 4,096 random slots (`f64`, `i32`, `bool`, `nil`). Fits in L1 cache and isolates tag-decoding and branch-prediction cost.
- **Suite B1 / B2 (float + bool + nil, including Wren)**: Same as A2 / A3, without integers, because Wren only supports doubles, booleans, null, and object pointers in this shape.
- **Suite C1 (object dereference)**: 1M elements (50% objects out of a 32K object pool, 50% scalars) scanned 16 times (16.8M ops) with warmup. Compares `.nan_box64` with `u48` pool indices against 16B `.tagged_union` and C libraries storing raw `*Obj` pointers.
- **Suite C2 (object random dispatch)**: 20M random lookups across 4,096 slots (50% objects, 50% `f64`/`bool`/`nil`), including Wren.
- **Suite D1 / D2 (wide `Vec2` payload)**: 524K elements (50% `Vec2 { x: f64, y: f64 }`, 25% `i32`, 25% `f64`) over 4 passes. `hyper_value` automatically uses 24B inline `.tagged_union` via `preferredEncoding(Spec)`, while the C libraries store heap-allocated `Vec2` pointers. D1 includes allocation, passes, and freeing every node; D2 measures the passes only on pre-allocated data.

## Cross-library comparison (`ns/op`, lower is faster)

### ARM64 (Apple Silicon)

| Suite | `hv(.nan_box64)` | `hv(.tagged_union)` | `QuickJS-NG` (8B) | `QuickJS-NG` (16B) | `nanbox` (8B) | `Wren` (8B) | Notes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| A1 box + unbox (8B group) | 1.094 | — | **0.790** | — | 0.817 | — | Tight loop; 16B group: `hv 1.084` vs `QJS-NG 1.189` |
| A2 array scan (16.8M ops) | **0.650** | 0.706 | 0.781 | 0.791 | 0.814 | — | `8B / 16.0 MiB` vs `16B / 32.0 MiB` |
| A3 random dispatch (20M) | **1.439** | 1.505 | 2.663 | 2.561 | 1.500 | — | `8B / 32.0 KiB` vs `16B / 64.0 KiB` |
| B1 float array (16.8M ops) | 0.812 | 0.853 | 0.801 | 0.824 | 0.838 | **0.764** | Wren skips NaN canonicalization |
| B2 float dispatch (20M) | 1.407 | 1.485 | 1.494 | 1.506 | 1.431 | **1.386** | Effectively tied with Wren |
| C1 object array (16.8M ops) | 0.684 (`u48`) | 0.663 (`*Obj`) | — | **0.602** (`*Obj`) | 0.993 (`*Obj`) | — | `u48`: `9.3 MiB` vs `17.3 MiB` for 16B |
| C2 object dispatch (20M) | 3.680 (`u48`) | 3.859 (`*Obj`) | — | 3.800 (`*Obj`) | 3.808 (`*Obj`) | **3.558** (`*Obj`) | `u48` beats `QJS-NG` and `nanbox` |
| D1 wide `Vec2` (alloc+run+free) | — | **1.083** (24B inline) | — | 1.797 (`12.0 MiB`) | 1.951 (`8.0 MiB`) | — | Inline avoids 262K heap alloc/free calls |
| D2 wide `Vec2` (passes only) | — | 0.587 (24B inline) | — | **0.584** | 0.599 | — | Practically tied |

### x86_64 (Intel Core i7-11700)

| Suite | `hv(.nan_box64)` | `hv(.tagged_union)` | `QuickJS-NG` (8B) | `QuickJS-NG` (16B) | `nanbox` (8B) | `Wren` (8B) | Notes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| A1 box + unbox (8B group) | **1.013** | — | 1.284 | — | 1.303 | — | See A1 16B STLF note below |
| A2 array scan (16.8M ops) | **0.906** | 1.308 | 1.054 | 1.189 | 1.093 | — | `8B / 16.0 MiB` vs `16B / 32.0 MiB` |
| A3 random dispatch (20M) | **5.878** | 6.413 | 6.544 | 6.384 | 5.998 | — | `8B / 32.0 KiB` vs `16B / 64.0 KiB` |
| B1 float array (16.8M ops) | 0.864 | 1.114 | 1.066 | 1.061 | 0.884 | **0.857** | Wren skips NaN canonicalization |
| B2 float dispatch (20M) | **5.287** | 5.894 | 5.884 | 5.906 | 5.459 | 5.725 | `hv(.tagged_union)` also beats `QJS-NG` (16B) |
| C1 object array (16.8M ops) | 1.513 (`u48`) | 1.385 (`*Obj`) | — | 1.552 (`*Obj`) | **1.371** (`*Obj`) | — | `u48`: `9.3 MiB` vs `17.3 MiB` for 16B |
| C2 object dispatch (20M) | **4.960** (`u48`) | 6.844 (`*Obj`) | — | 6.620 (`*Obj`) | 6.709 (`*Obj`) | 6.336 (`*Obj`) | 22–26% faster than all three C libraries |
| D1 wide `Vec2` (alloc+run+free) | — | **2.968** (24B inline) | — | 3.018 (`12.0 MiB`) | 3.384 (`8.0 MiB`) | — | Inline avoids heap overhead |
| D2 wide `Vec2` (passes only) | — | 0.948 (24B inline) | — | **0.895** | 0.921 | — | 24B inline touches more memory bandwidth |

## Built-in `zig build bench` (internal suite)

| Workload | Size / Peak Heap | ARM64 | x86_64 |
| --- | --- | ---: | ---: |
| `Word`: `fromI32 + is + asI32` | 8 B | 0.917 ns | 0.641 ns |
| `Word`: `fromF64 + asF64` | 8 B | 0.766 ns | 1.189 ns |
| `Word`: `fromU48 + tag + asU48` | 8 B | 0.332 ns | 0.642 ns |
| `Value(nan_box64)`: `init + view` | 8 B | 0.329 ns | 0.640 ns |
| `Value(nan_box64)`: numeric array | 8B / 16.0 MiB | 0.576 ns | 1.018 ns |
| `Value(nan_box64)`: slot dispatch | 8B / 32.0 KiB | 1.488 ns | 6.998 ns |
| `Value(nan_box64)`: `eql + hash` | 8B / 1.0 MiB | 0.785 ns | 2.090 ns |
| `Value(nan_box64)`: `HashMap` lookup | 8B / 2.6 MiB | 5.442 ns | 9.983 ns |
| `Value(tagged_union)`: `init + view` | 16 B | 0.328 ns | 0.641 ns |
| `Value(tagged_union)`: numeric array | 16B / 32.0 MiB | 0.589 ns | 1.172 ns |
| `Value(tagged_union)`: slot dispatch | 16B / 64.0 KiB | 5.903 ns | 6.898 ns |
| `Value(tagged_union)`: `eql + hash` | 16B / 2.0 MiB | 1.253 ns | 3.762 ns |
| `Value(tagged_union)`: `HashMap` lookup | 16B / 4.6 MiB | 6.597 ns | 14.741 ns |

*(Type sizes: `Word = 8B`, `Value(.nan_box64) = 8B`, `Value(.tagged_union) = 16B`, all 8-byte aligned.)*

## Stripped compiled size (`src/check_core.zig`, `-fstrip`)

`src/check_core.zig` instantiates the full generic API surface so nothing is dead-stripped away:

| Target | `ReleaseFast` | `ReleaseSmall` | Notes |
| --- | ---: | ---: | --- |
| `wasm32-freestanding` | 4,147 B (`.o`) / 3,716 B (`.wasm`) | 5,010 B (`.o`) | Zero OS or `libc` imports |
| `aarch64-macos` | 4,608 B (`__TEXT 2,932 B`, `__DATA 0 B`) | 6,008 B (`__TEXT 3,181 B`, `__DATA 0 B`) | Only undefined symbol: `_memcpy` |
| `x86_64-linux-musl` | 5,400 B | 5,504 B | Zero `std.Io` or `libc` imports |
| `arm-linux-musleabihf` (32-bit) | 5,756 B | 6,372 B | Zero `std.Io` or `libc` imports |

Without `-fstrip`, `aarch64-macos` `ReleaseFast` is 53 KB because of debug info. Because `hyper_value` is pure generics and inline helpers, callers that only use `Word` or `.nan_box64` link less code than `check_core.zig`.

## Notes on fairness and caveats

- **NaN canonicalization**: `hyper_value` and `QuickJS-NG` (`JS_NAN_BOXING`) canonicalize incoming float NaNs so untrusted float bits cannot forge `0xFFF8..0xFFFF` tags. `Wren`, `zuiderkwast/nanbox`, and `QuickJS-NG` (`struct JSValue`) skip NaN canonicalization. That explains most of the gap in Suite B1.
- **QuickJS-NG 64-bit pointers**: Upstream `JS_NAN_BOXING` assumes 32-bit pointers on `JS_TAG_OBJECT`, so on 64-bit targets QuickJS-NG only competes in Suite C1/C2/D1/D2 using its 16-byte `struct JSValue`.
- **x86_64 Suite A1 16B group**: `std.mem.doNotOptimizeAway(&boxed)` forces two 16B↔8B store-to-load forwarding stalls on x86_64 (`hv 7.157 ns`, `QJS-NG 6.732 ns`). Compare 8B vs 8B and 16B vs 16B within Suite A1, and use Suites A2/A3/B1/B2/C1/C2 for 8B vs 16B comparisons.
- **Suite D2 slab vs inline**: The heap-allocated `Vec2` benchmarks allocate sequentially from a clean allocator, so their nodes are contiguous in memory rather than fragmented across a real VM heap. Even so, `hv` is within 0.05 ns on x86_64 and tied on ARM64 while beating both on D1.
- **ARM64 `bench.zig` 5-variant `.tagged_union` dispatch (5.903 ns)**: Mixing `f_acc` and `i_acc` across 5 flat arms pushes LLVM past its if-conversion threshold on ARM64, emitting a branch tree. On 4-variant Suite A3, the same code emits branchless `csel`/`fcsel` (1.505 ns).
- **ReleaseSmall code size**: `NanBox64Value.tag()` calls `@panic` in `Debug`/`ReleaseSafe` and `@trap()` in `ReleaseFast`/`ReleaseSmall`. Using `@trap()` avoids pulling `std.Io.Threaded` into host `ReleaseSmall` builds (keeping `aarch64-macos` at 6.0 KB instead of 168 KB).

## Reproducing the internal benchmark

```sh
zig build bench
```

The external C comparison harness is kept outside this repository so `hyper_value` stays pure Zig with no C or third-party dependencies.
