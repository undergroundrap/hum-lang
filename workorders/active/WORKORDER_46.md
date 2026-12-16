# Hum Work Order 46 — Keep explicit calls on the resolved task

Date: 2026-12-15
<!-- hum-active-workorder:v1 -->
Status: ACTIVE — Item A completed in PR #144.
Owner: BDFL (Ocean).

## Starting point

PR #142 closed out WO45 Item A on `14ceca95e27846af7c7e1da7d01c0f0b3d6f8cf5`,
tree `eec2c5efe707b606317184a96ebc5bcd88069ce6`. This rotation archives WO45.
The accepted WO46 draft has SHA-256
e1fa31764d54d4bfb03015c1f2033c8094cd947495cf1eecaab1301580644671.

In the minimal example, file-level `price` at 1:1 returns 42. In app
`board`, local `price` at 14:3 returns 27. The resolver binds the call
at 20:14 in `board.quote` to that local declaration. The clean executable
prints 42 for `hum run case.hum --entry quote`. A direct probe has no
active app. A second search by spelling can therefore run the wrong body.

## Item A — Use the admitted callee for ordinary explicit calls

Limit the future implementation to the following two regular 100644 files.

- `src/run.rs` — bind ordinary call uses to live tasks for explicit-entry
  reachability and execution. Keep the binding within the same immutable
  program and resolver snapshot.
- `src/main.rs` — production CLI regression tests only. Leave CLI behavior
  and admission code untouched.

For a uniquely selected explicit root, follow the resolver-owned caller and
callee identities used by CLI admission through every ordinary call. Bind
the active caller and the call use to the actual target declaration. Source
positions and the use's spelling may locate bound references within that
caller. Never select the declaration by bare spelling, file order, coordinates
alone or an ID from another report. Repeated matches must agree on the live
target. Missing or inconsistent evidence must never retry a global lookup.
Keep tasks with unnamed parameters eligible as callers and targets even when
absent from callable-value analysis.

The resolver derives its call edge from the callee reference in
`src/resolve.rs` (2344–2425). Compare the edge consumed by
`src/capability_root.rs` (1404–1467), the reachable task and the executed
body. These are evidence sources. Do not change either producer. Preserve
decision 0017, direct probe mode, root selection, default app and single-task
behavior, builtins, callable-value priority and left-to-right evaluation.
Do not choose a tie-breaker for ambiguous direct `--entry price`.

Preserve whole-source and Path checks, capability enforcement, grants,
diagnostic producers, occurrence consumption, ordering, locations and the
effect report. No new permission, authority experiment, syntax, diagnostic,
flag, dependency, CI change or other file. Keep fixtures and receipts in
scratch. The extra resolver work on explicit calls has no measured cost
claim.

## Acceptance

### Production regression and identity

Use the exact reviewed patch below. On the clean runtime add only the
`tests::explicit_entry_runs_the_resolved_helper` regression and show that
its first assertion fails with 42 versus 27. On the candidate run that same
test and `tests::explicit_entry_reaches_the_resolved_helper`. Require both
selectors to execute and pass. Verify the reachable helper by live pointer
and resolver edge identity even when both bodies return 27. Distinct returns
and opposing postconditions must independently expose the executed body.
Do not infer admission solely from a number printed by the interpreter.

### Frozen release replay

Build clean and candidate binaries separately with matching native release
settings (`cargo build --release --locked --offline --bin hum`). Record
source and executable hashes. Replay the seven frozen sources and all 37
commands in the pinned plan, with identical relative paths and arguments
for each build. Save raw stdout, stderr and exit status per command. The
baseline must reproduce all 37. Exactly four results may change, all for
`hum run case.hum --entry quote`.

| Frozen case | Call → local target | Clean | Required |
|---|---|---|---|
| minimal | 20:14 → 14:3 | 42 | 27 |
| shifted | 23:14 → 16:3 | 42 | 27 |
| confirms27 | 22:14 → 14:3 | H0703 at 20:7 | 27 |
| confirms42 | 22:14 → 14:3 | 42 | H0703 at 20:7 |

Each integer is followed by one LF, with empty stderr and exit 0.
For `ensures result == 42`, require empty stdout, exit 1 and exactly one
H0703 at `case.hum:20:7`, byte-identical to that fixture's frozen default
refusal including help. The default refusal stays unchanged.

All other 33 outcomes must match the frozen bytes and exits exactly. These
include every check and resolve report, H0101 warning, default run, direct
helper probe and both unique-name controls. In the reversed order (`after`,
15:14 → 9:3), `quote` already returns 27. In a separate reversed and shifted
control (17:14 → 10:3), require 27 too. Preserve the observed bare
`--entry price` output in each order, including 42 in `minimal` and 27 in
`after`. These observations define no new root-selection rule.

### Discriminating controls

- Retain the 30 supplemental pure programs and their recorded expectations,
  including normalized call and declaration spellings, unnamed parameters,
  missing edges, equal values with opposing contracts and nested frames.
  Reversing the two failing arguments must move the first H0703 from 16:7
  to 22:7. A missing edge must never run an outer namesake.
- Require 27 for the transitive control, 81 for the nested same-line
  expression and 54 for two repeated calls. Preserve the recorded default
  refusals on the latter two. On both entry paths the independent malformed
  Path declaration must retain H0101 at 6:1 before H0629 at 9:26. Preserve
  existing H0618 and H0620 enforcement and precedence through the existing
  checks. Run the pure probes without grants or external effects.
- **Known failure outside the 37, zero passing credit.** In the separate
  `known/case.hum` control, `hum run case.hum --entry parcel_fee --args 2`
  still exits 2 with empty stdout and
  `runtime trap: diagnostic invariant failure: MissingPriorOccurrence`.
  Record this failure separately. Investigate any drift before proceeding.
  Never suppress the invariant or manufacture an occurrence. Exclude the
  separate repair tree `0a8a78b51d8d9f890b9667785de74e2d9a62e4e5` entirely.
  Its revalidation belongs to separate work after this identity fix lands.

## Reviewed evidence

These pre-issuance pins refer to the scratch packet
`hum-wo45-identity-fix/verified`. The tree below is the implementation
reconstruction on the WO45 closeout, never a rotation tree or a future
merge pin. Verify the packet before reuse. The verification receipt binds
the two releases, test logs, replay receipts, independent checks and local
gates. Retain the original packet unchanged.

| Artifact | Pin |
|---|---|
| Reviewed implementation tree | `5be163c2139f333b4ae8f1a4f1fc70248786a05e` |
| `candidate.diff` SHA-256, full-index binary diff, 15,306 bytes | `1de8fdea0253465f3cc8e65a6c4471c0d9280a2cf1acc99b014b9a41b51d7ca6` |
| `sealed/plan.json` SHA-256 | `6778e87a0ce001716f51744003839fa91f9eba3f86e412acf63bad333f03f89c` |
| `sealed/runs/trial-86EzEZ/receipt.json` SHA-256 | `6580d55438f30fa946d1acf6eedb9903f942a555b173a318b92328140d073075` |
| `runs/candidate-GJy6gd/receipt.json` SHA-256 | `e2127878b6c19ffb4df9d33ff1575581d8c32f58cf4448e63abff25c5b15a08d` |
| `review/REVIEW.md` SHA-256, independent ACCEPT | `fa44c1b567c1f6e14ff74bd0f398b0e7b719bd05e369d25daed65bcac3154628` |
| `evidence/verification.json` SHA-256 | `3a26d601fdb47cb002b840b3563c18eed98684cea3a27b4885e8300c7a63dbcf` |

After any separately approved rotation lands, verify its exact base and
tree. Only after separate Item A approval, reconstruct this unchanged
two-file diff on that base. Require the same raw diff hash, re-pin the new
candidate tree, repeat applicable acceptance and gates and independently
review the exact candidate. Stop on drift. Prior local results earn no CI
credit.

## Validation and sequencing

1. The BDFL approved sequencing this record-only rotation immediately
   after PR #142 under `AGENTS.md` lines 336–351. This ruling applies only
   to this rotation. It waives no validation and grants no Item A authority.
2. The rotation must move WO45 to
   `workorders/closed/WORKORDER_45.md`, remove only its active-marker line
   and add `workorders/active/WORKORDER_46.md` with the sole marker at
   line 4 and Item A pending. Verify both trees, byte preservation and
   discovery. Require independent review, whitespace, text hygiene, public
   and release readiness, discovery controls and the complete 153-case
   Work Order boundary suite with its deterministic comparisons. Successor
   issuance has status classification `full / no_status_transition`, so
   no status-only shortcut applies. The accepted fixed CI profile for the
   three regular path changes is **Language plus Work Order boundaries**
   on Windows and Ubuntu. Recheck actual inventory before relying on it.
3. For Item A require focused positive and negative checks, diff whitespace,
   hygiene and readiness, `cargo fmt --all -- --check`,
   `cargo check --all-targets`,
   `cargo clippy --workspace --all-targets -- -D warnings`,
   `cargo test --bin hum`, the root suite including the three CLI targets,
   `tools/test_ci_policy.ps1` and the local Compiler profile including front
   and corpus. Inspect real selectors and completion output. Preserve all
   applicable standing checks including manual replay of any changed
   Session AB assertion. None changes here. Require independent review of
   the full producer-to-consumer path. The exact pair selects **Compiler**
   on Windows and Ubuntu without the boundary trigger. The accepted policy
   ranks `src/run.rs` Runtime and `src/main.rs` Compiler even for tests.
   Both normal hosted routes include Ubuntu exhaustive (14,226 pairs).
4. Under `AGENTS.md` lines 195–220, the local Full triggers do not apply
   to these bounded changes. The implementation corrects the consumers
   of an existing binding, preserves admission policy and leaves validation,
   classification and the parser untouched. No release or tag is proposed.
   **Laptop Full remains BLOCKED** under the recorded Windows PowerShell
   5.1 Restricted policy. No exception or Full credit applies. If impact
   becomes unbounded or any Full requirement arises, stop for a separate
   owner decision. No policy change or hosted substitution is authorized.
5. Follow decisions 0023 and 0025, the accepted-base classifier,
   `docs/TESTING_STRATEGY.md` and the existing workflows. Keep all
   applicable standing gates. Before each separately approved push,
   readiness change and merge, verify the newest eligible scheduled or
   dispatched Main Full on both platforms, successful and at most 30
   hours old from creation, including Ubuntu exhaustive and required
   cleanup. Never fall back to older green evidence. Before readiness and
   again before protected merge verify the actual automatic jobs and
   `Hum required validation` from App 15368 for the exact base, guarded
   head, integration parents, SHA, tree, run and attempt. Keep auto-merge
   off. Use normal hooks and protection, guard the merge by exact head,
   verify landed parents and tree and confirm both automatic post-merge
   jobs. Missing, failed, pending, stale or misbound evidence stops progress.

## Current authorization gate

PR #144 landed the explicit-entry task identity fix through branch
protection. The first parent was `56fc7cb07b26760261e148e7af1976ebb3073b48`.
The merge used the reviewed head `99674d603122ec56f01518c7db85fff524295def`
as its guard and second parent. The tested integration
`cb3a89a0a3b4dfedd6fd2fdf2d0cb328e93fc6ae` and landed merge
`b0cef195a65f5f7281dc886ba09d2e0e7b529ad1` share those parents and
tree `baa5df8dc3871bf34b2c5687fadde08e9f87fd3e`. Only `src/main.rs` and
`src/run.rs` changed. The 15,306-byte diff matched the reviewed SHA-256
`1de8fdea0253465f3cc8e65a6c4471c0d9280a2cf1acc99b014b9a41b51d7ca6`.

Automatic PR run `49631468453/1` passed Compiler validation on Windows
(job `152853579638`) and Ubuntu (job `152853579822`). GitHub App `15368`
reported `Hum required validation` passed in job `152874938896` for the
exact base, guarded head, tested integration, tree, run and attempt.
Automatic post-merge run `49666874032/1` passed Compiler validation on
the landed SHA on Windows (job `152980188350`) and Ubuntu (job
`152980187918`).

All four jobs passed all nine Compiler groups and ran both regressions,
`tests::explicit_entry_runs_the_resolved_helper` and
`tests::explicit_entry_reaches_the_resolved_helper`. Step 8 reported
success after hygiene and step 28 confirmed the selected work. Earlier
policy-control output was excluded. Both Ubuntu jobs passed all 14,226
exhaustive canonical-seal pairs in step 15.

Main Full `49372518213/1` passed on both platforms and was within 30 hours
at merge. This is historical evidence only. Recheck the newest eligible
Main Full at every later gated transition.

Item A earned Compiler credit only. Laptop Full remained **BLOCKED**
without exception or credit. The separate `MissingPriorOccurrence` control
still failed with exit 2 on both releases and earned no passing credit.

Item A is complete. WO46 remains active. This record authorizes no new work.

<!-- workorder-current-authorization-gate:end -->
