# Hum Work Order 43 — Local compiler feedback

Date: 2026-12-12
<!-- hum-active-workorder:v1 -->
Status: ACTIVE — Item A completed in PR #135.
Owner: BDFL (Ocean).

## Why start with H0646

On the frozen defect before PR #100, default `hum check` accepted `Text + Text`.
All three prototype source audits (AQ, F4 and H0010), valid integer addition and
689 binary tests passed. The direct `original.hum` check exposed the missing
H0646 **61.900 seconds** after a cold launch. The compiler exited 0 with zero
errors. The prototype correctly failed that row and exited 1. On the repair,
the compiler exited 1 with exactly one H0646 at 5:12 and the row passed.

| Prototype input | Cold to H0646 row | Repeat 1 | Repeat 2 | Binary tests passed |
| --- | ---: | ---: | ---: | ---: |
| Defect | 61.900 s | 17.365 s | 17.872 s | 689 |
| Repair | 59.719 s | 16.020 s | unmeasured | 691 |
| Historical clean | 62.057 s | 16.740 s | 16.442 s | 703 |

These are parent-observed row times, including earlier work. On the cold defect
the binary suite finished later, at 93.575 s. The prototype used a pre-landing
F4 adapter and ran more checks in a different order. Its measurements motivate
this proposal. They cannot pass the new command's acceptance tests.

## Base and predecessor

WO42 Item A is complete. Its closeout landed in PR #133 at
164271f34323312ea13111bd7e9b1d6c8ef4966f, tree
1ebb1d39ff8fea221e9294bedb14efd255960f95. Automatic Language and Work Order
boundary validation passed in run 49016811739/1 on Windows (job 150768766004)
and Ubuntu (job 150768766213). This rotation archives WO42. Its exception ended
with that item. Recheck live main before issuance and re-pin the landed
base and all unchanged inputs before any later implementation.

Accepted advisory draft SHA-256
`0950b31bf27b90278c19aa3838dce56567b1144b4a78f00d6be8d6c1dc21a326`.
The owner approved including the following exact exception in the rotation
candidate. Its SHA-256 is
`03f4d11e663ce1906bb1a5a49430613a98bc4cd2fafcf01fae10560ea7a47dc0`.
Only after separate issuance approval and landing does this exception qualify
the local Full requirement in the delivery gate below. It applies only to WO43
Item A. The two proposed implementation paths automatically select hosted Full
together. Verify that selection again before any separately authorized draft PR.

## Proposed local feedback Item A validation exception

Local Full is required for validation tooling under `AGENTS.md` lines 213–217.
This exception applies only after explicit owner approval and inclusion in
the issued Work Order, and only to its local feedback Item A. It replaces
the local Full prerequisite solely for the documented Windows PowerShell 5.1
blocker. All other requirements in the delivery gate stand.

1. **Eligibility.** Recheck the laptop's effective system Windows PowerShell
   5.1 policy and the original failure bytes before relying on this route.
   The historical Full receipt `wo40-perf/local-full-repaired.json` has SHA-256
   `7bd73092d985998c2106fa596197b62d5f1bacca98de882de2b1b17dc672c8d8`.
   Its raw log `local-full-repaired.log` has SHA-256
   `302e9ffd85638e16ff687cda30a348066c9341f84f0a78e7b0c77ee8d831c8ab`.
   The `Restricted` policy prevented the 5.1 child from executing
   `tools/test_fast_evidence_capture.ps1` during
   `cli::public_focused_evidence_resolves_authenticated_pwsh7`. Keep laptop
   Full **BLOCKED**. Record separately whether the candidate ran. Never
   award a pass from those receipts. If an approved host can run unchanged
   local Full, use the normal route. Stop on a different failure, a changed
   blocker or unresolved evidence. Do not change policy or skip tests.

2. **Exact candidate.** After any separately approved issuance lands and its
   checks pass, pin its live base and tree again. Limit the implementation to
   a regular `100644` addition of `tools/check_local_feedback.ps1` and a regular
   `100644` modification of `docs/TESTING_STRATEGY.md`. Independently review the
   exact diff and acceptance receipts. Record base, file modes and blob IDs,
   tree, full-index binary diff SHA-256 and, after a separately approved commit
   with normal hooks, its head and parent. Verify the reviewed bytes again
   before publication. This exception grants no implementation or Git authority.

3. **Before draft publication.** Pass the entire accepted replay, including
   the exact H0646 defect, repair and clean oracles, both source pairs,
   refusal and integrity controls, and separate cold and repeat samples.
   Preserve the 300-second maximum for **each** sample to the first correct
   actionable defect or final green row. A pass of the advisory itself earns
   no gate credit. On the exact tree require every other standing pre-push
   check, including `git diff --check`, `cargo fmt --all -- --check`,
   `cargo check --all-targets`, `cargo clippy --workspace --all-targets -- -D warnings`,
   `cargo test --bin hum`, `tools/test_ci_policy.ps1`, applicable Work Order
   discovery and boundary checks, text hygiene, public and release readiness.
   Preserve the manual check for changed Session AB assertions. None is in
   scope. Keep actual commands, exit codes, output, completion evidence and
   hashes. No other unavailable, failed or incomplete check is excused.

4. **Health and draft.** Immediately before push, before marking ready and
   again immediately before merge, use current GitHub metadata for the newest
   eligible scheduled or `workflow_dispatch` Main Full of `validation.yml` on
   `main`. Require repository, event, branch, SHA, run and attempt identity,
   successful completion and age from creation of at most 30 hours. Verify
   both platform jobs and required steps, including Ubuntu exhaustive evidence
   and Full transport cleanup, using the accepted health functions. Never
   substitute a previous green run. A separately owner-approved non-force
   push may open one draft PR on that exact head before a local Full pass.
   Require the automatic `pull_request` run. No label, manual dispatch, rerun
   or automatic merge is authorized.

5. **Two separate integration checks.** Before readiness and again before
   merge, require a fresh read of live protected main, reviewed head, diff,
   paths, exact GitHub test merge SHA and tree. Its ordered parents must be
   the reviewed live base and head. Its tree must equal the reviewed tree.
   Recheck accepted-base selection and actual execution in the same automatic
   PR run and attempt. Require a successful Full plan, Windows main, Windows
   compiler corpus, Windows WO22/WO23 mutations, Ubuntu main including
   exhaustive evidence, and Ubuntu compiler corpus. Check selected steps,
   completion output and part proofs for all five jobs. Require successful
   `Hum required validation` from GitHub App `15368` on the reviewed head.
   Cross-check branch protection, check ID, job link and required rollup.
   Inspect that job's actual `HUM_CI_NEEDS` plan and result inputs. Bind
   base, head, integration, tree, profile, run and attempt to the review and
   all five role-specific proofs to that integration, tree, run and attempt.
   Verify the workflow's digest and artifact relationships. A badge alone
   cannot establish this binding.

6. **Windows proof at both checks.** Require the following exact executed
   lines in order in one successful `Run Hum preflight` step of the same
   Windows Full main job on that integration and attempt.

   ```text
   phase_progress: wo25-unit-c-equivalence-powershell completed
   test cli::public_focused_evidence_resolves_authenticated_pwsh7 ... ok
   Windows Full part completed: main
   ```

   Match whole timestamped output lines after the shell command echo, within
   that step's time and log boundaries. Exclude validator text, echoed commands
   and lines from other steps, jobs or attempts. Keep the job URL, step number,
   timestamps, raw job and step logs, timestamped excerpt, line numbers and
   SHA-256 hashes. The split main footer above is required. Do not require the
   standalone Full footer from this split job.

7. **Stop and expiry.** Missing, ambiguous, pending, stale, skipped, failed or
   mismatched required evidence blocks the transition. Stop on scope, pin,
   routing, workflow, policy or protection drift. A changed head needs a new
   review and separate approval. Only a separate owner decision may authorize
   readiness or protected merge. Guard any merge with the exact reviewed head.
   Verify landed tree equality and both automatic post-merge jobs on that SHA.
   The exception ends with this item. It changes no shared Full, CI, required
   check, capture, workflow, branch protection or release rule.

## Item A — one command for a maintainer

From the root of a fresh, trusted checkout with the prerequisites below, document
and test this single command.

```powershell
pwsh -NoProfile -File ./tools/check_local_feedback.ps1
```

| Only proposed implementation files | Purpose |
| --- | --- |
| `tools/check_local_feedback.ps1` (new) | Run the debug build, two CLI probes and the existing AQ and F4 source commands. Print each result as it becomes available. |
| `docs/TESTING_STRATEGY.md` (edit) | Give the command, prerequisites, output example, artifact locations, exit meanings, coverage and limits beside the two source commands. |

Use no options or setup script. Require no Node installation, scratch packet,
prototype cache, prebuilt Hum or network access. Keep the replay
harness, corrupt controls, measurements and receipts in scratch. No third
implementation file, new dependency, compiler change or copy of a source
assertion. Return for scope review if either file cannot suffice.

### Execution and evidence

Use the script's own checkout, including ordinary local edits. Run these five
rows once in order. Use argument arrays and separate native stdout, stderr and
exit status. Never infer success from the exit alone. Reject a nonempty
`HUM_EVIDENCE_RECEIPT` before work and leave its destination untouched.

1. **Build.** Run `cargo build --offline --locked --bin hum --target-dir target/local-feedback --message-format=json-render-diagnostics`
   from that root. Require exit 0, a successful terminal `build-finished` and
   exactly one matching executable artifact for this root package's `hum` binary
   inside that dedicated target. Use its resolved path for both probes, even on
   repeats. Never fall back to PATH, an old executable or a different checkout. A Cargo-confirmed fresh artifact
   is valid. A cached check result never is.
2. **H0646.** In a unique temporary directory outside the checkout, materialize
   the frozen 131-byte UTF-8 LF literal below as `original.hum`, including its
   final LF. Run the artifact with `check original.hum` there. Require the exact
   negative oracle below. On false acceptance print the file, expected code
   and location, actual exit and clean result immediately.
3. **Integer companion.** Copy the verified bytes of `examples/core/add.hum`
   to `add.hum` in the same directory. Run `check add.hum`. A compiler rejecting
   every addition must fail this control even if the first probe matched.
4. **AQ.** Invoke the checkout's `pwsh -NoProfile -File ./tools/check_all.ps1 -SessionAqMainSourceOnly`.
   This checks main's occurrence transport and graph validation.
5. **F4.** Invoke `pwsh -NoProfile -File ./tools/check_all.ps1 -F4CoreSourceOnly`
   in a separate process at the same root, with no `-RepoRoot`. This checks
   the Core source inventory, including untracked consumers in the scan.

For AQ and F4 use the landed commands intact. No AST extraction, root rebinding,
in-memory evaluation or second assertion owner. Require exactly their respective
stdout success lines `Session AQ main source audit passed (source-only)` and
`F4 Core source audit passed (source-only)`, empty stderr and exit 0. Preserve
the original first assertion on stderr for a recognized exit 1. Preserve exit
2 and the cause for unavailable input. Missing or malformed completion evidence is unavailable.
No intermediate inventory message earns credit.

For each row print the name, elapsed time, state and reason, including observed
and expected evidence on mismatch. Run independent rows even after failure.
End with a summary listing all five rows and the advisory limit.

| State | Meaning |
| --- | --- |
| `PASS` | Complete expected evidence, including the expected rejection for H0646. |
| `FAIL` | A real compiler error building the checkout, an owned source rejection, or a completed CLI result contradicting the oracle. |
| `UNAVAILABLE` | Cannot assess the row. Examples include a missing tool, fixture or offline dependency, failed launch, timeout, truncated output, missing artifact or empty success without its footer. Cargo exit 101 alone cannot distinguish a source defect from unavailable dependencies. |
| `NOT RUN` | No attempt because a prerequisite failed or was unavailable. Name it. Both CLI probes depend on the build. Neither depends on the other's result. |

On refused admission report the prerequisite as `UNAVAILABLE` and all five
rows as `NOT RUN`. Exit 2 for any unavailable evidence, even alongside a
failure. Otherwise exit 1 for any failure, including its dependent omissions.
Exit 0 requires five passes. No unexplained missing or duplicate row can pass.

### Exact diagnostic oracle

```hum
task render_issue() -> Text {
  does:
    let prefix: Text = "error="
    let field: Text = "hostname"
    return prefix + field
}
```

Acceptance compares these bytes with `H0646_ORIGINAL` in the pinned
`tests/cli_decision0030.rs` and the frozen oracle. Keep the tiny literal in
the new driver so the old compiler can be tested without borrowing its expected
answer from its own tests. No runtime parsing of Rust tests.

- `original.hum` SHA-256 `feb2c2bd06cc0c8224f2b0ea99fe3d40ce4bc91dc9a7afb1c7038a1733bee6bf`.
  Require native exit 1, stdout exactly `checked 1 file(s): 1 error(s), 0 warning(s)`
  and only the following diagnostic and help on stderr.
- `add.hum` SHA-256 `b5a230e6e1e754de90c745f123495c2d4739c6391865888a853c3f85ff143937`.
  Require exit 0, stdout exactly `checked 1 file(s): 0 error(s), 0 warning(s)`
  and empty stderr. A missing or changed fixture cannot pass.
- Compare complete streams, one LF after each displayed line, no trimming,
  substring match, extra warning or second diagnostic. Retain native bytes.

```text
original.hum:5:12: error[H0646]: Integer `+` requires integer operands. Both operands have type `Text`.
  help: Supply integer operands to `+`.
```

## Frozen acceptance matrix

Freeze the commands, inputs, predicted rows, messages, build locations and
timing plan before testing. Unless stated otherwise, unaffected rows must pass. Pin the candidate tree, diff hash and two file
blobs. Use independent disposable roots. The following are source input pins.

| Control | Commit | Tree |
| --- | --- | --- |
| H0646 defect | `bac05a5dc50a0a2ba56a2c77379744be25712b25` | `8223215f16986275b94363808a3bf76f7c34a2c4` |
| H0646 repair | `603a30e518f4168cd1bea8ad25262a0ffb51246b` | `aba452c401bde9dd94246d97cfcf0804be48d9f9` |
| Historical clean | `b3b30f56e64f96204cad77fad90dabbd3c1fb063` | `930b5d9d1839d01525f96cd9e0a2424941b87ce4` |
| AQ defect | `e44643476beb082d7099ac38e76d53357642ee79` | `3e28f83099c4ed625a5d001fe6a3ca3fc59594ad` |
| AQ repair | `4d93546e738fb31a1b199e3ed09a51bdebd4dacc` | `610b4bbb663dff844600e95fcf99588114529718` |
| F4 defect | `f400f4c3406394f91946ba04a2eddc34833fd332` | `d61dd8f6287098e593845a569df04acf02d63774` |
| F4 repair | `00245c312e21860191d4d85fbd78b1d3d164d5d9` | `d82b5269f4d02ae068e5d6ca8cddb4e89cfe797c` |

Older revisions lack one or both source switches. In their disposable copies
only, supply the exact candidate driver and the whole landed `tools/check_all.ps1`
(SHA-256 `0832f7c6d0233b6a796f2b5ee77aaba82e3e286fc4a349e1b92d1cc4d77e262d`).
Record those overlays separately and verify every other input against the
named tree. Build each historical compiler from its own sources, manifests and
lockfile. Confirm the two CLI outcomes separately against untouched defect and
repair trees with the same fixture bytes. Never count a missing historical
switch, old test selector or failed build as detection. Also exercise the exact
candidate as a fresh checkout with no overlays.

| Input or perturbation | Required observation |
| --- | --- |
| H0646 defect | Only H0646 fails. Native exit 0, exact clean summary, empty stderr. Report missing H0646 at 5:12. Overall exit 1. |
| Repair, historical clean, clean candidate | Both exact CLI results and both source passes, five passes total, exit 0. Repeat from a path containing spaces. |
| AQ pair | Defect fails only AQ with `Session AQ main must retain graph validation and add only the canonical runtime occurrence transport over load_program authority`. F4 still runs. Repair passes. |
| F4 pair | Defect fails only F4 with `Replacement F4 Core caller inventory drifted for src/ownership_check.rs: expected 1, found 2`. Repair passes. |
| Benign then untracked edits | Add a comment to `src/main.rs` and a harmless `experiments/effect-bakeoff/src/advisory_probe.rs`. Pass. Replace only that file with `fn probe() { let _ = crate::core_body::analyze_does_section(todo!()); }` plus LF. F4 must reject the unregistered Core consumer and name that path. |
| Wrong answers | Independently move the span, change the code or help, duplicate the diagnostic, add a warning, swap streams or reject the integer companion. Require the affected row to fail. |
| Missing evidence | Simulate exit 0 without output, partial build JSON, wrong artifact and a planted old executable. Require unavailable evidence, never a stale pass. Missing Cargo or offline dependency gives build `UNAVAILABLE`, both probes `NOT RUN`, AQ and F4 still run, exit 2. |
| Failure and refusal | A real Rust syntax error must give build `FAIL` with the compiler reason and both probes `NOT RUN`. Remove `src/parser.rs` separately. Require AQ to pass and F4 `UNAVAILABLE` even if build fails. Exercise inherited receipt refusal and verify zero writes to that path. |

Use scratch-only controls for simulated child results. No production test
switch. Save complete argv, working directories, versions, exits, streams,
observed times, artifact paths and hashes. Distinguish simulated outcomes from
the real three-revision CLI evidence.

## Five-minute target and write accounting

Use this laptop, Windows 11 x64 build 26300, Ryzen 7 8845HS, 8 cores / 16
threads, about 16 GiB RAM, PowerShell 7.7.0, Cargo and rustc 1.96.0,
`x86_64-pc-windows-msvc`, working linker and already cached locked dependencies.
No prebuilt Hum. Document prerequisites for a fresh checkout. Record load and
tool versions with the samples.

Run each pinned pair and clean control serially, one fresh process per sample,
one cold launch with an empty dedicated target and two immediate repeats
retaining only normal build artifacts. Keep OS and dependency caches intact.
Report individual cold and repeat values separately. Use a monotonic parent
clock from command launch to the first visible, correct, actionable failure
on each defect. On green controls time through the last required passing row.
Also report the direct H0646 row, build time and total exit time separately.
**Require at most 300 seconds per sample** to the defined result. A banner,
early unrelated pass, wrong failure or unavailable evidence cannot meet it.
Record all misses. Do not discard slow samples or claim CI acceleration.

Before and after each invocation compare file inventory, byte hashes and
modification times for tracked files and ordinary source inputs, including
untracked edits, plus index and Git status with optional locks off. No
source, tracked file, lockfile or staging change is allowed, even on failure.
Account separately for created or changed build files and sizes under the
dedicated ignored target and for temporary fixtures outside the checkout.
Keep receipts outside the checkout. Remove only the run's own temporary fixtures. Do
not clean other targets. Test with a stale binary present and recheck after
a real source edit. Assume a stable trusted checkout during each run.

## Limits and delivery gate

The two fixture outcomes exercise default `hum check`. The source commands
cover distinct structural failures from #126 and #115. Omit the prototype's
binary suite and H0010 source extraction. The suite missed this defect and
remains a separate pre-push obligation. The #112 visitor incident is distinct
but has no landed standalone owner. Do not copy its 11 statements or claim
coverage. No `hum run`, general corpus, capture, mutation, exhaustive, platform,
Compiler, Full, required-check or merge credit.

In #132 run `48995688010/1`, Windows job `150700280544` emitted the capture
assertion 88.3 seconds after job creation. The saved local PowerShell 7
reproduction took 7.320 seconds. It suggests possible pre-push savings.
Hosted feedback was already early. Keep the capture harness out of scope.

For any later implementation, require the exact-tree replay, independent
review, normal formatting, workspace all-targets Clippy with warnings denied,
Hum binary tests, CI policy, applicable hygiene and readiness checks and local
Full. Keep all standard gates, required App 15368 check, fresh Main Full,
workflows, routing, branch protection and execution policy unchanged.

## Evidence and authority

Frozen scratch packet `hum-advisory-wo42`. SHA-256 pins for `expected.json`,
`measurements/compiled/receipt.json`, `measurements/source/receipt.json` and
`audit.json` respectively follow.

```text
739137a8b6f38da695eb333aed69a6d7c615328d901dbed06251115ddbdeec3e
bf470683775a27695ae44079f55c3df007e474651ab21c319c892affc5e3037e
ea2369ee9aee5ad38499d930c86e309e14aeb7b46f0fbc17ca03df05beeeba4d
711cf6d0bfb3a36b79ab0ed3fc384bb6a57157132d38386e0527a2a7176c8845
```

The sibling scratch index `HISTORICAL_EVIDENCE.json` records the original
raw receipts, input identities, capture evidence, laptop observations and
scope classification. SHA-256 `22a5250a320a88b0c193df872e345a691c11e430d2bb4076b6c8c7e7f88f925e`.
Exclude the interrupted `measurements/first` series. The historical audit
reverified 23 timed invocations and six guard cases. Candidate results are pending.

## Current authorization gate

PR #135 shipped the local compiler feedback advisory through branch protection.
The merge used the reviewed head `2bf445216b75a81296dda6482a7048495839f572` as its guard.
The base was `27aca81042d3dd5a3102f0974bf8730666e31a07`. The two-file diff had SHA-256
`34701afb922ee7148fe8d8076283c5cfd6b9d1e93a56c1ad374bf87a79036e37`.
The tested integration `350f11f89023ad3a16ecc498557ed00a14b21698` and the landed merge
`b247b53eb42827b878200d6fb64028300dcafd42` both have the reviewed tree
`c62fc4f5770cb4b0aeb81a56603d2801a0604824`.

Automatic PR Full run `49032634393/1` passed all five jobs on that integration and tree.
Windows passed main (`150820079898`), compiler corpus (`150820079400`) and WO22/WO23
mutations (`150820079750`). Ubuntu passed main (`150820079822`) and compiler corpus
(`150820079569`). GitHub App `15368` reported `Hum required validation` as passed on
the reviewed head (job `150829699557`). Its plan and all five job proofs identify the
tested integration, tree, run and attempt. The transcript digests matched the retained artifacts.

Windows Full main job `150820079898` emitted these lines in order after the command
echo in step 12, `Run Hum preflight`.

```text
phase_progress: wo25-unit-c-equivalence-powershell completed
test cli::public_focused_evidence_resolves_authenticated_pwsh7 ... ok
Windows Full part completed: main
```

The raw step log has SHA-256 `dee517450d681b2f18c1b4c33047b4de9bca5973c41b4cb275b3594adcaea63b`.
The three timestamped lines have SHA-256 `108062a25f790b8930ebccedda12ccc3892da5077d5420896563da7baaaba2f0`.

The newest eligible Main Full at push, readiness and merge was scheduled run
`49009461368/1`. Windows (job `150745251162`) and Ubuntu (job `150745251175`) passed.
The three checks found the run 3.79, 5.36 and 6.66 hours old, within the 30-hour limit.

Windows (job `150872701959`) and Ubuntu (job `150872702262`) passed automatic
post-merge Full run `49048834774/1` on the landed merge commit.

The final acceptance replay met the 300-second limit in 24/24 samples. The maximum
was 61.632 s from launch through the last passing row on the cold candidate.
Laptop Full remained **BLOCKED** under the issued WO43 Item A exception because
Windows PowerShell 5.1 remained `Restricted`. Local Full was never attempted on
the candidate. The exception ended with Item A. The advisory earns no gate credit.

Item A is complete. WO43 remains active. This record authorizes no new work.
Keep Truth Harness and the blind invoice trial parked.

<!-- workorder-current-authorization-gate:end -->
