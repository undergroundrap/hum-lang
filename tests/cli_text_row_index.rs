use std::path::Path;
use std::process::{Command, Output};

const POSITIVE: &str = r#"type ProbeError {
  code: Text
}

app index_probe {
  starts with:
    probe
  task probe() -> Result Unit, ProbeError {
    fails when:
      a row index assertion fails
    does:
      change index: TextRowIndex = text_row_index_new()
      change other = text_row_index_new()
      let first = text_row_index_insert(change index, "Edge", 0)
      if first == false {
        fail ProbeError.wrong
      }
      let duplicate = text_row_index_insert(change index, "Edge", 7)
      if duplicate {
        fail ProbeError.wrong
      }
      change row: UInt = 41
      let hit = text_row_index_lookup(borrow index, "Edge", change row)
      if hit == false or row != 0 {
        fail ProbeError.wrong
      }
      set row = 41
      let miss = text_row_index_lookup(borrow index, "missing", change row)
      if miss or row != 41 {
        fail ProbeError.wrong
      }
      let isolated = text_row_index_lookup(borrow other, "Edge", change row)
      if isolated or row != 41 {
        fail ProbeError.wrong
      }
      let case_inserted = text_row_index_insert(change index, "edge", 3)
      let upper = text_row_index_lookup(borrow index, "Edge", change row)
      if case_inserted == false or upper == false or row != 0 {
        fail ProbeError.wrong
      }
      let lower = text_row_index_lookup(borrow index, "edge", change row)
      if lower == false or row != 3 {
        fail ProbeError.wrong
      }
      let empty = text_row_index_insert(change other, "", 9223372036854775807)
      let largest = text_row_index_lookup(borrow other, "", change row)
      if empty == false or largest == false or row != 9223372036854775807 {
        fail ProbeError.wrong
      }
      let spaced = text_row_index_insert(change index, " Edge ", 21)
      let composed = text_row_index_insert(change index, "é", 22)
      let decomposed = text_row_index_insert(change index, "é", 23)
      if spaced == false or composed == false or decomposed == false {
        fail ProbeError.wrong
      }
      let spaced_hit = text_row_index_lookup(borrow index, " Edge ", change row)
      if spaced_hit == false or row != 21 {
        fail ProbeError.wrong
      }
      let composed_hit = text_row_index_lookup(borrow index, "é", change row)
      if composed_hit == false or row != 22 {
        fail ProbeError.wrong
      }
      let decomposed_hit = text_row_index_lookup(borrow index, "é", change row)
      if decomposed_hit == false or row != 23 {
        fail ProbeError.wrong
      }
      let first_call = first_in_fresh_index(5)
      let second_call = first_in_fresh_index(6)
      if first_call != 5 or second_call != 6 {
        fail ProbeError.wrong
      }
      return
  }
  task first_in_fresh_index(expected: UInt) -> UInt {
    ensures:
      result == expected
    does:
      change index = text_row_index_new()
      let inserted = text_row_index_insert(change index, "Edge", expected)
      change out: UInt = 41
      let found = text_row_index_lookup(borrow index, "Edge", change out)
      if inserted == false or found == false {
        return 99
      }
      return out
  }
}
"#;

fn exercise(path: &Path) -> [Output; 3] {
    [
        &["check"][..],
        &["run"][..],
        &["run", "--entry", "probe"][..],
    ]
    .map(|args| {
        Command::new(env!("CARGO_BIN_EXE_hum"))
            .args(args)
            .arg(path)
            .output()
            .unwrap()
    })
}

fn write_fixture(name: &str, text: &str) -> std::path::PathBuf {
    let directory = std::env::temp_dir().join(format!("hum_wo40_{}", std::process::id()));
    std::fs::create_dir_all(&directory).unwrap();
    let path = directory.join(format!("{name}.hum"));
    std::fs::write(&path, text).unwrap();
    path
}

fn output_text(output: &Output) -> String {
    format!(
        "{}{}",
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr)
    )
}

fn run(args: &[&str], path: &Path) -> Output {
    Command::new(env!("CARGO_BIN_EXE_hum"))
        .args(args)
        .arg(path)
        .output()
        .unwrap()
}

#[test]
fn row_zero_duplicate_miss_exact_text_and_index_isolation() {
    let path = write_fixture("positive", POSITIVE);
    for output in exercise(&path) {
        assert!(output.status.success(), "{}", output_text(&output));
    }
}

#[test]
fn index_call_shape_types_and_owning_local_rules_agree() {
    let source = r#"app shape_probe {
  starts with:
    probe
  task probe() -> Unit {
    does:
      change index: TextRowIndex = text_row_index_new()
      let inserted = text_row_index_insert(change index, "Edge", 0)
      change row: UInt = 41
      let found = text_row_index_lookup(borrow index, "missing", change row)
      return
  }
}
"#;
    for (name, old, new, code) in [
        (
            "empty_constructor",
            "text_row_index_new()",
            "text_row_index_new(,)",
            "H0640",
        ),
        (
            "empty_slot",
            "change index, \"Edge\", 0",
            "change index, \"Edge\", 0,",
            "H0640",
        ),
        (
            "non_text",
            "change index, \"Edge\", 0",
            "change index, 6, 0",
            "H0641",
        ),
        (
            "negative",
            "change index, \"Edge\", 0",
            "change index, \"Edge\", -5",
            "H0642",
        ),
        (
            "non_owned",
            "change index: TextRowIndex",
            "let index: TextRowIndex",
            "H0810",
        ),
        (
            "invalid_permission",
            "borrow index, \"missing\"",
            "change index, \"missing\"",
            "H0810",
        ),
        (
            "wrong_output",
            "change row: UInt = 41",
            "change row: Int = 41",
            "H0641",
        ),
    ] {
        let path = write_fixture(name, &source.replacen(old, new, 1));
        for output in exercise(&path) {
            let text = output_text(&output);
            assert!(
                !output.status.success() && text.contains(code),
                "{name}: {text}"
            );
        }
    }
}

#[test]
fn moved_index_operand_reuses_existing_ownership_finding() {
    let path = write_fixture(
        "moved_key",
        r#"app move_probe {
  starts with:
    probe
  task probe() -> Unit {
    does:
      change index = text_row_index_new()
      let key: Text = "x"
      let used = sink(consume key)
      let inserted = text_row_index_insert(change index, key, 0)
      return
  }
  task sink(consume value: Text) -> Text {
    does:
      return value
  }
}
"#,
    );
    for output in exercise(&path) {
        let text = output_text(&output);
        assert!(
            !output.status.success()
                && text.contains(":9:7: error[H0801]")
                && text.contains(":8:7")
                && !text.contains("H0810"),
            "{text}"
        );
    }
}

#[test]
fn opaque_index_uses_and_precedence() {
    let source = r#"app scope_probe {
  starts with:
    probe
  task probe() -> Unit {
    does:
      change index = text_row_index_new()
      return
  }
}
"#;
    for (name, replacement, code) in [
        (
            "copy",
            "change index = text_row_index_new()\n      let copy = index",
            "H0810",
        ),
        (
            "bare_constructor",
            "let copied = text_row_index_new",
            "H0810",
        ),
        (
            "grouped_callee",
            "change index = (text_row_index_new)()",
            "H0810",
        ),
        ("bare_type", "change index: TextRowIndex", "H0810"),
        (
            "self_rebind",
            "change index = text_row_index_new()\n      set index = index",
            "H0810",
        ),
        (
            "rebind",
            "change index = text_row_index_new()\n      change second = text_row_index_new()\n      set index = second",
            "H0810",
        ),
        (
            "grouped_constructor",
            "change index = (text_row_index_new())",
            "H0810",
        ),
        (
            "aggregate",
            "change index = text_row_index_new()\n      let aggregate: List TextRowIndex = [index]",
            "H0810",
        ),
        (
            "wrong_annotation",
            "change index: UInt = text_row_index_new()",
            "H0643",
        ),
        (
            "type_before_index",
            "let earlier: Text = 15\n      let index = text_row_index_new()",
            "H0643",
        ),
    ] {
        let path = write_fixture(
            name,
            &source.replace("change index = text_row_index_new()", replacement),
        );
        for (route, output) in exercise(&path).into_iter().enumerate() {
            if name == "type_before_index" && route == 2 {
                // Explicit entry keeps its existing treatment of unrelated full-type diagnostics.
                continue;
            }
            let text = output_text(&output);
            assert!(
                !output.status.success() && text.contains(code),
                "{name} route {route}: {text}"
            );
            if code != "H0810" {
                assert!(!text.contains("H0810"), "{text}");
            }
        }
    }
    let collision = write_fixture(
        "collision",
        &format!("type TextRowIndex {{\n  value: Text\n}}\n{source}"),
    );
    for output in exercise(&collision) {
        let text = output_text(&output);
        assert!(!output.status.success() && text.contains("H0647"), "{text}");
    }
}

#[test]
fn explicit_entry_scopes_index_refusals_with_list_replacement() {
    let source = r#"app scope_probe {
  starts with:
    probe
  task probe() -> Unit {
    does:
      change rows: List UInt = [5]
      change incoming: UInt = 6
      let swapped = list_replace(change rows, 0, change incoming)
      return
  }
  task helper() -> Bool {
    does:
      change index = text_row_index_new()
      return text_row_index_insert(change index, "x", -5)
  }
}
"#;
    let unrelated = write_fixture("unrelated", source);
    let reachable = write_fixture(
        "reachable",
        &source.replace(
            "      return\n",
            "      let used = helper()\n      return\n",
        ),
    );
    let unrelated = run(&["run", "--entry", "probe"], &unrelated);
    assert!(unrelated.status.success(), "{}", output_text(&unrelated));
    let mismatch = write_fixture(
        "unrelated_index_result_type",
        &source.replace(
            "change index = text_row_index_new()",
            "change index: UInt = text_row_index_new()",
        ),
    );
    let mismatch = run(&["run", "--entry", "probe"], &mismatch);
    assert!(mismatch.status.success(), "{}", output_text(&mismatch));
    for output in exercise(&reachable) {
        let text = output_text(&output);
        assert!(!output.status.success() && text.contains("H0642"), "{text}");
    }
}

#[test]
fn explicit_entry_does_not_inherit_unrelated_body_or_test_failures() {
    let source = r#"task probe() -> Bool {
  does:
    change index = text_row_index_new()
    let inserted = text_row_index_insert(change index, "x", 0)
    return inserted
}
task unrelated() -> Unit {
  does:
    let trouble = missing_name
    return
}
test outside_task {
  does:
    change another = text_row_index_new()
}
"#;
    let path = write_fixture("unrelated_body_failures", source);
    let output = run(&["run", "--entry", "probe"], &path);
    assert!(
        output.status.success() && output_text(&output).trim() == "true",
        "{}",
        output_text(&output)
    );
}

#[test]
fn direct_loop_operands_and_permission_whitespace_use_checked_binding_identity() {
    let source = r#"type ProbeError {
  code: Text
}
app loop_probe {
  starts with:
    probe
  task probe() -> Result Unit, ProbeError {
    fails when:
      a row index assertion fails
    does:
      change index = text_row_index_new()
      let text_row_index_new: Text = "unrelated"
      let keys: List Text = ["x"]
      let rows: List UInt = [7]
      for each key in keys {
        for each position in rows {
          let inserted = text_row_index_insert(change	index, key, position)
          if inserted == false {
            fail ProbeError.wrong
          }
        }
      }
      change out: UInt = 41
      let found = text_row_index_lookup(borrow	index, "x", change	out)
      if found == false or out != 7 or text_row_index_new != "unrelated" {
        fail ProbeError.wrong
      }
      return
  }
}
"#;
    let path = write_fixture("loop_permissions", source);
    for output in exercise(&path) {
        assert!(output.status.success(), "{}", output_text(&output));
    }
}

#[test]
fn aliases_and_stale_views_cannot_supply_read_operands() {
    let source = r#"app view_probe {
  starts with:
    probe
  task probe() -> Unit {
    does:
      change index = text_row_index_new()
      change keys: List Text = ["first"]
      let key = borrow keys[0]
      let grown = list_append(change keys, "second")
      let put = text_row_index_insert(change index, key, 3)
      return
  }
}
"#;
    let path = write_fixture("stale_and_aliased_view", source);
    for output in exercise(&path) {
        let text = output_text(&output);
        assert!(
            !output.status.success()
                && text.matches("error[H0810]").count() == 1
                && text.contains("view or alias acquired here"),
            "{text}"
        );
    }
}

#[test]
fn checked_callable_parameter_can_use_the_builtin_spelling() {
    let source = include_str!("../fixtures/callable/session_al_lexical_identity_pass.hum")
        .replace("operation", "text_row_index_new")
        .replace(
            "    does:\n      return\n",
            "    does:\n      let observed = run_tool()\n      return\n",
        );
    let path = write_fixture("callable_shadow", &source);
    for args in [&["check"][..], &["run"][..]] {
        let output = run(args, &path);
        assert!(output.status.success(), "{}", output_text(&output));
    }
    let output = run(&["run", "--entry", "run_tool"], &path);
    assert!(
        output.status.success() && output_text(&output).trim() == "42",
        "{}",
        output_text(&output)
    );
}

#[test]
fn unsupported_index_contexts_refuse_before_execution() {
    let source = r#"app context_probe {
  starts with:
    probe
  task probe() -> Unit {
    does:
      change ix = text_row_index_new()
      INDEX_USE
      return
  }
}
"#;
    for (name, expression) in [
        ("invoke_opaque", "let value = (ix)()"),
        (
            "discard_bare_index_operation",
            "text_row_index_insert(change ix, \"Edge\", 3)",
        ),
        (
            "computed_position",
            "let inserted = text_row_index_insert(change ix, \"Edge\", 2 + 1)",
        ),
        (
            "unevaluated_while",
            "while text_row_index_insert(change ix, \"Edge\", 3) {\n        return\n      }",
        ),
    ] {
        let path = write_fixture(name, &source.replace("INDEX_USE", expression));
        for output in exercise(&path) {
            assert!(
                !output.status.success() && output_text(&output).contains("error[H0810]"),
                "{name}: {}",
                output_text(&output)
            );
        }
    }
    let direct = write_fixture(
        "invoke_opaque_direct",
        &source.replace("INDEX_USE", "let value = ix()"),
    );
    let output = run(&["run", "--entry", "probe"], &direct);
    assert!(
        !output.status.success() && output_text(&output).contains("error[H0810]"),
        "{}",
        output_text(&output)
    );
}

#[test]
fn run_refusals_precede_stdout_and_the_pure_entry_contract() {
    let app = r#"type OutputError {
  code: Text
}
app scope_probe {
  uses:
    stdout.write
  starts with:
    probe
  task probe() -> Result Unit, OutputError {
    uses:
      stdout.write
    fails when:
      writing fails
    does:
      let written = try stdout_write("WO40_SENTINEL")
      change index = text_row_index_new()
      let inserted = text_row_index_insert(change index, "x", ROW)
      return written
  }
}
"#;
    let args = [
        "run",
        "--format",
        "json-failure-evidence",
        "--allow",
        "stdout.write",
    ];
    let valid = run(
        &args,
        &write_fixture("stdout_valid", &app.replace("ROW", "0")),
    );
    assert!(
        valid.status.success()
            && output_text(&valid).contains("[87,79,52,48,95,83,69,78,84,73,78,69,76]"),
        "{}",
        output_text(&valid)
    );
    let invalid = run(
        &args,
        &write_fixture("stdout_invalid", &app.replace("ROW", "-5")),
    );
    let result = output_text(&invalid);
    assert!(
        !invalid.status.success()
            && result.contains("H0642")
            && result.contains("\"program_output_bytes\":[]"),
        "{result}"
    );
    let while_call = app.replace(
        "let inserted = text_row_index_insert(change index, \"x\", ROW)",
        "while text_row_index_insert(change index, \"x\", 0) {\n        return written\n      }",
    );
    let invalid = run(&args, &write_fixture("while_stdout_invalid", &while_call));
    let result = output_text(&invalid);
    assert!(
        !invalid.status.success()
            && result.contains("H0810")
            && result.contains("\"program_output_bytes\":[]")
            && !result.contains("write_succeeded_v0"),
        "{result}"
    );

    let pure = r#"task probe() -> Bool {
  does:
    let before = needs_zero(9)
    change index = text_row_index_new()
    return text_row_index_insert(change index, "x", ROW)
}
task needs_zero(n: UInt) -> Bool {
  needs:
    n == 0
  does:
    return true
}
"#;
    let args = [
        "run",
        "--entry",
        "probe",
        "--format",
        "json-failure-evidence",
    ];
    let valid = run(
        &args,
        &write_fixture("contract_valid", &pure.replace("ROW", "0")),
    );
    assert!(
        !valid.status.success() && output_text(&valid).contains("H0702"),
        "{}",
        output_text(&valid)
    );
    let invalid = run(
        &args,
        &write_fixture("contract_invalid", &pure.replace("ROW", "-5")),
    );
    let result = output_text(&invalid);
    assert!(
        !invalid.status.success()
            && result.contains("H0642")
            && !result.contains("H0702")
            && result.contains("\"program_output_bytes\":[]"),
        "{result}"
    );
}
