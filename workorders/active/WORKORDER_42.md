# Hum Work Order 42 — Read-only F4 Core source audit

Date: 2026-12-12
<!-- hum-active-workorder:v1 -->
Status: ACTIVE — Item A completed in PR #132.
Owner: BDFL (Ocean).

## Evidence and predecessor

WO41 Item A is complete. Its closeout landed in PR #130 on the base and tree below. Post-merge Language and boundary validation run 48944824975/1 passed on Windows (job 150538038229) and Ubuntu (job 150538038358). The base section describes the pre-rotation state.

Independently accepted unissued draft SHA-256 8c9230122cb2f191e9a992a2d9555affb91842e4d74cb4b26252041fc30ced5d.
Independent draft review SHA-256 62cb2e2d8b3fba72f9871e4baa97cb486aee5e719aa337451fbb3b427806f30f.
This rotation preserves the accepted technical body byte-for-byte. The proposed WO42-only hosted Full route below requires explicit owner approval.

## Base and purpose

Use the WO41 closeout at `ed6c8e068f8e5fa5fd541f8e0a23c2bcfe2c4bc5`, tree `e59e16322f3f2b86c7e9c43437f0644c82636d50`. PR #130 landed this tree. Automatic Language and boundary validation passed on both platforms in run `48944824975/1`. WO41 remains the sole active Work Order, and its Item A stays complete. Reverify live main and the issued base before any later rotation or implementation.

The documented command `hum-dev evidence compiler --pwsh ABSOLUTE_PATH` reaches the F4 source audit through `Invoke-HumCompilerFrontChecks`. It first runs Compiler setup and tests, including `Invoke-Wo22UnsafeBoundaryCompilerEvidence`, which temporarily mutates `src/backend_cranelift.rs`. PR #115 reached the audit and rejected a second direct consumer in `src/ownership_check.rs`. Give maintainers the same assertion on the edited checkout without launching that profile.

The earlier scratch replay is evidence only. The input manifest SHA-256 is `cf15cb8e447bfe0ef9785df055e2bf7d2e76152985d456003b983473fab334a9`, the raw replay receipt SHA-256 is `4a23618323b13941a1eda68db0fdd6ed6fd6f2b64095f11f6dd0a7c96ce27552`, and the separate historical hosted receipt SHA-256 is `978a75b5a04a6e01b1dc05546818c27901554bfd622805b2df2e24391124fda2`. They live under `../hum-wo37-f4-feedback/`. The five fresh laptop replays of the original reached the diagnostic at a median of 9.05 s. The repaired hosted run reached its required green check 33m 19s after creation. These receipts cover different checks. There is no production latency target or CI speed claim.

## Item A command and scope

Use PowerShell 7 from the intended checkout.

```powershell
pwsh -NoProfile -File ./tools/check_all.ps1 -F4CoreSourceOnly
```

From another directory, pass the absolute path to that checkout's `tools/check_all.ps1`. Its script directory selects the checkout. `-RepoRoot` retains its existing Session AQ-only meaning. Add one explicit switch, with no new `EvidenceTier`, typed `hum-dev` route, mode, workflow, or flag for the original Compiler path.

| Exact implementation path | Authorized purpose |
| --- | --- |
| `tools/check_all.ps1` | Add early F4 switch admission and scoped result handling. Move the existing F4 statement span and the two unchanged readers as needed to make the same owner callable. Replace the old inline span with its one normal call. |
| `tools/test_ci_policy.ps1` | Verify source-only admission, ordering, shared-owner and source-reader parity, one direct call in each route, and separation from existing evidence. Update only the affected pins identified below and add focused failure controls. |
| `docs/TESTING_STRATEGY.md` | Document the exact command, checkout selection, actual source scope, exits, and evidence limits alongside the existing compiler guidance. |

Compiler and Rust sources, other audits, Work Order records during implementation, workflows, route registry, policy and settings, capture, runner, fixtures, and Truth Harness are outside the implementation diff. Prepare acceptance examples only in scratch. Return for scope approval if a fourth path or an assertion, reader, or normal-route behavior change is necessary.

## Shared assertion and route contract

Extract the contiguous F4 span in `Invoke-HumCompilerFrontChecks` from `Write-Host '==> Replacement F4 mandatory private Core boundary source audit'` through the final F4-selector audit-arm assertion. The next statement, `Invoke-HumCompilerPrivacyChecks $Cargo`, stays in the normal caller. On the pinned base this is the 50 direct statements at AST lines 4259–4355. Pin the UTF-8 SHA-256 of the first statement's start through the last statement's end, excluding wrapper braces and trailing separator whitespace, at `466e7dad900e0a319c480d81b18547116a2fbf10ff0d4f653c8501f7b54cc105`. The historical extractor's longer slice through the start of the next statement, including the separator, hashes to `02546695e43c6b8c5e4487ff5f37aeea9f6cd143a2ee4626ab8fec060236d752` on all three revisions. Compare the 50 statements and nested helper byte-for-byte against the issued base.

Use one parameterless private script function `Assert-HumF4CoreSourceAudit`. In the normal Compiler front, dot-source it at the old slot immediately after `Assert-AqRustProductionSourceContract` and before `Invoke-HumCompilerPrivacyChecks $Cargo`. The dot call preserves `$F4ParserProduction` and `$F4ProductionSources` in the caller for the subsequent H0010 checks, together with the original helper scope. Preserve normal throws, diagnostic text, inventory output, H0010 and later checks, completion footers, ordering, and existing Full phase markers. The focused caller uses the same helper in its own scope. It never enters the normal Compiler front, corpus, or Full.

Use `Get-HumRepoRustSources` and `Get-AqRustProductionSource` unchanged, apart from moving their definitions earlier for availability. Keep direct reads, production masking and terminal-test handling, ordering, consumer counts, authority checks and late parser evidence intact. Enable the F4 branch before the existing Session AQ branch and all native-tool resolution, initializers, imports, capture, and legacy dispatch. It returns a terminal exit on every admitted or rejected path. Reject combinations of the enabled F4 switch with explicit `-SessionAqMainSourceOnly`, `-RepoRoot`, `-EvidenceTier`, or `-PhaseDiagnostics`, or a nonempty `HUM_EVIDENCE_RECEIPT`, before either source-only audit or any source input read. Preserve the valid Session AQ route and existing unrelated argument handling byte-for-byte. F4's earlier branch owns the rejection for the new mixed combination.

The focused branch resolves the script checkout and makes it the scoped current location and `$RepoRoot` for the existing readers. Restore location on every path. Require the standard `src/`, `crates/`, and `experiments/` roots to be usable filesystem directories so the scanner cannot give credit after silently omitting a root. Require `src/app_entry.rs` and `src/resource_check.rs` to be ordinary files visible to the existing scan. The audit looks up both paths in its source map before it performs the registered direct reads. An absent map input can otherwise look like an owned F4 rejection. Check these two literal dependencies with focused-only filesystem metadata admission. Keep content reads with the existing readers and report files that disappear or cannot be read as unavailable when detected. Audit the current ordinary Rust files discovered by the same readers, including relevant new and untracked files. Keep the reader's existing filesystem and production-text scope. Use no Git status, revision, frozen path/hash manifest, staging requirement, or blanket rejection of ordinary edits. A readable source edit is evaluated by the existing assertion. A missing direct input or failed discovery, read, or source extraction is unavailable. A structural violation in readable input is an assertion rejection. The command observes files as read and makes no atomic snapshot claim.

| Exit | Public result |
| --- | --- |
| `0` | Stdout `F4 Core source audit passed (source-only)` after the entire shared assertion returns. Stderr empty. |
| `1` | Stderr contains the exact original first F4 assertion message. Stdout empty. |
| `2` | Stderr begins `F4 Core source audit UNAVAILABLE - ` and gives the cause for bad combinations, unusable input, or operational failure. Stdout empty. |

Map only explicit F4-owned assertion throws to exit 1. Retain other errors as unavailable, including failures owned by the unchanged source readers. An error is never success. Preserve the assertion's informational output in normal Compiler runs, and suppress it for the focused route. In particular, the intermediate `Replacement F4 inventory passed: ...` line comes before additional assertions. It may never serve as focused completion. A missing or syntactically unloadable script and errors in PowerShell's native parameter binding fail through PowerShell with no success output. The focused exit mapping applies after successful binding. Test conflicting combinations with valid bound parameter values and preserve the existing `EvidenceTier` `ValidateSet`.

The focused route performs reads in its own PowerShell process. It starts no child process and performs no write, build, mutation, test, tool discovery, preparation, capture, or receipt creation. It grants no selector, compiler, corpus, profile, Full, Windows PowerShell 5.1, or merge credit. Keep Session AQ's own read-only route and compiler corpus behavior unchanged.

## Acceptance

Use candidate validator bytes with each historical source input in its own scratch root. Verify the manifest, full source commit and tree, per-input blobs and hashes, and the current candidate validator before staging. Preserve the historical validators and frozen sources separately. Use the existing scratch extractor or the retained raw F4 evidence as a parity reference. Its revision and file hashes stay in the replay harness, outside the supported production command.

| Source input | Exact commit | Exact tree | Expected |
| --- | --- | --- | --- |
| PR #115 original head | `f400f4c3406394f91946ba04a2eddc34833fd332` | `d61dd8f6287098e593845a569df04acf02d63774` | Exit 1 with `Replacement F4 Core caller inventory drifted for src/ownership_check.rs: expected 1, found 2` on stderr. |
| PR #115 repair | `00245c312e21860191d4d85fbd78b1d3d164d5d9` | `d82b5269f4d02ae068e5d6ca8cddb4e89cfe797c` | Exit 0 with the source-only pass. |
| WO41 closeout source | `ed6c8e068f8e5fa5fd541f8e0a23c2bcfe2c4bc5` | `e59e16322f3f2b86c7e9c43437f0644c82636d50` | Exit 0 with the source-only pass. Reconfirm on the exact implementation tree. |

Apply these additional controls to disposable copies of the passing source with the candidate validator. The existing source block's fixture outcomes are recorded in `working-tree-oracle-jkB3E5/receipt.json`, SHA-256 `2c4a65261f1b846754efcc3297dcbdde842ddab0c6ea2115c102e837ad11b2b1`. That receipt exercises the source block. It also records a pass when `experiments/` is missing, which is why the proposed focused admission requires all three scan roots. The proposed switch and its exit mapping remain pending implementation.

- Append `// F4 focused audit live edit control.` to `src/ownership_check.rs` and add an untracked `experiments/effect-bakeoff/src/f4_unregistered_probe.rs` containing `fn f4_unregistered_probe() {}`. Require exit 0. Keep the file untracked and replace its body with `fn f4_unregistered_probe() { let _ = crate::core_body::analyze_does_section(todo!()); }`. Require exit 1 with `Replacement F4 unregistered Core consumer escaped the exact inventory: experiments/effect-bakeoff/src/f4_unregistered_probe.rs`. Repeat without Git metadata to prove discovery uses the filesystem.
- In a separate passing copy change only `assert_eq!(catalogue_count, 132)` to `assert_eq!(catalogue_count, 133)` in `src/parser.rs`. Require exit 1 with `Replacement F4 independently supplied 132-field/8646-pair pins are missing` and no pass or inventory breadcrumb on stdout. This rejection occurs after the normal inventory breadcrumb.
- Remove the `experiments/` source root in one copy and remove each of `src/core_body.rs`, `src/app_entry.rs`, and `src/resource_check.rs` in separate copies. Require exit 2 and the applicable path and cause on stderr. Exercise one of the two early-map files with filesystem metadata that makes it invisible to the existing scan. The unchanged block's two omission results are recorded in `early-map-oracle-c7GeVe/receipt.json`, SHA-256 `7a193f6a49c571532e69ffe9b4e1b89a2100fbacc937b46821389fcce1f71a01`. Include a direct read failure with an unusable file or directory at the required file path and all incompatible argument and receipt cases. Check native exits and both streams.
- Invoke the documented command from a foreign working directory using the intended validator's absolute path, with a passing source tree in the caller's directory and a rejecting source tree at the script path. Require the script checkout's exact rejection. Replay a pass, the original rejection, and an unavailable case with no usable Cargo, Git, Rust, or Hum on the child path. Record child-process accounting with a positive control, run-dir and source bytes before and after, and no new evidence or marker files. PowerShell launch belongs to the external harness.
- On the normal caller verify exactly one dot-source call in the original slot and unchanged statements before and after the extracted span. Check the subsequent H0010 consumption still receives the F4 data in the original scope and the privacy checks and normal success/failure outputs stay in order. Keep existing Session AQ tests and AP-before-AQ behavior. Record the focused pass separately from normal Compiler and Full.

## CI-policy owners and pins

| Affected owner on the pinned base | Required verification or update |
| --- | --- |
| `tools/test_ci_policy.ps1` `$SharedDefinitions` and shared call shape | Add unique top-level ownership for `Assert-HumF4CoreSourceAudit` and `Get-HumRepoRustSources`. Verify the normal direct dot call, the focused call to that same owner, and the original normal neighboring statements. Reject duplicated or relocated calls, a plain normal call that loses scope, statement omission, and changed readers. |
| `Assert-HumSessionAqMainSourceRoutes` and adjacent corruption controls | Earlier F4 changes the filtered startup slots. Verify the F4 prefix explicitly and then require the intact AQ route in its new early slot. The pinned AQ branch extent SHA-256 is `ba63078f51eee37ce75afc625df32ea78fa6e80312ce0149e0339ba7529bc345`. Keep the existing AQ command and method allowlists, exits, two callers, corpus AP-before-AQ slot and seven corruption controls. Add rejection controls for F4/AQ mixed admission, F4 fallthrough, a write or subprocess route, and any compiler or Full credit. |
| `$CompilerBodies` and its per-body omission controls | Update the front body digest from `ecbf1bc3a9143b7ecc3cf71a6d1f9a297fe5bd55cc2a214790fac861f10259b9` only for the extracted span and dot-call substitution. Add the new shared F4 body digest and control the canonical statement span independently. Add a baseline `Get-HumRepoRustSources` body digest pin `f42cf0d03d3cd6660f29d4cbefafde65d125933cd36652fb97de51508f027b2d`. Compute candidate digests against the exact reviewed implementation. |
| `Assert-Wo25EvidenceTierDispatcherContract`, normal route tests, serial Full marker and split-corpus ownership | Preserve the sole tier `ValidateSet`, existing startup and legacy dispatch predicates, selector/mutation/phase ledger credit, and once-only boundary invocation. Keep the exact Compiler front/corpus and privacy dispatch, Ubuntu and Windows split ownership, phase sources, and Full completion predicates. Keep the F4 switch outside those routes. |
| Other source consumers and generated identity | Preserve `src/parser.rs`'s 13 F4 audit-arm assertions, capture/authenticated PowerShell, Work Order boundary and phase retention consumers. Recompute per-file blobs and raw hashes, reviewed diff and tree, and let the existing workflow's SHA-256 of `.github/workflows/ci.yml` bytes followed by `tools/check_all.ps1` bytes change naturally. `Get-HumCargoListDiagnosticContext` must still report actual source bytes. No workflow, phase or evidence-producer pin changes. |

Retain the six other existing `$CompilerBodies` pins exactly:

| Owner | SHA-256 |
| --- | --- |
| `Get-AqRustProductionSource` | `51fe78de6bd0fe820c67ca238ed344ed8f45a12f9d74b34b8109d9a9ac6ac379` |
| `Invoke-HumWo22Wo23MutationCampaigns` | `853630100c06b135c7a806576ce280de12b9b7634872b24a1d62d5ffab967ec4` |
| `Invoke-HumCompilerCorpusChecks` | `21ed9e6c4fcf3b698f52830dd5d489b24bb0c121ee68330212c588f721a97649` |
| `Assert-HumSessionAqMainSource` | `6bc7e48f079a505f76ffac3414a3c49d3acaa410f1ddae61ee81201de4077ec6` |
| `Invoke-HumUseAfterMoveRuntimeCheck` | `a7c5db7146519cba950ec4ba2de9a0f15bf505bbfde0bc855b2e49c9a74a34f8` |
| `Invoke-HumUseAfterMoveProjectionCheck` | `d1708df1234a0cbdf4f686d48facad32ccfb2bcc7baa834281d2246b748f41f0` |

Base raw SHA-256 values for the three files are `6f41101614071d1551e45708998276a3ab6d8e0fe75825f23a4d25f64973c449` for the validator, `8088a3abcd099319ebc243bf9dbd42aa9ea57763858b3f9cd86f34b43021c319` for CI policy tests, and `2023a1e8f4cf959d4f6d1ca5fb862b05258427aeebdc14695bab138a28f4e838` for testing strategy. The unchanged workflow bytes hash to `8e7b50ae1344baa3262c9e4b99d31b4b5bbb35cdc06ccc39f83bd65959251050`. The base workflow configuration digest is `a29c5b0f1e4ea7e84ddc57996e0a204103035eab192cc1fed2dfea20e4babfa2`. If source positioning affects the optional standalone phase-diagnostics fixture, record the pinned base behavior and verify the existing marker and Cargo-list diagnostic owner extents separately. Repairing or promoting that fixture is outside this scope.

## Proposed Item A draft publication and Full validation

Laptop Full remains **BLOCKED**. The existing Windows PowerShell 5.1 `Restricted` policy has not changed. The saved WO40 laptop Full run reached `cli::public_focused_evidence_resolves_authenticated_pwsh7`. Its PowerShell 5.1 child refused to execute `tools/test_fast_evidence_capture.ps1` with `PSSecurityException` and `UnauthorizedAccess`. The run exited 1 without a Full completion footer. The original `wo40-perf/local-full-repaired.json` SHA-256 is `7bd73092d985998c2106fa596197b62d5f1bacca98de882de2b1b17dc672c8d8`. The raw log SHA-256 is `302e9ffd85638e16ff687cda30a348066c9341f84f0a78e7b0c77ee8d831c8ab`. These receipts establish the historical blocker. No WO42 candidate Full has run. WO41's exception was confined to WO41 Item A.

1. The standing local Full requirement applies unless the owner explicitly approves this exact WO42 Item A route. After the record-only rotation lands and its post-merge checks pass, re-pin the issued base. Item A implementation, commit, draft publication, readiness and merge each require separate owner approval. Before publication, independently review and pin the exact three-file candidate, its base, head, tree and diff SHA-256. Reconfirm the laptop restriction against the receipts and current Windows PowerShell 5.1 policy. Record laptop Full as **BLOCKED** while the same restriction applies.
2. If approved, the exception permits one non-force publication and draft PR for the separately approved exact WO42 Item A candidate before a successful local Full run. It applies only to the documented PowerShell 5.1 blocker. First pass every other standing pre-push gate and the exact F4 acceptance replay on that tree. This includes formatting, workspace all-targets Clippy with warnings denied, Hum binary tests, CI policy, applicable hygiene and readiness checks, the unchanged shared assertion and reader checks, edited and untracked source controls, unavailable-input controls, the late-failure control, and no-process, no-write and no-credit evidence. Keep normal hooks. A different failure or input drift stops progression.
3. Before push, readiness and merge, recheck the newest eligible scheduled or manually dispatched `validation.yml` Main Full. It must be green on Windows and Ubuntu and at most 30 hours old from creation. Missing, pending, failed, stale or mismatched health blocks progression. Use the automatic `pull_request` validation route. Accepted-base classification selects Full for the exact three regular-file modifications because `tools/check_all.ps1` is Full-owned. This exception provides no authority to change selection, apply labels, dispatch or rerun CI, or change settings or execution policy.
4. Before marking ready and again immediately before any merge, verify the live base, reviewed head and diff, exact tested integration parents, SHA and tree, workflow identity, run and attempt. Require actual Windows Full main, corpus and mutations and Ubuntu Full main and corpus to pass. Require successful `Hum required validation` from App `15368` and bind its owning run, attempt, plan and evaluated inputs to the exact tested integration and tree, even when GitHub attaches the App check to the reviewed PR head. Missing, skipped, pending, failing or mismatched proof blocks progression. Use normal branch protection and the exact reviewed head as the merge guard. Verify the landed tree and both automatic post-merge jobs after any later authorized merge.
5. At both readiness and merge gates, require these three exact executed output lines from one `Run Hum preflight` step of the **same Windows Full main job**, on the verified integration, run and attempt.

   ```text
   phase_progress: wo25-unit-c-equivalence-powershell completed
   test cli::public_focused_evidence_resolves_authenticated_pwsh7 ... ok
   Windows Full part completed: main
   ```

   Keep the raw step log, its SHA-256, the job link, and the timestamped lines with their SHA-256. Count real output after the shell command echo. Validator source, command echoes and proof-check strings supply no evidence. Use the split-main footer shown above. The already verified WO41 example (`48934498741/1`, Windows main job `150504488386`, step log SHA-256 `2871eaa8434def826aadf168b0691aa6a15cfc6a664659e10d65885c50e4118a`, timestamped lines SHA-256 `a8c17b65fe4f8b3571c64ed504660b22ec3c117128012ee654410e045e5d136a`) establishes the output shape only. WO42 must produce its own evidence.

The proposed exception changes the local Full prerequisite for draft publication only. The F4 source-only result supplies no CI, Compiler, corpus, Full or merge credit. All other validation and approval rules stand.

## Current authorization gate

PR #132 shipped the read-only F4 Core source audit. The reviewed head
`e2fd7d3ebf8adc2a28f79f5621d2e90ba5903f3e` was based on `b3b30f56e64f96204cad77fad90dabbd3c1fb063`.
The three-file diff had SHA-256 `a6832f84f175ffda4124c41b3774d60ea44ed373ca03d42fbd6b566d5a7ae941`.
The tested integration `b4dda25eb3391ecb3234fac4cd4ee31790a80ed0` and the landed merge
`a8606df6c6e952edea8c92014398ad6c53b55a04` both have the reviewed tree
`96a6a77073938030e966507aa22ff3ec56d717db`.

Automatic PR Full run `48998474256/1` passed all five jobs on that integration and tree.
Windows passed main (`150709326555`), compiler corpus (`150709326262`) and mutations
(`150709326265`). Ubuntu passed main (`150709326547`) and compiler corpus (`150709326280`).
GitHub App `15368` reported `Hum required validation` as passed on the reviewed head
(job `150721347296`). Its plan and all five job proofs identify the tested integration and tree.

Windows Full main job `150709326555` emitted all three lines after the command echo
in step 12, `Run Hum preflight`.

```text
phase_progress: wo25-unit-c-equivalence-powershell completed
test cli::public_focused_evidence_resolves_authenticated_pwsh7 ... ok
Windows Full part completed: main
```

The raw step log has SHA-256 `e79d8f0decb7fc70d536f1f205b8f9c25e583def3c2ade6ce861b66e61aaed23`.
The three timestamped lines have SHA-256 `99d35dc06afbdf9a492df008cb29fc8c71cd0d25efc28cec361e3291c8fa35b8`.

Before readiness and again before merge, the newest eligible Main Full was scheduled
run `48860900966/1`. Windows (job `150251400912`) and Ubuntu (job `150251401021`) passed.
The run was 21.67 hours old from creation at both checks, within the 30-hour limit.

Automatic post-merge Full run `49003322633/1` passed on the landed merge commit on
Windows (job `150724964348`) and Ubuntu (job `150724964577`).
Laptop Full remained **BLOCKED** under the WO42 Item A exception because the Windows
PowerShell 5.1 execution policy remained `Restricted`.
The focused source audit carries no Compiler, corpus, Full or merge credit.

The frozen invoice trial and Truth Harness remain parked.
Item A is complete. WO42 remains active. This record authorizes no new work.

<!-- workorder-current-authorization-gate:end -->
