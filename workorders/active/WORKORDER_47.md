# Hum Work Order 47 — Match explicit-entry capability preflight to admission

Date: 2026-12-15
<!-- hum-active-workorder:v1 -->
Status: ACTIVE — Item A completed in PR #147.
Owner: BDFL (Ocean).

## Starting point

On the WO46 closeout, `hum run case.hum --entry parcel_fee --args 2`
exits 2 with empty stdout and the following stderr, terminated by one LF.

```text
runtime trap: diagnostic invariant failure: MissingPriorOccurrence
```

In the frozen 21-line source, `parcel_fee` is pure. The app starts at
`preview_slot`, which calls `sample_slot` without declaring the required
`clock.replay` budget. That missing declaration must still block the app.

After the whole-source checks, `execute_run_command` in `src/main.rs`
uses `capability_root::entry_diagnostics` for an explicit entry. A pure
probe therefore brings no capability occurrence for the disjoint app
error. `Interpreter::run` in `src/run.rs` asks to consume the app error
anyway. The exact-match collector correctly rejects that request.

PR #144 fixed the identity of ordinary callees. PR #145 recorded WO46
Item A complete and left WO46 solely active, with no further authority.
This proposal covers only the separate occurrence failure.

## Item A — Check the selected capability closure

The entire future implementation allowlist is two regular 100644 files.

- `src/run.rs` — change only capability preflight in `Interpreter::run`.
  Keep entry selection and exact whole-source Path checks first. For
  `Some(entry)`, call the same `capability_root::entry_diagnostics`
  producer as CLI admission on the same program and selected root. A
  direct runner must still return that producer's refusal before dispatch
  or adapter use even without prior CLI admission. For an admitted pure
  entry, continue without requesting disjoint whole-app capability
  occurrences. For `None`, retain exact whole-app capability occurrence
  consumption in both default app and single-task modes.
- `src/main.rs` — add only the production command regression
  `tests::explicit_entry_scopes_capabilities_but_keeps_global_path_checks`.
  Exercise loading, command composition and dispatch through the real
  runner. Leave CLI admission and all other production code unchanged.

Keep decision 0017, global source checks, the Path gate, capability
closure and enforcement, resolver-owned callee identity, reachable checks,
operator policy, effect reporting and adapter behavior intact. Preserve
diagnostic order, severity, projections, locations, related spans and help.
Keep exact prior-occurrence identity, seals and single consumption.
Never catch or suppress the invariant, manufacture an occurrence, accept a
code-only match, omit a required refusal or special-case a fixture. No
changes to syntax, diagnostic allocation, root selection, grants, dependencies,
validation, routing or other files. Keep fixtures and receipts in scratch.

## Frozen evidence and scope

The reference packet is `wo46-occurrence-revalidation` in owner scratch.
Verify the following pins before reuse.

| Reference | Pin |
|---|---|
| PR #145 merge | `9330a42d0bbcb1a139b1c134cfcc60dd8709de84` |
| Base tree | `9e597616da8f9b8f8f019687790f9d6249ea92de` |
| Reviewed scratch tree on that base | `b7b07a38efd4afb89385d2365e230e62793303ce` |
| `candidate.diff`, 5,902 bytes, SHA-256 | `bae4950698ec5146fe0ca16016832e302744223220d8953e79f6d084557048bb` |
| `evidence/acceptance.json`, SHA-256 | `1423f1728dba4b07e57d9dcf3ac8aac13d4cf114fe5f14c8e37e7432e925d10e` |
| `review/REVIEW.md`, SHA-256 | `06eba019dfb7ad819b34cf59e869ac8da87f12b4066f865b8886aff9261e16c2` |
| `frozen/plan.json`, SHA-256 | `670caa0edcc786919c2e6a7e2fc352ef028148e4b87d996aa71d28d79664d013` |
| Original 147-case `frozen/acceptance.json`, SHA-256 | `ff8954e93440b6707acd74cce8be60c2e0aac49bc9bb84464410b2d771cfeea0` |

The plan binds source bytes, relative paths, argument order, expected
exits and both stream digests. Use the packet's `frozen/bytes` for raw
comparisons. Preserve the packet. Its release images and independent
ACCEPT cover only the reference tree. The pre-#144 repair is historical.

After issuance lands and Item A receives separate approval, verify the
issued base and tree, then reconstruct the unchanged patch there. Export
the raw binary full-index diff without renames, text conversion or external
diff drivers. Require the same hash and paths. Pin the new tree and both
file blob IDs. Stop on drift. Revalidate on that base and obtain fresh
independent reconstruction and review before any commit decision.

## Acceptance

### Reproduce and discriminate

1. Build clean and candidate Windows releases from their intended checkouts
   with matching toolchains and settings. Use
   `cargo build --release --locked --offline --bin hum` with separate
   fresh targets. Pin both source trees, compiler images and build receipts.
   Reproduce the exact trap above on the clean release using
   `inputs/denied/case.hum` as `case.hum` in its fixture directory.
   Stop if the baseline differs. Keep the expected outcomes frozen.
2. Run the named CLI regression with only its test addition on base
   production code. Require an actual failing assertion comparing
   `Trap("diagnostic invariant failure: MissingPriorOccurrence")` with
   `Success("6")`. Run the identical selector on the candidate and require
   one passing test. A build failure or an empty selection earns no credit.
   Observe both fee values, no adapter calls and no authority events.
   Verify refusal before dispatch and direct-runner rejection of impure
   `preview_slot` with H0620.
3. Replay the identical commands on both builds. Save raw stdout, stderr
   and exit per invocation, including refusals. Compare every result to
   its frozen side and compare both releases directly. Never regenerate
   expectations from the candidate.

### Original 147 invocations

Require 147/147 baseline matches and 147/147 candidate matches. Only the
18 marked `parcel_fee` probes may change. Each must lose the exit-2 trap.
The other 129 must retain byte-identical stdout and stderr and the same
exit, including all 29 effect checks, warnings, stage lists and routes.

- With no grant, inputs 2 and 9 return `6` and `13` respectively in the
  denied, isolated and repaired sources. Human results have one trailing
  LF, empty stderr and exit 0. Structured results match the isolated
  success bytes, exit 0, with empty program output bytes and authority
  events.
- On the denied source, whole-file check and default run keep H0618 at
  14:14. Preserve the structured check order H0101, H0105, H0107, H0109,
  H0301, H0618 and final stage `capability_root`. Direct `preview_slot`
  and `sample_slot` keep H0620 at 12:3 and 5:3 respectively. Preserve the
  declaration at 7:7 and caller route at 14:14. In the original held
  fixture keep check H0618 at 53:23 and direct caller H0620 at 42:3.
  Each refusal keeps its sole error, exact rendered evidence and exit 1.
- Explicit entries get no grants or replay ticks. For default-app probes,
  only the 12 frozen commands already containing `--allow clock.replay`
  may use that exact allowance with their original arguments, including
  the two exhausted queues. Keep both tick-only no-grant refusals unchanged.
  No real clock, new grants, broader inputs or authority experiments.
  For each legitimate and repaired series, match, different-match and
  first-wins succeed. Reversed, exhausted and no-grant refuse. Preserve
  every byte and exit in both series.

### Separate controls outside the 147

- All three global Path probes retain exactly one H0629 at 12:33 and
  exit 1 for check, explicit fee and explicit preview. The duplicate Path
  parameters on the start task take precedence over the capability
  refusals and prevent execution.
- Require all 37 landed #144 outcomes unchanged, including checks,
  resolver reports, default entry, unique names and direct helper probes.
  Follow the resolved call to app-local `board.price` and observe `27`
  from `quote` in both orders and after location shifts. Verify the call
  and target sites below. Keep all five reversed-and-shifted probes
  unchanged in addition to the 37.

| Case | Call | Local declaration | Explicit quote |
|---|---|---|---|
| Original | 20:14 | 14:3 | 27 |
| Reversed | 15:14 | 9:3 | 27 |
| Shifted | 23:14 | 16:3 | 27 |
| Reversed and shifted | 17:14 | 10:3 | 27 |
| Ensures 27 | 22:14 | 14:3 | 27 |
| Ensures 42 | 22:14 | 14:3 | One H0703 at 20:7, empty stdout, exit 1 |

- Preserve the observed ambiguous direct `--entry price` outcomes, 42
  in the original order and 27 when reversed. Define no new tie-breaker.
  In the two mixed controls, the clean sibling case stays at 27 and the
  disjoint denied sibling changes from the exact trap to 27. Returning
  the outer 42 fails acceptance. Count this correction separately.

Together the plan contains 194 invocations per build. Report each suite
separately so the mixed case cannot conceal drift in the original 147.

## Sequencing and validation

1. The BDFL approved sequencing this record-only rotation immediately
   after PR #145 under `AGENTS.md` lines 336–351. This ruling applies only
   to this rotation. It waives no validation and grants no Item A authority.
   The accepted WO47 draft has SHA-256
   d988b88f5785597aff28efeec8aec5c2051e0d6e60978753c3705e3fee4fb17f.
2. A separately approved record-only rotation would move WO46 to
   `workorders/closed/WORKORDER_46.md`, removing only its active-marker
   line. Add `workorders/active/WORKORDER_47.md` with the sole marker at
   line 4 and Item A pending. Verify both trees, byte preservation, sole
   discovery, the discovery controls, diff whitespace, text hygiene,
   public and release readiness, and the complete 153-case boundary
   suite with its internal deterministic comparisons. Obtain independent
   review. Successor issuance has status classification
   `full / no_status_transition` under `AGENTS.md` lines 448–453.
   It cannot take the status-only shortcut. The three regular path
   changes select **Language plus Work Order boundaries** on Windows and
   Ubuntu under decision 0025 and its amendment.
3. The exact Item A pair selects **Compiler** on both platforms, without
   a boundary trigger. The Runtime rank for `src/run.rs` combines with
   the Compiler rank for `src/main.rs`, even for test-only changes there.
   Require focused positive and negative selectors for the new regression,
   #144 identity and exact occurrence corruption controls. Run
   `cargo check --all-targets`, the root suite including the three CLI
   targets, whitespace, hygiene and readiness checks, and the local
   Compiler profile including front and corpus. Inspect actual groups,
   selectors, exits and terminal output separately from policy fixtures.
4. Keep standing pre-push gates on both paths. Verify
   `cargo fmt --all -- --check`,
   `cargo clippy --workspace --all-targets -- -D warnings`,
   `cargo test --bin hum` and `tools/test_ci_policy.ps1` on applicable
   inputs. Hand-run any added or changed Session AB assertions. Neither
   scope changes one. Recheck real inventories with accepted-base
   `tools/check_ci_policy.ps1`. Its decision 0025 rules control over
   older blanket Full descriptions in `docs/TESTING_STRATEGY.md`.
5. Local Full is not mandatory for either bounded change under
   `AGENTS.md` lines 195–220. Neither changes validation, classification
   or the parser, and neither is a release or tag. The runtime change
   affects only which existing capability check runs at preflight.
   **Laptop Full remains BLOCKED** under Windows PowerShell 5.1 Restricted,
   without exception or credit. No earlier exception carries forward.
   If impact expands or Full becomes mandatory, stop for the owner.
   No policy change or hosted substitute is authorized. The separate
   local exhaustive producer follows the material-change and release
   triggers in those lines. Both normal hosted routes require all
   14,226 Ubuntu exhaustive pairs.
6. Keep normal hooks, separate owner approvals, draft publication,
   auto-merge off and branch protection. Before push, readiness and merge,
   recheck the newest eligible scheduled or dispatched Main Full live
   under decision 0023. Require both platforms green within 30 hours of
   creation, Ubuntu exhaustive and required cleanup. No older fallback.
   Before readiness and again before merge, verify actual automatic work
   and `Hum required validation` from App 15368 on the exact base, head,
   integration parents, SHA, tree, run and attempt. Guard the merge with
   the reviewed head and verify landed parents, tree, diff and automatic
   post-merge validation on both platforms. Stop on missing, stale,
   pending, failed or misbound evidence.

## Current authorization gate

PR #147 aligned interpreter capability preflight with admission for the
selected explicit entry. In the denied source, `parcel_fee` now returns
`6` for input `2` and `13` for input `9` without grants. The production
CLI regression reproduced `MissingPriorOccurrence` on the baseline and
passed with the fix.

Independent review accepted the two-file patch. Each release matched all
194 frozen expectations. Of the original 147 cases, 18 fee probes lost
the trap and 129 kept identical output and exits, including all 29 effect
reports. Whole-file check and default run retained H0618 at 14:14.
Direct preview and helper probes retained H0620 at 12:3 and 5:3.

The three global Path probes kept H0629 at 12:33 ahead of capability
errors. All 37 PR #144 identity cases and five additional shifted cases
were unchanged, including the H0703 refusal at 20:7 for `ensures 42`.
In the two mixed cases, the clean sibling still returned `27` and the
disjoint denied sibling now returned `27` instead of trapping.

The protected merge used `c3d2c42eeb57652e849313c964c65f34c809531c` as
first parent and `b4a4d1845d61e98dcdca5985eca2c51a619a4469` as the exact
head guard and second parent. The tested integration
`79ec0dae2f834e14452e919f60ec37a155ed20c2` and landed merge
`44018deb90ebaaa0c172121b8930e63556e946b5` share those parents and
tree `d528df05dce2ff2cc7aa80d2d2de00403610e53a`. Only `src/main.rs` and
`src/run.rs` changed. The 5,902-byte diff matched the reviewed SHA-256
`bae4950698ec5146fe0ca16016832e302744223220d8953e79f6d084557048bb`.

Automatic PR run `49735048434/1` passed Compiler validation on Windows
(job `153210145042`) and Ubuntu (job `153210145136`). GitHub App `15368`
reported `Hum required validation` passed in job `153228456647` for the
exact base, head, integration, tree, run and attempt. Automatic post-merge
run `49742085519/1` passed on the landed SHA on Windows (job
`153232906922`) and Ubuntu (job `153232906474`).

All four jobs passed all nine Compiler groups and ran
`tests::explicit_entry_scopes_capabilities_but_keeps_global_path_checks`.
Step 8 reported success after hygiene and step 28 confirmed completion.
Earlier policy-control output was excluded. Both Ubuntu jobs passed all
14,226 exhaustive canonical-seal pairs in step 15.

Main Full `49671823766/1` passed on both platforms within 30 hours of
creation at merge. This is historical evidence only. Recheck the newest
eligible Main Full before each later push, readiness change and merge.

Item A earned Compiler credit only. Laptop Full remains **BLOCKED**
without exception or credit.

Item A is complete. WO47 remains active. This record authorizes no new work.

<!-- workorder-current-authorization-gate:end -->
