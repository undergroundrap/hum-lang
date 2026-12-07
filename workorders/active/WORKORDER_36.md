# Hum Work Order 36 — Reject direct indexed assignment at its target

Date: 2026-12-05
<!-- hum-active-workorder:v1 -->
Status: ACTIVE — Item A completed in PR #112.
Owner: BDFL (Ocean).
Author: architect-reviewer drafting role.
Accepted draft SHA-256: 1715c141e23d1d6ea9840f42dd8b990f3484904564403a5a9a1809f69e267a7f.
Approved allocation and rotation packet SHA-256: 2586894b042ff717afcba04953c98b9e8dcafef0decacf45f08775d811efbd54.
Predecessor closeout PR #107 landed on the pinned base.

## Evidence base

- Hum commit `9c5d1a79125fbc3b4162e4250e58368842dec58f`, tree
  `88776117b7310eea16755f8b7ab883994f57ee79`.
- Investigation build uses Rust 1.99.0 on Windows x64 MSVC. The CLI SHA-256 is
  `2112115e0cc3067cb2a8f754c6c92b731db31acbc2a9d8ab6cec7c54eb1d9a46`.
- The receipts below pin fixture bytes, commands, raw outputs, exits, and the
  parser observation. Reverify them before implementation. The results in the
  acceptance section describe a future candidate.

| Receipt | SHA-256 |
| --- | --- |
| Investigation fixture pins (fixture-pins.json) | `af75b2de17f570f4191f54e8a0b144006f2d1171d5e1f987d37b597bce020499` |
| CLI replay (replay-evidence.json) | `977b8593546ae7ee7fa3bdccf70cd5b95b5a61088df305a45d70237a803f9555` |
| Four-line minimization (minimization-evidence.json) | `b9927107163ca496f9165c07aa10b1d2b2ff173cbbfa66177a83c764833faed9` |
| Parser seal probe (seal-probe.log) | `ed190346b26a0d5a623ed3ea9e8d29205e2c441c653789a4c2d36ff67c828c4d` |
| Default-entry sentinel (default-entry-evidence.json) | `8f2172930fe1bbae0f047bc234d8b9d757672ae94f208a375dff93c382ce906f` |
| Indexed-and-field H0642 regression (existing-indexed-set-test.log) | `31e7b5973afbf0b7c52f799394482e919da01ce905dc191e17a5d8437fd6622f` |
| Corrupt-seal regression (corrupt-seal-test.log) | `64ba5956aac04c828f022f6194b05304b412a5e2fcf410387dac47517da729e4` |
| Field and predicate controls (control-evidence.json) | `27222dc75732cdba18e7e4192b5e56b9a249f4d0d098b57a77ea22c352f28c1e` |

## Observed divergence

The parser issues the RHS and target as separate occurrences for `set`.
The target `rows[0]` is an `ElementPlace` with a valid seal. The target
`rows[index]` is `Unsupported` with `InvalidOperandStarter` in the projection
and retained evidence. During validation, `retained_source_completion` applies
the predicate Text-list rule at the root of this non-predicate occurrence.
It returns `ListNonTextElement` and triggers
`canonical_malformed_source_binding_corrupt_v0`. The parser emits H0012
with no span and `hum check` stops after `source_check`. Changing only the
RHS to `-5` preserves that outcome for the dynamic target.

With the literal target, the `List UInt` place has a `UInt` type fact and
ordinary `hum check` reaches H0642 for `-5`. The positive RHS passes checking
for both `rows[0]` and `rows[1]` on a one-element list. Explicit `hum run` prints
scalar `2` in both cases because `write_place` updates the whole binding. The
same route prints `-5` for the negative literal. The default-app probe emits
its stdout sentinel for a positive literal and refuses the negative literal
with H0642 before the sentinel. These observations support a refusal for
indexed writes.

## Proposed increment

Cover a `set` whose complete target is a bare binding followed by one
bracketed index. Include identifier indices and numeric literals, regardless
of their bounds. Use the parsed target range for the diagnostic, with its
start at the receiver. Preserve existing handling of malformed syntax before
a direct target can be established.

1. **Parser evidence.** Bind the target and its range to the exact owning
   `set` statement and its target occurrence. Authenticate the target
   context during malformed-evidence source replay so the non-predicate
   indexed target uses its own completion rule. The generic `Other`
   role alone cannot identify this context. Keep the parser's projection,
   retained authority, and source validation in agreement. The parser
   supplies the validated target fact for admission without issuing the
   new user diagnostic during parsing. Keep genuine validation errors on
   the existing H0012 path and discard the invalid occurrence.
2. **Default `hum check`.** Project the refusal through the ordinary
   diagnostic path after the existing public diagnostics, including
   `full_type_check` and its H0642 result, and before rendering.
   Earlier errors retain precedence. Preserve warning contents and order,
   the `hum.check.v0` envelope, and the stage list for controls. Each
   eligible target emits its refusal once.
3. **Default-app and explicit-entry `hum run`.** Share one admission check
   after the existing source refusals and any existing default-app
   resolve, type, and full-type preflight, before dispatch to execution.
   The default-app route preserves an existing H0642 refusal. The explicit
   route refuses an indexed target with the new diagnostic even when its
   RHS is `-5`. Both routes refuse before evaluating any task body or
   producing stdout effects. Keep the existing full-type admission policy.

Use the approved H0013 allocation below in both command paths. H0012 remains
the internal source-occurrence invariant error. H0642 retains its
negative-UInt meaning.

Keep real element writes and dynamic reads outside this increment. Preserve
numeric indexed reads, whole-list and field writes, and predicate Text-list
completion. The expected implementation surface is parser and retained
target evidence, shared CLI admission, the approved diagnostic registry
updates, and focused existing test suites. Bring scope expansion to review.

## Exact allocation

| Field | Approved value |
| --- | --- |
| Public spelling | `H0013` |
| Rust symbol | `INDEXED_ASSIGNMENT_NOT_SUPPORTED` |
| Title and default message | `indexed assignment is not supported` |
| Severity and status | `Error`, `Active` |
| Family and semantic owner | `SOURCE_SHAPE`, `source_shape` |
| Owning stage | `shared_preflight` |
| Allocation key | `DiagnosticCodeKey(103)` |
| Public ordinal | `103` |
| Producer-owned cause key | `DiagnosticCauseKey::producer_owned(195)` |
| Registered cause reason | `indexed_assignment_not_supported_v0` |
| Cause origin and route | `indexed_set_target`, `indexed_set_target_route` |

The cause uses the same owner and stage as the allocation. The semantic
origin binds the exact validated target occurrence to its owning `set`
statement. The primary span starts at the receiver from the parsed target
range. The repair says to assign a replacement list to the whole binding.
The owning stage is diagnostic metadata. The public `hum.check.v0` stage
list keeps its existing entries and order.

## Exact implementation file allowlist

These nine repository paths define the implementation envelope.
The implementation starts only after its own approval.

| Path | Authorized change |
| --- | --- |
| `src/ast.rs` | Internal transport for the authenticated indexed target, its owning statement, and parsed range. |
| `src/parser.rs` | Bind and validate the direct target evidence, repair the scoped source replay mismatch, and cover seal behavior in the existing parser tests. |
| `src/main.rs` | One shared diagnostic projection for late `check` and pre-execution `run` admission. Put the swapped-occurrence and runner-dispatch assertions in the existing test modules where the production path is exercised. |
| `src/diagnostic_catalog.rs` | Add the exact allocation, cause, catalog detail, and ordinal mapping. Update the affected registry count pins and test the exact new row. |
| `src/diagnostics.rs` | Update the pinned catalog count in the existing human and JSON export tests. |
| `docs/DIAGNOSTICS.md` | Add the checked human projection row for H0013. |
| `tests/cli_decision0030.rs` | Add production CLI acceptance for the pinned fixtures and controls using the existing fixture harness. |
| `tools/check_all.ps1` | Update the hard-coded compiler-front catalog count from 103 to 104. This allowance covers the count assertion and its failure text. |
| `tools/test_ci_policy.ps1` | Replace only the `Invoke-HumCompilerFrontChecks` digest in `$CompilerBodies`, from `086c8a1407565627342300f1cab90ce33e660273f8ae1c63758f297c4d9903c7` to `054ce4823b47995185d0e76fec869088c3b1e40cb231e25b164f24e022e25647`, for the approved 103-to-104 catalog count change. |

The pinned accepted policy classifies this implementation inventory as
Full. Check the scoped parser, CLI, registry, and export tests, and the
existing exhaustive canonical-seal matrix. Any need for an additional
implementation path or a broader behavior change returns for scope
approval.

## Acceptance

Use the exact saved inputs from the pinned receipts. Check diagnostic
code, span, cardinality, and exit in both plain and JSON `hum check`.
Exercise `hum run` through the actual default-app and explicit-entry paths.

| Case | Required result |
| --- | --- |
| Dynamic assignment | `four-line-dynamic-inferred-unit.hum` and `ledger-original.hum` each exit 1 with one unsupported-indexed-assignment error at `3:9` and `4:9` respectively. The ledger RHS-only `-5` variant retains that refusal at `4:9`. These supported diagnostic paths emit no H0012. |
| Literal assignment and bounds | `ledger-literal.hum` changes only the index to `0`. `ledger-literal-out-of-bounds.hum` changes only that index to `1`. Each exits 1 with the same unsupported-assignment diagnostic at `4:9`. The refusal applies before any bounds check or assignment. |
| H0642 precedence | `cli_h0642_set_indexed_and_field_places_via_production_binary` keeps exactly two H0642 errors at `9:5` and `10:5`. `ledger-literal-negative.hum` keeps its sole H0642 at `4:5`. The dynamic-target variant of the indexed-and-field fixture reaches the unchanged field H0642 at `10:5`. Each check has exit 1, keeps the earlier H0642 as the winning error, and adds no indexed-assignment diagnostic. |
| Explicit runtime admission | With `--entry revise --args 0`, the dynamic and literal ledger fixtures refuse with exit 1 and the target diagnostic at `4:9` before execution. Cover both positive fixtures, the out-of-bounds literal, and both RHS-only `-5` variants. Stdout stays empty. |
| Default-app runtime admission | Use `app-index-literal.hum`, `app-index-dynamic.hum`, and `app-index-negative.hum` with `--allow stdout.write` and default entry selection. The literal and dynamic positive cases refuse with exit 1 and the target diagnostic at `24:11`. The literal `-5` case keeps the existing preflight H0642 at `24:7`. Add the dynamic `-5` companion by changing only its RHS. It refuses at `24:11`. All four leave `INDEXED_SET_SENTINEL` absent. A whole-list write companion using `set rows = [2]` still reaches the sentinel. |
| Supported reads and other writes | `literal-read.hum` still checks clean and prints `1`. `ledger-whole-local-list.hum` still checks clean and prints `[2]`. The field-place fixture in the control receipt still checks clean and prints `{done: true, title: hum}`. The dynamic-read control remains outside this change and retains its baseline rejection. |
| Predicate Text lists | Preserve the pinned check and full-type outputs for `predicate-valid.hum`, `predicate-non-text.hum`, and `predicate-trailing-comma.hum`. The latter two retain H0704 and their original reasons, `list_text_literal_requires_text_elements_v2` and `list_text_literal_trailing_comma_v2`. |
| Genuine seal corruption | Keep `corrupt_seal_fails_closed_with_single_h0012_and_no_panic` passing. It produces exactly one H0012, retains no corrupt occurrence, and does not panic. Run the applicable canonical-seal validation, including the exhaustive matrix, on the implementation candidate. |

Prove that admission consumes the authenticated target evidence. Use a
test-only seam on the production path to substitute a valid same-shape
target occurrence from another statement while keeping the original source,
owning statement, and projection. The unchanged control produces one
source-located indexed-assignment refusal. With the substitution, require
exactly one H0012, no retained fact for the corrupted target, no
indexed-assignment diagnostic, and no runner dispatch. Keep this test
alongside the existing return-seal corruption regression.

## Item A draft publication and Full validation

Local Full is **blocked** on the laptop. The reviewed Item A tree
`18e6598019b7863530e0d9042cbcfea55c74ee8a` ran
`cli::public_focused_evidence_resolves_authenticated_pwsh7`, which launches
system Windows PowerShell 5.1 to run `tools/test_fast_evidence_capture.ps1`.
The effective `Restricted` policy refused that script with
`PSSecurityException` (`UnauthorizedAccess`). Full exited 1 without its
completion footer. The saved `full-native-rerun-receipt.json` records the
blocked result and has SHA-256
`c7d5d805e1d5ae501c96ffa9873f6bc4bc4e25add270370baa73e7c2fdf38331`.

1. After this amendment lands, verify its landed commit and tree. Replay
   the independently reviewed nine-file patch on that commit in scratch.
   Require the same nine paths and a byte-identical base-relative diff with
   SHA-256 `a781bc562cc83c8fdf54fbdfae5f765382f98f938e2af7c9debff26c3a3d4c31`.
   Re-pin the base commit, candidate tree, and diff SHA-256 for independent
   review before publication. Stop on any drift.
2. With separate owner publication approval, Item A may be pushed and opened
   as a draft PR before a local Full pass. This is an Item A exception to
   the local Full requirement in `AGENTS.md` for the documented blocker.
   All other pre-push checks and Item A acceptance gates still apply.
   Record local Full as blocked. Keep execution policy and test selection
   intact.
3. Before pushing, before marking ready, and again before merging, verify
   that the newest eligible Main Full is successful on both platforms and
   fresh under the standing health rule. Before marking ready and again
   before merging, require passing hosted Full on Windows and Ubuntu and
   successful `Hum required validation` from GitHub App `15368` through
   the normal validation workflow. Verify the PR base and head, tested
   integration SHA and tree, and workflow run and attempt for all results.
4. From that Windows Full job, retain the passing
   `cli::public_focused_evidence_resolves_authenticated_pwsh7` result and the
   `wo25-unit-c-equivalence-powershell` end marker with `outcome=completed`.
   These identify the Windows PowerShell 5.1 capture in the tested run.
   Keep the PR draft and stop on drift, a pending or failed gate, or
   missing or ambiguous evidence. Merge only with separate owner approval
   through normal branch protection, guarded by the exact reviewed head.

## Current authorization gate

Item A shipped in PR #112 at head
`94ffcb5099c7e399f0ffc6e5cc5a39c527c15b0d`.
Merge commit `3a25ed867a7adc394cbaf321451ea0fb4f213645` matches reviewed tree
`b3b3a287a7916cd9c71a9cc2ab60d6474623b586`.

PR Full `47601523410/1` passed on Windows and Ubuntu for integration
`3abaa5c31778facf7c14136a1707bb191e652559`. Windows main job `145930676571`
recorded the PowerShell 5.1 phase completion, focused capture test pass,
and split Full footer. GitHub Actions App `15368` published the passing
`Hum required validation` check `145939643841`.

Post-merge CI `47604726731/1` passed Full on the merge commit on Windows
(job `145940648438`) and Ubuntu (job `145940648250`). Ubuntu's exhaustive
canonical-seal evidence passed. Laptop Full remained blocked by the existing
Windows PowerShell 5.1 execution policy under the landed amendment.

Item A is complete. WO36 remains active. This record authorizes no new work.
<!-- workorder-current-authorization-gate:end -->
