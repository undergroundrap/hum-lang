# Hum Work Order 44 — Optional single-file semantic merge review

Date: 2026-12-12
<!-- hum-active-workorder:v1 -->
Status: ACTIVE — Item A completed in PR #138.
Owner: BDFL (Ocean).

## Starting point and decision

WO43 Item A is complete. Its closeout landed in PR #136 at
eabb0e9dd5e65f22d94a826706f719ac4f138719, tree
3c1d4cb1b1e9fb8813b706520ab7660cece19932. Automatic Language and Work Order
boundary validation passed in run 49057467549/1 on Windows (job 150900941381)
and Ubuntu (job 150900941072). This rotation archives WO43. Its exception
ended with that item. Recheck main and all pins before issuance. Re-pin the
landed issuance commit and tree before any separately approved implementation.

A clean Git merge of the quote edits rejects a two-unit sample. Both parents
handle that input successfully. The same merged bytes also occur in a
history where one parent lacks the entry. Only the first history supports a
new failure claim. Offer maintainers one voluntary command that explains
the difference. Measure behavior of specified inputs only.

## Item A - one command, two regular files

| Exact future allowlist | Purpose |
| --- | --- |
| Add `tools/review_semantic_merge.ps1`, mode `100644` | Own admission, isolated Git materialization, bounded native calls, review and receipts. |
| Modify `docs/TESTING_STRATEGY.md`, mode `100644` | Document trusted prerequisites, one invocation, inline manifest example, limits, results, replay and cleanup. |

Use the standalone local-advisory precedent of `tools/check_local_feedback.ps1`
and the shell boundary in `docs/TESTING_STRATEGY.md`. Use PowerShell 7 with
built-in .NET facilities. No nested shell, new production evidence route,
Node dependency, helper executable or copied compiler implementation.
Keep fixture histories, acceptance harness, corrupt controls and receipts
in scratch. No compiler, catalog, Cargo, workflow, classifier, capture,
hook, required-check, branch-protection or policy edits. Stop for review
if either the execution boundary or a reviewable implementation needs
more scope. No automatic repair, result reuse, check suppression or CI credit.

From a trusted checkout, document this one command. The operator supplies
approved absolute paths and independently verified digests. Use a verified
PowerShell 7 application and the checkout's own script.

```powershell
& $Pwsh7 -NoProfile -NonInteractive -File ./tools/review_semantic_merge.ps1 -Manifest $Plan -ManifestSha256 $PlanHash -Repository $History -ScratchRoot $Scratch -Git $Git -Hum $Hum -HumSha256 $HumHash
```

### Admission and execution boundary

1. Accept only a reviewed local fixture packet in scratch. Approval covers
   exact source trees, data, benign task invocations, binaries and scratch
   destinations. Require a stable trusted host and offline Git history.
   A digest identifies bytes. It does not authorize code. Never run an
   arbitrary PR checkout or claim isolation against hostile programs.
2. Accept one strict UTF-8 JSON `hum.review/1` manifest, following the
   sealed `manifest.cjs` data contract. Require exactly `schema`,
   `buildSha256`, `base`, `left`, `right`, `mergeTree` and `probes`.
   Each revision has full lowercase `commit` and `tree` IDs. Each unique
   named probe contains only `name`, relative `file`, top-level `task` and
   ordered `args` of `type` and `value`. Support Bool, safe integer Int
   and nonnegative UInt, and bounded Text including empty text, spaces
   and apostrophes. Reject coercion, lossy numbers, duplicate keys, names
   or invocations, unknown fields, control characters, option-like Text,
   ambiguous paths and malformed input before launching work. Preserve the
   exact ordered, typed values and the resulting argument boundaries.
3. No manifest commands, executable paths, additional flags, shell text
   evaluation, environments, working directories, grants or choice of
   checks. Bind ordinary absolute Git and Hum binaries independently of
   the manifest. Verify the Hum bytes against both external and manifest
   SHA-256 before use and recheck through completion. No PATH fallback,
   build, install or network. Use explicit native argument arrays,
   shell execution off, closed stdin and a minimal clean environment.
   No inherited credentials, evidence destinations, operator permissions,
   `--allow`, app entry, external adapters or additional authority.
4. Verify the unique common Git base, both tips and all declared trees.
   Compute the clean merge using ordinary `git merge-tree --write-tree`
   with that base and those tips. Require exact tree equality. Use private
   object storage and read-only approved objects. Exclude replacement refs,
   lazy fetching, external merge drivers, hooks, filters and ambient Git
   configuration. No changes to user refs, index, checkout or object store.
   Extract exact ordinary Hum blobs only, in fresh per-stage directories.
   Reject rooted paths, traversal, devices, links, reparse points, case
   aliases, unsupported modes, missing blobs, conflicts and scratch escape.
   A suite can include unrelated files as independent controls. Each task,
   provider and inferred path must resolve within its own file. No project,
   import-graph or cross-file claim.
5. Enforce the prototype's bounds of 128 KiB per manifest, 1-128 probes,
   24 arguments per probe, 512 UTF-16 code units per Text value and 2 MiB
   per source. One direct child at a time. Cap each Git or Hum process at
   180 seconds and 32 MiB per output stream. Drain both concurrently.
   Proposed additional limits are 900 seconds per invocation of the
   reviewer and 256 MiB aggregate captured bytes. Count Git and Hum,
   materialization and draining within the deadline. On expiry, excess,
   cancellation or capture failure, stop launches, terminate the owned
   process tree and require quiescence within 10 seconds of cleanup.
   Keep incomplete evidence distinct. Uncertain cleanup or incomplete
   output blocks attribution. Never clean other paths. These are proposed
   resource bounds, not measurements or a sandbox guarantee.

### Required observations

Run the same complete matrix on base, left, right and actual merge. Use the
same verified executable, relative paths, typed values and argv. Keep
independent scratch working directories. For each named file run `graph`
and `test-skeletons` with the file alone and all of the following with
`--format json` and the file.

```text
resolve  check  type-env  type-check  core-preview  core-lower  core-verify
full-type-check  effect-check  ownership-check  resource-check
profile-check  ir-readiness
```

Preserve the frozen command order in `manifest.cjs`. Invoke every approved
`hum run FILE --entry TASK` with `--args` and its exact values when present.
An expected refusal must not short-circuit other authorized probes. Preserve
absent-entry invocation evidence. If admission or a process limit prevents
work, record the specific gap and never report a complete comparison.

For each stage retain the raw manifest digest, stable probe digest over
name/file/task/ordered typed values, exact argv, stage and cwd, executable
digest, commit where present, tree, file path, blob and source digest,
static inventory, raw stdout and stderr with hashes, native exit and
completion. Bind parser and resolver bytes to the same run and source.
Revalidate each association before consuming it. Preserve separate
observations even where stages share a tree. Verify source and Git state
unchanged afterward. Account for generated files separately.

### Three independent statements per probe

1. **Observed.** Show parent and merge states, outputs, exits and raw
   diagnostic evidence. PASS means this task invocation completed
   successfully. FAIL requires evidence of an actual task failure.
   A missing entry is NOT RUN even when Hum was invoked. A launch failure,
   argument/type mismatch, timeout, truncation, static blocker or unknown
   outcome cannot count as a task pass or establish a new failure. Retain
   any actual diagnostic even when its interpretation is uncertain.
2. **Inferred.** Support a unique H0702 needs refusal and direct provider
   calls, simple straight-line resolved return calls, and the demonstrated
   single immutable Bool parameter selecting two terminal calls. Join
   parser-owned declarations and resolver occurrences within each revision.
   Bind the guard to that entry's parameter and actual argument. Require a
   unique selected route to the diagnostic's provider. Verify each guard,
   call and clause against current source bytes. Never infer execution from
   static reachability, spelling, declaration order or cross-revision IDs.
   A direct call is DIRECT. Ambiguity, cycles, missing bindings and other
   control flow give path UNKNOWN with a reason. Never call inference a
   runtime trace. Show a safely quoted, runnable direct command and cwd for
   each supported failure using the retained inputs and verified executable.
3. **Attribution.** The base establishes ancestry. Compare the exact same
   probe on the two parents and the merge. Require the stage identities,
   build and tree pins, static receipts, raw stream hashes, exact probe
   invocations, parent and merge outcomes, and applicable diagnostic
   identities. Missing, conflicting, duplicate, stale or misbound evidence
   in that set makes attribution UNKNOWN, even with a clear merged path.
   Inferring a path is independent. Insufficient guard or edge facts for
   that inference alone do not invalidate verified attribution. A mismatch
   in the original raw evidence or its hash always invalidates attribution.
   Identify an H0702 failure by unique needs clause, code and exit, file,
   module and provider name and signature. Confirm the precise predicate
   in that revision. Spans are presentation evidence, never the identity.
   A different failure sharing a code is insufficient. An unmatched
   parental failure or unsupported diagnostic gives UNKNOWN.

| Left / right / merge on one probe | Required attribution |
| --- | --- |
| PASS / PASS / FAIL | NEW FOR THIS PROBE only for a verified supported failure |
| FAIL / PASS / FAIL with the same failure | ALREADY PRESENT on the failing parent. Apply symmetrically. |
| NOT RUN / PASS / FAIL or a mismatched pin | UNKNOWN, naming the missing or invalid evidence |
| PASS / PASS / PASS | NO OBSERVED REGRESSION for this invocation only |

Name matching parents when both already fail. A passing merge yields only
the observed success for that input. Do not conclude that the merge is safe
or that unchanged exits prove identical behavior. Show output changes.
Exit 2 for invalid input or unknown attribution, otherwise 1 for any new
failure, otherwise 0. Existing failures and path UNKNOWN remain visible.

## Acceptance on the eventual candidate

Use the single documented command, no suite lookup, adapters per case or
answers in the manifest. Freeze expected outcomes before execution. Replay
every sealed suite on the pinned build and history, compare raw evidence
on identical inputs, and independently inspect the following controls.

- Use `sample_quote(false)` unchanged in `quotes`, `prior`, `absent` and
  `compatible` for the four rows above in order. Its stable probe SHA-256
  is `bc6b7dfbeeef580dc95fbd6e9ae0987a22fea1372bbc1588fda3c4e79c8d87b5`.
  In quotes require one H0702 for `price_pack`, `units >= 4` at 9:5.
  Guard 49:8 selects the call to `trial_price` at 52:12, then `price_pack`
  at 26:12. The other sample prints 24. Stock prints 36 and 18. No blame
  for either passing route. In prior, comments shift the same failure to
  10:5, guard to 52:8 and calls to 55:12 and 28:12. Require fresh positions
  and the original parent attribution. In absent, verify exit 2, empty
  stdout and Hum's missing-entry trap on the left. In compatible, require
  the small sample to print 6 and direct two-unit pack pricing still to
  refuse. Preserve the earlier zero refusal and unrelated add result 5.
- Preserve the original `editions` manifest, history, inputs, expected
  outcomes and raw receipts unchanged in scratch for a future comparison.
  The CLI was sealed before this suite was authored. It is now a known
  regression fixture. Require `exhibition_proof("Printer's proof 19")`
  to pass on each parent, then one H0702 for `copies >= 3` at 9:5.
  Infer `exhibition_proof` to `queue_edition` at 38:12 to `print_batch`
  at 26:12. The full edition succeeds. The two-parameter proof dispatch
  has path UNKNOWN and an already present refusal. Preserve all six probes.
  No Blood measurement, performance comparison or blind benchmark claim.
- Replay factor and both invoice previews. Execute the printed commands
  on the retained files and match exact exits, output, error counts,
  clauses and locations. Retain the evidence that the corrected checker
  distinguishes a missing task (exit 2) from a contract violation (exit 1).
- Repeat the invalid data and identity controls, including executable,
  environment and grant injection, wrong build, stale tree and swapped
  argument or stage receipts. Damage copies only. Missing parent evidence
  must force UNKNOWN attribution and leave an independently supported
  merged explanation visible. Separately, keep all bound raw receipts
  intact and perturb only an in-memory copy for path inference on quotes.
  Remove or duplicate the guard reference, then independently remove or
  duplicate the selected call. Each of these four controls must retain
  observed FAIL and NEW FOR THIS PROBE while reporting path UNKNOWN.
  Test reordered references, a same-named foreign guard, same-code
  different-clause failure, conflicting Git inputs, path escape, deadline,
  stream limits and owned cleanup.
- Add scratch-only identity tasks for the unexercised numeric cases.
  Require UInt 7 and Int -2 to print 7 and -2 respectively on every tree
  of their own pinned control history. Reject negative UInt and stringified
  integers before launch. Use the same command. Keep these new acceptance
  cases separate from the seven historical suites and their counts.

## Evidence anchors

Historical scratch packet `hum-semantic-merge-manifest`. Use original bytes.

| Input | SHA-256 |
| --- | --- |
| `cli-lock.json` | `7e0a66c4380035bdbd5c22de564a118424c175be7c604b60076777bba0109ff8` |
| `replay-oGkh7M/summary.json` | `6ba78cf722d4fbd1bd08825fbef0d28208dce3e4d9355fac6fe097b6113aaf09` |
| `tests.json` with all histories, manifests and expected rows | `c414245b0327f5d1b4fd9d01bb78d4d6b36ee47c44b11ae54a9f641e3fdaf94b` |
| `inputs/hum.exe` | `31e85e6975839c2375be3ed6cdc7cef04f54a2b65cb6effa8af41ec0c8e9e1de` |
| `manifests/editions.json` | `129508c796a29be28ca89f90a562548763c0e986d4f8c80e7bfad4775b1c786a` |
| `editions-expected.json` | `40a09a61570cef9fb6e767694254273e1baed4caa5f5c0403794f249b6c39bd5` |

The sealed seven-suite replay recorded 840 static passes, 200 runtime
attempts, 744 earlier matches and 21 executed reproductions. It rejected
11 bad manifests and four bad pins. On copies, 18 evidence faults made
attribution unknown and four path faults made only the path unknown.
These are historical controls. The proposed PowerShell implementation,
its tighter environment and its process limits still require fresh proof.

## Delivery and validation

Accepted draft SHA-256
ce66676a8de9269cb78bc134b7c02efb46ae6573fbb6d3d95a340f9ead69e7cc.
The owner approved inclusion of the exact WO44 Item A validation exception
in this rotation candidate. Its SHA-256 is
a135e7da8f0f9ce59d3da243d7f30a90c91267b216d3f9eb93e457c2343f4cf9.
The exception takes effect only after separate issuance approval and landing.

The accepted `tools/check_ci_policy.ps1` blob
`20b226f4604038d0d10cf4259f70a9a033e28065` classified the proposed script
addition Full, the guide modification Language, and both together Full.
This is a path and mode probe. Recheck the exact integration against its
accepted base. Item A selects automatic Windows and Ubuntu Full without
a label or manual dispatch. Record-only issuance is separate.

Local Full is required for this validation tool by `AGENTS.md` lines
213-217. Windows PowerShell 5.1 remains Restricted. The historical
`wo40-perf/local-full-repaired.json` and `local-full-repaired.log` hashes
are `7bd73092d985998c2106fa596197b62d5f1bacca98de882de2b1b17dc672c8d8`
and `302e9ffd85638e16ff687cda30a348066c9341f84f0a78e7b0c77ee8d831c8ab`.
The required `cli::public_focused_evidence_resolves_authenticated_pwsh7`
test reached the 5.1 capture script and was blocked. Record laptop Full
**BLOCKED**. No Item A candidate Full has been attempted.

### WO44 Item A only - conditional hosted Full exception

This clause takes effect only after explicit owner approval of its exact
bytes and landing in the issued WO44. It qualifies only the local Full
prerequisite in `AGENTS.md` lines 213-217 for the single-file semantic merge
review advisory. It permits a separately authorized draft PR to obtain
automatic hosted Full while the documented laptop blocker persists.
It grants no authority to implement, commit, publish, mark ready or merge.
WO43's exception expired.

1. **Check eligibility before relying on this clause.** Prefer unchanged
   local Full on an approved compatible Windows runner under existing policy.
   Recheck availability, the effective policy of the laptop's native Windows
   PowerShell 5.1 and both historical hashes above. Require the same
   `Restricted` refusal loading `tools/test_fast_evidence_capture.ps1`
   during `cli::public_focused_evidence_resolves_authenticated_pwsh7`.
   Record laptop Full as **BLOCKED** and state separately whether the exact
   candidate was attempted. The historical run supplies no candidate pass.
   If a compatible runner is verified, require its unchanged local Full.
   Stop for a different failure, changed blocker or uncertain evidence.
   No policy change, test omission or alternative launcher.

2. **Keep the reviewed candidate exact.** Re-pin the landed issuance
   commit and tree. Permit only a regular `100644` addition of
   `tools/review_semantic_merge.ps1` and a regular `100644` modification of
   `docs/TESTING_STRATEGY.md`. Preserve every execution limit, refusal,
   replay, attribution and acceptance obligation above, including the new
   numeric controls. Require fresh candidate evidence and independent
   review of the exact diff, implementation and results. Record base,
   modes, blobs, full-index binary diff SHA-256 and tree. If a commit is
   separately approved, use normal hooks and verify its parent, head and
   tree. Recheck all pins before publication and at both integration gates.

3. **Before any draft publication**, require the whole acceptance matrix
   and every other applicable standing pre-push gate on that exact tree.
   Include `git diff --check`, `cargo fmt --all -- --check`,
   `cargo check --all-targets`,
   `cargo clippy --workspace --all-targets -- -D warnings`,
   `cargo test --bin hum`, `tools/test_ci_policy.ps1`, applicable Work Order
   discovery and boundary tests, text hygiene, public and release readiness,
   and manual execution and inspection of any changed Session AB assertions.
   No Session AB edit is in scope. Preserve commands, outputs, exits,
   completion evidence and hashes. No other failure or unavailable check
   is excused. The advisory itself earns no gate credit.

4. **Check Main Full three times.** Immediately before push, before
   readiness and again before merge, fetch fresh metadata for the newest
   eligible `schedule` or `workflow_dispatch` run of
   `.github/workflows/validation.yml` on this repository's `main`.
   Verify repository, event, branch, SHA, run and attempt with the accepted
   `Assert-HumIntegrationHealth` and `Assert-HumIntegrationJobs` checks.
   Require completed success, age from creation between zero and 30 hours,
   both platform jobs and all required steps including Ubuntu exhaustive
   evidence and transport cleanup. Never fall back to an older green run.
   Eligibility of a prior dispatch grants no dispatch authority.
   With separate owner approval, push the exact head without force and
   open a draft. Require automatic `pull_request` Full from accepted-base
   routing. No label, manual dispatch, rerun, bypass or auto-merge.

5. **Before readiness and again before merge**, independently repeat the
   following checks using live data. Verify protected main, reviewed base
   and head, diff and tree, and the exact tested integration SHA with ordered
   parents base then head. Its tree must equal the reviewed tree. Require
   the successful Full plan and all five automatic jobs in one PR run and
   attempt on that integration and tree. Verify Windows main, Windows
   compiler corpus, Windows WO22/WO23 mutations, Ubuntu main including
   exhaustive evidence, and Ubuntu compiler corpus. Inspect selected steps,
   outcomes, conclusions, completion output and retained evidence.
   Require successful `Hum required validation` from GitHub App `15368`
   on the reviewed head. Check branch protection, required rollup, check ID
   and job link. Inspect that job's actual `HUM_CI_NEEDS` plan and result
   inputs. Match repository, PR, base, head, profile, integration, tree,
   run and attempt. Match every role-specific proof to that integration,
   tree, run and attempt. Verify all five transcript digests, within-platform
   toolchain consistency and the workflow's artifact IDs, links and digest
   relationships. A same-named check or aggregate success alone is insufficient.

6. **Windows proof at both gates.** Require all three lines below in order
   as actual output of the same successful `Run Hum preflight` step in that
   Windows Full main job and attempt.

   ```text
   phase_progress: wo25-unit-c-equivalence-powershell completed
   test cli::public_focused_evidence_resolves_authenticated_pwsh7 ... ok
   Windows Full part completed: main
   ```

   Match whole timestamped lines after the command echo within that step's
   log and time boundaries. Exclude script and validator text, echoed
   commands, and other steps, jobs or attempts. Require the split main
   footer shown here. Do not require the standalone Full footer. Retain
   run, attempt, job and step identities, links, raw log, timestamps,
   matched lines and SHA-256 digests.

7. **Stop and expiry.** Missing, pending, stale, skipped, cancelled, failed,
   ambiguous or inconsistent required evidence blocks the transition.
   Stop on scope, policy, workflow, routing, protection or pin drift.
   A different head needs new review and approval. Readiness and merge
   each require separate owner authorization. Use normal branch protection
   and the exact reviewed head as merge guard. Verify the landed tree and
   both automatic post-merge jobs on the landed SHA. This exception expires
   with WO44 Item A and changes no shared validation, CI or release rule.

Require independent review of the exact implementation tree and evidence.
Preserve all applicable local gates including whitespace, formatting,
all-targets check, warnings-denied workspace Clippy, Hum binary tests,
CI policy, changed Session AB command checks if applicable, hygiene and
readiness. Keep fresh newest eligible Main Full within 30 hours before
push, readiness and merge. Require all five automatic Full jobs and
App 15368 required validation bound to the exact tested integration,
tree, run and attempt before readiness and again before protected merge.
Verify the landed tree and both post-merge jobs. No advisory result earns
validation credit. Each implementation, commit, publication and merge step
requires its own authority.

## Current authorization gate

PR #138 delivered the optional single-file semantic merge reviewer through
branch protection. The merge used the reviewed head
`cf1e28f003f3be19e15780c452c3670b813a3bce` as its guard. The base was
`2e26f0a5c1ab0c1250d1cafec6a989fd29943a91`. The two-file diff had SHA-256
`1455461c5df4574dc57c459f60956d800fc37179f3cabd5cc01f2eea653c3164`.
The tested integration `421bf6aa36721fc17f437fff643c44245c9ea31c` and
landed merge `f74e8bd944a78c982e55928c80959694b0bcc148` both have the
reviewed tree `4508516a23670d20821a2de7862116a7d9becf56`.

Automatic PR Full run `49153243647/1` passed all five jobs on that integration
and tree. Windows passed main (`151204809978`), compiler corpus (`151204809663`)
and WO22/WO23 mutations (`151204809567`). Ubuntu passed main (`151204809905`)
and compiler corpus (`151204809577`). GitHub App `15368` reported
`Hum required validation` passed on the reviewed head (job `151215740263`).
Its plan and the five job proofs matched the integration, tree, run and attempt.
All five transcript digests matched the retained artifacts.

Windows Full main job `151204809978` emitted these lines in order after the
command echo in step 12, `Run Hum preflight`.

```text
phase_progress: wo25-unit-c-equivalence-powershell completed
test cli::public_focused_evidence_resolves_authenticated_pwsh7 ... ok
Windows Full part completed: main
```

The raw step log had SHA-256 `319b1e0a1301fb0a170615d65a44c3a49971cabf66644f24f780b3bb0aa7c54a`.
The three timestamped lines had SHA-256 `ea0e2a0a9b977ab17832c132b44d55339ee5e36e79421c4b21e47fb79f576b70`.

Scheduled run `49143207468/1` was the newest eligible Main Full before push,
readiness and merge. Windows (`151172764866`) and Ubuntu (`151172764842`)
passed. The run was 1.56, 2.70 and 3.02 hours old at those checks, respectively.

Windows (job `151234466693`) and Ubuntu (job `151234466457`) passed automatic
post-merge Full run `49162511377/1` on the landed merge commit.

Laptop Full remained **BLOCKED** under the WO44 Item A exception because
Windows PowerShell 5.1 remained `Restricted`. Local Full was never attempted
on the implementation candidate. The exception ended with Item A.
The advisory earned no gate credit.

Item A is complete. WO44 remains active. This record authorizes no new work.
Keep the print-edition fixture in scratch for future comparison.

<!-- workorder-current-authorization-gate:end -->
