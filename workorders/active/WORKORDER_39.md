# Hum Work Order 39 — Adopt the config-update proposal example

Date: 2026-12-08
<!-- hum-active-workorder:v1 -->
Status: ACTIVE — Item A completed in PR #122.
Owner: BDFL (Ocean).

## Evidence and predecessor

WO38 Item A is complete. The WO38 closeout landed in PR #119 at
`9a3da8608d994137a410582cb00b7ed83af08127`, tree
`cf967f5977794836ed3ed43cb8641677f0838f31`. Post-merge run
`47985590318/1` passed on Windows (`147205124256`) and Ubuntu
(`147205124505`).

Config-example adoption draft SHA-256
`9ffe5371da64155dd6a6a281db6bb5b1cdcbbbf3e80fad93558d1435e9648a23`.

The inventory dependency audit projected the single entry before
`examples/tools/wordfreq.hum` in memory. All six pinned CI policy body
digests and the dispatcher assertions matched. Hosted validation derives
its configuration digest from the actual checkout. Item A requires no
additional file for digest pins or policy assertions.

## Item A — Admit the reviewed two-argument example

Adopt the independently accepted `examples/tools/config_update.hum` bytes. Preserve the existing two-argument default-app command, which takes the current retry limit and a `log_level` assignment. Hum validates the assignment and emits a proposal with the new log level and unchanged retry limit. The caller owns the settings file and applies a complete proposal only after a successful response. The caller discards any partial output after an output failure.

The one-file scratch example is tree `49198ba2aa9ac65063c65651c7ce08e40ce076b1`, with base-relative diff SHA-256 `c2ae7801878cdacb06252958546e28cd86822b6d014cc0c82163992f2098414b` and example blob `a310e7613c4b56d81fcf1a9e48ea62175011143a`. Its candidate corpus gate rejects the new path at the pinned inventory check. The accepted base's corpus passes the same gate.

### Implementation allowlist

- `examples/tools/config_update.hum` — add the reviewed example byte for byte.
- `tools/check_all.ps1` — add the example path to `$Supported` in `Invoke-HumExampleCorpusChecks`. Preserve every existing check, sketch, expected diagnostic, and profile route.

The scope excludes the retry-limit extension, a second app, trial fixtures and receipts, compiler source, CI routing changes, and dependency changes. The replacement-agent trial provides separate compatibility evidence. The agent had access to prior legacy case data, so its legacy replay carries no blind-evaluation credit.

### Acceptance

1. Verify the exact reviewed example blob and a one-entry addition to the supported-example inventory. Independently review the complete adoption diff on the issued base.
2. Replay the seven baseline and 12 held-out cases with the original two-argument commands. Preserve output bytes, exit codes and typed refusals. Verify the caller's settings bytes and modification time before and after every Hum invocation. The caller applies only complete successful proposals. Refusals leave caller state unchanged.
3. Run the real repository example corpus gate. The supported inventory includes the new example, each supported example checks in isolation, the two existing sketches retain their expected diagnostics, and the aggregate diagnostic set remains unchanged. Run the applicable local pre-push gates, including local Full for the validation-tool change under `AGENTS.md`.
4. The accepted-base CI policy selects Full. Before integration, verify fresh eligible Main Full and the applicable hosted Windows and Ubuntu Full jobs and required check for the exact tested integration.

## Item A draft publication and Full validation

Laptop Full is **blocked** under the existing Windows PowerShell 5.1
`Restricted` policy. The isolated Full run on reviewed Item A tree
`9c26ec0c250d1f8917c04c4b844a3ce2fdccec88` exited 1 without its
completion footer. The `cli::public_focused_evidence_resolves_authenticated_pwsh7`
test reached the Windows PowerShell 5.1 child, whose execution of
`tools/test_fast_evidence_capture.ps1` failed with `PSSecurityException`
(`UnauthorizedAccess`). This is a blocked local Full result.

| Original laptop evidence | SHA-256 |
| --- | --- |
| `local-full-isolated.json` | `ff22d0e8a0682adf7303f60207d848244da5297626b33ca7b485858ca8b0db78` |
| `local-full-isolated.log` | `245095385d37c23284a65c4c26ef774738b150c3b197d937d91efce7c736e683` |

1. After this amendment lands, verify its landed commit and tree. Replay
   the independently reviewed two-file Item A patch on that commit in
   scratch. Require the same paths and a byte-identical base-relative diff
   with SHA-256 `70e51c4ec3e96aac9b0a336f841355d6452fc4dd98f618998e1485f360c7a298`.
   Re-pin the base commit, candidate tree, and diff hash for independent
   review before publication. Stop on drift.
2. With separate owner publication approval, the re-pinned Item A may be
   pushed and opened once as a draft PR before a local Full pass. This
   exception to the local Full requirement in `AGENTS.md` covers only
   this exact Item A and the documented laptop blocker. All other
   standing pre-push checks and Item A acceptance gates apply. Record
   laptop Full as blocked and keep execution policy and test selection intact.
3. The accepted-base policy selects Full for this patch because it touches
   `tools/check_all.ps1`. This route needs no label. Applying
   `hum-full-validation` requires separate owner authorization under
   `docs/TESTING_STRATEGY.md`. Before push, before readiness, and again
   before merge, verify the newest eligible Main Full is successful on
   both platforms and fresh under the standing health rule.
4. Before readiness and again before merge, require passing hosted Full
   on Windows and Ubuntu and successful `Hum required validation` from
   GitHub App `15368` through the normal validation workflow. Bind the
   results to the reviewed PR base and head, exact tested integration
   SHA and tree, and workflow run and attempt.
5. From that same Windows Full main job, retain these actual output lines
   from the run, excluding text echoed from validator scripts:

   - `phase_progress: wo25-unit-c-equivalence-powershell completed`
   - `test cli::public_focused_evidence_resolves_authenticated_pwsh7 ... ok`
   - `Windows Full part completed: main`

   The split main footer is the applicable completion marker. Keep the
   PR draft while a gate is pending. Stop on drift, failed gates, or
   missing or ambiguous evidence. Merge only with owner approval through
   normal branch protection, guarded by the exact reviewed head.

## Current authorization gate

Item A shipped in PR #122 at head
`f563e714e821545d6dc9582de687a2ea2423cdec`.
Merge commit `bed132dd3cb1d0a2a702d35dc78beac2bf975c54` matches reviewed tree
`5d647e9a18be53ce8f579f6489e850d7f5f6bc91`.

PR Full `48137071671/1` passed on Windows (main job `147728648158`)
and Ubuntu (main job `147728648108`) for the exact tested integration
`9bfae7da3654946218f117cfed3705b7e1cd27af` on that tree. Both compiler
corpus jobs and the Windows mutation job passed. GitHub App `15368`
published the passing `Hum required validation` check `147748947888`.
Main Full `48082568019/1` was green and fresh before push, readiness,
and merge.

These three lines came from the same Windows Full main job's
`Run Hum preflight` step.

```text
phase_progress: wo25-unit-c-equivalence-powershell completed
test cli::public_focused_evidence_resolves_authenticated_pwsh7 ... ok
Windows Full part completed: main
```

The saved timestamped log lines have SHA-256
`c330f343adda8c3e8c191433753ef5fa55f1bc5df2cdf8a425020713349c39eb`.

Post-merge CI `48146622990/1` passed Full on the merge commit on Windows
(job `147762236333`) and Ubuntu (job `147762235925`). Laptop Full
remained **blocked** by the existing Windows PowerShell 5.1 execution
policy under the landed amendment.

Item A is complete. WO39 remains active. This record authorizes no new work.
<!-- workorder-current-authorization-gate:end -->
