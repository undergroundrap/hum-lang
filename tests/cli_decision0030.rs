// Production-connected CLI tests for Decision 0030 Option B.
// These spawn the actual `hum` binary to verify: human output, JSON diagnostics,
// exit status, and stages together. Adapter-only tests are insufficient per review.

use std::path::{Path, PathBuf};
use std::process::Command;

fn hum_binary() -> PathBuf {
    PathBuf::from(env!("CARGO_BIN_EXE_hum"))
}

fn write_cli_fixture(name: &str, content: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!(
        "hum_decision0030_cli_{}_{}",
        name,
        std::process::id()
    ));
    std::fs::create_dir_all(&dir).expect("create temp dir");
    let path = dir.join(format!("{name}.hum"));
    std::fs::write(&path, content).expect("write fixture");
    path
}

fn run_hum_check(path: &Path, json: bool) -> std::process::Output {
    let mut cmd = Command::new(hum_binary());
    cmd.arg("check");
    if json {
        cmd.arg("--format=json");
    }
    cmd.arg(path);
    cmd.output().expect("run hum check")
}

fn run_hum_check_multi(paths: &[&Path], json: bool) -> std::process::Output {
    let mut cmd = Command::new(hum_binary());
    cmd.arg("check");
    if json {
        cmd.arg("--format=json");
    }
    for path in paths {
        cmd.arg(path);
    }
    cmd.output().expect("run hum check")
}

#[test]
fn cli_h0606_return_mismatch_via_production_binary() {
    // F1: H0606 must be reported via the real CLI, not dropped by the adapter.
    let path = write_cli_fixture(
        "h0606",
        "task bad_return(title: Text) -> UInt {\n  does:\n    return title\n}\n",
    );
    // Human output.
    let out = run_hum_check(&path, false);
    assert_eq!(out.status.code(), Some(1), "H0606 must exit 1");
    let stderr = String::from_utf8_lossy(&out.stderr);
    assert!(
        stderr.contains("H0606"),
        "human output must contain H0606: {stderr}"
    );
    assert!(
        stderr.contains("help:"),
        "human output must preserve help text: {stderr}"
    );
    // JSON output.
    let out_json = run_hum_check(&path, true);
    assert_eq!(out_json.status.code(), Some(1));
    let stdout = String::from_utf8_lossy(&out_json.stdout);
    assert!(
        stdout.contains("H0606"),
        "JSON must contain H0606: {stdout}"
    );
    assert!(
        stdout.contains("type_check"),
        "JSON stages must include type_check: {stdout}"
    );
    // full_type_check must NOT run after type_check errors (precedence).
    assert!(
        !stdout.contains("full_type_check"),
        "JSON must stop at type_check on error: {stdout}"
    );
}

#[test]
fn cli_h0643_full_type_rejection_via_production_binary() {
    // F2 (BDFL-authorized H0643): The full-type statement mismatch must surface
    // as a registered diagnostic through the ordinary pipeline. Human and JSON
    // must expose the same rejection: code, source location, explanation/help,
    // accurate error count, exit 1.
    let path = write_cli_fixture(
        "h0643",
        "task add(a: Int, b: Int) -> UInt {\n  does:\n    return a + b\n}\n",
    );
    let out = run_hum_check(&path, false);
    assert_eq!(out.status.code(), Some(1), "H0643 rejection must exit 1");
    let stderr = String::from_utf8_lossy(&out.stderr);
    let stdout = String::from_utf8_lossy(&out.stdout);
    let combined = format!("{stdout}{stderr}");
    // Human output must name H0643 with source location and help.
    assert!(
        combined.contains("H0643"),
        "human output must contain H0643: {combined}"
    );
    assert!(
        combined.contains("3:5"),
        "human output must contain source location 3:5: {combined}"
    );
    assert!(
        combined.contains("has type Int") && combined.contains("requires UInt"),
        "human output must explain the mismatch: {combined}"
    );
    assert!(
        combined.contains("1 error(s)"),
        "human summary must report 1 error: {combined}"
    );
    // JSON: must contain the actual H0643 diagnostic with code, span, message,
    // and accurate error count — not just exit 1 and stages.
    let out_json = run_hum_check(&path, true);
    assert_eq!(out_json.status.code(), Some(1));
    let json_stdout = String::from_utf8_lossy(&out_json.stdout);
    assert!(
        json_stdout.contains("\"code\": \"H0643\""),
        "JSON must contain H0643 code: {json_stdout}"
    );
    assert!(
        json_stdout.contains("\"title\": \"statement expression type mismatch\""),
        "JSON must contain H0643 title: {json_stdout}"
    );
    assert!(
        json_stdout.contains("\"severity\": \"error\""),
        "JSON must mark H0643 as error: {json_stdout}"
    );
    assert!(
        json_stdout.contains("\"line\": 3"),
        "JSON must contain line 3: {json_stdout}"
    );
    assert!(
        json_stdout.contains("\"errors\": 1"),
        "JSON summary must report 1 error: {json_stdout}"
    );
    assert!(
        json_stdout.contains("full_type_check"),
        "JSON stages must include full_type_check: {json_stdout}"
    );
}

#[test]
fn cli_h0640_arity_via_production_binary() {
    let path = write_cli_fixture(
        "h0640",
        "task callee(a: UInt, b: UInt) -> UInt {\n  does:\n    return a\n}\ntask caller() -> UInt {\n  does:\n    return callee(1)\n}\n",
    );
    let out = run_hum_check(&path, false);
    assert_eq!(out.status.code(), Some(1));
    let stderr = String::from_utf8_lossy(&out.stderr);
    assert!(stderr.contains("H0640"), "must contain H0640: {stderr}");
}

#[test]
fn cli_h0641_arg_type_via_production_binary() {
    let path = write_cli_fixture(
        "h0641",
        "task callee(a: UInt) -> UInt {\n  does:\n    return a\n}\ntask caller() -> UInt {\n  does:\n    return callee(\"hello\")\n}\n",
    );
    let out = run_hum_check(&path, false);
    assert_eq!(out.status.code(), Some(1));
    let stderr = String::from_utf8_lossy(&out.stderr);
    assert!(stderr.contains("H0641"), "must contain H0641: {stderr}");
}

#[test]
fn cli_h0642_negative_uint_via_production_binary() {
    let path = write_cli_fixture(
        "h0642",
        "task taker(x: UInt) -> UInt {\n  does:\n    return x\n}\ntask caller() -> UInt {\n  does:\n    return taker(-5)\n}\n",
    );
    let out = run_hum_check(&path, false);
    assert_eq!(out.status.code(), Some(1));
    let stderr = String::from_utf8_lossy(&out.stderr);
    assert!(stderr.contains("H0642"), "must contain H0642: {stderr}");
}

#[test]
fn cli_honest_success_via_production_binary() {
    // A clean file must exit 0 with all stages in JSON.
    let path = write_cli_fixture(
        "clean",
        "task main() -> UInt {\n  does:\n    return 42\n}\n",
    );
    let out = run_hum_check(&path, false);
    assert_eq!(
        out.status.code(),
        Some(0),
        "clean file must exit 0: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    let out_json = run_hum_check(&path, true);
    assert_eq!(out_json.status.code(), Some(0));
    let stdout = String::from_utf8_lossy(&out_json.stdout);
    for stage in [
        "parse",
        "source_check",
        "app_entry",
        "type_check",
        "full_type_check",
    ] {
        assert!(
            stdout.contains(stage),
            "JSON stages must include {stage}: {stdout}"
        );
    }
}

#[test]
fn cli_combined_errors_precedence_via_production_binary() {
    // Multiple errors: type_check errors block full_type_check (precedence).
    // H0606 retains its existing meaning (type_check-stage trivial return-type
    // diagnostic); H0643 (full-type-proved mismatch) must not appear when
    // type_check already rejected.
    let path = write_cli_fixture(
        "combined",
        "task bad(title: Text) -> UInt {\n  does:\n    return title\n}\ntask add(a: Int, b: Int) -> UInt {\n  does:\n    return a + b\n}\n",
    );
    let out_json = run_hum_check(&path, true);
    assert_eq!(out_json.status.code(), Some(1));
    let stdout = String::from_utf8_lossy(&out_json.stdout);
    // H0606 (type_check) must appear; full_type_check must NOT run (precedence).
    assert!(stdout.contains("H0606"), "must contain H0606: {stdout}");
    assert!(
        !stdout.contains("H0643"),
        "precedence: H0643 must not appear when type_check errors block full_type_check: {stdout}"
    );
    assert!(
        stdout.contains("type_check"),
        "stages must include type_check: {stdout}"
    );
    assert!(
        !stdout.contains("full_type_check"),
        "precedence: full_type_check must not run after type_check errors: {stdout}"
    );
}

#[test]
fn cli_d3_parse_error_stages_via_production_binary() {
    // D3 intersection semantics: a parse error means `app_entry` (and later
    // stages) did not run for all files. Stages must be exactly
    // ["parse", "source_check"] — honest about what ran.
    let path = write_cli_fixture(
        "parse_error",
        "task broken( -> UInt {\n  does:\n    return 42\n}\n",
    );
    let out_json = run_hum_check(&path, true);
    assert_eq!(out_json.status.code(), Some(1));
    let stdout = String::from_utf8_lossy(&out_json.stdout);
    // Parse the stages array from JSON.
    assert!(
        stdout.contains("\"stages\": [\"parse\", \"source_check\"]"),
        "parse error stages must be exactly [parse, source_check]: {stdout}"
    );
    assert!(
        !stdout.contains("app_entry"),
        "app_entry must not appear for parse error: {stdout}"
    );
}

#[test]
fn cli_d3_source_error_stages_via_production_binary() {
    // D3 intersection semantics: a source_check error (e.g., reserved builtin
    // name) means `app_entry` did not run. Stages must be ["parse", "source_check"].
    let path = write_cli_fixture(
        "source_error",
        "task stdout_write() -> UInt {\n  does:\n    return 42\n}\n",
    );
    let out_json = run_hum_check(&path, true);
    assert_eq!(out_json.status.code(), Some(1));
    let stdout = String::from_utf8_lossy(&out_json.stdout);
    assert!(
        stdout.contains("\"stages\": [\"parse\", \"source_check\"]"),
        "source error stages must be exactly [parse, source_check]: {stdout}"
    );
    assert!(
        !stdout.contains("app_entry"),
        "app_entry must not appear for source error: {stdout}"
    );
}

#[test]
fn cli_d3_mixed_input_stages_via_production_binary() {
    // D3 intersection semantics: with mixed clean/error inputs, a stage appears
    // only if it ran for EVERY file. The clean file would run app_entry, but
    // the error file skips it — so stages must be ["parse", "source_check"].
    let clean = write_cli_fixture(
        "mixed_clean",
        "task main() -> UInt {\n  does:\n    return 42\n}\n",
    );
    let error = write_cli_fixture(
        "mixed_error",
        "task broken( -> UInt {\n  does:\n    return 42\n}\n",
    );
    let out_json = run_hum_check_multi(&[&clean, &error], true);
    assert_eq!(out_json.status.code(), Some(1));
    let stdout = String::from_utf8_lossy(&out_json.stdout);
    assert!(
        stdout.contains("\"stages\": [\"parse\", \"source_check\"]"),
        "mixed input stages must be exactly [parse, source_check] (intersection): {stdout}"
    );
    assert!(
        !stdout.contains("app_entry"),
        "app_entry must not appear for mixed inputs (did not run for all files): {stdout}"
    );
}
#[test]
fn cli_result_multiword_success_type_positive() {
    // Positive: multiword Result success type (Result List Text, SplitError)
    // with valid two-arg text_split call. Must exit 0, have zero errors,
    // and reach full_type_check stage. Absence of H0643 alone is insufficient.
    // Regression for Ubuntu job 108467610692.
    let path = write_cli_fixture(
        "result_multiword_positive",
        "type SplitError {\n  code: Text\n}\n\ntask split_args(text: Text, sep: Text) -> Result List Text, SplitError {\n  fails when:\n    The separator is empty.\n  does:\n    let pieces = try text_split(text, sep) or fail SplitError.split\n    return pieces\n}\n",
    );
    let out = run_hum_check(&path, false);
    assert_eq!(
        out.status.code(),
        Some(0),
        "multiword Result success must exit 0"
    );
    let stderr = String::from_utf8_lossy(&out.stderr);
    let stdout = String::from_utf8_lossy(&out.stdout);
    let combined = format!("{stdout}{stderr}");
    assert!(
        !combined.contains("error["),
        "multiword Result success must have zero errors: {combined}"
    );
    // JSON stages must include full_type_check, proving the repaired
    // projection was exercised.
    let out_json = run_hum_check(&path, true);
    let json_stdout = String::from_utf8_lossy(&out_json.stdout);
    assert!(
        json_stdout.contains("full_type_check"),
        "JSON stages must include full_type_check: {json_stdout}"
    );
}

#[test]
fn cli_result_multiword_success_type_negative() {
    // Negative: genuine mismatch must reach the repaired full-type projection
    // and produce exact H0643 with the complete expected type "List Text".
    // Uses a call expression (not a direct variable) to bypass the earlier
    // H0606 type-check stage and reach full-type-check.
    let path = write_cli_fixture(
        "result_multiword_negative",
        "type SplitError {\n  code: Text\n}\n\ntask get_text() -> Text {\n  does:\n    return \"hello\"\n}\n\ntask split_args(text: Text) -> Result List Text, SplitError {\n  does:\n    return get_text()\n}\n",
    );
    let out = run_hum_check(&path, false);
    assert_eq!(out.status.code(), Some(1), "genuine mismatch must exit 1");
    let stderr = String::from_utf8_lossy(&out.stderr);
    let stdout = String::from_utf8_lossy(&out.stdout);
    let combined = format!("{stdout}{stderr}");
    assert!(
        combined.contains("H0643"),
        "negative must produce exact H0643 (not H0606): {combined}"
    );
    assert!(
        combined.contains("List Text"),
        "H0643 must name the complete expected type List Text: {combined}"
    );
}

#[test]
fn cli_result_scalar_unchanged() {
    // Scalar Results unchanged: Result UInt, WorkError must exit 0 with
    // zero errors. The projection fix must not affect scalar handling.
    let path = write_cli_fixture(
        "result_scalar",
        "type WorkError {\n  code: Text\n}\n\ntask get_value() -> Result UInt, WorkError {\n  does:\n    return 42\n}\n",
    );
    let out = run_hum_check(&path, false);
    assert_eq!(out.status.code(), Some(0), "scalar Result must exit 0");
    let stderr = String::from_utf8_lossy(&out.stderr);
    let stdout = String::from_utf8_lossy(&out.stdout);
    let combined = format!("{stdout}{stderr}");
    assert!(
        !combined.contains("error["),
        "scalar Result must have zero errors: {combined}"
    );
}

#[test]
fn cli_result_typed_failure_positive_path() {
    // End-to-end typed-failure positive path: the same valid text_split
    // fixture as the multiword positive must exit 0 with zero errors.
    // This proves the positive inline typed-failure path still works; it
    // does NOT prove expected_error_value_type selected the correct error
    // root — that is covered by the focused unit test
    // result_projection_selects_error_root_not_success_token in
    // src/full_type_check.rs, which exercises the production owner directly.
    let path = write_cli_fixture(
        "result_error_root",
        "type SplitError {\n  code: Text\n}\n\ntask split_args(text: Text, sep: Text) -> Result List Text, SplitError {\n  fails when:\n    The separator is empty.\n  does:\n    let pieces = try text_split(text, sep) or fail SplitError.split\n    return pieces\n}\n",
    );
    let out = run_hum_check(&path, false);
    assert_eq!(
        out.status.code(),
        Some(0),
        "typed-failure positive path must exit 0"
    );
    let stderr = String::from_utf8_lossy(&out.stderr);
    let stdout = String::from_utf8_lossy(&out.stdout);
    let combined = format!("{stdout}{stderr}");
    assert!(
        !combined.contains("error["),
        "typed-failure positive path must have zero errors: {combined}"
    );
}

fn run_hum(args: &[&str], path: &Path) -> std::process::Output {
    let mut cmd = Command::new(hum_binary());
    for arg in args {
        cmd.arg(arg);
    }
    cmd.arg(path);
    cmd.output().expect("run hum")
}

// WO30 set-target follow-up (BDFL-authorized 2026-09-27): `set` to an
// exactly-`UInt` place with a statically known negative literal RHS is
// exactly one H0642 per statement, through the production binary.
#[test]
fn cli_h0642_set_negative_literal_via_production_binary() {
    let path = write_cli_fixture(
        "h0642_set",
        "task t() -> UInt {\n  does:\n    change count: UInt = 1\n    set count = -5\n    set count = (-5)\n    return count\n}\n",
    );
    // Human output: exact diagnostics, locations, help, stage summary.
    let out = run_hum(&["check"], &path);
    assert_eq!(out.status.code(), Some(1), "set H0642 must exit 1");
    let stderr = String::from_utf8_lossy(&out.stderr);
    assert!(
        stderr.contains("error[H0642]"),
        "human output must contain H0642: {stderr}"
    );
    assert!(
        stderr.matches("error[H0642]").count() == 2,
        "human output must contain exactly 2 H0642: {stderr}"
    );
    assert!(
        stderr.contains("4:5"),
        "human output must locate the plain set at 4:5: {stderr}"
    );
    assert!(
        stderr.contains("5:5"),
        "human output must locate the grouped set at 5:5: {stderr}"
    );
    assert!(
        stderr.contains("Assign a non-negative integer literal"),
        "human output must carry the set-target help text: {stderr}"
    );
    assert!(
        !stderr.contains("H0641"),
        "no H0641 for set targets: {stderr}"
    );
    assert!(
        !stderr.contains("H0643"),
        "no H0643 duplicating the H0642: {stderr}"
    );
    let stdout = String::from_utf8_lossy(&out.stdout);
    let combined = format!("{stdout}{stderr}");
    assert!(
        combined.contains("2 error(s)"),
        "human summary must report 2 errors: {combined}"
    );
    // JSON output: code, title, severity, span, stage.
    let out_json = run_hum(&["check", "--format=json"], &path);
    assert_eq!(out_json.status.code(), Some(1));
    let json_stdout = String::from_utf8_lossy(&out_json.stdout);
    assert!(
        json_stdout.contains("\"code\": \"H0642\""),
        "JSON must contain H0642 code: {json_stdout}"
    );
    assert!(
        json_stdout.contains("\"title\": \"negative integer literal in UInt position\""),
        "JSON must contain H0642 title: {json_stdout}"
    );
    assert!(
        json_stdout.contains("\"severity\": \"error\""),
        "JSON must mark H0642 as error: {json_stdout}"
    );
    assert!(
        json_stdout.contains("\"line\": 4"),
        "JSON must contain line 4: {json_stdout}"
    );
    assert!(
        json_stdout.contains("\"line\": 5"),
        "JSON must contain line 5: {json_stdout}"
    );
    assert!(
        json_stdout.matches("\"code\": \"H0642\"").count() == 2,
        "JSON must contain exactly 2 H0642: {json_stdout}"
    );
    assert!(
        json_stdout.contains("full_type_check"),
        "JSON stages must include full_type_check: {json_stdout}"
    );
}

const H0642_SET_PLACES: &str = "type Counter {\n  count: UInt\n}\n\ntask t() -> UInt {\n  does:\n    change xs: List UInt = [1, 2]\n    change counter: Counter = {count: 1}\n    set xs[0] = -5\n    set counter.count = (-5)\n    return xs[0]\n}\n";

#[test]
fn cli_h0642_set_indexed_and_field_places_via_production_binary() {
    // Indexed (`List UInt` element) and field (record `UInt` field) places
    // are H0642 through the production binary.
    let path = write_cli_fixture("h0642_set_places", H0642_SET_PLACES);
    let out = run_hum(&["check"], &path);
    assert_eq!(out.status.code(), Some(1));
    let stderr = String::from_utf8_lossy(&out.stderr);
    assert_eq!(
        stderr.matches("error[H0642]").count(),
        2,
        "indexed and field places must each be H0642: {stderr}"
    );
    assert!(
        stderr.contains("9:5"),
        "human output must locate the indexed set at 9:5: {stderr}"
    );
    assert!(
        stderr.contains("10:5"),
        "human output must locate the field set at 10:5: {stderr}"
    );
    assert!(
        !stderr.contains("H0643"),
        "no H0643 duplicating the H0642: {stderr}"
    );
    assert_wo36_check_sites(&path, &[("H0642", 9, 5), ("H0642", 10, 5)]);
}

#[test]
fn cli_h0642_set_immutable_target_earlier_stage_wins() {
    // Earlier-stage precedence: `set` on an immutable (`let`) target is
    // rejected before full-type-check (H0202 at source_check), so no H0642
    // may appear and full_type_check must not run.
    let path = write_cli_fixture(
        "h0642_set_immutable",
        "task t() -> UInt {\n  does:\n    let x: UInt = 3\n    set x = -5\n    return x\n}\n",
    );
    let out = run_hum(&["check"], &path);
    assert_eq!(out.status.code(), Some(1));
    let stderr = String::from_utf8_lossy(&out.stderr);
    assert!(
        stderr.contains("H0202"),
        "immutable set target must keep its earlier-stage diagnostic: {stderr}"
    );
    assert!(
        !stderr.contains("H0642"),
        "H0642 must not fire for immutable targets: {stderr}"
    );
    let out_json = run_hum(&["check", "--format=json"], &path);
    let json_stdout = String::from_utf8_lossy(&out_json.stdout);
    assert!(
        !json_stdout.contains("full_type_check"),
        "precedence: full_type_check must not run after source_check errors: {json_stdout}"
    );
}

#[test]
fn cli_h0642_set_valid_assignment_exits_zero() {
    // Positive evidence: a non-negative literal assigned to a `UInt` place
    // is accepted — exit 0, zero errors.
    let path = write_cli_fixture(
        "h0642_set_valid",
        "task t() -> UInt {\n  does:\n    change count: UInt = 1\n    set count = 5\n    return count\n}\n",
    );
    let out = run_hum(&["check"], &path);
    assert_eq!(
        out.status.code(),
        Some(0),
        "valid set assignment must exit 0: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    let stderr = String::from_utf8_lossy(&out.stderr);
    let stdout = String::from_utf8_lossy(&out.stdout);
    let combined = format!("{stdout}{stderr}");
    assert!(
        !combined.contains("error["),
        "valid set assignment must have zero errors: {combined}"
    );
}

#[test]
fn cli_h0642_set_run_preflight_rejects_before_effects() {
    // `hum run` preflight must reject the negative-literal set with H0642
    // before any side effect. The sentinel is printed with the supported
    // literal-output form (`let written = try stdout_write("...")`) BEFORE
    // the `set`, under explicit `--allow stdout.write` consent. The paired
    // control proves the execution path is reachable: it exits 0 and emits
    // the sentinel.
    let app_source = |set_rhs: &str| {
        format!(
            "module probe\n\napp probe {{\n  uses:\n    stdout.write\n\n  starts with:\n    run_tool\n\n  task run_tool -> Result Unit, OutputError {{\n    uses:\n      stdout.write\n\n    fails when:\n      output is denied\n\n    allocates:\n      one bounded text buffer\n\n    does:\n      let written = try stdout_write(\"H0642_SENTINEL_OK\")\n      change count: UInt = 42\n      set count = {set_rhs}\n      return written\n  }}\n}}\n"
        )
    };

    // Control: non-negative assignment. The path is reachable: exit 0 and
    // the sentinel is emitted.
    let control_path = write_cli_fixture("h0642_set_run_control", &app_source("7"));
    let control_out = run_hum(&["run", "--allow", "stdout.write"], &control_path);
    assert_eq!(
        control_out.status.code(),
        Some(0),
        "control must exit 0 (execution path reachable)"
    );
    let control_stdout = String::from_utf8_lossy(&control_out.stdout);
    assert!(
        control_stdout
            .lines()
            .any(|line| line.trim() == "H0642_SENTINEL_OK"),
        "control must emit the sentinel: {control_stdout}"
    );

    // Negative case: the H0642 preflight rejection must fire before any side
    // effect, so the sentinel is never emitted.
    let path = write_cli_fixture("h0642_set_run", &app_source("-5"));
    let out = run_hum(&["run", "--allow", "stdout.write"], &path);
    assert_eq!(out.status.code(), Some(1), "run preflight must exit 1");
    let stderr = String::from_utf8_lossy(&out.stderr);
    let stdout = String::from_utf8_lossy(&out.stdout);
    let combined = format!("{stdout}{stderr}");
    assert!(
        combined.contains("H0642"),
        "run preflight must reject with H0642: {combined}"
    );
    assert!(
        stderr.contains("unsupported_statements=0"),
        "no unsupported statement may supply the rejection: {combined}"
    );
    assert!(
        !stdout
            .lines()
            .any(|line| line.trim() == "H0642_SENTINEL_OK"),
        "run preflight must not execute the body (sentinel absent): {combined}"
    );
}

#[test]
fn cli_h0644_warns_only_for_unsupported_else_and_preserves_run_preflight() {
    let prefix = r#"type FileAppError {
  code: Text
}

app else_probe {
  uses:
    files.read

  starts with:
    run_tool

  task run_tool(input: Path) -> Result Unit, FileAppError {
    uses:
      files.read
    fails when:
      reading the input fails
    allocates:
      one bounded file buffer
    does:
      let input_text = try files_read_text(input) or fail FileAppError.read
      change value: UInt = 0
      if input_text == "enabled" {
        set value = 1
"#;
    let suffix = "        set value = 2\n      }\n      return\n  }\n}\n";
    let branch_line = prefix.lines().count() + 1;
    let original = write_cli_fixture("h0644_else", &format!("{prefix}      }} else {{\n{suffix}"));
    let rewrite = write_cli_fixture(
        "h0644_rewrite",
        &format!(
            "{prefix}      }}\n      # }} else {{\n      let marker: Text = \"}} else {{\"\n      if input_text != \"enabled\" {{\n{suffix}"
        ),
    );
    let unrelated = write_cli_fixture(
        "h0644_unrelated",
        &format!("{prefix}      }} otherwise {{\n{suffix}"),
    );

    let message = "this `else` form is unsupported by `hum run`";
    let plain = run_hum_check(&original, false);
    assert_eq!(plain.status.code(), Some(0));
    let plain_stderr = String::from_utf8_lossy(&plain.stderr);
    let mut warnings = plain_stderr.lines().filter(|line| line.contains("H0644"));
    let warning = warnings.next().expect("one warning on stderr");
    assert!(
        warning.contains(&format!(":{branch_line}:7: warning[H0644]: {message}")),
        "{warning}"
    );
    assert_eq!(warnings.next(), None);

    let json = run_hum_check(&original, true);
    assert_eq!(json.status.code(), Some(0));
    let stdout = String::from_utf8_lossy(&json.stdout);
    let code = "\"code\": \"H0644\"";
    assert_eq!(stdout.matches(code).count(), 1, "{stdout}");
    let (_, fields) = stdout.split_once(code).expect("warning object");
    let (fields, _) = fields.split_once("\n    }").expect("end of warning object");
    assert!(fields.contains("\"severity\": \"warning\""), "{fields}");
    assert!(fields.contains(message), "{fields}");
    assert!(
        fields.contains(&format!("\"line\": {branch_line}, \"column\": 7")),
        "{fields}"
    );
    assert!(stdout.contains("\"errors\": 0"), "{stdout}");

    for path in [&rewrite, &unrelated] {
        for json in [false, true] {
            let output = run_hum_check(path, json);
            assert_eq!(output.status.code(), Some(0), "{output:?}");
            assert!(!String::from_utf8_lossy(&output.stderr).contains("H0644"));
            assert!(!String::from_utf8_lossy(&output.stdout).contains("H0644"));
        }
    }

    let input = original.with_extension("txt");
    std::fs::write(&input, "enabled").expect("write exact file fixture");
    let grant = format!("files.read={}", input.display());
    let run = Command::new(hum_binary())
        .arg("run")
        .arg(&original)
        .arg(format!("--allow={grant}"))
        .args(["--trust-locality", &grant, "--args"])
        .arg(&input)
        .output()
        .expect("run hum");
    assert_eq!(run.status.code(), Some(1));
    assert!(run.stdout.is_empty(), "{run:?}");
    let stderr = String::from_utf8_lossy(&run.stderr);
    assert!(
        stderr.contains(&format!(
            ":{branch_line}:7 [blocked_unsupported_statement_v0] unknown_body_line"
        )),
        "{stderr}"
    );
    assert!(stderr.contains("not_in_core_body_grammar_v0"), "{stderr}");
    assert!(!stderr.contains("failure: FileAppError.read"), "{stderr}");
    assert!(!stderr.contains("trusted-not-proven"), "{stderr}");
    assert!(!stderr.contains("H0644"), "{stderr}");
}

const H0907_TYPE_STAGES: &str = r#""parse", "source_check", "app_entry", "path_boundary", "callable", "capability_root", "resolve", "type_check""#;
const H0907_FULL_STAGES: &str = r#""parse", "source_check", "app_entry", "path_boundary", "callable", "capability_root", "resolve", "type_check", "full_type_check""#;

const H0907_APP: &str = r#"module default_failure_declaration

type ProbeError {
  code: Text
}

app failure_probe {
  why:
    Exercise typed failure through the default entry.
  starts with:
    relay

  task source() -> Result Unit, ProbeError {
    why:
      Produce the named failure.
    fails when:
      This probe always reaches ProbeError.expected.
    does:
      fail ProbeError.expected
  }

  task relay() -> Result Unit, ProbeError {
    why:
      Propagate the source task's typed failure.
    does:
      let value = try source()
      return value
  }
}
"#;

fn h0907_declared_app() -> String {
    H0907_APP.replace(
        "    does:\n      let value = try source()",
        "    fails when:\n      The source task returns ProbeError.expected.\n    does:\n      let value = try source()",
    )
}

fn check_json_rows(report: &str) -> impl Iterator<Item = &str> {
    // The check renderer places top-level diagnostic objects on separate lines.
    let (_, diagnostics) = report
        .split_once("\n  \"diagnostics\": [")
        .expect("check JSON diagnostic array");
    diagnostics.split("\n    {").skip(1).map(|row| {
        let (row, _) = row
            .split_once("\n    }")
            .expect("check JSON diagnostic row");
        row
    })
}

fn check_json_error_rows(report: &str) -> impl Iterator<Item = &str> {
    check_json_rows(report).filter(|row| {
        row.lines()
            .any(|line| line.trim() == r#""severity": "error","#)
    })
}

fn assert_check_pair(path: &Path, codes: &[&str], stages: &str) -> (String, String) {
    let plain = run_hum_check(path, false);
    let json = run_hum_check(path, true);
    let exit = Some(i32::from(!codes.is_empty()));
    let stderr = String::from_utf8(plain.stderr).expect("UTF-8 check diagnostics");
    let report = String::from_utf8(json.stdout).expect("UTF-8 check JSON");
    assert_eq!(plain.status.code(), exit, "{path:?}: {stderr}");
    assert_eq!(json.status.code(), exit, "{path:?}: {report}");
    assert!(json.stderr.is_empty(), "{path:?}: {:?}", json.stderr);

    let plain_codes = stderr
        .lines()
        .filter_map(|line| {
            let (_, diagnostic) = line.split_once(": error[")?;
            diagnostic.split_once("]: ").map(|(code, _)| code)
        })
        .collect::<Vec<_>>();
    assert_eq!(plain_codes, codes, "{path:?}: {stderr}");

    let warnings = stderr
        .lines()
        .filter(|line| line.contains(": warning["))
        .count();
    let errors = codes.len();
    assert_eq!(
        String::from_utf8(plain.stdout).unwrap(),
        format!("checked 1 file(s): {errors} error(s), {warnings} warning(s)\n"),
        "{path:?}"
    );
    assert!(report.contains(r#""schema": "hum.check.v0""#), "{report}");
    assert!(
        report
            .lines()
            .any(|line| line.trim() == format!("\"stages\": [{stages}],")),
        "{report}"
    );
    assert!(
        report.contains(&format!(
            r#""summary": {{"files": 1, "errors": {errors}, "warnings": {warnings}}}"#
        )),
        "{report}"
    );
    let rows = check_json_error_rows(&report).collect::<Vec<_>>();
    assert_eq!(rows.len(), errors, "{report}");
    for (row, code) in rows.into_iter().zip(codes) {
        assert!(
            row.lines()
                .any(|line| line.trim() == format!("\"code\": {code:?},")),
            "{row}"
        );
    }
    (stderr, report)
}

const WO36_LEDGER: &str = "task revise(index: UInt) -> List UInt {\n  does:\n    change rows: List UInt = [1]\n    set rows[index] = 2\n    return rows\n}\n";
const WO36_APP: &str = r#"module probe

app probe {
  uses:
    stdout.write

  starts with:
    run_tool

  task run_tool -> Result Unit, OutputError {
    uses:
      stdout.write

    fails when:
      output is denied

    allocates:
      one bounded text buffer

    does:
      let written = try stdout_write("INDEXED_SET_SENTINEL")
      let index: UInt = 0
      change rows: List UInt = [1]
      set rows[index] = 2
      return written
  }
}
"#;

fn assert_wo36_check_sites(path: &Path, sites: &[(&str, usize, usize)]) {
    let codes = sites.iter().map(|(code, _, _)| *code).collect::<Vec<_>>();
    let (plain, json) = assert_check_pair(path, &codes, H0907_FULL_STAGES);
    assert!(!plain.contains("H0012"), "{plain}");
    assert!(!json.contains("H0012"), "{json}");
    for ((code, line, column), row) in sites.iter().zip(check_json_error_rows(&json)) {
        assert!(
            plain.contains(&format!(":{line}:{column}: error[{code}]")),
            "{plain}"
        );
        assert!(
            row.contains(&format!(r#""line": {line}, "column": {column}}}"#)),
            "{row}"
        );
    }
}

#[test]
fn cli_h0013_indexed_assignment_and_h0642_precedence() {
    let minimal =
        "task revise(change rows: List UInt, index: UInt) {\n  does:\n    set rows[index] = 2\n}\n";
    let path = write_cli_fixture("wo36_minimal", minimal);
    assert_wo36_check_sites(&path, &[("H0013", 3, 9)]);

    for (name, index, rhs, code, column) in [
        ("dynamic", "index", "2", "H0013", 9),
        ("literal", "0", "2", "H0013", 9),
        ("out_of_bounds", "1", "2", "H0013", 9),
        ("dynamic_negative", "index", "-5", "H0013", 9),
        ("literal_negative", "0", "-5", "H0642", 5),
    ] {
        let source = WO36_LEDGER.replace("rows[index] = 2", &format!("rows[{index}] = {rhs}"));
        let path = write_cli_fixture(&format!("wo36_ledger_{name}"), &source);
        assert_wo36_check_sites(&path, &[(code, 4, column)]);
        let out = Command::new(hum_binary())
            .arg("run")
            .arg(&path)
            .args(["--entry", "revise", "--args", "0"])
            .output()
            .expect("real explicit-entry run");
        let stderr = String::from_utf8_lossy(&out.stderr);
        assert_eq!(out.status.code(), Some(1), "{stderr}");
        assert!(out.stdout.is_empty(), "{:?}", out.stdout);
        assert_eq!(stderr.matches("error[H0013]").count(), 1, "{stderr}");
        assert!(stderr.contains(":4:9: error[H0013]"), "{stderr}");
        assert!(
            !stderr.contains("H0012") && !stderr.contains("H0642"),
            "{stderr}"
        );
    }

    let dynamic_with_field_error = H0642_SET_PLACES
        .replace("task t()", "task t(index: UInt)")
        .replace("set xs[0]", "set xs[index]");
    let path = write_cli_fixture("wo36_h0642_dynamic", &dynamic_with_field_error);
    assert_wo36_check_sites(&path, &[("H0642", 10, 5)]);
}

#[test]
fn cli_h0013_default_app_refuses_before_stdout_effect() {
    for (name, target, rhs, code, column) in [
        ("literal", "rows[0]", "2", "H0013", 11),
        ("dynamic", "rows[index]", "2", "H0013", 11),
        ("literal_negative", "rows[0]", "-5", "H0642", 7),
        ("dynamic_negative", "rows[index]", "-5", "H0013", 11),
        ("whole_list", "rows", "[2]", "", 0),
    ] {
        let src = WO36_APP.replace("set rows[index] = 2", &format!("set {target} = {rhs}"));
        let path = write_cli_fixture(&format!("wo36_app_{name}"), &src);
        let out = run_hum(&["run", "--allow", "stdout.write"], &path);
        let stderr = String::from_utf8_lossy(&out.stderr);
        if code.is_empty() {
            assert_eq!(out.status.code(), Some(0), "{stderr}");
            assert_eq!(out.stdout, b"INDEXED_SET_SENTINEL");
            continue;
        }
        assert_wo36_check_sites(&path, &[(code, 24, column)]);
        assert_eq!(out.status.code(), Some(1), "{stderr}");
        assert!(out.stdout.is_empty(), "{:?}", out.stdout);
        assert!(!stderr.contains("H0012"), "{stderr}");
        if code == "H0642" {
            assert!(
                stderr.contains(":24:7 [rejected_negative_integer_literal_in_uint_position_v0]"),
                "{stderr}"
            );
            assert_eq!(stderr.matches("diagnostic=H0642").count(), 1, "{stderr}");
            assert!(!stderr.contains("H0013"), "{stderr}");
        } else {
            assert_eq!(stderr.matches("error[H0013]").count(), 1, "{stderr}");
            assert!(stderr.contains(":24:11: error[H0013]"), "{stderr}");
            if target == "rows[index]" {
                assert!(
                    stderr.contains(":24:7 [unchecked_statement_type_v0]"),
                    "{stderr}"
                );
            }
        }
    }
}

const WO37_OBSERVATION: &str = r#"type SwapObservation {
  ok: Bool
  rows: List UInt
  incoming: UInt
}

task observe(index: UInt) -> SwapObservation {
  does:
    change rows: List UInt = [10, 20, 30]
    change incoming: UInt = 42
    let replaced = list_replace(change rows, index, change incoming)
    return {ok: replaced, rows: rows, incoming: incoming}
}
"#;

fn run_wo37_entry(path: &Path, entry: &str, args: &[&str]) -> std::process::Output {
    let mut command = Command::new(hum_binary());
    command.arg("run").arg(path).args(["--entry", entry]);
    if !args.is_empty() {
        command.arg("--args").args(args);
    }
    command.output().expect("run real list replacement fixture")
}

#[test]
fn cli_list_replace_observes_bounds_and_both_bindings() {
    for (name, list, index, expected) in [
        ("empty", "[]", "0", "{incoming: 42, ok: false, rows: []}"),
        (
            "single",
            "[10]",
            "0",
            "{incoming: 10, ok: true, rows: [42]}",
        ),
        (
            "first",
            "[10, 20, 30]",
            "0",
            "{incoming: 10, ok: true, rows: [42, 20, 30]}",
        ),
        (
            "middle",
            "[10, 20, 30, 40]",
            "2",
            "{incoming: 30, ok: true, rows: [10, 20, 42, 40]}",
        ),
        (
            "last",
            "[10, 20, 30]",
            "2",
            "{incoming: 30, ok: true, rows: [10, 20, 42]}",
        ),
        (
            "at_length",
            "[10, 20, 30]",
            "3",
            "{incoming: 42, ok: false, rows: [10, 20, 30]}",
        ),
        (
            "over_length",
            "[10, 20, 30]",
            "9",
            "{incoming: 42, ok: false, rows: [10, 20, 30]}",
        ),
        (
            "maximum",
            "[10, 20, 30]",
            "9223372036854775807",
            "{incoming: 42, ok: false, rows: [10, 20, 30]}",
        ),
        (
            "equal_value",
            "[42]",
            "0",
            "{incoming: 42, ok: true, rows: [42]}",
        ),
    ] {
        let source = WO37_OBSERVATION.replace("[10, 20, 30]", list);
        let path = write_cli_fixture(&format!("wo37_{name}"), &source);
        assert!(run_hum_check(&path, false).status.success(), "{name}");
        let result = run_wo37_entry(&path, "observe", &[index]);
        assert!(result.status.success(), "{name}: {:?}", result.stderr);
        assert!(result.stderr.is_empty(), "{name}: {:?}", result.stderr);
        assert_eq!(result.stdout, format!("{expected}\n").as_bytes(), "{name}");
    }
}

#[test]
fn cli_list_replace_rejects_invalid_arguments_and_moved_bindings() {
    let call = "let replaced = list_replace(change rows, index, change incoming)";
    for (name, source, code) in [
        (
            "signed",
            WO37_OBSERVATION.replace("index: UInt", "index: Int"),
            "H0641",
        ),
        (
            "negative",
            WO37_OBSERVATION.replace(
                call,
                "let replaced = list_replace(change rows, -5, change incoming)",
            ),
            "H0642",
        ),
        (
            "index_expression",
            WO37_OBSERVATION.replace(
                call,
                "let replaced = list_replace(change rows, index + 1, change incoming)",
            ),
            "H0641",
        ),
        (
            "wrong_element",
            WO37_OBSERVATION.replace("change incoming: UInt = 42", "change incoming: Bool = true"),
            "H0641",
        ),
        (
            "immutable",
            WO37_OBSERVATION.replace("change rows: List UInt", "let rows: List UInt"),
            "H0603",
        ),
        (
            "nested",
            WO37_OBSERVATION.replace(
                call,
                "let replaced = list_replace(change rows[0], index, change incoming)",
            ),
            "H0641",
        ),
        (
            "same_binding",
            WO37_OBSERVATION.replace("index, change incoming)", "index, change rows)"),
            "H0641",
        ),
        (
            "borrowed",
            WO37_OBSERVATION
                .replace(
                    "observe(index: UInt)",
                    "observe(rows: List UInt, index: UInt)",
                )
                .replace("    change rows: List UInt = [10, 20, 30]\n", ""),
            "H0802",
        ),
        (
            "moved",
            format!(
                "task pass(consume value: UInt) -> UInt {{\n  does:\n    return value\n}}\n{}",
                WO37_OBSERVATION.replace(
                    call,
                    &format!("let moved = pass(consume incoming)\n    {call}")
                )
            ),
            "H0801",
        ),
    ] {
        let path = write_cli_fixture(&format!("wo37_reject_{name}"), &source);
        let (plain, json) = assert_check_pair(&path, &[code], H0907_FULL_STAGES);
        assert!(
            plain.contains(".hum:") && json.contains("\"line\":"),
            "{name}: {plain}\n{json}"
        );
        let result = run_wo37_entry(&path, "observe", &["0"]);
        let stderr = String::from_utf8_lossy(&result.stderr);
        assert!(
            !result.status.success() && result.stdout.is_empty(),
            "{name}: {stderr}"
        );
        assert!(
            stderr.contains(&format!("error[{code}]")),
            "{name}: {stderr}"
        );
    }
}

#[test]
fn cli_list_replace_refuses_actual_iteration_and_allows_separate_helper() {
    let source = WO37_OBSERVATION.replace(
        "    let replaced = list_replace(change rows, index, change incoming)",
        "    change replaced: Bool = false\n    for each row in rows {\n      set replaced = list_replace(change rows, index, change incoming)\n    }",
    );
    let path = write_cli_fixture("wo37_iterated_list", &source);
    assert_check_pair(&path, &["H0806"], H0907_FULL_STAGES);
    let out = run_wo37_entry(&path, "observe", &["999"]);
    assert!(out.stdout.is_empty() && !out.status.success(), "{out:?}");
    assert!(
        String::from_utf8_lossy(&out.stderr).contains("error[H0806]"),
        "{out:?}"
    );

    for helper_list in ["rows", "helper_rows"] {
        let helper = WO37_OBSERVATION
            .replace("observe(index: UInt)", "helper(index: UInt)")
            .replace(
                "change rows: List UInt",
                &format!("change {helper_list}: List UInt"),
            )
            .replace(
                "change rows, index",
                &format!("change {helper_list}, index"),
            )
            .replace(
                "rows: rows, incoming",
                &format!("rows: {helper_list}, incoming"),
            );
        let source = format!(
            "{helper}{}",
            r#"
type ResultPair {
  outer: List UInt
  helper: SwapObservation
}

task observe() -> ResultPair {
  does:
    change rows: List UInt = [1]
    change result: SwapObservation = {ok: false, rows: [], incoming: 0}
    for each row in rows {
      set result = helper(1)
    }
    return {outer: rows, helper: result}
}
"#
        );
        let path = write_cli_fixture(&format!("wo37_iteration_helper_{helper_list}"), &source);
        assert!(run_hum_check(&path, false).status.success());
        let out = run_wo37_entry(&path, "observe", &[]);
        assert!(out.status.success(), "{out:?}");
        assert_eq!(
            out.stdout,
            b"{helper: {incoming: 20, ok: true, rows: [10, 42, 30]}, outer: [1]}\n"
        );
    }
}

#[test]
fn cli_list_replace_default_app_refuses_before_stdout() {
    for (name, target, diagnostic) in [
        ("valid", "change rows", ""),
        ("borrowed_shape", "borrow rows", "H0641"),
    ] {
        let source = WO36_APP.replace("set rows[index] = 2", &format!(
            "change incoming: UInt = 42\n      let replaced = list_replace({target}, index, change incoming)"
        ));
        let path = write_cli_fixture(&format!("wo37_app_{name}"), &source);
        let result = run_hum(&["run", "--allow", "stdout.write"], &path);
        if diagnostic.is_empty() {
            assert!(result.status.success(), "{result:?}");
            assert_eq!(result.stdout, b"INDEXED_SET_SENTINEL");
        } else {
            assert!(
                !result.status.success() && result.stdout.is_empty(),
                "{result:?}"
            );
            assert!(
                String::from_utf8_lossy(&result.stderr).contains(diagnostic),
                "{result:?}"
            );
        }
    }
}

#[test]
fn cli_list_replace_tracks_view_lifetime_through_loop_back_edges() {
    let call = "let replaced = list_replace(change rows, index, change incoming)";
    let live = WO37_OBSERVATION.replace(
        call,
        &format!("let view: UInt = borrow rows[2]\n    {call}\n    let saved: UInt = view"),
    );
    let live_next_pass = WO37_OBSERVATION.replace(call,
        "let view: UInt = borrow rows[2]\n    let other: List UInt = [99, 98]\n    change replaced: Bool = false\n    for each unrelated in other {\n      let saved: UInt = view\n      set replaced = list_replace(change rows, index, change incoming)\n    }");
    for (name, source) in [
        ("live_other_slot", live),
        ("view_live_next_pass", live_next_pass),
    ] {
        let path = write_cli_fixture(&format!("wo37_{name}"), &source);
        assert_check_pair(&path, &["H0807"], H0907_FULL_STAGES);
        let out = run_wo37_entry(&path, "observe", &["999"]);
        assert!(out.stdout.is_empty() && !out.status.success(), "{out:?}");
        assert!(
            String::from_utf8_lossy(&out.stderr).contains("error[H0807]"),
            "{out:?}"
        );
    }

    let after_last_use = WO37_OBSERVATION.replace(
        call,
        &format!("let view: UInt = borrow rows[2]\n    let saved: UInt = view\n    {call}"),
    );
    let after_iteration = WO37_OBSERVATION.replace(
        call,
        &format!("for each row in rows {{\n      let saved: UInt = row\n    }}\n    {call}"),
    );
    for (name, source) in [
        ("after_last_use", after_last_use),
        ("after_iteration", after_iteration),
    ] {
        let path = write_cli_fixture(&format!("wo37_{name}"), &source);
        assert!(run_hum_check(&path, false).status.success());
        let out = run_wo37_entry(&path, "observe", &["1"]);
        assert!(out.status.success(), "{out:?}");
        assert_eq!(
            out.stdout,
            b"{incoming: 20, ok: true, rows: [10, 42, 30]}\n"
        );
    }
}

#[test]
fn cli_list_replace_rejects_unowned_views_and_invalid_list_contents() {
    let view = "task view_of(borrow source: List UInt) -> List UInt from source {\n  does:\n    return source\n}\n";
    for (name, prefix, setup, call, result, code) in [
        (
            "nested_invalid",
            "",
            "change rows: List List UInt = [[1]]\n    change incoming: List UInt = [false]",
            "0",
            "Bool",
            "H0641",
        ),
        (
            "absent_invalid",
            "",
            "change rows: List UInt = [false]\n    change incoming: UInt = 7",
            "1",
            "Bool",
            "H0641",
        ),
        (
            "borrowed_result",
            view,
            "change rows: List List UInt = [[1]]\n    let origin: List UInt = [7]\n    change incoming: List UInt = view_of(borrow origin)",
            "0",
            "Bool",
            "H0809",
        ),
        (
            "live_returned_view",
            view,
            "change rows: List UInt = [1]\n    change incoming: UInt = 7\n    let earlier: List UInt = view_of(borrow rows)",
            "0",
            "List UInt",
            "H0807",
        ),
        (
            "live_slice",
            "",
            "change rows: List Text = [\"first:last\"]\n    change incoming: Text = \"now\"\n    let earlier: Text = slice_until(rows[0], \":\")",
            "0",
            "Text",
            "H0807",
        ),
    ] {
        let returned = if code == "H0807" {
            "earlier"
        } else {
            "swapped"
        };
        let source = format!(
            "{prefix}task probe() -> {result} {{\n  does:\n    {setup}\n    let swapped: Bool = list_replace(change rows, {call}, change incoming)\n    return {returned}\n}}\n"
        );
        let path = write_cli_fixture(&format!("wo37_{name}"), &source);
        assert_check_pair(&path, &[code], H0907_FULL_STAGES);
        let out = run_wo37_entry(&path, "probe", &[]);
        let report = String::from_utf8_lossy(&out.stderr);
        assert!(
            out.stdout.is_empty() && !out.status.success() && report.contains(code),
            "{name}: {out:?}"
        );
    }

    let source = r#"task invalid_rows() -> List UInt {
  does:
    return [false]
}
task probe() -> Bool {
  does:
    change rows: List UInt = invalid_rows()
    change incoming: UInt = 7
    return list_replace(change rows, 999, change incoming)
}
"#;
    let path = write_cli_fixture("wo37_computed_invalid_rows", source);
    let out = run_wo37_entry(&path, "probe", &[]);
    assert!(out.stdout.is_empty() && !out.status.success(), "{out:?}");
    assert!(
        String::from_utf8_lossy(&out.stderr).contains("checked list_replace representation"),
        "{out:?}"
    );
}

#[test]
fn cli_list_replace_allows_terminated_move_path_and_last_use_of_returned_view() {
    let source = r#"task consume_one(consume item: UInt) -> UInt {
  does:
    return item
}
task view_of(borrow source: List UInt) -> List UInt from source {
  does:
    return source
}
task probe(early: Bool) -> Bool {
  does:
    change rows: List UInt = [1]
    change incoming: UInt = 7
    let earlier: List UInt = view_of(borrow rows)
    let length: UInt = list_len(earlier)
    if early {
      let consumed = consume_one(consume incoming)
      return false
    }
    return list_replace(change rows, 0, change incoming)
}
"#;
    let path = write_cli_fixture("wo37_dead_move_and_view", source);
    assert!(run_hum_check(&path, false).status.success());
    let out = run_wo37_entry(&path, "probe", &["false"]);
    assert!(out.status.success(), "{out:?}");
    assert_eq!(out.stdout, b"true\n");
}

#[test]
fn cli_list_replace_refuses_iteration_and_escapes_through_returned_views() {
    let prefix = r#"type Holder {
  captured: List UInt
}
task view_of(borrow source: List UInt) -> List UInt from source {
  does:
    return source
}
"#;
    let swap = "let replaced = list_replace(change rows, 0, change incoming)";
    for (name, body, code) in [
        (
            "derived_iteration",
            format!(
                "for each row in view_of(borrow rows) {{\n      {swap}\n    }}\n    return rows"
            ),
            "H0806",
        ),
        (
            "view_assignment",
            format!(
                "change holder: List UInt = []\n    set holder = view_of(borrow rows)\n    {swap}\n    return holder"
            ),
            "H0809",
        ),
        (
            "view_in_record",
            format!(
                "let holder: Holder = {{captured: view_of(borrow rows)}}\n    {swap}\n    return holder.captured"
            ),
            "H0809",
        ),
        (
            "view_in_append",
            format!(
                "change holder: List List UInt = []\n    let pushed: Unit = list_append(change holder, view_of(borrow rows))\n    {swap}\n    return rows"
            ),
            "H0809",
        ),
    ] {
        let source = format!(
            "{prefix}task probe() -> List UInt {{\n  does:\n    change rows: List UInt = [1]\n    change incoming: UInt = 7\n    {body}\n}}\n"
        );
        let path = write_cli_fixture(&format!("wo37_{name}"), &source);
        assert_check_pair(&path, &[code], H0907_FULL_STAGES);
        let out = run_wo37_entry(&path, "probe", &[]);
        assert!(out.stdout.is_empty() && !out.status.success(), "{out:?}");
        assert!(
            String::from_utf8_lossy(&out.stderr).contains(code),
            "{out:?}"
        );
    }
}

#[test]
fn cli_h0907_reports_each_reachable_failure_in_plain_and_json() {
    // The two-site case reaches relay from a distinct default entry.
    let twice = H0907_APP
        .replace("  starts with:\n    relay", "  starts with:\n    start")
        .replace(
            "      return value",
            "      let second = try source()\n      return second",
        );
    let twice = format!(
        r#"{}  task start() -> Result Unit, ProbeError {{
    fails when:
      The relay task returns ProbeError.expected.
    does:
      let result = try relay()
      return result
  }}
}}
"#,
        twice.strip_suffix("}\n").unwrap()
    );
    for (name, source, sites) in [
        ("h0907_one", H0907_APP, [(26, 23)].as_slice()),
        ("h0907_two", twice.as_str(), [(26, 23), (27, 24)].as_slice()),
    ] {
        let path = write_cli_fixture(name, source);
        let codes = vec!["H0907"; sites.len()];
        let (plain, json) = assert_check_pair(&path, &codes, H0907_FULL_STAGES);

        let run = run_hum(&["run"], &path);
        let stderr = String::from_utf8(run.stderr).expect("UTF-8 preflight diagnostics");
        assert_eq!(run.status.code(), Some(2), "{stderr}");
        assert!(run.stdout.is_empty(), "{stderr}");

        let run_lines = stderr.lines().collect::<Vec<_>>();
        assert_eq!(run_lines.len(), sites.len() * 2, "{stderr}");
        let check_lines = plain.lines().collect::<Vec<_>>();
        let check_blocks = check_lines
            .windows(2)
            .filter(|pair| pair[0].contains(": error[H0907]: "))
            .map(|pair| [pair[0], pair[1]])
            .collect::<Vec<_>>();
        let (preflight_blocks, remainder) = run_lines.as_chunks::<2>();
        assert!(remainder.is_empty(), "{stderr}");
        assert_eq!(check_blocks.as_slice(), preflight_blocks);

        let file = path.to_string_lossy().replace('\\', "/");
        for ((&(line, column), block), row) in sites
            .iter()
            .zip(preflight_blocks)
            .zip(check_json_error_rows(&json))
        {
            let location = format!("{file}:{line}:{column}: error[H0907]: ");
            let message = block[0].strip_prefix(&location).expect("exact H0907 span");
            let help = block[1].strip_prefix("  help: ").expect("H0907 help");
            assert!(
                message
                    .starts_with("typed failure requires a meaningful `fails when:` declaration"),
                "{message}"
            );
            assert!(
                help.ends_with("Add a concrete failure condition naming this path."),
                "{help}"
            );
            assert!(
                row.lines()
                    .any(|entry| entry.trim() == format!("\"message\": {message:?},")),
                "{row}"
            );
            assert!(
                row.lines().any(|entry| entry.trim()
                    == format!(
                        "\"span\": {{\"file\": {file:?}, \"line\": {line}, \"column\": {column}}},"
                    )),
                "{row}"
            );
            assert!(
                row.lines()
                    .any(|entry| entry.trim() == format!("\"help\": {help:?}")),
                "{row}"
            );
        }
    }
}

#[test]
fn cli_h0907_respects_declared_unreachable_and_missing_defaults() {
    let declared = write_cli_fixture("h0907_declared", &h0907_declared_app());
    assert_check_pair(&declared, &[], H0907_FULL_STAGES);
    let run = run_hum(&["run"], &declared);
    assert_eq!(run.status.code(), Some(1), "{run:?}");
    assert!(run.stdout.is_empty(), "{run:?}");
    assert!(
        String::from_utf8_lossy(&run.stderr).starts_with("failure: ProbeError.expected\n"),
        "{run:?}"
    );

    let unreachable = write_cli_fixture(
        "h0907_unreachable",
        &H0907_APP.replace(
            "  starts with:\n    relay",
            "  starts with:\n    start\n\n  task start() -> Unit {\n    does:\n      return\n  }",
        ),
    );
    assert_check_pair(&unreachable, &[], H0907_FULL_STAGES);
    let run = run_hum(&["run"], &unreachable);
    assert_eq!(run.status.code(), Some(0), "{run:?}");
    assert!(run.stdout.is_empty() && run.stderr.is_empty(), "{run:?}");
    let explicit = run_hum(&["run", "--entry", "relay"], &unreachable);
    assert_eq!(explicit.status.code(), Some(2), "{explicit:?}");
    assert_eq!(
        String::from_utf8_lossy(&explicit.stderr)
            .matches("error[H0907]")
            .count(),
        1
    );

    let no_default = write_cli_fixture(
        "h0907_no_default",
        r#"type ProbeError {
  code: Text
}

task first() -> UInt {
  does:
    return 1
}

task broken() -> Result UInt, ProbeError {
  does:
    fail ProbeError.expected
}
"#,
    );
    assert_check_pair(&no_default, &[], H0907_FULL_STAGES);
    let run = run_hum(&["run"], &no_default);
    assert_eq!(run.status.code(), Some(2), "{run:?}");
    assert!(run.stdout.is_empty(), "{run:?}");
    assert!(
        String::from_utf8_lossy(&run.stderr).contains("multiple tasks are available"),
        "{run:?}"
    );
    let explicit = run_hum(&["run", "--entry", "broken"], &no_default);
    assert_eq!(explicit.status.code(), Some(2), "{explicit:?}");
    assert_eq!(
        String::from_utf8_lossy(&explicit.stderr)
            .matches("error[H0907]")
            .count(),
        1
    );
}

#[test]
fn cli_h0907_preserves_the_bounded_literal_stdout_exemption() {
    let text = include_str!("../programs/hello_world.hum")
        .replace("\r\n", "\n")
        .replace(
            "    fails when:\n      bounded output is denied or the output adapter rejects the write\n\n",
            "",
        )
        .replace("\"Hello, world!\"", "\"Hello world!\"");
    assert!(!text.contains("fails when:"));
    assert!(text.contains("try stdout_write(\"Hello world!\")"));
    let path = write_cli_fixture("h0907_bounded_stdout", &text);

    assert_check_pair(&path, &[], H0907_FULL_STAGES);
    let run = run_hum(&["run", "--allow", "stdout.write"], &path);
    assert_eq!(run.status.code(), Some(0), "{run:?}");
    assert_eq!(run.stdout, b"Hello world!");
    assert!(run.stderr.is_empty(), "{run:?}");
}

#[test]
fn cli_h0907_preserves_type_and_full_type_error_precedence() {
    for (name, body, code, stages) in [
        (
            "h0907_type_blocker",
            "      return \"not a UInt\"\n",
            "H0606",
            H0907_TYPE_STAGES,
        ),
        (
            "h0907_full_type_blocker",
            "      change count: UInt = 1\n      set count = -5\n      return count\n",
            "H0642",
            H0907_FULL_STAGES,
        ),
    ] {
        let app = H0907_APP.strip_suffix("}\n").unwrap();
        let text = format!("{app}\n  task earlier_error() -> UInt {{\n    does:\n{body}  }}\n}}\n");
        let path = write_cli_fixture(name, &text);
        assert_check_pair(&path, &[code], stages);
    }
}

#[test]
fn cli_h0907_keeps_other_effect_diagnostics_out_of_check() {
    let text = h0907_declared_app().replace(
        "    does:\n      let value = try source()",
        "    avoids:\n      failure\n    does:\n      let value = try source()",
    );
    let path = write_cli_fixture("h0907_effect_only", &text);
    assert_check_pair(&path, &[], H0907_FULL_STAGES);

    let effect = run_hum(&["effect-check", "--format=json"], &path);
    assert_eq!(effect.status.code(), Some(1), "{effect:?}");
    let json = String::from_utf8(effect.stdout).expect("UTF-8 effect JSON");
    assert!(json.contains("rejected_avoids_contradicted_v0"), "{json}");
    assert!(
        json.contains("avoids_failure_but_body_can_fail_v0"),
        "{json}"
    );
    assert!(!json.contains("\"diagnostic_code\": \"H0907\""), "{json}");
}

const H0645_APP: &str = r#"module record_initializer_probe

type Sample {
  value: Int
}

type ProbeError {
  code: Text
}

app probe {
  starts with:
    verify_value

  task verify_value(input: Sample) -> Result Unit, ProbeError {
    fails when:
      the copied field does not have the expected value

    does:
      let copy: Sample = Sample {
        value: input.value
      }
      if copy.value != 7 {
        fail ProbeError.wrong_value
      }
      return
  }
}
"#;

fn assert_record_initializer_warnings(path: &Path, sites: &[(usize, usize)]) {
    let message = "the default app run blocks this record field initializer because its field type could not be checked";
    let (plain, json) = assert_check_pair(path, &[], H0907_FULL_STAGES);
    let file = path.to_string_lossy().replace('\\', "/");
    let plain_warnings = plain
        .lines()
        .filter(|line| line.contains(": warning[H0645]: "))
        .collect::<Vec<_>>();
    let json_warnings = check_json_rows(&json)
        .filter(|row| row.lines().any(|line| line.trim() == r#""code": "H0645","#))
        .collect::<Vec<_>>();
    assert_eq!(plain_warnings.len(), sites.len(), "{plain}");
    assert_eq!(json_warnings.len(), sites.len(), "{json}");
    for ((&(line, column), plain_warning), row) in
        sites.iter().zip(plain_warnings).zip(json_warnings)
    {
        assert_eq!(
            plain_warning,
            format!("{file}:{line}:{column}: warning[H0645]: {message}")
        );
        let span = format!(r#""span": {{"file": {file:?}, "line": {line}, "column": {column}}}"#);
        assert!(row.contains(&span), "{row}");
        assert!(row.contains(r#""severity": "warning""#), "{row}");
        assert!(row.contains(&format!("\"message\": {message:?}")), "{row}");
    }
}

#[test]
fn cli_h0645_warns_at_the_record_field_and_preserves_default_run() {
    let reproducer = write_cli_fixture("h0645_reproducer", H0645_APP);
    let initializer = "Sample {\n        value: input.value\n      }";
    assert_eq!(H0645_APP.matches(initializer).count(), 1);
    let control = write_cli_fixture(
        "h0645_control",
        &H0645_APP.replacen(initializer, "input", 1),
    );

    assert_record_initializer_warnings(&reproducer, &[(21, 9)]);
    assert_record_initializer_warnings(&control, &[]);

    let run_default = |path: &Path| {
        Command::new(hum_binary())
            .arg("run")
            .arg(path)
            .args(["--args", "{value:7}"])
            .output()
            .expect("run the default app without capability grants")
    };
    let refused = run_default(&reproducer);
    assert_eq!(refused.status.code(), Some(1), "{refused:?}");
    assert!(refused.stdout.is_empty(), "{refused:?}");
    let stderr = String::from_utf8(refused.stderr).expect("UTF-8 run preflight report");
    assert!(
        stderr.contains("status: blocked_by_unchecked_body_types_v0"),
        "{stderr}"
    );
    let file = reproducer.to_string_lossy().replace('\\', "/");
    assert!(stderr.lines().any(|line| line.trim() == format!(
        "{file}:21:9 [unchecked_statement_type_v0] record_field_initializer `input.value` expected=none actual=Int reason=record_field_context_not_tracked_v0"
    )), "{stderr}");
    assert!(!stderr.contains("H0645"), "{stderr}");

    let accepted = run_default(&control);
    assert_eq!(accepted.status.code(), Some(0), "{accepted:?}");
    assert!(
        accepted.stdout.is_empty() && accepted.stderr.is_empty(),
        "{accepted:?}"
    );
}

#[test]
fn cli_h0645_uses_the_whole_report_only_with_a_unique_default_app() {
    let with_unreached_task = H0645_APP.replace(
        "  starts with:\n    verify_value\n",
        "  starts with:\n    start\n\n  task start() -> Unit {\n    does:\n      return\n  }\n",
    );
    let field_line = with_unreached_task
        .lines()
        .position(|line| line.trim() == "value: input.value")
        .expect("record field in an unreached task")
        + 1;
    let app = write_cli_fixture("h0645_whole_report", &with_unreached_task);
    assert_record_initializer_warnings(&app, &[(field_line, 9)]);

    let same_file = write_cli_fixture(
        "h0645_ambiguous_app",
        &format!("{with_unreached_task}\n{H0645_OTHER_APP}"),
    );
    let (plain, json) = assert_check_pair(
        &same_file,
        &["H0615"],
        r#""parse", "source_check", "app_entry""#,
    );
    assert!(!plain.contains("H0645") && !json.contains("H0645"));

    // Each file has a valid app entry on its own. Together they have no
    // default app entry, even though full type checking still runs.
    let other_app = write_cli_fixture(
        "h0645_other_app",
        &format!("module other\n\n{H0645_OTHER_APP}"),
    );
    assert_no_h0645_in_successful_check(&[&app, &other_app]);
}

const H0645_OTHER_APP: &str = "app other_app {\n  starts with:\n    start\n\n  task start() -> Unit {\n    does:\n      return\n  }\n}\n";

fn assert_no_h0645_in_successful_check(paths: &[&Path]) {
    for json in [false, true] {
        let output = run_hum_check_multi(paths, json);
        let stdout = String::from_utf8_lossy(&output.stdout);
        let stderr = String::from_utf8_lossy(&output.stderr);
        assert_eq!(output.status.code(), Some(0), "{stdout}{stderr}");
        assert!(
            !stdout.contains("H0645") && !stderr.contains("H0645"),
            "{stdout}{stderr}"
        );
        if json {
            assert!(
                stdout.contains(&format!("\"stages\": [{H0907_FULL_STAGES}]")),
                "{stdout}"
            );
        }
    }
}

#[test]
fn cli_h0645_requires_run_eligible_file_input() {
    let task = write_cli_fixture(
        "h0645_a_task",
        r#"module record_initializer_probe

type Sample {
  value: Int
}

type ProbeError {
  code: Text
}

task verify_value(input: Sample) -> Result Unit, ProbeError {
  fails when:
    the copied field does not have the expected value
  does:
    let copy: Sample = Sample {
      value: input.value
    }
    if copy.value != 7 {
      fail ProbeError.wrong_value
    }
    return
}
"#,
    );
    let app = write_cli_fixture("h0645_z_app", &format!("module other\n\n{H0645_OTHER_APP}"));
    let app_with_initializer = write_cli_fixture("h0645_single_file", H0645_APP);
    assert_record_initializer_warnings(&app_with_initializer, &[(21, 9)]);

    // Duplicate arguments and a directory can each collect into one file.
    // Both still fail the run input guard.
    for paths in [
        &[task.as_path(), app.as_path()][..],
        &[
            app_with_initializer.as_path(),
            app_with_initializer.as_path(),
        ],
        &[app_with_initializer.parent().expect("fixture directory")],
    ] {
        assert_no_h0645_in_successful_check(paths);
        let run = Command::new(hum_binary())
            .arg("run")
            .args(paths)
            .output()
            .expect("run with an ineligible input");
        assert_eq!(run.status.code(), Some(2), "{run:?}");
        assert!(run.stdout.is_empty(), "{run:?}");
        assert!(
            String::from_utf8_lossy(&run.stderr)
                .lines()
                .eq(["error: `run` requires exactly one .hum file"]),
            "{run:?}"
        );
    }

    let run = run_hum(&["run"], &app);
    assert_eq!(run.status.code(), Some(0), "{run:?}");
    assert!(run.stdout.is_empty() && run.stderr.is_empty(), "{run:?}");
}

const H0646_ORIGINAL: &str = r#"task render_issue() -> Text {
  does:
    let prefix: Text = "error="
    let field: Text = "hostname"
    return prefix + field
}
"#;

const H0646_HELP: &str = "Supply integer operands to `+`.";

fn assert_h0646_site(path: &Path, plain: &str, json: &str, line: usize, column: usize, hint: &str) {
    let file = path.to_string_lossy();
    let message = format!("Integer `+` requires integer operands. {hint}");
    assert!(
        plain.contains(&format!(
            "{file}:{line}:{column}: error[H0646]: {message}\n  help: {H0646_HELP}\n"
        )),
        "{plain}"
    );
    let row = check_json_error_rows(json).next().expect("H0646 row");
    assert!(row.contains(&format!(r#""message": {message:?}"#)), "{row}");
    assert!(
        row.contains(&format!(
            r#""span": {{"file": {file:?}, "line": {line}, "column": {column}}}"#
        )),
        "{row}"
    );
    assert!(row.contains(&format!(r#""help": {H0646_HELP:?}"#)), "{row}");
}

#[test]
fn cli_h0646_reports_each_bad_addition_at_the_expression_start() {
    for (name, source, line, hint) in [
        (
            "h0646_both",
            H0646_ORIGINAL,
            5,
            "Both operands have type `Text`.",
        ),
        (
            "h0646_left",
            "task text_left() -> Text {\n  does:\n    return \"error=\" + 1\n}\n",
            3,
            "The left operand has type `Text`.",
        ),
        (
            "h0646_right",
            "task text_right_local() -> Int {\n  does:\n    let suffix: Text = \"hostname\"\n    return 1 + suffix\n}\n",
            4,
            "The right operand has type `Text`.",
        ),
    ] {
        let path = write_cli_fixture(name, source);
        let (plain, json) = assert_check_pair(&path, &["H0646"], H0907_FULL_STAGES);
        assert_h0646_site(&path, &plain, &json, line, 12, hint);
    }
    let path = write_cli_fixture(
        "h0646_two_sites",
        "task both() -> Unit {\n  does:\n    let a: Text = \"a\"\n    let b: Text = \"b\"\n    let first: Text = a + b\n    let second: Text = b + a\n    return\n}\n",
    );
    assert_check_pair(&path, &["H0646", "H0646"], H0907_FULL_STAGES);
}

#[test]
fn cli_h0646_only_refuses_implicit_standalone_run_after_argument_validation() {
    let path = write_cli_fixture("h0646_run", H0646_ORIGINAL);
    let (check, _) = assert_check_pair(&path, &["H0646"], H0907_FULL_STAGES);
    let plain = run_hum(&["run"], &path);
    assert_eq!(plain.status.code(), Some(1), "{plain:?}");
    assert!(plain.stdout.is_empty());
    assert_eq!(plain.stderr, check.as_bytes());

    for format in ["json", "json-failure-evidence"] {
        let out = run_hum(&["run", "--format", format], &path);
        assert_eq!(out.status.code(), Some(1), "{out:?}");
        assert_eq!(out.stderr, check.as_bytes());
        assert_eq!(
            out.stdout,
            b"{\"outcome\":\"not_executed\",\"exit_code\":1,\"program_output_bytes\":[],\"authority_events\":[]}\n",
        );
    }
    for format in [None, Some("json")] {
        let mut explicit = Command::new(hum_binary());
        let mut wrong_argument = Command::new(hum_binary());
        explicit.arg("run");
        wrong_argument.arg("run");
        if let Some(format) = format {
            explicit.args(["--format", format]);
            wrong_argument.args(["--format", format]);
        }
        let out = explicit
            .arg(&path)
            .args(["--entry", "render_issue"])
            .output()
            .unwrap();
        let wrong = wrong_argument
            .arg(&path)
            .args(["--args", "unexpected"])
            .output()
            .unwrap();
        assert_eq!(out.status.code(), Some(2), "{out:?}");
        assert_eq!(wrong.status.code(), Some(2), "{wrong:?}");
        if format.is_some() {
            assert!(out.stderr.is_empty() && wrong.stderr.is_empty());
            let expected = b"{\"outcome\":\"trap\",\"exit_code\":2,\"program_output_bytes\":[],\"authority_events\":[]}\n";
            assert_eq!(out.stdout, expected);
            assert_eq!(wrong.stdout, expected);
        } else {
            assert!(out.stdout.is_empty() && wrong.stdout.is_empty());
            assert_eq!(out.stderr, b"runtime trap: expected Int value, got Text\n");
            assert_eq!(
                wrong.stderr,
                b"runtime trap: task `render_issue` expects 0 argument(s), got 1\n"
            );
        }
    }
}

#[test]
fn cli_h0646_preserves_text_literals_and_integer_addition() {
    for (name, source, expected) in [
        (
            "h0646_literal",
            "task text_with_plus() -> Text {\n  does:\n    return \"a + b\"\n}\n",
            "a + b\n",
        ),
        (
            "h0646_integer",
            "task add() -> Int {\n  ensures:\n    result == 5\n  does:\n    let left: Int = 2\n    let right: Int = 3\n    return left + right\n}\n",
            "5\n",
        ),
    ] {
        let path = write_cli_fixture(name, source);
        assert_check_pair(&path, &[], H0907_FULL_STAGES);
        let run = run_hum(&["run"], &path);
        assert_eq!(run.status.code(), Some(0), "{run:?}");
        assert_eq!(run.stdout, expected.as_bytes());
        assert!(run.stderr.is_empty(), "{run:?}");
        let json = run_hum(&["run", "--format", "json"], &path);
        assert_eq!(json.status.code(), Some(0), "{json:?}");
        assert_eq!(json.stdout, b"{\"outcome\":\"success\",\"exit_code\":0,\"program_output_bytes\":[],\"authority_events\":[]}\n");
    }
    let path = write_cli_fixture(
        "h0646_shadowed",
        "task numeric_shadow(name: Text) -> Unit {\n  does:\n    if true {\n      let name: Int = 2\n      let sum: Int = name + 3\n    }\n    return\n}\n",
    );
    assert_check_pair(&path, &[], H0907_FULL_STAGES);
}

#[test]
fn cli_h0646_preserves_existing_errors_and_h0907_conflict() {
    let unresolved = write_cli_fixture(
        "h0646_unresolved",
        &H0646_ORIGINAL.replace("prefix + field", "prefix + missing"),
    );
    assert_check_pair(
        &unresolved,
        &["H0601"],
        r#""parse", "source_check", "app_entry", "path_boundary", "callable", "capability_root", "resolve""#,
    );
    let early = write_cli_fixture(
        "h0646_early_return",
        &format!(
            "task bad(title: Text) -> UInt {{\n  does:\n    return title\n}}\n{H0646_ORIGINAL}"
        ),
    );
    assert_check_pair(&early, &["H0606"], H0907_TYPE_STAGES);
    let adjacent = write_cli_fixture(
        "h0646_adjacent_h0643",
        "task add(a: Int, b: Int) -> UInt {\n  does:\n    return a + b\n}\n",
    );
    assert_check_pair(&adjacent, &["H0643"], H0907_FULL_STAGES);
    let earlier_full_type = write_cli_fixture(
        "h0646_h0643_conflict",
        "task both() -> Unit {\n  does:\n    let first: Int = 1 + \"a\"\n    let second: Int = \"b\" + 2\n    return\n}\n",
    );
    assert_check_pair(&earlier_full_type, &["H0643"], H0907_FULL_STAGES);

    let with_text = |app: &str| {
        app.replace(
            "      let value = try source()",
            "      let prefix: Text = \"error=\"\n      let field: Text = \"hostname\"\n      let combined: Text = prefix + field\n      let value = try source()",
        )
    };
    let missing = write_cli_fixture("h0646_also_h0907", &with_text(H0907_APP));
    let (plain, json) = assert_check_pair(&missing, &["H0907"], H0907_FULL_STAGES);
    let file = missing.to_string_lossy().replace('\\', "/");
    assert!(
        plain.contains(&format!(
            "{file}:29:23: error[H0907]: typed failure requires a meaningful"
        )),
        "{plain}"
    );
    assert_eq!(plain.matches(": warning[").count(), 4);
    assert_eq!(check_json_rows(&json).count(), 5);
    let declared = write_cli_fixture("h0646_h0907_declared", &with_text(&h0907_declared_app()));
    let (plain, json) = assert_check_pair(&declared, &["H0646"], H0907_FULL_STAGES);
    assert_eq!(plain.matches(": warning[").count(), 4);
    assert_eq!(check_json_rows(&json).count(), 5);
    assert_h0646_site(
        &declared,
        &plain,
        &json,
        30,
        28,
        "Both operands have type `Text`.",
    );
}

const H0801_RESERVATION: &str = r#"module reservation_use_after_move

type Reservation {
  id: Int
  confirmed: Bool
  outcome: Text
}

task hand_back(consume reservation: Reservation) -> Reservation {
  why:
    return ownership of the same reservation

  does:
    return reservation
}

task use_after_move(consume original: Reservation) -> Reservation {
  why:
    probe whether the original binding can be used after a transfer

  does:
    let returned: Reservation = hand_back(consume original)
    return original
}\n"#;
const H0801_ROUND_TRIP: &str = r#"module reservation_return

type Reservation {
  id: Int
  confirmed: Bool
  outcome: Text
}

type ConfirmationTrace {
  first_outcome: Text
  second_outcome: Text
  id: Int
  confirmed: Bool
}

type ReservationError {
  code: Text
}

task confirm(consume reservation: Reservation) -> Reservation {
  why:
    return ownership to the caller with the outcome of this attempt

  does:
    if reservation.confirmed {
      set reservation.outcome = "AlreadyConfirmed"
      return reservation
    }
    set reservation.confirmed = true
    set reservation.outcome = "Confirmed"
    return reservation
}

task round_trip() -> Result ConfirmationTrace, ReservationError {
  why:
    verify the same reservation can be read after a handled repeat refusal

  fails when:
    either outcome differs from the expected transition or the fixed ID or confirmed state is lost

  allocates:
    one reservation value and one scalar report, or a failure for a failed check

  does:
    let pending: Reservation = {id: 42, confirmed: false, outcome: ""}
    let first: Reservation = confirm(consume pending)
    let first_outcome: Text = first.outcome
    if first_outcome != "Confirmed" {
      fail ReservationError.unexpected_first_outcome
    }

    let returned: Reservation = confirm(consume first)
    if returned.outcome != "AlreadyConfirmed" {
      fail ReservationError.unexpected_second_outcome
    }
    if returned.id != 42 {
      fail ReservationError.id_changed
    }
    if returned.confirmed == false {
      fail ReservationError.confirmed_state_lost
    }

    return {first_outcome: first_outcome, second_outcome: returned.outcome, id: returned.id, confirmed: returned.confirmed}
}\n"#;
const H0801_RENAMED: &str = r#"module ownership_relabel

type Ticket {
  serial: Int
}

task relay_ticket(consume replacement: Ticket) -> Ticket {
  does:
    return replacement
}

task finish_ticket(consume incoming: Ticket) -> Ticket {
  does:
    let replacement: Ticket = relay_ticket(consume incoming)
    return incoming
}
"#;
const H0801_UNCHECKED_SIBLING: &str = r#"
type Sample {
  value: Int
}

task unchecked(input: Sample) -> Sample {
  does:
    let copy: Sample = Sample {
      value: input.value
    }
    return copy
}
"#;

fn run_h0801_fixture(
    path: &Path,
    entry: &str,
    args: Option<&str>,
    json: bool,
) -> std::process::Output {
    let mut cmd = Command::new(hum_binary());
    cmd.arg("run");
    if json {
        cmd.arg("--format=json");
    }
    cmd.arg(path).args(["--entry", entry]);
    if let Some(args) = args {
        cmd.args(["--args", args]);
    }
    cmd.output().expect("run the fixture")
}

fn assert_h0801_matches_run(
    path: &Path,
    entry: &str,
    args: &str,
    binding: &str,
    move_line: usize,
    use_line: usize,
) {
    let (plain, report) = assert_check_pair(path, &["H0801"], H0907_FULL_STAGES);
    let file = path.to_string_lossy().replace('\\', "/");
    let message = format!("value `{binding}` was used after it was moved");
    let help = format!(
        "Fix task `{entry}`: `{binding}` moved at {file}:{move_line}:5; use it before that move or create a fresh owned value."
    );
    let diagnostic = format!("{file}:{use_line}:5: error[H0801]: {message}\n  help: {help}\n");
    assert!(plain.ends_with(&diagnostic), "{plain}");
    let row = check_json_error_rows(&report).next().unwrap();
    assert!(row.contains(&format!("\"message\": {message:?},")), "{row}");
    assert!(row.contains(&format!("\"help\": {help:?}")), "{row}");
    assert!(
        row.contains(&format!(
            "\"span\": {{\"file\": {file:?}, \"line\": {use_line}, \"column\": 5}}"
        )),
        "{row}"
    );

    let human = run_h0801_fixture(path, entry, Some(args), false);
    assert_eq!(human.status.code(), Some(2), "{human:?}");
    assert!(human.stdout.is_empty());
    assert_eq!(
        String::from_utf8(human.stderr).unwrap(),
        format!("{diagnostic}runtime trap: H0801 use after move\n")
    );
    let json = run_h0801_fixture(path, entry, Some(args), true);
    assert_eq!(json.status.code(), Some(2), "{json:?}");
    assert_eq!(json.stderr, diagnostic.as_bytes());
    assert_eq!(
        json.stdout,
        br#"{"outcome":"trap","exit_code":2,"program_output_bytes":[],"authority_events":[]}
"#
    );
}

#[test]
fn cli_h0801_reports_scoped_reservation_and_renamed_misuses() {
    let reservation = write_cli_fixture("h0801_reservation", H0801_RESERVATION);
    let reservation_args = r#"{id:42,confirmed:false,outcome:""}"#;
    assert_h0801_matches_run(
        &reservation,
        "use_after_move",
        reservation_args,
        "original",
        22,
        23,
    );
    let reservation_matched = write_cli_fixture(
        "h0801_reservation_matched",
        &H0801_RESERVATION.replace("return original", "return returned"),
    );
    let (plain, report) = assert_check_pair(&reservation_matched, &[], H0907_FULL_STAGES);
    assert!(!plain.contains("H0801") && !report.contains("H0801"));
    let run = run_h0801_fixture(
        &reservation_matched,
        "use_after_move",
        Some(reservation_args),
        false,
    );
    assert_eq!(run.status.code(), Some(0), "{run:?}");
    assert_eq!(run.stdout, b"{confirmed: false, id: 42, outcome: }\n");
    assert!(run.stderr.is_empty());

    let named = write_cli_fixture("h0801_renamed", H0801_RENAMED);
    assert_h0801_matches_run(&named, "finish_ticket", "{serial: 42}", "incoming", 14, 15);
    let matched = write_cli_fixture(
        "h0801_renamed_matched",
        &H0801_RENAMED.replace("return incoming", "return replacement"),
    );
    let (plain, report) = assert_check_pair(&matched, &[], H0907_FULL_STAGES);
    assert!(!plain.contains("H0801") && !report.contains("H0801"));
    let run = run_h0801_fixture(&matched, "finish_ticket", Some("{serial: 42}"), false);
    assert_eq!(run.status.code(), Some(0), "{run:?}");
    assert_eq!(run.stdout, b"{serial: 42}\n");
    assert!(run.stderr.is_empty());
}

#[test]
fn cli_h0801_uses_the_receiver_of_a_checked_direct_field_return() {
    const FIELD_RETURN: &str = r#"module ledger_field_return

type Reservation {
  original: Int
  confirmed: Bool
}

task confirm(consume reservation: Reservation) -> Reservation {
  does:
    set reservation.confirmed = true
    return reservation
}

task confirmed_id(consume original: Reservation) -> Int {
  does:
    let returned: Reservation = confirm(consume original)
    return original.original
}
"#;
    let args = "{original:42, confirmed:false}";
    let misuse = write_cli_fixture("h0801_field_misuse", FIELD_RETURN);
    assert_h0801_matches_run(&misuse, "confirmed_id", args, "original", 16, 17);

    let corrected = write_cli_fixture(
        "h0801_field_corrected",
        &FIELD_RETURN.replace("return original.original", "return returned.original"),
    );
    let (plain, _) = assert_check_pair(&corrected, &[], H0907_FULL_STAGES);
    assert!(plain.is_empty());
    let run = run_h0801_fixture(&corrected, "confirmed_id", Some(args), false);
    assert_eq!(run.status.code(), Some(0), "{run:?}");
    assert_eq!(run.stdout, b"42\n");
    assert!(run.stderr.is_empty());
}

#[test]
fn cli_h0801_leaves_unavailable_and_out_of_scope_ownership_on_existing_paths() {
    let blocked = write_cli_fixture(
        "h0801_blocked",
        &format!("{H0801_RENAMED}{H0801_UNCHECKED_SIBLING}"),
    );
    let (plain, report) = assert_check_pair(&blocked, &[], H0907_FULL_STAGES);
    assert!(!plain.contains("H0801") && !report.contains("H0801"));
    let ownership = Command::new(hum_binary())
        .args(["ownership-check", "--format=json"])
        .arg(&blocked)
        .output()
        .expect("dedicated ownership check");
    assert_eq!(ownership.status.code(), Some(1), "{ownership:?}");
    let ownership = String::from_utf8(ownership.stdout).unwrap();
    assert!(
        ownership.contains(r#""status": "blocked_by_full_type_check_errors""#),
        "{ownership}"
    );
    assert!(
        ownership.contains(r#""status": "not_checked_blocked_by_prior_errors_v0""#),
        "{ownership}"
    );
    let sibling =
        H0801_UNCHECKED_SIBLING.replace("Sample {\n      value: input.value\n    }", "input");
    let cleared = write_cli_fixture(
        "h0801_upstream_cleared",
        &format!("{H0801_RENAMED}{sibling}"),
    );
    assert_check_pair(&cleared, &["H0801"], H0907_FULL_STAGES);

    let round_trip = write_cli_fixture("h0801_round_trip", H0801_ROUND_TRIP);
    let (plain, report) = assert_check_pair(&round_trip, &[], H0907_FULL_STAGES);
    assert!(!plain.contains("H0801") && !report.contains("H0801"));
    let run = run_h0801_fixture(&round_trip, "round_trip", None, false);
    assert_eq!(run.status.code(), Some(0), "{run:?}");
    assert_eq!(
        run.stdout,
        b"{confirmed: true, first_outcome: Confirmed, id: 42, second_outcome: AlreadyConfirmed}\n"
    );
    assert!(run.stderr.is_empty());

    let branch = write_cli_fixture(
        "h0801_branch",
        &H0801_RENAMED.replace(
            "    return incoming\n",
            "    if true {\n      return incoming\n    }\n    return replacement\n",
        ),
    );
    let (plain, report) = assert_check_pair(&branch, &[], H0907_FULL_STAGES);
    assert!(!plain.contains("H0801") && !report.contains("H0801"));
    let run = run_h0801_fixture(&branch, "finish_ticket", Some("{serial: 42}"), false);
    assert_eq!(run.status.code(), Some(2), "{run:?}");
    assert!(
        String::from_utf8(run.stderr)
            .unwrap()
            .contains(":16:7: error[H0801]")
    );

    let misuse = write_cli_fixture("h0801_multi_misuse", H0801_RENAMED);
    let sibling = write_cli_fixture(
        "h0801_multi_sibling",
        "task answer() -> Int {\n  does:\n    return 42\n}\n",
    );
    for json in [false, true] {
        let checked = run_hum_check_multi(&[&misuse, &sibling], json);
        assert_eq!(checked.status.code(), Some(0), "{checked:?}");
        assert!(!String::from_utf8(checked.stdout).unwrap().contains("H0801"));
        assert!(!String::from_utf8(checked.stderr).unwrap().contains("H0801"));
    }
}

#[test]
fn cli_h0801_keeps_earlier_errors_ahead_of_the_ownership_projection() {
    let early_type = "\ntask bad(title: Text) -> UInt {\n  does:\n    return title\n}\n";
    let text_addition = format!("\n{H0646_ORIGINAL}");
    let declared_app = h0907_declared_app();
    for (code, blocked, cleared, stages) in [
        (
            "H0606",
            early_type.to_string(),
            early_type.replace("-> UInt", "-> Text"),
            H0907_TYPE_STAGES,
        ),
        (
            "H0907",
            H0907_APP.split_once('\n').unwrap().1.to_string(),
            declared_app.split_once('\n').unwrap().1.to_string(),
            H0907_FULL_STAGES,
        ),
        (
            "H0646",
            text_addition.clone(),
            text_addition.replace("return prefix + field", "return prefix"),
            H0907_FULL_STAGES,
        ),
    ] {
        let before = write_cli_fixture(
            &format!("h0801_blocked_by_{code}"),
            &format!("{H0801_RENAMED}{blocked}"),
        );
        assert_check_pair(&before, &[code], stages);
        let after = write_cli_fixture(
            &format!("h0801_cleared_{code}"),
            &format!("{H0801_RENAMED}{cleared}"),
        );
        assert_check_pair(&after, &["H0801"], H0907_FULL_STAGES);
    }
}
