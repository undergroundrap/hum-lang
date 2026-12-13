# Hum Testing Strategy

## Fixed validation profiles: reviewed-policy first version

This increment is separate from unfinished WO25 Unit D. It changes when
existing checks run, not what a Full result means. Local editing uses affected
selectors plus applicable format/check/Clippy and hygiene. A local focused
result is not a CI result. The typed commands are
`hum-dev evidence language|runtime|compiler --pwsh ABSOLUTE_PATH`;
`full`, `exhaustive`, `focused`, and `status` retain their existing meanings.
There are no arbitrary skip switches.

| Profile | Existing work selected |
| --- | --- |
| Language | Short real capture/exit smoke; format; root all-target checking, compiler suite and warnings-denied Clippy; compiler build; example checking; word-count resolve/graph/linked-obligation and explicit-entry checks; hygiene/readiness. |
| Runtime | Language plus shared integer-sign and constant-Text interpreter/native/CLI contract blocks. |
| Compiler | Language/Runtime consumers plus the shared compiler front and corpus blocks: privacy compile-fail checks, WO22/23/24 production-predicate mutations, compiler exact selectors, source audits, all existing CLI/corpus/projection checks (including use-after-move runtime and ownership JSON). |
| Full | Complete preflight, harness/restricted pair, source audits, exact selectors, restoration and infrastructure mutations, plus Ubuntu exhaustive. Existing order is preserved; shared groups are invoked, not copied validators. |

All normal CI profiles also run the existing Ubuntu exhaustive canonical-seal
check. Compiler calls the same front/corpus bodies as Full, in the same order;
it does not replace CLI and projection obligations with root Rust tests.
Language/Runtime omit those additional compiler corpus/source-audit blocks.
All normal profiles omit the complete capture matrix, infrastructure campaign,
Full receipt and ledger. Omissions are recorded,
not credited as passes. Normal rejects a Full-receipt request before work
and emits a distinct terminal marker. Each group's elapsed time encloses
only that group; overlapping job durations are not summed as wall time.

The accepted base's `tools/check_ci_policy.ps1` owns this finite table.
Malformed, duplicate/case-ambiguous, incomplete NUL, or invalid UTF-8
inventories cannot select cheaper work. Unknown paths and empty changes select
Full; strongest wins. Git raw records are completely validated before any
paths are published. Query failures or ambiguous inventories select Full.

| Changed paths | Route |
| --- | --- |
| Exactly `examples/probes/word_count.hum`, `README.md`, `docs/LANGUAGE_REFERENCE.md` | Language |
| `src/run.rs`, including the shipped three-file word-count change | Runtime |
| Literal registered compiler sources, examples and `.hum` fixtures, including `src/parser.rs`, `src/type_check.rs` and the ownership corpus | Compiler |
| Workflows, tools, crates, Cargo files, programs, governance/decisions, testing/release/schema policy, Work Orders, evidence fixtures, anything unlisted | Full |
| Normal paths mixed with infrastructure or unknown ownership | Full |

The registry is a closed list in accepted policy, not glob families or a list
generated from candidate files. New lookalike paths cannot admit themselves.
Only regular `100644`-to-`100644` modifications can use normal profiles.
Additions, deletions, either side of a rename, mode changes, symlinks and
gitlinks select Full, even at registered names. Schema, governance and policy
documents are Full, not ordinary documentation by extension.
Diffs use PR base to the checked-out integration commit, without rename
detection so both names participate. Its parents must match base/head. Record
those SHAs, integration SHA/tree, profile and run/attempt. Base changes require
fresh integration evidence.

### Session AQ main source audit

From the checkout root, run this PowerShell 7 command to check the Session AQ
main-source condition that failed in PR #126.

```powershell
pwsh -NoProfile -File ./tools/check_all.ps1 -SessionAqMainSourceOnly
```

From another working directory, provide the script path and the checkout to
inspect explicitly.

```powershell
pwsh -NoProfile -File /path/to/hum/tools/check_all.ps1 -SessionAqMainSourceOnly -RepoRoot /path/to/hum
```

The switch runs `Assert-HumSessionAqMainSource` in `tools/check_all.ps1`, the
same assertion the compiler corpus uses for `src/main.rs`. It needs only the
PowerShell process and that source file. Exit `0` reports a source-only pass.
Exit `1` prints the existing AP or AQ rejection on stderr. Exit `2` reports
`UNAVAILABLE` with the reason, such as a missing input or an incompatible
combination with `-EvidenceTier`, `-PhaseDiagnostics` or a Full receipt.

This result covers the main-source assertion. Compiler corpus, hosted Full,
Windows PowerShell 5.1 capture and merge approval each require their own evidence.

### F4 Core source audit

From the checkout root, run this PowerShell 7 command.

```powershell
pwsh -NoProfile -File ./tools/check_all.ps1 -F4CoreSourceOnly
```

From another directory, use the absolute path to the intended checkout's
`tools/check_all.ps1`. The script's checkout supplies the source, including
untracked Rust files in the existing scan of `src/`, `crates/` and
`experiments/`.

`Assert-HumF4CoreSourceAudit` runs the same source assertions and readers as the
Compiler front. The focused command reads source in PowerShell without
writing files or launching another process.

- Exit `0` prints `F4 Core source audit passed (source-only)` after the whole assertion returns.
- Exit `1` prints the original F4 rejection on stderr.
- Exit `2` prints `F4 Core source audit UNAVAILABLE` and the cause on stderr.

Use the switch by itself. It excludes explicit `-SessionAqMainSourceOnly`,
`-RepoRoot`, `-EvidenceTier`, `-PhaseDiagnostics` and nonempty
`HUM_EVIDENCE_RECEIPT`. A source-only result carries no Compiler, corpus, Full
or CI credit.

### Local compiler feedback

From the root of a trusted checkout, run one command after editing.

```powershell
pwsh -NoProfile -File ./tools/check_local_feedback.ps1
```

Use PowerShell 7.7, a native Rust toolchain with Cargo, a working linker and
the locked dependencies already in Cargo's cache. The laptop setup uses
Rust 1.96.0 and Windows x64 MSVC. Use the default native debug layout with
ordinary directories and a writable temporary directory outside the checkout.
No prebuilt Hum, Node, setup script or network access is needed. Leave
`HUM_EVIDENCE_RECEIPT` unset and pass no arguments.

The script builds its own checkout with `cargo build --offline --locked`
and selects the root package's `hum` binary from Cargo's completed JSON
output. Only Cargo build products under `target/local-feedback/` persist.
Each invocation accepts a Cargo-confirmed up-to-date build and reruns both
default `hum check` probes. The first checks the exact H0646 rejection of
Text addition, including the diagnostic, location and help. The second checks
the known integer example. The script removes its temporary fixture copies.
Finally it runs the Session AQ and F4 commands above, including their normal
handling of local edits and F4's scan of untracked Rust sources.

Example output with illustrative per-row times on Windows

```text
[58.220 s] Build | PASS | Cargo confirmed <checkout>\target\local-feedback\debug\hum.exe
[0.072 s] H0646 | PASS | original.hum — one H0646 at 5:12 with integer help
[0.061 s] Integer | PASS | add.hum — clean integer addition
[0.823 s] AQ | PASS | Session AQ main source audit passed (source-only)
[5.109 s] F4 | PASS | F4 Core source audit passed (source-only)
Summary | Build=PASS, H0646=PASS, Integer=PASS, AQ=PASS, F4=PASS | Advisory only. No CI, Full or merge credit.
```

- Exit `0` requires all five rows to pass.
- Exit `1` means a build error, an unexpected compiler result or a source
  assertion failed. A failed build leaves both probes `NOT RUN`. A failed
  probe does not suppress the other probe.
- Exit `2` takes precedence for `UNAVAILABLE` evidence, including missing
  tools, missing cached dependencies, a changed integer fixture, a child
  timeout or incomplete output. `NOT RUN` identifies work that depended on
  a missing prerequisite. Refused admission leaves all five rows unrun.
  Both source commands run independently of build and probe results once
  admitted.

The five-minute target measures launch to the first correct actionable
failure or the final passing row on each sample. A child timeout cannot
satisfy it. This advisory covers two CLI cases and two structural audits.
It certifies no runtime behavior, test suite, platform, capture harness,
Compiler or Full profile. All pre-push checks and merge requirements remain.

### Optional single-file semantic merge review

Use this local advisory to ask whether a particular task invocation fails
after a clean merge. It runs the full probe matrix every time. It earns no
CI or merge credit and makes no claim about a project or untested inputs.

From the trusted checkout root on 64-bit Windows, use a verified PowerShell
7.5+ application, Git for Windows with `merge-tree --write-tree --merge-base`,
and an independently verified Hum build. Set `$Pwsh7`, `$Git` and `$Hum`
to absolute application paths. Use the native `git.exe` and `hum.exe`.
Set `$Plan` to the reviewed JSON file, `$History` to the offline bare Git
directory and `$Scratch` to an existing private output directory outside
the checkout and history. Use ordinary absolute paths on fixed local
disks, without links. Obtain `$PlanHash` and `$HumHash` as independently
verified lowercase SHA-256 digests.

```powershell
& $Pwsh7 -NoProfile -NonInteractive -File ./tools/review_semantic_merge.ps1 -Manifest $Plan -ManifestSha256 $PlanHash -Repository $History -ScratchRoot $Scratch -Git $Git -Hum $Hum -HumSha256 $HumHash
```

Approve the exact, stable fixture histories, binaries, benign tasks, data
and destinations beforehand. A hash identifies bytes only. Never run
untrusted PR code. This tool provides no hostile-code sandbox. Keep all
fixture material in scratch. The reviewer reads only ordinary objects
into a private Git directory, ignores packet configuration and refs,
requires one exact common base and a clean, pinned merge, and materializes
only the named sources in four fresh directories. Use small offline fixtures
with ordinary, non-executable files. Unrelated documents can remain in the
trees. Give each selected file a standalone module without apps. An app
could shadow a top-level task during explicit entry lookup. No imports or
cross-file paths are inferred.

This example shows one conditional probe. Substitute the approved packet's
actual pins and probe data before reviewing and hashing the manifest.

```json
{
  "schema": "hum.review/1",
  "buildSha256": "31e85e6975839c2375be3ed6cdc7cef04f54a2b65cb6effa8af41ec0c8e9e1de",
  "base": {"commit":"fa54bc2cd4b13474196ab1c402e92fec23afb4ff","tree":"0f6ab82180e3d59f963855c02cb45847f8290331"},
  "left": {"commit":"641d72d424efb430462e89c281ac1e19c1cd0596","tree":"59ba412780d2b78221c4ee444e1b7db731a8df32"},
  "right": {"commit":"fe3eb9c5025179422161aace2dadf1e77e21b823","tree":"2bf2c0b6f86077cf17fc814a1d86967c6e806391"},
  "mergeTree": "17eecb662344057b9c4feafc73a1c834cfd3f507",
  "probes": [
    {"name":"sample-small","file":"examples/core/scratch_pack_quotes.hum","task":"sample_quote","args":[{"type":"Bool","value":false}]}
  ]
}
```

Use strict UTF-8 JSON with exactly these fields, canonical strings and
numbers, unique keys, names and invocations. Use full lowercase Git SHA-1
IDs and relative slash-separated `.hum` paths. The limits are 128 KiB for
the manifest, 1 to 128 probes, 24 ordered arguments each and 2 MiB per
source. Use JSON booleans for Bool, safe integers for Int and nonnegative
safe integers for UInt. Text accepts empty strings, spaces and apostrophes
up to 512 UTF-16 units. Leading hyphens and control characters are refused.
The manifest cannot supply commands, executables, environments or grants.

On base, left, right and merge the reviewer runs graph, resolve, check,
type-env, type-check, core-preview, core-lower, core-verify, full-type-check,
effect-check, ownership-check, resource-check, profile-check, ir-readiness
and test-skeletons for each file. It then invokes every named entry with
its exact arguments, including after another task refuses. Children run
one at a time without a shell, with closed stdin and a clean environment.
A Windows job contains each child from launch. Limits are 180 seconds per
child, 900 seconds overall, 32 MiB per stream, 256 MiB total captured output
and 10 seconds for owned cleanup. An incomplete capture blocks attribution.

- `OBSERVED` records actual exits, output and diagnostics. A missing entry
  is `NOT RUN` even if Hum reported a trap.
- `PATH` identifies direct H0702 refusals or infers a unique resolved chain
  of return calls, optionally selected by one immutable Bool parameter.
  The supported provider is a leaf. A further call could re-enter it and
  reject the same predicate on different arguments, so the path then stays
  unknown. Locations come from that revision. Inference supplies no runtime
  trace. An ambiguous path stays `UNKNOWN` independently of attribution.
- `ATTRIBUTION` compares the identical invocation on both parents and the
  merge. A new supported refusal requires two passes and a merged failure.
  The same provider signature and needs predicate can identify an existing
  failure across shifted lines. Missing or mismatched evidence gives
  `UNKNOWN`. A passing invocation gives no assurance of merge safety.

Exit 2 means invalid input or unknown attribution, taking priority over
exit 1 for a new failure. Exit 0 may include existing failures. Inspect
`report.json`, stage receipts, retained files and raw streams under the
printed `OUTPUT` path. Before using a printed `REPLAY` command, verify the
executable and source hashes again and use a trusted PowerShell 7 session
with native argument passing and `.EXE` in `PATHEXT`. The command runs that one entry from its
retained directory. Keep the whole directory for review or remove only
that invocation's output directory after confirming cleanup.

### Pre-push gates (BDFL ruling, 2026-09-25)

The local pre-push gates are:

- `cargo fmt --all -- --check`
- `cargo clippy --workspace --all-targets -- -D warnings`
- `cargo test --bin hum`
- `tools/test_ci_policy.ps1`
- hand-running the exact commands behind any added or changed Session AB
  assertions, and inspecting their output

The local `tools/check_all.ps1 -EvidenceTier Fast` is not a pre-push
requirement. The implementer VM is Linux-only, so a local run never covered
Windows; the CI fixed profile (Full for `src/` changes) is the gate.

Code PRs open as drafts. Red CI on a draft is expected and acceptable: `main`
is protected and nothing merges on red. A PR is marked ready only once CI is
green, with the run ID reported.

### Workflow and trust boundary

`validation.yml` runs on PR updates, nightly schedule, or separately authorized
manual integration validation. It selects using accepted-base policy and
calls the unprivileged shared `ci.yml` executor on both platforms.
A base without policy selects Full bootstrap, never proposed-policy fallback.
Policy/workflow/validator changes select Full; independent review inspects old
and proposed semantics. The separately owner-authorized `hum-full-validation`
label only increases coverage to Full; it cannot waive failure.

Each platform checks actual selected-step outcomes and conclusions. The
always-running `Hum required validation` job requires successful planning
and evaluation, recognized profile, matching integration/run/attempt and PR
provenance. Failed, missing, cancelled or unexpectedly skipped work rejects,
including failure masked by a successful step conclusion.

This is maintainer-reviewed trust, not hostile-workflow attestation. A malicious
PR could rewrite execution and acceptance together. Independent review of
definitions and execution plus owner approval is the accepted boundary.
A badge or App-level restriction is not exclusive workflow identity.
No custom publisher, privileged PR checkout, App, credentials, or checks/status
write permission is introduced. Grants are contents/actions read, with PR
metadata read for planning. Auto-merge remains off; publication and required-
check/settings activation need separate authority.

### Health, rollout and recovery

Normal PR planning and ordinary main-push admission check the latest scheduled
`validation.yml` main run,
never an older green run behind a failure. It must be completed/successful on
both platforms with Full preflight, Ubuntu exhaustive and cleanup completed,
and no more than 30 hours old from creation. Missing, pending, failed,
cancelled, foreign, stale or ambiguous metadata blocks normal admission.
Schedules may be delayed or dropped; a schedule alone proves no freshness.

Immediately before integration the reviewer/owner repeats the same health
check using current GitHub run/attempt/job metadata and checks current PR
base/head/integration provenance. The accepted `Assert-HumIntegrationHealth`
and `Assert-HumIntegrationJobs` functions validate those read-only responses.
This publication check is procedural: already-green checks are not revoked
automatically when health expires or a later nightly fails.

Bootstrap and repair use separately authorized two-platform Full evaluation
of the exact rollout/repair integration candidate, independent of old health.
Infrastructure automatically selects Full; a separately authorized Full label
supports an otherwise-normal repair. Review and owner approval bind that Full
result to integration. No result is renamed nightly and no failed current
Full result is waived. Normal admission resumes only with actual fresh
scheduled health. Tags/releases retain exact-candidate Full/exhaustive checks.

Ordinary main pushes use accepted policy from the actual pre-push revision,
not policy modified by the push. The complete `before..head` range is inspected
edge-by-edge (all merge parents), including edits reverted before the final
tree. Mixed work selects the strongest route. More than 512 commits, shallow,
missing or unresolved history and absent pre-push policy select Full; there is
no last-commit or candidate-policy fallback. Tags remain Full. The existing
authenticated status-only exception takes precedence and is unchanged.
Normal main pushes, PR/nightly/manual evaluations cannot emit a compatible
push summary or Full anchor. Rollout still requires separately authorized
two-platform Full validation, followed by genuine fresh scheduled health.

### Evidence still required before rollout

`tools/test_ci_policy.ps1` exercises real routing and aggregation owners with
owned Git objects and metadata corruptions. Dispatch controls substitute
costly groups and prove routing, not execution of those groups.
The short `-CompilerConsumerOnly -HumPath ABSOLUTE_PATH` control executes the
actual shared use-after-move runtime/projection consumers, not the whole
Compiler profile. Source-body and omission controls protect shared coverage;
they do not establish complete-profile or native Ubuntu execution.
`-ProfileSmokeOnly` uses real contained short children and proves only smoke
obligations. Preserve credited unaffected evidence.

Independent whole-change review, current-candidate two-platform Full rollout,
real PR failure/skip/cancellation/provenance checks, nightly bootstrap/recovery
and publication-time health checks remain necessary. Measure queue, setup/cache,
each group, platform job and aggregate wall time on ordinary PRs, reporting
cold and warm separately. The 5-10-minute target is unmeasured; historical
Full or short control timings demonstrate no speedup. Unit D and I09 remain open.

## Portable shell and hook boundary

New Hum orchestration is owned by `hum-dev` and PowerShell 7. Every production
PowerShell route requires typed `--pwsh <absolute-path>`; ambient executable
discovery is not authority. Process launches bind that authenticated ordinary
executable, repository-rooted script, argument vector,
and explicit `PATH` and `PSModulePath`; malformed UTF-8, CR/LF/NUL, missing
executables, and paths outside the repository fail before process creation.
Commit-message semantics are owned by `hum-dev commit-message check`; shell
utilities such as `sed`, `grep`, and `cat` have no substantive validation role.

The retired Windows PowerShell 5.1 obligations were exact stdout/stderr byte
capture, exit retention, one absolute timeout, containment-before-resume,
descendant quiescence, and owned cleanup. The PowerShell 7 capture matrix keeps
each obligation and runs on Windows and Ubuntu. CI authenticates the selected
PowerShell 7 application before any evidence lane. Full producers bind its
runtime, numeric version, and executable SHA-256 into the canonical V2 summary;
platform-specific identities are authenticated independently.

Date: 2026-07-06

## Thesis

Testing should be part of the language surface, not an afterthought hidden in a
separate framework.

Hum should support two related forms:

```text
tests:
  empty title is rejected
  saved task can be shown
```

and:

```text
test add task rejects empty title {
  does:
    expect add task("") fails with TaskError.empty_title
}
```

`tests:` is an obligation. `test` is executable evidence.

The canonical `integer_sign` corpus is permanent compiler evidence rather than
a demo: positive source/interpreter/native parity covers negative, zero, and
positive inputs, while dedicated fixtures bind layout diagnostics and thirteen
initialized production-predicate mutations. The exact-selector ledger carries
five feature selectors and must remain ordered and exact-once.

## Why This Matters

A senior engineer reads requirements and immediately hears test cases:

- precondition should reject invalid input
- postcondition should be checked after success
- edge case should get a regression test
- security promise should get an adversarial test
- cost claim should get a benchmark or static cost check

Hum should make that translation visible.

## Test Kinds

Hum should eventually support:

- unit tests
- integration tests
- property tests
- fuzz tests
- regression tests
- model tests
- contract-generated tests
- benchmark tests through `benchmarks:`

Benchmarks are related, but separate. A test checks behavior. A benchmark checks
measured performance.

## Top-Level `test`

A `test` is a top-level form.

```text
test add task rejects empty title {
  why:
    empty tasks should never be saved

  uses:
    fake tasks

  covers:
    add task
    TaskError.empty_title

  does:
    expect add task("") fails with TaskError.empty_title
}
```

Tests may use the same intent blocks as tasks where useful:

- `why:` explains the test's purpose
- `uses:` names fixtures or capabilities
- `changes:` names test state that may change
- `covers:` names tasks, branches, contracts, or risks
- `needs:` declares generated input assumptions
- `watch for:` records tricky test hazards
- `cost:` prevents tests from becoming accidentally expensive
- `does:` contains executable expectations

## Property Tests

Property tests should be first-class because they match Hum's contract style.

```text
test add task saves any nonempty title(title: Text) property {
  needs:
    title is not empty
    title is not only spaces

  covers:
    add task ensures new task is saved
    add task ensures new task is not done

  does:
    let result = add task(title)
    expect result is ok
    expect tasks contains task with title
}
```

## Fuzz Tests

Fuzz tests should come naturally from `watch for:` and `protects:`.

```text
test fuzz task titles(title bytes: Bytes) fuzz {
  why:
    title input may contain unusual bytes or whitespace

  covers:
    add task watch for title may be only spaces

  does:
    let title = decode text title bytes or ""
    call add task(title)
    expect no panic
}
```

## Regression Tests

Regression tests should not get their own top-level keyword.

Use the same `test` form with a `regression` kind:

```text
test empty title with spaces is rejected regression {
  why:
    prevent blank-looking tasks from being saved again

  regression:
    found when title "   " was accepted as nonempty

  covers:
    add task watch for title may be only spaces
    TaskError.empty_title

  does:
    expect add task("   ") fails with TaskError.empty_title
}
```

Why not a separate `regression` top-level form?

- It adds another concept for beginners.
- It duplicates `test` behavior.
- It makes tooling branch around syntax instead of metadata.
- It weakens the simple rule: behavior evidence is always `test`.

Regression tests should still be first-class in tooling:

```text
hum test --kind regression
hum test --changed-contracts
hum test --stale
```

A regression test should usually include a `regression:` block that records the
bug, incident, issue, or failure mode it prevents.

## Generated Tests

Hum should generate test skeletons from:

- `needs:` invalid cases
- `ensures:` success checks
- `fails when:` error cases
- `watch for:` edge cases
- `protects:` adversarial cases
- `cost:` static cost checks
- `benchmarks:` measured performance checks

Generated tests should be visible source or generated artifacts, not invisible
magic.

## Test Diagnostics

Test failures should preserve blame:

```text
error[HUM-TEST-004]: expected `add task("")` to fail with `TaskError.empty_title`

blame:
  test add task rejects empty title

related contract:
  add task fails when title is empty
```

The test runner should link failures back to contract blocks.

## Brutal Warning

Do not let `tests:` become a checkbox list that nobody runs.

If a task declares `tests:`, Hum tooling should show whether each obligation is:

```text
missing
generated
implemented
passing
failing
stale
```

A stale test is one whose covered contract changed since the test was written.

## Milestone 0 Scope

Milestone 0 should parse top-level `test` blocks, emit them into the semantic
graph, and print generated Hum `test` skeletons for obligations that do not yet
have exact `covers:` links. It does not need to run them yet.

Milestone 1 can execute basic tests against the interpreter or tiny executable
core.

WO24 permanent evidence binds the canonical constant-Text program to six exact
selectors and N01-N08 initialized mutations. It proves source-literal mutation
changes artifact identity and interpreter/native output, unsupported typed
shapes stop at H0635, deny-first consent reaches neither JIT nor output, v2 live
equality is required, one finalized invocation/store occurs, unsupported
targets cannot earn readiness, and rejected native requests never fall back.
The prior 112-selector order remains intact and the append-only ledger contains
118 case-sensitive unique selectors.
