# `patchlens verify` golden fixtures

These files pin the headless `patchlens verify` stdout contract
(`docs/spec/15_conformance_pass.md` §「ヘッドレス verify コントラクト」,
`docs/schemas/verify_result.schema.json`) end-to-end. Each `<scenario>.json` is the exact
contract JSON produced by the real grading pipeline (`ConformancePassRunner` /
`AlignmentEstimator` / `ConformanceEngine` — the same code the `patchlens` binary and the GUI
Verify panel both call) for a deterministic, purpose-built input.

## Why no PNGs are committed here

The inputs (a tiny `.patchlens` package + a verify screenshot) are **not** committed as binary
files. They are generated deterministically at test time by
`PatchLensTests/ServiceTests/VerifyGoldenFixtureTests.swift`, using raw pixel-buffer writes only
(no anti-aliasing, no font rendering, no randomness). Because `AlignmentEstimator` and
`ConformanceEngine` only ever see decoded pixel values — never PNG file bytes — regenerating the
same buffers on any machine reproduces bit-identical grading input, so committing PNGs would add
repo weight without adding determinism. The generation code *is* the fixture spec; treat
`VerifyGoldenFixtureTests.swift` as the authoritative scenario definition and this README as a
human-readable index into it.

Regenerate everything (golden JSON here, plus runnable reference packages) with:

```sh
make verify-fixtures
```

That target re-runs the generator, refreshes the `*.json` files in this directory, and writes
real, runnable `.patchlens` packages + screenshots to `fixtures/verify/<scenario>/` at the repo
root (git-ignored — regenerate on demand rather than fetching from history). Point the CLI at one
directly:

```sh
make cli
build/Build/Products/Debug/patchlens verify \
  --project fixtures/verify/single-all-satisfied/project.patchlens \
  --screenshot fixtures/verify/single-all-satisfied/screenshot.png
```

For a hand-authored, visually-inspectable `.patchlens` package instead (not tied to a golden
JSON), see `samples/AllAnnotations-Single.patchlens` / `samples/BeforeAfter.patchlens`
(`make samples`).

## Float comparison policy

`VerifyGoldenFixtureTests` compares `alignment.scale`, `alignment.confidence`,
`alignment.offset.{x,y}`, `changedPixelRatio`, and `unclearRate` with `accuracy: 0.02` (registration
and diff-ratio arithmetic can carry harmless floating-point noise across CPU/OS builds).
`contractVersion`, `verdicts[].annotationID`, `verdicts[].verdict`, `verdicts[].source`, array
order, `summary`, and the derived exit code are compared **exactly** — those are the parts of the
contract a consumer scripts against.

## Scenarios

| File | Mode | Scenario | Expected exit |
|---|---|---|---|
| `single-all-satisfied.json` | `single` | One `change` annotation actually recolored, one `constraint` (`doNotChange`) annotation left untouched. Both satisfied. | `0` (pass) |
| `single-one-violated.json` | `single` | Three confirmed annotations: one `change` recolored (satisfied), one `change` left untouched (**violated**), one `constraint` left untouched (satisfied). | `1` (violated) |
| `single-unclear-low-confidence.json` | `single` | Baseline and screenshot are both a single flat color (zero spatial structure). `AlignmentEstimator`'s NCC has zero variance everywhere, so registration confidence is exactly `0` — below `minimumConfidence` (`0.55`). Both confirmed annotations resolve to `unclear` before their pixel ratio is even considered (guardrail 1 fires first). | `2` (inconclusive) |
| `before-after-mixed.json` | `beforeAfter` | Baseline = `after` image (per spec). Three confirmed annotations mixing `style` (before/after rect both set, recolored → satisfied), `constraint` (`doNotChange`, untouched → satisfied), and `add` (`afterRect`-only, recolored → satisfied). Exercises the `beforeAfter` baseline-role resolution end-to-end. | `0` (pass) |
| `before-after-remove-annotation.json` | `beforeAfter` | Canonical `type=remove` annotation shape: `beforeRect` set, `afterRect`/`targetRect` both `nil` (the element has no "after" position because it no longer exists). Exercises `ConformanceEngine.region(for:)`'s `beforeRect` fallback. The screenshot leaves that region unchanged relative to baseline(after) — i.e. the removal was **not** actually applied — so the annotation is **violated**, not silently dropped from `verdicts`. | `1` (violated) |

## Canvas geometry (shared across scenarios)

All fixtures render a 128×96 RGBA canvas: a light-gray background, six non-overlapping colored
landmark blocks in the left half (`x < 60`) that give `AlignmentEstimator` enough spatial
structure to register confidently, and up to three 40×24 annotation "slots" in the right half
(`x >= 68`, non-overlapping with the landmarks or each other). Each scenario paints a slot with a
solid new color in the *screenshot* to represent "this region actually changed," or leaves it
untouched to represent "this region did not change." Exact coordinates and colors are in
`VerifyGoldenFixtureTests.swift` (`landmarks`, `slotA`/`slotB`/`slotC`).
