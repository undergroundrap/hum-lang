# Hum Work Order 45 — Index statement source lines once

Date: 2026-12-14
<!-- hum-active-workorder:v1 -->
Status: ACTIVE — Item A completed in PR #141.
Owner: BDFL (Ocean).

## Starting point

PR #139 recorded completion of WO44 Item A. This rotation archives WO44.
Its validation exception expired with that item. WO45 grants no exception.
The accepted draft has SHA-256
fb1a627aef4d4f3347ef40d903f586cd094794e936afcd3c64b89b9f77b32654.

The baseline and measurements below refer to the pre-issuance experiment.
The record rotation referenced there is the transition from WO44 to WO45.
Re-pin the landed rotation before any separately approved Item A work.

## Item A — One parser improvement

Remove repeated scans from byte zero when the parser checks a retained
statement token against its source. The only allowed implementation change
is the reviewed patch to `src/parser.rs`, mode `100644`, including its one
new unit test. Keep the Node adapter. Leave the reader, APIs, resolver,
occurrence analysis, diagnostics catalog, other tests, dependencies, CI and
validation tools unchanged. The remaining cost of admission is a separate
question. Keep witnesses, counters, benchmarks and receipts in scratch.

### Baseline and review boundary

| Identity | Pin |
|---|---|
| Main after PR #139 | `0f45c6cfee5f770eb76009f4d99eba4caac12af9` |
| Base tree | `8af5dd21924c93f23fb88a6c3631b99c130b4ee2` |
| Reviewed scratch tree on that base | `1f5516eb8e5b31c2ff13a2df824a3ba16b7fd852` |
| Parser blobs, before and after | `15290c0f88f9bb5818fd94d2e2cc9dd5415a901c` → `f7466229d3a45210b858d67f2fbd03a610db28aa` |
| `parser.diff` SHA-256 | `ae7e44375a49a75fe2e03e2c95fff6e682c57f4e28435e693702ba6f7773d780` |

Verify live main and reproduce this tree from the patch in an isolated
index. Re-export the Git full-index binary diff without external diff, text
conversion or rename detection and compare the raw bytes. Stop on drift.
A later, separately approved record rotation would change the base. After
it lands, re-pin that commit and tree before separately authorized Item A
work. Reconstruct only the identical parser delta there, require the same
blob pair and diff hash, and independently verify the new tree. Never use
the pre-rotation tree as a post-issuance integration pin.

## Acceptance

### 1. Count the work on a 30-byte task

Use `runner/witness.hum` exactly, UTF-8 without BOM, three LF separators,
two then four spaces of indentation and **no final newline**. Its SHA-256
is `f8841a1c92f948e9e367df1e66dca8ef6dbdb020b3645dd7ec904b2bb8634ad0`.

```hum
task f(){
  does:
    return
}
```

In disposable source exports use the frozen `count.cjs`, `Regression.ps1`
and `assert-bound.cjs` procedure. Count actual byte visits by the statement
line locator, including index construction and any fallback scan. Count
calls to `source_revision_contains_spelling` independently. Exclude token
comparison and other compiler work from the byte measure. Keep counters
out of both product and timing builds. Use isolated build directories.

| Command in `runner` | Lookups on each build | Base locator bytes | Candidate locator bytes |
|---|---:|---:|---:|
| `hum check witness.hum` | 73 | 2,117 | 30 |
| `hum run witness.hum --entry f` | 175 | 5,075 | 30 |

Both commands must succeed with unchanged results. The task returns `()`.
The one-source-scan assertion must fail on the base for excess byte visits
and pass on the candidate with every lookup intact. Exclude only the
dedicated counter line from diagnostic comparisons in these instrumented
exports. Removing the return yields the valid 19-byte `empty.hum` control,
zero spelling lookups and an up-front index scan of 19 bytes on the candidate.

Repeat all 24 counter rows, including the prefix/suffix placement controls.
For the 8 KiB prefix and 16 bindings, the run must retain 8,575 lookups
and reduce 71,673,875 locator visits to 8,488. Keep this count control
separate from the 128 KiB timing workload.

### 2. Preserve the source of truth

- Build LF start offsets once per immutable parser input. Share that index
  across body and contract statements and retained validation. Only use
  offsets when `Arc::ptr_eq` establishes the very same revision allocation
  as the projected statement. Names, paths, equal contents and equal lengths
  cannot establish that identity. A foreign revision must use the original
  split lookup over its own bytes. No cross-revision cache.
- Keep byte columns and lengths, CR stripping and exact token spelling
  checks for single tokens and token sequences. Preserve LF, CRLF, blank,
  trailing-empty and unterminated final lines, UTF-8 and empty input. Zero
  and absent line numbers must yield no match. The index grants no authority.
  Preserve projection and retained authority comparisons, order, source
  owner, occurrence, schema, block and section binding checks.
- Exercise `parser::tests::statement_lines_match_split_on_original_and_substituted_revisions`.
  Confirm both paths against split semantics, including foreign lines with
  different boundaries. Verify the code checks allocation identity even when
  bytes are equal. Preserve existing corruption, substitution and precedence
  controls including single H0012 rejection, H0013 and H0642 ordering.
- Compare complete ordered diagnostics, locations, help, warnings, stdout,
  stderr and exits using the same paths on both builds. Preserve H0105,
  H0109, H0301 in order on the amplified check, including the line shift
  between prefix and suffix. Repeat the seven behavioral controls for
  granted/denied output, H0801, clean contracts, H0702 and H0703. Repeat
  the independent mixed-line-ending, multi-file order and bounded-read
  probes. No changed blame, failure chain, event linkage or capability grant.

### 3. Replay the frozen evidence

Use the sealed reader, exact original graph bytes, producer statuses and
argv from the scratch packet. For every case compare **both raw streams
and the exit code directly between builds**, without normalization, under
identical working directories, paths, arguments and grants. Validate each
against the frozen outcome as well. Only when comparing to the historical
wrapper may its one monitor line and relocated input path be accounted for.
Preserve the ordered report bytes. Never infer that tests executed.

| Control group | Required result |
|---|---|
| `hole`, `escaped`, `order`, `intact`, `mixedValid` | Exit 0, exact ordered output |
| `excessive`, `suffix`, `unknown`, `truncated`, `missing`, `conflict`, `errors`, `depth`, `malformed`, `pending`, `graphError`, `mixedPending`, `nonzero`, `bytes` | Exit 1, empty stdout, exact refusal |
| `empty-first` and `empty-last` | Both exit 1, empty stdout, `ReadError.obligations` at `reader.hum:545:13` |

The last two inputs insert an empty `test_obligations` member before or
after the existing one in the same task. Preserve duplicate keys byte for
byte. Keep H0601 at `fixtures/pending.hum:191:5` and `check_refused` at
`reader.hum:51:9` even with zero unlinked obligations. Also compare
`check`, `graph` and `test-skeletons` on the seven source fixtures, 21
additional stream/exit comparisons. Missing evidence or any mismatch stops acceptance.

## Release measurements

Use the frozen `Pairs.ps1` and `Mini.ps1` protocol on the Windows x64 MSVC
laptop. Both uninstrumented builds use Rust/Cargo 1.96.0, the same lockfile
and `cargo build --release --locked --offline --bin hum` with a designated
target directory. Pin the input trees and executable hashes and keep each
image separate. Never substitute a counter or profiling image. On a new
base, build and bind the new pair to that base and candidate. Historical
receipts describe the reviewed experiment only.

Use identical `runner` paths, inputs and argv for both builds. Run fresh
processes serially, one excluded warmup pair for each workload, then six
measured pairs, odd baseline first and even candidate first. Include the
original reader on `input.graph` with statuses 0/0, no-read 7/0, reader check,
`prefix-131072-16.hum`, the padded one-return control, `startup.hum`,
the 30-byte task and empty body. Keep the exact single-file read grant and
locality attestation, and stdout grant where used. Measure wall time through
exit and pipe drain. Reject missing accounting, unequal outputs or statuses.
Retain each pair, both order medians and the median of the six individual
percentage changes. Report maximum measured Windows job peak private bytes
in MiB, excluding warmups. Keep parallel parity work outside the timing run.

| Reviewed observation | Result |
|---|---|
| Original reader | 38.523 s → 36.943 s per-build medians. Median paired saving 1.572 s, **4.13%**, six of six faster. |
| Amplified witness, 128 KiB leading comment and 16 bindings | 976.23 ms → 726.76 ms. Median paired saving 252.87 ms, **26.11%**, six of six faster. |
| Original reader peak private memory | **201.3 → 206.1 MiB** across measured process trees. Report this cost separately. |

The bare task and unrelated small program support no speed claim. These
measurements are historical results. They set no future percentage thresholds.
Require the work-count and semantic controls. Report a reversal or conflicting
run orders for owner review before claiming an improvement. Keep the Node
adapter and make no end-to-end admission claim.

## Evidence pins

The private `hum-phase3-admission` packet holds the following SHA-256 pins.
`Replay.ps1` replays those saved builds offline. It cannot certify a new tree.

| Artifact | SHA-256 |
|---|---|
| `phase3-admission-replay.zip` | `4dc6a91644276aa0466ac2a38a64dd5064f3843b021cf92e83ae5ce6691541c8` |
| `replay-pins.json` (scripts, executables and inputs) | `01f5e641894cacfee8af61753bd56d85916807e5ab59fa9e27eb5f129faffbc1` |
| Baseline release | `c3d81d8bb8f0daedaab46d33b3e94551f6f6bfd4f02767555a8d7ed09f7c25b0` |
| Candidate release | `f4f292ef51689db5bd6db4c4a253d63ee2f69c9e09e612ac03a0b51454da986b` |
| `evidence/regression/work.json` | `f64771f8f9b80355bb5ee9fe91a6a2026804ac57344c579311a4567538131632` |
| `evidence/pairs/pairs.json` | `82c54b9445a35593fa599cb7bdc0abe0d19e9ea3d7ead1689ed77ae972ab043f` |
| `evidence/mini/pairs.json` | `10f0c13cbf6ca366479157bec7ba007694a195afa8711f33068499aef77a26d1` |
| `evidence/parity/verified.json` | `f85490dda55fbaf3c73970b4bc15dc0f3402149fa4b3a0f88524c2831a8cb59e` |
| `evidence/summary.json` | `bfd3f4c565e24a77f231f3563fd4b3a4e11a7ea712ce8aa5e670907b859e1868` |
| `reviewer/verdict.md` | `c46fb57f8f2e4552f8d3e4509f6c67236ac86dadc1d1ffbded1f0a95205a0767` |

## Validation and authority

Follow `AGENTS.md` lines 194–220 and 223–285, the accepted-base
`tools/check_ci_policy.ps1`, `.github/workflows/validation.yml` and
`docs/TESTING_STRATEGY.md`. Preserve every existing gate.

1. On the eventual exact candidate require independent review, diff
   whitespace, applicable hygiene/readiness, focused positive and misuse
   checks, `cargo fmt --all -- --check`, `cargo check --all-targets`,
   `cargo clippy --workspace --all-targets -- -D warnings`,
   `cargo test --bin hum` and `tools/test_ci_policy.ps1`. Run the root
   suite including the three CLI targets and the actual exhaustive producer
   (630 + 4,950 + 8,646 = 14,226 pairs). Verify selectors and completion.
   Preserve all Session AB obligations. The earlier clean root suite passed
   777 tests with a plain scratch temp path. Retain evidence of the two
   pre-existing WO29 helper failures with `}` in the temporary path on both
   builds. Use isolated targets and a plain process-local scratch temp path.
   No test, assertion, policy or environment-wide setting change.
2. A regular modification of `src/parser.rs` alone selects **Compiler** on
   Windows and Ubuntu including compiler front, corpus and Ubuntu exhaustive.
   It does not trigger Work Order boundaries. The accepted classifier
   controls. Recheck the actual integration inventory. Ambiguous inputs
   escalate to Full under policy. A separate ordinary record-only rotation
   would select Language with Work Order boundary validation.
3. This change bounds impact to locating bytes in one authenticated
   statement-spelling operation. All comparisons still run. It changes
   neither validation tooling nor routing. Under the conditional local Full
   rule there is no automatic local Full prerequisite for this bounded
   change. The mandatory exhaustive check remains. **Laptop Full is
   BLOCKED**, unattempted on this candidate. WO44's exception expired.
   No exception is granted here.
4. Windows PowerShell 5.1 reports `Restricted`. The Full hum-dev test
   `cli::public_focused_evidence_resolves_authenticated_pwsh7` invokes
   focused evidence, whose Unit C shell-equivalence check also launches
   Windows PowerShell 5.1. That host rejects `tools/test_fast_evidence_capture.ps1`.
   The recorded prior failure is evidence of the machine limitation only.
   If impact cannot be bounded or another local Full trigger applies, stop
   and require unchanged Full on an approved compatible Windows runner under
   existing policy. A hosted substitution would require a separately
   reviewed, explicitly approved and landed WO45-specific exception before
   relying on it. A Compiler PR would additionally need separate owner
   approval for the `hum-full-validation` label to request hosted Full.
   No label, dispatch, substitution, bypass or policy change is authorized.
5. Before any separately approved push, readiness and merge, verify the
   newest eligible scheduled or dispatched Main Full is successful on both
   platforms and at most 30 hours old from creation. Never fall back to an
   older green run. Before readiness and again before protected merge require
   the selected hosted jobs and `Hum required validation` from App 15368,
   bound to the exact base, head, integration parents, SHA, tree, run and
   attempt. Guard any merge by exact head. Verify the landed tree and
   automatic post-merge jobs. No scratch or advisory result earns CI credit.

## Current authorization gate

PR #141 landed the statement line index through branch protection. The
merge used base `45a13bb192005a93af015a878b8a0eab7b5a8778` and the exact
reviewed head `cf5800b59a59606143ffbf1c9db4c796a1055863` as its guard.
The tested integration `e9e97a33b70f5da7700ce548e2282a899fc93b40` and
landed merge `9c860d1f1484704f438a189d939fe0e22b625778` share those parents
and tree `7cdab4b70fc29429c85a9a6048a6ae47158d2519`. Only `src/parser.rs`
changed. The Node adapter was retained.

Automatic PR run `49394944069/1` passed Compiler validation on Windows
(job `152029057274`) and Ubuntu (job `152029057342`). GitHub App `15368`
reported `Hum required validation` passed in job `152051333940` for the
reviewed head, tested integration and tree.

Automatic post-merge run `49440177237/1` passed Compiler validation on
the landed SHA on Windows (job `152187316511`) and Ubuntu (job
`152187315992`). In both jobs, step 8 emitted the Compiler success footer
after the hygiene group passed. Step 28 confirmed the selected work.
Earlier copies printed by the policy tests were excluded. Ubuntu step 15
also passed all 14,226 exhaustive canonical-seal pairs.

These runs earned Compiler credit only. Laptop Full remained **BLOCKED**
and was unattempted on this candidate. No exception applies.

Item A is complete. WO45 remains active. This record authorizes no new work.

<!-- workorder-current-authorization-gate:end -->
