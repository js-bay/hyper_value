# Repository Rules

## Scope

`hyper_value` is a language-agnostic Zig (`0.17.0+`) value representation library offering two explicit compile-time backends on `Value(Spec, options)` (`.nan_box64` classic IEEE-754 negative Quiet-NaN boxing and `.tagged_union` native `union(enum)` fallback) plus a low-level 64-bit `Word(TagType, options)` for frozen C ABIs.

Do not add language-specific runtime concepts or host dependencies here:

- No `.auto` encoding mode and no default `ValueOptions.encoding`: every call site must explicitly select `.nan_box64` or `.tagged_union` at compile time.
- No JavaScript-specific types (`undefined`, `null`, `Symbol`, `BigInt`) or UTF-8 string encoding/validation in the core package.
- No handle tables, instance IDs, allocators, or `libc` dependencies (`link_libc` must stay off).
- No unchecked `fromPointer` helpers that silently drop upper address bits on architectures with tagged pointers.
- No non-Zig scripting languages in tests, examples, fuzzing, or documentation tooling.

## Bit-Layout and Protocol Invariants

- All boxed `Word` and `.nan_box64` tags must stay inside `0xFFF8..0xFFFF` so IEEE-754 sign=1, exponent=`0x7FF`, and Quiet-NaN bit 51=1 always hold.
- Unboxed doubles, `±inf`, `-0.0`, and subnormals below `nan_box64.TAG_BASE` (`0xFFF8_0000_0000_0000`) must never collide with any tagged word.
- `nan_box64.rejectReason` / `nan_box64.supports` must depend solely on resolved `Spec` types, never on target architecture or pointer width (`usize`, `isize`, `c_char`, and `c_*` are rejected).
- `Value.eql` uses SameValueZero equality (`+0.0 == -0.0`, `NaN == NaN`, distinct variants `false`), consistent with `Value.hash` and `Value.HashContext`.
- Float entry points (`fromF64`, `asF64`, `Value.init`) must canonicalize NaNs (`0x7FF8_0000_0000_0000` for `f64`). Across non-inline or FFI boundaries where raw NaN bit patterns matter (including x86-32 x87 ABI), pass `u64` words instead of bare `f64`.
- Default `WordOptions` (`positive_zero = null`) must keep `+0.0` as an unboxed IEEE-754 double (`raw == 0`). Redirecting `+0.0` to reserve `raw == 0` as an empty sentinel must remain opt-in via `WordOptions.positive_zero`, and `empty()` / `isEmpty()` / `isPresent()` must remain compile errors when `positive_zero == null`.

## Documentation Sync

- `README.md` is generated from `docs/README.template.md`, `tools/docgen.zig` (which comptime-checks every public export against `src/root.zig` and both `Value` backends), and tested local files in `examples/*.zig`. Never hand-edit `README.md`; run `zig build docs` after API or example changes.

## Style and Verification

- Write comments, commit messages, and documentation in plain English. Keep each prose paragraph on a single physical line without manual column wrapping.
- Before committing, format and verify with:
  - `zig build test-fmt`
  - `zig build check-docs`
  - `zig build test --summary all`
  - `zig build test -Doptimize=ReleaseSafe --summary all`
  - `zig build test -Doptimize=ReleaseFast --summary all`
  - `zig build fuzz --fuzz=100K --summary all`
  - `zig build bench`
  - `zig build check-core -Dtarget=wasm32-freestanding`
  - `zig build check-tests -Dtarget=<target>` for supported targets, plus `qemu-user` runs on static `-musl` 32-bit/big-endian targets in CI
