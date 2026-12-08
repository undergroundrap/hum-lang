# Hum Work Order 39 — Adopt the config-update proposal example

Date: 2026-12-08
<!-- hum-active-workorder:v1 -->
Status: ACTIVE — Item A pending separate approval.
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

## Current authorization gate

Ocean approved preparing and independently reviewing this record-only
rotation in scratch. Commit and publication require separate approval.
Item A remains pending separate approval. This record authorizes no
compiler, application, or validation-tool changes.
<!-- workorder-current-authorization-gate:end -->
