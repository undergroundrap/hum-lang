# Hum Work Order 35 — report H0801 on a checked direct field return

Date: 2026-12-04
<!-- hum-active-workorder:v1 -->
Status: ACTIVE — Item A completed in PR #106.
Owner: BDFL (Ocean).
Author: architect-reviewer drafting role.
Accepted scratch draft SHA-256: 65d683e51db26246c85d4447042e12481813c6ce79c43925948821807257ade7.
This exact scratch rotation awaits independent pre-issuance review.

## Ground truth and locks

- Hum base commit: 879e9ae02dc4768e9a4d98a491d1de081874a309.
- Base tree: 4abea2428839663052631f9ec006723879ba01b6.
- WO34 Item A shipped in PR #103. PR #104 recorded its completion. The rotation archives completed WO34 blob 652149aa6c920bf4a9e3a0981f5cd70527ed7b8a with only its line-4 active marker removed.
- Follow Decision 0014's narrow ownership claims and Decision 0030's diagnostic precedence and editor latency constraints.
- Replay receipt replay-evidence.json SHA-256: 8b7ba19685d3102e570272bf3acc22150258ae0ed422283dd3d03b0f6d100381. The replay establishes landed baseline behavior. The same-field pair below defines acceptance for a future candidate.

## Observed baseline

The ledger pilot replayed the minimal pair on landed WO34 commit
`389c32bcc0c165c9abf92fd1b2dbda24bf9c8e03`, tree
`d51ecf843cf06076b2e7f86913402b081fc3e858`. The companion changes only
`return original.id` to `return returned.id`.

| Input | Ordinary `hum check` in plain and JSON | `hum run` with `{id:42, confirmed:false}` |
| --- | --- | --- |
| `cases/field_return_misuse.hum` | Exit 0, zero diagnostics | Exit 2, H0801 at `17:5`, with help citing `16:5` |
| `cases/field_return_corrected.hum` | Exit 0, zero diagnostics | Exit 0, stdout `42` followed by a newline |

The misuse has four checked full-type statements and zero blockers. The
dedicated ownership report contains one existing H0801 for `original` at
`17:5`. The replay also pins the H0606 precedence control, the unchecked
sibling control, and the ledger's loop-scoped stale read. The pinned replay receipt
contains the exact commands, input and executable hashes, raw streams, and exits.

## Proposed increment

Extend default plain and JSON `hum check` to surface the existing H0801
when an otherwise WO34-eligible task returns a direct field of the
consumed binding. Keep the single-file, top-level, two-statement,
straight-line shape. The first statement binds the result of one resolved
direct task call with one bare `consume` argument naming an explicit ordinary
owned `consume` parameter. The second statement returns `receiver.field`,
with a bare identifier receiver and one checked field selection.

Resolve the receiver and consume operand to their definitions. For the
misuse, require both to identify the same caller parameter. Admit the field
read of the fresh result binding as a checked companion without an H0801.
Require the ownership producer's existing sealed H0801 occurrence for the
matched move and use. Use the existing diagnostic insertion path, preserving
the code, owner, source span, message, help, and producer order.

Retain WO34's eligibility and unavailable-analysis gates. An earlier public
error suppresses this projection. If the resolver, full-type, or ownership
results cannot prove the qualifying transfer and field read, preserve the
baseline output and exit. Keep nested access, larger expressions, branches,
loops, app tasks, and multi-file checks outside this increment. Keep the
existing CLI options, JSON envelope, and stage list. Preserve `hum run`
admission, output, and exit behavior and the dedicated `hum ownership-check`
report.

The proposed implementation is confined to the WO34 projection in
`src/ownership_check.rs`, coverage in `tests/cli_decision0030.rs` and the
existing ownership tests, and the narrow coverage statement in
`docs/LANGUAGE_REFERENCE.md`. The projection continues to run from the current
late `hum check` gate in `src/main.rs`. Bring any required scope expansion to
review.

## Acceptance

Derive both binding-identity fixtures from the replayed pair by naming the
field `original: Int` in both records and selecting `.original` on the return
line. Keep the consuming parameter `original` and the result binding `returned`.
Run the pair with `{original:42, confirmed:false}`. Resolve the receiver to
its binding definition and use the field label only for field selection.
Freeze these fixtures and the relevant control outputs before any implementation.
Exercise ordinary `hum check` in both output formats.

| Case | Required result |
| --- | --- |
| `return original.original` after consuming `original` | Both check formats exit 1 and emit exactly one H0801 at `17:5`, with help citing the move at `16:5`. Code, span, message, and help match the existing runtime occurrence. Removing the added diagnostic and restoring the error count yields the complete baseline JSON report. The dedicated ownership report and runtime streams and exits match the baseline. |
| `return returned.original` and binding identity | The one-token companion keeps its clean check, baseline streams, and exit 0. Run still exits 0 and prints `42`. Add a control where the caller's result binding shares the callee parameter's spelling. Assert the consumed parameter, result local, and callee parameter resolve to the required distinct definitions. |
| Earlier errors and warning order | With an earlier H0606, reachable H0907, or H0646, compare both check streams and exits with the baseline for each conflict. Clear each earlier cause and require the eligible H0801. In an eligible fixture with baseline warnings, preserve warning contents and order. Preserve the ordered `stages` array in every case. |
| Analysis unavailable | The otherwise qualifying misuse with the unchecked sibling preserves baseline stdout, stderr, and exit in both check formats. Verify the existing full-type blocker. Change only the sibling so the analysis completes, then require H0801 at the qualifying use. |
| Scope and existing behavior | Preserve baseline stdout, stderr, and exits for out-of-scope controls, including a checked branch or loop, a nested or compound field expression, and a multi-file invocation. Keep the WO34 bare-return misuse and valid companion passing their existing assertions. |

Run the focused ownership tests and the Decision 0030 CLI tests on the exact
implementation candidate. Independent review checks the binding proof,
producer occurrence, precedence, and scope before any separate authorization.

## Current authorization gate

Item A shipped in PR #106.
Merge commit `b3d0971a222177e17b4961a41966dffa355adad3` matches reviewed tree
`078a626ad7cb4a37fa88d26b5e5896a365fd13d6`.

PR Full `47456291221/1` passed on Windows and Ubuntu for integration
`34b5d9515f28ae3204eb81ac2eda7dcb715f9b9e`. Ubuntu's exhaustive canonical-seal
evidence and `Hum required validation` passed. GitHub Actions App `15368`
published the required check `145483388308`.

Post-merge CI `47460329128/1` passed Full on the merge commit on Windows
(job `145484004862`) and Ubuntu (job `145484005276`). Ubuntu's exhaustive
canonical-seal evidence passed.

Item A is complete. WO35 remains active. This record authorizes no new work.
<!-- workorder-current-authorization-gate:end -->
