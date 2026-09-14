# Contributing

Issues and pull requests are welcome. Things to know before opening one.

## Rules that will fail a pull request

- **`libs/cgltf` is vendored verbatim and must not be edited.** Changes there
  are lost at the next re-vendor. If upstream needs fixing, fix it upstream;
  if zcgltf needs to work around upstream, do it in `src/` and record it in
  [UPSTREAM.md](../UPSTREAM.md) — `fileOptions` is the standing example.
- **Run `ci/run.sh` before pushing**, or `ci/install-hooks.sh` once and it runs
  itself. It is the same matrix CI runs, and `ci/check-mirror.sh` holds that
  claim.
- **Comments state a contract, not a narrative.** `ci/check-comments.sh`
  enforces block length caps and the register — documentation, not
  conversation. The cap never justifies dropping a fact: units, ownership,
  sizing rules, error conditions and aliasing guarantees come first; if a block
  cannot hold them, shorten the prose around them.
- [BINDING.md](../BINDING.md) is the contract for how surface is shaped: where
  a declaration goes, what its name must be, and what a new entry point owes
  the suite.

## Adding a claim means adding its measurement

No count in a document is typed by hand. `ci/measurements.sh` recomputes each
one from the tree, `ci/check-docs.sh` regenerates the block and fails the build
if what is committed differs, and the same gate refuses any other hand-written
multi-digit number in a top-level document unless `tools/doc_numbers.txt` says
why it cannot go stale.

What the gate cannot catch, so a reviewer has to: a number spelled as a word, a
single digit, a number joined to its neighbour by `-`, `.` or `/` (a date, a
byte width), a number inside `code` — where it is an identifier or a citation
rather than a claim — and a sentence that is wrong without containing a number
at all. Files under `docs/` are outside the gate entirely.

A count is also not a proof. Matching extern counts prove presence, not
correctness: the ABI oracle and the behavioural tests hold that, and
`ci/check-coverage.sh` holds the idiomatic layer's reach one extern at a time.
Source lines measure volume, not surface.
