# The ABI guard

`src/c/*.zig` is hand-written. Nothing in the Zig compiler or the C compiler
checks that those declarations still agree with the vendored headers, and a
`cgltf_size` narrowed to `c_int` links cleanly and corrupts.
`src/abi_check.zig` is what checks. This file records what it compares and how
its own vigilance is proved; README has the summary.

## What is compared

The oracle `@cImport`s `cgltf.h` and `cgltf_write.h` — in the test module
only, so the shipped module never compiles C — and walks `src/c/*.zig` by
reflection. Per declaration:

- **Structs.** Every field is paired *by name* with its own offset, so a swap
  of two same-sized fields is caught even though every offset is unchanged.
- **Scalars.** Size, alignment, signedness, and integer versus float. Enums
  are resolved to their backing integer first, so an `enum(u32)` against a C
  `int` enum surfaces as the signedness disagreement it is.
- **Functions.** Arity and the full signature, with callback fields compared
  signature-deep.
- **Enums.** Every enumerator is reconstructed from the enum's
  `upstream_prefix` decl plus the field name, and compared by value.
- **The union.** `CameraData` is anonymous upstream, so it pairs
  structurally, member by member, at every field that embeds it.

Pointees compare by size and alignment only; the check never descends into a
pointee, and the behavioural tests hold those.

A declaration the check cannot classify is a compile error, not a silent
pass. The pairing is by naming convention with almost no hand-kept list — the
scalar typedefs are the one table, because `Bool32` cannot be derived from
`cgltf_bool`, and every row of that table is itself verified against the real
typedef. BINDING.md is the convention.

## Completeness

The sweep runs in both directions. Walking `src/c/` proves each declaration
agrees with the header. Walking the headers proves the other half: a function
they export that no module in `src/c.zig` binds — or that a module binds as
anything other than an extern fn — fails the build. The test
`ABI: src/c/ agrees with cgltf's headers, and binds all of them` asserts the
two function counts are equal, which is what makes "binds every function"
a build property instead of a sentence in a README.

Floors on the other counts (types, fields, enumerators) are asserted in the
same test, so a sweep that silently matched nothing would fail rather than
look like a sweep that matched everything.

## Proving the guard fires

The guard is the one test here that cannot test itself: a refactor that
quietly makes it vacuous looks exactly like a passing build.
`ci/check-abi-drift.sh` applies deliberate drifts to the declarations one at a
time and requires each to be refused — including the same-size struct-field
swap that defeats any positional comparison, and two mutations aimed at the
coverage floors themselves. `ci/measurements.sh` counts the mutations from the
script, and the script refuses to report success unless it ran that many.

It runs as two CI jobs. The headers are compared *as preprocessed and laid out
for a target*, so a refusal proved on the x86_64-linux-gnu ABI is not proved
on MSVC's; the second job is Windows-hosted because building for the MSVC ABI
needs Microsoft's own headers. Locally the drift proof runs on the host's ABI
by default, and the second arm is
`ci/run.sh --drift-target=x86_64-windows-msvc` — out of the default because it
rebuilds once per mutation and `ci/run.sh` is a pre-push hook.

## The two hazard shapes

One class of hazard lives below anything a declaration can express. Zig 0.16.0
was measured miscompiling two caller shapes — a float passed after more than
six integer-class parameters, and a small all-float struct returned by value —
by the sibling package zmeshopt's CI on 2026-09-02. cgltf's surface contains
neither shape, which is why this package ships with no forwarding shim. The
oracle pins both counts at zero, so a re-vendor that introduces one reopens
that decision as a refused build rather than inheriting the hazard silently.
