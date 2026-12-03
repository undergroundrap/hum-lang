# Hum Work Order 33 — reject Text operands to integer addition

Date: 2026-12-01
<!-- hum-active-workorder:v1 -->
Status: ACTIVE — Item A completed in PR #100.
Owner: BDFL (Ocean).
Author: architect-reviewer drafting role.
The scratch increment received independent ACCEPT at SHA-256
`b51576ff8b2275f8dba6b358bc75aff048c5b0f7fdc598e5dc408ef8abbbf6ae`.
The exact issuance candidate awaits independent pre-issuance review.

## Ground truth and locks

- Issuance preparation base bcc3a9b10d43979604018a820df84e5938d6e312, tree 3e0cee9d47561d665527b31ab47320ccea9fcc96.
- WO32 Item A shipped in PR #97. PR #98 recorded its completion. Archive the completed WO32 blob 3eb5706d34902edf7cbe2fc04f96e36300d39ff9 by removing only its active-marker line, producing blob 781116d52978898adcc8b6c80a3c5e357c0f0fb3.
- Evidence base commit: `4a0e70b9a740892812d8469da58bbe0c6ff86d19`.
- Evidence base tree: `7e7d2c81ca3e3cc33d93616c6b56c64d36d983f7`.
- Baseline Hum executable SHA-256: `2e88338390769e5c88933220dcc64ead65c7efae459db7c78ead29059b14e309`.
- Original probe SHA-256: `feb2c2bd06cc0c8224f2b0ea99fe3d40ce4bc91dc9a7afb1c7038a1733bee6bf`.
- Scope begins with task-body integer `+` and a statically established `Text` operand. Preserve valid numeric behavior, unresolved-name handling, existing diagnostic ordering, `hum.check.v0` field and stage order, and the existing run envelope. Other arithmetic, concatenation, predicate rules, explicit `--entry`, native execution, evaluator semantics, typed failure rules, and file/stdout authority are out of scope.
- Use the evidence base for baseline comparisons. Reverify the implementation base at issuance and account for drift explicitly. The timeout investigation and Truth Harness work remain separate.

## Objective and observed gap

A standalone task with two `Text` locals returns `prefix + field`. On the evidence base, JSON `check` exits 0 with zero diagnostics and `run` exits 2 with `trap`. Human stderr says `runtime trap: expected Int value, got Text`.

Core verification reports `canonical_minimal_add_unsupported_target_like_rejected` at the return statement, 5:5. Its meaning is that the additive return shape has no checked canonical type authority. That failure makes the full-type report mark statements as `not_checked_blocked_by_prior_errors_v0`. Public `check` projects coded rejections, and the blocked row carries no code. The original probe therefore bypasses both ordinary additive type inference and the projected statement rejection. The full-type admission block in `run` applies to resolved default apps. This implicit standalone invocation bypasses that block.

Source trace: Core rejection (`src/core_verify.rs:1411`), full-type blocked decision (`src/full_type_check.rs:679`), blocked statement (`src/full_type_check.rs:1037`), check projection (`src/full_type_check.rs:265`), run admission (`src/main.rs:1314`).

## Item A — sole implementation increment

Item A is local to WO33. No global session letter is assigned. Session AR remains reserved.

1. In the existing task-body lexical type walk in `src/type_check.rs`, collect a private finding while the current scope still represents the statement's operands. Pair parsed syntax with the validated body statements the same way as the full-type walk. Inspect only canonical binary nodes whose operator is `ParsedBinaryOperator::Add`. Use the current lexical facts for identifiers and the canonical node kind for literals. Reuse existing scope entry, exit, shadowing, and binding order. Inspect both operands and emit at most one finding per binary node. Preserve the existing path for unresolved, malformed, or unsupported operands. Do not infer a result or change full-type readiness. A literal containing a plus character is a Text literal node.
2. Register the approved `H0646` error, titled **text operand to integer addition**, as a type-owned public diagnostic. Example message: “Integer `+` requires integer operands. The right operand has type `Text`.” Name the left or both operands as applicable. Help: “Supply integer operands to `+`.” Attach the canonical binary expression's `range.start`. H0701 remains owned by executable predicates. H0643 remains the statement-position result mismatch. Use the exact allocation approved below. Do not translate the generic Core refusal into this error.
3. Project the private finding only after existing `check` error decisions, including resolve, shallow type, full-type, and the existing H0907 projection. Preserve the old winning error, diagnostic order, and stage list. Keep stage-specific reports and their schemas unchanged. Reuse the finding through a private, invocation-local opt-in supplied only by the interpreted CLI path with no explicit `--entry`. Existing shared runner and library entry points default to disabled, including calls with `entry=None`. At the existing interpreter fence after entry selection, all existing preflight checks, and successful argument parsing, require the opt-in and the actual selection of a standalone task with no app. Apply the finding only to that selected task. Reuse the selected task and parsed arguments from that same run. The CLI does not repeat selection or argument parsing. Return a private structured rejection to the existing CLI `not_executed`/exit-1 renderer. Keep the legacy interpreter `PreflightRejected` exit-2 mapping and public runner result contract intact. If this requires a broader pipeline or a change to an earlier refusal, stop and return for review.
4. Add focused CLI regression coverage beside the Decision 0030 tests and one direct-call regression at the existing `run::run_program` entry point. The expected code/test envelope is the lexical collector, the check/run admission and rendering seams, the diagnostic catalog and its tests, and those focused tests. Apply the exact catalog counts and compiler-front body-hash maintenance below and run their assertions. Leave routing and required-check rules unchanged.
5. In `docs/LANGUAGE_REFERENCE.md`, add a paragraph under **Diagnostics** documenting the allocated code, one error per task-body integer `+` with a known `Text` operand, and the binary expression's start location in plain and JSON `hum check`. Add a paragraph immediately after the entry-selection paragraph under **Executable Body Status** documenting the implicit interpreted CLI-only admission check, its placement after existing argument and preflight checks, exit 1, and the JSON `not_executed` outcome. State that explicit `--entry`, selected apps, and the default library path retain their current admission rules. Both paragraphs describe existing JSON envelopes and fields. Keep both schemas and the ordered `hum.check.v0` stage list unchanged.

Implementation anchors: lexical task walk (`src/type_check.rs:1554`), canonical statement pairing (`src/full_type_check.rs:970`), expression-span precedent (`src/full_type_check.rs:2109`), existing check order (`src/main.rs:506`), entry selector (`src/run.rs:5118`), library entry (`src/run.rs:589`), pre-execution fence (`src/run.rs:1891`), CLI JSON static rejection (`src/main.rs:1631`), Diagnostics (`docs/LANGUAGE_REFERENCE.md:883`), Executable Body Status (`docs/LANGUAGE_REFERENCE.md:835`).

## Exact implementation envelope

Item A may touch only the following ten paths.

- `src/type_check.rs`
- `src/main.rs`
- `src/run.rs`
- `src/diagnostic_catalog.rs`
- `src/diagnostics.rs`
- `tests/cli_decision0030.rs`
- `docs/DIAGNOSTICS.md`
- `docs/LANGUAGE_REFERENCE.md`
- `tools/check_all.ps1`
- `tools/test_ci_policy.ps1`

The approved allocation is H0646, severity error, title **text operand to
integer addition**, with symbol TEXT_OPERAND_TO_INTEGER_ADDITION, family
and semantic owner front_end_semantics, and owning stage type_check. Use code
key and public ordinal 102, DiagnosticCauseKey::producer_owned(194) with reason
text_operand_to_integer_addition_v0, origin type_relationship, and route
type_diagnostic_route. The producer supplies the cause explicitly.

Update the pinned catalog assertions to 103 total codes, 100 active codes,
and 194 causes. The three retired codes and existing allocations retain their
identities. In tools/check_all.ps1, change only the three catalog count
comparisons and the associated message from 102 to 103. In
tools/test_ci_policy.ps1, change only the matching Invoke-HumCompilerFrontChecks
body-hash pin. The count-only normalized replacement on this base is
086c8a1407565627342300f1cab90ce33e660273f8ae1c63758f297c4d9903c7.
Recompute it from the exact file and run the corresponding count and hash
assertions. Routing and required-check rules are outside Item A.

Local Full preflight applies to Item A because its eventual diff changes a
validation tool. The implementation also needs configured hosted Full on
Windows and Ubuntu. Issuance contains only Work Order Markdown and projects
to Language on both platforms with Work Order boundary validation and the
Ubuntu exhaustive canonical seal. Verify live main health and exact
integration provenance at the applicable publication and merge gates.

## Acceptance

Use the same fixture bytes and capture exact native exits, stdout and stderr, and build pins. Candidate outcomes below are required, pending implementation.

| Control | Required result |
| --- | --- |
| Retained `original.hum` | Plain and JSON `hum check` both exit 1 with exactly one actionable new error at **5:12**, the start of `prefix + field`. No duplicate for the second bad operand. |
| Same source, implicit standalone `hum run` | Plain run exits 1 with the same diagnostic and no trap or program output. JSON run exits 1 with `outcome: "not_executed"`, `exit_code: 1`, `program_output_bytes: []`, and `authority_events: []`. No interpreted failure chain. No `--entry` and no grants. |
| Same source, explicit CLI and direct library call | `hum run original.hum --entry render_issue` retains baseline exit 2 and the `expected Int value, got Text` trap. Compare plain and JSON streams against the pinned base. Parse the same source bytes for an in-crate `run::run_program(&program, None, &[])` test. Require the baseline `RunOutcome::Trap("expected Int value, got Text")`, unchanged diagnostics and authority events, and no new diagnostic on either path. |
| Same source plus an invalid implicit CLI argument | `hum run original.hum --args unexpected` presents both the eligible Text finding and an argument-count error. The existing ``task `render_issue` expects 0 argument(s), got 1`` trap wins in human output and JSON retains exit 2 and `outcome: "trap"`. The new diagnostic is absent. Omit `--args unexpected` on the same bytes to show the new exit-1 refusal is reachable after argument validation succeeds. |
| Retained `text-left.hum` and `text-right-local.hum` | Check rejects once at the actual binary expression in each file. Verify the message identifies the left Text literal and the right typed local, respectively. |
| New `text-with-plus.hum` | Check and run exit 0 with no new diagnostic, and the standalone human run returns exactly `a + b`. Fixture SHA-256 `5f0a8c0d4e63cddf4fbea039a6ee4aa58b4bb350d25bdab684e7d905a25a7eba`. |
| Retained `integer-addition.hum` | Check and run exit 0 without the new diagnostic. The existing `ensures: result == 5` passes. JSON uses the baseline standalone `success` outcome. |
| Retained H0601, H0606, and H0643 controls | Match baseline codes, messages, spans, help where present, order, exits, and JSON stages. A case with an existing earlier error must not report the new finding in its place. Use the retained unresolved operand case for H0601 and the combined earlier-return fixture for H0606. Keep H0643's statement span and its precedence anywhere the baseline already emits it. A separate Core-blocked report does not establish an H0643 finding. |
| H0907 plus a Text-operand finding in one input | Starting with the pinned `H0907_APP`, insert `let prefix: Text = "error="`, `let field: Text = "hostname"`, and `let combined: Text = prefix + field` immediately before `let value = try source()` in `relay`, at the same indentation. Require the combined input on the base to reach and emit exactly one H0907 error. On the candidate, plain and JSON `check` must preserve that as the sole error with its existing span, message, help, and stage order. Declare `relay`'s failure using the pinned `h0907_declared_app` clause as a companion with the Text expression untouched. Require the new diagnostic as the sole error on that companion, proving the H0907 case suppressed a real finding. Preserve existing warnings in both controls. |
| Three retained manifest cases | Valid exits 0 and emits `manifest=valid`. Two independent field defects exit 1 after emitting the decimal-port and hostname reports and retain `ManifestError.invalid_manifest`. Unreadable exits 1 through `ManifestError.read` → `FileReadError.io_failed` with no program output. Match the retained static check, invocations, output, and evidence under the same grants and attestation. |

Freeze the combined H0907 fixtures and record their base results before evaluating the candidate. The H0907 control and its companion use the pinned app and declaration helper (`tests/cli_decision0030.rs:749`). The argument conflict uses the existing argument-count rejection (`src/run.rs:1971`). Compare the plain and JSON controls and retain the direct-call result. The selected-app path must leave the new run refusal disabled. Run the applicable exact-tree local gates and the catalog and policy assertions. Determine routing from the final approved paths. Stop with the implementation uncommitted for independent review.

## Decision and evidence gates

The separate H0646 allocation and ten-path ruling applies to the reviewed
scratch draft pinned above. The allocation verification receipt has SHA-256
f3762e360a4d9fc67b920f317847e5bbbcc6675c919885b33f514676e57fbf86.
The original probe, compiler, and H0601, H0606, H0643, and manifest controls
remain on their original evidence pins. The completed baseline receipt for
those controls has SHA-256
0154ae6ea4bb1e0ff3e5e75b3975434ed7fe5c4a786e3128539bc5ae12201200.
The standalone integer control reports outcome 'success'.

The verified H0907 conflict receipt has SHA-256
9667c3fd824252a35eb1f5df1d8cffcbf11f972df28e91ebd04f1635ecec0fed.
On the pinned historical base, the combined fixture exited 1 in plain and JSON
with H0907 the sole error at 29:23. The declared companion exited 0 in both
formats with the same four warnings and identical Text addition bytes.
Fixture SHA-256 values are
ca58dcf58b88ede44dae6a58ec07f3c3f5df7c23ac4bfc397aa6607501bdc80e
and 58833d82d102db2cdebeb5fbc6cb2c6004c4534bf792cc38aa2fc6de992add17,
respectively. H0646 on the declared companion remains an implementation
acceptance test. The scratch evidence index retains the exact invocations and
raw streams.

## Current authorization gate

Item A shipped in PR #100.
Merge commit `eeadfe97ae5c7f0165ac3ca9430e8e61eba7c0d8` matches reviewed tree
`aba452c401bde9dd94246d97cfcf0804be48d9f9`.

PR Full 46835022911/1 passed on Windows and Ubuntu for integration
`dcaa9f086b27ea19589b935a0663010679600ec6`. Ubuntu's exhaustive canonical
seal and Hum required validation passed. The required check came from
GitHub Actions App `15368`.
Automatic main CI 46956649172/1 passed on Windows and Ubuntu on the
merged commit.

Item A is complete. WO33 remains active. This record authorizes no new work.
<!-- workorder-current-authorization-gate:end -->
