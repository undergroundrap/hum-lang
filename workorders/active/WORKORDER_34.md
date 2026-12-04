# Hum Work Order 34 — report a checked use-after-move in hum check

Date: 2026-12-03
<!-- hum-active-workorder:v1 -->
Status: ACTIVE — Item A completed in PR #103.
Owner: BDFL (Ocean).
Author: architect-reviewer drafting role.
Accepted scratch draft SHA-256: f562221afad398b81a46540cbce0604c715abf3a147bc5ec362f2b4531fa4f04.
This exact issuance candidate awaits independent pre-issuance review.

## Ground truth and locks

- Hum base commit: 9340e3a2f5251d1bbfc7957d65e36461c9dd92db.
- Base tree: f3a4e3e8a76c1d5c89148c7993c1934bf2fa92c2.
- WO33 Item A shipped in PR #100. PR #101 recorded its completion. The issuance archives
  the completed WO33 blob 880d01e05759147223889213dd9137f0f32f0ef5 with only its line-4 active-marker line removed.
- Follow Decision 0014's narrow ownership claims and Decision 0030's precedence and editor-latency constraints.
- The retained reservation misuse is reservation_use_after_move.hum, SHA-256 0ac991bc98ab5cdc1a7190f24c9db88d9644fd277e06ef34970b306b68bd4858. It moves original at 22:5 and returns the old binding at 23:5. In the read-only replay, JSON check exited 0 with zero diagnostics. Ownership-check exited 1 and the selected interpreted run exited 2 with H0801.
- The valid reservation_return.hum companion has SHA-256 56043b8cd2647ca2d51d1541fc8922e05fbf39867b57ffe19599b4dda2c68fc4. It checks successfully with existing warnings and its round_trip returns ID 42 with outcomes Confirmed and AlreadyConfirmed. Its dedicated ownership report was unavailable because the full-type report left two expressions unchecked at 45:5 and 63:5. Keep both observations.

## Objective

In ordinary plain and JSON hum check, surface the existing ownership-owned H0801 for the reservation misuse by default. Use the established diagnostic span, message, and help. Introduce no flag.

## Item A — one implementation increment

Item A is local to WO34 and pending a separate go signal. No global session letter is assigned.

1. Limit the new projection to a top-level task in a single checked source file with the reservation shape. It binds the result of a direct task call that consumes an ordinary owned parameter and then performs a bare return. Require a straight-line body, an explicit consume parameter, and one bare consume argument to a resolved task. Admit both return shapes to analysis: the original parameter and the new result binding. Emit H0801 only when the consumed argument and returned use resolve to the same original binding. This scope depends on parsed statements and checked identity. Names such as Reservation, hand_back, or original have no special meaning. Leave app task bodies, multi-file cases, branches, loops, aliases, field moves, rebindings, and linear resource rules outside this projection.
2. Obtain the existing sealed H0801 occurrence from the ownership producer. Verify it is tied to this qualifying move and use. Reuse the producer's resolved call and statement facts where available. An empty path breadcrumb or matching name spelling is insufficient on its own. If the report cannot support the necessary identity check, stop for review. Do not add a second move analysis, a raw-source recognizer, or a replacement for runtime preflight. Check the parsed shape before incurring ownership analysis for unrelated programs. Build at most one ownership report for the eligible check.
3. Preserve four distinct internal states. If an earlier public diagnostic is already an error, skip this projection. If there is no eligible task, the new rule is inapplicable. If the analyzer lacks prerequisite evidence or the qualifying statements are unchecked, record analysis unavailable internally and preserve the baseline diagnostics and exit. Only a completed analysis of the relevant scope can yield checked with no eligible H0801, or checked with an eligible H0801. An empty occurrence list provides insufficient evidence to decide which state applies. Keep the existing optional ownership-check report available for inspecting its blocked or checked status. No new warning, error, exit category, JSON field, or success claim for unavailable analysis.
4. Place the projection after existing full-type diagnostics, the existing H0907 default-entry projection, and H0646. Use the ordinary diagnostic occurrence insertion and rendering path. Preserve earlier errors, warnings, their order, and the existing hum.check.v0 envelope and ordered stage list. Only eligible H0801 occurrences can add an error. Emit each sealed occurrence once, in producer order. Keep its code, cause, stage owner, span, message, and help.
5. Update the Diagnostics passage in docs/LANGUAGE_REFERENCE.md to describe the narrow default check coverage and explain that check exit 0 leaves ownership unestablished where analysis was unavailable. Preserve the existing run admission, argument precedence, outcomes, adapter behavior, and dedicated report schemas.

Exact implementation scope:

- src/main.rs
- src/ownership_check.rs
- tests/cli_decision0030.rs
- docs/LANGUAGE_REFERENCE.md

Keep src/run.rs, the diagnostic catalog, and all validation, routing, and workflow definitions out of scope. Use the existing CLI test harness for fixture bytes and in-crate ownership tests for the private analysis states. If the solution needs another file or a broader eligibility rule, stop for a scope decision.

Source anchors on the pinned evidence base: check order (`src/main.rs:503`), ownership prerequisite
(`src/ownership_check.rs:635`), sealed occurrence (`src/ownership_check.rs:2634`), public occurrence
insertion (`src/main.rs:1509`), and Diagnostics (`docs/LANGUAGE_REFERENCE.md:889`).

## Acceptance

Freeze exact fixture bytes, baseline outputs, and toolchain pins before implementation. New expected results below are acceptance criteria.

### Renamed binding-identity pair

Freeze this misuse fixture in the existing CLI test harness. For its valid companion, change only the final `return incoming` to `return replacement`.

```hum
module ownership_relabel

type Ticket {
  serial: Int
}

task relay_ticket(consume replacement: Ticket) -> Ticket {
  does:
    return replacement
}

task finish_ticket(consume incoming: Ticket) -> Ticket {
  does:
    let replacement: Ticket = relay_ticket(consume incoming)
    return incoming
}
```

Assert the resolved binding identities in the ownership test. In both fixtures, the argument `consume incoming` resolves to the caller's parameter. In the misuse, the final return resolves to that same parameter. In the companion, the return resolves to the caller's new local. That local and the callee's parameter have the same spelling, `replacement`, and must resolve to distinct definitions. Check these relationships within each parsed fixture.

| Case | Required evidence |
| --- | --- |
| Retained reservation misuse | Plain and JSON check each exit 1 with exactly one H0801 at the original return, 23:5. The message identifies original and help cites 22:5. Compare the code, span, message, and help to existing run preflight for the same source. |
| One-line matched success | Change only return original to return returned. Prove the qualifying transfer was analyzed and there is no H0801. Plain and JSON check and the selected run match their baseline exits and output. |
| Renamed misuse and valid companion | Require exactly one H0801 in plain and JSON check at 15:5 in the misuse, with help citing the move at 14:5. The one-token companion exits 0 with no H0801 and is classified as checked. Freeze human and JSON runs with `--entry finish_ticket --args '{serial: 42}'` on the base. The misuse must reach H0801 and the companion must return the ticket with serial 42. Require byte-identical run streams and the same native exits on the candidate. |
| Retained valid round trip | Check still exits 0 with its existing warnings and stages. Run still returns ID 42 and both expected outcomes. Independently pin the dedicated ownership report's unavailable status and the two upstream unchecked expressions. The round trip is outside the new straight-line projection. |
| Eligible-looking misuse with an upstream blocker | Add an uncalled sibling with one verified full-type unchecked expression. Demonstrate that the unchanged ownership report is unavailable for the otherwise qualifying misuse. The new projection preserves the baseline check output and exit with no H0801 or generic ownership error. Remove that blocker on the same source to recover the H0801 finding. |
| Earlier error conflicts | Combine the misuse separately with a baseline H0601 or H0606 error, a real reachable H0907, and an H0646 error. Require the existing winning errors, diagnostic contents and order, exits, and stages. Clear each earlier cause independently and require the eligible H0801 to appear. The H0907 fixture must use a valid default app entry and reach the undeclared typed failure. |
| Scope boundary | Include one branch-body or app-local old-binding case already owned by the dedicated report or interpreter. Preserve baseline ordinary check output and exit. Keep dedicated ownership and interpreted run outputs byte-identical for the covered controls. |

### Release timing prerequisite

Ocean accepted the two serial release timing batches on the pinned, unmodified evidence base.
The timed executable used Rust 1.99.0 on Windows x64 MSVC and was built with
`cargo build --locked --release --bin hum` in a dedicated scratch target.
Executable SHA-256: b949e1d8deb99b8a3f877c1c7a37b3c1142e45aef91667b068f4a8ba4b2e2359.

Each batch warmed the six inputs once and then recorded six fresh-process samples per input.
Both retained the first capture's exits and raw stdout and stderr hashes for all 84 invocations.
The recorded host-load screen flagged neither batch. The examples directory stopped at resolve
with eight existing errors. The scratch receipts preserve exact commands, input and toolchain
pins, wall times, host samples, and raw streams.

- Batch 1 receipt SHA-256: 8a422c74dcb136129248a1e1869db637132676cc80c9160aee3e64a2e0050741.
- Batch 2 receipt SHA-256: cd069e51c95afb54187015f5e546f898e8cc2485b325c18f6420d1dd567bff22.
- Cross-batch verification SHA-256: 3f27062285a047022f5296673f670cd876c337c8b669f52e26284780751956e8.
- Original control and timing capture SHA-256: 9a84077038928bf00853850241be63d89d3d3de30ea32dab5bfcaa1ad2ed2478.

Before the first implementation edit, verify that the approved receipts, executable, fixture
bytes, and relevant compiler inputs still match.

Compare candidate whole-check timings using the same release settings and input bytes. Show that unrelated inputs skip the new ownership work. Report the cost of any repeated upstream work on eligible inputs. Bring a material editor-loop regression or a need for broader reuse to review.

Run the existing focused ownership and Decision 0030 CLI tests and the applicable local gates on the exact candidate. The known path inventory projects to hosted Full on Windows and Ubuntu because tests/cli_decision0030.rs is unlisted in the current routing registry. Do not change the route. Evaluate the separate local Full requirement under AGENTS.md for the final diff and measured scope. No hosted run is authorized by this draft.

## Decision and evidence gates

The independent reviewer checks the exact scope, occurrence identity, earlier-error conflicts, checked versus unavailable controls, and clean-check cost. Ocean approves the Work Order scope and any separately proposed expansion. A change that would reject unavailable analysis or alter interpreter admission needs a separate decision.

The original reservation ownership and runtime receipts retain their original compiler pins.
The replay and release receipts distinguish observed baseline behavior from candidate acceptance.
Issuance changes Work Order records only and projects to Language on Windows and Ubuntu with
Work Order boundary validation and Ubuntu's exhaustive canonical seal. Recheck Main Full health
and exact integration provenance at the applicable publication and merge gates.

## Current authorization gate

Item A shipped in PR #103.
Merge commit `389c32bcc0c165c9abf92fd1b2dbda24bf9c8e03` matches reviewed tree
`d51ecf843cf06076b2e7f86913402b081fc3e858`.

PR Full `47274148917/1` passed on Windows and Ubuntu for integration
`d3463d6f84b10ff7f26f55ef80d3b3d17734bb5e`. Ubuntu's exhaustive canonical-seal
evidence and `Hum required validation` passed. GitHub Actions App `15368`
published the required check.

Post-merge CI `47280135428/1` passed Full on the merge commit on Windows
(job `144863438053`) and Ubuntu (job `144863437729`). Ubuntu's exhaustive
canonical-seal evidence passed.

Item A is complete. WO34 remains active. This record authorizes no new work.
<!-- workorder-current-authorization-gate:end -->
