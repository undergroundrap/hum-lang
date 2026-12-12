# Hum Work Order 41 — Session AQ source-only check

Date: 2026-12-11
<!-- hum-active-workorder:v1 -->
Status: ACTIVE — Item A completed in PR #129.
Owner: BDFL (Ocean).

## Evidence and predecessor

WO40 Item A is complete. Its closeout landed in PR #127 on the base and tree below. Post-merge validation run 48843026899/1 passed on Windows (job 150187824219) and Ubuntu (job 150187824759).

Independently accepted unissued draft SHA-256 bab9bb30d5b592a4f8d9beded52570020db5d7444f7064e63361687d2d89b5a8.
Independent review SHA-256 a81f5c1be7929e87d5bd46df4e5f5c4fbfffde39e99add12134e12e28b4195bd.
The rotation preserves the accepted technical body and substitutes the Item A hosted Full route below for the draft’s local Full plan.

## Base and purpose

Pin live Hum `main` at `50a4a64cf21c3f7e76ed6e454f35e5c2d24d52bd`, tree `06237c8b0ab827f91eadab910256487478770997` (WO40 closeout and the sole active order on this base). Reverify live `main` and these policy pins before asking for issuance. A later approved rotation has its own reviewed base, tree and gates. Re-pin Item A on its issued base before implementation and recheck this contract against that base.

Give maintainers a fast local answer for PR #126's Session AQ main-source assertion. The hosted Ubuntu compiler corpus failed on tree `3e28f83099c4ed625a5d001fe6a3ca3fc59594ad` in validation run `48717207199`, attempt 1, job `149754689744`. The early `#[cfg(test)]` in `src/main.rs` caused the current production-source slice to omit the graph and occurrence-transport evidence further down the file. The accepted repair relocated the test observation so those facts survived the unchanged assertion. The historical assertion message is `Session AQ main must retain graph validation and add only the canonical runtime occurrence transport over load_program authority`.

## Item A command and exact file allowlist

Run this command from the Hum checkout in PowerShell 7.

```powershell
pwsh -NoProfile -File ./tools/check_all.ps1 -SessionAqMainSourceOnly
```

| Repository file | Authorized purpose |
| --- | --- |
| `tools/check_all.ps1` | Move the existing contiguous Session AP/AQ main-source block from the `$ApMainProductionSource` assignment through the AQ throw to one parameterless private function, `Assert-HumSessionAqMainSource`. Replace the old in-place block at the same slot with one direct call. Add the explicit source-only switch and admission described below. |
| `tools/test_ci_policy.ps1` | Verify source-only route admission and the two calls to the shared owner. Update only the affected corpus body digest and add the shared owner's exact digest and rejection controls. |
| `docs/TESTING_STRATEGY.md` | Put the exact command, owning function and input, exit meanings, and evidence limits in the compiler validation guidance. |

Keep one copy of the old block's statement text, order, regex, forbidden-collector checks and three required anchors. `Get-AqRustProductionSource` keeps its existing callers and behavior. Preserve the exact failure text and the corpus throw behavior. The corpus call stays after the existing predicate-ownership check and before `$ApCoreValidationNeedle`. The other AP/AQ, Core/IR, F4 and runtime checks stay in order. Both callers establish the checkout root for the relative read. The corpus call relies on its existing caller scope. The focused caller establishes and restores its own location, with preparation and output handling outside the shared assertion.

Admit the switch explicitly before the first native-tool resolution (`$Cargo = Resolve-Tool ...`) and before script imports, toolchain initialization, capture, environment changes, builds or tests. Keep `EvidenceTier` names and default and the existing routing text and predicates. Reject an explicit `-EvidenceTier`, `-PhaseDiagnostics` or nonempty `HUM_EVIDENCE_RECEIPT` paired with the source-only switch. The mode uses only the PowerShell process and reads the checked-out `src/main.rs`. No Git, Cargo, Rust, Hum, test process or subprocess is needed. It must not write phase markers, evidence receipts, selector credit, or corpus, profile or Full success text. Scope the success message to `Session AQ main source audit passed (source-only)` and exit 0. An assertion rejection emits the existing diagnostic text on stderr and exits 1, as the corpus does for that assertion. Missing, unreadable or unusable source, invalid combined arguments or unexpected operational errors emit `Session AQ source audit UNAVAILABLE` with a reason on stderr and exit 2. An absent script or syntactically unloadable script must fail nonzero through PowerShell itself, with no success output.

Exclude compiler, parser, diagnostics, workflow, route registry, capture, runner, Work Order and Truth Harness changes from Item A. A required fourth file or a source audit rule change returns for scope approval.

## Frozen acceptance

Use the candidate's supporting script and shared owner with exact historical `src/main.rs` bytes staged in distinct scratch roots. Retain the full historical commit, tree, source blob and raw hash. The old commits do not have the new switch. The candidate landed-base case runs from the exact candidate checkout on the re-pinned issued base. Check the command's native exit and raw output, and compare to the existing corpus assertion's message and outcome using the unmodified block. Preserve the original checkout bytes and keep the historical test fixtures in scratch.

| Input | Exact commit and tree | Expected |
| --- | --- | --- |
| PR #126 original | `e44643476beb082d7099ac38e76d53357642ee79` / `3e28f83099c4ed625a5d001fe6a3ca3fc59594ad` | Exit 1, exact AQ diagnostic on stderr, no success or evidence credit. |
| PR #126 repair | `4d93546e738fb31a1b199e3ed09a51bdebd4dacc` / `610b4bbb663dff844600e95fcf99588114529718` | Exit 0, source-only pass. |
| Landed WO40 closeout | `50a4a64cf21c3f7e76ed6e454f35e5c2d24d52bd` / `06237c8b0ab827f91eadab910256487478770997` | Exit 0, source-only pass. The repaired and closeout `src/main.rs` bytes are identical. |

Keep the shared block's existing forbidden-collector AP rejection ahead of its AQ missing-anchor rejection. Use a scratch control that trips both and compare the first message with the original block. Exercise missing and unusable `src/main.rs` (directory or unreadable file) and incompatible switch combinations. Require exit 2, an unavailable message with the cause, and no success text. On both pass and rejection, run with no usable compiler toolchain (for example, PATH sentinels and isolated Cargo/Rust homes) and verify the process tree has no children, no recorded tool invocations, and no new target, marker or evidence files. Limit `pwsh` process creation to the external timing harness. Repeat the documented command from a fresh no-profile shell using only the documented owner/path, command and limits. Require treatment of source-only output as no corpus result, hosted Full result, Windows PowerShell 5.1 capture evidence or merge approval.

Record monotonic time to the first actionable line, with raw stdout/stderr, shell version and per-sample results. Measure at least five fresh-shell starts and five repeated calls in an already-started no-profile shell for each pinned fixture, with the same candidate script and declared host/cache conditions. Report medians and ranges separately rather than imposing a threshold from one laptop. Scratch prototype on the exact closeout measured a 692.2 ms fresh-process median (659.5–782.7 ms) and a 231.2 ms warm-shell median (216.8–455.8 ms). OS caches stayed in place. The prior exact old-head cold replay rejected in 907.1 ms on its first fresh process and 739 ms at the median of three. These measurements describe the scratch prototype. Candidate timings remain pending. The previous replay receipt is `../hum-session-aq-local-check/replay-PXySNU/receipt.json` (SHA-256 `b98e0b613fa45dcc1a7fa54e70f5708635b6cd62b6ad8600cd7ca7812e9905df`). The supplemental receipt is `prototype-latency-9L4y7U/receipt.json` (SHA-256 `5b93e7ea8b7ea34bf5ffcc872530eafbf72e535ab23a75332e4dee81c7001121`).

## CI-policy and evidence inventory

| Owner on pinned base | Affected assertion or binding |
| --- | --- |
| `tools/test_ci_policy.ps1:1196–1215` (`$SharedDefinitions`, `$SharedMain`, `$SharedReturns`) | Add ownership for exactly one top-level shared AQ function. Add structural checks for the separate early explicit switch, mutual exclusion, one direct helper call, terminal result on each path, and zero route to native tooling or evidence writes. The early switch is outside the legacy main `try`, preserving its one owner, original fixed-profile/Wo25 return positions and existing exit paths. |
| `tools/test_ci_policy.ps1:1231–1409` (core owners, phase markers, ticket/split routes, ledger and corpus editor binding) | Keep all existing assertions and consumers, including `Assert-FullHumDevCoverage`'s unique unconditional `cargo test -p hum-dev --all-targets` immediately after the root tests phase and its nine coverage corruption controls. No added phase marker, selector, profile, full part, receipt, restoration work, ledger text or editor fixture call. Verify the existing count, scope, order, ticket admission, corpus compiler identity and footers still pass. |
| `tools/test_ci_policy.ps1:1501–1516` (transitive language/runtime/privacy ownership and AQ scanner count) | Retain all current direct-call assertions and three `Get-AqRustProductionSource` calls in the corpus. Add a unique direct corpus call to the shared main-source owner and guard its original predecessor/successor slot. |
| `tools/test_ci_policy.ps1:1571–1593` (`$CompilerBodies` and omitted-body control) | Recompute only `Invoke-HumCompilerCorpusChecks` from base `6a707093921c181bf9a85a1104c7ffb09cdf6b6418ce52b9a3faaa1ff9f31e25`. Add the new helper body digest and apply the same omission rejection. Independently compare the moved block with the original canonical LF slice SHA-256 `05a458bc4512d02cff13545d69198a1fd6f3385b9b388b338cabd027eb523609`. Retain the five other body pins, including `Get-AqRustProductionSource` (`51fe78de6bd0fe820c67ca238ed344ed8f45a12f9d74b34b8109d9a9ac6ac379`) and compiler front (`ecbf1bc3a9143b7ecc3cf71a6d1f9a297fe5bd55cc2a214790fac861f10259b9`). Candidate digests are measured after implementation and independently reviewed. |
| `tools/check_all.ps1:1593` and its `tools/test_ci_policy.ps1:1595–1610` dispatcher consumers | Keep the existing `EvidenceTier` `ValidateSet` count, exact admission/early returns, boundary invocation and 41 rejection controls. The new switch adds neither a tier nor a `ValidateSet`. Verify actual policy tests reject removal or reordering of either new call, weaker assertion/body replacement, fallthrough into build, and evidence-credit output or routes. |
| Other source consumers | Preserve the parser's 13 unique F4 audit arms (`src/parser.rs:15876–15901`), capture and authenticated PowerShell consumers (`tools/test_fast_evidence_capture.ps1:2010–2015` and the captured `check_all.ps1` checkpoint guards), and exact once-only Work Order boundary invocation (`tools/test_workorder_status_boundary.ps1:1059–1060`). No edits to these owners. |
| Optional report-only Cargo-list retention and phase consumer | The early switch must stay ahead of `Initialize-HumCargoListDiagnostics`. `Get-HumCargoListDiagnosticContext` (`tools/check_all.ps1:138–176`) records the actual validator byte length and digest in the unchanged source inventory alongside selector and Cargo files. Let those facts change naturally. Keep `tools/test_phase_diagnostics.ps1`'s ownership, initialization-before-Exhaustive, source/output-retention controls and exact source pins for `Write-HumPhaseMarker` (`e601afa49bbeb0f6d43bd3164fe4100a0aa17feac2b75f008d8d639a8d093ca6`) and `Invoke-HumPhase` (`4f11c16095dd105da5986dd0ff98a482500a37dfca4cc49097daee35c3cf0c60`). |
| Runtime-generated identity | Base `tools/check_all.ps1` SHA-256 `78970126b89f24cd6230bf5641fbe4ccd47afeefe4b83e24b51ff7e7192a4054`, `tools/test_ci_policy.ps1` SHA-256 `d83e2adc299632c4f21a59c0ca13c5d025e57e9a73d4d1b8eebaf78dac06fa64`, and `docs/TESTING_STRATEGY.md` SHA-256 `4ac88f92e9524fca45377e3dd57a53d88cc8d4fe8605907a0c02ade088b21087`. Record new per-path blobs, raw diff/tree and the actual workflow-generated configuration digest. `.github/workflows/ci.yml:707–709` hashes workflow bytes followed by `check_all.ps1` (base SHA-256 `01401bcc1b1e55399a511cd8ddf7b5ee4f587c1468186ce5aeed31cffcce6401`). Record the naturally changed configuration digest and exact tree/candidate binding using the existing workflow and `hum-dev` identity producer. There are no new schema, manifest, workflow or producer edits. |

Verify the existing execution routes on the exact candidate. `Invoke-HumFixedProfile` Compiler calls front then corpus. Language and Runtime retain their current selections. Standalone Full uses the original corpus phase with existing start/end handling. PR Full Windows and Ubuntu corpus companions still call that phase through `Invoke-HumFullCorpusPart` and pass their real compiler paths. Windows and Ubuntu split main and Windows mutations retain ticket ownership and their existing dispositions. Wo25 A/B/C/CMutation, typed `hum-dev evidence focused` (Wo25UnitC), Exhaustive and status mappings stay untouched. The production Fast capture launcher (`tools/run_fast_evidence.ps1`), fresh-clone preflight (`tools/check_clean_checkout.ps1`) and tag preflight (`tools/check_tag_readiness.ps1`) retain their existing entry points and success criteria. Exercise the new switch in the exact focused acceptance replay. It cannot substitute for any existing pre-push gate, workflow, receipt/ledger, required App or status-only route, or supply their credit. Use accepted-base classification to prove this three-file diff selects Full.

The standalone `tools/test_phase_diagnostics.ps1:20–32` reads fixed line slices. On this exact base the phase slice omits the closing brace of `Invoke-HumPhase` and exits 1 at line 32 with `Missing closing '}' in statement block or type definition` (`base-phase-diagnostics-receipt.json`). The script has no registered caller in the CI workflows or Full route on this base. Verify the unchanged marker and phase AST hashes and Cargo-list retention source contract independently of that obsolete bootstrap. Record the standalone script as already failing. Any need to repair it or add it as a gate returns for scope review.

## Item A draft publication and Full validation

Laptop Full is **BLOCKED** by the existing Windows PowerShell 5.1 `Restricted` policy. The saved WO40 run reached `cli::public_focused_evidence_resolves_authenticated_pwsh7` and its 5.1 child refused `tools/test_fast_evidence_capture.ps1` with `PSSecurityException` (`UnauthorizedAccess`). It exited 1 without a Full completion footer. The original `wo40-perf/local-full-repaired.json` SHA-256 is `7bd73092d985998c2106fa596197b62d5f1bacca98de882de2b1b17dc672c8d8`. The raw log SHA-256 is `302e9ffd85638e16ff687cda30a348066c9341f84f0a78e7b0c77ee8d831c8ab`. These receipts establish the laptop limitation on the historical run. WO41 candidate results remain pending. WO40's authorization remains confined to WO40 Item A.

1. After this rotation lands and its post-merge checks pass, pin the issued base. Item A implementation and later publication each require separate owner approval. Independently review the exact three-file candidate and pin its base, reviewed head, tree and diff SHA-256. Confirm that the same laptop policy still blocks local Full. Record local Full as **BLOCKED**, with the reason and receipt. Keep the source-only result separate.
2. The exception in this order covers only draft publication of the expressly approved WO41 Item A candidate. It permits a non-force push and a draft PR before a successful local Full run. First pass every other standing pre-push gate and Item A acceptance check on that exact candidate, including formatting, workspace all-targets Clippy with warnings denied, Hum binary tests, CI policy, applicable hygiene, exact assertion parity and the source-only no-launch/no-credit controls. Keep normal hooks. The pre-existing standalone phase-diagnostics bootstrap failure stays outside this item.
3. Before push, readiness and merge, verify the newest eligible scheduled or manually dispatched Main Full is successful on Windows and Ubuntu and no older than 30 hours. Missing, pending, failed or stale health stops progression. Use the automatic `pull_request` run in `.github/workflows/validation.yml`. Accepted-base classification selects Full for the exact three regular-file modifications because `tools/check_all.ps1` is Full-owned. This order grants no authority to apply `hum-full-validation` or to dispatch or rerun CI manually.
4. Before marking ready and again immediately before merging, verify that the live base and reviewed head are unchanged and that the tested integration parents, SHA and tree match the exact reviewed change. Verify workflow identity, run and attempt, actual Windows main/corpus/mutations and Ubuntu main/corpus success, and successful `Hum required validation` from GitHub App `15368` on that integration. A pending, failed, missing, skipped or mismatched gate blocks progression. Later readiness and merge require separate owner authority and normal branch protection with the exact reviewed head as the merge guard. After any authorized merge, verify the landed tree, post-merge CI on both platforms and the existing evidence boundaries.
5. Require these three exact executed output lines from the `Run Hum preflight` step of the **same Windows Full main job** for that run, attempt and integration:

   ```text
   phase_progress: wo25-unit-c-equivalence-powershell completed
   test cli::public_focused_evidence_resolves_authenticated_pwsh7 ... ok
   Windows Full part completed: main
   ```

   Retain the raw step log, its SHA-256, the job link, and the timestamped matching output lines with their SHA-256. Match actual output, excluding shell source, validator command echoes and proof-check strings. The third line is the Windows split-main footer. The standalone footer `All Hum preflight checks passed.` is not required of the split job. Historical output from WO40 is a shape reference only.

Keep execution policy, test selection, validation routing, check identity and branch protection intact. This route alters only the point at which a draft may be published. The required hosted Full set remains mandatory before readiness and merge.

## Current authorization gate

Item A shipped in Hum PR #129 at reviewed head
`e17050481b350899aa2fefeadc5c25050e376f66` on base `4839dbad8db7b531e2c9f099aa5edfec901e023e`.
Merge commit `6649ba7afbe8cf66d15d6e3012218a9766671bf7` matches the reviewed tree
`88e120506cd64e2951e4a6197f9dbbba8d9362c8`. The reviewed three-file diff has SHA-256
`857074e0967a91f10e2937b3b78ec0a70194669b6ff8e9623395be9ae3ce816b`.

Automatic PR Full `48934498741/1` passed on tested integration
`8ff270062873e0b36fe523954c017578df29b4f7` and that tree.
Windows main (job `150504488386`), compiler corpus (job `150504488000`),
and mutations (job `150504487946`) passed. Ubuntu main (job `150504488375`) and
compiler corpus (job `150504487979`) passed. GitHub App `15368` reported passing
`Hum required validation` (job `150512677945`) on the reviewed head.
The required job inputs record the exact integration and tree.

The Windows Full main job emitted all three lines in its `Run Hum preflight` step.

```text
phase_progress: wo25-unit-c-equivalence-powershell completed
test cli::public_focused_evidence_resolves_authenticated_pwsh7 ... ok
Windows Full part completed: main
```

The raw preflight step log has SHA-256
`2871eaa8434def826aadf168b0691aa6a15cfc6a664659e10d65885c50e4118a`. The saved timestamped lines have SHA-256
`a8c17b65fe4f8b3571c64ed504660b22ec3c117128012ee654410e045e5d136a`.

Automatic post-merge Full `48937530962/1` passed on the exact merge commit on
Windows (job `150514356795`) and Ubuntu (job `150514356620`).
Laptop Full remained **BLOCKED** by the Windows PowerShell 5.1 `Restricted` policy under this Work Order.

All 45 focused invocations matched the expected exits and output. The source-only
route launched zero child processes during the check. Fresh-process and warm-shell
median times to the first actionable line were 750.8 ms / 26.2 ms for the original
#126 rejection, 707.9 ms / 32.0 ms for the repair, and 634.6 ms / 30.6 ms for the WO40 closeout.
The exact-tree local validation receipt has SHA-256
`edaabada743712f15c788fa729c8630d017191bd5529eca09e84e1d52c756e68`. The source-only results carry no corpus or Full credit.

Item A is complete. WO41 remains active. This record authorizes no new work.
<!-- workorder-current-authorization-gate:end -->
