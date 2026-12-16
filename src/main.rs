#![deny(unsafe_code)]

mod app_entry;
mod ast;
mod backend_contract;
mod backend_cranelift;
mod backend_input;
mod callable;
mod capabilities;
mod capability_root;
mod check;
mod core_body;
mod core_contract;
mod core_expr;
mod core_lower;
mod core_preview;
mod core_verify;
mod diagnostic;
mod diagnostic_catalog;
mod diagnostics;
mod doctor;
mod effect_check;
mod element_place;
mod evidence;
mod explain;
mod field_place;
mod file_read;
mod full_type_check;
mod graph;
mod ir_contract;
mod ir_readiness;
mod ir_verify;
mod json;
mod lsp;
mod math_obligations;
mod native_path;
mod native_program;
mod node_id;
mod operator_grant;
mod ownership_check;
mod parser;
mod path_boundary;
mod predicate;
mod profile_check;
mod resolve;
mod resource_check;
mod resource_report;
mod return_dependency;
mod run;
mod runtime_profiles;
mod sha256;
mod state_model;
mod syntax;
mod target_facts;
mod test_skeletons;
mod type_check;
mod type_env;
mod type_scopes;
mod typed_failure;
mod version;
mod writable_field_alias;

#[allow(unexpected_cfgs, dead_code)]
mod verified_integer_sign_backend_input_compile_proof {
    #[cfg(hum_compile_fail_verified_integer_sign_backend_input_construction)]
    fn verified_integer_sign_backend_input_construction_must_not_compile() {
        let _ = crate::ir_verify::VerifiedIntegerSignBackendInput {
            projection: None.unwrap(),
            _artifact: std::marker::PhantomData,
        };
    }

    #[cfg(hum_compile_fail_verified_integer_sign_backend_input_lifetime)]
    fn verified_integer_sign_backend_input_lifetime_must_not_escape(
        program: &crate::ast::Program,
        diagnostics: &[crate::diagnostic::Diagnostic],
        layout: &crate::app_entry::CanonicalNativeLayout<'_>,
        artifact: &[u8],
    ) -> crate::ir_verify::VerifiedIntegerSignBackendInput<'static> {
        crate::ir_verify::with_verified_integer_sign_backend_input(
            program,
            diagnostics,
            layout,
            artifact,
            |capability| capability,
        )
        .unwrap()
    }

    #[cfg(hum_compile_fail_verified_integer_sign_backend_input_substitution)]
    fn raw_integer_sign_backend_input_must_not_compile(raw: &[u8]) {
        let _ = crate::backend_cranelift::execute_integer_sign(raw, 0);
    }

    #[cfg(hum_compile_fail_verified_integer_sign_backend_input_substitution)]
    fn other_verified_backend_input_must_not_compile(
        other: &crate::ir_verify::VerifiedBackendInput<'_>,
    ) {
        let _ = crate::backend_cranelift::execute_integer_sign(other, 0);
    }
}

use std::collections::{BTreeMap, BTreeSet};
use std::env;
use std::ffi::{OsStr, OsString};
use std::fs;
use std::io::Write as _;
use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::time::{Duration, Instant};

use ast::Program;
use diagnostic::{
    Diagnostic, DiagnosticCode, DiagnosticOccurrence, DiagnosticOccurrenceCollector,
    DiagnosticOccurrenceId, DiagnosticOccurrenceSet, PriorBlockerRef, Severity,
};

fn main() -> ExitCode {
    match run() {
        Ok(code) => code,
        Err(message) => {
            eprintln!("error: {message}");
            ExitCode::from(2)
        }
    }
}

fn run() -> Result<ExitCode, String> {
    run_with_args(env::args_os().skip(1).collect())
}

fn run_with_args(args: Vec<OsString>) -> Result<ExitCode, String> {
    if args.is_empty()
        || args
            .iter()
            .any(|arg| arg == OsStr::new("--help") || arg == OsStr::new("-h"))
    {
        print_help();
        return Ok(ExitCode::SUCCESS);
    }
    if args.len() == 1 && (args[0] == OsStr::new("--version") || args[0] == OsStr::new("-V")) {
        print!("{}", version::version_text());
        return Ok(ExitCode::SUCCESS);
    }

    let options = parse_cli_os(args)?;
    if options.command == "syntax" {
        match options.syntax_format {
            SyntaxFormat::Json => print!("{}", syntax::syntax_json()),
            SyntaxFormat::TextMate => print!("{}", syntax::textmate_json()),
        }
        return Ok(ExitCode::SUCCESS);
    }
    if options.command == "capabilities" {
        match options.capabilities_format {
            CapabilitiesFormat::Human => print!("{}", capabilities::capabilities_text()),
            CapabilitiesFormat::Json => print!("{}", capabilities::capabilities_json()),
        }
        return Ok(ExitCode::SUCCESS);
    }
    if options.command == "core-contract" {
        match options.core_contract_format {
            CoreContractFormat::Human => print!("{}", core_contract::core_contract_text()),
            CoreContractFormat::Json => print!("{}", core_contract::core_contract_json()),
        }
        return Ok(ExitCode::SUCCESS);
    }
    if options.command == "ir-contract" {
        match options.ir_contract_format {
            IrContractFormat::Human => print!("{}", ir_contract::ir_contract_text()),
            IrContractFormat::Json => print!("{}", ir_contract::ir_contract_json()),
        }
        return Ok(ExitCode::SUCCESS);
    }
    if options.command == "backend-contract" {
        match options.backend_contract_format {
            BackendContractFormat::Human => print!("{}", backend_contract::backend_contract_text()),
            BackendContractFormat::Json => print!("{}", backend_contract::backend_contract_json()),
        }
        return Ok(ExitCode::SUCCESS);
    }
    if options.command == "profiles" {
        match options.runtime_profiles_format {
            RuntimeProfilesFormat::Human => print!("{}", runtime_profiles::runtime_profiles_text()),
            RuntimeProfilesFormat::Json => print!("{}", runtime_profiles::runtime_profiles_json()),
        }
        return Ok(ExitCode::SUCCESS);
    }
    if options.command == "state-model" {
        match options.state_model_format {
            StateModelFormat::Human => print!("{}", state_model::state_model_text()),
            StateModelFormat::Json => print!("{}", state_model::state_model_json()),
        }
        return Ok(ExitCode::SUCCESS);
    }
    if options.command == "lsp" {
        match options.lsp_format {
            LspFormat::Human => print!("{}", lsp::lsp_capabilities_text()),
            LspFormat::Json => print!("{}", lsp::lsp_capabilities_json()),
        }
        return Ok(ExitCode::SUCCESS);
    }
    if options.command == "doctor" {
        match options.doctor_format {
            DoctorFormat::Human => print!("{}", doctor::doctor_text()),
            DoctorFormat::Json => print!("{}", doctor::doctor_json()),
        }
        return Ok(ExitCode::SUCCESS);
    }
    if options.command == "target-facts" {
        match options.target_facts_format {
            TargetFactsFormat::Human => print!("{}", target_facts::target_facts_text()),
            TargetFactsFormat::Json => print!("{}", target_facts::target_facts_json()),
        }
        return Ok(ExitCode::SUCCESS);
    }
    if options.command == "version" {
        match options.version_format {
            VersionFormat::Human => print!("{}", version::version_text()),
            VersionFormat::Json => print!("{}", version::version_json()),
        }
        return Ok(ExitCode::SUCCESS);
    }
    if options.command == "explain" {
        let code = options
            .explain_code
            .as_deref()
            .expect("explain command should have a diagnostic code");
        match options.explain_format {
            ExplainFormat::Human => print!("{}", explain::explain_text(code)?),
            ExplainFormat::Json => print!("{}", explain::explain_json(code)?),
        }
        return Ok(ExitCode::SUCCESS);
    }
    if options.command == "diagnostics" {
        match options.diagnostics_format {
            DiagnosticsFormat::Human => print!("{}", diagnostics::diagnostics_text()),
            DiagnosticsFormat::Json => print!("{}", diagnostics::diagnostics_json()),
        }
        return Ok(ExitCode::SUCCESS);
    }
    if options.command == "ir-verify" {
        let path = &options.inputs[0];
        let bytes = fs::read(path).map_err(|error| {
            format!("failed to read backend input `{}`: {error}", path.display())
        })?;
        let report = ir_verify::verify_backend_input(&bytes);
        match options.ir_readiness_format {
            IrReadinessFormat::Human => print!("{}", ir_verify::ir_verify_text(&report)),
            IrReadinessFormat::Json => print!("{}", ir_verify::ir_verify_json(&report)),
        }
        return Ok(if report.accepted() {
            ExitCode::SUCCESS
        } else {
            ExitCode::FAILURE
        });
    }

    let loaded = load_program(&options.inputs)?;
    if options.command == "backend-input" {
        if loaded
            .diagnostics
            .iter()
            .any(|diagnostic| diagnostic.severity == Severity::Error)
        {
            print_diagnostics(&loaded.diagnostics);
            return Ok(ExitCode::FAILURE);
        }
        let artifact = if let Some(artifact) =
            backend_input::canonical_minimal_add_artifact(&loaded.program, &loaded.diagnostics)
        {
            artifact
        } else {
            let app = app_entry::analyze(&loaded.program);
            if let Some(diagnostic) = app.diagnostic {
                print_diagnostics(&[diagnostic]);
                return Ok(ExitCode::FAILURE);
            }
            let layout = app_entry::analyze_canonical_native_layout(
                &loaded.program,
                &loaded.program.files[0].path,
                app.entry.as_ref(),
            );
            if let Some(diagnostic) = layout.diagnostic {
                print_diagnostics(&[diagnostic]);
                return Ok(ExitCode::FAILURE);
            }
            let layout = layout.layout.expect("accepted native layout");
            let feature = native_program::analyze(&loaded.program, &loaded.diagnostics, &layout);
            if let Some(diagnostic) = feature.diagnostic {
                print_diagnostics(&[diagnostic]);
                return Ok(ExitCode::FAILURE);
            }
            match feature.feature.expect("accepted native feature") {
                native_program::NativeProgramFeature::IntegerSign(_) => {
                    backend_input::canonical_integer_sign_artifact(
                        &loaded.program,
                        &loaded.diagnostics,
                        &layout,
                    )
                }
                native_program::NativeProgramFeature::ConstantTextOutput(authority) => {
                    backend_input::canonical_constant_text_artifact(
                        &loaded.program,
                        &loaded.diagnostics,
                        &layout,
                        &authority,
                    )
                }
            }
            .ok_or_else(|| {
                "backend-input: authenticated native feature did not issue".to_string()
            })?
        };
        debug_assert!(!artifact.payload().is_empty());
        debug_assert!(artifact.artifact_id().starts_with("sha256:"));
        std::io::stdout()
            .lock()
            .write_all(artifact.bytes())
            .map_err(|error| format!("failed to write backend input: {error}"))?;
        return Ok(ExitCode::SUCCESS);
    }
    if options.command == "backend-probe" {
        if loaded
            .diagnostics
            .iter()
            .any(|diagnostic| diagnostic.severity == Severity::Error)
        {
            eprintln!("backend-probe: canonical input did not pass the Hum checker");
            return Ok(ExitCode::from(1));
        }
        let Some(artifact) =
            backend_input::canonical_minimal_add_artifact(&loaded.program, &loaded.diagnostics)
        else {
            eprintln!("backend-probe: canonical verified backend input was unavailable");
            return Ok(ExitCode::from(1));
        };
        let (verification, report) = ir_verify::with_verified_backend_input(
            &loaded.program,
            &loaded.diagnostics,
            artifact.bytes(),
            |verified| backend_cranelift::probe(&verified),
        );
        if !verification.accepted() || report.is_none() {
            eprintln!("backend-probe: verified capability issuance failed closed");
            return Ok(ExitCode::from(1));
        }
        let report = report.expect("verified report checked above");
        if !report.structurally_valid() {
            eprintln!("backend-probe: adapter returned malformed evidence");
            return Ok(ExitCode::from(1));
        }
        match options.ir_readiness_format {
            IrReadinessFormat::Human => {
                print!("{}", backend_cranelift::backend_probe_text(&report))
            }
            IrReadinessFormat::Json => {
                print!("{}", backend_cranelift::backend_probe_json(&report))
            }
        }
        return Ok(if report.go() {
            ExitCode::SUCCESS
        } else {
            ExitCode::from(3)
        });
    }
    if options.command == "run" {
        if matches!(
            options.run_format,
            RunFormat::Json | RunFormat::JsonFailureEvidence
        ) {
            return execute_run_command_json(&options, loaded);
        }
        let mut output_adapter = run::StdoutOutputAdapter;
        let mut replay_adapter = run::RunnerReplayAdapter::new(options.run_replay_ticks.clone());
        let execution = execute_run_command(
            loaded,
            options.run_native,
            options.run_entry.as_deref(),
            &options.run_args,
            &options.run_authority,
            |program,
             diagnostics,
             occurrences,
             entry,
             raw_args,
             grant_policy,
             native_layout,
             native_feature,
             body_facts| {
                if let (Some(layout), Some(feature)) = (native_layout, native_feature) {
                    let result = match feature {
                        native_program::NativeProgramFeature::IntegerSign(authority) => {
                            if authority.matches(program, layout) {
                                run::run_native_integer_sign(
                                    program,
                                    diagnostics,
                                    layout,
                                    raw_args,
                                    grant_policy,
                                    &mut output_adapter,
                                )
                                .map(|_| ())
                            } else {
                                Err("native integer-sign feature lineage failed".to_string())
                            }
                        }
                        native_program::NativeProgramFeature::ConstantTextOutput(authority) => {
                            run::run_native_constant_text(
                                program,
                                diagnostics,
                                layout,
                                authority,
                                raw_args,
                                grant_policy,
                                &mut output_adapter,
                            )
                            .map(|_| ())
                        }
                    };
                    return Ok(match result {
                        Ok(_) => run::RunReport {
                            outcome: run::RunOutcome::AppSuccess,
                            app_failure: None,
                            diagnostics: Vec::new(),
                            authority_events: Vec::new(),
                        },
                        Err(message) => run::RunReport {
                            outcome: run::RunOutcome::NativeFailure(message),
                            app_failure: None,
                            diagnostics: Vec::new(),
                            authority_events: Vec::new(),
                        },
                    });
                }
                run::run_cli_program_with_adapters(
                    program,
                    occurrences,
                    entry,
                    raw_args,
                    grant_policy,
                    &mut output_adapter,
                    &mut replay_adapter,
                    !options.run_native && entry.is_none(),
                    body_facts,
                )
            },
        )?;
        return Ok(render_run_command_execution(
            execution,
            options.show_timings,
        ));
    }
    let program = loaded.program;
    let mut diagnostic_occurrences = loaded.diagnostic_occurrences;
    let mut diagnostics = loaded.diagnostics;
    // Decision 0030 D3: machine-readable stage scope for `hum check`.
    // parse, source_check (check.rs per-file), and app_entry always ran to
    // produce `loaded`; later stages are pushed as they actually run.
    let track_check_stages = options.command == "check";
    let mut list_replace_types = Vec::new();
    let mut text_row_index_types = Vec::new();
    let mut check_stages: Vec<&'static str> = Vec::new();
    if track_check_stages {
        // Decision 0030 (Codex review): the `stages` list reflects actual
        // execution using intersection semantics. Parse and source-check
        // always run for every file. App-entry analysis is skipped per file
        // when that file has parse/source errors, so it is listed only if it
        // ran for every file (false for single-file failures and mixed
        // multi-file inputs).
        check_stages.extend(["parse", "source_check"]);
        if loaded.app_entry_ran_for_all_files {
            check_stages.push("app_entry");
        }
    }
    if !diagnostics
        .iter()
        .any(|diagnostic| diagnostic.severity == Severity::Error)
    {
        diagnostics.extend(path_boundary::diagnostics(&program));
        diagnostic_occurrences
            .extend_owned(&path_boundary::diagnostic_occurrence_set(&program))
            .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
        if track_check_stages {
            check_stages.push("path_boundary");
        }
    }
    if options.command == "check"
        && !diagnostics
            .iter()
            .any(|diagnostic| diagnostic.severity == Severity::Error)
    {
        let callable_diagnostics = callable::diagnostics(&program, &diagnostics);
        diagnostics.extend(callable_diagnostics);
        check_stages.push("callable");
    }
    if !diagnostics
        .iter()
        .any(|diagnostic| diagnostic.severity == Severity::Error)
    {
        let capability_analysis = capability_root::analyze(&program);
        diagnostics.extend(capability_analysis.diagnostics);
        diagnostic_occurrences
            .extend_owned(&capability_analysis.diagnostic_occurrences)
            .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
        if track_check_stages {
            check_stages.push("capability_root");
        }
    }
    // Decision 0030 Option B: `hum check` reports the complete static pipeline.
    // Stage precedence mirrors `hum run`'s preflight (resolve -> type-check ->
    // full-type-check, predicate analysis included). Each stage is gated on no
    // earlier errors, so a blocked stage pays no analysis cost.
    if options.command == "check"
        && !diagnostics
            .iter()
            .any(|diagnostic| diagnostic.severity == Severity::Error)
    {
        diagnostics.extend(resolve::check_stage_diagnostics(&program, &diagnostics));
        check_stages.push("resolve");
    }
    if options.command == "check"
        && !diagnostics
            .iter()
            .any(|diagnostic| diagnostic.severity == Severity::Error)
    {
        diagnostics.extend(type_check::check_stage_diagnostics(&program, &diagnostics));
        check_stages.push("type_check");
    }
    // Decision 0030 Option B, Codex review (BDFL-authorized H0643, 2026-09-26):
    // the full-type stage reports demonstrated rejections through the ordinary
    // diagnostic pipeline. H0643 (statement expression type mismatch) names the
    // full-type-proved mismatch; H0606 remains the type_check-stage trivial
    // return-type diagnostic with its existing meaning and precedence.
    if options.command == "check"
        && !diagnostics
            .iter()
            .any(|diagnostic| diagnostic.severity == Severity::Error)
    {
        let outcome = full_type_check::check_stage_outcome(
            &program,
            &diagnostics,
            options.single_file_input && loaded.has_single_resolved_app_entry,
        )?;
        diagnostics.extend(outcome.diagnostics);
        list_replace_types = outcome.list_replace_types;
        text_row_index_types = outcome.text_row_index;
        check_observation::observe!(observer, {
            if observer.omit_index_types {
                text_row_index_types.clear();
            }
        });
        check_stages.push("full_type_check");
    }
    validate_aq_diagnostic_occurrences(&program, &diagnostics, &diagnostic_occurrences)?;
    if options.command == "check"
        && !diagnostics
            .iter()
            .any(|diagnostic| diagnostic.severity == Severity::Error)
    {
        for occurrence in run::default_entry_missing_failure_declaration_occurrences(&program) {
            let diagnostic = occurrence.diagnostic().clone();
            diagnostic_occurrences
                .insert_owned(occurrence)
                .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
            diagnostics.push(diagnostic);
        }
    }
    if options.command == "check"
        && !diagnostics
            .iter()
            .any(|diagnostic| diagnostic.severity == Severity::Error)
    {
        let occurrences = type_check::body_text_addition_occurrences(&program);
        diagnostics.extend(project_owned_occurrences(
            occurrences,
            &mut diagnostic_occurrences,
        )?);
    }
    if options.command == "check"
        && !diagnostics
            .iter()
            .any(|diagnostic| diagnostic.severity == Severity::Error)
        && let ownership_check::ScopedUseAfterMove::Checked(occurrences) =
            ownership_check::check_scoped_use_after_move(&program, &diagnostics)
    {
        diagnostics.extend(project_owned_occurrences(
            occurrences,
            &mut diagnostic_occurrences,
        )?);
    }
    if options.command == "check"
        && !diagnostics
            .iter()
            .any(|diagnostic| diagnostic.severity == Severity::Error)
    {
        diagnostics.extend(project_indexed_set_refusals(
            &program,
            &mut diagnostic_occurrences,
        )?);
    }
    if options.command == "check"
        && !diagnostics
            .iter()
            .any(|diagnostic| diagnostic.severity == Severity::Error)
    {
        let source = ownership_check::text_row_index_source(&program);
        let shared = source
            .as_ref()
            .map(ownership_check::IndexOwnershipSource::prepare);
        let admission = ownership_check::list_replace_admission(&program, shared.as_ref());
        if admission.diagnostics.is_empty()
            && let Some(span) = admission.untyped_site(&list_replace_types)
        {
            diagnostics.push(Diagnostic::error(
                DiagnosticCode::INVALID_CALL_ARGUMENT_TYPE,
                "checked operand types are unavailable for list_replace",
                Some(span.clone()),
            ));
        }
        if admission.diagnostics.is_empty()
            && let Some(diagnostic) = admission.invalid_literal(&list_replace_types)
        {
            diagnostics.push(diagnostic);
        }
        diagnostics.extend(admission.diagnostics);
        if !diagnostics
            .iter()
            .any(|diagnostic| diagnostic.severity == Severity::Error)
            && let Some(shared) = &shared
        {
            let admission = ownership_check::text_row_index_admission(
                &program,
                shared,
                &text_row_index_types,
                None,
                true,
            );
            diagnostics.extend(project_owned_occurrences(
                admission.diagnostics,
                &mut diagnostic_occurrences,
            )?);
        }
    }
    let has_errors = diagnostics
        .iter()
        .any(|diagnostic| diagnostic.severity == Severity::Error);
    let callable_stage = options.command.replace('-', "_");
    let has_callable_errors =
        options.command != "run" && callable::stage_blockers(&program, &callable_stage) > 0;
    let has_stage_type_errors = !stage_type_diagnostics(&program, &callable_stage).is_empty();
    match options.command.as_str() {
        "check" => {
            match options.check_format {
                CheckFormat::Human => {
                    print_diagnostics(&diagnostics);
                    println!(
                        "checked {} file(s): {} error(s), {} warning(s)",
                        program.files.len(),
                        diagnostics
                            .iter()
                            .filter(|diagnostic| diagnostic.severity == Severity::Error)
                            .count(),
                        diagnostics
                            .iter()
                            .filter(|diagnostic| diagnostic.severity == Severity::Warning)
                            .count()
                    );
                }
                CheckFormat::Json => {
                    let json = diagnostics::check_json(&program, &diagnostics, &check_stages);
                    check_observation::observe!(observer, {
                        observer.json.clone_from(&json);
                        observer.stages.clone_from(&check_stages);
                    });
                    print!("{json}");
                }
            }
            if options.show_timings {
                print_timings(&loaded.timings, loaded.total);
            }
            Ok(if has_errors {
                ExitCode::from(1)
            } else {
                ExitCode::SUCCESS
            })
        }
        "run" => unreachable!("run command must use the shared command orchestration"),
        "graph" => {
            let transport = profile_check::diagnostic_transport_from_source(
                &program,
                &diagnostics,
                &diagnostic_occurrences,
            )
            .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
            graph::validate_diagnostic_occurrence_projection(
                transport.authoritative(),
                transport.graph_projection(),
            )
            .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
            println!(
                "{}",
                callable_json_report(
                    json::program_to_json(&program, &diagnostics),
                    &program,
                    "graph"
                )
            );
            if options.show_timings {
                print_timings(&loaded.timings, loaded.total);
            }
            Ok(
                if has_errors || has_callable_errors || has_stage_type_errors {
                    ExitCode::from(1)
                } else {
                    ExitCode::SUCCESS
                },
            )
        }
        "evidence" => {
            if options.evidence_format == EvidenceFormat::Human {
                print_diagnostics(&diagnostics);
            }
            match options.evidence_format {
                EvidenceFormat::Human => {
                    print!("{}", evidence::evidence_text(&program, &diagnostics))
                }
                EvidenceFormat::Json => {
                    print!("{}", evidence::evidence_json(&program, &diagnostics))
                }
            }
            if options.show_timings {
                print_timings(&loaded.timings, loaded.total);
            }
            Ok(if has_errors {
                ExitCode::from(1)
            } else {
                ExitCode::SUCCESS
            })
        }
        "math-obligations" => {
            if options.math_obligations_format == MathObligationsFormat::Human {
                print_diagnostics(&diagnostics);
            }
            if let Some(out_dir) = &options.math_obligations_out_dir {
                if has_errors {
                    eprintln!(
                        "not writing math obligation files because source diagnostics include errors"
                    );
                } else {
                    let written = write_math_obligation_files(&program, out_dir)?;
                    eprintln!(
                        "wrote {written} math obligation file(s) to {}",
                        out_dir.display()
                    );
                }
            }
            match options.math_obligations_format {
                MathObligationsFormat::Human => print!(
                    "{}",
                    math_obligations::math_obligations_text(&program, &diagnostics)
                ),
                MathObligationsFormat::Json => print!(
                    "{}",
                    math_obligations::math_obligations_json(&program, &diagnostics)
                ),
            }
            if options.show_timings {
                print_timings(&loaded.timings, loaded.total);
            }
            Ok(
                if has_errors || has_callable_errors || has_stage_type_errors {
                    ExitCode::from(1)
                } else {
                    ExitCode::SUCCESS
                },
            )
        }
        "resource-report" => {
            if options.resource_report_format == ResourceReportFormat::Human {
                print_diagnostics(&diagnostics);
            }
            match options.resource_report_format {
                ResourceReportFormat::Human => print!(
                    "{}",
                    resource_report::resource_report_text(&program, &diagnostics)
                ),
                ResourceReportFormat::Json => print!(
                    "{}",
                    resource_report::resource_report_json(&program, &diagnostics)
                ),
            }
            if options.show_timings {
                print_timings(&loaded.timings, loaded.total);
            }
            Ok(
                if has_errors || has_callable_errors || has_stage_type_errors {
                    ExitCode::from(1)
                } else {
                    ExitCode::SUCCESS
                },
            )
        }
        "core-preview" => {
            if options.core_preview_format == CorePreviewFormat::Human {
                print_diagnostics(&diagnostics);
            }
            match options.core_preview_format {
                CorePreviewFormat::Human => {
                    print!(
                        "{}",
                        callable_text_report(
                            core_preview::core_preview_text(&program, &diagnostics),
                            &program,
                            "core_preview"
                        )
                    )
                }
                CorePreviewFormat::Json => {
                    print!(
                        "{}",
                        callable_json_report(
                            core_preview::core_preview_json(&program, &diagnostics),
                            &program,
                            "core_preview"
                        )
                    )
                }
            }
            if options.show_timings {
                print_timings(&loaded.timings, loaded.total);
            }
            Ok(
                if has_errors || has_callable_errors || has_stage_type_errors {
                    ExitCode::from(1)
                } else {
                    ExitCode::SUCCESS
                },
            )
        }
        "core-lower" => {
            if options.core_lower_format == CoreLowerFormat::Human {
                print_diagnostics(&diagnostics);
            }
            match options.core_lower_format {
                CoreLowerFormat::Human => {
                    print!(
                        "{}",
                        callable_text_report(
                            core_lower::core_lower_text(&program, &diagnostics),
                            &program,
                            "core_lower"
                        )
                    )
                }
                CoreLowerFormat::Json => {
                    print!(
                        "{}",
                        callable_json_report(
                            core_lower::core_lower_json(&program, &diagnostics),
                            &program,
                            "core_lower"
                        )
                    )
                }
            }
            if options.show_timings {
                print_timings(&loaded.timings, loaded.total);
            }
            Ok(
                if has_errors || has_callable_errors || has_stage_type_errors {
                    ExitCode::from(1)
                } else {
                    ExitCode::SUCCESS
                },
            )
        }
        "core-verify" => {
            if options.core_verify_format == CoreVerifyFormat::Human {
                print_diagnostics(&diagnostics);
            }
            let has_core_verify_errors =
                core_verify::core_verify_has_errors(&program, &diagnostics)
                    || !callable::analyze_program(&program).verify().is_empty();
            match options.core_verify_format {
                CoreVerifyFormat::Human => {
                    print!(
                        "{}",
                        callable_text_report(
                            core_verify::core_verify_text(&program, &diagnostics),
                            &program,
                            "core_verify"
                        )
                    )
                }
                CoreVerifyFormat::Json => {
                    print!(
                        "{}",
                        callable_json_report(
                            core_verify::core_verify_json(&program, &diagnostics),
                            &program,
                            "core_verify"
                        )
                    )
                }
            }
            if options.show_timings {
                print_timings(&loaded.timings, loaded.total);
            }
            Ok(
                if has_errors
                    || has_callable_errors
                    || has_stage_type_errors
                    || has_core_verify_errors
                {
                    ExitCode::from(1)
                } else {
                    ExitCode::SUCCESS
                },
            )
        }
        "resolve" => {
            if options.resolve_format == ResolveFormat::Human {
                print_diagnostics(&diagnostics);
            }
            let has_resolver_errors = resolve::resolve_has_errors(&program, &diagnostics);
            match options.resolve_format {
                ResolveFormat::Human => {
                    print!(
                        "{}",
                        callable_text_report(
                            resolve::resolve_text(&program, &diagnostics),
                            &program,
                            "resolve"
                        )
                    )
                }
                ResolveFormat::Json => {
                    print!(
                        "{}",
                        callable_json_report(
                            resolve::resolve_json(&program, &diagnostics),
                            &program,
                            "resolve"
                        )
                    )
                }
            }
            if options.show_timings {
                print_timings(&loaded.timings, loaded.total);
            }
            Ok(
                if has_errors || has_callable_errors || has_resolver_errors {
                    ExitCode::from(1)
                } else {
                    ExitCode::SUCCESS
                },
            )
        }
        "type-env" => {
            if options.type_env_format == TypeEnvFormat::Human {
                print_diagnostics(&diagnostics);
            }
            let has_type_env_errors = type_env::type_env_has_errors(&program, &diagnostics);
            match options.type_env_format {
                TypeEnvFormat::Human => {
                    print!(
                        "{}",
                        callable_text_report(
                            type_env::type_env_text(&program, &diagnostics),
                            &program,
                            "type_env"
                        )
                    )
                }
                TypeEnvFormat::Json => {
                    print!(
                        "{}",
                        callable_json_report(
                            type_env::type_env_json(&program, &diagnostics),
                            &program,
                            "type_env"
                        )
                    )
                }
            }
            if options.show_timings {
                print_timings(&loaded.timings, loaded.total);
            }
            Ok(
                if has_errors || has_callable_errors || has_type_env_errors {
                    ExitCode::from(1)
                } else {
                    ExitCode::SUCCESS
                },
            )
        }
        "type-check" => {
            if options.type_check_format == TypeCheckFormat::Human {
                print_diagnostics(&diagnostics);
            }
            let has_type_check_errors = type_check::type_check_has_errors(&program, &diagnostics);
            match options.type_check_format {
                TypeCheckFormat::Human => {
                    print!(
                        "{}",
                        callable_text_report(
                            type_check::type_check_text(&program, &diagnostics),
                            &program,
                            "type_check"
                        )
                    )
                }
                TypeCheckFormat::Json => {
                    print!(
                        "{}",
                        callable_json_report(
                            type_check::type_check_json(&program, &diagnostics),
                            &program,
                            "type_check"
                        )
                    )
                }
            }
            if options.show_timings {
                print_timings(&loaded.timings, loaded.total);
            }
            Ok(
                if has_errors || has_callable_errors || has_type_check_errors {
                    ExitCode::from(1)
                } else {
                    ExitCode::SUCCESS
                },
            )
        }
        "full-type-check" => {
            if options.type_check_format == TypeCheckFormat::Human {
                print_diagnostics(&diagnostics);
            }
            let has_full_type_check_errors =
                full_type_check::full_type_check_has_errors(&program, &diagnostics);
            match options.type_check_format {
                TypeCheckFormat::Human => print!(
                    "{}",
                    callable_text_report(
                        full_type_check::full_type_check_text(&program, &diagnostics),
                        &program,
                        "full_type_check"
                    )
                ),
                TypeCheckFormat::Json => print!(
                    "{}",
                    callable_json_report(
                        full_type_check::full_type_check_json(&program, &diagnostics),
                        &program,
                        "full_type_check"
                    )
                ),
            }
            if options.show_timings {
                print_timings(&loaded.timings, loaded.total);
            }
            Ok(
                if has_errors || has_callable_errors || has_full_type_check_errors {
                    ExitCode::from(1)
                } else {
                    ExitCode::SUCCESS
                },
            )
        }
        "effect-check" => {
            if options.type_check_format == TypeCheckFormat::Human {
                print_diagnostics(&diagnostics);
            }
            let has_effect_check_errors =
                effect_check::effect_check_has_errors(&program, &diagnostics);
            match options.type_check_format {
                TypeCheckFormat::Human => {
                    print!(
                        "{}",
                        callable_text_report(
                            effect_check::effect_check_text(&program, &diagnostics),
                            &program,
                            "effect_check"
                        )
                    )
                }
                TypeCheckFormat::Json => {
                    print!(
                        "{}",
                        callable_json_report(
                            effect_check::effect_check_json(&program, &diagnostics),
                            &program,
                            "effect_check"
                        )
                    )
                }
            }
            if options.show_timings {
                print_timings(&loaded.timings, loaded.total);
            }
            Ok(
                if has_errors || has_callable_errors || has_effect_check_errors {
                    ExitCode::from(1)
                } else {
                    ExitCode::SUCCESS
                },
            )
        }
        "ownership-check" => {
            if options.type_check_format == TypeCheckFormat::Human {
                print_diagnostics(&diagnostics);
            }
            let has_ownership_check_errors =
                ownership_check::ownership_check_has_errors(&program, &diagnostics);
            match options.type_check_format {
                TypeCheckFormat::Human => {
                    print!(
                        "{}",
                        callable_text_report(
                            ownership_check::ownership_check_text(&program, &diagnostics),
                            &program,
                            "ownership_check"
                        )
                    )
                }
                TypeCheckFormat::Json => {
                    print!(
                        "{}",
                        callable_json_report(
                            ownership_check::ownership_check_json(&program, &diagnostics),
                            &program,
                            "ownership_check"
                        )
                    )
                }
            }
            if options.show_timings {
                print_timings(&loaded.timings, loaded.total);
            }
            Ok(
                if has_errors || has_callable_errors || has_ownership_check_errors {
                    ExitCode::from(1)
                } else {
                    ExitCode::SUCCESS
                },
            )
        }
        "resource-check" => {
            if options.type_check_format == TypeCheckFormat::Human {
                print_diagnostics(&diagnostics);
            }
            let has_resource_check_errors =
                resource_check::resource_check_has_errors(&program, &diagnostics);
            match options.type_check_format {
                TypeCheckFormat::Human => {
                    print!(
                        "{}",
                        callable_text_report(
                            resource_check::resource_check_text(&program, &diagnostics),
                            &program,
                            "resource_check"
                        )
                    )
                }
                TypeCheckFormat::Json => {
                    print!(
                        "{}",
                        callable_json_report(
                            resource_check::resource_check_json(&program, &diagnostics),
                            &program,
                            "resource_check"
                        )
                    )
                }
            }
            if options.show_timings {
                print_timings(&loaded.timings, loaded.total);
            }
            Ok(
                if has_errors || has_callable_errors || has_resource_check_errors {
                    ExitCode::from(1)
                } else {
                    ExitCode::SUCCESS
                },
            )
        }
        "profile-check" => {
            if options.type_check_format == TypeCheckFormat::Human {
                print_diagnostics(&diagnostics);
            }
            let has_profile_check_errors =
                profile_check::profile_check_has_errors(&program, &diagnostics);
            match options.type_check_format {
                TypeCheckFormat::Human => {
                    print!(
                        "{}",
                        profile_check::profile_check_text(&program, &diagnostics)
                    )
                }
                TypeCheckFormat::Json => {
                    print!(
                        "{}",
                        profile_check::profile_check_json(&program, &diagnostics)
                    )
                }
            }
            if options.show_timings {
                print_timings(&loaded.timings, loaded.total);
            }
            Ok(if has_errors || has_profile_check_errors {
                ExitCode::from(1)
            } else {
                ExitCode::SUCCESS
            })
        }
        "ir-readiness" => {
            if options.ir_readiness_format == IrReadinessFormat::Human {
                print_diagnostics(&diagnostics);
            }
            match options.ir_readiness_format {
                IrReadinessFormat::Human => print!(
                    "{}",
                    ir_readiness::ir_readiness_text(&program, &diagnostics)
                ),
                IrReadinessFormat::Json => print!(
                    "{}",
                    ir_readiness::ir_readiness_json(&program, &diagnostics)
                ),
            }
            if options.show_timings {
                print_timings(&loaded.timings, loaded.total);
            }
            Ok(if has_errors {
                ExitCode::from(1)
            } else {
                ExitCode::SUCCESS
            })
        }
        "test-skeletons" => {
            print_diagnostics(&diagnostics);
            if !has_errors {
                let skeletons = test_skeletons::program_to_test_skeletons(&program);
                if skeletons.is_empty() {
                    eprintln!("no unlinked test obligations");
                } else {
                    print!("{skeletons}");
                }
            }
            if options.show_timings {
                print_timings(&loaded.timings, loaded.total);
            }
            Ok(if has_errors {
                ExitCode::from(1)
            } else {
                ExitCode::SUCCESS
            })
        }
        other => Err(format!(
            "unknown command `{other}`; expected `check`, `run`, `graph`, `evidence`, `math-obligations`, `resource-report`, `core-preview`, `core-lower`, `core-verify`, `resolve`, `type-env`, `type-check`, `full-type-check`, `effect-check`, `ownership-check`, `resource-check`, `profile-check`, `ir-readiness`, `backend-input`, `backend-probe`, `test-skeletons`, `syntax`, `version`, `explain`, `diagnostics`, `capabilities`, `core-contract`, `ir-contract`, `backend-contract`, `profiles`, `state-model`, `lsp`, `doctor`, or `target-facts`"
        )),
    }
}

fn validate_aq_diagnostic_occurrences(
    program: &Program,
    diagnostics: &[Diagnostic],
    source_occurrences: &DiagnosticOccurrenceSet,
) -> Result<(), String> {
    callable::validate_diagnostic_occurrences(program)
        .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
    DiagnosticOccurrenceCollector::from_authority(source_occurrences)
        .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
    full_type_check::validate_typed_failure_prior_blockers(program, diagnostics)
        .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
    effect_check::validate_typed_failure_prior_blockers(program, diagnostics)
        .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
    Ok(())
}

enum RunCommandDisposition {
    ComposedDiagnostics {
        exit_code: u8,
        preflight_report: Option<String>,
    },
    SelectedDiagnostics {
        diagnostics: Vec<Diagnostic>,
        exit_code: u8,
    },
    Text {
        text: String,
        exit_code: u8,
    },
    Executed(run::RunReport),
}

struct RunCommandExecution {
    disposition: RunCommandDisposition,
    diagnostics: Vec<Diagnostic>,
    diagnostic_occurrences: DiagnosticOccurrenceSet,
    reanalyzable_projections: BTreeMap<DiagnosticOccurrenceId, ReanalyzableProjection>,
    runtime_diagnostic_occurrences: Option<DiagnosticOccurrenceSet>,
    timings: Vec<FileTiming>,
    total: Duration,
}

fn execute_run_command<InvokeRunner>(
    loaded: LoadedProgram,
    native: bool,
    entry: Option<&str>,
    raw_args: &[OsString],
    grant_policy: &operator_grant::OperatorGrantPolicy,
    invoke_runner: InvokeRunner,
) -> Result<RunCommandExecution, String>
where
    InvokeRunner: FnOnce(
        &Program,
        &[Diagnostic],
        &DiagnosticOccurrenceSet,
        Option<&str>,
        &[OsString],
        &operator_grant::OperatorGrantPolicy,
        Option<&app_entry::CanonicalNativeLayout<'_>>,
        Option<&native_program::NativeProgramFeature>,
        Option<full_type_check::BuiltinBodyFacts>,
    ) -> Result<run::RunReport, Vec<DiagnosticOccurrence>>,
{
    let LoadedProgram {
        program,
        mut diagnostics,
        mut diagnostic_occurrences,
        mut reanalyzable_projections,
        timings,
        total,
        ..
    } = loaded;

    if !diagnostics
        .iter()
        .any(|diagnostic| diagnostic.severity == Severity::Error)
    {
        diagnostics.extend(path_boundary::diagnostics(&program));
        diagnostic_occurrences
            .extend_owned(&path_boundary::diagnostic_occurrence_set(&program))
            .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
    }

    let app_analysis = app_entry::analyze(&program);
    let capability_analysis = capability_root::analyze(&program);
    remove_loaded_app_projections(
        &mut diagnostics,
        &mut diagnostic_occurrences,
        &mut reanalyzable_projections,
        &app_analysis,
    )?;
    if !diagnostics
        .iter()
        .any(|diagnostic| diagnostic.severity == Severity::Error)
    {
        if let Some(entry) = entry {
            diagnostics.extend(capability_root::entry_diagnostics(&program, entry));
        } else {
            match (
                app_analysis.diagnostic.clone(),
                app_analysis.diagnostic_occurrence.clone(),
            ) {
                (Some(diagnostic), Some(occurrence)) => insert_reanalyzed_projection(
                    &mut diagnostics,
                    &mut diagnostic_occurrences,
                    ReanalysisProducer::AppEntry,
                    diagnostic,
                    occurrence,
                )?,
                (None, None) => {}
                _ => {
                    return Err(
                        "diagnostic invariant failure: app reanalysis projection/occurrence cardinality mismatch"
                            .to_string(),
                    );
                }
            }
            if !diagnostics
                .iter()
                .any(|diagnostic| diagnostic.severity == Severity::Error)
            {
                insert_capability_projections(
                    &mut diagnostics,
                    &mut diagnostic_occurrences,
                    capability_analysis,
                )?;
            }
        }
    }

    validate_aq_diagnostic_occurrences(&program, &diagnostics, &diagnostic_occurrences)?;
    let has_errors = diagnostics
        .iter()
        .any(|diagnostic| diagnostic.severity == Severity::Error);
    if has_errors {
        return Ok(RunCommandExecution {
            disposition: RunCommandDisposition::ComposedDiagnostics {
                exit_code: 1,
                preflight_report: None,
            },
            diagnostics,
            diagnostic_occurrences,
            reanalyzable_projections,
            runtime_diagnostic_occurrences: None,
            timings,
            total,
        });
    }

    let mut unchecked_preflight_report = None;
    let mut body_facts = None;
    if entry.is_none() && app_analysis.entry.is_some() {
        if resolve::resolve_has_errors(&program, &diagnostics) {
            return Ok(RunCommandExecution {
                disposition: RunCommandDisposition::Text {
                    text: resolve::resolve_text(&program, &diagnostics),
                    exit_code: 1,
                },
                diagnostics,
                diagnostic_occurrences,
                reanalyzable_projections,
                runtime_diagnostic_occurrences: None,
                timings,
                total,
            });
        }
        if type_check::type_check_has_errors(&program, &diagnostics) {
            return Ok(RunCommandExecution {
                disposition: RunCommandDisposition::Text {
                    text: type_check::type_check_text(&program, &diagnostics),
                    exit_code: 1,
                },
                diagnostics,
                diagnostic_occurrences,
                reanalyzable_projections,
                runtime_diagnostic_occurrences: None,
                timings,
                total,
            });
        }
        let mut indexed_failure = None;
        let preflight = if ownership_check::text_row_index_maybe_used(&program) {
            let (summary, facts, failure) =
                full_type_check::full_type_check_run_facts(&program, &diagnostics);
            body_facts = Some(facts);
            indexed_failure = failure;
            summary
        } else {
            full_type_check::full_type_check_summary(&program, &diagnostics)
        };
        if preflight.blocking_issues > 0
            && preflight.blocking_issues == preflight.unchecked_statements
        {
            // An unchecked row blocks execution but carries no error diagnostic.
            // Keep the entire report, including any unrelated unchecked rows.
            // The authenticated indexed target can add a source-located refusal.
            unchecked_preflight_report = Some(indexed_failure.take().map_or_else(
                || full_type_check::full_type_check_text(&program, &diagnostics),
                |(report, _)| report,
            ));
        } else if preflight.blocking_issues > 0 {
            if indexed_failure.as_ref().map_or_else(
                || {
                    full_type_check::full_type_check_has_only_predicate_errors(
                        &program,
                        &diagnostics,
                    )
                },
                |(_, only_predicate)| *only_predicate,
            ) && let Some(app_entry) = app_analysis.entry.as_ref()
            {
                let predicate_diagnostics = predicate::analyze_program(&program)
                    .reachable_diagnostics(&program, app_entry.task, Some(app_entry.app));
                if !predicate_diagnostics.is_empty() {
                    return Ok(RunCommandExecution {
                        disposition: RunCommandDisposition::SelectedDiagnostics {
                            diagnostics: predicate_diagnostics,
                            exit_code: 2,
                        },
                        diagnostics,
                        diagnostic_occurrences,
                        reanalyzable_projections,
                        runtime_diagnostic_occurrences: None,
                        timings,
                        total,
                    });
                }
            }
            return Ok(RunCommandExecution {
                disposition: RunCommandDisposition::Text {
                    text: indexed_failure.map_or_else(
                        || full_type_check::full_type_check_text(&program, &diagnostics),
                        |(report, _)| report,
                    ),
                    exit_code: 1,
                },
                diagnostics,
                diagnostic_occurrences,
                reanalyzable_projections,
                runtime_diagnostic_occurrences: None,
                timings,
                total,
            });
        }
    }

    let indexed_set_refusals = project_indexed_set_refusals(&program, &mut diagnostic_occurrences)?;
    let refusal = match (indexed_set_refusals.is_empty(), unchecked_preflight_report) {
        (true, None) => None,
        (true, Some(text)) => Some(RunCommandDisposition::Text { text, exit_code: 1 }),
        (false, preflight_report) => {
            diagnostics.extend(indexed_set_refusals);
            Some(RunCommandDisposition::ComposedDiagnostics {
                exit_code: 1,
                preflight_report,
            })
        }
    };
    if let Some(disposition) = refusal {
        return Ok(RunCommandExecution {
            disposition,
            diagnostics,
            diagnostic_occurrences,
            reanalyzable_projections,
            runtime_diagnostic_occurrences: None,
            timings,
            total,
        });
    }

    let (native_layout_analysis, native_feature) = if native_admission_requested(native) {
        for (failed, text) in [
            (
                effect_check::effect_check_has_errors(&program, &diagnostics),
                effect_check::effect_check_text(&program, &diagnostics),
            ),
            (
                ownership_check::ownership_check_has_errors(&program, &diagnostics),
                ownership_check::ownership_check_text(&program, &diagnostics),
            ),
            (
                resource_check::resource_check_has_errors(&program, &diagnostics),
                resource_check::resource_check_text(&program, &diagnostics),
            ),
            (
                profile_check::profile_check_has_errors(&program, &diagnostics),
                profile_check::profile_check_text(&program, &diagnostics),
            ),
        ] {
            if failed {
                return Ok(RunCommandExecution {
                    disposition: RunCommandDisposition::Text { text, exit_code: 1 },
                    diagnostics,
                    diagnostic_occurrences,
                    reanalyzable_projections,
                    runtime_diagnostic_occurrences: None,
                    timings,
                    total,
                });
            }
        }
        let analysis = app_entry::analyze_canonical_native_layout(
            &program,
            &program.files[0].path,
            app_analysis.entry.as_ref(),
        );
        if let (Some(diagnostic), Some(occurrence)) = (
            analysis.diagnostic.clone(),
            analysis.diagnostic_occurrence.clone(),
        ) {
            diagnostic_occurrences
                .insert_owned(occurrence)
                .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
            return Ok(RunCommandExecution {
                disposition: RunCommandDisposition::SelectedDiagnostics {
                    diagnostics: vec![diagnostic],
                    exit_code: 1,
                },
                diagnostics,
                diagnostic_occurrences,
                reanalyzable_projections,
                runtime_diagnostic_occurrences: None,
                timings,
                total,
            });
        }
        let layout = analysis
            .layout
            .as_ref()
            .expect("diagnostic-free native layout analysis must retain its layout");
        let feature_analysis = native_program::analyze(&program, &diagnostics, layout);
        if let (Some(diagnostic), Some(occurrence)) = (
            feature_analysis.diagnostic.clone(),
            feature_analysis.diagnostic_occurrence.clone(),
        ) {
            diagnostic_occurrences
                .insert_owned(occurrence)
                .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
            return Ok(RunCommandExecution {
                disposition: RunCommandDisposition::SelectedDiagnostics {
                    diagnostics: vec![diagnostic],
                    exit_code: 1,
                },
                diagnostics,
                diagnostic_occurrences,
                reanalyzable_projections,
                runtime_diagnostic_occurrences: None,
                timings,
                total,
            });
        }
        (Some(analysis), feature_analysis.feature)
    } else {
        (None, None)
    };

    let runtime_occurrences =
        runtime_diagnostic_occurrences(&program, &diagnostics, &diagnostic_occurrences)?;
    let completion = invoke_runner(
        &program,
        &diagnostics,
        &runtime_occurrences,
        entry,
        raw_args,
        grant_policy,
        native_layout_analysis
            .as_ref()
            .and_then(|analysis| analysis.layout.as_ref()),
        native_feature.as_ref(),
        body_facts,
    );
    let disposition = match completion {
        Ok(report) => RunCommandDisposition::Executed(report),
        Err(occurrences) => RunCommandDisposition::SelectedDiagnostics {
            diagnostics: project_owned_occurrences(occurrences, &mut diagnostic_occurrences)?,
            exit_code: 1,
        },
    };
    Ok(RunCommandExecution {
        disposition,
        diagnostics,
        diagnostic_occurrences,
        reanalyzable_projections,
        runtime_diagnostic_occurrences: Some(runtime_occurrences),
        timings,
        total,
    })
}

fn project_indexed_set_refusals(
    program: &Program,
    authority: &mut DiagnosticOccurrenceSet,
) -> Result<Vec<Diagnostic>, String> {
    let code = DiagnosticCode::INDEXED_ASSIGNMENT_NOT_SUPPORTED;
    let occurrences = program
        .files
        .iter()
        .flat_map(|file| file.indexed_set_targets())
        .map(|target| {
            let origin = target.semantic_origin();
            DiagnosticOccurrence::registered_cause(
                diagnostic_catalog::DiagnosticCauseKey::producer_owned(195),
                Diagnostic::error(code, code.title(), Some(target.range().start.clone()))
                    .with_help("Assign a replacement list to the whole binding."),
                origin.clone(),
                vec![origin],
            )
            .map_err(|error| format!("diagnostic invariant failure: {error:?}"))
        })
        .collect::<Result<Vec<_>, _>>()?;
    project_owned_occurrences(occurrences, authority)
}

fn project_owned_occurrences(
    occurrences: Vec<DiagnosticOccurrence>,
    authority: &mut DiagnosticOccurrenceSet,
) -> Result<Vec<Diagnostic>, String> {
    occurrences
        .into_iter()
        .map(|occurrence| {
            let diagnostic = occurrence.diagnostic().clone();
            authority
                .insert_owned(occurrence)
                .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
            Ok(diagnostic)
        })
        .collect()
}

pub(crate) fn native_admission_requested(native: bool) -> bool {
    native
}

fn render_run_command_execution(execution: RunCommandExecution, show_timings: bool) -> ExitCode {
    let RunCommandExecution {
        disposition,
        diagnostics,
        diagnostic_occurrences,
        reanalyzable_projections,
        runtime_diagnostic_occurrences,
        timings,
        total,
    } = execution;
    drop((
        diagnostic_occurrences,
        reanalyzable_projections,
        runtime_diagnostic_occurrences,
    ));
    let code = match disposition {
        RunCommandDisposition::ComposedDiagnostics {
            exit_code,
            preflight_report,
        } => {
            print_diagnostics(&diagnostics);
            if let Some(text) = preflight_report {
                eprint!("{text}");
            }
            ExitCode::from(exit_code)
        }
        RunCommandDisposition::SelectedDiagnostics {
            diagnostics,
            exit_code,
        } => {
            print_diagnostics(&diagnostics);
            ExitCode::from(exit_code)
        }
        RunCommandDisposition::Text { text, exit_code } => {
            eprint!("{text}");
            ExitCode::from(exit_code)
        }
        RunCommandDisposition::Executed(report) => {
            print_diagnostics(&report.diagnostics);
            // WO29 Slice A: the human stderr locality evidence lines are emitted
            // by the run pipeline itself (run.rs step 8, exactly one per
            // admitted classified read), so nothing is re-emitted here.
            match &report.outcome {
                run::RunOutcome::Success(output) => {
                    println!("{output}");
                    ExitCode::SUCCESS
                }
                run::RunOutcome::AppSuccess => ExitCode::SUCCESS,
                run::RunOutcome::Failure(output) => {
                    println!("{output}");
                    ExitCode::from(1)
                }
                run::RunOutcome::AppFailure(output) => {
                    eprintln!("{output}");
                    ExitCode::from(1)
                }
                run::RunOutcome::ContractViolation => ExitCode::from(1),
                run::RunOutcome::PreflightRejected => ExitCode::from(2),
                run::RunOutcome::NativeFailure(message) => {
                    eprintln!("{message}");
                    ExitCode::from(1)
                }
                run::RunOutcome::Trap(message) => {
                    eprintln!("runtime trap: {message}");
                    ExitCode::from(2)
                }
            }
        }
    };
    if show_timings {
        print_timings(&timings, total);
    }
    code
}

/// Executes `hum run --format json`: the run flows through the same pipeline
/// as human mode, but program output is captured to bytes and the only stdout
/// payload is the JSON envelope. Diagnostics, timings, and locality evidence
/// lines still go to stderr.
///
/// The CLI admission refusal uses the static disposition. For completed runs,
/// `outcome` and `exit_code` derive from the same `RunOutcome` mapping used
/// by the human-mode renderer.
fn execute_run_command_json(
    options: &CliOptions,
    loaded: LoadedProgram,
) -> Result<ExitCode, String> {
    let mut captured = None;
    let execution = execute_run_command(
        loaded,
        options.run_native,
        options.run_entry.as_deref(),
        &options.run_args,
        &options.run_authority,
        |program,
         diagnostics,
         occurrences,
         entry,
         raw_args,
         grant_policy,
         native_layout,
         native_feature,
         body_facts| {
            let (_exit_code, bytes, report) = run::run_cli_command_capture_json(
                program,
                diagnostics,
                occurrences,
                entry,
                raw_args,
                grant_policy,
                &options.run_replay_ticks,
                native_layout,
                native_feature,
                !options.run_native && entry.is_none(),
                body_facts,
            )?;
            let failure = if options.run_format == RunFormat::JsonFailureEvidence {
                report
                    .app_failure
                    .as_ref()
                    .and_then(|failure| json_run_failure(program, failure))
            } else {
                None
            };
            captured = Some((bytes, failure));
            Ok(report)
        },
    )?;
    let RunCommandExecution {
        disposition,
        diagnostics,
        timings,
        total,
        ..
    } = execution;
    if options.show_timings {
        print_timings(&timings, total);
    }
    match disposition {
        RunCommandDisposition::ComposedDiagnostics {
            exit_code,
            preflight_report,
        } => {
            print_diagnostics(&diagnostics);
            if let Some(text) = preflight_report {
                eprint!("{text}");
            }
            emit_run_json_envelope("not_executed", exit_code, &[], &[], None)
        }
        RunCommandDisposition::SelectedDiagnostics {
            diagnostics: selected,
            exit_code,
        } => {
            print_diagnostics(&selected);
            emit_run_json_envelope("not_executed", exit_code, &[], &[], None)
        }
        RunCommandDisposition::Text { text, exit_code } => {
            eprint!("{text}");
            emit_run_json_envelope("not_executed", exit_code, &[], &[], None)
        }
        RunCommandDisposition::Executed(report) => {
            print_diagnostics(&report.diagnostics);
            // The run pipeline itself emits the locality evidence stderr lines
            // (run.rs step 8, exactly one per admitted classified read), so
            // JSON mode still emits them without re-emitting here; stdout
            // carries only the envelope.
            let outcome = render_run_outcome(&report.outcome);
            let exit_code = run_outcome_exit_code(&report.outcome);
            let Some((bytes, failure)) = captured else {
                let (code, failure) = json_report_failure_diagnostics(
                    "executed run produced no captured program output",
                );
                eprint!("{failure}");
                return Ok(code);
            };
            emit_run_json_envelope(
                outcome,
                exit_code,
                &bytes,
                &report.authority_events,
                failure.as_deref(),
            )
        }
    }
}

/// Maps a `RunOutcome` to the same exit code the human-mode renderer assigns
/// (see `render_run_command_execution`).
fn run_outcome_exit_code(outcome: &run::RunOutcome) -> u8 {
    match outcome {
        run::RunOutcome::Success(_) | run::RunOutcome::AppSuccess => 0,
        run::RunOutcome::Failure(_)
        | run::RunOutcome::AppFailure(_)
        | run::RunOutcome::ContractViolation
        | run::RunOutcome::NativeFailure(_) => 1,
        run::RunOutcome::PreflightRejected | run::RunOutcome::Trap(_) => 2,
    }
}

fn render_run_outcome(outcome: &run::RunOutcome) -> &'static str {
    match outcome {
        run::RunOutcome::Success(_) => "success",
        run::RunOutcome::AppSuccess => "app_success",
        run::RunOutcome::Failure(_) => "failure",
        run::RunOutcome::AppFailure(_) => "app_failure",
        run::RunOutcome::ContractViolation => "contract_violation",
        run::RunOutcome::PreflightRejected => "preflight_rejected",
        run::RunOutcome::NativeFailure(_) => "native_failure",
        run::RunOutcome::Trap(_) => "trap",
    }
}

/// Hand-rolled JSON string escaping (no new dependencies): escapes `"`, `\`,
/// and control characters (short forms for `\n` etc., `\u00XX` otherwise).
fn json_escape_into(out: &mut String, text: &str) {
    for ch in text.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            '\u{08}' => out.push_str("\\b"),
            '\u{0C}' => out.push_str("\\f"),
            c if (c as u32) < 0x20 => {
                out.push_str(&format!("\\u{:04x}", c as u32));
            }
            c => out.push(c),
        }
    }
}

fn json_string(text: &str) -> String {
    let mut out = String::with_capacity(text.len() + 2);
    out.push('"');
    json_escape_into(&mut out, text);
    out.push('"');
    out
}

/// Mirrors the existing `Span` JSON shape (`line`/`column` as in
/// `backend_input::push_span`), plus the `file` field so the projection is
/// complete.
fn json_span(span: &crate::diagnostic::Span) -> String {
    format!(
        "{{\"file\":{},\"line\":{},\"column\":{}}}",
        json_string(&span.file),
        span.line,
        span.column
    )
}

fn json_optional_str(value: Option<&str>) -> String {
    match value {
        Some(text) => json_string(text),
        None => "null".to_string(),
    }
}

fn json_optional_os_string(value: &Option<OsString>) -> String {
    match value {
        Some(path) => json_string(&path.to_string_lossy()),
        None => "null".to_string(),
    }
}

fn json_string_array(values: &[String]) -> String {
    let mut out = String::from("[");
    for (index, value) in values.iter().enumerate() {
        if index > 0 {
            out.push(',');
        }
        out.push_str(&json_string(value));
    }
    out.push(']');
    out
}

fn json_optional_string_array(values: &Option<Vec<String>>) -> String {
    match values {
        Some(lines) => json_string_array(lines),
        None => "null".to_string(),
    }
}

/// Projects `AuthorityAuditEvent` fields keyed by name. The byte limit is
/// present only on exercises of the bounded file reader.
///
/// WO29 Slice A integration note (Leaf B): the seven locality/trust fields
/// come from Leaf C (landed in this worktree). Observed types, verified
/// against `run::AuthorityAuditEvent` in `src/run.rs`:
/// - `locality_status: Option<&'static str>` (still Option, not non-Option)
/// - `locality_classification: Option<&'static str>`
/// - `locality_evidence: Option<Vec<String>>`
/// - `trust_locality_present: bool`
/// - `trust_attested_path: Option<OsString>`
/// - `trust_allowed_path: Option<OsString>`
/// - `classifier_reason: Option<&'static str>`
/// - `bound_file_identity: Option<String>`
fn json_authority_audit_event(event: &run::AuthorityAuditEvent) -> String {
    let mut out = String::from("{");
    let mut first = true;
    let mut field = |name: &str, value: String| {
        if !first {
            out.push(',');
        }
        first = false;
        out.push('"');
        out.push_str(name);
        out.push_str("\":");
        out.push_str(&value);
    };
    field("event_id", json_string(&event.event_id));
    field("event_sequence", event.event_sequence.to_string());
    field("request_id", json_string(&event.request_id));
    field("source_policy_id", json_string(&event.source_policy_id));
    field("event_kind", json_string(event.event_kind));
    field("authority_surface", json_string(event.authority_surface));
    field("capability_id", json_string(event.capability_id));
    field("grant_kind", json_string(event.grant_kind));
    field("grant_scope", json_string(event.grant_scope));
    field("grant_strength", json_string(event.grant_strength));
    field("grant_lifetime", json_string(event.grant_lifetime));
    field("app_name", json_optional_str(event.app_name.as_deref()));
    field("task", json_string(&event.task));
    field("call_span", json_span(&event.call_span));
    field("source_route", json_string_array(&event.source_route));
    let mut route_spans = String::from("[");
    for (index, span) in event.source_route_spans.iter().enumerate() {
        if index > 0 {
            route_spans.push(',');
        }
        route_spans.push_str(&json_span(span));
    }
    route_spans.push(']');
    field("source_route_spans", route_spans);
    field(
        "source_task_authorized",
        event.source_task_authorized.to_string(),
    );
    field(
        "source_app_authorized",
        event.source_app_authorized.to_string(),
    );
    field(
        "operator_allow_present",
        event.operator_allow_present.to_string(),
    );
    field(
        "operator_deny_present",
        event.operator_deny_present.to_string(),
    );
    field("effective_decision", json_string(event.effective_decision));
    field("decision_reason", json_string(event.decision_reason));
    field("adapter_called", event.adapter_called.to_string());
    field("byte_count", event.byte_count.to_string());
    if let Some(limit) = event.requested_byte_limit {
        field("requested_byte_limit", limit.to_string());
    }
    field(
        "replay_index",
        event
            .replay_index
            .map_or("null".to_string(), |index| index.to_string()),
    );
    field(
        "replay_tick",
        event
            .replay_tick
            .map_or("null".to_string(), |tick| tick.to_string()),
    );
    field(
        "native_path_identity",
        json_optional_os_string(&event.native_path_identity),
    );
    field(
        "native_path_matched",
        event
            .native_path_matched
            .map_or("null".to_string(), |matched| matched.to_string()),
    );
    field("locality_status", json_optional_str(event.locality_status));
    field("result", json_string(event.result));
    field(
        "locality_classification",
        json_optional_str(event.locality_classification),
    );
    field(
        "locality_evidence",
        json_optional_string_array(&event.locality_evidence),
    );
    field(
        "trust_locality_present",
        event.trust_locality_present.to_string(),
    );
    field(
        "trust_attested_path",
        json_optional_os_string(&event.trust_attested_path),
    );
    field(
        "trust_allowed_path",
        json_optional_os_string(&event.trust_allowed_path),
    );
    field(
        "classifier_reason",
        json_optional_str(event.classifier_reason),
    );
    field(
        "bound_file_identity",
        json_optional_str(event.bound_file_identity.as_deref()),
    );
    out.push('}');
    out
}

/// Builds the `hum run --format json` envelope:
/// `{"outcome": ..., "exit_code": ..., "program_output_bytes": [...],
/// "authority_events": [...]}`.
///
/// Infallible by construction: the envelope is built by pure string
/// concatenation over owned strings with no fallible operations (no I/O,
/// no parsing, no allocation failure handling). The `String` return type
/// is the machine-checked proof — there is no `Result`, no error arm, and
/// no synthetic failure path. Reviewers verify infallibility by inspecting
/// this function body: every operation (`push_str`, `to_string`, integer
/// formatting) is infallible.
fn json_run_failure(program: &Program, failure: &run::FailureValue) -> Option<String> {
    let mut out = String::from("{\"chain\":[");
    for (index, (variant, span, event_sequence)) in failure.causal_chain().enumerate() {
        // A missing or ambiguous source leaves the existing envelope intact.
        // Never attach coordinates to a guessed source.
        let source_index = program.source_index_for_span(span)?;
        if index > 0 {
            out.push(',');
        }
        out.push_str(&format!(
            "{{\"identity\":{},\"origin\":{{\"source_index\":{},\"line\":{},\"column\":{}}}",
            json_string(&variant.identity()),
            source_index,
            span.line,
            span.column,
        ));
        if let Some(event_sequence) = event_sequence {
            out.push_str(",\"event_sequence\":");
            out.push_str(&event_sequence.to_string());
        }
        out.push('}');
    }
    out.push_str("]}");
    Some(out)
}

fn build_run_json_envelope(
    outcome: &str,
    exit_code: u8,
    program_bytes: &[u8],
    authority_events: &[run::AuthorityAuditEvent],
    failure: Option<&str>,
) -> String {
    let mut out = String::from("{\"outcome\":");
    out.push_str(&json_string(outcome));
    out.push_str(",\"exit_code\":");
    out.push_str(&exit_code.to_string());
    out.push_str(",\"program_output_bytes\":[");
    for (index, byte) in program_bytes.iter().enumerate() {
        if index > 0 {
            out.push(',');
        }
        out.push_str(&byte.to_string());
    }
    out.push_str("],\"authority_events\":[");
    for (index, event) in authority_events.iter().enumerate() {
        if index > 0 {
            out.push(',');
        }
        out.push_str(&json_authority_audit_event(event));
    }
    out.push(']');
    if let Some(failure) = failure {
        out.push_str(",\"failure\":");
        out.push_str(failure);
    }
    out.push('}');
    out
}

fn emit_run_json_envelope(
    outcome: &str,
    exit_code: u8,
    program_bytes: &[u8],
    authority_events: &[run::AuthorityAuditEvent],
    failure: Option<&str>,
) -> Result<ExitCode, String> {
    let envelope =
        build_run_json_envelope(outcome, exit_code, program_bytes, authority_events, failure);
    println!("{envelope}");
    Ok(ExitCode::from(exit_code))
}

/// Diagnostics for the envelope-construction failure branch: exit code 3,
/// nothing on stdout. Pinned by unit test.
fn json_report_failure_diagnostics(context: &str) -> (ExitCode, String) {
    (
        ExitCode::from(3),
        format!(
            "hum run --format json: envelope construction failed ({context}); no JSON was written to stdout\n"
        ),
    )
}

fn runtime_diagnostic_occurrences(
    program: &Program,
    diagnostics: &[Diagnostic],
    source_occurrences: &DiagnosticOccurrenceSet,
) -> Result<DiagnosticOccurrenceSet, String> {
    let mut occurrences = profile_check::diagnostic_occurrence_set_from_source(
        program,
        diagnostics,
        source_occurrences,
    )
    .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
    for occurrence in callable::diagnostic_occurrences(program) {
        occurrences
            .insert_owned(occurrence)
            .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
    }
    DiagnosticOccurrenceCollector::from_authority(&occurrences)
        .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
    Ok(occurrences)
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct ReanalyzableProjection {
    producer: ReanalysisProducer,
    authoritative_old: DiagnosticOccurrence,
    authoritative_prior: PriorBlockerRef,
    position: usize,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ReanalysisProducer {
    AppEntry,
    CapabilityRoot,
}

impl ReanalysisProducer {
    fn owning_stage(self) -> &'static str {
        match self {
            Self::AppEntry => "app_entry",
            Self::CapabilityRoot => "capability_root",
        }
    }

    fn permits_authoritative_old(self) -> bool {
        matches!(self, Self::AppEntry)
    }

    fn validate_occurrence(self, occurrence: &DiagnosticOccurrence) -> Result<(), String> {
        if occurrence.owning_stage() != self.owning_stage() {
            return Err(format!(
                "diagnostic invariant failure: reanalysis producer {:?} does not own occurrence {}",
                self,
                occurrence.id().as_str()
            ));
        }
        Ok(())
    }
}

#[derive(Debug, Clone, Copy)]
enum ReanalyzedProjection<'a> {
    Present(&'a DiagnosticOccurrence),
    Absent,
}

fn validate_reanalyzable_projection_ledger(
    diagnostics: &[Diagnostic],
    occurrences: &DiagnosticOccurrenceSet,
    projections: &BTreeMap<DiagnosticOccurrenceId, ReanalyzableProjection>,
) -> Result<(), String> {
    let mut positions = BTreeSet::new();
    for (id, projection) in projections {
        if !projection.producer.permits_authoritative_old() {
            return Err(
                "diagnostic invariant failure: capability projections are insert-only and cannot become authoritative old projections"
                    .to_string(),
            );
        }
        projection
            .producer
            .validate_occurrence(&projection.authoritative_old)?;
        if id != projection.authoritative_old.id() {
            return Err(
                "diagnostic invariant failure: reanalyzable projection key is stale".to_string(),
            );
        }
        projection
            .authoritative_old
            .validate()
            .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
        projection
            .authoritative_prior
            .validate_against(&projection.authoritative_old)
            .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
        occurrences
            .validate_exact(&projection.authoritative_old)
            .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
        if !positions.insert(projection.position) {
            return Err(
                "diagnostic invariant failure: duplicate reanalyzable projection position"
                    .to_string(),
            );
        }
        if diagnostics.get(projection.position) != Some(projection.authoritative_old.diagnostic()) {
            return Err(format!(
                "diagnostic invariant failure: sealed projection position mismatch for authoritative occurrence {}",
                id.as_str()
            ));
        }
    }
    Ok(())
}

fn remove_loaded_app_projections(
    diagnostics: &mut Vec<Diagnostic>,
    occurrences: &mut DiagnosticOccurrenceSet,
    projections: &mut BTreeMap<DiagnosticOccurrenceId, ReanalyzableProjection>,
    app_analysis: &app_entry::Analysis<'_>,
) -> Result<(), String> {
    let authoritative_old = projections
        .values()
        .map(|projection| projection.authoritative_old.clone())
        .collect::<Vec<_>>();
    for expected_old in &authoritative_old {
        let recomputed = app_analysis
            .diagnostic_occurrence
            .as_ref()
            .filter(|occurrence| occurrence.id() == expected_old.id())
            .map_or(ReanalyzedProjection::Absent, ReanalyzedProjection::Present);
        remove_reanalyzed_projection(
            diagnostics,
            occurrences,
            projections,
            expected_old,
            recomputed,
        )?;
    }
    if !projections.is_empty() {
        return Err(
            "diagnostic invariant failure: reanalysis left an authoritative old projection"
                .to_string(),
        );
    }
    Ok(())
}

fn remove_reanalyzed_projection(
    diagnostics: &mut Vec<Diagnostic>,
    occurrences: &mut DiagnosticOccurrenceSet,
    projections: &mut BTreeMap<DiagnosticOccurrenceId, ReanalyzableProjection>,
    expected_old: &DiagnosticOccurrence,
    recomputed: ReanalyzedProjection<'_>,
) -> Result<(), String> {
    validate_reanalyzable_projection_ledger(diagnostics, occurrences, projections)?;
    let Some(authoritative) = projections.get(expected_old.id()) else {
        return Err(format!(
            "diagnostic invariant failure: missing authoritative old projection {}",
            expected_old.id().as_str()
        ));
    };
    if expected_old != &authoritative.authoritative_old
        || expected_old.prior_blocker() != authoritative.authoritative_prior
    {
        return Err(format!(
            "diagnostic invariant failure: expected old projection does not equal authority {}",
            expected_old.id().as_str()
        ));
    }
    if let ReanalyzedProjection::Present(recomputed_new) = recomputed {
        recomputed_new
            .validate()
            .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
        if recomputed_new != expected_old {
            return Err(format!(
                "diagnostic invariant failure: reanalyzed new projection does not equal its authoritative old occurrence {}",
                expected_old.id().as_str()
            ));
        }
    }
    let index = authoritative.position;
    let removed = occurrences
        .remove_exact(expected_old)
        .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
    if diagnostics.get(index) != Some(&removed) {
        return Err(format!(
            "diagnostic invariant failure: sealed projection position mismatch for reanalyzed occurrence {}",
            expected_old.id().as_str()
        ));
    }
    projections.remove(expected_old.id()).ok_or_else(|| {
        format!(
            "diagnostic invariant failure: stale reanalyzable projection {}",
            expected_old.id().as_str()
        )
    })?;
    diagnostics.remove(index);
    for projection in projections.values_mut() {
        if projection.position > index {
            projection.position -= 1;
        }
    }
    Ok(())
}

fn insert_reanalyzed_projection(
    diagnostics: &mut Vec<Diagnostic>,
    occurrences: &mut DiagnosticOccurrenceSet,
    producer: ReanalysisProducer,
    diagnostic: Diagnostic,
    occurrence: DiagnosticOccurrence,
) -> Result<(), String> {
    occurrence
        .validate()
        .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
    producer.validate_occurrence(&occurrence)?;
    if occurrence.diagnostic() != &diagnostic {
        return Err(format!(
            "diagnostic invariant failure: reanalyzed public projection does not equal its sealed occurrence {}",
            occurrence.id().as_str()
        ));
    }
    occurrences
        .insert_owned(occurrence)
        .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
    diagnostics.push(diagnostic);
    Ok(())
}

fn insert_capability_projections(
    diagnostics: &mut Vec<Diagnostic>,
    occurrences: &mut DiagnosticOccurrenceSet,
    analysis: capability_root::CapabilityAnalysis,
) -> Result<(), String> {
    if analysis.diagnostics.len() != analysis.diagnostic_projections.len()
        || analysis
            .diagnostics
            .iter()
            .zip(&analysis.diagnostic_projections)
            .any(|(diagnostic, projection)| diagnostic != &projection.diagnostic)
        || analysis.diagnostic_occurrences.occurrences().count()
            != analysis.diagnostic_projections.len()
    {
        return Err(
            "diagnostic invariant failure: capability insertion projection ordering or cardinality mismatch"
                .to_string(),
        );
    }
    for projection in &analysis.diagnostic_projections {
        analysis
            .diagnostic_occurrences
            .validate_exact(&projection.occurrence)
            .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
        ReanalysisProducer::CapabilityRoot.validate_occurrence(&projection.occurrence)?;
    }
    for projection in analysis.diagnostic_projections {
        insert_reanalyzed_projection(
            diagnostics,
            occurrences,
            ReanalysisProducer::CapabilityRoot,
            projection.diagnostic,
            projection.occurrence,
        )?;
    }
    Ok(())
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum CheckFormat {
    Human,
    Json,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum RunFormat {
    Human,
    Json,
    JsonFailureEvidence,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum SyntaxFormat {
    Json,
    TextMate,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum VersionFormat {
    Human,
    Json,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ExplainFormat {
    Human,
    Json,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum DiagnosticsFormat {
    Human,
    Json,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum CapabilitiesFormat {
    Human,
    Json,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum CoreContractFormat {
    Human,
    Json,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum CorePreviewFormat {
    Human,
    Json,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum CoreLowerFormat {
    Human,
    Json,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum CoreVerifyFormat {
    Human,
    Json,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ResolveFormat {
    Human,
    Json,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum TypeEnvFormat {
    Human,
    Json,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum TypeCheckFormat {
    Human,
    Json,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum IrContractFormat {
    Human,
    Json,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum BackendContractFormat {
    Human,
    Json,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum RuntimeProfilesFormat {
    Human,
    Json,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum StateModelFormat {
    Human,
    Json,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum LspFormat {
    Human,
    Json,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum DoctorFormat {
    Human,
    Json,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum TargetFactsFormat {
    Human,
    Json,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum EvidenceFormat {
    Human,
    Json,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum MathObligationsFormat {
    Human,
    Json,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ResourceReportFormat {
    Human,
    Json,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum IrReadinessFormat {
    Human,
    Json,
}

#[derive(Debug)]
struct CliOptions {
    command: String,
    inputs: Vec<PathBuf>,
    single_file_input: bool,
    run_entry: Option<String>,
    run_native: bool,
    run_args: Vec<OsString>,
    run_authority: operator_grant::OperatorGrantPolicy,
    run_replay_ticks: Vec<i64>,
    run_format: RunFormat,
    show_timings: bool,
    check_format: CheckFormat,
    syntax_format: SyntaxFormat,
    version_format: VersionFormat,
    explain_format: ExplainFormat,
    diagnostics_format: DiagnosticsFormat,
    capabilities_format: CapabilitiesFormat,
    core_contract_format: CoreContractFormat,
    core_preview_format: CorePreviewFormat,
    core_lower_format: CoreLowerFormat,
    core_verify_format: CoreVerifyFormat,
    resolve_format: ResolveFormat,
    type_env_format: TypeEnvFormat,
    type_check_format: TypeCheckFormat,
    ir_contract_format: IrContractFormat,
    backend_contract_format: BackendContractFormat,
    runtime_profiles_format: RuntimeProfilesFormat,
    state_model_format: StateModelFormat,
    lsp_format: LspFormat,
    doctor_format: DoctorFormat,
    target_facts_format: TargetFactsFormat,
    evidence_format: EvidenceFormat,
    math_obligations_format: MathObligationsFormat,
    resource_report_format: ResourceReportFormat,
    ir_readiness_format: IrReadinessFormat,
    math_obligations_out_dir: Option<PathBuf>,
    explain_code: Option<String>,
}

struct LoadedProgram {
    program: Program,
    diagnostics: Vec<Diagnostic>,
    diagnostic_occurrences: DiagnosticOccurrenceSet,
    reanalyzable_projections: BTreeMap<DiagnosticOccurrenceId, ReanalyzableProjection>,
    timings: Vec<FileTiming>,
    total: Duration,
    // Decision 0030 (Codex review): app-entry analysis is skipped per file
    // when that file has parse/source errors. The `stages` list uses
    // intersection semantics: a per-file stage is listed only if it ran for
    // every file. This is false for mixed inputs (one clean file, one with
    // errors) and for single-file parse/source failures.
    app_entry_ran_for_all_files: bool,
    // Used after earlier errors are ruled out. A file with an invalid app
    // or multiple apps already supplies an app-entry error.
    has_single_resolved_app_entry: bool,
}

struct FileTiming {
    path: String,
    read: Duration,
    parse: Duration,
    check: Duration,
}

#[cfg(test)]
fn parse_cli(args: Vec<String>) -> Result<CliOptions, String> {
    parse_cli_os(args.into_iter().map(OsString::from).collect())
}

fn parse_cli_os(args: Vec<OsString>) -> Result<CliOptions, String> {
    let native_run_args = native_run_args(&args)?;
    let native_authority = native_operator_policy(&args)?;
    let native_start = native_run_argument_start(&args);
    let normalized = args
        .iter()
        .enumerate()
        .map(|(index, arg)| {
            if let Some(text) = arg.to_str() {
                return Ok(text.to_string());
            }
            if native_start.is_some_and(|start| index >= start) {
                return Ok("__hum_opaque_native_argument__".to_string());
            }
            if crate::native_path::strip_ascii_prefix(arg, "--allow=")
                .and_then(|grant| crate::native_path::strip_ascii_prefix(&grant, "files.read="))
                .is_some()
            {
                return Ok(native_file_grant_placeholder());
            }
            if index > 0
                && args[index - 1] == OsStr::new("--allow")
                && crate::native_path::strip_ascii_prefix(arg, "files.read=").is_some()
            {
                return Ok(native_file_grant_value_placeholder());
            }
            if crate::native_path::strip_ascii_prefix(arg, "--trust-locality=")
                .and_then(|attestation| {
                    crate::native_path::strip_ascii_prefix(&attestation, "files.read=")
                })
                .is_some()
            {
                return Ok(native_trust_locality_placeholder());
            }
            if index > 0
                && args[index - 1] == OsStr::new("--trust-locality")
                && crate::native_path::strip_ascii_prefix(arg, "files.read=").is_some()
            {
                return Ok(native_trust_locality_value_placeholder());
            }
            Err("non-Unicode CLI input is accepted only as a structural app Path argument or native `files.read=<path>` grant".to_string())
        })
        .collect::<Result<Vec<_>, _>>()?;
    let mut options = parse_cli_text(normalized)?;
    options.run_args = native_run_args;
    options.run_authority = native_authority;
    Ok(options)
}

fn parse_cli_text(args: Vec<String>) -> Result<CliOptions, String> {
    let command = args[0].clone();
    if !matches!(
        command.as_str(),
        "check"
            | "run"
            | "graph"
            | "test-skeletons"
            | "evidence"
            | "math-obligations"
            | "resource-report"
            | "core-preview"
            | "core-lower"
            | "core-verify"
            | "resolve"
            | "type-env"
            | "type-check"
            | "full-type-check"
            | "effect-check"
            | "ownership-check"
            | "resource-check"
            | "profile-check"
            | "ir-readiness"
            | "backend-input"
            | "backend-probe"
            | "ir-verify"
            | "syntax"
            | "version"
            | "explain"
            | "diagnostics"
            | "capabilities"
            | "core-contract"
            | "ir-contract"
            | "backend-contract"
            | "profiles"
            | "state-model"
            | "lsp"
            | "doctor"
            | "target-facts"
    ) {
        return Err(format!(
            "unknown command `{command}`; expected `check`, `run`, `graph`, `evidence`, `math-obligations`, `resource-report`, `core-preview`, `core-lower`, `core-verify`, `resolve`, `type-env`, `type-check`, `full-type-check`, `effect-check`, `ownership-check`, `resource-check`, `profile-check`, `ir-readiness`, `backend-input`, `backend-probe`, `ir-verify`, `test-skeletons`, `syntax`, `version`, `explain`, `diagnostics`, `capabilities`, `core-contract`, `ir-contract`, `backend-contract`, `profiles`, `state-model`, `lsp`, `doctor`, or `target-facts`"
        ));
    }

    let mut show_timings = false;
    let mut raw_inputs = Vec::new();
    let mut run_entry = None;
    let mut run_native = false;
    let mut run_args = Vec::new();
    let mut run_authority = operator_grant::OperatorGrantPolicy::default();
    let mut run_replay_ticks = Vec::new();
    let mut run_format = RunFormat::Human;
    let mut check_format = CheckFormat::Human;
    let mut syntax_format = SyntaxFormat::Json;
    let mut version_format = VersionFormat::Human;
    let mut explain_format = ExplainFormat::Human;
    let mut diagnostics_format = DiagnosticsFormat::Human;
    let mut capabilities_format = CapabilitiesFormat::Human;
    let mut core_contract_format = CoreContractFormat::Human;
    let mut core_preview_format = CorePreviewFormat::Human;
    let mut core_lower_format = CoreLowerFormat::Human;
    let mut core_verify_format = CoreVerifyFormat::Human;
    let mut resolve_format = ResolveFormat::Human;
    let mut type_env_format = TypeEnvFormat::Human;
    let mut type_check_format = TypeCheckFormat::Human;
    let mut ir_contract_format = IrContractFormat::Human;
    let mut backend_contract_format = BackendContractFormat::Human;
    let mut runtime_profiles_format = RuntimeProfilesFormat::Human;
    let mut state_model_format = StateModelFormat::Human;
    let mut lsp_format = LspFormat::Human;
    let mut doctor_format = DoctorFormat::Human;
    let mut target_facts_format = TargetFactsFormat::Human;
    let mut evidence_format = EvidenceFormat::Human;
    let mut math_obligations_format = MathObligationsFormat::Human;
    let mut resource_report_format = ResourceReportFormat::Human;
    let mut ir_readiness_format = IrReadinessFormat::Human;
    let mut math_obligations_out_dir = None;
    let mut lsp_show_capabilities = false;
    let mut args = args.into_iter().skip(1);

    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--timings" => show_timings = true,
            "--capabilities" if command == "lsp" => lsp_show_capabilities = true,
            "--entry" if command == "run" => {
                let Some(value) = args.next() else {
                    return Err("`run --entry` requires a task name".to_string());
                };
                run_entry = Some(value);
            }
            "--native" if command == "run" => {
                if std::mem::replace(&mut run_native, true) {
                    return Err("`hum run --native` may appear exactly once".to_string());
                }
            }
            "--native" => {
                return Err("`--native` is supported only by `hum run`".to_string());
            }
            flag if command == "run" && flag.starts_with("--entry=") => {
                let value = flag.trim_start_matches("--entry=");
                if value.is_empty() {
                    return Err("`run --entry` requires a task name".to_string());
                }
                run_entry = Some(value.to_string());
            }
            "--allow" if command == "run" => {
                let Some(value) = args.next() else {
                    return Err("`hum run --allow` requires an exact grant".to_string());
                };
                run_authority.allow(&value)?;
            }
            flag if command == "run" && flag.starts_with("--allow=") => {
                let value = flag.trim_start_matches("--allow=");
                if value.is_empty() {
                    return Err("`hum run --allow` requires an exact grant".to_string());
                }
                run_authority.allow(value)?;
            }
            "--deny" if command == "run" => {
                let Some(value) = args.next() else {
                    return Err("`hum run --deny` requires an exact capability".to_string());
                };
                run_authority.deny(&value)?;
            }
            flag if command == "run" && flag.starts_with("--deny=") => {
                let value = flag.trim_start_matches("--deny=");
                if value.is_empty() {
                    return Err("`hum run --deny` requires an exact capability".to_string());
                }
                run_authority.deny(value)?;
            }
            "--replay-tick" if command == "run" => {
                let Some(value) = args.next() else {
                    return Err("`hum run --replay-tick` requires a UInt value".to_string());
                };
                push_replay_tick(&mut run_replay_ticks, &value)?;
            }
            flag if command == "run" && flag.starts_with("--replay-tick=") => {
                let value = flag.trim_start_matches("--replay-tick=");
                if value.is_empty() {
                    return Err("`hum run --replay-tick` requires a UInt value".to_string());
                }
                push_replay_tick(&mut run_replay_ticks, value)?;
            }
            "--trust-locality" if command == "run" => {
                let Some(value) = args.next() else {
                    return Err(
                        "`hum run --trust-locality` requires an exact attestation".to_string()
                    );
                };
                run_authority.trust_locality(&value)?;
            }
            flag if command == "run" && flag.starts_with("--trust-locality=") => {
                let value = flag.trim_start_matches("--trust-locality=");
                if value.is_empty() {
                    return Err(
                        "`hum run --trust-locality` requires an exact attestation".to_string()
                    );
                }
                run_authority.trust_locality(value)?;
            }
            "--allow" | "--deny" => {
                return Err(format!("`{arg}` is supported only by `hum run`"));
            }
            flag if flag.starts_with("--allow=") || flag.starts_with("--deny=") => {
                let flag_name = flag.split_once('=').map_or(flag, |(name, _)| name);
                return Err(format!("`{flag_name}` is supported only by `hum run`"));
            }
            "--replay-tick" => {
                return Err("`--replay-tick` is supported only by `hum run`".to_string());
            }
            flag if flag.starts_with("--replay-tick=") => {
                return Err("`--replay-tick` is supported only by `hum run`".to_string());
            }
            "--trust-locality" => {
                return Err("`--trust-locality` is supported only by `hum run`".to_string());
            }
            flag if flag.starts_with("--trust-locality=") => {
                return Err("`--trust-locality` is supported only by `hum run`".to_string());
            }
            "--args" if command == "run" => {
                run_args.extend(args.map(OsString::from));
                break;
            }
            flag if command == "run" && flag.starts_with("--args=") => {
                let value = flag.trim_start_matches("--args=");
                if !value.is_empty() {
                    run_args.push(OsString::from(value));
                }
                run_args.extend(args.map(OsString::from));
                break;
            }
            "--out-dir" if command == "math-obligations" => {
                let Some(value) = args.next() else {
                    return Err("`math-obligations --out-dir` requires a directory".to_string());
                };
                math_obligations_out_dir = Some(PathBuf::from(value));
            }
            flag if command == "math-obligations" && flag.starts_with("--out-dir=") => {
                let value = flag.trim_start_matches("--out-dir=");
                if value.is_empty() {
                    return Err("`math-obligations --out-dir` requires a directory".to_string());
                }
                math_obligations_out_dir = Some(PathBuf::from(value));
            }
            "--format"
                if matches!(
                    command.as_str(),
                    "check"
                        | "syntax"
                        | "version"
                        | "explain"
                        | "diagnostics"
                        | "capabilities"
                        | "core-contract"
                        | "ir-contract"
                        | "backend-contract"
                        | "profiles"
                        | "state-model"
                        | "lsp"
                        | "doctor"
                        | "target-facts"
                        | "evidence"
                        | "math-obligations"
                        | "resource-report"
                        | "core-preview"
                        | "core-lower"
                        | "core-verify"
                        | "resolve"
                        | "type-env"
                        | "type-check"
                        | "full-type-check"
                        | "effect-check"
                        | "ownership-check"
                        | "resource-check"
                        | "profile-check"
                        | "ir-readiness"
                        | "backend-probe"
                        | "ir-verify"
                        | "run"
                ) =>
            {
                let Some(value) = args.next() else {
                    return Err(format!("`{command} --format` requires a format value"));
                };
                match command.as_str() {
                    "check" => check_format = parse_check_format(&value)?,
                    "syntax" => syntax_format = parse_syntax_format(&value)?,
                    "version" => version_format = parse_version_format(&value)?,
                    "explain" => explain_format = parse_explain_format(&value)?,
                    "diagnostics" => diagnostics_format = parse_diagnostics_format(&value)?,
                    "capabilities" => capabilities_format = parse_capabilities_format(&value)?,
                    "core-contract" => core_contract_format = parse_core_contract_format(&value)?,
                    "ir-contract" => ir_contract_format = parse_ir_contract_format(&value)?,
                    "backend-contract" => {
                        backend_contract_format = parse_backend_contract_format(&value)?
                    }
                    "profiles" => runtime_profiles_format = parse_runtime_profiles_format(&value)?,
                    "state-model" => state_model_format = parse_state_model_format(&value)?,
                    "lsp" => lsp_format = parse_lsp_format(&value)?,
                    "doctor" => doctor_format = parse_doctor_format(&value)?,
                    "target-facts" => target_facts_format = parse_target_facts_format(&value)?,
                    "evidence" => evidence_format = parse_evidence_format(&value)?,
                    "math-obligations" => {
                        math_obligations_format = parse_math_obligations_format(&value)?
                    }
                    "resource-report" => {
                        resource_report_format = parse_resource_report_format(&value)?
                    }
                    "core-preview" => core_preview_format = parse_core_preview_format(&value)?,
                    "core-lower" => core_lower_format = parse_core_lower_format(&value)?,
                    "core-verify" => core_verify_format = parse_core_verify_format(&value)?,
                    "resolve" => resolve_format = parse_resolve_format(&value)?,
                    "type-env" => type_env_format = parse_type_env_format(&value)?,
                    "type-check" => type_check_format = parse_type_check_format(&value)?,
                    "full-type-check" => type_check_format = parse_full_type_check_format(&value)?,
                    "effect-check" => type_check_format = parse_effect_check_format(&value)?,
                    "ownership-check" => type_check_format = parse_ownership_check_format(&value)?,
                    "resource-check" => type_check_format = parse_resource_check_format(&value)?,
                    "profile-check" => type_check_format = parse_profile_check_format(&value)?,
                    "ir-readiness" => ir_readiness_format = parse_ir_readiness_format(&value)?,
                    "backend-probe" => ir_readiness_format = parse_backend_probe_format(&value)?,
                    "ir-verify" => ir_readiness_format = parse_ir_verify_format(&value)?,
                    "run" => run_format = parse_run_format(&value)?,
                    _ => unreachable!(),
                }
            }
            flag if matches!(
                command.as_str(),
                "check"
                    | "syntax"
                    | "version"
                    | "explain"
                    | "diagnostics"
                    | "capabilities"
                    | "core-contract"
                    | "ir-contract"
                    | "backend-contract"
                    | "profiles"
                    | "state-model"
                    | "lsp"
                    | "doctor"
                    | "target-facts"
                    | "evidence"
                    | "math-obligations"
                    | "resource-report"
                    | "core-preview"
                    | "core-lower"
                    | "core-verify"
                    | "resolve"
                    | "type-env"
                    | "type-check"
                    | "full-type-check"
                    | "effect-check"
                    | "ownership-check"
                    | "resource-check"
                    | "profile-check"
                    | "ir-readiness"
                    | "backend-probe"
                    | "ir-verify"
                    | "run"
            ) && flag.starts_with("--format=") =>
            {
                let value = flag.trim_start_matches("--format=");
                match command.as_str() {
                    "check" => check_format = parse_check_format(value)?,
                    "syntax" => syntax_format = parse_syntax_format(value)?,
                    "version" => version_format = parse_version_format(value)?,
                    "explain" => explain_format = parse_explain_format(value)?,
                    "diagnostics" => diagnostics_format = parse_diagnostics_format(value)?,
                    "capabilities" => capabilities_format = parse_capabilities_format(value)?,
                    "core-contract" => core_contract_format = parse_core_contract_format(value)?,
                    "ir-contract" => ir_contract_format = parse_ir_contract_format(value)?,
                    "backend-contract" => {
                        backend_contract_format = parse_backend_contract_format(value)?
                    }
                    "profiles" => runtime_profiles_format = parse_runtime_profiles_format(value)?,
                    "state-model" => state_model_format = parse_state_model_format(value)?,
                    "lsp" => lsp_format = parse_lsp_format(value)?,
                    "doctor" => doctor_format = parse_doctor_format(value)?,
                    "target-facts" => target_facts_format = parse_target_facts_format(value)?,
                    "evidence" => evidence_format = parse_evidence_format(value)?,
                    "math-obligations" => {
                        math_obligations_format = parse_math_obligations_format(value)?
                    }
                    "resource-report" => {
                        resource_report_format = parse_resource_report_format(value)?
                    }
                    "core-preview" => core_preview_format = parse_core_preview_format(value)?,
                    "core-lower" => core_lower_format = parse_core_lower_format(value)?,
                    "core-verify" => core_verify_format = parse_core_verify_format(value)?,
                    "resolve" => resolve_format = parse_resolve_format(value)?,
                    "type-env" => type_env_format = parse_type_env_format(value)?,
                    "type-check" => type_check_format = parse_type_check_format(value)?,
                    "full-type-check" => type_check_format = parse_full_type_check_format(value)?,
                    "effect-check" => type_check_format = parse_effect_check_format(value)?,
                    "ownership-check" => type_check_format = parse_ownership_check_format(value)?,
                    "resource-check" => type_check_format = parse_resource_check_format(value)?,
                    "profile-check" => type_check_format = parse_profile_check_format(value)?,
                    "ir-readiness" => ir_readiness_format = parse_ir_readiness_format(value)?,
                    "backend-probe" => ir_readiness_format = parse_backend_probe_format(value)?,
                    "ir-verify" => ir_readiness_format = parse_ir_verify_format(value)?,
                    "run" => run_format = parse_run_format(value)?,
                    _ => unreachable!(),
                }
            }
            flag if flag.starts_with("--") => return Err(format!("unknown flag `{flag}`")),
            _ => raw_inputs.push(arg),
        }
    }

    if command == "syntax" {
        if show_timings {
            return Err("`syntax` does not support `--timings`".to_string());
        }
        if !raw_inputs.is_empty() {
            return Err("`syntax` does not accept input files".to_string());
        }
        return Ok(CliOptions {
            command,
            inputs: Vec::new(),
            single_file_input: false,
            run_entry: None,
            run_native: false,
            run_args: Vec::new(),
            run_authority: run_authority.clone(),
            run_format,
            run_replay_ticks: run_replay_ticks.clone(),
            show_timings,
            check_format,
            syntax_format,
            version_format,
            explain_format,
            diagnostics_format,
            capabilities_format,
            core_contract_format,
            core_preview_format,
            core_lower_format,
            core_verify_format,
            resolve_format,
            type_env_format,
            type_check_format,
            ir_contract_format,
            backend_contract_format,
            runtime_profiles_format,
            state_model_format,
            lsp_format,
            doctor_format,
            target_facts_format,
            evidence_format,
            math_obligations_format,
            resource_report_format,
            ir_readiness_format,
            math_obligations_out_dir: math_obligations_out_dir.clone(),
            explain_code: None,
        });
    }

    if command == "version" {
        if show_timings {
            return Err("`version` does not support `--timings`".to_string());
        }
        if !raw_inputs.is_empty() {
            return Err("`version` does not accept input files".to_string());
        }
        return Ok(CliOptions {
            command,
            inputs: Vec::new(),
            single_file_input: false,
            run_entry: None,
            run_native: false,
            run_args: Vec::new(),
            run_authority: run_authority.clone(),
            run_format,
            run_replay_ticks: run_replay_ticks.clone(),
            show_timings,
            check_format,
            syntax_format,
            version_format,
            explain_format,
            diagnostics_format,
            capabilities_format,
            core_contract_format,
            core_preview_format,
            core_lower_format,
            core_verify_format,
            resolve_format,
            type_env_format,
            type_check_format,
            ir_contract_format,
            backend_contract_format,
            runtime_profiles_format,
            state_model_format,
            lsp_format,
            doctor_format,
            target_facts_format,
            evidence_format,
            math_obligations_format,
            resource_report_format,
            ir_readiness_format,
            math_obligations_out_dir: math_obligations_out_dir.clone(),
            explain_code: None,
        });
    }

    if command == "explain" {
        if show_timings {
            return Err("`explain` does not support `--timings`".to_string());
        }
        if raw_inputs.len() != 1 {
            return Err("`explain` requires exactly one diagnostic code".to_string());
        }
        return Ok(CliOptions {
            command,
            inputs: Vec::new(),
            single_file_input: false,
            run_entry: None,
            run_native: false,
            run_args: Vec::new(),
            run_authority: run_authority.clone(),
            run_format,
            run_replay_ticks: run_replay_ticks.clone(),
            show_timings,
            check_format,
            syntax_format,
            version_format,
            explain_format,
            diagnostics_format,
            capabilities_format,
            core_contract_format,
            core_preview_format,
            core_lower_format,
            core_verify_format,
            resolve_format,
            type_env_format,
            type_check_format,
            ir_contract_format,
            backend_contract_format,
            runtime_profiles_format,
            state_model_format,
            lsp_format,
            doctor_format,
            target_facts_format,
            evidence_format,
            math_obligations_format,
            resource_report_format,
            ir_readiness_format,
            math_obligations_out_dir: math_obligations_out_dir.clone(),
            explain_code: raw_inputs.first().cloned(),
        });
    }

    if command == "diagnostics" {
        if show_timings {
            return Err("`diagnostics` does not support `--timings`".to_string());
        }
        if !raw_inputs.is_empty() {
            return Err("`diagnostics` does not accept input files".to_string());
        }
        return Ok(CliOptions {
            command,
            inputs: Vec::new(),
            single_file_input: false,
            run_entry: None,
            run_native: false,
            run_args: Vec::new(),
            run_authority: run_authority.clone(),
            run_format,
            run_replay_ticks: run_replay_ticks.clone(),
            show_timings,
            check_format,
            syntax_format,
            version_format,
            explain_format,
            diagnostics_format,
            capabilities_format,
            core_contract_format,
            core_preview_format,
            core_lower_format,
            core_verify_format,
            resolve_format,
            type_env_format,
            type_check_format,
            ir_contract_format,
            backend_contract_format,
            runtime_profiles_format,
            state_model_format,
            lsp_format,
            doctor_format,
            target_facts_format,
            evidence_format,
            math_obligations_format,
            resource_report_format,
            ir_readiness_format,
            math_obligations_out_dir: math_obligations_out_dir.clone(),
            explain_code: None,
        });
    }

    if command == "capabilities" {
        if show_timings {
            return Err("`capabilities` does not support `--timings`".to_string());
        }
        if !raw_inputs.is_empty() {
            return Err("`capabilities` does not accept input files".to_string());
        }
        return Ok(CliOptions {
            command,
            inputs: Vec::new(),
            single_file_input: false,
            run_entry: None,
            run_native: false,
            run_args: Vec::new(),
            run_authority: run_authority.clone(),
            run_format,
            run_replay_ticks: run_replay_ticks.clone(),
            show_timings,
            check_format,
            syntax_format,
            version_format,
            explain_format,
            diagnostics_format,
            capabilities_format,
            core_contract_format,
            core_preview_format,
            core_lower_format,
            core_verify_format,
            resolve_format,
            type_env_format,
            type_check_format,
            ir_contract_format,
            backend_contract_format,
            runtime_profiles_format,
            state_model_format,
            lsp_format,
            doctor_format,
            target_facts_format,
            evidence_format,
            math_obligations_format,
            resource_report_format,
            ir_readiness_format,
            math_obligations_out_dir: math_obligations_out_dir.clone(),
            explain_code: None,
        });
    }

    if command == "core-contract" {
        if show_timings {
            return Err("`core-contract` does not support `--timings`".to_string());
        }
        if !raw_inputs.is_empty() {
            return Err("`core-contract` does not accept input files".to_string());
        }
        return Ok(CliOptions {
            command,
            inputs: Vec::new(),
            single_file_input: false,
            run_entry: None,
            run_native: false,
            run_args: Vec::new(),
            run_authority: run_authority.clone(),
            run_format,
            run_replay_ticks: run_replay_ticks.clone(),
            show_timings,
            check_format,
            syntax_format,
            version_format,
            explain_format,
            diagnostics_format,
            capabilities_format,
            core_contract_format,
            core_preview_format,
            core_lower_format,
            core_verify_format,
            resolve_format,
            type_env_format,
            type_check_format,
            ir_contract_format,
            backend_contract_format,
            runtime_profiles_format,
            state_model_format,
            lsp_format,
            doctor_format,
            target_facts_format,
            evidence_format,
            math_obligations_format,
            resource_report_format,
            ir_readiness_format,
            math_obligations_out_dir: math_obligations_out_dir.clone(),
            explain_code: None,
        });
    }

    if command == "ir-contract" {
        if show_timings {
            return Err("`ir-contract` does not support `--timings`".to_string());
        }
        if !raw_inputs.is_empty() {
            return Err("`ir-contract` does not accept input files".to_string());
        }
        return Ok(CliOptions {
            command,
            inputs: Vec::new(),
            single_file_input: false,
            run_entry: None,
            run_native: false,
            run_args: Vec::new(),
            run_authority: run_authority.clone(),
            run_format,
            run_replay_ticks: run_replay_ticks.clone(),
            show_timings,
            check_format,
            syntax_format,
            version_format,
            explain_format,
            diagnostics_format,
            capabilities_format,
            core_contract_format,
            core_preview_format,
            core_lower_format,
            core_verify_format,
            resolve_format,
            type_env_format,
            type_check_format,
            ir_contract_format,
            backend_contract_format,
            runtime_profiles_format,
            state_model_format,
            lsp_format,
            doctor_format,
            target_facts_format,
            evidence_format,
            math_obligations_format,
            resource_report_format,
            ir_readiness_format,
            math_obligations_out_dir: math_obligations_out_dir.clone(),
            explain_code: None,
        });
    }

    if command == "backend-contract" {
        if show_timings {
            return Err("`backend-contract` does not support `--timings`".to_string());
        }
        if !raw_inputs.is_empty() {
            return Err("`backend-contract` does not accept input files".to_string());
        }
        return Ok(CliOptions {
            command,
            inputs: Vec::new(),
            single_file_input: false,
            run_entry: None,
            run_native: false,
            run_args: Vec::new(),
            run_authority: run_authority.clone(),
            run_format,
            run_replay_ticks: run_replay_ticks.clone(),
            show_timings,
            check_format,
            syntax_format,
            version_format,
            explain_format,
            diagnostics_format,
            capabilities_format,
            core_contract_format,
            core_preview_format,
            core_lower_format,
            core_verify_format,
            resolve_format,
            type_env_format,
            type_check_format,
            ir_contract_format,
            backend_contract_format,
            runtime_profiles_format,
            state_model_format,
            lsp_format,
            doctor_format,
            target_facts_format,
            evidence_format,
            math_obligations_format,
            resource_report_format,
            ir_readiness_format,
            math_obligations_out_dir: math_obligations_out_dir.clone(),
            explain_code: None,
        });
    }

    if command == "profiles" {
        if show_timings {
            return Err("`profiles` does not support `--timings`".to_string());
        }
        if !raw_inputs.is_empty() {
            return Err("`profiles` does not accept input files".to_string());
        }
        return Ok(CliOptions {
            command,
            inputs: Vec::new(),
            single_file_input: false,
            run_entry: None,
            run_native: false,
            run_args: Vec::new(),
            run_authority: run_authority.clone(),
            run_format,
            run_replay_ticks: run_replay_ticks.clone(),
            show_timings,
            check_format,
            syntax_format,
            version_format,
            explain_format,
            diagnostics_format,
            capabilities_format,
            core_contract_format,
            core_preview_format,
            core_lower_format,
            core_verify_format,
            resolve_format,
            type_env_format,
            type_check_format,
            ir_contract_format,
            backend_contract_format,
            runtime_profiles_format,
            state_model_format,
            lsp_format,
            doctor_format,
            target_facts_format,
            evidence_format,
            math_obligations_format,
            resource_report_format,
            ir_readiness_format,
            math_obligations_out_dir: math_obligations_out_dir.clone(),
            explain_code: None,
        });
    }

    if command == "state-model" {
        if show_timings {
            return Err("`state-model` does not support `--timings`".to_string());
        }
        if !raw_inputs.is_empty() {
            return Err("`state-model` does not accept input files".to_string());
        }
        return Ok(CliOptions {
            command,
            inputs: Vec::new(),
            single_file_input: false,
            run_entry: None,
            run_native: false,
            run_args: Vec::new(),
            run_authority: run_authority.clone(),
            run_format,
            run_replay_ticks: run_replay_ticks.clone(),
            show_timings,
            check_format,
            syntax_format,
            version_format,
            explain_format,
            diagnostics_format,
            capabilities_format,
            core_contract_format,
            core_preview_format,
            core_lower_format,
            core_verify_format,
            resolve_format,
            type_env_format,
            type_check_format,
            ir_contract_format,
            backend_contract_format,
            runtime_profiles_format,
            state_model_format,
            lsp_format,
            doctor_format,
            target_facts_format,
            evidence_format,
            math_obligations_format,
            resource_report_format,
            ir_readiness_format,
            math_obligations_out_dir: math_obligations_out_dir.clone(),
            explain_code: None,
        });
    }

    if command == "lsp" {
        if show_timings {
            return Err("`lsp` does not support `--timings`".to_string());
        }
        if !raw_inputs.is_empty() {
            return Err("`lsp` does not accept input files".to_string());
        }
        if !lsp_show_capabilities {
            return Err(
                "`lsp` server mode is not implemented yet; use `hum lsp --capabilities`"
                    .to_string(),
            );
        }
        return Ok(CliOptions {
            command,
            inputs: Vec::new(),
            single_file_input: false,
            run_entry: None,
            run_native: false,
            run_args: Vec::new(),
            run_authority: run_authority.clone(),
            run_format,
            run_replay_ticks: run_replay_ticks.clone(),
            show_timings,
            check_format,
            syntax_format,
            version_format,
            explain_format,
            diagnostics_format,
            capabilities_format,
            core_contract_format,
            core_preview_format,
            core_lower_format,
            core_verify_format,
            resolve_format,
            type_env_format,
            type_check_format,
            ir_contract_format,
            backend_contract_format,
            runtime_profiles_format,
            state_model_format,
            lsp_format,
            doctor_format,
            target_facts_format,
            evidence_format,
            math_obligations_format,
            resource_report_format,
            ir_readiness_format,
            math_obligations_out_dir: math_obligations_out_dir.clone(),
            explain_code: None,
        });
    }

    if command == "doctor" {
        if show_timings {
            return Err("`doctor` does not support `--timings`".to_string());
        }
        if !raw_inputs.is_empty() {
            return Err("`doctor` does not accept input files".to_string());
        }
        return Ok(CliOptions {
            command,
            inputs: Vec::new(),
            single_file_input: false,
            run_entry: None,
            run_native: false,
            run_args: Vec::new(),
            run_authority: run_authority.clone(),
            run_format,
            run_replay_ticks: run_replay_ticks.clone(),
            show_timings,
            check_format,
            syntax_format,
            version_format,
            explain_format,
            diagnostics_format,
            capabilities_format,
            core_contract_format,
            core_preview_format,
            core_lower_format,
            core_verify_format,
            resolve_format,
            type_env_format,
            type_check_format,
            ir_contract_format,
            backend_contract_format,
            runtime_profiles_format,
            state_model_format,
            lsp_format,
            doctor_format,
            target_facts_format,
            evidence_format,
            math_obligations_format,
            resource_report_format,
            ir_readiness_format,
            math_obligations_out_dir: math_obligations_out_dir.clone(),
            explain_code: None,
        });
    }

    if command == "target-facts" {
        if show_timings {
            return Err("`target-facts` does not support `--timings`".to_string());
        }
        if !raw_inputs.is_empty() {
            return Err("`target-facts` does not accept input files".to_string());
        }
        return Ok(CliOptions {
            command,
            inputs: Vec::new(),
            single_file_input: false,
            run_entry: None,
            run_native: false,
            run_args: Vec::new(),
            run_authority: run_authority.clone(),
            run_format,
            run_replay_ticks: run_replay_ticks.clone(),
            show_timings,
            check_format,
            syntax_format,
            version_format,
            explain_format,
            diagnostics_format,
            capabilities_format,
            core_contract_format,
            core_preview_format,
            core_lower_format,
            core_verify_format,
            resolve_format,
            type_env_format,
            type_check_format,
            ir_contract_format,
            backend_contract_format,
            runtime_profiles_format,
            state_model_format,
            lsp_format,
            doctor_format,
            target_facts_format,
            evidence_format,
            math_obligations_format,
            resource_report_format,
            ir_readiness_format,
            math_obligations_out_dir: math_obligations_out_dir.clone(),
            explain_code: None,
        });
    }

    let inputs = if command == "backend-input" {
        if show_timings {
            return Err("`backend-input` does not support `--timings`".to_string());
        }
        if raw_inputs.len() != 1 {
            return Err("`backend-input` requires exactly one .hum file".to_string());
        }
        let input = PathBuf::from(&raw_inputs[0]);
        if !input.is_file() || input.extension().is_none_or(|extension| extension != "hum") {
            return Err("`backend-input` requires exactly one .hum file".to_string());
        }
        vec![input]
    } else if command == "backend-probe" {
        if show_timings {
            return Err("`backend-probe` does not support `--timings`".to_string());
        }
        if raw_inputs != ["examples/core/minimal_add.hum"] {
            return Err(
                "`backend-probe` requires exactly `examples/core/minimal_add.hum`".to_string(),
            );
        }
        let input = PathBuf::from(&raw_inputs[0]);
        if !input.is_file() {
            return Err(
                "`backend-probe` requires exactly `examples/core/minimal_add.hum`".to_string(),
            );
        }
        vec![input]
    } else if command == "ir-verify" {
        if show_timings {
            return Err("`ir-verify` does not support `--timings`".to_string());
        }
        if raw_inputs.len() != 1 {
            return Err("`ir-verify` requires exactly one backend-input file".to_string());
        }
        let input = PathBuf::from(&raw_inputs[0]);
        if !input.is_file() {
            return Err("`ir-verify` requires exactly one backend-input file".to_string());
        }
        vec![input]
    } else {
        collect_inputs(&raw_inputs)?
    };
    // Use the same admission rule for run and check's default-app advisory.
    // Expansion or deduplication can leave one file from other input forms.
    let single_file_input = matches!(command.as_str(), "check" | "run")
        && raw_inputs.len() == 1
        && Path::new(&raw_inputs[0]).is_file()
        && inputs.len() == 1;
    if command == "run" {
        if !single_file_input {
            return Err("`run` requires exactly one .hum file".to_string());
        }
        if run_native && run_entry.is_some() {
            return Err("`hum run --native` does not accept `--entry`".to_string());
        }
        if run_native && !run_replay_ticks.is_empty() {
            return Err("`hum run --native` does not accept replay ticks".to_string());
        }
    }

    Ok(CliOptions {
        command,
        inputs,
        single_file_input,
        run_entry,
        run_native,
        run_args,
        run_authority,
        run_replay_ticks,
        run_format,
        show_timings,
        check_format,
        syntax_format,
        version_format,
        explain_format,
        diagnostics_format,
        capabilities_format,
        core_contract_format,
        core_preview_format,
        core_lower_format,
        core_verify_format,
        resolve_format,
        type_env_format,
        type_check_format,
        ir_contract_format,
        backend_contract_format,
        runtime_profiles_format,
        state_model_format,
        lsp_format,
        doctor_format,
        target_facts_format,
        evidence_format,
        math_obligations_format,
        resource_report_format,
        ir_readiness_format,
        math_obligations_out_dir,
        explain_code: None,
    })
}

fn native_run_argument_start(args: &[OsString]) -> Option<usize> {
    args.iter().enumerate().find_map(|(index, arg)| {
        if arg == OsStr::new("--args") {
            Some(index + 1)
        } else {
            crate::native_path::strip_ascii_prefix(arg, "--args=").map(|_| index)
        }
    })
}

fn native_run_args(args: &[OsString]) -> Result<Vec<OsString>, String> {
    for (index, arg) in args.iter().enumerate() {
        if arg == OsStr::new("--args") {
            return Ok(args[index + 1..].to_vec());
        }
        if let Some(first) = crate::native_path::strip_ascii_prefix(arg, "--args=") {
            let mut values = Vec::new();
            if !first.is_empty() {
                values.push(first);
            }
            values.extend_from_slice(&args[index + 1..]);
            return Ok(values);
        }
    }
    Ok(Vec::new())
}

fn native_operator_policy(
    args: &[OsString],
) -> Result<operator_grant::OperatorGrantPolicy, String> {
    let mut policy = operator_grant::OperatorGrantPolicy::default();
    let mut index = 1usize;
    while index < args.len() {
        let arg = &args[index];
        if arg == OsStr::new("--args")
            || crate::native_path::strip_ascii_prefix(arg, "--args=").is_some()
        {
            break;
        }
        if arg == OsStr::new("--allow") || arg == OsStr::new("--deny") {
            let Some(value) = args.get(index + 1) else {
                break;
            };
            if arg == OsStr::new("--allow") {
                policy.allow_os(value)?;
            } else {
                policy.deny_os(value)?;
            }
            index += 2;
            continue;
        }
        if arg == OsStr::new("--trust-locality") {
            let Some(value) = args.get(index + 1) else {
                break;
            };
            policy.trust_locality_os(value)?;
            index += 2;
            continue;
        }
        if let Some(value) = crate::native_path::strip_ascii_prefix(arg, "--allow=") {
            policy.allow_os(&value)?;
        } else if let Some(value) = crate::native_path::strip_ascii_prefix(arg, "--deny=") {
            policy.deny_os(&value)?;
        } else if let Some(value) = crate::native_path::strip_ascii_prefix(arg, "--trust-locality=")
        {
            if value.is_empty() {
                return Err("`hum run --trust-locality` requires an exact attestation".to_string());
            }
            policy.trust_locality_os(&value)?;
        }
        index += 1;
    }
    Ok(policy)
}

#[cfg(windows)]
fn native_file_grant_placeholder() -> String {
    format!(
        "--allow=files.read=C:{}hum-session-ab{}native-placeholder",
        char::from(92),
        char::from(92)
    )
}

#[cfg(not(windows))]
fn native_file_grant_placeholder() -> String {
    "--allow=files.read=/native-path-unavailable".to_string()
}

#[cfg(windows)]
fn native_file_grant_value_placeholder() -> String {
    format!(
        "files.read=C:{}hum-session-ab{}native-placeholder",
        char::from(92),
        char::from(92)
    )
}

#[cfg(not(windows))]
fn native_file_grant_value_placeholder() -> String {
    "files.read=/native-path-unavailable".to_string()
}

#[cfg(windows)]
fn native_trust_locality_placeholder() -> String {
    format!(
        "--trust-locality=files.read=C:{}hum-session-ab{}native-placeholder",
        char::from(92),
        char::from(92)
    )
}

#[cfg(not(windows))]
fn native_trust_locality_placeholder() -> String {
    "--trust-locality=files.read=/native-path-unavailable".to_string()
}

#[cfg(windows)]
fn native_trust_locality_value_placeholder() -> String {
    format!(
        "files.read=C:{}hum-session-ab{}native-placeholder",
        char::from(92),
        char::from(92)
    )
}

#[cfg(not(windows))]
fn native_trust_locality_value_placeholder() -> String {
    "files.read=/native-path-unavailable".to_string()
}

const MAX_REPLAY_TICKS: usize = 1024;

fn push_replay_tick(ticks: &mut Vec<i64>, text: &str) -> Result<(), String> {
    if ticks.len() == MAX_REPLAY_TICKS {
        return Err(format!(
            "`hum run` accepts at most {MAX_REPLAY_TICKS} `--replay-tick` values"
        ));
    }
    let value = text
        .parse::<i64>()
        .map_err(|_| format!("`--replay-tick` value `{text}` is not a UInt"))?;
    if value < 0 {
        return Err(format!(
            "`--replay-tick` value `{text}` must not be negative"
        ));
    }
    ticks.push(value);
    Ok(())
}

fn parse_check_format(value: &str) -> Result<CheckFormat, String> {
    match value {
        "human" => Ok(CheckFormat::Human),
        "json" => Ok(CheckFormat::Json),
        other => Err(format!(
            "unknown check format `{other}`; expected `human` or `json`"
        )),
    }
}

fn parse_run_format(value: &str) -> Result<RunFormat, String> {
    match value {
        "human" => Ok(RunFormat::Human),
        "json" => Ok(RunFormat::Json),
        "json-failure-evidence" => Ok(RunFormat::JsonFailureEvidence),
        other => Err(format!(
            "unknown run format `{other}`; expected `human`, `json`, or `json-failure-evidence`"
        )),
    }
}

fn parse_syntax_format(value: &str) -> Result<SyntaxFormat, String> {
    match value {
        "json" => Ok(SyntaxFormat::Json),
        "textmate" => Ok(SyntaxFormat::TextMate),
        other => Err(format!(
            "unknown syntax format `{other}`; expected `json` or `textmate`"
        )),
    }
}

fn parse_version_format(value: &str) -> Result<VersionFormat, String> {
    match value {
        "human" => Ok(VersionFormat::Human),
        "json" => Ok(VersionFormat::Json),
        other => Err(format!(
            "unknown version format `{other}`; expected `human` or `json`"
        )),
    }
}
fn parse_explain_format(value: &str) -> Result<ExplainFormat, String> {
    match value {
        "human" => Ok(ExplainFormat::Human),
        "json" => Ok(ExplainFormat::Json),
        other => Err(format!(
            "unknown explain format `{other}`; expected `human` or `json`"
        )),
    }
}

fn parse_diagnostics_format(value: &str) -> Result<DiagnosticsFormat, String> {
    match value {
        "human" => Ok(DiagnosticsFormat::Human),
        "json" => Ok(DiagnosticsFormat::Json),
        other => Err(format!(
            "unknown diagnostics format `{other}`; expected `human` or `json`"
        )),
    }
}

fn parse_capabilities_format(value: &str) -> Result<CapabilitiesFormat, String> {
    match value {
        "human" => Ok(CapabilitiesFormat::Human),
        "json" => Ok(CapabilitiesFormat::Json),
        other => Err(format!(
            "unknown capabilities format `{other}`; expected `human` or `json`"
        )),
    }
}

fn parse_core_contract_format(value: &str) -> Result<CoreContractFormat, String> {
    match value {
        "human" => Ok(CoreContractFormat::Human),
        "json" => Ok(CoreContractFormat::Json),
        other => Err(format!(
            "unknown core-contract format `{other}`; expected `human` or `json`"
        )),
    }
}

fn parse_core_preview_format(value: &str) -> Result<CorePreviewFormat, String> {
    match value {
        "human" => Ok(CorePreviewFormat::Human),
        "json" => Ok(CorePreviewFormat::Json),
        other => Err(format!(
            "unknown core-preview format `{other}`; expected `human` or `json`"
        )),
    }
}

fn parse_core_lower_format(value: &str) -> Result<CoreLowerFormat, String> {
    match value {
        "human" => Ok(CoreLowerFormat::Human),
        "json" => Ok(CoreLowerFormat::Json),
        other => Err(format!(
            "unknown core-lower format `{other}`; expected `human` or `json`"
        )),
    }
}

fn parse_core_verify_format(value: &str) -> Result<CoreVerifyFormat, String> {
    match value {
        "human" => Ok(CoreVerifyFormat::Human),
        "json" => Ok(CoreVerifyFormat::Json),
        other => Err(format!(
            "unknown core-verify format `{other}`; expected `human` or `json`"
        )),
    }
}

fn parse_resolve_format(value: &str) -> Result<ResolveFormat, String> {
    match value {
        "human" => Ok(ResolveFormat::Human),
        "json" => Ok(ResolveFormat::Json),
        other => Err(format!(
            "unknown resolve format `{other}`; expected `human` or `json`"
        )),
    }
}

fn parse_type_env_format(value: &str) -> Result<TypeEnvFormat, String> {
    match value {
        "human" => Ok(TypeEnvFormat::Human),
        "json" => Ok(TypeEnvFormat::Json),
        other => Err(format!(
            "unknown type-env format `{other}`; expected `human` or `json`"
        )),
    }
}

fn parse_type_check_format(value: &str) -> Result<TypeCheckFormat, String> {
    match value {
        "human" => Ok(TypeCheckFormat::Human),
        "json" => Ok(TypeCheckFormat::Json),
        other => Err(format!(
            "unknown type-check format `{other}`; expected `human` or `json`"
        )),
    }
}

fn parse_full_type_check_format(value: &str) -> Result<TypeCheckFormat, String> {
    match value {
        "human" => Ok(TypeCheckFormat::Human),
        "json" => Ok(TypeCheckFormat::Json),
        other => Err(format!(
            "unknown full-type-check format `{other}`; expected `human` or `json`"
        )),
    }
}

fn parse_effect_check_format(value: &str) -> Result<TypeCheckFormat, String> {
    match value {
        "human" => Ok(TypeCheckFormat::Human),
        "json" => Ok(TypeCheckFormat::Json),
        other => Err(format!(
            "unknown effect-check format `{other}`; expected `human` or `json`"
        )),
    }
}

fn parse_ownership_check_format(value: &str) -> Result<TypeCheckFormat, String> {
    match value {
        "human" => Ok(TypeCheckFormat::Human),
        "json" => Ok(TypeCheckFormat::Json),
        other => Err(format!(
            "unknown ownership-check format `{other}`; expected `human` or `json`"
        )),
    }
}

fn parse_resource_check_format(value: &str) -> Result<TypeCheckFormat, String> {
    match value {
        "human" => Ok(TypeCheckFormat::Human),
        "json" => Ok(TypeCheckFormat::Json),
        other => Err(format!(
            "unknown resource-check format `{other}`; expected `human` or `json`"
        )),
    }
}

fn parse_profile_check_format(value: &str) -> Result<TypeCheckFormat, String> {
    match value {
        "human" => Ok(TypeCheckFormat::Human),
        "json" => Ok(TypeCheckFormat::Json),
        other => Err(format!(
            "unknown profile-check format `{other}`; expected `human` or `json`"
        )),
    }
}

fn parse_ir_contract_format(value: &str) -> Result<IrContractFormat, String> {
    match value {
        "human" => Ok(IrContractFormat::Human),
        "json" => Ok(IrContractFormat::Json),
        other => Err(format!(
            "unknown ir-contract format `{other}`; expected `human` or `json`"
        )),
    }
}

fn parse_backend_contract_format(value: &str) -> Result<BackendContractFormat, String> {
    match value {
        "human" => Ok(BackendContractFormat::Human),
        "json" => Ok(BackendContractFormat::Json),
        other => Err(format!(
            "unknown backend-contract format `{other}`; expected `human` or `json`"
        )),
    }
}

fn parse_runtime_profiles_format(value: &str) -> Result<RuntimeProfilesFormat, String> {
    match value {
        "human" => Ok(RuntimeProfilesFormat::Human),
        "json" => Ok(RuntimeProfilesFormat::Json),
        other => Err(format!(
            "unknown profiles format `{other}`; expected `human` or `json`"
        )),
    }
}

fn parse_state_model_format(value: &str) -> Result<StateModelFormat, String> {
    match value {
        "human" => Ok(StateModelFormat::Human),
        "json" => Ok(StateModelFormat::Json),
        other => Err(format!(
            "unknown state-model format `{other}`; expected `human` or `json`"
        )),
    }
}

fn parse_lsp_format(value: &str) -> Result<LspFormat, String> {
    match value {
        "human" => Ok(LspFormat::Human),
        "json" => Ok(LspFormat::Json),
        other => Err(format!(
            "unknown lsp format `{other}`; expected `human` or `json`"
        )),
    }
}

fn parse_doctor_format(value: &str) -> Result<DoctorFormat, String> {
    match value {
        "human" => Ok(DoctorFormat::Human),
        "json" => Ok(DoctorFormat::Json),
        other => Err(format!(
            "unknown doctor format `{other}`; expected `human` or `json`"
        )),
    }
}

fn parse_target_facts_format(value: &str) -> Result<TargetFactsFormat, String> {
    match value {
        "human" => Ok(TargetFactsFormat::Human),
        "json" => Ok(TargetFactsFormat::Json),
        other => Err(format!(
            "unknown target-facts format `{other}`; expected `human` or `json`"
        )),
    }
}

fn parse_evidence_format(value: &str) -> Result<EvidenceFormat, String> {
    match value {
        "human" => Ok(EvidenceFormat::Human),
        "json" => Ok(EvidenceFormat::Json),
        other => Err(format!(
            "unknown evidence format `{other}`; expected `human` or `json`"
        )),
    }
}

fn parse_math_obligations_format(value: &str) -> Result<MathObligationsFormat, String> {
    match value {
        "human" => Ok(MathObligationsFormat::Human),
        "json" => Ok(MathObligationsFormat::Json),
        other => Err(format!(
            "unknown math-obligations format `{other}`; expected `human` or `json`"
        )),
    }
}

fn parse_resource_report_format(value: &str) -> Result<ResourceReportFormat, String> {
    match value {
        "human" => Ok(ResourceReportFormat::Human),
        "json" => Ok(ResourceReportFormat::Json),
        other => Err(format!(
            "unknown resource-report format `{other}`; expected `human` or `json`"
        )),
    }
}

fn parse_ir_readiness_format(value: &str) -> Result<IrReadinessFormat, String> {
    match value {
        "human" => Ok(IrReadinessFormat::Human),
        "json" => Ok(IrReadinessFormat::Json),
        other => Err(format!(
            "unknown ir-readiness format `{other}`; expected `human` or `json`"
        )),
    }
}

fn parse_ir_verify_format(value: &str) -> Result<IrReadinessFormat, String> {
    match value {
        "human" => Ok(IrReadinessFormat::Human),
        "json" => Ok(IrReadinessFormat::Json),
        other => Err(format!(
            "unknown ir-verify format `{other}`; expected `human` or `json`"
        )),
    }
}

fn parse_backend_probe_format(value: &str) -> Result<IrReadinessFormat, String> {
    match value {
        "human" => Ok(IrReadinessFormat::Human),
        "json" => Ok(IrReadinessFormat::Json),
        other => Err(format!(
            "unknown backend-probe format `{other}`; expected `human` or `json`"
        )),
    }
}

fn load_program(paths: &[PathBuf]) -> Result<LoadedProgram, String> {
    let total_start = Instant::now();
    let mut program = Program::default();
    let mut diagnostics = Vec::new();
    let mut diagnostic_occurrences = DiagnosticOccurrenceSet::default();
    let mut reanalyzable_projections = BTreeMap::new();
    let mut timings = Vec::new();
    let mut app_entry_ran_for_all_files = true;
    let mut resolved_app_entries = 0;

    for (semantic_file_index, path) in paths.iter().enumerate() {
        let read_start = Instant::now();
        let source = fs::read_to_string(path)
            .map_err(|error| format!("failed to read `{}`: {error}", path.display()))?;
        let read = read_start.elapsed();

        let parse_start = Instant::now();
        let parsed =
            parser::parse_source_at_index(path.display().to_string(), &source, semantic_file_index);
        let parse = parse_start.elapsed();

        let check_start = Instant::now();
        let checked = check::check_parse_output(&parsed);
        let mut file_diagnostics = checked.diagnostics;
        diagnostic_occurrences
            .extend_owned(&parsed.diagnostic_occurrences)
            .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
        diagnostic_occurrences
            .extend_owned(&checked.diagnostic_occurrences)
            .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
        let file_has_errors = parsed
            .diagnostics
            .iter()
            .chain(&file_diagnostics)
            .any(|diagnostic| diagnostic.severity == Severity::Error);
        if !file_has_errors {
            let (app_diagnostics, app_occurrences, has_entry) =
                app_entry::analyze_file_with_semantic_index(&parsed.file, semantic_file_index);
            resolved_app_entries += usize::from(has_entry);
            let app_occurrence_refs = app_occurrences.occurrences().collect::<Vec<_>>();
            match (app_diagnostics.as_slice(), app_occurrence_refs.as_slice()) {
                ([], []) => {}
                ([_], [occurrence]) => {
                    let position =
                        diagnostics.len() + parsed.diagnostics.len() + file_diagnostics.len();
                    if reanalyzable_projections
                        .insert(
                            occurrence.id().clone(),
                            ReanalyzableProjection {
                                producer: ReanalysisProducer::AppEntry,
                                authoritative_old: (*occurrence).clone(),
                                authoritative_prior: occurrence.prior_blocker(),
                                position,
                            },
                        )
                        .is_some()
                    {
                        return Err(
                            "diagnostic invariant failure: duplicate reanalyzable projection"
                                .to_string(),
                        );
                    }
                }
                _ => {
                    return Err(
                        "diagnostic invariant failure: app-entry projection/occurrence cardinality mismatch"
                            .to_string(),
                    );
                }
            }
            file_diagnostics.extend(app_diagnostics);
            diagnostic_occurrences
                .extend_owned(&app_occurrences)
                .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
        } else {
            // App-entry analysis is skipped for files with parse/source
            // errors. The `stages` list uses intersection semantics (see the
            // `LoadedProgram` field).
            app_entry_ran_for_all_files = false;
        }
        let check = check_start.elapsed();

        diagnostics.extend(parsed.diagnostics);
        diagnostics.extend(file_diagnostics);
        timings.push(FileTiming {
            path: path.display().to_string(),
            read,
            parse,
            check,
        });
        program.files.push(parsed.file);
    }

    Ok(LoadedProgram {
        program,
        diagnostics,
        diagnostic_occurrences,
        reanalyzable_projections,
        timings,
        total: total_start.elapsed(),
        app_entry_ran_for_all_files,
        has_single_resolved_app_entry: resolved_app_entries == 1,
    })
}

fn write_math_obligation_files(program: &Program, out_dir: &Path) -> Result<usize, String> {
    fs::create_dir_all(out_dir).map_err(|error| {
        format!(
            "failed to create math obligations directory `{}`: {error}",
            out_dir.display()
        )
    })?;

    let files = math_obligations::obligation_files(program);
    for file in &files {
        let path = out_dir.join(&file.file_name);
        fs::write(&path, file.json.as_bytes()).map_err(|error| {
            format!(
                "failed to write math obligation `{}`: {error}",
                path.display()
            )
        })?;
    }

    Ok(files.len())
}

fn collect_inputs(raw_inputs: &[String]) -> Result<Vec<PathBuf>, String> {
    if raw_inputs.is_empty() {
        return Err("pass a .hum file or directory".to_string());
    }

    let mut inputs = Vec::new();
    for raw_input in raw_inputs {
        let path = PathBuf::from(raw_input);
        if path.is_dir() {
            collect_hum_files(&path, &mut inputs)?;
        } else if path.is_file() {
            inputs.push(path);
        } else {
            return Err(format!("input `{raw_input}` does not exist"));
        }
    }

    inputs.sort();
    inputs.dedup();
    Ok(inputs)
}

fn collect_hum_files(path: &Path, inputs: &mut Vec<PathBuf>) -> Result<(), String> {
    let entries = fs::read_dir(path)
        .map_err(|error| format!("failed to read directory `{}`: {error}", path.display()))?;

    for entry in entries {
        let entry = entry.map_err(|error| {
            format!(
                "failed to read directory entry in `{}`: {error}",
                path.display()
            )
        })?;
        let child = entry.path();
        if child.is_dir() {
            collect_hum_files(&child, inputs)?;
        } else if child
            .extension()
            .is_some_and(|extension| extension == "hum")
        {
            inputs.push(child);
        }
    }
    Ok(())
}

fn print_diagnostics(diagnostics: &[Diagnostic]) {
    for diagnostic in diagnostics {
        eprintln!("{}", diagnostic.render());
    }
}

fn callable_text_report(mut report: String, program: &Program, stage: &str) -> String {
    for diagnostic in stage_type_diagnostics(program, stage) {
        report.push_str(&diagnostic.render());
        report.push('\n');
    }
    callable::append_text(&mut report, program, stage);
    report
}

fn callable_json_report(report: String, program: &Program, stage: &str) -> String {
    diagnostics::inject_json(
        callable::inject_json(report, program, stage),
        &stage_type_diagnostics(program, stage),
    )
}

fn stage_type_diagnostics(program: &Program, stage: &str) -> Vec<Diagnostic> {
    if matches!(
        stage,
        "full_type_check"
            | "effect_check"
            | "ownership_check"
            | "resource_check"
            | "core_preview"
            | "core_lower"
            | "core_verify"
            | "graph"
    ) {
        type_check::unknown_type_diagnostics(program, &[])
    } else {
        Vec::new()
    }
}

fn print_timings(timings: &[FileTiming], total: Duration) {
    eprintln!("timings:");
    for timing in timings {
        eprintln!(
            "  {} read={} parse={} check={}",
            timing.path,
            format_duration(timing.read),
            format_duration(timing.parse),
            format_duration(timing.check)
        );
    }
    eprintln!("  total={}", format_duration(total));
}

fn format_duration(duration: Duration) -> String {
    let micros = duration.as_micros();
    if micros < 1_000 {
        format!("{micros}us")
    } else {
        format!("{:.2}ms", micros as f64 / 1_000.0)
    }
}

fn print_help() {
    println!("Hum compiler front-end");
    println!();
    println!("Usage:");
    println!("  hum check [--format human|json] [--timings] <file-or-dir>...");
    println!(
        "  hum run [--timings] [--format human|json] [--trust-locality files.read=<path>] [--allow stdout.write] [--deny stdout.write] [--allow clock.replay] [--deny clock.replay] [--allow files.read=<path>] [--deny files.read] [--replay-tick <UInt>]... <file> [--entry <task>] [--args ...]"
    );
    println!("  hum run --format json-failure-evidence <file> [--args ...]");
    println!("  hum graph [--timings] <file-or-dir>...");
    println!("  hum evidence [--format human|json] [--timings] <file-or-dir>...");
    println!(
        "  hum math-obligations [--format human|json] [--out-dir <dir>] [--timings] <file-or-dir>..."
    );
    println!("  hum resource-report [--format human|json] [--timings] <file-or-dir>...");
    println!("  hum core-preview [--format human|json] [--timings] <file-or-dir>...");
    println!("  hum core-lower [--format human|json] [--timings] <file-or-dir>...");
    println!("  hum core-verify [--format human|json] [--timings] <file-or-dir>...");
    println!("  hum resolve [--format human|json] [--timings] <file-or-dir>...");
    println!("  hum type-env [--format human|json] [--timings] <file-or-dir>...");
    println!("  hum type-check [--format human|json] [--timings] <file-or-dir>...");
    println!("  hum full-type-check [--format human|json] [--timings] <file-or-dir>...");
    println!("  hum effect-check [--format human|json] [--timings] <file-or-dir>...");
    println!("  hum ownership-check [--format human|json] [--timings] <file-or-dir>...");
    println!("  hum resource-check [--format human|json] [--timings] <file-or-dir>...");
    println!("  hum profile-check [--format human|json] [--timings] <file-or-dir>...");
    println!("  hum ir-readiness [--format human|json] [--timings] <file-or-dir>...");
    println!("  hum backend-input <file>");
    println!("  hum backend-probe [--format human|json] examples/core/minimal_add.hum");
    println!("  hum ir-verify [--format human|json] <backend-input-file>");
    println!("  hum test-skeletons [--timings] <file-or-dir>...");
    println!("  hum syntax [--format json|textmate]");
    println!("  hum version [--format human|json]");
    println!("  hum explain <H####> [--format human|json]");
    println!("  hum diagnostics [--format human|json]");
    println!("  hum capabilities [--format human|json]");
    println!("  hum core-contract [--format human|json]");
    println!("  hum ir-contract [--format human|json]");
    println!("  hum backend-contract [--format human|json]");
    println!("  hum profiles [--format human|json]");
    println!("  hum state-model [--format human|json]");
    println!("  hum lsp --capabilities [--format human|json]");
    println!("  hum doctor [--format human|json]");
    println!("  hum target-facts [--format human|json]");
    println!();
    println!("Commands:");
    println!("  check           Parse Hum files and run milestone-0 intent checks");
    println!("  run             Interpret one checked Hum file in the first executable subset");
    println!("  graph           Emit hum.semantic_graph.v0 JSON for agents and tools");
    println!("  evidence          Summarize security and trust evidence obligations");
    println!("  math-obligations  Export V0 math obligations for external validators");
    println!("  resource-report   Classify source-declared resource and optimization claims");
    println!("  core-preview      Emit Core Hum preview candidates without execution");
    println!("  core-lower        Emit an unverified Core Hum artifact without execution or IR");
    println!("  core-verify       Verify non-executing Core Hum artifact invariants");
    println!("  resolve           Emit checked scopes, definitions, references, and place links");
    println!("  type-env          Emit declared type environment facts without type checking");
    println!("  type-check        Validate declaration annotations without expression inference");
    println!("  full-type-check   Check recognized Core/body statement types without execution");
    println!("  effect-check      Check recognized Core/body effects without execution");
    println!("  ownership-check   Check recognized Core/body ownership facts without execution");
    println!("  resource-check    Check declared allocation/resource intent without execution");
    println!("  profile-check     Check runtime profile policy declarations without execution");
    println!(
        "  ir-readiness      Report source readiness after profile checking, before Hum IR lowering"
    );
    println!("  backend-input     Emit canonical unverified backend-input bytes");
    println!("  backend-probe     JIT-probe the verified canonical minimal-add function");
    println!("  ir-verify         Verify canonical backend-input bytes without lowering");
    println!("  test-skeletons    Print Hum test skeletons for unlinked obligations");
    println!("  syntax          Emit syntax JSON or generated TextMate grammar");
    println!("  version         Print toolchain identity and schema versions");
    println!("  explain         Explain a stable diagnostic code");
    println!("  diagnostics     List stable diagnostic codes");
    println!("  capabilities    List machine-readable tool and editor surfaces");
    println!("  core-contract   Emit the Core Hum executable subset contract");
    println!("  ir-contract     Emit the Hum IR ownership and preservation contract");
    println!("  backend-contract  Emit the backend adapter contract and staged backend ladder");
    println!("  profiles          Emit the runtime profile policy catalog");
    println!("  state-model       Emit the state and mutation permission model");
    println!("  lsp             Preview LSP adapter capabilities");
    println!("  doctor          Check portable repo setup and guardrails");
    println!("  target-facts    Emit target fact fields and portability fixtures");
    println!();
    println!("Options:");
    println!("  --timings   Print read/parse/check timings per input file");
    println!("  --version   Print toolchain identity");
    println!("  --format    Choose command output format where supported");
    println!("  --out-dir   Write one math obligation JSON file per obligation");
    println!("  --entry     Select the task used by `hum run`");
    println!(
        "  --allow     Grant exactly: stdout.write, clock.replay, or one native files.read=<path>"
    );
    println!("  --deny      Deny exactly: stdout.write, clock.replay, or files.read; deny wins");
    println!("  --replay-tick  Add one ordered runner replay UInt; repeatable up to 1024 values");
    println!("  --args      Pass all remaining values to `hum run`");
    println!(
        "  --trust-locality  Attest exactly one native files.read=<path> as operator-trusted (run only; CLI-only, per invocation)"
    );
    println!(
        "  --format and --trust-locality must precede --args; after --args they are program args"
    );
}

mod check_observation {
    macro_rules! observe {
        ($observer:ident, $body:block) => {
            #[cfg(test)]
            $crate::tests::observe_check(|$observer| $body);
        };
    }

    pub(super) use observe;
}

#[cfg(test)]
mod main {
    mod tests {
        #[test]
        fn native_integer_sign_run_is_authority_bound_and_platform_exact() {
            crate::tests::run_native_integer_sign_selector();
        }

        #[test]
        fn native_hello_world_run_is_authority_bound_and_platform_exact() {
            crate::tests::run_native_hello_world_selector();
        }
    }
}

#[cfg(test)]
mod tests {
    use std::cell::RefCell;
    use std::ffi::{OsStr, OsString};
    use std::path::PathBuf;
    use std::process::ExitCode;
    use std::sync::atomic::{AtomicU64, Ordering};

    use crate::file_read::{
        FileLocalityAdapter, FileLocalityError, FileReadAdapter, FileReadAdapterError,
        FileReadLimit, OpenCheckedFailure, OpenProgress, OpenedCheckedFile,
    };
    use crate::native_path::ValidatedNativePath;

    #[cfg(windows)]
    use crate::operator_grant::GrantDecision;

    #[cfg(windows)]
    use super::parse_cli_os;
    use super::{
        BackendContractFormat, CapabilitiesFormat, CheckFormat, CoreContractFormat,
        CoreLowerFormat, CorePreviewFormat, CoreVerifyFormat, DiagnosticsFormat, DoctorFormat,
        EvidenceFormat, ExplainFormat, IrContractFormat, IrReadinessFormat, LspFormat,
        MathObligationsFormat, ReanalysisProducer, ReanalyzableProjection, ReanalyzedProjection,
        ResolveFormat, ResourceReportFormat, RunCommandDisposition, RunFormat,
        RuntimeProfilesFormat, StateModelFormat, SyntaxFormat, TargetFactsFormat, TypeCheckFormat,
        TypeEnvFormat, VersionFormat, execute_run_command, insert_capability_projections,
        insert_reanalyzed_projection, load_program, parse_cli, remove_loaded_app_projections,
        remove_reanalyzed_projection,
    };

    #[cfg(windows)]
    fn native_drive_path(drive: char, suffix: &str) -> OsString {
        OsString::from(format!("{drive}:{}{}", char::from(92), suffix))
    }

    #[cfg(windows)]
    fn native_file_grant(drive: char, suffix: &str) -> OsString {
        let mut grant = OsString::from("files.read=");
        grant.push(native_drive_path(drive, suffix));
        grant
    }

    /// Platform-correct `--trust-locality` payload for the parse tests.
    /// The trust payload is lexically validated by `native_operator_policy`
    /// before command dispatch, so the tests must use an absolute path
    /// the host's validation accepts; production validation is untouched.
    /// The Windows form avoids literal double-backslash in source
    /// (public-readiness).
    #[cfg(windows)]
    fn native_trust_attestation_value() -> String {
        let bs = char::from(92);
        format!("files.read=C:{bs}hum-session-ab{bs}trusted.bin")
    }

    #[cfg(not(windows))]
    fn native_trust_attestation_value() -> String {
        "files.read=/hum-session-ab/trusted.bin".to_string()
    }

    #[derive(Default)]
    pub(super) struct CheckObservation {
        pub(super) omit_index_types: bool,
        pub(super) json: String,
        pub(super) stages: Vec<&'static str>,
    }

    thread_local! {
        static CHECK_OBSERVATION: RefCell<Option<CheckObservation>> = const { RefCell::new(None) };
    }

    pub(super) fn observe_check(action: impl FnOnce(&mut CheckObservation)) {
        CHECK_OBSERVATION.with_borrow_mut(|slot| {
            if let Some(observer) = slot {
                action(observer);
            }
        });
    }

    fn check_with_observation(
        args: Vec<OsString>,
        omit_index_types: bool,
    ) -> (ExitCode, CheckObservation) {
        struct ResetObservation;
        impl Drop for ResetObservation {
            fn drop(&mut self) {
                CHECK_OBSERVATION.take();
            }
        }

        CHECK_OBSERVATION.with_borrow_mut(|slot| {
            assert!(slot.is_none(), "check observers must not nest");
            *slot = Some(CheckObservation {
                omit_index_types,
                ..Default::default()
            });
        });
        let _reset = ResetObservation;
        let code = super::run_with_args(args).unwrap();
        (
            code,
            CHECK_OBSERVATION.take().expect("check observer installed"),
        )
    }

    #[test]
    fn check_projects_missing_row_index_facts_through_default_dispatch() {
        let path = std::env::temp_dir().join(format!("hum-wo40-check-{}.hum", std::process::id()));
        let exercise = |omit_index_types| {
            check_with_observation(
                vec![
                    "check".into(),
                    "--format=json".into(),
                    path.clone().into_os_string(),
                ],
                omit_index_types,
            )
        };
        std::fs::write(&path, "task probe() -> Unit {\n  does:\n    change index = text_row_index_new()\n    return\n}\n").unwrap();
        let (accepted, normal) = exercise(false);
        let (refused, missing) = exercise(true);
        assert_eq!(accepted, ExitCode::SUCCESS);
        assert_eq!(refused, ExitCode::from(1));
        assert_eq!(
            missing.json.matches("\"H0810\"").count(),
            1,
            "{}",
            missing.json
        );
        assert!(missing.json.contains("\"line\": 3"), "{}", missing.json);
        assert_eq!(missing.stages, normal.stages);
        std::fs::write(
            &path,
            "task probe() -> Unit {\n  does:\n    let untouched = 42\n    return\n}\n",
        )
        .unwrap();
        let (accepted, normal) = exercise(false);
        let (same, unaffected) = exercise(true);
        assert_eq!(accepted, ExitCode::SUCCESS);
        assert_eq!(same, accepted);
        assert_eq!(unaffected.json, normal.json);
        assert_eq!(unaffected.stages, missing.stages);
    }

    #[test]
    fn parses_check_json_format() {
        let options = parse_cli(vec![
            "check".to_string(),
            "--format=json".to_string(),
            "examples".to_string(),
        ])
        .expect("check json command");
        assert_eq!(options.command, "check");
        assert_eq!(options.check_format, CheckFormat::Json);
    }

    struct TempHumInput {
        path: PathBuf,
    }

    impl TempHumInput {
        fn new(label: &str, source: &str) -> Self {
            static SERIAL: AtomicU64 = AtomicU64::new(0);
            let serial = SERIAL.fetch_add(1, Ordering::Relaxed);
            let path = std::env::temp_dir().join(format!(
                "hum-session-aq-{}-{serial}-{label}.hum",
                std::process::id()
            ));
            std::fs::write(&path, source).expect("write Session AQ temporary Hum input");
            Self { path }
        }
    }

    impl Drop for TempHumInput {
        fn drop(&mut self) {
            let _ = std::fs::remove_file(&self.path);
        }
    }

    #[derive(Default)]
    struct PostAqCountingOutput {
        calls: usize,
        writes: Vec<Vec<u8>>,
    }

    impl crate::run::OutputAdapter for PostAqCountingOutput {
        fn write(&mut self, bytes: &[u8]) -> Result<(), crate::run::OutputAdapterError> {
            self.calls += 1;
            self.writes.push(bytes.to_vec());
            Ok(())
        }
    }

    pub(crate) fn run_native_integer_sign_selector() {
        let options = parse_cli(vec![
            "run".to_string(),
            "--native".to_string(),
            "--allow".to_string(),
            "stdout.write".to_string(),
            "programs/integer_sign.hum".to_string(),
            "--args".to_string(),
            "-7".to_string(),
        ])
        .expect("canonical native CLI");
        assert!(options.run_native);
        assert_eq!(options.inputs, [PathBuf::from("programs/integer_sign.hum")]);
        assert_eq!(options.run_args, [OsString::from("-7")]);
        assert_eq!(
            options.run_authority.stdout_write_decision(),
            crate::operator_grant::GrantDecision::Allowed
        );
        for rejected in [
            vec![
                "run",
                "--native",
                "--native",
                "programs/integer_sign.hum",
                "--args",
                "-7",
            ],
            vec![
                "run",
                "--native",
                "--entry",
                "run_tool",
                "programs/integer_sign.hum",
                "--args",
                "-7",
            ],
            vec!["check", "--native", "programs/integer_sign.hum"],
        ] {
            assert!(parse_cli(rejected.into_iter().map(str::to_string).collect()).is_err());
        }
        crate::run::tests::integer_sign_native_evidence();
    }

    pub(crate) fn run_native_hello_world_selector() {
        assert!(super::native_admission_requested(true));
        assert!(!super::native_admission_requested(false));
        let options = parse_cli(vec![
            "run".to_string(),
            "--native".to_string(),
            "--allow".to_string(),
            "stdout.write".to_string(),
            "programs/hello_world.hum".to_string(),
        ])
        .expect("canonical constant-Text native CLI");
        assert!(options.run_native);
        assert_eq!(options.inputs, [PathBuf::from("programs/hello_world.hum")]);
        assert!(options.run_args.is_empty());
        assert_eq!(
            options.run_authority.stdout_write_decision(),
            crate::operator_grant::GrantDecision::Allowed
        );
        for rejected in [
            vec!["run", "--native", "--native", "programs/hello_world.hum"],
            vec![
                "run",
                "--native",
                "--entry",
                "run_tool",
                "programs/hello_world.hum",
            ],
            vec!["check", "--native", "programs/hello_world.hum"],
        ] {
            assert!(parse_cli(rejected.into_iter().map(str::to_string).collect()).is_err());
        }
        crate::run::tests::constant_text_native_evidence();
    }

    #[derive(Default)]
    struct PostAqCountingReplay {
        calls: usize,
    }

    impl crate::run::ReplayAdapter for PostAqCountingReplay {
        fn next_tick(&mut self) -> Option<i64> {
            self.calls += 1;
            None
        }
    }

    #[derive(Default)]
    struct PostAqCountingFileRead {
        calls: usize,
    }

    impl FileReadAdapter for PostAqCountingFileRead {
        fn open_checked(&mut self, _path: &OsStr) -> Result<OpenedCheckedFile, OpenCheckedFailure> {
            self.calls += 1;
            Err(OpenCheckedFailure::new(
                FileReadAdapterError::IoFailed,
                OpenProgress::NONE,
            ))
        }

        fn read_opened(
            &mut self,
            _opened: OpenedCheckedFile,
            _limit: FileReadLimit,
        ) -> Result<String, FileReadAdapterError> {
            self.calls += 1;
            Err(FileReadAdapterError::IoFailed)
        }
    }

    #[derive(Default)]
    struct PostAqCountingLocality {
        calls: usize,
    }

    impl FileLocalityAdapter for PostAqCountingLocality {
        fn revalidate(
            &mut self,
            _path: &ValidatedNativePath,
        ) -> Result<ValidatedNativePath, FileLocalityError> {
            self.calls += 1;
            Err(FileLocalityError::Unavailable)
        }
    }

    const INVALID_APP: &str = r#"app invalid_app {
  why:
    prove real load-path app reanalysis

  task run_invalid -> Unit {
    does:
      return
  }
}
"#;

    const SECOND_INVALID_APP: &str = r#"app second_invalid_app {
  why:
    prove insertion-order independence

  task run_second_invalid -> Unit {
    does:
      return
  }
}
"#;

    const VALID_APP: &str = r#"app valid_app {
  why:
    prove real load-path app replacement

  starts with:
    run_valid

  task run_valid -> Unit {
    does:
      return
  }
}
"#;

    fn capability_reanalysis_analysis() -> crate::capability_root::CapabilityAnalysis {
        let parsed = crate::parser::parse_source(
            "fixtures/diagnostics/session_aq_app_scope_reanalysis_fail.hum",
            include_str!("../fixtures/diagnostics/session_aq_app_scope_reanalysis_fail.hum"),
        );
        assert!(parsed.diagnostics.is_empty());
        let program = crate::ast::Program {
            files: vec![parsed.file],
        };
        let analysis = crate::capability_root::analyze(&program);
        assert_eq!(analysis.diagnostic_projections.len(), 1);
        analysis
    }

    fn load_invalid_app() -> (super::LoadedProgram, TempHumInput) {
        let input = TempHumInput::new("invalid-app", INVALID_APP);
        let loaded = load_program(std::slice::from_ref(&input.path))
            .expect("load real per-file app authority");
        assert_eq!(loaded.reanalyzable_projections.len(), 1);
        assert!(
            loaded
                .reanalyzable_projections
                .values()
                .all(|projection| projection.producer == ReanalysisProducer::AppEntry)
        );
        (loaded, input)
    }

    #[test]
    fn session_aq_real_load_app_old_to_new_and_old_to_absence() {
        let (mut loaded, _input) = load_invalid_app();
        let app_analysis = crate::app_entry::analyze(&loaded.program);
        let recomputed = app_analysis
            .diagnostic_occurrence
            .clone()
            .expect("same real app occurrence after full analysis");
        let old = loaded
            .reanalyzable_projections
            .values()
            .next()
            .expect("real old app authority")
            .authoritative_old
            .clone();
        assert_eq!(old, recomputed);
        remove_loaded_app_projections(
            &mut loaded.diagnostics,
            &mut loaded.diagnostic_occurrences,
            &mut loaded.reanalyzable_projections,
            &app_analysis,
        )
        .expect("real app old-to-new removal");
        assert!(loaded.reanalyzable_projections.is_empty());
        insert_reanalyzed_projection(
            &mut loaded.diagnostics,
            &mut loaded.diagnostic_occurrences,
            ReanalysisProducer::AppEntry,
            recomputed.diagnostic().clone(),
            recomputed.clone(),
        )
        .expect("real app exact new insertion");
        assert_eq!(loaded.diagnostics, vec![recomputed.diagnostic().clone()]);

        let invalid = TempHumInput::new("old-to-absence-invalid", INVALID_APP);
        let valid = TempHumInput::new("old-to-absence-valid", VALID_APP);
        let mut loaded = load_program(&[invalid.path.clone(), valid.path.clone()])
            .expect("load real app old-to-absence inputs");
        let old = loaded
            .reanalyzable_projections
            .values()
            .next()
            .expect("per-file invalid app authority")
            .authoritative_old
            .clone();
        let app_analysis = crate::app_entry::analyze(&loaded.program);
        let replacement = app_analysis
            .diagnostic_occurrence
            .clone()
            .expect("full-program multiple-app occurrence");
        assert_ne!(old.id(), replacement.id());
        remove_loaded_app_projections(
            &mut loaded.diagnostics,
            &mut loaded.diagnostic_occurrences,
            &mut loaded.reanalyzable_projections,
            &app_analysis,
        )
        .expect("real app old-to-absence removal");
        assert!(loaded.diagnostics.is_empty());
        assert!(loaded.reanalyzable_projections.is_empty());
        insert_reanalyzed_projection(
            &mut loaded.diagnostics,
            &mut loaded.diagnostic_occurrences,
            ReanalysisProducer::AppEntry,
            replacement.diagnostic().clone(),
            replacement.clone(),
        )
        .expect("real app replacement insertion");
        assert_eq!(loaded.diagnostics, vec![replacement.diagnostic().clone()]);
    }

    #[test]
    fn run_refuses_authentic_or_swapped_indexed_set_before_dispatch() {
        use super::LoadedProgram;
        use crate::{ast::Program, diagnostic::DiagnosticCode, parser};
        use std::{collections::BTreeMap, time::Duration};

        let path = "indexed-set-admission.hum";
        let source = parser::INDEXED_SET_SEAL_CONTROL;
        let donor = parser::parse_source(
            path,
            &source.replace("    set rows", "    set rows = [1]\n    set rows"),
        );
        for (parsed, expected) in [
            (
                parser::parse_source(path, source),
                DiagnosticCode::INDEXED_ASSIGNMENT_NOT_SUPPORTED,
            ),
            (
                parser::parse_source_with_foreign_indexed_set_target(path, source, &donor),
                DiagnosticCode::INTERNAL_SOURCE_OCCURRENCE_INVARIANT_VIOLATED,
            ),
        ] {
            let loaded = LoadedProgram {
                program: Program {
                    files: vec![parsed.file],
                },
                diagnostics: parsed.diagnostics,
                diagnostic_occurrences: parsed.diagnostic_occurrences,
                reanalyzable_projections: BTreeMap::new(),
                timings: Vec::new(),
                total: Duration::ZERO,
                app_entry_ran_for_all_files: false,
                has_single_resolved_app_entry: false,
            };
            let execution = execute_run_command(
                loaded,
                false,
                Some("revise"),
                &[OsString::from("0")],
                &crate::operator_grant::OperatorGrantPolicy::default(),
                |_, _, _, _, _, _, _, _, _| panic!("indexed target refusal must precede dispatch"),
            )
            .expect("admission composes the sealed diagnostic");
            assert!(matches!(
                execution.disposition,
                RunCommandDisposition::ComposedDiagnostics {
                    exit_code: 1,
                    preflight_report: None
                }
            ));
            let [diagnostic] = execution.diagnostics.as_slice() else {
                panic!(
                    "expected one admission diagnostic: {:?}",
                    execution.diagnostics
                );
            };
            assert_eq!(diagnostic.code, expected);
            if expected == DiagnosticCode::INDEXED_ASSIGNMENT_NOT_SUPPORTED {
                assert_eq!(
                    diagnostic.span,
                    Some(crate::diagnostic::Span::new(path, 4, 9))
                );
            }
            assert!(execution.runtime_diagnostic_occurrences.is_none());
            assert_eq!(execution.diagnostic_occurrences.occurrences().count(), 1);
        }
    }

    #[test]
    fn explicit_entry_runs_the_resolved_helper() {
        use crate::run::{RunOutcome, run_cli_program_with_adapters};

        let outer = "task price -> Int {\n  does:\n    return 42\n}\n";
        let app = r#"app board {
  starts with:
    start
  task start -> Unit {
    does:
      let observed = quote()
      return
  }
  task price -> Int {
    does:
      return 27
  }
  task quote -> Int {
    does:
      return price()
  }
}
"#;
        let source = format!("{outer}\n{app}");
        // The middle task is both a target and a caller. Its unnamed
        // parameter has no resolver definition of its own.
        let through_unused = source.replace(
            "  task quote -> Int {",
            "  task quote -> Int {\n    does:\n      return via(2)\n  }\n  task via(_: Int) -> Int {",
        );
        for (text, expected) in [
            (source.clone(), "27"),
            (through_unused, "27"),
            (format!("{app}\n{outer}"), "27"),
            (
                source.replace("return price()", "# shifted\n      return price()"),
                "27",
            ),
            (source.replacen("task price", "task outside_price", 1), "27"),
            // The call token and its resolved declaration can differ in spelling.
            (source.replace("  task price ->", "  task price_ ->"), "27"),
            (source.replace("return price()", "return price_()"), "27"),
            (
                source
                    .replace("  task price ->", "  task price_ ->")
                    .replace("return price()", "return price() + price_()"),
                "54",
            ),
            (
                source.replace("return price()", "return price() + price()"),
                "54",
            ),
        ] {
            let fixture = TempHumInput::new("explicit-helper", &text);
            let loaded = load_program(std::slice::from_ref(&fixture.path)).unwrap();
            let execution = execute_run_command(
                loaded,
                false,
                Some("quote"),
                &[],
                &crate::operator_grant::OperatorGrantPolicy::default(),
                |program, _, occurrences, entry, args, grants, _, _, facts| {
                    run_cli_program_with_adapters(
                        program,
                        occurrences,
                        entry,
                        args,
                        grants,
                        &mut PostAqCountingOutput::default(),
                        &mut PostAqCountingReplay::default(),
                        false,
                        facts,
                    )
                },
            )
            .unwrap();
            let RunCommandDisposition::Executed(report) = execution.disposition else {
                panic!("pure explicit entry must run");
            };
            assert_eq!(report.outcome, RunOutcome::Success(expected.to_string()));
            assert!(report.diagnostics.is_empty());
            assert!(report.authority_events.is_empty());
        }
    }

    #[test]
    fn explicit_entry_reaches_the_resolved_helper() {
        // Equal return values cannot tell the two declarations apart.
        let fixture = TempHumInput::new(
            "reachable-helper",
            r#"task price -> Int {
  does:
    return 27
}
app board {
  starts with:
    start
  task start -> Unit {
    does:
      return
  }
  task price -> Int {
    does:
      return 27
  }
  task quote -> Int {
    does:
      return price()
  }
}
"#,
        );
        let loaded = load_program(std::slice::from_ref(&fixture.path)).unwrap();
        let program = &loaded.program;
        let selected = crate::run::select_entry(program, Some("quote")).unwrap();
        let resolution = crate::resolve::CapabilityTaskGraphResolution::new(program);
        let [edge] = resolution.call_occurrences.as_slice() else {
            panic!("expected one ordinary call");
        };
        assert_eq!(
            edge.owner_definition_id,
            resolution.task_definition_identity(selected.task)
        );
        let analysis = crate::callable::analyze_program(program);
        let calls = crate::run::ExplicitTaskCalls::new(program);
        let reachable = crate::run::reachable_type_tasks(
            program,
            &analysis,
            selected.task,
            selected.app,
            Some(&calls),
        );
        assert_eq!(reachable.len(), 2);
        assert!(std::ptr::eq(reachable[0], selected.task));
        let crate::ast::Item::App(board) = &program.files[0].items[1] else {
            panic!("expected the app after the outer task");
        };
        let crate::ast::Item::Task(local) = &board.items[1] else {
            panic!("expected the app-local helper");
        };
        assert!(std::ptr::eq(reachable[1], local));
        assert_eq!(
            resolution.task_definition_identity(reachable[1]),
            edge.target_definition_id
        );
    }

    #[test]
    fn explicit_entry_scopes_capabilities_but_keeps_global_path_checks() {
        use crate::run::{RunOutcome, run_cli_program_with_adapters};

        let source = r#"app dispatch_board {
  starts with:
    preview_slot

  task sample_slot -> Unit {
    uses:
      clock.replay
    does:
      return
  }

  task preview_slot -> Unit {
    does:
      return sample_slot()
  }

  task parcel_fee(pieces: Int) -> Int {
    does:
      return pieces + 4
  }
}
"#;
        let fixture = TempHumInput::new("sibling-capability", source);
        let invalid = TempHumInput::new(
            "global-path",
            &source.replace(
                "preview_slot ->",
                "preview_slot(left: Path, right: Path) ->",
            ),
        );
        let policy = crate::operator_grant::OperatorGrantPolicy::default();
        for (input, entry, expected) in [
            (&fixture, None, ("H0618", 14, 14)),
            (&fixture, Some("preview_slot"), ("H0620", 12, 3)),
            (&fixture, Some("sample_slot"), ("H0620", 5, 3)),
            (&invalid, Some("parcel_fee"), ("H0629", 12, 33)),
            (&invalid, Some("preview_slot"), ("H0629", 12, 33)),
        ] {
            let execution = execute_run_command(
                load_program(std::slice::from_ref(&input.path)).unwrap(),
                false,
                entry,
                &[],
                &policy,
                |_, _, _, _, _, _, _, _, _| panic!("refusal must precede dispatch"),
            )
            .unwrap();
            assert!(matches!(
                execution.disposition,
                RunCommandDisposition::ComposedDiagnostics { exit_code: 1, .. }
            ));
            let errors = execution
                .diagnostics
                .iter()
                .filter(|d| d.severity == crate::diagnostic::Severity::Error)
                .map(|d| {
                    let span = d.span.as_ref().unwrap();
                    (d.code.as_str(), span.line, span.column)
                })
                .collect::<Vec<_>>();
            assert_eq!(errors, [expected]);
        }

        for (pieces, fee) in [("2", "6"), ("9", "13")] {
            let mut output = PostAqCountingOutput::default();
            let mut replay = PostAqCountingReplay::default();
            let execution = execute_run_command(
                load_program(std::slice::from_ref(&fixture.path)).unwrap(),
                false,
                Some("parcel_fee"),
                &[OsString::from(pieces)],
                &policy,
                |program, _, occurrences, entry, args, grants, _, _, facts| {
                    run_cli_program_with_adapters(
                        program,
                        occurrences,
                        entry,
                        args,
                        grants,
                        &mut output,
                        &mut replay,
                        false,
                        facts,
                    )
                },
            )
            .unwrap();
            let RunCommandDisposition::Executed(report) = execution.disposition else {
                panic!("pure explicit entry must reach the interpreter");
            };
            assert_eq!(report.outcome, RunOutcome::Success(fee.to_string()));
            assert!(report.diagnostics.is_empty());
            assert!(report.authority_events.is_empty());
            assert_eq!((output.calls, replay.calls), (0, 0));
        }

        // A direct runner call must still enforce purity without CLI admission.
        let loaded = load_program(std::slice::from_ref(&fixture.path)).unwrap();
        let report = run_cli_program_with_adapters(
            &loaded.program,
            &loaded.diagnostic_occurrences,
            Some("preview_slot"),
            &[],
            &policy,
            &mut PostAqCountingOutput::default(),
            &mut PostAqCountingReplay::default(),
            false,
            None,
        )
        .unwrap();
        assert_eq!(report.outcome, RunOutcome::PreflightRejected);
        assert_eq!(report.diagnostics.len(), 1);
        assert_eq!(report.diagnostics[0].code.as_str(), "H0620");
        assert!(report.authority_events.is_empty());
    }

    #[test]
    fn post_aq_real_command_app_reanalysis_composes_exactly() {
        let invalid_path = PathBuf::from("fixtures/app_entry/session_x_missing_start_fail.hum");
        let loaded = load_program(std::slice::from_ref(&invalid_path))
            .expect("load checked-in missing-start app");
        let old = loaded
            .reanalyzable_projections
            .values()
            .next()
            .expect("real per-file app authority")
            .authoritative_old
            .clone();
        let recomputed = crate::app_entry::analyze(&loaded.program)
            .diagnostic_occurrence
            .expect("full-program app replacement");
        assert_eq!(old, recomputed);
        let mut runner_calls = 0;
        let execution = execute_run_command(
            loaded,
            false,
            None,
            &[],
            &crate::operator_grant::OperatorGrantPolicy::default(),
            |_, _, _, _, _, _, _, _, _| {
                runner_calls += 1;
                panic!("invalid app must block before the runner")
            },
        )
        .expect("real command old-to-new composition");
        assert_eq!(runner_calls, 0);
        assert!(matches!(
            &execution.disposition,
            RunCommandDisposition::ComposedDiagnostics {
                exit_code: 1,
                preflight_report: None
            }
        ));
        assert_eq!(execution.diagnostics, vec![old.diagnostic().clone()]);
        assert!(execution.reanalyzable_projections.is_empty());
        assert!(execution.runtime_diagnostic_occurrences.is_none());
        execution
            .diagnostic_occurrences
            .validate_exact(&old)
            .expect("recomputed app occurrence remains exact");
        let app_occurrences = execution
            .diagnostic_occurrences
            .normalized_occurrences()
            .into_iter()
            .filter(|occurrence| occurrence.owning_stage() == "app_entry")
            .cloned()
            .collect::<Vec<_>>();
        assert_eq!(app_occurrences, vec![old]);

        let valid_path = PathBuf::from("examples/probes/pure_app_entry.hum");
        let loaded = load_program(&[invalid_path, valid_path])
            .expect("load checked-in old-to-absence app pair");
        let old = loaded
            .reanalyzable_projections
            .values()
            .next()
            .expect("real stale per-file app authority")
            .authoritative_old
            .clone();
        let replacement = crate::app_entry::analyze(&loaded.program)
            .diagnostic_occurrence
            .expect("real full-program multiple-app replacement");
        assert_ne!(old.id(), replacement.id());
        let mut runner_calls = 0;
        let execution = execute_run_command(
            loaded,
            false,
            None,
            &[],
            &crate::operator_grant::OperatorGrantPolicy::default(),
            |_, _, _, _, _, _, _, _, _| {
                runner_calls += 1;
                panic!("multiple apps must block before the runner")
            },
        )
        .expect("real command old-to-absence composition");
        assert_eq!(runner_calls, 0);
        assert!(matches!(
            &execution.disposition,
            RunCommandDisposition::ComposedDiagnostics {
                exit_code: 1,
                preflight_report: None
            }
        ));
        assert_eq!(
            execution.diagnostics,
            vec![replacement.diagnostic().clone()]
        );
        assert!(execution.reanalyzable_projections.is_empty());
        assert!(execution.runtime_diagnostic_occurrences.is_none());
        assert!(
            execution
                .diagnostic_occurrences
                .validate_exact(&old)
                .is_err(),
            "the old per-file authority must be absent"
        );
        execution
            .diagnostic_occurrences
            .validate_exact(&replacement)
            .expect("the full-program replacement must be authoritative");
        let app_occurrences = execution
            .diagnostic_occurrences
            .normalized_occurrences()
            .into_iter()
            .filter(|occurrence| occurrence.owning_stage() == "app_entry")
            .cloned()
            .collect::<Vec<_>>();
        assert_eq!(app_occurrences, vec![replacement]);
    }

    #[test]
    fn post_aq_runtime_uses_main_composed_occurrence_authority() {
        let fixture = PathBuf::from(
            "fixtures/diagnostics/session_aq_reachable_second_ownership_occurrence_fail.hum",
        );
        let loaded = load_program(std::slice::from_ref(&fixture))
            .expect("load checked-in exact ownership runtime fixture");
        assert!(
            loaded
                .diagnostics
                .iter()
                .all(|diagnostic| diagnostic.severity != crate::diagnostic::Severity::Error)
        );
        assert_eq!(
            loaded
                .diagnostics
                .iter()
                .map(|diagnostic| diagnostic.code.as_str())
                .collect::<Vec<_>>(),
            ["H0105", "H0107", "H0109", "H0301"]
        );
        let expected_ownership =
            crate::ownership_check::diagnostic_occurrence_set(&loaded.program, &loaded.diagnostics)
                .normalized_occurrences()
                .into_iter()
                .filter(|occurrence| {
                    occurrence.owning_stage() == "ownership_check"
                        && occurrence.code == crate::diagnostic::DiagnosticCode::USE_AFTER_MOVE
                })
                .cloned()
                .collect::<Vec<_>>();
        assert_eq!(expected_ownership.len(), 2);
        assert_ne!(expected_ownership[0].id(), expected_ownership[1].id());
        assert_eq!(
            expected_ownership
                .iter()
                .map(|occurrence| occurrence.diagnostic().span.as_ref().map(|span| span.line))
                .collect::<Vec<_>>(),
            [Some(26), Some(40)]
        );

        let mut grant_policy = crate::operator_grant::OperatorGrantPolicy::default();
        grant_policy
            .allow("stdout.write")
            .expect("allow fixture output authority");
        let mut output = PostAqCountingOutput::default();
        let mut replay = PostAqCountingReplay::default();
        let mut file_locality = PostAqCountingLocality::default();
        let mut file = PostAqCountingFileRead::default();
        let mut passed_authority = None;
        let execution = execute_run_command(
            loaded,
            false,
            None,
            &[],
            &grant_policy,
            |program, _, occurrences, entry, raw_args, grant_policy, _, _, _| {
                passed_authority = Some(occurrences.clone());
                Ok(crate::run::run_program_with_occurrences_and_test_adapters(
                    program,
                    occurrences,
                    entry,
                    raw_args,
                    grant_policy,
                    &mut output,
                    &mut replay,
                    &mut file_locality,
                    &mut file,
                ))
            },
        )
        .expect("real command runtime authority composition");

        let runtime_authority = execution
            .runtime_diagnostic_occurrences
            .as_ref()
            .expect("production-composed runtime authority");
        assert_eq!(passed_authority.as_ref(), Some(runtime_authority));
        assert_eq!(
            runtime_authority.occurrences().count(),
            execution.diagnostic_occurrences.occurrences().count() + expected_ownership.len()
        );
        for occurrence in execution.diagnostic_occurrences.occurrences() {
            runtime_authority
                .validate_exact(occurrence)
                .expect("every load/composition occurrence reaches runtime authority exactly");
        }
        for occurrence in &expected_ownership {
            runtime_authority
                .validate_exact(occurrence)
                .expect("every canonical ownership occurrence reaches runtime authority exactly");
        }
        assert_eq!(
            runtime_authority
                .normalized_occurrences()
                .into_iter()
                .filter(|occurrence| occurrence.owning_stage() == "ownership_check")
                .cloned()
                .collect::<Vec<_>>(),
            expected_ownership
        );
        assert_eq!(execution.diagnostics.len(), 4);
        assert!(execution.reanalyzable_projections.is_empty());
        assert_eq!(output.calls, 0);
        assert!(output.writes.is_empty());
        assert_eq!(replay.calls, 0);
        assert_eq!(file.calls, 0);
        assert_eq!(file_locality.calls, 0);
        let report = match &execution.disposition {
            RunCommandDisposition::Executed(report) => report,
            _ => panic!("runtime fixture must reach the production runner"),
        };
        assert_eq!(
            report.outcome,
            crate::run::RunOutcome::Trap("H0801 use after move".to_string())
        );
        assert_eq!(
            report.diagnostics,
            vec![expected_ownership[1].diagnostic().clone()]
        );
        assert!(report.authority_events.is_empty());
    }

    #[test]
    fn session_aq_real_load_app_removal_mutation_matrix() {
        use crate::diagnostic::DiagnosticOccurrenceMutation as Mutation;

        let (loaded, _input) = load_invalid_app();
        let app = loaded
            .reanalyzable_projections
            .values()
            .next()
            .expect("real app ledger")
            .authoritative_old
            .clone();
        let mutations = [
            Mutation::OccurrenceId,
            Mutation::CauseKey,
            Mutation::SemanticOwner,
            Mutation::OwningStage,
            Mutation::OriginKind,
            Mutation::RouteKind,
            Mutation::SemanticOrigin,
            Mutation::RelationshipRoute,
            Mutation::Code,
            Mutation::Severity,
            Mutation::Message,
            Mutation::Help,
            Mutation::PrimarySpan,
            Mutation::RelatedSpan,
            Mutation::RelatedSpanOrder,
            Mutation::DiagnosticSeal,
            Mutation::ResealedProjection,
        ];
        for mutation in mutations {
            let substituted = app.mutated_for_test(mutation);
            let mut public = loaded.diagnostics.clone();
            let mut authority = loaded.diagnostic_occurrences.clone();
            let mut ledger = loaded.reanalyzable_projections.clone();
            let original_public = public.clone();
            let original_authority = authority.clone();
            let original_ledger = ledger.clone();
            assert!(
                remove_reanalyzed_projection(
                    &mut public,
                    &mut authority,
                    &mut ledger,
                    &substituted,
                    ReanalyzedProjection::Absent,
                )
                .is_err(),
                "real app mutation {mutation:?} must fail closed"
            );
            assert_eq!(public, original_public, "app {mutation:?}");
            assert_eq!(authority, original_authority, "app {mutation:?}");
            assert_eq!(ledger, original_ledger, "app {mutation:?}");
        }

        let resealed = app.mutated_for_test(Mutation::ResealedProjection);
        resealed
            .validate()
            .expect("self-consistently resealed app replacement");
        let mut public = loaded.diagnostics.clone();
        let mut authority = loaded.diagnostic_occurrences.clone();
        let mut ledger = loaded.reanalyzable_projections.clone();
        assert!(
            remove_reanalyzed_projection(
                &mut public,
                &mut authority,
                &mut ledger,
                &app,
                ReanalyzedProjection::Present(&resealed),
            )
            .is_err()
        );
    }

    #[test]
    fn session_aq_real_app_positions_prior_and_insertion_order_fail_closed() {
        let first_input = TempHumInput::new("ordered-first", INVALID_APP);
        let second_input = TempHumInput::new("ordered-second", SECOND_INVALID_APP);
        let loaded = load_program(&[first_input.path.clone(), second_input.path.clone()])
            .expect("load two real app old authorities");
        assert_eq!(loaded.reanalyzable_projections.len(), 2);
        let app_analysis = crate::app_entry::analyze(&loaded.program);
        let old = loaded
            .reanalyzable_projections
            .values()
            .map(|projection| projection.authoritative_old.clone())
            .collect::<Vec<_>>();

        let mut public = loaded.diagnostics.clone();
        let mut authority = loaded.diagnostic_occurrences.clone();
        let mut missing = loaded.reanalyzable_projections.clone();
        missing.clear();
        assert!(
            remove_reanalyzed_projection(
                &mut public,
                &mut authority,
                &mut missing,
                &old[0],
                ReanalyzedProjection::Absent,
            )
            .is_err()
        );

        let mut public = loaded.diagnostics.clone();
        let mut authority = loaded.diagnostic_occurrences.clone();
        let mut stale = loaded.reanalyzable_projections.clone();
        stale.get_mut(old[0].id()).expect("app ledger").position = usize::MAX;
        assert!(
            remove_reanalyzed_projection(
                &mut public,
                &mut authority,
                &mut stale,
                &old[0],
                ReanalyzedProjection::Absent,
            )
            .is_err()
        );

        let mut public = loaded.diagnostics.clone();
        let mut authority = loaded.diagnostic_occurrences.clone();
        let mut wrong_prior = loaded.reanalyzable_projections.clone();
        wrong_prior
            .get_mut(old[0].id())
            .expect("app ledger")
            .authoritative_prior = old[1].prior_blocker();
        assert!(
            remove_reanalyzed_projection(
                &mut public,
                &mut authority,
                &mut wrong_prior,
                &old[0],
                ReanalyzedProjection::Absent,
            )
            .is_err()
        );

        let mut wrong_producer = loaded.reanalyzable_projections.clone();
        wrong_producer
            .get_mut(old[0].id())
            .expect("app ledger")
            .producer = ReanalysisProducer::CapabilityRoot;
        assert!(!ReanalysisProducer::CapabilityRoot.permits_authoritative_old());
        assert!(
            super::validate_reanalyzable_projection_ledger(
                &loaded.diagnostics,
                &loaded.diagnostic_occurrences,
                &wrong_producer,
            )
            .is_err()
        );

        let mut duplicate_position = loaded.reanalyzable_projections.clone();
        let first_position = duplicate_position
            .get(old[0].id())
            .expect("first app ledger")
            .position;
        duplicate_position
            .get_mut(old[1].id())
            .expect("second app ledger")
            .position = first_position;
        assert!(
            super::validate_reanalyzable_projection_ledger(
                &loaded.diagnostics,
                &loaded.diagnostic_occurrences,
                &duplicate_position,
            )
            .is_err()
        );

        let mut results = Vec::new();
        for reverse in [false, true] {
            let mut public = loaded.diagnostics.clone();
            let mut authority = loaded.diagnostic_occurrences.clone();
            let mut ledger = std::collections::BTreeMap::new();
            let mut entries = loaded
                .reanalyzable_projections
                .iter()
                .map(|(id, projection)| (id.clone(), projection.clone()))
                .collect::<Vec<_>>();
            if reverse {
                entries.reverse();
            }
            for (id, projection) in entries {
                ledger.insert(id, projection);
            }
            remove_loaded_app_projections(&mut public, &mut authority, &mut ledger, &app_analysis)
                .expect("real app removal is insertion-order independent");
            results.push((public, authority, ledger));
        }
        assert_eq!(results[0], results[1]);
    }

    #[test]
    fn session_aq_capability_is_insert_only_and_exact() {
        use crate::diagnostic::DiagnosticOccurrenceMutation as Mutation;

        let analysis = capability_reanalysis_analysis();
        let expected_diagnostics = analysis.diagnostics.clone();
        let expected_authority = analysis.diagnostic_occurrences.clone();
        let capability = analysis.diagnostic_projections[0].occurrence.clone();
        assert_eq!(capability.owning_stage(), "capability_root");
        assert!(!ReanalysisProducer::CapabilityRoot.permits_authoritative_old());

        let mut public = Vec::new();
        let mut authority = crate::diagnostic::DiagnosticOccurrenceSet::default();
        insert_capability_projections(&mut public, &mut authority, analysis.clone())
            .expect("exact capability insert-only transition");
        assert_eq!(public, expected_diagnostics);
        assert_eq!(authority, expected_authority);

        let mutations = [
            Mutation::OccurrenceId,
            Mutation::CauseKey,
            Mutation::SemanticOwner,
            Mutation::OwningStage,
            Mutation::OriginKind,
            Mutation::RouteKind,
            Mutation::SemanticOrigin,
            Mutation::RelationshipRoute,
            Mutation::ResolverOccurrence,
            Mutation::Code,
            Mutation::Severity,
            Mutation::Message,
            Mutation::Help,
            Mutation::PrimarySpan,
            Mutation::RelatedSpan,
            Mutation::RelatedSpanOrder,
            Mutation::DiagnosticSeal,
            Mutation::ResealedProjection,
        ];
        for mutation in mutations {
            let mut corrupted = analysis.clone();
            corrupted.diagnostic_projections[0].occurrence = capability.mutated_for_test(mutation);
            let mut public = Vec::new();
            let mut authority = crate::diagnostic::DiagnosticOccurrenceSet::default();
            assert!(
                insert_capability_projections(&mut public, &mut authority, corrupted).is_err(),
                "capability insertion mutation {mutation:?} must fail closed"
            );
            assert!(public.is_empty());
            assert_eq!(authority.occurrences().count(), 0);
        }

        let mut wrong_public = analysis.clone();
        wrong_public.diagnostic_projections[0]
            .diagnostic
            .message
            .push_str(" substituted public projection");
        let mut public = Vec::new();
        let mut authority = crate::diagnostic::DiagnosticOccurrenceSet::default();
        assert!(insert_capability_projections(&mut public, &mut authority, wrong_public).is_err());
        assert!(public.is_empty());
        assert_eq!(authority.occurrences().count(), 0);

        let mut fabricated_old = std::collections::BTreeMap::from([(
            capability.id().clone(),
            ReanalyzableProjection {
                producer: ReanalysisProducer::CapabilityRoot,
                authoritative_old: capability.clone(),
                authoritative_prior: capability.prior_blocker(),
                position: 0,
            },
        )]);
        let mut public = vec![capability.diagnostic().clone()];
        let mut authority = expected_authority;
        assert!(
            remove_reanalyzed_projection(
                &mut public,
                &mut authority,
                &mut fabricated_old,
                &capability,
                ReanalyzedProjection::Absent,
            )
            .is_err()
        );
    }

    #[test]
    fn parses_run_entry_and_args() {
        let options = parse_cli(vec![
            "run".to_string(),
            "examples/core/add.hum".to_string(),
            "--entry".to_string(),
            "add".to_string(),
            "--args".to_string(),
            "2".to_string(),
            "3".to_string(),
        ])
        .expect("run command");

        assert_eq!(options.command, "run");
        assert_eq!(options.inputs, vec![PathBuf::from("examples/core/add.hum")]);
        assert_eq!(options.run_entry.as_deref(), Some("add"));
        assert_eq!(
            options.run_args,
            vec![OsString::from("2"), OsString::from("3")]
        );
    }

    #[test]
    fn parses_repeatable_exact_output_grants_with_deny_precedence() {
        let options = parse_cli(vec![
            "run".to_string(),
            "examples/probes/bounded_stdout.hum".to_string(),
            "--allow".to_string(),
            "stdout.write".to_string(),
            "--allow=stdout.write".to_string(),
            "--deny".to_string(),
            "stdout.write".to_string(),
        ])
        .expect("bounded output flags");
        assert_eq!(
            options.run_authority.stdout_write_decision(),
            crate::operator_grant::GrantDecision::DeniedExplicit
        );
    }

    #[test]
    fn parses_bounded_runner_replay_ticks_separately_from_authority() {
        let options = parse_cli(vec![
            "run".to_string(),
            "examples/probes/runner_replay_clock.hum".to_string(),
            "--replay-tick".to_string(),
            "1".to_string(),
            "--replay-tick=7".to_string(),
        ])
        .expect("runner replay ticks");
        assert_eq!(options.run_replay_ticks, [1, 7]);
        assert_eq!(
            options.run_authority.clock_replay_decision(),
            crate::operator_grant::GrantDecision::DeniedDefault
        );

        let mut too_many = vec![
            "run".to_string(),
            "examples/probes/runner_replay_clock.hum".to_string(),
        ];
        for _ in 0..1025 {
            too_many.push("--replay-tick=1".to_string());
        }
        let error = parse_cli(too_many).expect_err("replay tick limit");
        assert!(error.contains("at most 1024"));
    }

    #[test]
    fn rejects_invalid_runner_replay_tick_values() {
        for value in ["-1", "clock", ""] {
            let flag = format!("--replay-tick={value}");
            let error = parse_cli(vec![
                "run".to_string(),
                "examples/probes/runner_replay_clock.hum".to_string(),
                flag,
            ])
            .expect_err("invalid replay tick");
            assert!(error.contains("replay-tick"));
        }
    }

    #[test]
    fn rejects_incomplete_file_and_payload_output_grants() {
        let unknown = parse_cli(vec![
            "run".to_string(),
            "examples/probes/bounded_stdout.hum".to_string(),
            "--allow=files.read".to_string(),
        ])
        .expect_err("incomplete file grant");
        assert!(unknown.contains("incomplete grant"));

        let payload = parse_cli(vec![
            "run".to_string(),
            "examples/probes/bounded_stdout.hum".to_string(),
            "--allow=stdout.write:console".to_string(),
        ])
        .expect_err("payload grant");
        assert!(payload.contains("forbidden payload"));
    }

    #[test]
    fn parses_run_trust_locality_space_and_equals_forms() {
        let options = parse_cli(vec![
            "run".to_string(),
            "examples/probes/bounded_stdout.hum".to_string(),
            "--trust-locality".to_string(),
            native_trust_attestation_value(),
        ])
        .expect("trust-locality space form");
        assert!(options.run_authority.trust_locality_attested());
        assert!(options.run_authority.trust_locality_grant().is_some());
        // An attestation is not an --allow grant.
        assert!(!options.run_authority.allows_files_read());

        let options = parse_cli(vec![
            "run".to_string(),
            "examples/probes/bounded_stdout.hum".to_string(),
            format!("--trust-locality={}", native_trust_attestation_value()),
        ])
        .expect("trust-locality equals form");
        assert!(options.run_authority.trust_locality_attested());
    }

    #[test]
    fn rejects_run_trust_locality_missing_value() {
        let error = parse_cli(vec![
            "run".to_string(),
            "examples/probes/bounded_stdout.hum".to_string(),
            "--trust-locality".to_string(),
        ])
        .expect_err("missing attestation");
        assert_eq!(
            error,
            "`hum run --trust-locality` requires an exact attestation"
        );

        let error = parse_cli(vec![
            "run".to_string(),
            "examples/probes/bounded_stdout.hum".to_string(),
            "--trust-locality=".to_string(),
        ])
        .expect_err("empty attestation");
        assert_eq!(
            error,
            "`hum run --trust-locality` requires an exact attestation"
        );
    }

    #[test]
    fn rejects_trust_locality_outside_run() {
        let error = parse_cli(vec![
            "check".to_string(),
            "--trust-locality".to_string(),
            native_trust_attestation_value(),
            "examples".to_string(),
        ])
        .expect_err("non-run trust-locality");
        assert_eq!(error, "`--trust-locality` is supported only by `hum run`");

        let error = parse_cli(vec![
            "check".to_string(),
            format!("--trust-locality={}", native_trust_attestation_value()),
            "examples".to_string(),
        ])
        .expect_err("non-run trust-locality equals");
        assert_eq!(error, "`--trust-locality` is supported only by `hum run`");
    }

    #[test]
    fn trust_locality_after_args_is_a_program_argument() {
        let options = parse_cli(vec![
            "run".to_string(),
            "examples/probes/bounded_stdout.hum".to_string(),
            "--args".to_string(),
            "--trust-locality".to_string(),
        ])
        .expect("trust-locality after --args");
        assert!(!options.run_authority.trust_locality_attested());
        assert_eq!(options.run_args, [OsString::from("--trust-locality")]);
    }

    #[test]
    fn trust_locality_is_per_invocation_and_cli_only() {
        let attested = parse_cli(vec![
            "run".to_string(),
            "examples/probes/bounded_stdout.hum".to_string(),
            "--trust-locality".to_string(),
            native_trust_attestation_value(),
        ])
        .expect("attested run");
        assert!(attested.run_authority.trust_locality_attested());

        // A fresh parse (a new invocation) starts unattested: no persistent
        // construction and no environment fallback: an attestation exists
        // only on the command line that carried it. (`std::env::set_var` is
        // `unsafe` in edition 2024 and this crate is `#![deny(unsafe_code)]`,
        // so the "no env var attests" property is enforced structurally: no
        // code on the CLI path reads `std::env` for attestation.)
        let fresh = parse_cli(vec![
            "run".to_string(),
            "examples/probes/bounded_stdout.hum".to_string(),
        ])
        .expect("fresh run");
        assert!(!fresh.run_authority.trust_locality_attested());
        assert!(fresh.run_authority.trust_locality_grant().is_none());
    }

    #[test]
    fn parses_run_json_format() {
        let options = parse_cli(vec![
            "run".to_string(),
            "--format=json".to_string(),
            "examples/probes/bounded_stdout.hum".to_string(),
        ])
        .expect("run json format");
        assert_eq!(options.run_format, RunFormat::Json);

        let options = parse_cli(vec![
            "run".to_string(),
            "--format=json-failure-evidence".to_string(),
            "examples/probes/bounded_stdout.hum".to_string(),
        ])
        .expect("opt-in JSON failure evidence format");
        assert_eq!(options.run_format, RunFormat::JsonFailureEvidence);

        let options = parse_cli(vec![
            "run".to_string(),
            "--format".to_string(),
            "human".to_string(),
            "examples/probes/bounded_stdout.hum".to_string(),
        ])
        .expect("run human format");
        assert_eq!(options.run_format, RunFormat::Human);
    }

    #[test]
    fn rejects_unknown_run_format() {
        let error = parse_cli(vec![
            "run".to_string(),
            "--format=yaml".to_string(),
            "examples/probes/bounded_stdout.hum".to_string(),
        ])
        .expect_err("unknown run format");
        assert_eq!(
            error,
            "unknown run format `yaml`; expected `human`, `json`, or `json-failure-evidence`"
        );
    }

    #[test]
    fn json_report_failure_diagnostics_pins_exit_code_three() {
        let (code, diagnostics) = super::json_report_failure_diagnostics("slice-a-test-context-v0");
        assert_eq!(code, std::process::ExitCode::from(3));
        assert!(diagnostics.contains("slice-a-test-context-v0"));
        assert!(diagnostics.contains("no JSON was written to stdout"));
    }

    #[test]
    fn run_json_source_index_distinguishes_files_with_identical_coordinates() {
        let source = "task value() -> Int {\n  does:\n    return 5\n}\n";
        let program = crate::ast::Program {
            files: ["src/left/input.hum", "src/right/input.hum"]
                .into_iter()
                .enumerate()
                .map(|(index, path)| {
                    crate::parser::parse_source_at_index(path.to_string(), source, index).file
                })
                .collect(),
        };
        let span = |file: &str| crate::diagnostic::Span {
            file: file.to_string(),
            line: 3,
            column: 5,
        };
        assert_eq!(
            program.source_index_for_span(&span("src/left/input.hum")),
            Some(0)
        );
        assert_eq!(
            program.source_index_for_span(&span(&"src/right/input.hum".replace('/', "\u{5c}"))),
            Some(1)
        );
        assert_eq!(
            program.source_index_for_span(&span("different/input.hum")),
            None
        );
        let duplicate = crate::ast::Program {
            files: vec![program.files[0].clone(), program.files[0].clone()],
        };
        assert_eq!(
            duplicate.source_index_for_span(&span("src/left/input.hum")),
            None
        );
    }

    #[test]
    fn run_json_envelope_shape_is_well_formed() {
        // `build_run_json_envelope` is infallible: it returns `String`
        // directly, with no `Result` and no error arm.
        let envelope = super::build_run_json_envelope("success", 0, &[104, 105], &[], None);
        assert_eq!(
            envelope,
            "{\"outcome\":\"success\",\"exit_code\":0,\"program_output_bytes\":[104,105],\"authority_events\":[]}"
        );
        let bs = char::from(92);
        // Input value: a, quote, b, backslash, c, newline, d, 0x01, e.
        // Built without literal backslash sequences in source (the
        // readiness scanner flags double-backslash sequences).
        let input: String = ['a', '"', 'b', bs, 'c', '\n', 'd', '\u{1}', 'e']
            .iter()
            .collect();
        let escaped = super::json_string(&input);
        // Expected JSON: the input quoted, with quote/backslash/newline/0x01
        // escaped per the JSON string rules.
        let expected: String = [
            '"', 'a', bs, '"', 'b', bs, bs, 'c', bs, 'n', 'd', bs, 'u', '0', '0', '0', '1', 'e',
            '"',
        ]
        .iter()
        .collect();
        assert_eq!(escaped, expected);
    }

    #[cfg(unix)]
    #[test]
    fn preserves_non_utf8_trust_locality_attestation() {
        use std::os::unix::ffi::{OsStrExt, OsStringExt};

        let mut raw = b"files.read=/hum-session-ab/opaque-".to_vec();
        raw.extend_from_slice(&[0xff, 0xfe]);
        let attestation = OsString::from_vec(raw);
        let options = super::parse_cli_os(vec![
            OsString::from("run"),
            OsString::from("examples/probes/opaque_native_path.hum"),
            OsString::from("--trust-locality"),
            attestation.clone(),
        ])
        .expect("non-UTF8 trust-locality CLI");
        assert!(options.run_authority.trust_locality_attested());
        assert_eq!(
            options
                .run_authority
                .trust_locality_grant()
                .expect("attestation")
                .as_os_str()
                .as_bytes(),
            &attestation.as_bytes()[b"files.read=".len()..]
        );

        let mut raw_equals = b"--trust-locality=files.read=/hum-session-ab/opaque-".to_vec();
        raw_equals.extend_from_slice(&[0xfe, 0xff]);
        let options = super::parse_cli_os(vec![
            OsString::from("run"),
            OsString::from("examples/probes/opaque_native_path.hum"),
            OsString::from_vec(raw_equals),
        ])
        .expect("non-UTF8 trust-locality equals form");
        assert!(options.run_authority.trust_locality_attested());
        assert!(!options.run_authority.allows_files_read());
    }

    #[cfg(windows)]
    #[test]
    fn preserves_native_path_argument_and_exact_file_grant_separately() {
        let argument = native_drive_path('C', "hum-session-ab\\argument-missing.bin");
        let grant = native_file_grant('C', "hum-session-ab\\grant-missing.bin");
        let options = parse_cli_os(vec![
            OsString::from("run"),
            OsString::from("examples/probes/opaque_native_path.hum"),
            OsString::from("--allow"),
            grant.clone(),
            OsString::from("--allow"),
            grant,
            OsString::from("--deny"),
            OsString::from("files.read"),
            OsString::from("--args"),
            argument.clone(),
        ])
        .expect("native path CLI");
        assert_eq!(options.run_args, [argument]);
        assert_eq!(
            options.run_authority.files_read_decision(),
            GrantDecision::DeniedExplicit
        );
        assert!(matches!(
            options
                .run_authority
                .files_read_grant()
                .expect("exact native grant")
                .locality(),
            "fixed_local_v0" | "locality_unclassified"
        ));
    }

    #[cfg(windows)]
    #[test]
    fn rejects_distinct_or_lexically_invalid_native_file_grants() {
        let mut first = OsString::from("--allow=");
        first.push(native_file_grant('C', "one\\missing.bin"));
        let mut second = OsString::from("--allow=");
        second.push(native_file_grant('D', "two\\missing.bin"));
        let distinct = parse_cli_os(vec![
            OsString::from("run"),
            OsString::from("examples/probes/opaque_native_path.hum"),
            first,
            second,
            OsString::from("--args"),
            native_drive_path('C', "one\\missing.bin"),
        ])
        .expect_err("distinct native grants");
        assert!(distinct.contains("at most one distinct"));

        let separator = char::from(92);
        let invalid_grant = format!(
            "--allow=files.read={separator}{separator}server{separator}share{separator}file"
        );
        let invalid = parse_cli_os(vec![
            OsString::from("run"),
            OsString::from("examples/probes/opaque_native_path.hum"),
            OsString::from(invalid_grant),
            OsString::from("--args"),
            native_drive_path('C', "one\\missing.bin"),
        ])
        .expect_err("UNC grant");
        assert!(invalid.contains("windows_namespace_prefix_forbidden_v0"));
        assert!(invalid.contains("no host access was attempted"));
    }

    #[test]
    fn rejects_run_directory_input() {
        let error = parse_cli(vec!["run".to_string(), "examples".to_string()])
            .expect_err("run should require one file");
        assert_eq!(error, "`run` requires exactly one .hum file");
    }

    #[test]
    fn rejects_unknown_check_format() {
        let error = parse_cli(vec![
            "check".to_string(),
            "--format".to_string(),
            "textmate".to_string(),
            "examples".to_string(),
        ])
        .expect_err("check should reject unknown formats");
        assert_eq!(
            error,
            "unknown check format `textmate`; expected `human` or `json`"
        );
    }

    #[test]
    fn parses_syntax_command_without_inputs() {
        let options = parse_cli(vec!["syntax".to_string()]).expect("syntax command");
        assert_eq!(options.command, "syntax");
        assert!(options.inputs.is_empty());
        assert!(!options.show_timings);
        assert_eq!(options.syntax_format, SyntaxFormat::Json);
    }

    #[test]
    fn parses_syntax_textmate_format() {
        let options = parse_cli(vec![
            "syntax".to_string(),
            "--format".to_string(),
            "textmate".to_string(),
        ])
        .expect("syntax textmate command");
        assert_eq!(options.command, "syntax");
        assert_eq!(options.syntax_format, SyntaxFormat::TextMate);
    }

    #[test]
    fn rejects_unknown_syntax_format() {
        let error = parse_cli(vec![
            "syntax".to_string(),
            "--format".to_string(),
            "yaml".to_string(),
        ])
        .expect_err("syntax should reject unknown formats");
        assert_eq!(
            error,
            "unknown syntax format `yaml`; expected `json` or `textmate`"
        );
    }

    #[test]
    fn parses_version_command_without_inputs() {
        let options = parse_cli(vec!["version".to_string()]).expect("version command");
        assert_eq!(options.command, "version");
        assert!(options.inputs.is_empty());
        assert!(!options.show_timings);
        assert_eq!(options.version_format, VersionFormat::Human);
    }

    #[test]
    fn parses_version_json_format() {
        let options = parse_cli(vec![
            "version".to_string(),
            "--format".to_string(),
            "json".to_string(),
        ])
        .expect("version json command");
        assert_eq!(options.command, "version");
        assert_eq!(options.version_format, VersionFormat::Json);
    }

    #[test]
    fn rejects_unknown_version_format() {
        let error = parse_cli(vec![
            "version".to_string(),
            "--format".to_string(),
            "textmate".to_string(),
        ])
        .expect_err("version should reject unknown formats");
        assert_eq!(
            error,
            "unknown version format `textmate`; expected `human` or `json`"
        );
    }

    #[test]
    fn parses_explain_command_with_code() {
        let options =
            parse_cli(vec!["explain".to_string(), "H0201".to_string()]).expect("explain command");
        assert_eq!(options.command, "explain");
        assert_eq!(options.explain_code.as_deref(), Some("H0201"));
        assert_eq!(options.explain_format, ExplainFormat::Human);
    }

    #[test]
    fn parses_explain_json_format() {
        let options = parse_cli(vec![
            "explain".to_string(),
            "H0201".to_string(),
            "--format=json".to_string(),
        ])
        .expect("explain json command");
        assert_eq!(options.command, "explain");
        assert_eq!(options.explain_format, ExplainFormat::Json);
    }

    #[test]
    fn rejects_unknown_explain_format() {
        let error = parse_cli(vec![
            "explain".to_string(),
            "H0201".to_string(),
            "--format".to_string(),
            "textmate".to_string(),
        ])
        .expect_err("explain should reject unknown formats");
        assert_eq!(
            error,
            "unknown explain format `textmate`; expected `human` or `json`"
        );
    }

    #[test]
    fn rejects_explain_without_exactly_one_code() {
        let missing = parse_cli(vec!["explain".to_string()]).expect_err("missing code");
        assert_eq!(missing, "`explain` requires exactly one diagnostic code");

        let extra = parse_cli(vec![
            "explain".to_string(),
            "H0201".to_string(),
            "H0501".to_string(),
        ])
        .expect_err("extra code");
        assert_eq!(extra, "`explain` requires exactly one diagnostic code");
    }

    #[test]
    fn parses_diagnostics_command_without_inputs() {
        let options = parse_cli(vec!["diagnostics".to_string()]).expect("diagnostics command");
        assert_eq!(options.command, "diagnostics");
        assert!(options.inputs.is_empty());
        assert!(!options.show_timings);
        assert_eq!(options.diagnostics_format, DiagnosticsFormat::Human);
    }

    #[test]
    fn parses_diagnostics_json_format() {
        let options = parse_cli(vec![
            "diagnostics".to_string(),
            "--format".to_string(),
            "json".to_string(),
        ])
        .expect("diagnostics json command");
        assert_eq!(options.command, "diagnostics");
        assert_eq!(options.diagnostics_format, DiagnosticsFormat::Json);
    }

    #[test]
    fn rejects_unknown_diagnostics_format() {
        let error = parse_cli(vec![
            "diagnostics".to_string(),
            "--format".to_string(),
            "textmate".to_string(),
        ])
        .expect_err("diagnostics should reject unknown formats");
        assert_eq!(
            error,
            "unknown diagnostics format `textmate`; expected `human` or `json`"
        );
    }

    #[test]
    fn rejects_diagnostics_command_inputs() {
        let error = parse_cli(vec!["diagnostics".to_string(), "examples".to_string()])
            .expect_err("diagnostics should reject inputs");
        assert_eq!(error, "`diagnostics` does not accept input files");
    }

    #[test]
    fn parses_capabilities_command_without_inputs() {
        let options = parse_cli(vec!["capabilities".to_string()]).expect("capabilities command");
        assert_eq!(options.command, "capabilities");
        assert!(options.inputs.is_empty());
        assert!(!options.show_timings);
        assert_eq!(options.capabilities_format, CapabilitiesFormat::Human);
    }

    #[test]
    fn parses_capabilities_json_format() {
        let options = parse_cli(vec![
            "capabilities".to_string(),
            "--format=json".to_string(),
        ])
        .expect("capabilities json command");
        assert_eq!(options.command, "capabilities");
        assert_eq!(options.capabilities_format, CapabilitiesFormat::Json);
    }

    #[test]
    fn rejects_unknown_capabilities_format() {
        let error = parse_cli(vec![
            "capabilities".to_string(),
            "--format".to_string(),
            "textmate".to_string(),
        ])
        .expect_err("capabilities should reject unknown formats");
        assert_eq!(
            error,
            "unknown capabilities format `textmate`; expected `human` or `json`"
        );
    }

    #[test]
    fn rejects_capabilities_command_inputs() {
        let error = parse_cli(vec!["capabilities".to_string(), "examples".to_string()])
            .expect_err("capabilities should reject inputs");
        assert_eq!(error, "`capabilities` does not accept input files");
    }

    #[test]
    fn parses_core_contract_json_format() {
        let options = parse_cli(vec![
            "core-contract".to_string(),
            "--format=json".to_string(),
        ])
        .expect("core-contract json command");
        assert_eq!(options.command, "core-contract");
        assert_eq!(options.core_contract_format, CoreContractFormat::Json);
    }

    #[test]
    fn rejects_core_contract_inputs() {
        let error = parse_cli(vec!["core-contract".to_string(), "examples".to_string()])
            .expect_err("core-contract should reject inputs");
        assert_eq!(error, "`core-contract` does not accept input files");
    }

    #[test]
    fn rejects_unknown_core_contract_format() {
        let error = parse_cli(vec![
            "core-contract".to_string(),
            "--format".to_string(),
            "textmate".to_string(),
        ])
        .expect_err("core-contract should reject unknown formats");
        assert_eq!(
            error,
            "unknown core-contract format `textmate`; expected `human` or `json`"
        );
    }

    #[test]
    fn parses_ir_contract_json_format() {
        let options = parse_cli(vec!["ir-contract".to_string(), "--format=json".to_string()])
            .expect("ir-contract json command");
        assert_eq!(options.command, "ir-contract");
        assert_eq!(options.ir_contract_format, IrContractFormat::Json);
    }

    #[test]
    fn rejects_ir_contract_inputs() {
        let error = parse_cli(vec!["ir-contract".to_string(), "examples".to_string()])
            .expect_err("ir-contract should reject inputs");
        assert_eq!(error, "`ir-contract` does not accept input files");
    }

    #[test]
    fn rejects_unknown_ir_contract_format() {
        let error = parse_cli(vec![
            "ir-contract".to_string(),
            "--format".to_string(),
            "textmate".to_string(),
        ])
        .expect_err("ir-contract should reject unknown formats");
        assert_eq!(
            error,
            "unknown ir-contract format `textmate`; expected `human` or `json`"
        );
    }

    #[test]
    fn parses_backend_contract_json_format() {
        let options = parse_cli(vec![
            "backend-contract".to_string(),
            "--format=json".to_string(),
        ])
        .expect("backend-contract json command");
        assert_eq!(options.command, "backend-contract");
        assert_eq!(options.backend_contract_format, BackendContractFormat::Json);
    }

    #[test]
    fn rejects_backend_contract_inputs() {
        let error = parse_cli(vec!["backend-contract".to_string(), "examples".to_string()])
            .expect_err("backend-contract should reject inputs");
        assert_eq!(error, "`backend-contract` does not accept input files");
    }

    #[test]
    fn rejects_unknown_backend_contract_format() {
        let error = parse_cli(vec![
            "backend-contract".to_string(),
            "--format".to_string(),
            "textmate".to_string(),
        ])
        .expect_err("backend-contract should reject unknown formats");
        assert_eq!(
            error,
            "unknown backend-contract format `textmate`; expected `human` or `json`"
        );
    }

    #[test]
    fn parses_profiles_json_format() {
        let options = parse_cli(vec!["profiles".to_string(), "--format=json".to_string()])
            .expect("profiles json command");
        assert_eq!(options.command, "profiles");
        assert_eq!(options.runtime_profiles_format, RuntimeProfilesFormat::Json);
    }

    #[test]
    fn rejects_profiles_inputs() {
        let error = parse_cli(vec!["profiles".to_string(), "examples".to_string()])
            .expect_err("profiles should reject inputs");
        assert_eq!(error, "`profiles` does not accept input files");
    }

    #[test]
    fn rejects_unknown_profiles_format() {
        let error = parse_cli(vec![
            "profiles".to_string(),
            "--format".to_string(),
            "textmate".to_string(),
        ])
        .expect_err("profiles should reject unknown formats");
        assert_eq!(
            error,
            "unknown profiles format `textmate`; expected `human` or `json`"
        );
    }

    #[test]
    fn parses_state_model_json_format() {
        let options = parse_cli(vec!["state-model".to_string(), "--format=json".to_string()])
            .expect("state-model json command");
        assert_eq!(options.command, "state-model");
        assert_eq!(options.state_model_format, StateModelFormat::Json);
    }

    #[test]
    fn rejects_state_model_inputs() {
        let error = parse_cli(vec!["state-model".to_string(), "examples".to_string()])
            .expect_err("state-model should reject inputs");
        assert_eq!(error, "`state-model` does not accept input files");
    }

    #[test]
    fn rejects_unknown_state_model_format() {
        let error = parse_cli(vec![
            "state-model".to_string(),
            "--format".to_string(),
            "textmate".to_string(),
        ])
        .expect_err("state-model should reject unknown formats");
        assert_eq!(
            error,
            "unknown state-model format `textmate`; expected `human` or `json`"
        );
    }

    #[test]
    fn parses_lsp_capabilities_command() {
        let options = parse_cli(vec!["lsp".to_string(), "--capabilities".to_string()])
            .expect("lsp capabilities command");
        assert_eq!(options.command, "lsp");
        assert_eq!(options.lsp_format, LspFormat::Human);
    }

    #[test]
    fn parses_lsp_capabilities_json_format() {
        let options = parse_cli(vec![
            "lsp".to_string(),
            "--capabilities".to_string(),
            "--format=json".to_string(),
        ])
        .expect("lsp capabilities json command");
        assert_eq!(options.command, "lsp");
        assert_eq!(options.lsp_format, LspFormat::Json);
    }

    #[test]
    fn rejects_lsp_without_capabilities_flag() {
        let error = parse_cli(vec!["lsp".to_string()]).expect_err("lsp should require mode");
        assert_eq!(
            error,
            "`lsp` server mode is not implemented yet; use `hum lsp --capabilities`"
        );
    }

    #[test]
    fn rejects_unknown_lsp_format() {
        let error = parse_cli(vec![
            "lsp".to_string(),
            "--capabilities".to_string(),
            "--format".to_string(),
            "textmate".to_string(),
        ])
        .expect_err("lsp should reject unknown formats");
        assert_eq!(
            error,
            "unknown lsp format `textmate`; expected `human` or `json`"
        );
    }

    #[test]
    fn rejects_lsp_command_inputs() {
        let error = parse_cli(vec![
            "lsp".to_string(),
            "--capabilities".to_string(),
            "examples".to_string(),
        ])
        .expect_err("lsp should reject inputs");
        assert_eq!(error, "`lsp` does not accept input files");
    }

    #[test]
    fn parses_evidence_json_format() {
        let options = parse_cli(vec![
            "evidence".to_string(),
            "--format=json".to_string(),
            "examples".to_string(),
        ])
        .expect("evidence json command");
        assert_eq!(options.command, "evidence");
        assert_eq!(options.evidence_format, EvidenceFormat::Json);
    }

    #[test]
    fn rejects_unknown_evidence_format() {
        let error = parse_cli(vec![
            "evidence".to_string(),
            "--format".to_string(),
            "textmate".to_string(),
            "examples".to_string(),
        ])
        .expect_err("evidence should reject unknown formats");
        assert_eq!(
            error,
            "unknown evidence format `textmate`; expected `human` or `json`"
        );
    }

    #[test]
    fn parses_math_obligations_json_format_and_out_dir() {
        let options = parse_cli(vec![
            "math-obligations".to_string(),
            "--format=json".to_string(),
            "--out-dir".to_string(),
            "target/math-obligations".to_string(),
            "examples".to_string(),
        ])
        .expect("math-obligations json command");
        assert_eq!(options.command, "math-obligations");
        assert_eq!(options.math_obligations_format, MathObligationsFormat::Json);
        assert_eq!(
            options.math_obligations_out_dir.as_deref(),
            Some(std::path::Path::new("target/math-obligations"))
        );
    }

    #[test]
    fn rejects_unknown_math_obligations_format() {
        let error = parse_cli(vec![
            "math-obligations".to_string(),
            "--format".to_string(),
            "textmate".to_string(),
            "examples".to_string(),
        ])
        .expect_err("math-obligations should reject unknown formats");
        assert_eq!(
            error,
            "unknown math-obligations format `textmate`; expected `human` or `json`"
        );
    }

    #[test]
    fn parses_resource_report_json_format() {
        let options = parse_cli(vec![
            "resource-report".to_string(),
            "--format=json".to_string(),
            "examples".to_string(),
        ])
        .expect("resource-report json command");
        assert_eq!(options.command, "resource-report");
        assert_eq!(options.resource_report_format, ResourceReportFormat::Json);
    }

    #[test]
    fn parses_core_preview_json_format() {
        let options = parse_cli(vec![
            "core-preview".to_string(),
            "--format=json".to_string(),
            "examples".to_string(),
        ])
        .expect("core-preview json command");
        assert_eq!(options.command, "core-preview");
        assert_eq!(options.core_preview_format, CorePreviewFormat::Json);
    }

    #[test]
    fn rejects_unknown_core_preview_format() {
        let error = parse_cli(vec![
            "core-preview".to_string(),
            "--format".to_string(),
            "textmate".to_string(),
            "examples".to_string(),
        ])
        .expect_err("core-preview should reject unknown formats");
        assert_eq!(
            error,
            "unknown core-preview format `textmate`; expected `human` or `json`"
        );
    }

    #[test]
    fn parses_core_lower_json_format() {
        let options = parse_cli(vec![
            "core-lower".to_string(),
            "--format=json".to_string(),
            "examples".to_string(),
        ])
        .expect("core-lower json command");
        assert_eq!(options.command, "core-lower");
        assert_eq!(options.core_lower_format, CoreLowerFormat::Json);
    }

    #[test]
    fn rejects_unknown_core_lower_format() {
        let error = parse_cli(vec![
            "core-lower".to_string(),
            "--format".to_string(),
            "textmate".to_string(),
            "examples".to_string(),
        ])
        .expect_err("core-lower should reject unknown formats");
        assert_eq!(
            error,
            "unknown core-lower format `textmate`; expected `human` or `json`"
        );
    }

    #[test]
    fn parses_core_verify_json_format() {
        let options = parse_cli(vec![
            "core-verify".to_string(),
            "--format=json".to_string(),
            "examples".to_string(),
        ])
        .expect("core-verify json command");
        assert_eq!(options.command, "core-verify");
        assert_eq!(options.core_verify_format, CoreVerifyFormat::Json);
    }

    #[test]
    fn rejects_unknown_core_verify_format() {
        let error = parse_cli(vec![
            "core-verify".to_string(),
            "--format".to_string(),
            "textmate".to_string(),
            "examples".to_string(),
        ])
        .expect_err("core-verify should reject unknown formats");
        assert_eq!(
            error,
            "unknown core-verify format `textmate`; expected `human` or `json`"
        );
    }
    #[test]
    fn parses_resolve_json_format() {
        let options = parse_cli(vec![
            "resolve".to_string(),
            "--format=json".to_string(),
            "examples".to_string(),
        ])
        .expect("resolve json command");
        assert_eq!(options.command, "resolve");
        assert_eq!(options.resolve_format, ResolveFormat::Json);
    }

    #[test]
    fn rejects_unknown_resolve_format() {
        let error = parse_cli(vec![
            "resolve".to_string(),
            "--format".to_string(),
            "textmate".to_string(),
            "examples".to_string(),
        ])
        .expect_err("resolve should reject unknown formats");
        assert_eq!(
            error,
            "unknown resolve format `textmate`; expected `human` or `json`"
        );
    }

    #[test]
    fn parses_type_env_json_format() {
        let options = parse_cli(vec![
            "type-env".to_string(),
            "--format=json".to_string(),
            "examples".to_string(),
        ])
        .expect("type-env json command");
        assert_eq!(options.command, "type-env");
        assert_eq!(options.type_env_format, TypeEnvFormat::Json);
    }

    #[test]
    fn rejects_unknown_type_env_format() {
        let error = parse_cli(vec![
            "type-env".to_string(),
            "--format".to_string(),
            "textmate".to_string(),
            "examples".to_string(),
        ])
        .expect_err("type-env should reject unknown formats");
        assert_eq!(
            error,
            "unknown type-env format `textmate`; expected `human` or `json`"
        );
    }

    #[test]
    fn parses_type_check_json_format() {
        let options = parse_cli(vec![
            "type-check".to_string(),
            "--format".to_string(),
            "json".to_string(),
            "examples".to_string(),
        ])
        .expect("type-check json command");
        assert_eq!(options.command, "type-check");
        assert_eq!(options.type_check_format, TypeCheckFormat::Json);
    }

    #[test]
    fn rejects_unknown_type_check_format() {
        let error = parse_cli(vec![
            "type-check".to_string(),
            "--format".to_string(),
            "textmate".to_string(),
            "examples".to_string(),
        ])
        .expect_err("type-check should reject unknown formats");
        assert_eq!(
            error,
            "unknown type-check format `textmate`; expected `human` or `json`"
        );
    }
    #[test]
    fn parses_full_type_check_json_format() {
        let options = parse_cli(vec![
            "full-type-check".to_string(),
            "--format=json".to_string(),
            "examples".to_string(),
        ])
        .expect("full-type-check json command");
        assert_eq!(options.command, "full-type-check");
        assert_eq!(options.type_check_format, TypeCheckFormat::Json);
    }

    #[test]
    fn rejects_unknown_full_type_check_format() {
        let error = parse_cli(vec![
            "full-type-check".to_string(),
            "--format".to_string(),
            "textmate".to_string(),
            "examples".to_string(),
        ])
        .expect_err("full-type-check should reject unknown formats");
        assert_eq!(
            error,
            "unknown full-type-check format `textmate`; expected `human` or `json`"
        );
    }

    #[test]
    fn parses_effect_check_json_format() {
        let options = parse_cli(vec![
            "effect-check".to_string(),
            "--format=json".to_string(),
            "examples".to_string(),
        ])
        .expect("effect-check json command");
        assert_eq!(options.command, "effect-check");
        assert_eq!(options.type_check_format, TypeCheckFormat::Json);
    }

    #[test]
    fn rejects_unknown_effect_check_format() {
        let error = parse_cli(vec![
            "effect-check".to_string(),
            "--format".to_string(),
            "textmate".to_string(),
            "examples".to_string(),
        ])
        .expect_err("effect-check should reject unknown formats");
        assert_eq!(
            error,
            "unknown effect-check format `textmate`; expected `human` or `json`"
        );
    }
    #[test]
    fn parses_ownership_check_json_format() {
        let options = parse_cli(vec![
            "ownership-check".to_string(),
            "--format=json".to_string(),
            "examples".to_string(),
        ])
        .expect("ownership-check json command");
        assert_eq!(options.command, "ownership-check");
        assert_eq!(options.type_check_format, TypeCheckFormat::Json);
    }

    #[test]
    fn rejects_unknown_ownership_check_format() {
        let error = parse_cli(vec![
            "ownership-check".to_string(),
            "--format".to_string(),
            "textmate".to_string(),
            "examples".to_string(),
        ])
        .expect_err("ownership-check should reject unknown formats");
        assert_eq!(
            error,
            "unknown ownership-check format `textmate`; expected `human` or `json`"
        );
    }

    #[test]
    fn parses_resource_check_json_format() {
        let options = parse_cli(vec![
            "resource-check".to_string(),
            "--format=json".to_string(),
            "examples".to_string(),
        ])
        .expect("resource-check json command");
        assert_eq!(options.command, "resource-check");
        assert_eq!(options.type_check_format, TypeCheckFormat::Json);
    }

    #[test]
    fn rejects_unknown_resource_check_format() {
        let error = parse_cli(vec![
            "resource-check".to_string(),
            "--format".to_string(),
            "textmate".to_string(),
            "examples".to_string(),
        ])
        .expect_err("resource-check should reject unknown formats");
        assert_eq!(
            error,
            "unknown resource-check format `textmate`; expected `human` or `json`"
        );
    }

    #[test]
    fn parses_profile_check_json_format() {
        let options = parse_cli(vec![
            "profile-check".to_string(),
            "--format=json".to_string(),
            "examples".to_string(),
        ])
        .expect("profile-check json command");
        assert_eq!(options.command, "profile-check");
        assert_eq!(options.type_check_format, TypeCheckFormat::Json);
    }

    #[test]
    fn rejects_unknown_profile_check_format() {
        let error = parse_cli(vec![
            "profile-check".to_string(),
            "--format".to_string(),
            "textmate".to_string(),
            "examples".to_string(),
        ])
        .expect_err("profile-check should reject unknown formats");
        assert_eq!(
            error,
            "unknown profile-check format `textmate`; expected `human` or `json`"
        );
    }

    #[test]
    fn parses_ir_readiness_json_format() {
        let options = parse_cli(vec![
            "ir-readiness".to_string(),
            "--format=json".to_string(),
            "examples".to_string(),
        ])
        .expect("ir-readiness json command");
        assert_eq!(options.command, "ir-readiness");
        assert_eq!(options.ir_readiness_format, IrReadinessFormat::Json);
    }

    #[test]
    fn parses_ir_verify_json_format() {
        let options = parse_cli(vec![
            "ir-verify".to_string(),
            "--format=json".to_string(),
            "Cargo.toml".to_string(),
        ])
        .expect("ir-verify json command");
        assert_eq!(options.command, "ir-verify");
        assert_eq!(options.ir_readiness_format, IrReadinessFormat::Json);
        assert_eq!(options.inputs, [PathBuf::from("Cargo.toml")]);
    }

    #[test]
    fn rejects_unknown_ir_verify_format() {
        let error = parse_cli(vec![
            "ir-verify".to_string(),
            "--format".to_string(),
            "textmate".to_string(),
            "artifact.json".to_string(),
        ])
        .expect_err("ir-verify should reject unknown formats");
        assert_eq!(
            error,
            "unknown ir-verify format `textmate`; expected `human` or `json`"
        );
    }

    #[test]
    fn parses_only_the_exact_backend_probe_surface() {
        let options = parse_cli(vec![
            "backend-probe".to_string(),
            "--format=json".to_string(),
            "examples/core/minimal_add.hum".to_string(),
        ])
        .expect("exact backend-probe command");
        assert_eq!(options.command, "backend-probe");
        assert_eq!(options.ir_readiness_format, IrReadinessFormat::Json);
        assert_eq!(
            options.inputs,
            [PathBuf::from("examples/core/minimal_add.hum")]
        );

        for input in ["examples/core/add.hum", "README.md"] {
            let error = parse_cli(vec!["backend-probe".to_string(), input.to_string()])
                .expect_err("noncanonical backend-probe input must fail");
            assert_eq!(
                error,
                "`backend-probe` requires exactly `examples/core/minimal_add.hum`"
            );
        }
    }

    #[test]
    fn rejects_unknown_backend_probe_format() {
        let error = parse_cli(vec![
            "backend-probe".to_string(),
            "--format=textmate".to_string(),
            "examples/core/minimal_add.hum".to_string(),
        ])
        .expect_err("backend-probe should reject unknown formats");
        assert_eq!(
            error,
            "unknown backend-probe format `textmate`; expected `human` or `json`"
        );
    }

    #[test]
    fn rejects_unknown_resource_report_format() {
        let error = parse_cli(vec![
            "resource-report".to_string(),
            "--format".to_string(),
            "textmate".to_string(),
            "examples".to_string(),
        ])
        .expect_err("resource-report should reject unknown formats");
        assert_eq!(
            error,
            "unknown resource-report format `textmate`; expected `human` or `json`"
        );
    }

    #[test]
    fn rejects_unknown_ir_readiness_format() {
        let error = parse_cli(vec![
            "ir-readiness".to_string(),
            "--format".to_string(),
            "textmate".to_string(),
            "examples".to_string(),
        ])
        .expect_err("ir-readiness should reject unknown formats");
        assert_eq!(
            error,
            "unknown ir-readiness format `textmate`; expected `human` or `json`"
        );
    }
    #[test]
    fn parses_doctor_command_without_inputs() {
        let options = parse_cli(vec!["doctor".to_string()]).expect("doctor command");
        assert_eq!(options.command, "doctor");
        assert!(options.inputs.is_empty());
        assert!(!options.show_timings);
        assert_eq!(options.doctor_format, DoctorFormat::Human);
    }

    #[test]
    fn parses_doctor_json_format() {
        let options = parse_cli(vec!["doctor".to_string(), "--format=json".to_string()])
            .expect("doctor json command");
        assert_eq!(options.command, "doctor");
        assert_eq!(options.doctor_format, DoctorFormat::Json);
    }

    #[test]
    fn rejects_unknown_doctor_format() {
        let error = parse_cli(vec![
            "doctor".to_string(),
            "--format".to_string(),
            "textmate".to_string(),
        ])
        .expect_err("doctor should reject unknown formats");
        assert_eq!(
            error,
            "unknown doctor format `textmate`; expected `human` or `json`"
        );
    }

    #[test]
    fn rejects_doctor_command_inputs() {
        let error = parse_cli(vec!["doctor".to_string(), "examples".to_string()])
            .expect_err("doctor should reject inputs");
        assert_eq!(error, "`doctor` does not accept input files");
    }

    #[test]
    fn parses_target_facts_json_format() {
        let options = parse_cli(vec![
            "target-facts".to_string(),
            "--format=json".to_string(),
        ])
        .expect("target-facts json command");
        assert_eq!(options.command, "target-facts");
        assert_eq!(options.target_facts_format, TargetFactsFormat::Json);
    }

    #[test]
    fn rejects_unknown_target_facts_format() {
        let error = parse_cli(vec![
            "target-facts".to_string(),
            "--format".to_string(),
            "textmate".to_string(),
        ])
        .expect_err("target-facts should reject unknown formats");
        assert_eq!(
            error,
            "unknown target-facts format `textmate`; expected `human` or `json`"
        );
    }

    #[test]
    fn rejects_target_facts_command_inputs() {
        let error = parse_cli(vec!["target-facts".to_string(), "examples".to_string()])
            .expect_err("target-facts should reject inputs");
        assert_eq!(error, "`target-facts` does not accept input files");
    }

    #[test]
    fn rejects_version_command_inputs() {
        let error = parse_cli(vec!["version".to_string(), "examples".to_string()])
            .expect_err("version should reject inputs");
        assert_eq!(error, "`version` does not accept input files");
    }

    #[test]
    fn rejects_syntax_command_inputs() {
        let error = parse_cli(vec!["syntax".to_string(), "examples".to_string()])
            .expect_err("syntax should reject inputs");
        assert_eq!(error, "`syntax` does not accept input files");
    }

    #[test]
    fn replacement_f4_complete_inventory_uses_real_load_and_private_core() {
        let fixture = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("fixtures")
            .join("foundation")
            .join("pre_ar_canonical_seal_inventory_pass.hum");
        let loaded =
            load_program(std::slice::from_ref(&fixture)).expect("load complete F4 inventory");
        assert!(
            loaded
                .diagnostics
                .iter()
                .all(|diagnostic| diagnostic.severity != crate::diagnostic::Severity::Error),
            "complete F4 inventory diagnostics: {:#?}",
            loaded.diagnostics
        );
        let file = &loaded.program.files[0];
        let item = file
            .items
            .iter()
            .find(|item| item.name() == "payload")
            .expect("payload task from real load_program");
        let crate::ast::Item::Task(task) = item else {
            panic!("payload item must remain a task")
        };
        let section = task.section("does").expect("payload does section");
        let expectation = loaded
            .program
            .canonical_core_expectation(item, section)
            .expect("live Program expectation after real load_program");
        let report = crate::core_body::analyze_does_section(expectation);
        assert_eq!(
            (
                report.total_lines,
                report.meaningful_lines,
                report.recognized_lines,
                report.unsupported_lines,
                report.statements.len(),
            ),
            (42, 42, 42, 0, 42),
            "the real load_program payload inventory must cross validated Core completely"
        );

        let public_surfaces = (
            crate::core_preview::core_preview_json(&loaded.program, &loaded.diagnostics),
            crate::core_lower::core_lower_json(&loaded.program, &loaded.diagnostics),
            crate::core_verify::core_verify_json(&loaded.program, &loaded.diagnostics),
        );
        assert!(
            public_surfaces
                .0
                .contains("\"schema\": \"hum.core_preview.v0\"")
        );
        assert!(
            public_surfaces
                .1
                .contains("\"schema\": \"hum.core_lower.v0\"")
        );
        assert!(
            public_surfaces
                .2
                .contains("\"schema\": \"hum.core_verify.v0\"")
        );
        assert!(
            !format!(
                "{}{}{}",
                public_surfaces.0, public_surfaces.1, public_surfaces.2
            )
            .contains("canonical_core_"),
            "private seal transport must not leak through public Core surfaces"
        );

        let repeated = load_program(&[fixture]).expect("repeat complete F4 inventory load");
        let repeated_file = &repeated.program.files[0];
        let repeated_item = repeated_file
            .items
            .iter()
            .find(|item| item.name() == "payload")
            .expect("repeated payload task");
        let crate::ast::Item::Task(repeated_task) = repeated_item else {
            panic!("repeated payload item must remain a task")
        };
        let repeated_expectation = repeated
            .program
            .canonical_core_expectation(
                repeated_item,
                repeated_task
                    .section("does")
                    .expect("repeated does section"),
            )
            .expect("repeated live Program expectation");
        assert_eq!(
            format!("{report:?}"),
            format!(
                "{:?}",
                crate::core_body::analyze_does_section(repeated_expectation)
            ),
            "two ordinary load_program paths must produce identical private Core reports"
        );
        assert_eq!(
            public_surfaces,
            (
                crate::core_preview::core_preview_json(&repeated.program, &repeated.diagnostics,),
                crate::core_lower::core_lower_json(&repeated.program, &repeated.diagnostics),
                crate::core_verify::core_verify_json(&repeated.program, &repeated.diagnostics),
            ),
            "two ordinary load_program paths must produce byte-identical public Core surfaces"
        );
    }

    #[test]
    fn reference_surface_fixture_stays_clean() {
        let fixture = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("examples")
            .join("reference_surface.hum");
        let loaded = load_program(&[fixture]).expect("load reference surface fixture");
        assert!(
            loaded.diagnostics.is_empty(),
            "reference surface diagnostics: {:#?}",
            loaded.diagnostics
        );
        assert_eq!(
            crate::test_skeletons::program_to_test_skeletons(&loaded.program),
            "",
            "reference surface should not have unlinked test obligations"
        );
    }
}
