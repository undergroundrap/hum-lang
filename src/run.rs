use std::cell::RefCell;
use std::collections::{BTreeMap, BTreeSet, VecDeque};
use std::ffi::{OsStr, OsString};
use std::io::{self, Write};
use std::process::ExitCode;
use std::rc::Rc;
use std::sync::Arc;

use crate::app_entry;
use crate::ast::{App, Item, ParamPermission, Program, SectionLine, Task};
use crate::callable::{self, CallableAnalysis};
use crate::capability_root::{self, FilePolicyFact, OutputPolicyFact, ReplayPolicyFact};
use crate::core_body::{self, BodyStatement};
use crate::diagnostic::{
    Diagnostic, DiagnosticCode, DiagnosticOccurrence, DiagnosticOccurrenceCollector,
    DiagnosticOccurrenceSet, Span,
};
use crate::element_place;
use crate::field_place;
use crate::file_read::{
    FileLocalityAdapter, FileLocalityError, FileObjectIdentity, FileReadAdapter,
    FileReadAdapterError, FileReadLimit, HostFileLocalityAdapter, HostFileReadAdapter,
    OpenProgress, bind_walked_to_opened,
};
use crate::full_type_check::{ListReplaceElement, ListReplaceIndex, ListReplaceType};
use crate::graph::is_meaningful_line_text;
use crate::native_path::{LocalityEvidence, ValidatedNativePath, validate_native_path_lexical};
use crate::native_program;
use crate::operator_grant::{GrantDecision, OperatorGrantPolicy};
use crate::ownership_check;
use crate::predicate::{self, Arithmetic, Comparison, Expr, PredicateAst, RecognitionStatus};
use crate::return_dependency;
use crate::type_check;
use crate::typed_failure::{self, FailureVariant};
use crate::writable_field_alias::{self, AliasAnalysis, AliasBinding, AliasIssueKind};

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RunOutcome {
    Success(String),
    AppSuccess,
    Failure(String),
    AppFailure(String),
    ContractViolation,
    PreflightRejected,
    NativeFailure(String),
    Trap(String),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RunReport {
    pub outcome: RunOutcome,
    pub(crate) app_failure: Option<FailureValue>,
    pub diagnostics: Vec<Diagnostic>,
    pub authority_events: Vec<AuthorityAuditEvent>,
}

pub(crate) const OUTPUT_LIMIT_BYTES: usize = 1024 * 1024;
const DIAGNOSTIC_PREFLIGHT_REJECTED: &str = "diagnostic-preflight-rejected-v0";

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AuthorityAuditEvent {
    pub event_id: String,
    pub event_sequence: usize,
    pub request_id: String,
    pub source_policy_id: String,
    pub event_kind: &'static str,
    pub authority_surface: &'static str,
    pub capability_id: &'static str,
    pub grant_kind: &'static str,
    pub grant_scope: &'static str,
    pub grant_strength: &'static str,
    pub grant_lifetime: &'static str,
    pub app_name: Option<String>,
    pub task: String,
    pub call_span: Span,
    pub source_route: Vec<String>,
    pub source_route_spans: Vec<Span>,
    pub source_task_authorized: bool,
    pub source_app_authorized: bool,
    pub operator_allow_present: bool,
    pub operator_deny_present: bool,
    pub effective_decision: &'static str,
    pub decision_reason: &'static str,
    pub adapter_called: bool,
    pub byte_count: usize,
    pub requested_byte_limit: Option<i64>,
    pub replay_index: Option<usize>,
    pub replay_tick: Option<i64>,
    pub native_path_identity: Option<OsString>,
    pub native_path_matched: Option<bool>,
    pub locality_status: Option<&'static str>,
    pub result: &'static str,
    pub locality_classification: Option<&'static str>,
    pub locality_evidence: Option<Vec<String>>,
    pub trust_locality_present: bool,
    pub trust_attested_path: Option<OsString>,
    pub trust_allowed_path: Option<OsString>,
    pub classifier_reason: Option<&'static str>,
    pub bound_file_identity: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct OutputAdapterError;

pub(crate) trait OutputAdapter {
    fn write(&mut self, bytes: &[u8]) -> Result<(), OutputAdapterError>;
}

pub(crate) struct StdoutOutputAdapter;

impl OutputAdapter for StdoutOutputAdapter {
    fn write(&mut self, bytes: &[u8]) -> Result<(), OutputAdapterError> {
        io::stdout()
            .lock()
            .write_all(bytes)
            .map_err(|_| OutputAdapterError)
    }
}

#[cfg(test)]
struct DeniedOutputAdapter;

#[cfg(test)]
impl OutputAdapter for DeniedOutputAdapter {
    fn write(&mut self, _bytes: &[u8]) -> Result<(), OutputAdapterError> {
        Err(OutputAdapterError)
    }
}

struct OutputRuntime<'a> {
    adapter: &'a mut dyn OutputAdapter,
    successful_bytes: usize,
}

pub(crate) trait ReplayAdapter {
    fn next_tick(&mut self) -> Option<i64>;
}

pub(crate) struct RunnerReplayAdapter {
    ticks: VecDeque<i64>,
}

pub(crate) struct RunAdapters<'a> {
    output: &'a mut dyn OutputAdapter,
    replay: &'a mut dyn ReplayAdapter,
    file_locality: &'a mut dyn FileLocalityAdapter,
    file: &'a mut dyn FileReadAdapter,
}

impl RunnerReplayAdapter {
    pub(crate) fn new(ticks: Vec<i64>) -> Self {
        Self {
            ticks: ticks.into(),
        }
    }
}

impl ReplayAdapter for RunnerReplayAdapter {
    fn next_tick(&mut self) -> Option<i64> {
        self.ticks.pop_front()
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct NativeIntegerSignRun {
    pub(crate) execution: crate::backend_cranelift::NativeIntegerSignExecution,
    pub(crate) output_bytes: usize,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct NativeConstantTextRun {
    pub(crate) execution: crate::backend_cranelift::NativeConstantTextExecution,
    pub(crate) output_bytes: usize,
}

pub(crate) fn run_native_constant_text(
    program: &Program,
    diagnostics: &[Diagnostic],
    layout: &crate::app_entry::CanonicalNativeLayout<'_>,
    authority: &crate::type_check::CanonicalConstantTextTypeAuthority,
    raw_args: &[OsString],
    grant_policy: &OperatorGrantPolicy,
    output_adapter: &mut dyn OutputAdapter,
) -> Result<NativeConstantTextRun, String> {
    let decision = grant_policy.stdout_write_decision();
    if decision != GrantDecision::Allowed {
        return Err(format!(
            "OutputError.{}: stdout.write operator consent denied",
            decision.reason()
        ));
    }
    if !raw_args.is_empty() {
        return Err(format!(
            "native constant-Text output requires zero arguments; got {}",
            raw_args.len()
        ));
    }
    let artifact = crate::backend_input::canonical_constant_text_artifact(
        program,
        diagnostics,
        layout,
        authority,
    )
    .ok_or_else(|| "native constant-Text backend-input admission failed".to_string())?;
    let execution = crate::ir_verify::with_verified_constant_text_backend_input(
        program,
        diagnostics,
        layout,
        authority,
        artifact.bytes(),
        |capability| crate::backend_cranelift::execute_constant_text(&capability),
    )
    .map_err(str::to_string)??;
    if crate::ir_readiness::authenticated_constant_text_native_readiness(&execution) != Some((1, 1))
    {
        return Err("native constant-Text readiness was incomplete".to_string());
    }
    let bytes = execution.literal.as_bytes();
    if bytes.len() > OUTPUT_LIMIT_BYTES {
        return Err("OutputError.limit_exceeded: native output exceeded the bound".to_string());
    }
    output_adapter
        .write(bytes)
        .map_err(|_| "OutputError.adapter_rejected: native output write failed".to_string())?;
    Ok(NativeConstantTextRun {
        output_bytes: bytes.len(),
        execution,
    })
}

pub(crate) fn run_native_integer_sign(
    program: &Program,
    diagnostics: &[Diagnostic],
    layout: &crate::app_entry::CanonicalNativeLayout<'_>,
    raw_args: &[OsString],
    grant_policy: &OperatorGrantPolicy,
    output_adapter: &mut dyn OutputAdapter,
) -> Result<NativeIntegerSignRun, String> {
    let decision = grant_policy.stdout_write_decision();
    if decision != GrantDecision::Allowed {
        return Err(format!(
            "OutputError.{}: stdout.write operator consent denied",
            decision.reason()
        ));
    }
    let [raw_argument] = raw_args else {
        return Err(format!(
            "native integer_sign requires exactly one Int argument; got {}",
            raw_args.len()
        ));
    };
    let Value::Int(value) = parse_arg("Int", raw_argument, true)? else {
        return Err("native integer_sign argument was not an Int".to_string());
    };
    let artifact =
        crate::backend_input::canonical_integer_sign_artifact(program, diagnostics, layout)
            .ok_or_else(|| "native integer_sign backend-input admission failed".to_string())?;
    let execution = crate::ir_verify::with_verified_integer_sign_backend_input(
        program,
        diagnostics,
        layout,
        artifact.bytes(),
        |capability| crate::backend_cranelift::execute_integer_sign(&capability, value),
    )
    .map_err(str::to_string)??;
    if crate::ir_readiness::authenticated_integer_sign_native_readiness(&execution) != Some((1, 1))
    {
        return Err("native integer_sign readiness was incomplete".to_string());
    }
    let bytes = execution.literal.as_bytes();
    let output_bytes = bytes.len();
    if bytes.len() > OUTPUT_LIMIT_BYTES {
        return Err("OutputError.limit_exceeded: native output exceeded the bound".to_string());
    }
    output_adapter
        .write(bytes)
        .map_err(|_| "OutputError.adapter_rejected: native output write failed".to_string())?;
    Ok(NativeIntegerSignRun {
        execution,
        output_bytes,
    })
}

struct ReplayRuntime<'a> {
    adapter: &'a mut dyn ReplayAdapter,
    consumed: usize,
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum Value {
    Unit,
    Int(i64),
    Bool(bool),
    Text(String),
    Record(BTreeMap<String, Value>),
    List(Vec<Value>),
    Variant(String),
    Path(ValidatedNativePath),
    TextRowIndex(Rc<RefCell<std::collections::HashMap<String, i64>>>),
    Callable {
        target_definition_id: String,
    },
    #[cfg(test)]
    CloneSentinel(CloneSentinel),
}

#[cfg(test)]
#[derive(Debug, PartialEq, Eq)]
struct CloneSentinel;

#[cfg(test)]
impl Clone for CloneSentinel {
    fn clone(&self) -> Self {
        panic!("list replacement cloned an unrelated element")
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum Evaluated {
    Value(Value),
    Failure(FailureValue),
    ContractViolation,
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum Flow {
    Continue,
    Return {
        value: Value,
        root: Option<String>,
        span: Span,
    },
    Fail(FailureValue),
    ContractViolation,
}

#[derive(Debug, Clone)]
struct ExecLine {
    text: String,
    location: String,
    span: Span,
}

struct IndexTextOrigin<'a> {
    slot: &'a std::cell::Cell<Option<(usize, usize)>>,
    previous: Option<(usize, usize)>,
}

impl<'a> IndexTextOrigin<'a> {
    fn enter(slot: &'a std::cell::Cell<Option<(usize, usize)>>, source: (usize, usize)) -> Self {
        Self {
            slot,
            previous: slot.replace(Some(source)),
        }
    }
}

impl Drop for IndexTextOrigin<'_> {
    fn drop(&mut self) {
        self.slot.set(self.previous);
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum RuntimePermission {
    Borrow,
    Change,
    Consume,
    Local,
}

#[derive(Debug, Clone)]
struct RuntimeBinding {
    value: Value,
    definition_id: Option<String>,
    permission: RuntimePermission,
    writable: bool,
    moved_at: Option<Span>,
    moved_by: Option<String>,
    linear: bool,
    view: Option<RuntimeView>,
    writable_alias_source: Option<String>,
    storage_identity: Option<Rc<()>>,
    list_replace_borrow: Option<RuntimeBorrow>,
    list_replace_checked_type: Option<Rc<ListReplaceElement>>,
}

#[derive(Debug, Clone)]
struct RuntimeBorrow {
    root: Rc<()>,
    at: Span,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum RuntimeViewKind {
    Field,
    Element,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum RuntimeViewInvalidationKind {
    FieldWrite,
    ListAppend,
}

#[derive(Debug, Clone)]
struct RuntimeViewInvalidation {
    span: Span,
    kind: RuntimeViewInvalidationKind,
}

#[derive(Debug, Clone)]
struct RuntimeView {
    kind: RuntimeViewKind,
    source_place: String,
    bound_at: Span,
    invalidated_by: Option<RuntimeViewInvalidation>,
}

impl RuntimeBinding {
    fn parameter(value: Value, permission: ParamPermission, definition_id: Option<String>) -> Self {
        Self {
            value,
            definition_id,
            permission: RuntimePermission::from(permission),
            writable: permission != ParamPermission::Borrow,
            moved_at: None,
            moved_by: None,
            linear: false,
            view: None,
            writable_alias_source: None,
            storage_identity: None,
            list_replace_borrow: None,
            list_replace_checked_type: None,
        }
    }

    fn local(value: Value, linear: bool) -> Self {
        Self {
            value,
            definition_id: None,
            permission: RuntimePermission::Local,
            writable: false,
            moved_at: None,
            moved_by: None,
            linear,
            view: None,
            writable_alias_source: None,
            storage_identity: None,
            list_replace_borrow: None,
            list_replace_checked_type: None,
        }
    }

    fn mutable_local(value: Value, linear: bool) -> Self {
        Self {
            value,
            definition_id: None,
            permission: RuntimePermission::Local,
            writable: true,
            moved_at: None,
            moved_by: None,
            linear,
            view: None,
            writable_alias_source: None,
            storage_identity: None,
            list_replace_borrow: None,
            list_replace_checked_type: None,
        }
    }

    fn writable_alias(source_place: String) -> Self {
        Self {
            value: Value::Unit,
            definition_id: None,
            permission: RuntimePermission::Local,
            writable: true,
            moved_at: None,
            moved_by: None,
            linear: false,
            view: None,
            writable_alias_source: Some(source_place),
            storage_identity: None,
            list_replace_borrow: None,
            list_replace_checked_type: None,
        }
    }

    fn view(value: Value, kind: RuntimeViewKind, source_place: String, bound_at: Span) -> Self {
        Self {
            value,
            definition_id: None,
            permission: RuntimePermission::Local,
            writable: false,
            moved_at: None,
            moved_by: None,
            linear: false,
            view: Some(RuntimeView {
                kind,
                source_place,
                bound_at,
                invalidated_by: None,
            }),
            writable_alias_source: None,
            storage_identity: None,
            list_replace_borrow: None,
            list_replace_checked_type: None,
        }
    }
}

impl From<ParamPermission> for RuntimePermission {
    fn from(permission: ParamPermission) -> Self {
        match permission {
            ParamPermission::Borrow => RuntimePermission::Borrow,
            ParamPermission::Change => RuntimePermission::Change,
            ParamPermission::Consume => RuntimePermission::Consume,
        }
    }
}

type Env = BTreeMap<String, RuntimeBinding>;
type DisplacedBindings = BTreeMap<String, Option<RuntimeBinding>>;

#[derive(Debug, Clone)]
struct ActiveIteration {
    root: Option<String>,
    span: Span,
    binding: Option<Rc<()>>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct FailureValue {
    root: FailureVariant,
    root_origin: Span,
    file_event_sequence: Option<usize>,
    steps: Vec<FailureStep>,
    requested_byte_limit: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum FailureStep {
    Propagate {
        span: Span,
        callee: String,
    },
    Wrap {
        outer: FailureVariant,
        span: Span,
        callee: String,
    },
}

impl FailureValue {
    fn root(root: FailureVariant, root_origin: Span) -> Self {
        Self {
            root,
            root_origin,
            file_event_sequence: None,
            steps: Vec::new(),
            requested_byte_limit: None,
        }
    }

    fn propagate(mut self, span: Span, callee: String) -> Self {
        self.steps.push(FailureStep::Propagate { span, callee });
        self
    }

    fn wrap(mut self, outer: FailureVariant, span: Span, callee: String) -> Self {
        self.steps.push(FailureStep::Wrap {
            outer,
            span,
            callee,
        });
        self
    }

    fn identity(&self) -> String {
        self.steps
            .iter()
            .rev()
            .find_map(|step| match step {
                FailureStep::Wrap { outer, .. } => Some(outer.identity()),
                FailureStep::Propagate { .. } => None,
            })
            .unwrap_or_else(|| self.root.identity())
    }

    pub(crate) fn causal_chain(
        &self,
    ) -> impl Iterator<Item = (&FailureVariant, &Span, Option<usize>)> {
        self.steps
            .iter()
            .rev()
            .filter_map(|step| match step {
                FailureStep::Wrap { outer, span, .. } => Some((outer, span, None)),
                FailureStep::Propagate { .. } => None,
            })
            .chain(std::iter::once((
                &self.root,
                &self.root_origin,
                self.file_event_sequence,
            )))
    }

    fn render(&self) -> String {
        let identities = self
            .steps
            .iter()
            .rev()
            .filter_map(|step| match step {
                FailureStep::Wrap { outer, .. } => Some(outer.identity()),
                FailureStep::Propagate { .. } => None,
            })
            .chain(std::iter::once(self.root.identity()))
            .collect::<Vec<_>>();
        let mut out = format!("failure: {}", identities[0]);
        let mut wrap_index = 0;
        for step in self.steps.iter().rev() {
            match step {
                FailureStep::Propagate { span, callee } => out.push_str(&format!(
                    "\n  propagated at {} while calling `{callee}`",
                    location(span)
                )),
                FailureStep::Wrap {
                    outer: _,
                    span,
                    callee,
                } => {
                    out.push_str(&format!(
                        "\n  wrapped at {} while calling `{callee}`",
                        location(span)
                    ));
                    wrap_index += 1;
                    out.push_str(&format!("\ncaused by: {}", identities[wrap_index]));
                }
            }
        }
        out.push_str(&format!(
            "\n  originated at {}",
            location(&self.root_origin)
        ));
        if let Some(limit) = self.requested_byte_limit {
            out.push_str(&format!("\n  requested byte limit: {limit}"));
        }
        out
    }
}

#[cfg(test)]
pub fn run_program(program: &Program, entry: Option<&str>, raw_args: &[String]) -> RunReport {
    let mut adapter = DeniedOutputAdapter;
    let mut replay = RunnerReplayAdapter::new(Vec::new());
    let raw_args = raw_args.iter().map(OsString::from).collect::<Vec<_>>();
    run_program_with_adapters(
        program,
        entry,
        &raw_args,
        &OperatorGrantPolicy::default(),
        &mut adapter,
        &mut replay,
    )
}

#[cfg(test)]
pub(crate) fn run_program_with_output(
    program: &Program,
    entry: Option<&str>,
    raw_args: &[String],
    grant_policy: &OperatorGrantPolicy,
    output_adapter: &mut dyn OutputAdapter,
) -> RunReport {
    let mut replay = RunnerReplayAdapter::new(Vec::new());
    let raw_args = raw_args.iter().map(OsString::from).collect::<Vec<_>>();
    run_program_with_adapters(
        program,
        entry,
        &raw_args,
        grant_policy,
        output_adapter,
        &mut replay,
    )
}

#[cfg(test)]
pub(crate) fn run_program_with_adapters(
    program: &Program,
    entry: Option<&str>,
    raw_args: &[OsString],
    grant_policy: &OperatorGrantPolicy,
    output_adapter: &mut dyn OutputAdapter,
    replay_adapter: &mut dyn ReplayAdapter,
) -> RunReport {
    let occurrences = match runtime_occurrence_authority(program) {
        Ok(occurrences) => occurrences,
        Err(message) => {
            return RunReport {
                outcome: RunOutcome::Trap(message),
                app_failure: None,
                diagnostics: Vec::new(),
                authority_events: Vec::new(),
            };
        }
    };
    run_program_with_occurrences_and_adapters(
        program,
        &occurrences,
        entry,
        raw_args,
        grant_policy,
        output_adapter,
        replay_adapter,
    )
}

#[cfg(test)]
pub(crate) fn run_program_with_occurrences_and_adapters(
    program: &Program,
    diagnostic_occurrences: &DiagnosticOccurrenceSet,
    entry: Option<&str>,
    raw_args: &[OsString],
    grant_policy: &OperatorGrantPolicy,
    output_adapter: &mut dyn OutputAdapter,
    replay_adapter: &mut dyn ReplayAdapter,
) -> RunReport {
    run_cli_program_with_adapters(
        program,
        diagnostic_occurrences,
        entry,
        raw_args,
        grant_policy,
        output_adapter,
        replay_adapter,
        false,
        None,
    )
    .expect("standalone CLI admission is disabled")
}

#[allow(clippy::too_many_arguments)]
pub(crate) fn run_cli_program_with_adapters(
    program: &Program,
    diagnostic_occurrences: &DiagnosticOccurrenceSet,
    entry: Option<&str>,
    raw_args: &[OsString],
    grant_policy: &OperatorGrantPolicy,
    output_adapter: &mut dyn OutputAdapter,
    replay_adapter: &mut dyn ReplayAdapter,
    check_standalone_addition: bool,
    body_facts: Option<crate::full_type_check::BuiltinBodyFacts>,
) -> Result<RunReport, Vec<DiagnosticOccurrence>> {
    let mut file_adapter = HostFileReadAdapter;
    let mut locality_adapter = HostFileLocalityAdapter;
    run_program_with_admission(
        program,
        diagnostic_occurrences,
        entry,
        raw_args,
        grant_policy,
        RunAdapters {
            output: output_adapter,
            replay: replay_adapter,
            file_locality: &mut locality_adapter,
            file: &mut file_adapter,
        },
        check_standalone_addition,
        body_facts,
    )
}

/// In-memory `OutputAdapter` for JSON-mode capture: program output bytes
/// accumulate here instead of reaching stdout, so stdout carries only the
/// JSON envelope.
#[derive(Default)]
struct CapturedProgramOutput {
    bytes: Vec<u8>,
}

impl OutputAdapter for CapturedProgramOutput {
    fn write(&mut self, bytes: &[u8]) -> Result<(), OutputAdapterError> {
        self.bytes.extend_from_slice(bytes);
        Ok(())
    }
}

/// WO29 Slice A JSON-mode capture helper (Leaf C) for main.rs.
///
/// Executes the `hum run` pipeline with program output captured to bytes and
/// returns `(ExitCode, Vec<u8>, RunReport)`. Diagnostics, timings, and the
/// pipeline's locality evidence lines still go to stderr; stdout carries only
/// the envelope main.rs builds from the returned bytes and events.
///
/// The native dispatch mirrors the human-mode closure in `main.rs` exactly
/// (same feature match, same lineage check, same synthetic `RunReport`
/// shape) so the two modes cannot disagree.
#[cfg(test)]
#[allow(clippy::too_many_arguments)]
pub(crate) fn run_command_capture_json(
    program: &Program,
    diagnostics: &[Diagnostic],
    occurrences: &DiagnosticOccurrenceSet,
    entry: Option<&str>,
    raw_args: &[OsString],
    grant_policy: &OperatorGrantPolicy,
    replay_ticks: &[i64],
    native_layout: Option<&app_entry::CanonicalNativeLayout<'_>>,
    native_feature: Option<&native_program::NativeProgramFeature>,
) -> (ExitCode, Vec<u8>, RunReport) {
    run_cli_command_capture_json(
        program,
        diagnostics,
        occurrences,
        entry,
        raw_args,
        grant_policy,
        replay_ticks,
        native_layout,
        native_feature,
        false,
        None,
    )
    .expect("standalone CLI admission is disabled")
}

#[allow(clippy::too_many_arguments)]
pub(crate) fn run_cli_command_capture_json(
    program: &Program,
    diagnostics: &[Diagnostic],
    occurrences: &DiagnosticOccurrenceSet,
    entry: Option<&str>,
    raw_args: &[OsString],
    grant_policy: &OperatorGrantPolicy,
    replay_ticks: &[i64],
    native_layout: Option<&app_entry::CanonicalNativeLayout<'_>>,
    native_feature: Option<&native_program::NativeProgramFeature>,
    check_standalone_addition: bool,
    body_facts: Option<crate::full_type_check::BuiltinBodyFacts>,
) -> Result<(ExitCode, Vec<u8>, RunReport), Vec<DiagnosticOccurrence>> {
    let mut captured = CapturedProgramOutput::default();
    if let (Some(layout), Some(feature)) = (native_layout, native_feature) {
        let result = match feature {
            native_program::NativeProgramFeature::IntegerSign(authority) => {
                if authority.matches(program, layout) {
                    run_native_integer_sign(
                        program,
                        diagnostics,
                        layout,
                        raw_args,
                        grant_policy,
                        &mut captured,
                    )
                    .map(|_| ())
                } else {
                    Err("native integer-sign feature lineage failed".to_string())
                }
            }
            native_program::NativeProgramFeature::ConstantTextOutput(authority) => {
                run_native_constant_text(
                    program,
                    diagnostics,
                    layout,
                    authority,
                    raw_args,
                    grant_policy,
                    &mut captured,
                )
                .map(|_| ())
            }
        };
        let report = match result {
            Ok(()) => RunReport {
                outcome: RunOutcome::AppSuccess,
                app_failure: None,
                diagnostics: Vec::new(),
                authority_events: Vec::new(),
            },
            Err(message) => RunReport {
                outcome: RunOutcome::NativeFailure(message),
                app_failure: None,
                diagnostics: Vec::new(),
                authority_events: Vec::new(),
            },
        };
        // Mirrors main.rs `run_outcome_exit_code` so the ignored-here ExitCode
        // can never disagree with the human-mode renderer.
        let exit_code = match &report.outcome {
            RunOutcome::Success(_) | RunOutcome::AppSuccess => ExitCode::SUCCESS,
            RunOutcome::Failure(_)
            | RunOutcome::AppFailure(_)
            | RunOutcome::ContractViolation
            | RunOutcome::NativeFailure(_) => ExitCode::from(1),
            RunOutcome::PreflightRejected | RunOutcome::Trap(_) => ExitCode::from(2),
        };
        return Ok((exit_code, captured.bytes, report));
    }
    // The supplied replay ticks are honored in JSON mode exactly as in
    // human mode: the capture path must not silently substitute an empty
    // sequence.
    let mut replay = RunnerReplayAdapter::new(replay_ticks.to_vec());
    let report = run_cli_program_with_adapters(
        program,
        occurrences,
        entry,
        raw_args,
        grant_policy,
        &mut captured,
        &mut replay,
        check_standalone_addition,
        body_facts,
    )?;
    // Mirrors main.rs `run_outcome_exit_code` so the ignored-here ExitCode
    // can never disagree with the human-mode renderer.
    let exit_code = match &report.outcome {
        RunOutcome::Success(_) | RunOutcome::AppSuccess => ExitCode::SUCCESS,
        RunOutcome::Failure(_)
        | RunOutcome::AppFailure(_)
        | RunOutcome::ContractViolation
        | RunOutcome::NativeFailure(_) => ExitCode::from(1),
        RunOutcome::PreflightRejected | RunOutcome::Trap(_) => ExitCode::from(2),
    };
    Ok((exit_code, captured.bytes, report))
}

#[cfg(test)]
#[allow(clippy::too_many_arguments)]
pub(crate) fn run_program_with_occurrences_and_test_adapters(
    program: &Program,
    diagnostic_occurrences: &DiagnosticOccurrenceSet,
    entry: Option<&str>,
    raw_args: &[OsString],
    grant_policy: &OperatorGrantPolicy,
    output_adapter: &mut dyn OutputAdapter,
    replay_adapter: &mut dyn ReplayAdapter,
    file_locality_adapter: &mut dyn FileLocalityAdapter,
    file_adapter: &mut dyn FileReadAdapter,
) -> RunReport {
    run_program_with_occurrences_and_file_adapters(
        program,
        diagnostic_occurrences,
        entry,
        raw_args,
        grant_policy,
        RunAdapters {
            output: output_adapter,
            replay: replay_adapter,
            file_locality: file_locality_adapter,
            file: file_adapter,
        },
    )
}

#[cfg(all(test, any(windows, unix)))]
pub(crate) fn run_program_with_file_adapters(
    program: &Program,
    entry: Option<&str>,
    raw_args: &[OsString],
    grant_policy: &OperatorGrantPolicy,
    adapters: RunAdapters<'_>,
) -> RunReport {
    let occurrences = match runtime_occurrence_authority(program) {
        Ok(occurrences) => occurrences,
        Err(message) => {
            return RunReport {
                outcome: RunOutcome::Trap(message),
                app_failure: None,
                diagnostics: Vec::new(),
                authority_events: Vec::new(),
            };
        }
    };
    run_program_with_occurrences_and_file_adapters(
        program,
        &occurrences,
        entry,
        raw_args,
        grant_policy,
        adapters,
    )
}

#[cfg(test)]
fn run_program_with_occurrences_and_file_adapters(
    program: &Program,
    diagnostic_occurrences: &DiagnosticOccurrenceSet,
    entry: Option<&str>,
    raw_args: &[OsString],
    grant_policy: &OperatorGrantPolicy,
    adapters: RunAdapters<'_>,
) -> RunReport {
    run_program_with_admission(
        program,
        diagnostic_occurrences,
        entry,
        raw_args,
        grant_policy,
        adapters,
        false,
        None,
    )
    .expect("standalone CLI admission is disabled")
}

#[allow(clippy::too_many_arguments)]
fn run_program_with_admission(
    program: &Program,
    diagnostic_occurrences: &DiagnosticOccurrenceSet,
    entry: Option<&str>,
    raw_args: &[OsString],
    grant_policy: &OperatorGrantPolicy,
    adapters: RunAdapters<'_>,
    check_standalone_addition: bool,
    mut body_facts: Option<crate::full_type_check::BuiltinBodyFacts>,
) -> Result<RunReport, Vec<DiagnosticOccurrence>> {
    let mut replacement_sites = Vec::new();
    let index_source = ownership_check::text_row_index_source(program);
    let index_context = index_source
        .as_ref()
        .map(ownership_check::IndexOwnershipSource::prepare);
    let mut list_replace = ownership_check::list_replace_admission(program, index_context.as_ref());
    if list_replace.has_sites() || !list_replace.diagnostics.is_empty() {
        // Explicit entry normally skips full-type admission. This builtin
        // uses the same checked types before either interpreter entry runs.
        let mut diagnostics = if body_facts.is_some() {
            Vec::new()
        } else {
            crate::resolve::check_stage_diagnostics(program, &[])
        };
        if body_facts.is_none()
            && !diagnostics
                .iter()
                .any(|item| item.severity == crate::diagnostic::Severity::Error)
        {
            diagnostics.extend(type_check::check_stage_diagnostics(program, &diagnostics));
        }
        if let Some(facts) = &mut body_facts {
            replacement_sites = std::mem::take(&mut facts.list_replace_types);
        } else if !diagnostics
            .iter()
            .any(|item| item.severity == crate::diagnostic::Severity::Error)
        {
            match crate::full_type_check::check_stage_outcome_with_scope(
                program,
                &diagnostics,
                false,
                entry.is_some(),
            ) {
                Ok(outcome) => {
                    diagnostics.extend(outcome.diagnostics);
                    replacement_sites = outcome.list_replace_types;
                    body_facts = Some(crate::full_type_check::BuiltinBodyFacts {
                        list_replace_types: Vec::new(),
                        text_row_index: outcome.text_row_index,
                    });
                }
                Err(message) => {
                    return Ok(RunReport {
                        outcome: RunOutcome::Trap(message),
                        app_failure: None,
                        diagnostics: Vec::new(),
                        authority_events: Vec::new(),
                    });
                }
            }
        }
        diagnostics.retain(|item| item.severity == crate::diagnostic::Severity::Error);
        if diagnostics.is_empty() {
            diagnostics.append(&mut list_replace.diagnostics);
            if diagnostics.is_empty()
                && let Some(span) = list_replace.untyped_site(&replacement_sites)
            {
                diagnostics.push(Diagnostic::error(
                    DiagnosticCode::INVALID_CALL_ARGUMENT_TYPE,
                    "checked operand types are unavailable for list_replace",
                    Some(span.clone()),
                ));
            }
            if diagnostics.is_empty()
                && let Some(diagnostic) = list_replace.invalid_literal(&replacement_sites)
            {
                diagnostics.push(diagnostic);
            }
        }
        if !diagnostics.is_empty() {
            return Ok(RunReport {
                outcome: RunOutcome::PreflightRejected,
                app_failure: None,
                diagnostics,
                authority_events: Vec::new(),
            });
        }
    }
    let output_policies = output_policy_map(capability_root::output_policy_facts(program));
    let replay_policies = replay_policy_map(capability_root::replay_policy_facts(program));
    let file_policies = file_policy_map(capability_root::file_policy_facts(program));
    let predicate_analysis = predicate::analyze_program(program);
    let callable_analysis = callable::analyze_program(program);
    let diagnostic_occurrence_collector =
        match DiagnosticOccurrenceCollector::from_authority(diagnostic_occurrences) {
            Ok(collector) => collector,
            Err(error) => {
                return Ok(RunReport {
                    outcome: RunOutcome::Trap(format!("diagnostic invariant failure: {error:?}")),
                    app_failure: None,
                    diagnostics: Vec::new(),
                    authority_events: Vec::new(),
                });
            }
        };
    let interpreter = Interpreter {
        program,
        explicit_calls: entry.map(|_| ExplicitTaskCalls::new(program)),
        callable_analysis,
        predicate_analysis,
        diagnostics: RefCell::new(Vec::new()),
        diagnostic_occurrences: RefCell::new(diagnostic_occurrence_collector),
        list_replace: replacement_sites,
        list_replace_ownership: list_replace,
        index_admission: RefCell::new(ownership_check::TextRowIndexAdmission::default()),
        index_execution: std::cell::Cell::new(false),
        index_text_origin: std::cell::Cell::new(None),
        active_iterations: RefCell::new(Vec::new()),
        active_app: RefCell::new(None),
        grant_policy,
        output: RefCell::new(OutputRuntime {
            adapter: adapters.output,
            successful_bytes: 0,
        }),
        replay: RefCell::new(ReplayRuntime {
            adapter: adapters.replay,
            consumed: 0,
        }),
        file_adapter: RefCell::new(adapters.file),
        file_locality: RefCell::new(adapters.file_locality),
        output_policies,
        replay_policies,
        file_policies,
        output_call_cursors: RefCell::new(BTreeMap::new()),
        replay_call_cursors: RefCell::new(BTreeMap::new()),
        file_call_cursors: RefCell::new(BTreeMap::new()),
        output_task_call_cursors: RefCell::new(BTreeMap::new()),
        active_task_route: RefCell::new(Vec::new()),
        active_task_definition_ids: RefCell::new(Vec::new()),
        active_call_route: RefCell::new(Vec::new()),
        active_callable_applications: RefCell::new(Vec::new()),
        authority_events: RefCell::new(Vec::new()),
    };
    let mut app_failure = None;
    let outcome = match interpreter.run(
        entry,
        raw_args,
        check_standalone_addition,
        body_facts,
        index_context.as_ref(),
    ) {
        Ok(InterpreterCompletion::StandaloneRejected(occurrences)) => return Err(occurrences),
        Ok(InterpreterCompletion::Executed(TaskResult::Returned(value), false)) => {
            match display_value(&value) {
                Ok(display) => RunOutcome::Success(display),
                Err(message) => RunOutcome::Trap(message),
            }
        }
        Ok(InterpreterCompletion::Executed(TaskResult::Returned(Value::Unit), true)) => {
            RunOutcome::AppSuccess
        }
        Ok(InterpreterCompletion::Executed(TaskResult::Returned(_), true)) => RunOutcome::Trap(
            "app start returned a non-Unit value after static checking".to_string(),
        ),
        Ok(InterpreterCompletion::Executed(TaskResult::Failed(value), false)) => {
            RunOutcome::Failure(value.render())
        }
        Ok(InterpreterCompletion::Executed(TaskResult::Failed(value), true)) => {
            let rendered = value.render();
            app_failure = Some(value);
            RunOutcome::AppFailure(rendered)
        }
        Ok(InterpreterCompletion::Executed(TaskResult::ContractViolation, _)) => {
            RunOutcome::ContractViolation
        }
        Err(message) if message == DIAGNOSTIC_PREFLIGHT_REJECTED => RunOutcome::PreflightRejected,
        Err(message) => RunOutcome::Trap(message),
    };
    let diagnostics = interpreter.diagnostics.into_inner();
    let authority_events = interpreter.authority_events.into_inner();
    Ok(RunReport {
        outcome,
        app_failure,
        diagnostics,
        authority_events,
    })
}

#[cfg(test)]
fn runtime_occurrence_authority(program: &Program) -> Result<DiagnosticOccurrenceSet, String> {
    let mut source_occurrences = app_entry::diagnostic_occurrence_set(program);
    source_occurrences
        .extend_owned(&crate::path_boundary::diagnostic_occurrence_set(program))
        .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
    source_occurrences
        .extend_owned(&capability_root::diagnostic_occurrence_set(program))
        .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
    let diagnostics = source_occurrences
        .normalized_occurrences()
        .into_iter()
        .map(|occurrence| occurrence.diagnostic().clone())
        .collect::<Vec<_>>();
    let mut occurrences = crate::profile_check::diagnostic_occurrence_set_from_source(
        program,
        &diagnostics,
        &source_occurrences,
    )
    .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
    for occurrence in callable::diagnostic_occurrences(program) {
        occurrences
            .insert_owned(occurrence)
            .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
    }
    Ok(occurrences)
}

fn occurrence_public_order(
    left: &DiagnosticOccurrence,
    right: &DiagnosticOccurrence,
) -> std::cmp::Ordering {
    fn display_site(occurrence: &DiagnosticOccurrence) -> (&str, usize, usize) {
        occurrence
            .diagnostic()
            .span
            .as_ref()
            .map_or(("", usize::MAX, usize::MAX), |span| {
                (span.file.as_str(), span.line, span.column)
            })
    }
    display_site(left)
        .cmp(&display_site(right))
        .then_with(|| left.semantic_origin().cmp(right.semantic_origin()))
        .then_with(|| left.id().cmp(right.id()))
}

fn task_reachability_mask(program: &Program, reachable_tasks: &[&Task]) -> Vec<bool> {
    let reachable = reachable_tasks
        .iter()
        .map(|task| crate::resolve::semantic_task_identity(program, task))
        .collect::<BTreeSet<_>>();
    fn collect(
        program: &Program,
        items: &[Item],
        reachable: &BTreeSet<String>,
        out: &mut Vec<bool>,
    ) {
        for item in items {
            match item {
                Item::App(app) => collect(program, &app.items, reachable, out),
                Item::Task(task) => out.push(
                    reachable.contains(&crate::resolve::semantic_task_identity(program, task)),
                ),
                Item::Type(_) | Item::Store(_) | Item::Test(_) => {}
            }
        }
    }
    let mut mask = Vec::new();
    for file in &program.files {
        collect(program, &file.items, &reachable, &mut mask);
    }
    mask
}

fn runtime_type_scope(program: &Program, reachable_tasks: &[&Task]) -> Program {
    fn replace_param_type(param: &mut crate::ast::Param) {
        param.ty = "Int".to_string();
        param.type_syntax.kind = crate::ast::TypeSyntaxKind::Named {
            name: "Int".to_string(),
        };
    }

    fn retain_reachable_signatures(
        items: &mut [Item],
        reachability: &mut impl Iterator<Item = bool>,
    ) {
        for item in items {
            match item {
                Item::App(app) => retain_reachable_signatures(&mut app.items, reachability),
                Item::Task(task) => {
                    let reachable = reachability.next().expect("task reachability mask");
                    for param in &mut task.params {
                        if !reachable
                            || matches!(
                                param.type_syntax.kind,
                                crate::ast::TypeSyntaxKind::Callable(_)
                                    | crate::ast::TypeSyntaxKind::CallableCandidate { .. }
                            )
                        {
                            replace_param_type(param);
                        }
                    }
                    if !reachable {
                        if task.result.is_some() {
                            task.result = Some("Int".to_string());
                        }
                        if let Some(result) = &mut task.result_syntax {
                            result.kind = crate::ast::TypeSyntaxKind::Named {
                                name: "Int".to_string(),
                            };
                        }
                    }
                }
                Item::Test(test) => {
                    for param in &mut test.params {
                        replace_param_type(param);
                    }
                }
                Item::Type(type_def) => {
                    for field in &mut type_def.fields {
                        field.ty = "Int".to_string();
                    }
                }
                Item::Store(store) => store.ty = "Int".to_string(),
            }
        }
    }

    let mut scoped = program.clone();
    let mut reachability = task_reachability_mask(program, reachable_tasks).into_iter();
    for file in &mut scoped.files {
        retain_reachable_signatures(&mut file.items, &mut reachability);
    }
    assert!(reachability.next().is_none());
    scoped
}

fn output_policy_map(
    facts: Vec<OutputPolicyFact>,
) -> BTreeMap<(String, usize), Vec<OutputPolicyFact>> {
    let mut policies = BTreeMap::<(String, usize), Vec<OutputPolicyFact>>::new();
    for fact in facts {
        policies
            .entry((fact.task.clone(), fact.call_span.line))
            .or_default()
            .push(fact);
    }
    for facts in policies.values_mut() {
        facts.sort_by_key(|fact| fact.call_span.column);
    }
    policies
}

fn replay_policy_map(
    facts: Vec<ReplayPolicyFact>,
) -> BTreeMap<(String, usize), Vec<ReplayPolicyFact>> {
    let mut policies = BTreeMap::<(String, usize), Vec<ReplayPolicyFact>>::new();
    for fact in facts {
        policies
            .entry((fact.task.clone(), fact.call_span.line))
            .or_default()
            .push(fact);
    }
    for facts in policies.values_mut() {
        facts.sort_by_key(|fact| fact.call_span.column);
    }
    policies
}

fn file_policy_map(facts: Vec<FilePolicyFact>) -> BTreeMap<(String, usize), Vec<FilePolicyFact>> {
    let mut policies = BTreeMap::<(String, usize), Vec<FilePolicyFact>>::new();
    for fact in facts {
        policies
            .entry((fact.task.clone(), fact.call_span.line))
            .or_default()
            .push(fact);
    }
    for facts in policies.values_mut() {
        facts.sort_by_key(|fact| fact.call_span.column);
    }
    policies
}

fn output_failure(variant: &str, span: Span) -> FailureValue {
    FailureValue::root(
        FailureVariant {
            root: "OutputError".to_string(),
            variant: variant.to_string(),
        },
        span,
    )
}

fn replay_failure(variant: &str, span: Span) -> FailureValue {
    FailureValue::root(
        FailureVariant {
            root: "ReplayClockError".to_string(),
            variant: variant.to_string(),
        },
        span,
    )
}

fn file_failure(
    variant: &str,
    span: Span,
    requested_byte_limit: Option<i64>,
    file_event_sequence: usize,
) -> FailureValue {
    let mut failure = FailureValue::root(
        FailureVariant {
            root: "FileReadError".to_string(),
            variant: variant.to_string(),
        },
        span,
    );
    failure.requested_byte_limit = requested_byte_limit;
    failure.file_event_sequence = Some(file_event_sequence);
    failure
}

fn text_split_failure(variant: &str, span: Span) -> FailureValue {
    FailureValue::root(
        FailureVariant {
            root: "TextSplitError".to_string(),
            variant: variant.to_string(),
        },
        span,
    )
}

/// Exact substring split, left-to-right, non-overlapping (decision 0021).
/// `separator` must be non-empty; the caller raises `TextSplitError.SepEmpty`
/// otherwise. Returns owned copies, never views.
fn split_text_owned(text: &str, separator: &str) -> Vec<String> {
    debug_assert!(!separator.is_empty());
    let mut pieces = Vec::new();
    let mut start = 0usize;
    while let Some(relative) = text[start..].find(separator) {
        pieces.push(text[start..start + relative].to_string());
        start += relative + separator.len();
    }
    pieces.push(text[start..].to_string());
    pieces
}

#[allow(clippy::too_many_arguments)]
fn output_audit_event(
    event_id: String,
    event_sequence: usize,
    request_id: String,
    policy: &OutputPolicyFact,
    event_kind: &'static str,
    decision: GrantDecision,
    operator_allow_present: bool,
    operator_deny_present: bool,
    adapter_called: bool,
    byte_count: usize,
    result: &'static str,
) -> AuthorityAuditEvent {
    AuthorityAuditEvent {
        event_id,
        event_sequence,
        request_id,
        source_policy_id: policy.policy_id.clone(),
        event_kind,
        authority_surface: "hum_run_cli",
        capability_id: "stdout.write",
        grant_kind: "output_stream",
        grant_scope: "app_stdout",
        grant_strength: "write",
        grant_lifetime: "one_run",
        app_name: policy.app_name.clone(),
        task: policy.task.clone(),
        call_span: policy.call_span.clone(),
        source_route: policy.source_route.clone(),
        source_route_spans: policy.source_route_spans.clone(),
        source_task_authorized: true,
        source_app_authorized: policy.app_name.is_some(),
        operator_allow_present,
        operator_deny_present,
        effective_decision: decision.effective(),
        decision_reason: decision.reason(),
        adapter_called,
        byte_count,
        requested_byte_limit: None,
        replay_index: None,
        replay_tick: None,
        native_path_identity: None,
        native_path_matched: None,
        locality_status: None,
        result,
        locality_classification: None,
        locality_evidence: None,
        trust_locality_present: false,
        trust_attested_path: None,
        trust_allowed_path: None,
        classifier_reason: None,
        bound_file_identity: None,
    }
}

#[allow(clippy::too_many_arguments)]
fn replay_audit_event(
    event_id: String,
    event_sequence: usize,
    request_id: String,
    policy: &ReplayPolicyFact,
    event_kind: &'static str,
    decision: GrantDecision,
    operator_allow_present: bool,
    operator_deny_present: bool,
    adapter_called: bool,
    replay_index: usize,
    replay_tick: Option<i64>,
    result: &'static str,
) -> AuthorityAuditEvent {
    AuthorityAuditEvent {
        event_id,
        event_sequence,
        request_id,
        source_policy_id: policy.policy_id.clone(),
        event_kind,
        authority_surface: "hum_run_cli",
        capability_id: "clock.replay",
        grant_kind: "replay_input",
        grant_scope: "runner_tick_sequence",
        grant_strength: "read_ordered",
        grant_lifetime: "one_run",
        app_name: policy.app_name.clone(),
        task: policy.task.clone(),
        call_span: policy.call_span.clone(),
        source_route: policy.source_route.clone(),
        source_route_spans: policy.source_route_spans.clone(),
        source_task_authorized: true,
        source_app_authorized: policy.app_name.is_some(),
        operator_allow_present,
        operator_deny_present,
        effective_decision: decision.effective(),
        decision_reason: decision.reason(),
        adapter_called,
        byte_count: 0,
        requested_byte_limit: None,
        replay_index: Some(replay_index),
        replay_tick,
        native_path_identity: None,
        native_path_matched: None,
        locality_status: None,
        result,
        locality_classification: None,
        locality_evidence: None,
        trust_locality_present: false,
        trust_attested_path: None,
        trust_allowed_path: None,
        classifier_reason: None,
        bound_file_identity: None,
    }
}

#[allow(clippy::too_many_arguments)]
fn file_audit_event(
    event_id: String,
    event_sequence: usize,
    request_id: String,
    policy: &FilePolicyFact,
    event_kind: &'static str,
    decision: GrantDecision,
    operator_allow_present: bool,
    operator_deny_present: bool,
    adapter_called: bool,
    byte_count: usize,
    native_path_identity: OsString,
    native_path_matched: bool,
    locality_status: &'static str,
    result: &'static str,
    locality: LocalityBundle,
    requested_byte_limit: Option<i64>,
) -> AuthorityAuditEvent {
    AuthorityAuditEvent {
        event_id,
        event_sequence,
        request_id,
        source_policy_id: policy.policy_id.clone(),
        event_kind,
        authority_surface: "hum_run_cli",
        capability_id: "files.read",
        grant_kind: "file",
        grant_scope: "exact_native_path",
        grant_strength: "read",
        grant_lifetime: "one_run",
        app_name: policy.app_name.clone(),
        task: policy.task.clone(),
        call_span: policy.call_span.clone(),
        source_route: policy.source_route.clone(),
        source_route_spans: policy.source_route_spans.clone(),
        source_task_authorized: true,
        source_app_authorized: policy.app_name.is_some(),
        operator_allow_present,
        operator_deny_present,
        effective_decision: decision.effective(),
        decision_reason: decision.reason(),
        adapter_called,
        byte_count,
        requested_byte_limit,
        replay_index: None,
        replay_tick: None,
        native_path_identity: Some(native_path_identity),
        native_path_matched: Some(native_path_matched),
        locality_status: Some(locality_status),
        result,
        locality_classification: locality.classification,
        locality_evidence: if locality.evidence_lines.is_empty() {
            None
        } else {
            Some(locality.evidence_lines)
        },
        trust_locality_present: locality.trust_attested,
        trust_attested_path: locality.attested_path,
        trust_allowed_path: locality.allowed_path,
        classifier_reason: locality.classifier_reason,
        bound_file_identity: locality.bound_identity,
    }
}

/// WO29 Slice A locality bundle threaded through the file-read gate into the
/// audit event. `classification` is `Some("proved" | "external-trust")` for
/// every exercise admitted past the gate; pre-classification refusals carry
/// [`LocalityBundle::none`], with the selected classifier's exact `Unproven`
/// reason verbatim in `classifier_reason`.
///
/// Grant-first honesty (decision 0029 §14): `proved` is defined but
/// unreachable in this WO version — no classifier emits it — so the only
/// live classification is `external-trust`, admitted by operator attestation.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct LocalityBundle {
    pub(crate) classification: Option<&'static str>,
    pub(crate) evidence_lines: Vec<String>,
    pub(crate) trust_attested: bool,
    pub(crate) attested_path: Option<OsString>,
    pub(crate) allowed_path: Option<OsString>,
    pub(crate) classifier_reason: Option<&'static str>,
    pub(crate) bound_identity: Option<String>,
}

impl LocalityBundle {
    pub(crate) fn none() -> Self {
        Self {
            classification: None,
            evidence_lines: Vec::new(),
            trust_attested: false,
            attested_path: None,
            allowed_path: None,
            classifier_reason: None,
            bound_identity: None,
        }
    }
}

/// Step 6 of the Slice A gate (proof path only): bind the classifier's
/// storage evidence to the opened handle's identity.
///
/// Grant-first honesty (decision 0029 §14): no classifier in this WO version
/// emits `proved`, so the proof path — and this bind — is defined but
/// unreachable on the live path. The function stays, with its honest
/// comment, so the dead branch keeps its shape for the vocabulary.
///
/// Missing evidence and contradictory evidence are DISTINGUISHABLE, never
/// collapsed: `None` (or a FixedLocal claim with no binding identity)
/// fails closed with `MissingProofEvidence`; evidence that contradicts the
/// opened handle fails closed with `ContradictoryBackingEvidence`.
/// - Linux `Proven{device: (major, minor)}`: the opened object must be a
///   unix (dev, ino) identity whose dev_t decodes to that (major, minor)
///   pair (`<linux/kdev_t.h>` MINORBITS=20: `major = dev >> 20`,
///   `minor = dev & 0xF_FFFF`).
/// - Linux `Unproven`: nothing was proved, so there is nothing to
///   contradict.
fn bind_proof_evidence(
    evidence: Option<&LocalityEvidence>,
    opened: FileObjectIdentity,
) -> Result<(), FileReadAdapterError> {
    let Some(evidence) = evidence else {
        return Err(FileReadAdapterError::MissingProofEvidence);
    };
    match evidence {
        #[cfg(any(unix, test))]
        LocalityEvidence::Linux(locality) => match locality {
            linux_drive_locality::LinuxLocality::Proven {
                device: (major, minor),
                ..
            } => {
                // A Linux proof against a non-Unix opened identity is a
                // contradiction, not a bind: the identity families must
                // agree before any payload comparison. On Windows the
                // `WindowsVolumeFile` variant exists, so the `else` is
                // reachable; on unix the enum has only the Unix variant.
                #[cfg(windows)]
                let FileObjectIdentity::UnixDeviceInode { dev, .. } = opened else {
                    return Err(FileReadAdapterError::ContradictoryBackingEvidence);
                };
                #[cfg(not(windows))]
                let FileObjectIdentity::UnixDeviceInode { dev, .. } = opened;
                let expected = ((*major as u64) << 20) | (*minor as u64);
                if dev == expected {
                    Ok(())
                } else {
                    Err(FileReadAdapterError::ContradictoryBackingEvidence)
                }
            }
            linux_drive_locality::LinuxLocality::Unproven { .. } => {
                // `Unproven` proves nothing, so there is ordinarily nothing
                // to contradict — except contradictory evidence itself,
                // which is never waivable in any path.
                if locality.is_contradiction() {
                    Err(FileReadAdapterError::ContradictoryBackingEvidence)
                } else {
                    Ok(())
                }
            }
        },
        #[cfg(any(target_os = "macos", test))]
        LocalityEvidence::MacOS => {
            // Declared unproven (WO29 Item 3): nothing was proved, so
            // there is nothing to contradict — the same shape as Linux
            // `Unproven` without a contradiction marker.
            Ok(())
        }
        #[cfg(windows)]
        LocalityEvidence::Windows(classified) => {
            let Some(volume_serial) = classified.volume_serial else {
                return Err(FileReadAdapterError::MissingProofEvidence);
            };
            let FileObjectIdentity::WindowsVolumeFile {
                volume_serial: opened_serial,
                ..
            } = opened
            else {
                return Err(FileReadAdapterError::ContradictoryBackingEvidence);
            };
            // The classifier's serial and the opened identity's serial are
            // the same unit — the full 64-bit `FILE_ID_INFO` volume
            // serial — compared with direct equality. No truncation, no
            // zero-extension: a nonzero upper 32 bits must survive the
            // bind.
            if opened_serial == volume_serial {
                Ok(())
            } else {
                Err(FileReadAdapterError::ContradictoryBackingEvidence)
            }
        }
    }
}

/// Step 5b of the Slice A gate (external-trust path): bind the
/// classifier's OBSERVED backing-device identity to the opened handle's
/// identity, before any payload read.
///
/// External trust covers missing observations, never contradictions. When
/// the classifier observed a usable backing-device identity and the
/// opened handle's device contradicts it, the read is refused with
/// `ContradictoryBackingEvidence`. When the classifier observed nothing
/// usable, there is nothing to contradict and the read proceeds under the
/// operator's attestation.
///
/// - Linux `Unproven` with `p1_mountinfo_stat_contradiction_v0`: the
///   selected mountinfo entry's device contradicts the path's `st_dev`.
///   Contradictions are never attestation-coverable: reject
///   independently of what the opened handle's device compares to.
/// - Linux `Unproven { device: Some((major, minor)), .. }` (any other
///   reason): the opened object must be a unix `(dev, ino)` identity
///   whose `dev_t` decodes (via the same sysmacros decoder the
///   classifier used) to that `(major, minor)` pair.
/// - Linux `Unproven { device: None, .. }` (or no evidence at all):
///   genuinely missing observation, covered by external trust — proceed.
/// - Windows `ClassifiedDrive`: two binds run, both against observations
///   taken from the OPENED OBJECT (never re-derived from the path). The
///   opened-volume observation is one coherent unit — the full 64-bit
///   `FILE_ID_INFO` serial plus the complete extent set, resolved from
///   the opened handle's own volume-GUID final path. First the
///   observation's serial must cohere with the opened file identity's
///   serial (both name the same volume); then the classifier's observed
///   serial must equal the opened serial with direct 64-bit equality
///   (no truncation, no zero-extension — a missing classifier serial is
///   trust-coverable, a mismatch is a contradiction); then every disk
///   number the classifier recorded in `backing_device_identity` must be
///   present — as the exact sorted set — in the observation's disk
///   numbers. A missing classifier disk record is trust-coverable; a
///   missing OPENED observation while the classifier recorded disks is
///   unavailable opened evidence against existing classifier evidence
///   and rejects; any set mismatch is a contradiction.
/// - Windows `volume_serial: None` and empty `backing_device_identity`:
///   missing observations — proceed under attestation.
///
/// A non-matching identity family (Linux evidence against a Windows
/// opened identity, or vice versa) is a contradiction, not a bind.
fn bind_observed_backing_evidence(
    evidence: Option<&LocalityEvidence>,
    opened: FileObjectIdentity,
    #[cfg(windows)] opened_volume: Option<&windows_drive_locality::OpenedVolumeObservation>,
) -> Result<(), FileReadAdapterError> {
    let Some(evidence) = evidence else {
        // No evidence at all: missing observation, covered by trust.
        return Ok(());
    };
    match evidence {
        #[cfg(any(unix, test))]
        LocalityEvidence::Linux(locality) => {
            // Contradictory evidence is never attestation-coverable: a
            // mountinfo/stat mismatch rejects independently of the
            // opened-device comparison below.
            if locality.is_contradiction() {
                return Err(FileReadAdapterError::ContradictoryBackingEvidence);
            }
            let Some((major, minor)) = locality.observed_device() else {
                // The classifier observed no usable device: genuinely
                // missing observation, covered by external trust.
                return Ok(());
            };
            #[cfg(windows)]
            let FileObjectIdentity::UnixDeviceInode { dev, .. } = opened else {
                return Err(FileReadAdapterError::ContradictoryBackingEvidence);
            };
            #[cfg(not(windows))]
            let FileObjectIdentity::UnixDeviceInode { dev, .. } = opened;
            let (opened_major, opened_minor) = linux_drive_locality::decode_dev(dev);
            if opened_major == major && opened_minor == minor {
                Ok(())
            } else {
                Err(FileReadAdapterError::ContradictoryBackingEvidence)
            }
        }
        #[cfg(any(target_os = "macos", test))]
        LocalityEvidence::MacOS => {
            // Declared unproven (WO29 Item 3): the classifier observed no
            // usable backing-device identity — genuinely missing
            // observation, covered by external trust, exactly like Linux
            // `Unproven` with no observed device.
            Ok(())
        }
        #[cfg(windows)]
        LocalityEvidence::Windows(classified) => {
            // Known before/after contradiction (WO29 Slice B): the
            // classifier observed the drive's preliminary observation
            // change (or stop being a candidate) mid-inspection.
            // Contradictory evidence is never trust-coverable — reject
            // here, before any payload byte is consumed, independently
            // of the opened-device comparisons below. Agreement on
            // serials or disk numbers does not waive a known
            // contradiction.
            if classified.contradiction {
                return Err(FileReadAdapterError::ContradictoryBackingEvidence);
            }
            // The opened object must be a Windows identity; anything else
            // is a caller fabrication, not a bindable opened file.
            let FileObjectIdentity::WindowsVolumeFile {
                volume_serial: opened_serial,
                ..
            } = opened
            else {
                return Err(FileReadAdapterError::ContradictoryBackingEvidence);
            };
            // The volume-serial bind: the classifier's observed serial and
            // the opened file identity's serial are the same unit — the
            // full 64-bit `FILE_ID_INFO` volume serial — compared with
            // direct equality. No truncation, no zero-extension: a
            // nonzero upper 32 bits must survive the bind. A missing
            // classifier serial is trust-coverable; a mismatch is a
            // contradiction.
            match classified.volume_serial {
                Some(recorded_serial) if recorded_serial != opened_serial => {
                    return Err(FileReadAdapterError::ContradictoryBackingEvidence);
                }
                _ => {}
            }
            // The disk-number bind: the coherent opened-volume
            // observation carries the full serial AND the complete extent
            // set from the volume actually containing the opened file.
            // The observation's serial must first cohere with the opened
            // file's serial — both name the same volume — then every disk
            // number the classifier recorded for this volume must still
            // be present, as the exact sorted set. The classifier records
            // the complete disk-number topology
            // (`backing_device_identity`), so subset matching would hide a
            // silently lost mirror member. A missing classifier record is
            // trust-coverable; a missing OPENED observation while the
            // classifier recorded disks is unavailable opened evidence
            // against existing classifier evidence — reject.
            let Some(opened_volume) = opened_volume else {
                if classified.backing_device_identity.is_empty() {
                    return Ok(());
                }
                return Err(FileReadAdapterError::ContradictoryBackingEvidence);
            };
            if opened_volume.volume_serial != opened_serial {
                return Err(FileReadAdapterError::ContradictoryBackingEvidence);
            }
            match classified.backing_device_identity.as_slice() {
                [] => Ok(()),
                recorded => {
                    if recorded == opened_volume.disk_numbers.as_slice() {
                        Ok(())
                    } else {
                        Err(FileReadAdapterError::ContradictoryBackingEvidence)
                    }
                }
            }
        }
    }
}

/// The classifier's observed facts, verbatim and without the reason line:
/// observations only, never admission. Used by the trust evidence bundle
/// to distinguish what was seen from what was proven.
fn classifier_observed_facts(revalidated: &ValidatedNativePath) -> Vec<String> {
    match revalidated.locality_evidence() {
        #[cfg(any(unix, test))]
        Some(LocalityEvidence::Linux(locality)) => match locality {
            linux_drive_locality::LinuxLocality::Proven { evidence, .. } => evidence.clone(),
            linux_drive_locality::LinuxLocality::Unproven { observed_facts, .. } => {
                observed_facts.clone()
            }
        },
        #[cfg(windows)]
        Some(LocalityEvidence::Windows(classified)) => classified.observed_facts.clone(),
        // macOS declared-unproven (WO29 Item 3): the policy facts name
        // what was (not) observed — never silently empty.
        #[cfg(any(target_os = "macos", test))]
        Some(LocalityEvidence::MacOS) => crate::native_path::macos_observed_facts(),
        #[cfg(not(any(unix, windows, test)))]
        _ => Vec::new(),
        #[allow(unreachable_patterns)]
        _ => Vec::new(),
    }
}

/// Classifier (P1) evidence lines for the proof bundle.
fn classifier_evidence_lines(revalidated: &ValidatedNativePath) -> Vec<String> {
    match revalidated.locality_evidence() {
        #[cfg(any(unix, test))]
        Some(LocalityEvidence::Linux(locality)) => match locality {
            linux_drive_locality::LinuxLocality::Proven { evidence, .. } => evidence.clone(),
            linux_drive_locality::LinuxLocality::Unproven {
                reason,
                observed_facts,
                ..
            } => {
                // The named `Unproven` reason verbatim, then the observed-fact
                // lines verbatim: observations only, never admission. Mirrors
                // the Windows arm below.
                let mut lines = Vec::with_capacity(observed_facts.len() + 1);
                lines.push(format!("unproven: {reason}"));
                lines.extend(observed_facts.iter().cloned());
                lines
            }
        },
        #[cfg(windows)]
        Some(LocalityEvidence::Windows(classified)) => {
            let mut lines = Vec::with_capacity(classified.observed_facts.len() + 4);
            // The named `Unproven` reason verbatim, then the observed-fact
            // lines verbatim: observations only, never admission.
            lines.push(format!(
                "unproven: {}",
                classified.unproven_reason.unwrap_or("none")
            ));
            lines.extend(classified.observed_facts.iter().cloned());
            // Identity fields: backing-disk numbers are *device* identity
            // (observed at classification); the volume serial is the
            // *file*-identity component bound at open. Separate concepts,
            // separate lines.
            lines.push(format!("locality={:?}", classified.locality));
            lines.push(format!(
                "backing_device_identity={:?}",
                classified.backing_device_identity
            ));
            lines.push(format!(
                "volume_serial={}",
                classified
                    .volume_serial
                    .map(|serial| serial.to_string())
                    .as_deref()
                    .unwrap_or("none")
            ));
            lines
        }
        // macOS declared-unproven (WO29 Item 3): the named reason
        // verbatim, then the policy facts verbatim — the same shape as
        // the Linux and Windows arms.
        #[cfg(any(target_os = "macos", test))]
        Some(LocalityEvidence::MacOS) => {
            let mut lines = vec![format!(
                "unproven: {}",
                crate::native_path::MACOS_REASON_DECLARED_UNPROVEN
            )];
            lines.extend(crate::native_path::macos_observed_facts());
            lines
        }
        None => vec!["evidence unavailable".to_string()],
    }
}

/// P2 line: the walked-vs-opened bind verdict. Both unix and Windows
/// compare the walked component identity against the opened handle
/// identity; a mismatch is a bind failure, not a bind.
fn p2_bound_line(walked: Option<FileObjectIdentity>, opened: FileObjectIdentity) -> String {
    match walked {
        Some(walked) if walked == opened => format!(
            "P2: walked {} bound to opened {} (identity match)",
            walked.render(),
            opened.render()
        ),
        Some(walked) => format!(
            "P2: walked {} does not match opened {} (identity mismatch)",
            walked.render(),
            opened.render()
        ),
        None => format!("P2: walked identity absent; opened {}", opened.render()),
    }
}

/// Proof evidence bundle: P1 (classifier lines joined), P2 (bind verdict),
/// P3 (walk mechanics), P4 (handle ordinary-file check).
fn proof_evidence_lines(revalidated: &ValidatedNativePath, p2: String) -> Vec<String> {
    vec![
        format!("P1: {}", classifier_evidence_lines(revalidated).join("; ")),
        p2,
        "P3: component walk with symlink_metadata, no links followed; handle-bound read"
            .to_string(),
        "P4: ordinary file verified on opened handle".to_string(),
    ]
}

/// Human stderr line for one admitted (classified) read — exactly one line
/// per classified exercise. Pure for testability; the pipeline emits the
/// result with `eprintln!`.
fn classified_read_stderr_line(
    classification: &str,
    path: &OsStr,
    reason: &str,
    evidence_line_count: usize,
) -> String {
    let display = path.to_string_lossy();
    match classification {
        "proved" => {
            format!("files.read {display}: proved ({reason}; {evidence_line_count} evidence lines)")
        }
        "external-trust" => format!(
            "files.read {display}: trusted-not-proven (operator attestation, external-trust; {reason})"
        ),
        _ => format!("files.read {display}: unclassified ({reason})"),
    }
}

struct Interpreter<'program, 'output> {
    list_replace: Vec<ListReplaceType>,
    list_replace_ownership: ownership_check::ListReplaceAdmission,
    index_admission: RefCell<ownership_check::TextRowIndexAdmission>,
    index_execution: std::cell::Cell<bool>,
    index_text_origin: std::cell::Cell<Option<(usize, usize)>>,
    program: &'program Program,
    explicit_calls: Option<ExplicitTaskCalls<'program>>,
    callable_analysis: Arc<CallableAnalysis>,
    predicate_analysis: Arc<predicate::PredicateAnalysis>,
    diagnostics: RefCell<Vec<Diagnostic>>,
    diagnostic_occurrences: RefCell<DiagnosticOccurrenceCollector>,
    active_iterations: RefCell<Vec<ActiveIteration>>,
    active_app: RefCell<Option<&'program App>>,
    grant_policy: &'output OperatorGrantPolicy,
    output: RefCell<OutputRuntime<'output>>,
    replay: RefCell<ReplayRuntime<'output>>,
    file_adapter: RefCell<&'output mut dyn FileReadAdapter>,
    file_locality: RefCell<&'output mut dyn FileLocalityAdapter>,
    output_policies: BTreeMap<(String, usize), Vec<OutputPolicyFact>>,
    replay_policies: BTreeMap<(String, usize), Vec<ReplayPolicyFact>>,
    file_policies: BTreeMap<(String, usize), Vec<FilePolicyFact>>,
    output_call_cursors: RefCell<BTreeMap<(String, usize, String), usize>>,
    replay_call_cursors: RefCell<BTreeMap<(String, usize, String), usize>>,
    file_call_cursors: RefCell<BTreeMap<(String, usize, String), usize>>,
    output_task_call_cursors: RefCell<BTreeMap<(String, usize, String, String), usize>>,
    active_task_route: RefCell<Vec<String>>,
    active_task_definition_ids: RefCell<Vec<String>>,
    active_call_route: RefCell<Vec<Span>>,
    active_callable_applications: RefCell<Vec<String>>,
    authority_events: RefCell<Vec<AuthorityAuditEvent>>,
}

enum TaskResult {
    Returned(Value),
    Failed(FailureValue),
    ContractViolation,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ContractKind {
    Needs,
    Ensures,
}

enum InterpreterCompletion {
    Executed(TaskResult, bool),
    StandaloneRejected(Vec<DiagnosticOccurrence>),
}

impl<'program, 'output> Interpreter<'program, 'output> {
    fn run(
        &self,
        entry: Option<&str>,
        raw_args: &[OsString],
        check_standalone_addition: bool,
        body_facts: Option<crate::full_type_check::BuiltinBodyFacts>,
        index_context: Option<&ownership_check::IndexOwnershipContext<'_>>,
    ) -> Result<InterpreterCompletion, String> {
        let (task, app_mode) = self.entry_task(entry)?;
        if self.emit_exact_occurrences(
            crate::path_boundary::diagnostic_occurrence_set(self.program)
                .occurrences()
                .cloned()
                .collect(),
        )? {
            return Err(DIAGNOSTIC_PREFLIGHT_REJECTED.to_string());
        }
        if let Some(name) = entry {
            // Explicit admission covers the selected call closure. The CLI
            // already rejects impure entries, but direct runners must too.
            // Whole-app occurrences are not part of this probe's authority.
            let diagnostics = capability_root::entry_diagnostics(self.program, name);
            if !diagnostics.is_empty() {
                self.diagnostics.borrow_mut().extend(diagnostics);
                return Err(DIAGNOSTIC_PREFLIGHT_REJECTED.to_string());
            }
        } else if self.emit_exact_occurrences(
            capability_root::diagnostic_occurrence_set(self.program)
                .occurrences()
                .cloned()
                .collect(),
        )? {
            return Err(DIAGNOSTIC_PREFLIGHT_REJECTED.to_string());
        }
        let reachable_tasks = reachable_type_tasks(
            self.program,
            &self.callable_analysis,
            task,
            *self.active_app.borrow(),
            self.explicit_calls.as_ref(),
        );
        if self.emit_exact_occurrences(self.reachable_type_occurrences(&reachable_tasks))? {
            return Err(DIAGNOSTIC_PREFLIGHT_REJECTED.to_string());
        }
        self.preflight_reachable_typed_failures(&reachable_tasks)?;
        let callable_occurrences = callable::diagnostic_occurrences(self.program);
        if self.emit_exact_occurrences(callable_occurrences)? {
            return Err(DIAGNOSTIC_PREFLIGHT_REJECTED.to_string());
        }
        self.preflight_reachable_predicates(&reachable_tasks)?;
        let ownership_blockers = self.reachable_ownership_blockers(&reachable_tasks)?;
        if let Some(first) = ownership_blockers.first() {
            let first_projection = first.occurrence().diagnostic().clone();
            for blocker in &ownership_blockers {
                blocker
                    .validate()
                    .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
                let occurrence = blocker.occurrence();
                self.emit_occurrence(occurrence, occurrence.diagnostic().clone())?;
            }
            return Err(format!(
                "{} {}",
                first_projection.code.as_str(),
                first_projection.code.title()
            ));
        }
        let mut args = None;
        if !ownership_check::task_has_index_signature(task) {
            args = Some(self.parse_args(task, raw_args, app_mode)?);
        }
        if check_standalone_addition && entry.is_none() && !app_mode {
            let occurrences = type_check::task_text_addition_occurrences(self.program, task);
            if !occurrences.is_empty() {
                return Ok(InterpreterCompletion::StandaloneRejected(occurrences));
            }
        }
        if let Some(context) = index_context {
            let facts = body_facts.unwrap_or_else(|| {
                if entry.is_some() {
                    crate::full_type_check::explicit_entry_index_types(
                        self.program,
                        &reachable_tasks,
                    )
                } else {
                    crate::full_type_check::full_type_check_run_facts(self.program, &[]).1
                }
            });
            let reachable = entry.map(|_| {
                reachable_tasks
                    .iter()
                    .filter_map(|task| {
                        self.callable_analysis
                            .definition_id_for_task(task)
                            .map(str::to_owned)
                    })
                    .collect()
            });
            let admission = ownership_check::text_row_index_admission(
                self.program,
                context,
                &facts.text_row_index,
                reachable.as_ref(),
                false,
            );
            if !admission.diagnostics.is_empty() {
                return Ok(InterpreterCompletion::StandaloneRejected(
                    admission.diagnostics,
                ));
            }
            self.index_execution.set(!admission.operations.is_empty());
            self.index_admission.replace(admission);
        }
        let args = match args {
            Some(args) => args,
            None => self.parse_args(task, raw_args, app_mode)?,
        };
        self.execute_task(task, args)
            .map(|result| InterpreterCompletion::Executed(result, app_mode))
    }

    fn emit_occurrence(
        &self,
        occurrence: &DiagnosticOccurrence,
        public_projection: Diagnostic,
    ) -> Result<(), String> {
        let diagnostic = self
            .diagnostic_occurrences
            .borrow_mut()
            .consume_exact(occurrence, public_projection)
            .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
        self.diagnostics.borrow_mut().push(diagnostic);
        Ok(())
    }

    fn emit_exact_occurrences(
        &self,
        mut occurrences: Vec<DiagnosticOccurrence>,
    ) -> Result<bool, String> {
        occurrences.sort_by(occurrence_public_order);
        for occurrence in &occurrences {
            self.emit_occurrence(occurrence, occurrence.diagnostic().clone())?;
        }
        Ok(!occurrences.is_empty())
    }

    fn reachable_type_occurrences(&self, reachable_tasks: &[&Task]) -> Vec<DiagnosticOccurrence> {
        // Keep the existing public-diagnostic helper available to its static
        // consumers without using it to choose private runtime identity.
        let _public_projection_compatibility = type_check::unknown_type_diagnostics_for_tasks;
        let scoped = runtime_type_scope(self.program, reachable_tasks);
        type_check::diagnostic_occurrence_set(&scoped, &[])
            .occurrences()
            .filter(|occurrence| {
                occurrence.cause_key()
                    == crate::diagnostic_catalog::DiagnosticCauseKey::producer_owned(82)
            })
            .cloned()
            .collect()
    }

    fn reachable_ownership_blockers(
        &self,
        reachable_tasks: &[&Task],
    ) -> Result<Vec<ownership_check::OwnershipRuntimeBlocker>, String> {
        let reachable = reachable_tasks
            .iter()
            .map(|task| crate::resolve::semantic_task_identity(self.program, task))
            .collect::<BTreeSet<_>>();
        ownership_check::runtime_use_after_move_blockers(self.program, &reachable)
            .map_err(|error| format!("diagnostic invariant failure: {error:?}"))
    }

    fn entry_task(&self, entry: Option<&str>) -> Result<(&'program Task, bool), String> {
        match select_entry(self.program, entry) {
            Ok(selected) => {
                if let Some(app) = selected.app {
                    self.active_app.replace(Some(app));
                }
                Ok((selected.task, selected.app.is_some()))
            }
            Err(EntrySelectionError::AppDiagnostic(rejection)) => {
                let (diagnostic, occurrence) = *rejection;
                let code = diagnostic.code.as_str();
                let title = diagnostic.code.title();
                self.emit_occurrence(&occurrence, diagnostic)?;
                Err(format!("{code} {title}"))
            }
            Err(EntrySelectionError::Message(message)) => Err(message),
        }
    }

    fn call_target(&self, span: &Span, name: &str) -> Option<&'program Task> {
        let Some(calls) = &self.explicit_calls else {
            return find_task_by_name(self.program, *self.active_app.borrow(), name);
        };
        let stack = self.active_task_definition_ids.borrow();
        let mut targets = calls
            .at(stack.last()?, span.line)
            .iter()
            .filter(|call| call.spelling == name)
            .map(|call| call.target);
        let target = targets.next()?;
        // Repeated calls in one expression must agree on the live declaration.
        targets
            .all(|other| std::ptr::eq(other, target))
            .then_some(target)
    }

    fn parse_args(
        &self,
        task: &Task,
        raw_args: &[OsString],
        app_mode: bool,
    ) -> Result<Vec<Value>, String> {
        if raw_args.len() != task.params.len() {
            return Err(format!(
                "task `{}` expects {} argument(s), got {}",
                task.name,
                task.params.len(),
                raw_args.len()
            ));
        }

        let path_parameters = task
            .params
            .iter()
            .filter(|parameter| parameter.ty.trim() == "Path")
            .count();
        if path_parameters > 1 {
            return Err(format!(
                "task `{}` declares more than one Path parameter; structural app entry accepts at most one",
                task.name
            ));
        }

        task.params
            .iter()
            .zip(raw_args)
            .map(|(param, raw)| parse_arg(&param.ty, raw, app_mode))
            .collect()
    }

    fn execute_task(&self, task: &Task, args: Vec<Value>) -> Result<TaskResult, String> {
        self.active_task_route.borrow_mut().push(task.name.clone());
        let definition_id = match &self.explicit_calls {
            Some(calls) => calls.definition_id(task),
            None => self.callable_analysis.definition_id_for_task(task),
        }
        .map(str::to_string)
        .unwrap_or_else(|| format!("runtime-task:{}:{}", task.name, task.span.line));
        self.active_task_definition_ids
            .borrow_mut()
            .push(definition_id);
        let result = self.execute_task_body(task, args);
        self.active_task_definition_ids.borrow_mut().pop();
        let popped = self.active_task_route.borrow_mut().pop();
        debug_assert_eq!(popped.as_deref(), Some(task.name.as_str()));
        result
    }

    fn current_task(&self) -> Option<&'program Task> {
        let id = self.active_task_definition_ids.borrow().last()?.clone();
        self.task_by_definition_id(&id)
    }

    fn task_by_definition_id(&self, definition_id: &str) -> Option<&'program Task> {
        find_task_by_definition_id(self.program, &self.callable_analysis, definition_id)
    }

    fn execute_task_body(&self, task: &Task, args: Vec<Value>) -> Result<TaskResult, String> {
        let Some(does) = task.section("does") else {
            return Err(format!("task `{}` has no `does:` section", task.name));
        };
        let body = core_body::analyze_does_section(
            self.program
                .canonical_core_expectation_for_task(task, does)
                .expect("live executed task must have parser authority"),
        );
        let mut existing_names = task
            .params
            .iter()
            .map(|parameter| parameter.name.clone())
            .collect::<BTreeSet<_>>();
        for section_name in ["uses", "changes"] {
            let Some(section) = task.section(section_name) else {
                continue;
            };
            existing_names.extend(
                section
                    .lines
                    .iter()
                    .filter(|line| is_meaningful_line_text(&line.text))
                    .map(|line| place_root(line.text.trim())),
            );
        }
        let alias_analysis =
            writable_field_alias::analyze_with_existing_names(&body.statements, &existing_names);
        self.preflight_writable_aliases(task, &body.statements, &alias_analysis)?;

        let mut env = Env::new();
        for (param, value) in task.params.iter().zip(args) {
            let definition_id = self
                .callable_analysis
                .definition_id_for_span(&param.span)
                .map(str::to_string);
            let mut binding = RuntimeBinding::parameter(value, param.permission, definition_id);
            self.certify_replacement_binding(&mut binding, &param.name, &param.span)?;
            env.insert(param.name.clone(), binding);
        }

        if !self.evaluate_contract_section(task, "needs", ContractKind::Needs, &mut env)? {
            return Ok(TaskResult::ContractViolation);
        }

        self.capture_old_contract_values(task, &mut env)?;

        let lines = executable_lines(&does.lines);
        // Task-body bindings remain live for the exit and postcondition checks.
        match self.eval_block_contents(&lines, 0, lines.len(), &mut env, &task.name, None)? {
            Flow::Return { value, root, span } => {
                self.ensure_return_dependency(task, root.as_deref(), &span)?;
                self.finish_success(task, value, &env)
            }
            Flow::Fail(value) => Ok(TaskResult::Failed(value)),
            Flow::Continue => {
                self.ensure_linear_closed_on_exit(&env, &task.name, "fallthrough", &task.span)?;
                self.finish_success(task, Value::Unit, &env)
            }
            Flow::ContractViolation => Ok(TaskResult::ContractViolation),
        }
    }

    fn preflight_writable_aliases(
        &self,
        task: &Task,
        statements: &[BodyStatement],
        analysis: &AliasAnalysis,
    ) -> Result<(), String> {
        for binding in &analysis.bindings {
            let borrowed_owner = task.params.iter().any(|param| {
                param.name == binding.owner_root && param.permission == ParamPermission::Borrow
            });
            if borrowed_owner {
                return Err(self.writable_alias_authority_trap(
                    task,
                    binding,
                    DiagnosticCode::BORROW_PARAMETER_MUTATION,
                    "borrow",
                ));
            }
        }

        if let Some(issue) = analysis.issues.first() {
            let (code, message) = match issue.kind {
                AliasIssueKind::Overlap => (
                    DiagnosticCode::WRITABLE_ALIAS_OVERLAP,
                    writable_field_alias::overlap_message(issue),
                ),
                AliasIssueKind::Unsupported => (
                    DiagnosticCode::UNSUPPORTED_WRITABLE_ALIAS,
                    writable_field_alias::unsupported_message(issue),
                ),
            };
            let diagnostic = Diagnostic::error(code, message, Some(issue.conflict_span.clone()))
                .with_help(writable_field_alias::issue_help(&task.name, issue));
            self.diagnostics.borrow_mut().push(diagnostic);
            return Err(format!("{} {}", code.as_str(), code.title()));
        }

        for binding in &analysis.bindings {
            let permission = task
                .params
                .iter()
                .find(|param| param.name == binding.owner_root)
                .map(|param| param.permission);
            match permission {
                Some(ParamPermission::Change | ParamPermission::Consume) => continue,
                Some(ParamPermission::Borrow) => {
                    return Err(self.writable_alias_authority_trap(
                        task,
                        binding,
                        DiagnosticCode::BORROW_PARAMETER_MUTATION,
                        "borrow",
                    ));
                }
                None => {}
            }

            let owner = statements
                .iter()
                .enumerate()
                .take(binding.binding_index)
                .rev()
                .find_map(|(_index, statement)| {
                    body_binding_name(statement)
                        .and_then(|name| (name == binding.owner_root).then_some(statement.kind))
                });
            if owner == Some("mutable_binding") {
                continue;
            }
            let authority = if owner == Some("let_binding") {
                "immutable let"
            } else {
                "unknown"
            };
            return Err(self.writable_alias_authority_trap(
                task,
                binding,
                DiagnosticCode::UNSUPPORTED_WRITABLE_ALIAS,
                authority,
            ));
        }
        Ok(())
    }

    fn preflight_reachable_typed_failures(&self, reachable_tasks: &[&Task]) -> Result<(), String> {
        let occurrences = reachable_typed_failure_occurrences(self.program, reachable_tasks);
        if self.emit_exact_occurrences(occurrences)? {
            return Err(DIAGNOSTIC_PREFLIGHT_REJECTED.to_string());
        }
        Ok(())
    }

    fn writable_alias_authority_trap(
        &self,
        task: &Task,
        binding: &AliasBinding,
        code: DiagnosticCode,
        authority: &str,
    ) -> String {
        let diagnostic = Diagnostic::error(
            code,
            writable_field_alias::authority_message(binding),
            Some(binding.binding_span.clone()),
        )
        .with_help(writable_field_alias::authority_help(
            &task.name, binding, authority,
        ));
        self.diagnostics.borrow_mut().push(diagnostic);
        format!("{} {}", code.as_str(), code.title())
    }

    fn ensure_return_dependency(
        &self,
        task: &Task,
        returned_root: Option<&str>,
        span: &Span,
    ) -> Result<(), String> {
        let Some(dependency) = task
            .result
            .as_deref()
            .and_then(return_dependency::parse_return_dependency)
        else {
            return Ok(());
        };
        let source = dependency.source.as_str();
        let source_is_parameter = return_dependency::is_bare_source_name(source)
            && task.params.iter().any(|param| param.name == source);
        if !source_is_parameter || returned_root != Some(source) {
            return Err(self.return_dependency_trap(&task.name, source, span));
        }
        Ok(())
    }

    fn finish_success(&self, task: &Task, value: Value, env: &Env) -> Result<TaskResult, String> {
        let mut exit_env = if !self.index_execution.get() {
            env.clone()
        } else {
            env.iter()
                .filter(|(_, binding)| !matches!(binding.value, Value::TextRowIndex(_)))
                .map(|(name, binding)| (name.clone(), binding.clone()))
                .collect()
        };
        exit_env.insert(
            "result".to_string(),
            RuntimeBinding::local(value.clone(), false),
        );
        if !self.evaluate_contract_section(task, "ensures", ContractKind::Ensures, &mut exit_env)? {
            return Ok(TaskResult::ContractViolation);
        }
        Ok(TaskResult::Returned(value))
    }

    fn capture_old_contract_values(&self, task: &Task, env: &mut Env) -> Result<(), String> {
        for fact in self.predicate_analysis.facts_for_task(task).filter(|fact| {
            fact.section == "ensures" && fact.status == RecognitionStatus::RecognizedTyped
        }) {
            let Some(ast) = fact.ast.as_ref() else {
                continue;
            };
            for place in old_places(ast) {
                let inner = place.text();
                let key = format!("old({inner})");
                if env.contains_key(&key) {
                    continue;
                }
                let value = match self.eval_expr(&inner, env, &fact.line_span, &task.name)? {
                    Evaluated::Value(value) => value,
                    Evaluated::Failure(value) => {
                        return Err(format!(
                            "old capture of `{inner}` produced failure {}",
                            value.identity()
                        ));
                    }
                    Evaluated::ContractViolation => {
                        return Err(format!("old capture of `{inner}` hit a contract violation"));
                    }
                };
                env.insert(key, RuntimeBinding::local(value, false));
            }
        }
        Ok(())
    }

    fn preflight_reachable_predicates(&self, reachable_tasks: &[&Task]) -> Result<(), String> {
        let occurrences = reachable_tasks
            .iter()
            .flat_map(|task| self.predicate_analysis.facts_for_task(task))
            .filter_map(|fact| fact.diagnostic_occurrence())
            .collect::<Vec<_>>();
        if !occurrences.is_empty() {
            for occurrence in occurrences {
                self.emit_occurrence(&occurrence, occurrence.diagnostic().clone())?;
            }
            return Err(DIAGNOSTIC_PREFLIGHT_REJECTED.to_string());
        }
        Ok(())
    }

    fn evaluate_contract_section(
        &self,
        task: &Task,
        section_name: &str,
        kind: ContractKind,
        env: &mut Env,
    ) -> Result<bool, String> {
        let Some(section) = task.section(section_name) else {
            return Ok(true);
        };

        for line in &section.lines {
            let text = line.text.trim();
            if !is_meaningful_line_text(text) {
                continue;
            }

            let Some(fact) = self
                .predicate_analysis
                .fact_for_line(task, section_name, line)
            else {
                continue;
            };
            if fact.status == RecognitionStatus::NonExecutableProse {
                self.diagnostics.borrow_mut().push(
                    Diagnostic::warning(
                        DiagnosticCode::UNCHECKED_PROSE_CONTRACT,
                        format!("unchecked prose {} contract: {text}", kind.section_name()),
                        Some(line.span.clone()),
                    )
                    .with_help(
                        "Predicate v2 checks one typed comparison over eligible places, including exact Text/List Text equality and contract-only `list_count`; prose remains visible but unchecked.",
                    ),
                );
                continue;
            }
            let ast = fact.ast.as_ref().ok_or_else(|| {
                format!("typed predicate fact for `{text}` is missing its accepted AST")
            })?;
            let value = self.eval_predicate(ast, env, &line.span, &task.name)?;
            if as_bool(&value)? {
                continue;
            }

            let (code, message, help) = match kind {
                ContractKind::Needs => (
                    DiagnosticCode::NEEDS_CONTRACT_VIOLATION,
                    format!("caller did not satisfy needs: {text}"),
                    format!(
                        "The caller must pass arguments that make this predicate true before task `{}` runs.",
                        task.name
                    ),
                ),
                ContractKind::Ensures => (
                    DiagnosticCode::ENSURES_CONTRACT_VIOLATION,
                    format!("task `{}` did not satisfy ensures: {text}", task.name),
                    "Fix the task body or change the contract; task blame means the caller met entry conditions but the implementation broke its promise."
                        .to_string(),
                ),
            };
            self.diagnostics
                .borrow_mut()
                .push(Diagnostic::error(code, message, Some(line.span.clone())).with_help(help));
            return Ok(false);
        }

        Ok(true)
    }

    fn eval_predicate(
        &self,
        ast: &PredicateAst,
        env: &mut Env,
        span: &Span,
        task_name: &str,
    ) -> Result<Value, String> {
        let left = self.eval_predicate_expr(&ast.left, env, span, task_name)?;
        let right = self.eval_predicate_expr(&ast.right, env, span, task_name)?;
        let value = match ast.comparison {
            Comparison::Eq => left == right,
            Comparison::NotEq => left != right,
            Comparison::Less => as_int(&left)? < as_int(&right)?,
            Comparison::LessEq => as_int(&left)? <= as_int(&right)?,
            Comparison::Greater => as_int(&left)? > as_int(&right)?,
            Comparison::GreaterEq => as_int(&left)? >= as_int(&right)?,
        };
        Ok(Value::Bool(value))
    }

    fn eval_predicate_expr(
        &self,
        expr: &Expr,
        env: &mut Env,
        span: &Span,
        task_name: &str,
    ) -> Result<Value, String> {
        match expr {
            Expr::Bool(value, _) => Ok(Value::Bool(*value)),
            Expr::Integer(value, _) => Ok(Value::Int(*value)),
            Expr::Text(value, _) => Ok(Value::Text(value.clone())),
            Expr::ListText(values, _) => Ok(Value::List(
                values.iter().cloned().map(Value::Text).collect(),
            )),
            Expr::Place(place) => match self.eval_expr(&place.text(), env, span, task_name)? {
                Evaluated::Value(value) => Ok(value),
                Evaluated::Failure(value) => Err(format!(
                    "predicate place `{}` produced failure {}",
                    place.text(),
                    value.identity()
                )),
                Evaluated::ContractViolation => {
                    Err("predicate place evaluation hit a contract violation".to_string())
                }
            },
            Expr::Old(place, _) => env
                .get(&format!("old({})", place.text()))
                .map(|binding| binding.value.clone())
                .ok_or_else(|| format!("old({}) was not captured at task entry", place.text())),
            Expr::ListLen(place, _) => {
                let value =
                    self.eval_predicate_expr(&Expr::Place(place.clone()), env, span, task_name)?;
                let Value::List(values) = value else {
                    return Err("typed list_len predicate fact evaluated a non-list".to_string());
                };
                Ok(Value::Int(values.len() as i64))
            }
            Expr::ListCount(list, text, _) => {
                let list = self.eval_predicate_expr(list, env, span, task_name)?;
                let text = self.eval_predicate_expr(text, env, span, task_name)?;
                let Value::List(values) = list else {
                    return Err("typed list_count fact evaluated a non-list".to_string());
                };
                let Value::Text(needle) = text else {
                    return Err("typed list_count fact evaluated a non-Text match".to_string());
                };
                Ok(Value::Int(
                    values
                        .iter()
                        .filter(|value| matches!(value, Value::Text(item) if item == &needle))
                        .count() as i64,
                ))
            }
            Expr::Binary(left, operator, right, _) => {
                let left = as_int(&self.eval_predicate_expr(left, env, span, task_name)?)?;
                let right = as_int(&self.eval_predicate_expr(right, env, span, task_name)?)?;
                let value = match operator {
                    Arithmetic::Add => left.checked_add(right),
                    Arithmetic::Subtract => left.checked_sub(right),
                    Arithmetic::Multiply => left.checked_mul(right),
                    Arithmetic::Divide if right == 0 => None,
                    Arithmetic::Divide => left.checked_div(right),
                }
                .ok_or_else(|| "integer failure in typed predicate evaluation".to_string())?;
                Ok(Value::Int(value))
            }
            Expr::Group(inner, _) => self.eval_predicate_expr(inner, env, span, task_name),
        }
    }

    fn eval_block(
        &self,
        lines: &[ExecLine],
        start: usize,
        end: usize,
        env: &mut Env,
        task_name: &str,
    ) -> Result<Flow, String> {
        let mut displaced = DisplacedBindings::new();
        let result =
            self.eval_block_contents(lines, start, end, env, task_name, Some(&mut displaced));
        for (name, previous) in displaced {
            restore_binding(env, &name, previous);
        }
        result
    }

    fn eval_block_contents(
        &self,
        lines: &[ExecLine],
        start: usize,
        end: usize,
        env: &mut Env,
        task_name: &str,
        mut displaced: Option<&mut DisplacedBindings>,
    ) -> Result<Flow, String> {
        let mut index = start;
        while index < end {
            let line = &lines[index];
            let text = line.text.as_str();
            let _origin =
                (self.index_execution.get() && text.contains("text_row_index_")).then(|| {
                    IndexTextOrigin::enter(
                        &self.index_text_origin,
                        (text.as_ptr() as usize, text.len()),
                    )
                });

            if text == "}" {
                return Ok(Flow::Continue);
            }

            if let Some(condition) = header_body(text, "if") {
                let close = matching_close(lines, index)?;
                match self.eval_expr(condition, env, &line.span, task_name)? {
                    Evaluated::Value(value) if as_bool(&value)? => {
                        let flow = self.eval_block(lines, index + 1, close, env, task_name)?;
                        if flow != Flow::Continue {
                            return Ok(flow);
                        }
                    }
                    Evaluated::Value(_) => {}
                    Evaluated::Failure(value) => return Ok(Flow::Fail(value)),
                    Evaluated::ContractViolation => return Ok(Flow::ContractViolation),
                }
                index = close + 1;
                continue;
            }

            if let Some(rest) = header_body(text, "for each") {
                let close = matching_close(lines, index)?;
                let (name, collection_expr) = rest
                    .split_once(" in ")
                    .ok_or_else(|| format!("{}: malformed `for each` header", line.location))?;
                let collection =
                    match self.eval_expr(collection_expr.trim(), env, &line.span, task_name)? {
                        Evaluated::Value(value) => value,
                        Evaluated::Failure(value) => return Ok(Flow::Fail(value)),
                        Evaluated::ContractViolation => return Ok(Flow::ContractViolation),
                    };
                let Value::List(values) = collection else {
                    return Err(format!(
                        "{}: `for each` requires a list value",
                        line.location
                    ));
                };

                let root = iteration_root(collection_expr.trim());
                let derived = self.list_replace_ownership.iteration_source(&line.span);
                let active_iteration = root.is_some() || derived.is_some();
                if active_iteration {
                    self.push_active_iteration(root, derived, line.span.clone(), env);
                }
                let name = name.trim();
                let previous = env.get(name).cloned();
                let mut result = Ok(Flow::Continue);
                for value in values {
                    let mut binding = RuntimeBinding::local(value, false);
                    self.certify_index_binding(&mut binding, name, &line.span);
                    env.insert(name.to_string(), binding);
                    // Each evaluation owns only this iteration's declarations.
                    result = self.eval_block(lines, index + 1, close, env, task_name);
                    if !matches!(result, Ok(Flow::Continue)) {
                        break;
                    }
                }
                restore_binding(env, name, previous);
                if active_iteration {
                    self.pop_active_iteration();
                }
                let flow = result?;
                if flow != Flow::Continue {
                    return Ok(flow);
                }
                index = close + 1;
                continue;
            }

            if let Some(expr) = strip_keyword(text, "return") {
                return match self.eval_expr(expr, env, &line.span, task_name)? {
                    Evaluated::Value(value) => {
                        let root = return_dependency::visible_view_source_root(expr);
                        if let Some(root) = root.as_deref()
                            && !is_linear_binding(env, root)
                        {
                            self.mark_moved(env, root, &line.span, "return");
                        }
                        self.ensure_linear_closed_on_exit(env, task_name, "return", &line.span)?;
                        Ok(Flow::Return {
                            value,
                            root,
                            span: line.span.clone(),
                        })
                    }
                    Evaluated::Failure(value) => {
                        self.ensure_linear_closed_on_exit(env, task_name, "fail", &line.span)?;
                        Ok(Flow::Fail(value))
                    }
                    Evaluated::ContractViolation => Ok(Flow::ContractViolation),
                };
            }

            if let Some(expr) = strip_keyword(text, "fail") {
                let Some(variant) = typed_failure::parse_failure_variant(expr) else {
                    return Err(format!(
                        "{}: typed `fail` requires `ErrorRoot.variant`",
                        line.location
                    ));
                };
                self.ensure_linear_closed_on_exit(env, task_name, "fail", &line.span)?;
                return Ok(Flow::Fail(FailureValue::root(variant, line.span.clone())));
            }

            if let Some(rest) = strip_keyword(text, "change") {
                if let Some(flow) = self.eval_binding(
                    rest,
                    env,
                    &line.span,
                    task_name,
                    true,
                    displaced.as_deref_mut(),
                )? {
                    return Ok(flow);
                }
                index += 1;
                continue;
            }

            if let Some(rest) = strip_keyword(text, "let") {
                if let Some(flow) = self.eval_binding(
                    rest,
                    env,
                    &line.span,
                    task_name,
                    false,
                    displaced.as_deref_mut(),
                )? {
                    return Ok(flow);
                }
                index += 1;
                continue;
            }

            if let Some(rest) = strip_keyword(text, "set") {
                if let Some(flow) = self.eval_set(rest, env, &line.span, task_name)? {
                    return Ok(flow);
                }
                index += 1;
                continue;
            }

            return Err(format!(
                "{}: unsupported executable line `{text}`",
                line.location
            ));
        }
        Ok(Flow::Continue)
    }

    fn eval_binding(
        &self,
        rest: &str,
        env: &mut Env,
        span: &Span,
        task_name: &str,
        mutable: bool,
        displaced: Option<&mut DisplacedBindings>,
    ) -> Result<Option<Flow>, String> {
        let (left, expr) = rest
            .split_once('=')
            .ok_or_else(|| format!("binding `{rest}` is missing an initializer"))?;
        let annotation = left.split_once(':').map(|(_name, ty)| ty.trim());
        let name = left.split_once(':').map_or(left, |(name, _ty)| name).trim();
        if name.is_empty() {
            return Err(format!("binding `{rest}` is missing a name"));
        }
        let expr = expr.trim();
        let mut binding = if !mutable
            && let Some(alias) = writable_field_alias::exact_binding_text(&format!("let {rest}"))
        {
            let source_root = place_root(&alias.source_place);
            self.ensure_can_set(env, &alias.source_place, &source_root, span, task_name)?;
            RuntimeBinding::writable_alias(alias.source_place)
        } else if !mutable && let Some((kind, source_place)) = borrowed_view_source(expr) {
            let value = match self.eval_expr(source_place, env, span, task_name)? {
                Evaluated::Value(value) => value,
                Evaluated::Failure(value) => return Ok(Some(Flow::Fail(value))),
                Evaluated::ContractViolation => return Ok(Some(Flow::ContractViolation)),
            };
            RuntimeBinding::view(value, kind, source_place.to_string(), span.clone())
        } else {
            let linear = annotation.is_some_and(is_linear_resource_type);
            let value = match self.eval_expr(expr, env, span, task_name)? {
                Evaluated::Value(value) => value,
                Evaluated::Failure(value) => return Ok(Some(Flow::Fail(value))),
                Evaluated::ContractViolation => return Ok(Some(Flow::ContractViolation)),
            };
            if mutable {
                RuntimeBinding::mutable_local(value, linear)
            } else {
                RuntimeBinding::local(value, linear)
            }
        };
        if !self.list_replace.is_empty() {
            if mutable {
                self.certify_replacement_binding(&mut binding, name, span)?;
            }
            let source = binding
                .view
                .as_ref()
                .map(|view| view.source_place.as_str())
                .or(binding.writable_alias_source.as_deref())
                .or_else(|| self.list_replace_ownership.borrow_source(span));
            if let Some(source) = source {
                let root = place_root(source);
                let identity = Self::replace_storage_identity(env, &root).ok_or_else(|| {
                    format!(
                        "{}: could not identify the source of the local view",
                        location(span)
                    )
                })?;
                binding.list_replace_borrow = Some(RuntimeBorrow {
                    root: identity,
                    at: span.clone(),
                });
            }
        }
        self.certify_index_binding(&mut binding, name, span);
        if let Some(displaced) = displaced {
            // Keep the binding displaced by the first executed declaration in this scope.
            displaced
                .entry(name.to_string())
                .or_insert_with(|| env.remove(name));
        }
        env.insert(name.to_string(), binding);
        Ok(None)
    }

    fn eval_set(
        &self,
        rest: &str,
        env: &mut Env,
        span: &Span,
        task_name: &str,
    ) -> Result<Option<Flow>, String> {
        let (place, expr) = rest
            .split_once('=')
            .ok_or_else(|| format!("set `{rest}` is missing `=`"))?;
        let place = place.trim();
        let effective_place = self.resolve_writable_alias_place(env, place)?;
        let root = place_root(&effective_place);
        self.ensure_can_set(env, &effective_place, &root, span, task_name)?;
        match self.eval_expr(expr.trim(), env, span, task_name)? {
            Evaluated::Value(value) => {
                self.write_place(env, &effective_place, value)?;
                invalidate_field_views(env, &effective_place, span);
                Ok(None)
            }
            Evaluated::Failure(value) => Ok(Some(Flow::Fail(value))),
            Evaluated::ContractViolation => Ok(Some(Flow::ContractViolation)),
        }
    }

    fn eval_expr(
        &self,
        text: &str,
        env: &mut Env,
        span: &Span,
        task_name: &str,
    ) -> Result<Evaluated, String> {
        let text = trim_outer_parens(text.trim());
        if text.is_empty() {
            return Ok(Evaluated::Value(Value::Unit));
        }

        if typed_failure::is_try_candidate(text) {
            if let Some(parsed) = typed_failure::parse_try_expression(text) {
                return match self.eval_expr(&parsed.call.source, env, span, task_name)? {
                    Evaluated::Value(value) => Ok(Evaluated::Value(value)),
                    Evaluated::Failure(failure) => {
                        let failure = if let Some(wrapper) = parsed.wrapper {
                            failure.wrap(wrapper, span.clone(), parsed.call.callee)
                        } else {
                            failure.propagate(span.clone(), parsed.call.callee)
                        };
                        Ok(Evaluated::Failure(failure))
                    }
                    Evaluated::ContractViolation => Ok(Evaluated::ContractViolation),
                };
            }
            if let Some(call) = constant_text_stdout_write_try_call(text) {
                return match self.eval_expr(call, env, span, task_name)? {
                    Evaluated::Value(value) => Ok(Evaluated::Value(value)),
                    Evaluated::Failure(failure) => Ok(Evaluated::Failure(
                        failure.propagate(span.clone(), "stdout_write".to_string()),
                    )),
                    Evaluated::ContractViolation => Ok(Evaluated::ContractViolation),
                };
            }
            return Err(format!(
                "{}: unsupported typed-failure propagation shape",
                location(span)
            ));
        }

        if let Some((left, right)) = split_word_operator(text, "or") {
            let left = match self.eval_expr(left, env, span, task_name)? {
                Evaluated::Value(value) => value,
                Evaluated::Failure(value) => return Ok(Evaluated::Failure(value)),
                Evaluated::ContractViolation => return Ok(Evaluated::ContractViolation),
            };
            if as_bool(&left)? {
                return Ok(Evaluated::Value(Value::Bool(true)));
            }
            let right = match self.eval_expr(right, env, span, task_name)? {
                Evaluated::Value(value) => value,
                Evaluated::Failure(value) => return Ok(Evaluated::Failure(value)),
                Evaluated::ContractViolation => return Ok(Evaluated::ContractViolation),
            };
            return Ok(Evaluated::Value(Value::Bool(as_bool(&right)?)));
        }

        if let Some((left, right)) = split_word_operator(text, "and") {
            let left = match self.eval_expr(left, env, span, task_name)? {
                Evaluated::Value(value) => value,
                Evaluated::Failure(value) => return Ok(Evaluated::Failure(value)),
                Evaluated::ContractViolation => return Ok(Evaluated::ContractViolation),
            };
            if !as_bool(&left)? {
                return Ok(Evaluated::Value(Value::Bool(false)));
            }
            let right = match self.eval_expr(right, env, span, task_name)? {
                Evaluated::Value(value) => value,
                Evaluated::Failure(value) => return Ok(Evaluated::Failure(value)),
                Evaluated::ContractViolation => return Ok(Evaluated::ContractViolation),
            };
            return Ok(Evaluated::Value(Value::Bool(as_bool(&right)?)));
        }

        if let Some((left, op, right)) =
            split_top_level_operator(text, &["==", "!=", "<=", ">=", "<", ">"])
        {
            return self.eval_comparison(text, (left, op, right), env, span, task_name);
        }

        if let Some((left, op, right)) = split_top_level_operator_group(text, &["+", "-"]) {
            return self.eval_integer_binary(text, (left, op, right), env, span, task_name);
        }

        if let Some((left, op, right)) = split_top_level_operator_group(text, &["*", "/"]) {
            return self.eval_integer_binary(text, (left, op, right), env, span, task_name);
        }

        self.eval_primary(text, env, span, task_name)
    }

    fn eval_comparison(
        &self,
        source: &str,
        parts: (&str, &str, &str),
        env: &mut Env,
        span: &Span,
        task_name: &str,
    ) -> Result<Evaluated, String> {
        let (left, op, right) = parts;
        let left = match self.eval_expr(left, env, span, task_name)? {
            Evaluated::Value(value) => value,
            Evaluated::Failure(value) => return Ok(Evaluated::Failure(value)),
            Evaluated::ContractViolation => return Ok(Evaluated::ContractViolation),
        };
        let right = match self.eval_expr(right, env, span, task_name)? {
            Evaluated::Value(value) => value,
            Evaluated::Failure(value) => return Ok(Evaluated::Failure(value)),
            Evaluated::ContractViolation => return Ok(Evaluated::ContractViolation),
        };
        let value = match op {
            "==" => left == right,
            "!=" => left != right,
            "<" => as_int(&left)? < as_int(&right)?,
            ">" => as_int(&left)? > as_int(&right)?,
            "<=" => as_int(&left)? <= as_int(&right)?,
            ">=" => as_int(&left)? >= as_int(&right)?,
            _ => return Err(format!("unsupported comparison `{source}`")),
        };
        Ok(Evaluated::Value(Value::Bool(value)))
    }

    fn eval_integer_binary(
        &self,
        source: &str,
        parts: (&str, &str, &str),
        env: &mut Env,
        span: &Span,
        task_name: &str,
    ) -> Result<Evaluated, String> {
        let (left, op, right) = parts;
        let left = match self.eval_expr(left, env, span, task_name)? {
            Evaluated::Value(value) => as_int(&value)?,
            Evaluated::Failure(value) => return Ok(Evaluated::Failure(value)),
            Evaluated::ContractViolation => return Ok(Evaluated::ContractViolation),
        };
        let right = match self.eval_expr(right, env, span, task_name)? {
            Evaluated::Value(value) => as_int(&value)?,
            Evaluated::Failure(value) => return Ok(Evaluated::Failure(value)),
            Evaluated::ContractViolation => return Ok(Evaluated::ContractViolation),
        };
        let value = match op {
            "+" => left
                .checked_add(right)
                .ok_or_else(|| format!("integer overflow while evaluating `{source}`"))?,
            "-" => left
                .checked_sub(right)
                .ok_or_else(|| format!("integer overflow while evaluating `{source}`"))?,
            "*" => left
                .checked_mul(right)
                .ok_or_else(|| format!("integer overflow while evaluating `{source}`"))?,
            "/" => {
                if right == 0 {
                    return Err(format!("division by zero while evaluating `{source}`"));
                }
                left.checked_div(right)
                    .ok_or_else(|| format!("integer overflow while evaluating `{source}`"))?
            }
            _ => return Err(format!("unsupported integer operator `{op}`")),
        };
        Ok(Evaluated::Value(Value::Int(value)))
    }

    fn eval_primary(
        &self,
        text: &str,
        env: &mut Env,
        span: &Span,
        task_name: &str,
    ) -> Result<Evaluated, String> {
        if text == "true" {
            return Ok(Evaluated::Value(Value::Bool(true)));
        }
        if text == "false" {
            return Ok(Evaluated::Value(Value::Bool(false)));
        }
        if let Ok(value) = parse_int_literal(text) {
            return Ok(Evaluated::Value(Value::Int(value)));
        }
        if text.starts_with('"') && text.ends_with('"') && text.len() >= 2 {
            // Decision 0022: a text literal evaluates to its DECODED value.
            // The checker (H0638) rejects unknown escapes and trailing
            // backslashes before `hum run` executes, so this decode cannot
            // fail on checked source; the Err branch fails closed instead
            // of silently keeping raw source text.
            let inner = &text[1..text.len() - 1];
            let decoded = crate::parser::decode_text_escapes(inner).map_err(|bad| {
                format!(
                    "invalid text escape at offset {} reached the runner; H0638 should have rejected it",
                    bad.offset
                )
            })?;
            return Ok(Evaluated::Value(Value::Text(decoded)));
        }
        if text.starts_with('[') && text.ends_with(']') {
            let inside = &text[1..text.len() - 1];
            let mut values = Vec::new();
            for item in crate::typed_failure::split_call_arguments(inside) {
                match self.eval_expr(item, env, span, task_name)? {
                    Evaluated::Value(value) => values.push(value),
                    Evaluated::Failure(value) => return Ok(Evaluated::Failure(value)),
                    Evaluated::ContractViolation => return Ok(Evaluated::ContractViolation),
                }
            }
            return Ok(Evaluated::Value(Value::List(values)));
        }
        if text.starts_with('{') && text.ends_with('}') {
            let inside = &text[1..text.len() - 1];
            let mut fields = BTreeMap::new();
            for field in crate::typed_failure::split_call_arguments(inside) {
                let (name, value_text) = field
                    .split_once(':')
                    .ok_or_else(|| format!("record field `{field}` is missing `:`"))?;
                let name = name.trim();
                if !is_record_field_name(name) {
                    return Err(format!(
                        "record field name `{name}` is not a valid Hum field name"
                    ));
                }
                match self.eval_expr(value_text.trim(), env, span, task_name)? {
                    Evaluated::Value(value) => {
                        fields.insert(name.to_string(), value);
                    }
                    Evaluated::Failure(value) => return Ok(Evaluated::Failure(value)),
                    Evaluated::ContractViolation => return Ok(Evaluated::ContractViolation),
                }
            }
            return Ok(Evaluated::Value(Value::Record(fields)));
        }
        let active_callable_application =
            self.active_callable_applications.borrow().last().cloned();
        if let Some(current_task) = self.current_task()
            && let Some(application_id) = active_callable_application.as_deref()
            && let Some(application) = self.callable_analysis.indirect_application_with_id(
                current_task,
                span,
                application_id,
            )
        {
            let target_definition_id = match self
                .binding_by_definition_id(env, &application.callable_parameter_definition_id)
                .map(|binding| &binding.value)
            {
                Some(Value::Callable {
                    target_definition_id,
                }) if target_definition_id == &application.target_definition_id => {
                    target_definition_id.clone()
                }
                _ => {
                    return Err(
                        "runtime callable identity disagrees with checked application fact"
                            .to_string(),
                    );
                }
            };
            let value = self.read_value_by_definition_id(
                env,
                &application.ordinary_parameter_definition_id,
                span,
                task_name,
            )?;
            let target = self
                .task_by_definition_id(&target_definition_id)
                .ok_or_else(|| "checked callable target definition is unavailable".to_string())?;
            return match self.execute_task(target, vec![value])? {
                TaskResult::Returned(value) => Ok(Evaluated::Value(value)),
                TaskResult::Failed(value) => Ok(Evaluated::Failure(value)),
                TaskResult::ContractViolation => Ok(Evaluated::ContractViolation),
            };
        }
        if let Some(current_task) = self.current_task()
            && let Some(application) = self
                .callable_analysis
                .direct_application(current_task, span)
        {
            let value = match &application.ordinary_argument {
                callable::OrdinaryArgumentFact::UIntLiteral(value) => {
                    Value::Int(i64::try_from(*value).map_err(|_| {
                        "checked UInt callable argument exceeds runtime Int".to_string()
                    })?)
                }
                callable::OrdinaryArgumentFact::Definition { definition_id, .. } => {
                    self.read_value_by_definition_id(env, definition_id, span, task_name)?
                }
            };
            let receiver = self
                .task_by_definition_id(&application.receiver_definition_id)
                .ok_or_else(|| "checked callable receiver definition is unavailable".to_string())?;
            let callable = Value::Callable {
                target_definition_id: application.target_definition_id.clone(),
            };
            self.active_callable_applications
                .borrow_mut()
                .push(application.id.clone());
            let result = self.execute_task(receiver, vec![callable, value]);
            self.active_callable_applications.borrow_mut().pop();
            return match result? {
                TaskResult::Returned(value) => Ok(Evaluated::Value(value)),
                TaskResult::Failed(value) => Ok(Evaluated::Failure(value)),
                TaskResult::ContractViolation => Ok(Evaluated::ContractViolation),
            };
        }
        if let Some((callee, args)) = split_call(text) {
            let callee = callee.trim();
            if callee == "stdout_write" {
                return self.eval_stdout_write(args, env, span, task_name);
            }
            if callee == "clock_replay_tick" {
                return self.eval_clock_replay_tick(args, span, task_name);
            }
            if matches!(callee, "files_read_text" | "files_read_text_bounded") {
                return self.eval_files_read_text(callee, args, env, span, task_name);
            }
            if callee == "text_split" {
                return self.eval_text_split(args, env, span, task_name);
            }
            // Decision 0028: one infallible builtin per integer type.
            if callee == "uint_to_text" {
                return self.eval_uint_to_text(args, env, span, task_name);
            }
            if callee == "int_to_text" {
                return self.eval_int_to_text(args, env, span, task_name);
            }
            if return_dependency::is_closed_view_deriving_operation(callee) {
                return self.eval_slice_until(args, env, span, task_name);
            }
            if callee == "list_append" {
                return self.eval_list_append(args, env, span, task_name);
            }
            if callee == "list_replace" {
                return self.eval_list_replace(args, env, span, task_name);
            }
            if let Some(op) = crate::resolve::TextRowIndexOp::from_name(callee) {
                return self.eval_text_row_index(op, text, args, env, span);
            }
            if callee == "old" {
                let key = format!("old({})", args.trim());
                if let Some(binding) = env.get(&key) {
                    return Ok(Evaluated::Value(binding.value.clone()));
                }
                return Err(format!(
                    "`{key}` was not captured at task entry; old(...) is available only in `ensures:` over parameters or parameter fields readable when the task starts"
                ));
            }
            if callee == "list_len" {
                return self.eval_list_len(args, env, span, task_name);
            }
            // WO28 #15: contract-only builtins share one canonical set with
            // the checker (`crate::resolve::contract_only_builtin_names`), so
            // check-time rejection and run-time trapping cannot drift.
            if crate::resolve::contract_only_builtin_names().contains(&callee) {
                return Err(format!("{callee} is contract-only Predicate v2 vocabulary"));
            }
            let Some(task) = self.call_target(span, callee) else {
                return Err(format!("task `{callee}` was not found"));
            };
            let raw_args = crate::typed_failure::split_call_arguments(args);
            if raw_args.len() != task.params.len() {
                return Err(format!(
                    "task `{}` expects {} argument(s), got {}",
                    task.name,
                    task.params.len(),
                    raw_args.len()
                ));
            }
            let mut values = Vec::new();
            for arg in raw_args {
                if let Some(root) = consume_argument_root(arg) {
                    let value = self.read_consume_value(env, &root, span, task_name)?;
                    self.mark_moved(env, &root, span, &task.name);
                    values.push(value);
                    continue;
                }
                let arg = strip_borrow_or_change_argument(arg).unwrap_or(arg);
                match self.eval_expr(arg, env, span, task_name)? {
                    Evaluated::Value(value) => values.push(value),
                    Evaluated::Failure(value) => return Ok(Evaluated::Failure(value)),
                    Evaluated::ContractViolation => return Ok(Evaluated::ContractViolation),
                }
            }
            let route_call_span = self.next_output_route_call_span(task_name, &task.name, span);
            if let Some(call_span) = &route_call_span {
                self.active_call_route.borrow_mut().push(call_span.clone());
            }
            let result = self.execute_task(task, values);
            if route_call_span.is_some() {
                self.active_call_route.borrow_mut().pop();
            }
            return match result? {
                TaskResult::Returned(value) => Ok(Evaluated::Value(value)),
                TaskResult::Failed(value) => Ok(Evaluated::Failure(value)),
                TaskResult::ContractViolation => Ok(Evaluated::ContractViolation),
            };
        }
        if let Some((base, index)) = element_place::split_element_place(text)
            && env.contains_key(base)
        {
            let value = self.read_value(env, base, span, task_name)?;
            let Value::List(values) = value else {
                return Err(format!("{base} is not a list"));
            };
            return values
                .get(index)
                .cloned()
                .map(Evaluated::Value)
                .ok_or_else(|| format!("list {base} has no element at index {index}"));
        }
        if env.contains_key(text) {
            return self
                .read_value(env, text, span, task_name)
                .map(Evaluated::Value);
        }
        if let Some((base, field)) = field_place::split_field_place(text)
            && env.contains_key(base)
        {
            let value = self.read_value(env, base, span, task_name)?;
            let Value::Record(fields) = value else {
                return Err(format!("`{base}` is not a record"));
            };
            return fields
                .get(field)
                .cloned()
                .map(Evaluated::Value)
                .ok_or_else(|| format!("record `{base}` has no field `{field}`"));
        }
        if let Some((base, _field)) = text.split_once('.')
            && base
                .chars()
                .next()
                .is_some_and(|ch| ch.is_ascii_uppercase())
        {
            return Ok(Evaluated::Value(Value::Variant(text.to_string())));
        }
        Err(format!("unknown expression `{text}`"))
    }

    fn eval_stdout_write(
        &self,
        args: &str,
        env: &mut Env,
        statement_span: &Span,
        task_name: &str,
    ) -> Result<Evaluated, String> {
        let raw_args = crate::typed_failure::split_call_arguments(args);
        if raw_args.len() != 1 {
            return Err(format!(
                "stdout_write expects exactly 1 Text argument, got {}",
                raw_args.len()
            ));
        }
        let value = match self.eval_expr(raw_args[0], env, statement_span, task_name)? {
            Evaluated::Value(value) => value,
            Evaluated::Failure(value) => return Ok(Evaluated::Failure(value)),
            Evaluated::ContractViolation => return Ok(Evaluated::ContractViolation),
        };
        let Value::Text(text) = value else {
            return Err("stdout_write expects a Text argument".to_string());
        };
        let policy = self.next_output_policy(task_name, statement_span)?;
        let decision = self.grant_policy.stdout_write_decision();
        let request_id = self.record_output_decision(&policy, decision, text.len());

        if decision != GrantDecision::Allowed {
            self.record_output_exercise(
                &request_id,
                &policy,
                decision,
                false,
                text.len(),
                "denied_before_adapter_v0",
            );
            return Ok(Evaluated::Failure(output_failure(
                "denied",
                policy.call_span,
            )));
        }

        let mut output = self.output.borrow_mut();
        let Some(next_total) = output.successful_bytes.checked_add(text.len()) else {
            drop(output);
            self.record_output_exercise(
                &request_id,
                &policy,
                decision,
                false,
                text.len(),
                "limit_rejected_before_adapter_v0",
            );
            return Ok(Evaluated::Failure(output_failure(
                "limit_exceeded",
                policy.call_span,
            )));
        };
        if next_total > OUTPUT_LIMIT_BYTES {
            drop(output);
            self.record_output_exercise(
                &request_id,
                &policy,
                decision,
                false,
                text.len(),
                "limit_rejected_before_adapter_v0",
            );
            return Ok(Evaluated::Failure(output_failure(
                "limit_exceeded",
                policy.call_span,
            )));
        }
        let write_result = output.adapter.write(text.as_bytes());
        if write_result.is_ok() {
            output.successful_bytes = next_total;
        }
        drop(output);
        match write_result {
            Ok(()) => {
                self.record_output_exercise(
                    &request_id,
                    &policy,
                    decision,
                    true,
                    text.len(),
                    "write_succeeded_v0",
                );
                Ok(Evaluated::Value(Value::Unit))
            }
            Err(OutputAdapterError) => {
                self.record_output_exercise(
                    &request_id,
                    &policy,
                    decision,
                    true,
                    text.len(),
                    "write_failed_v0",
                );
                Ok(Evaluated::Failure(output_failure(
                    "write_failed",
                    policy.call_span,
                )))
            }
        }
    }

    fn eval_clock_replay_tick(
        &self,
        args: &str,
        statement_span: &Span,
        task_name: &str,
    ) -> Result<Evaluated, String> {
        if !args.trim().is_empty() {
            return Err("clock_replay_tick expects no arguments".to_string());
        }
        let policy = self.next_replay_policy(task_name, statement_span)?;
        let decision = self.grant_policy.clock_replay_decision();
        let replay_index = self.replay.borrow().consumed;
        let request_id = self.record_replay_decision(&policy, decision, replay_index);

        if decision != GrantDecision::Allowed {
            self.record_replay_exercise(
                &request_id,
                &policy,
                decision,
                false,
                replay_index,
                None,
                "denied_before_adapter_v0",
            );
            return Ok(Evaluated::Failure(replay_failure(
                "denied",
                policy.call_span,
            )));
        }

        let tick = self.replay.borrow_mut().adapter.next_tick();
        match tick {
            Some(tick) => {
                self.replay.borrow_mut().consumed += 1;
                self.record_replay_exercise(
                    &request_id,
                    &policy,
                    decision,
                    true,
                    replay_index,
                    Some(tick),
                    "tick_consumed_v0",
                );
                Ok(Evaluated::Value(Value::Int(tick)))
            }
            None => {
                self.record_replay_exercise(
                    &request_id,
                    &policy,
                    decision,
                    true,
                    replay_index,
                    None,
                    "sequence_exhausted_v0",
                );
                Ok(Evaluated::Failure(replay_failure(
                    "exhausted",
                    policy.call_span,
                )))
            }
        }
    }

    fn eval_files_read_text(
        &self,
        callee: &str,
        args: &str,
        env: &mut Env,
        statement_span: &Span,
        task_name: &str,
    ) -> Result<Evaluated, String> {
        let bounded = callee == "files_read_text_bounded";
        let raw_args = if bounded {
            crate::typed_failure::split_call_argument_segments(args)
        } else {
            crate::typed_failure::split_call_arguments(args)
        };
        if bounded && (raw_args.len() != 2 || raw_args.iter().any(|argument| argument.is_empty())) {
            return Err("files_read_text_bounded expects exactly a Path and a UInt".to_string());
        }
        if !bounded && raw_args.len() != 1 {
            return Err(format!(
                "files_read_text expects exactly 1 Path argument, got {}",
                raw_args.len()
            ));
        }
        let value = match self.eval_expr(raw_args[0], env, statement_span, task_name)? {
            Evaluated::Value(value) => value,
            Evaluated::Failure(value) => return Ok(Evaluated::Failure(value)),
            Evaluated::ContractViolation => return Ok(Evaluated::ContractViolation),
        };
        let Value::Path(path) = value else {
            return Err(format!("{callee} expects an opaque Path argument"));
        };
        let requested_limit = if let Some(argument) = raw_args.get(1) {
            match self.eval_expr(argument, env, statement_span, task_name)? {
                Evaluated::Value(Value::Int(value)) => Some(value),
                Evaluated::Value(_) => {
                    return Err("files_read_text_bounded expects a UInt byte limit".to_string());
                }
                Evaluated::Failure(value) => return Ok(Evaluated::Failure(value)),
                Evaluated::ContractViolation => return Ok(Evaluated::ContractViolation),
            }
        } else {
            None
        };

        let policy = self.next_file_policy(task_name, statement_span)?;
        let decision = self.grant_policy.files_read_decision();
        let grant_matches = self
            .grant_policy
            .files_read_grant()
            .is_some_and(|grant| grant == &path);
        let request_id = self.record_file_decision(
            &policy,
            decision,
            &path,
            grant_matches,
            LocalityBundle::none(),
        );

        if decision != GrantDecision::Allowed {
            let event_sequence = self.record_file_exercise(
                &request_id,
                &policy,
                decision,
                &path,
                grant_matches,
                false,
                0,
                "denied_before_candidate_access_v0",
                LocalityBundle::none(),
                requested_limit,
            );
            return Ok(Evaluated::Failure(file_failure(
                "denied",
                policy.call_span,
                requested_limit,
                event_sequence,
            )));
        }
        if !grant_matches {
            let event_sequence = self.record_file_exercise(
                &request_id,
                &policy,
                decision,
                &path,
                false,
                false,
                0,
                "outside_exact_native_grant_before_candidate_access_v0",
                LocalityBundle::none(),
                requested_limit,
            );
            return Ok(Evaluated::Failure(file_failure(
                "outside_grant",
                policy.call_span,
                requested_limit,
                event_sequence,
            )));
        }

        let revalidated = match self.file_locality.borrow_mut().revalidate(&path) {
            Ok(path) => path,
            Err(error) => {
                let (variant, reason) = match error {
                    FileLocalityError::Unavailable => (
                        "unavailable",
                        "unsupported_or_unclassified_host_before_candidate_access_v0",
                    ),
                    FileLocalityError::UnsafePath => (
                        "unsafe_path",
                        "lexical_revalidation_failed_before_candidate_access_v0",
                    ),
                };
                let event_sequence = self.record_file_exercise(
                    &request_id,
                    &policy,
                    decision,
                    &path,
                    true,
                    false,
                    0,
                    reason,
                    LocalityBundle::none(),
                    requested_limit,
                );
                return Ok(Evaluated::Failure(file_failure(
                    variant,
                    policy.call_span,
                    requested_limit,
                    event_sequence,
                )));
            }
        };

        // WO29 Slice A classification gate (Items 1+4+5). Consent (operator
        // decision) and exact grant matching stay first, exactly as before.
        // Then the admitted read is classified: `proved` when the classifier
        // evidences fixed-local storage, else `external-trust` when the
        // operator attested this exact path AND the attested path equals the
        // `--allow files.read` grant path equals the revalidated request
        // path (triple equality). Proof outranks trust. Without either, the
        // existing unavailable refusal fires and no candidate access happens.
        //
        // Grant-first honesty (decision 0029 §14): no classifier in this WO
        // version emits `proved` — the `proved` branch below is defined but
        // unreachable, kept so the gate keeps its code shape. The operator
        // attestation is the sole live admission path.
        let trust_matches = self
            .grant_policy
            .trust_locality_grant()
            .is_some_and(|trust| {
                Some(trust) == self.grant_policy.files_read_grant() && trust == &revalidated
            });
        let classification: Option<&'static str> = if revalidated.is_fixed_local() {
            Some("proved")
        } else if trust_matches {
            Some("external-trust")
        } else {
            None
        };
        let Some(classification) = classification else {
            // Refusal before any candidate access: the event keeps the
            // platform gate reason as `result`, and carries the selected
            // classifier's exact `Unproven` reason verbatim in
            // `classifier_reason` — no normalization, no substitution. When
            // the classifier reports no `Unproven` reason (Windows closed
            // verdicts), the legacy locality status is the reason: consumers
            // require a reason on every classified exercise, never `None`.
            let mut refusal = LocalityBundle::none();
            refusal.classifier_reason = Some(
                revalidated
                    .classifier_unproven_reason()
                    .unwrap_or_else(|| revalidated.locality()),
            );
            let event_sequence = self.record_file_exercise(
                &request_id,
                &policy,
                decision,
                &revalidated,
                true,
                false,
                0,
                revalidated.locality_gate_reason(),
                refusal,
                requested_limit,
            );
            return Ok(Evaluated::Failure(file_failure(
                "unavailable",
                policy.call_span,
                requested_limit,
                event_sequence,
            )));
        };

        let limit =
            match requested_limit.map_or(Ok(FileReadLimit::LEGACY), FileReadLimit::requested) {
                Ok(limit) => limit,
                Err(error) => {
                    let mut locality = self.locality_bundle_base(classification, &revalidated);
                    locality.evidence_lines.push(
                        "candidate open skipped: requested byte limit out of range".to_string(),
                    );
                    let event_sequence = self.record_file_exercise(
                        &request_id,
                        &policy,
                        decision,
                        &revalidated,
                        true,
                        false,
                        0,
                        error.result_reason(),
                        locality,
                        requested_limit,
                    );
                    return Ok(Evaluated::Failure(file_failure(
                        error.variant(),
                        policy.call_span,
                        requested_limit,
                        event_sequence,
                    )));
                }
            };

        // Step 4: open (component walk + handle checks), NO payload read.
        let opened = match self
            .file_adapter
            .borrow_mut()
            .open_checked(revalidated.as_os_str())
        {
            Ok(opened) => opened,
            Err(failure) => {
                // Late-failure evidence honesty: when the open itself
                // reached the identity stage (COMPLETE progress), the P2
                // line must not claim the open failed — the failure is
                // late, before the bind. Only NONE progress keeps the
                // default "open failed" line: WALK_ONLY establishes that
                // the walk completed but the open phase itself is not
                // established (the open may have failed, or it may have
                // succeeded and a later handle check failed), so the
                // evidence uses neutral wording and never claims the open
                // failed.
                let p2_override = match (failure.error, failure.progress) {
                    (FileReadAdapterError::IdentityUnavailable, OpenProgress::COMPLETE) => {
                        Some("P2: file opened; identity unavailable before bind".to_string())
                    }
                    (FileReadAdapterError::NotFile, OpenProgress::COMPLETE) => {
                        Some("P2: opened object is not an ordinary file; no bind".to_string())
                    }
                    (_, OpenProgress::WALK_ONLY) => Some(
                        "P2: component walk completed; open phase not established before identity bind"
                            .to_string(),
                    ),
                    _ => None,
                };
                let bundle = self.classified_bundle(
                    classification,
                    &revalidated,
                    None,
                    None,
                    p2_override,
                    false,
                    failure.progress,
                );
                // Exactly one classified evidence line per classified
                // exercise, including failures.
                eprintln!(
                    "{}",
                    classified_read_stderr_line(
                        classification,
                        revalidated.as_os_str(),
                        revalidated.locality(),
                        bundle.evidence_lines.len(),
                    )
                );
                let event_sequence = self.record_file_exercise(
                    &request_id,
                    &policy,
                    decision,
                    &revalidated,
                    true,
                    true,
                    0,
                    failure.error.result_reason(),
                    bundle,
                    requested_limit,
                );
                return Ok(Evaluated::Failure(file_failure(
                    failure.error.variant(),
                    policy.call_span,
                    requested_limit,
                    event_sequence,
                )));
            }
        };
        let walked_identity = opened.walked_identity;
        let opened_identity = opened.opened_identity;

        // Step 5: bind walked identity to opened identity BEFORE any read.
        if let Err(error) = bind_walked_to_opened(walked_identity, opened_identity) {
            let p2 = format!(
                "P2: bind failed: walked {} vs opened {}",
                walked_identity
                    .map(|identity| identity.render())
                    .as_deref()
                    .unwrap_or("none"),
                opened_identity.render()
            );
            let bundle = self.classified_bundle(
                classification,
                &revalidated,
                walked_identity,
                Some(opened_identity),
                Some(p2),
                false,
                OpenProgress::COMPLETE,
            );
            // Exactly one classified evidence line per classified exercise,
            // including failures.
            eprintln!(
                "{}",
                classified_read_stderr_line(
                    classification,
                    revalidated.as_os_str(),
                    revalidated.locality(),
                    bundle.evidence_lines.len(),
                )
            );
            let event_sequence = self.record_file_exercise(
                &request_id,
                &policy,
                decision,
                &revalidated,
                true,
                true,
                0,
                "walked_opened_identity_mismatch_before_read_v0",
                bundle,
                requested_limit,
            );
            return Ok(Evaluated::Failure(file_failure(
                error.variant(),
                policy.call_span,
                requested_limit,
                event_sequence,
            )));
        }

        // Step 5b: bind the classifier's OBSERVED backing-device identity
        // to the opened handle's device, BEFORE any payload read. This
        // runs on the live external-trust path (not just the dead proof
        // path): external trust covers missing observations, never
        // contradictions. A classifier that observed device 8:1 while the
        // opened handle decodes to 8:2 is refused here, with zero payload
        // bytes consumed.
        if let Err(error) = bind_observed_backing_evidence(
            revalidated.locality_evidence(),
            opened_identity,
            #[cfg(windows)]
            opened.opened_volume.as_ref(),
        ) {
            let bundle = self.classified_bundle(
                classification,
                &revalidated,
                walked_identity,
                Some(opened_identity),
                None,
                false,
                OpenProgress::COMPLETE,
            );
            // Exactly one classified evidence line per classified exercise,
            // including failures.
            eprintln!(
                "{}",
                classified_read_stderr_line(
                    classification,
                    revalidated.as_os_str(),
                    revalidated.locality(),
                    bundle.evidence_lines.len(),
                )
            );
            let event_sequence = self.record_file_exercise(
                &request_id,
                &policy,
                decision,
                &revalidated,
                true,
                true,
                0,
                "observed_backing_identity_mismatch_before_read_v0",
                bundle,
                requested_limit,
            );
            return Ok(Evaluated::Failure(file_failure(
                error.variant(),
                policy.call_span,
                requested_limit,
                event_sequence,
            )));
        }

        // Step 6 (proof path only): bind the classifier's storage evidence
        // to the opened handle's identity. Defined but unreachable in this
        // WO version (decision 0029 §14: no classifier emits `proved`); the
        // branch stays for the vocabulary.
        if classification == "proved"
            && let Err(error) =
                bind_proof_evidence(revalidated.locality_evidence(), opened_identity)
        {
            let bundle = self.classified_bundle(
                classification,
                &revalidated,
                walked_identity,
                Some(opened_identity),
                None,
                true,
                OpenProgress::COMPLETE,
            );
            // Exactly one classified evidence line per classified exercise,
            // including failures.
            eprintln!(
                "{}",
                classified_read_stderr_line(
                    classification,
                    revalidated.as_os_str(),
                    revalidated.locality(),
                    bundle.evidence_lines.len(),
                )
            );
            let event_sequence = self.record_file_exercise(
                &request_id,
                &policy,
                decision,
                &revalidated,
                true,
                true,
                0,
                "proof_evidence_identity_mismatch_before_read_v0",
                bundle,
                requested_limit,
            );
            return Ok(Evaluated::Failure(file_failure(
                error.variant(),
                policy.call_span,
                requested_limit,
                event_sequence,
            )));
        }

        // Step 7: the bounded read, on the bound handle.
        let text = match self.file_adapter.borrow_mut().read_opened(opened, limit) {
            Ok(text) => text,
            Err(error) => {
                let bundle = self.classified_bundle(
                    classification,
                    &revalidated,
                    walked_identity,
                    Some(opened_identity),
                    None,
                    true,
                    OpenProgress::COMPLETE,
                );
                // Exactly one classified evidence line per classified
                // exercise, including failures.
                eprintln!(
                    "{}",
                    classified_read_stderr_line(
                        classification,
                        revalidated.as_os_str(),
                        revalidated.locality(),
                        bundle.evidence_lines.len(),
                    )
                );
                let event_sequence = self.record_file_exercise(
                    &request_id,
                    &policy,
                    decision,
                    &revalidated,
                    true,
                    true,
                    0,
                    error.result_reason(),
                    bundle,
                    requested_limit,
                );
                return Ok(Evaluated::Failure(file_failure(
                    error.variant(),
                    policy.call_span,
                    requested_limit,
                    event_sequence,
                )));
            }
        };

        // Step 8: emit the bundle with the successfully bound identity,
        // plus exactly one human stderr line for the admitted read.
        let bundle = self.classified_bundle(
            classification,
            &revalidated,
            walked_identity,
            Some(opened_identity),
            None,
            true,
            OpenProgress::COMPLETE,
        );
        eprintln!(
            "{}",
            classified_read_stderr_line(
                classification,
                revalidated.as_os_str(),
                revalidated.locality(),
                bundle.evidence_lines.len(),
            )
        );
        self.record_file_exercise(
            &request_id,
            &policy,
            decision,
            &revalidated,
            true,
            true,
            text.len(),
            "exact_utf8_read_succeeded_v0",
            bundle,
            requested_limit,
        );
        Ok(Evaluated::Value(Value::Text(text)))
    }

    fn eval_text_split(
        &self,
        args: &str,
        env: &mut Env,
        statement_span: &Span,
        task_name: &str,
    ) -> Result<Evaluated, String> {
        let raw_args = crate::typed_failure::split_call_arguments(args);
        if raw_args.len() != 2 {
            return Err(format!(
                "text_split expects exactly 2 Text arguments, got {}",
                raw_args.len()
            ));
        }
        let mut values = Vec::with_capacity(2);
        for raw in &raw_args {
            match self.eval_expr(raw, env, statement_span, task_name)? {
                Evaluated::Value(value) => values.push(value),
                Evaluated::Failure(value) => return Ok(Evaluated::Failure(value)),
                Evaluated::ContractViolation => return Ok(Evaluated::ContractViolation),
            }
        }
        let [text, separator] = values.as_slice() else {
            unreachable!("text_split arity checked above");
        };
        let Value::Text(text) = text else {
            return Err("text_split expects a Text value to split".to_string());
        };
        let Value::Text(separator) = separator else {
            return Err("text_split expects a Text separator".to_string());
        };
        if separator.is_empty() {
            return Ok(Evaluated::Failure(text_split_failure(
                "SepEmpty",
                statement_span.clone(),
            )));
        }
        // Owned copies, not views: one string per piece plus the list.
        // Deliberate allocation (perf debt, see decision 0021) to avoid the
        // locked ownership relationships a `List Text` of views would need.
        let pieces = split_text_owned(text, separator)
            .into_iter()
            .map(Value::Text)
            .collect();
        Ok(Evaluated::Value(Value::List(pieces)))
    }

    // Decision 0028: infallible integer rendering. Base 10, `-` only for
    // negative Int, no leading zeros, ASCII digits, locale-independent.
    // Fail-closed on misuse: arity and value-type violations trap here even
    // though the checker rejects them first.
    fn eval_uint_to_text(
        &self,
        args: &str,
        env: &mut Env,
        statement_span: &Span,
        task_name: &str,
    ) -> Result<Evaluated, String> {
        let raw_args = crate::typed_failure::split_call_arguments(args);
        if raw_args.len() != 1 {
            return Err(format!(
                "uint_to_text expects exactly 1 UInt argument, got {}",
                raw_args.len()
            ));
        }
        let value = match self.eval_expr(raw_args[0], env, statement_span, task_name)? {
            Evaluated::Value(value) => value,
            Evaluated::Failure(value) => return Ok(Evaluated::Failure(value)),
            Evaluated::ContractViolation => return Ok(Evaluated::ContractViolation),
        };
        let Value::Int(n) = value else {
            return Err("uint_to_text expects a UInt value".to_string());
        };
        // Decision 0028 (rework): the checker's infallibility promise rests
        // on `UInt` never being negative. A negative reaching this builtin
        // (via the pre-existing runtime representation gap: integers are
        // `Value::Int` and negatives flow into `UInt` positions, ledger #22)
        // is an invariant violation, so trap like division by zero rather
        // than rendering a silent "-5" lie.
        if n < 0 {
            return Err(format!(
                "uint_to_text invariant violation: received negative value {n}, but UInt cannot be negative"
            ));
        }
        Ok(Evaluated::Value(Value::Text(n.to_string())))
    }

    fn eval_int_to_text(
        &self,
        args: &str,
        env: &mut Env,
        statement_span: &Span,
        task_name: &str,
    ) -> Result<Evaluated, String> {
        let raw_args = crate::typed_failure::split_call_arguments(args);
        if raw_args.len() != 1 {
            return Err(format!(
                "int_to_text expects exactly 1 Int argument, got {}",
                raw_args.len()
            ));
        }
        let value = match self.eval_expr(raw_args[0], env, statement_span, task_name)? {
            Evaluated::Value(value) => value,
            Evaluated::Failure(value) => return Ok(Evaluated::Failure(value)),
            Evaluated::ContractViolation => return Ok(Evaluated::ContractViolation),
        };
        let Value::Int(n) = value else {
            return Err("int_to_text expects an Int value".to_string());
        };
        // `i64::to_string` renders `i64::MIN` without negation overflow.
        Ok(Evaluated::Value(Value::Text(n.to_string())))
    }

    fn next_file_policy(
        &self,
        task_name: &str,
        statement_span: &Span,
    ) -> Result<FilePolicyFact, String> {
        let key = (task_name.to_string(), statement_span.line);
        let policies = self.file_policies.get(&key).ok_or_else(|| {
            format!(
                "{}: files_read_text has no checked source-policy fact",
                location(statement_span)
            )
        })?;
        let mut expected_route = self
            .active_app
            .borrow()
            .map(|app| vec![app.name.clone()])
            .unwrap_or_default();
        expected_route.extend(self.active_task_route.borrow().iter().cloned());
        let active_call_route = self.active_call_route.borrow().clone();
        let matching = policies
            .iter()
            .filter(|policy| {
                policy.source_route == expected_route
                    && policy.source_route_spans.len() == active_call_route.len() + 1
                    && same_span_identities(
                        &policy.source_route_spans[..active_call_route.len()],
                        &active_call_route,
                    )
                    && policy.source_route_spans.last().is_some_and(|span| {
                        same_source_file(&span.file, &statement_span.file)
                            && span.line == statement_span.line
                    })
            })
            .collect::<Vec<_>>();
        if matching.is_empty() {
            return Err(format!(
                "{}: files_read_text has no checked source-policy fact for route `{}`",
                location(statement_span),
                expected_route.join(" -> ")
            ));
        }
        let route_key = active_call_route
            .iter()
            .map(span_identity_key)
            .collect::<Vec<_>>()
            .join("->");
        let cursor_key = (
            task_name.to_string(),
            statement_span.line,
            format!("{}|{route_key}", expected_route.join("->")),
        );
        let mut cursors = self.file_call_cursors.borrow_mut();
        let cursor = cursors.entry(cursor_key).or_default();
        let policy = matching[*cursor % matching.len()].clone();
        *cursor += 1;
        Ok(policy.clone())
    }

    fn next_replay_policy(
        &self,
        task_name: &str,
        statement_span: &Span,
    ) -> Result<ReplayPolicyFact, String> {
        let key = (task_name.to_string(), statement_span.line);
        let policies = self.replay_policies.get(&key).ok_or_else(|| {
            format!(
                "{}: clock_replay_tick has no checked source-policy fact",
                location(statement_span)
            )
        })?;
        let mut expected_route = self
            .active_app
            .borrow()
            .map(|app| vec![app.name.clone()])
            .unwrap_or_default();
        expected_route.extend(self.active_task_route.borrow().iter().cloned());
        let active_call_route = self.active_call_route.borrow().clone();
        let matching = policies
            .iter()
            .filter(|policy| {
                policy.source_route == expected_route
                    && policy.source_route_spans.len() == active_call_route.len() + 1
                    && same_span_identities(
                        &policy.source_route_spans[..active_call_route.len()],
                        &active_call_route,
                    )
                    && policy.source_route_spans.last().is_some_and(|span| {
                        same_source_file(&span.file, &statement_span.file)
                            && span.line == statement_span.line
                    })
            })
            .collect::<Vec<_>>();
        if matching.is_empty() {
            return Err(format!(
                "{}: clock_replay_tick has no checked source-policy fact for route `{}`",
                location(statement_span),
                expected_route.join(" -> ")
            ));
        }
        let route_key = active_call_route
            .iter()
            .map(span_identity_key)
            .collect::<Vec<_>>()
            .join("->");
        let cursor_key = (
            task_name.to_string(),
            statement_span.line,
            format!("{}|{route_key}", expected_route.join("->")),
        );
        let mut cursors = self.replay_call_cursors.borrow_mut();
        let cursor = cursors.entry(cursor_key).or_default();
        let policy = matching[*cursor % matching.len()].clone();
        *cursor += 1;
        Ok(policy.clone())
    }

    fn next_output_policy(
        &self,
        task_name: &str,
        statement_span: &Span,
    ) -> Result<OutputPolicyFact, String> {
        let key = (task_name.to_string(), statement_span.line);
        let policies = self.output_policies.get(&key).ok_or_else(|| {
            format!(
                "{}: stdout_write has no checked source-policy fact",
                location(statement_span)
            )
        })?;
        let mut expected_route = self
            .active_app
            .borrow()
            .map(|app| vec![app.name.clone()])
            .unwrap_or_default();
        expected_route.extend(self.active_task_route.borrow().iter().cloned());
        let active_call_route = self.active_call_route.borrow().clone();
        let matching = policies
            .iter()
            .filter(|policy| {
                policy.source_route == expected_route
                    && policy.source_route_spans.len() == active_call_route.len() + 1
                    && same_span_identities(
                        &policy.source_route_spans[..active_call_route.len()],
                        &active_call_route,
                    )
                    && policy.source_route_spans.last().is_some_and(|span| {
                        same_source_file(&span.file, &statement_span.file)
                            && span.line == statement_span.line
                    })
            })
            .collect::<Vec<_>>();
        if matching.is_empty() {
            return Err(format!(
                "{}: stdout_write has no checked source-policy fact for route `{}`",
                location(statement_span),
                expected_route.join(" -> ")
            ));
        }
        let route_key = active_call_route
            .iter()
            .map(span_identity_key)
            .collect::<Vec<_>>()
            .join("->");
        let cursor_key = (
            task_name.to_string(),
            statement_span.line,
            format!("{}|{route_key}", expected_route.join("->")),
        );
        let mut cursors = self.output_call_cursors.borrow_mut();
        let cursor = cursors.entry(cursor_key).or_default();
        let policy = matching[*cursor % matching.len()].clone();
        *cursor += 1;
        Ok(policy.clone())
    }

    fn next_output_route_call_span(
        &self,
        caller: &str,
        callee: &str,
        statement_span: &Span,
    ) -> Option<Span> {
        let mut expected_prefix = (*self.active_app.borrow())
            .map(|app| vec![app.name.clone()])
            .unwrap_or_default();
        expected_prefix.extend(self.active_task_route.borrow().iter().cloned());
        expected_prefix.push(callee.to_string());
        let active_call_route = self.active_call_route.borrow().clone();
        let call_index = active_call_route.len();
        let mut candidates = self
            .output_policies
            .values()
            .flatten()
            .filter(|policy| {
                policy.source_route.starts_with(&expected_prefix)
                    && policy.source_route_spans.len() > call_index
                    && same_span_identities(
                        &policy.source_route_spans[..call_index],
                        &active_call_route,
                    )
                    && same_source_file(
                        &policy.source_route_spans[call_index].file,
                        &statement_span.file,
                    )
                    && policy.source_route_spans[call_index].line == statement_span.line
            })
            .map(|policy| policy.source_route_spans[call_index].clone())
            .collect::<Vec<_>>();
        candidates.extend(
            self.replay_policies
                .values()
                .flatten()
                .filter(|policy| {
                    policy.source_route.starts_with(&expected_prefix)
                        && policy.source_route_spans.len() > call_index
                        && same_span_identities(
                            &policy.source_route_spans[..call_index],
                            &active_call_route,
                        )
                        && same_source_file(
                            &policy.source_route_spans[call_index].file,
                            &statement_span.file,
                        )
                        && policy.source_route_spans[call_index].line == statement_span.line
                })
                .map(|policy| policy.source_route_spans[call_index].clone()),
        );
        candidates.extend(
            self.file_policies
                .values()
                .flatten()
                .filter(|policy| {
                    policy.source_route.starts_with(&expected_prefix)
                        && policy.source_route_spans.len() > call_index
                        && same_span_identities(
                            &policy.source_route_spans[..call_index],
                            &active_call_route,
                        )
                        && same_source_file(
                            &policy.source_route_spans[call_index].file,
                            &statement_span.file,
                        )
                        && policy.source_route_spans[call_index].line == statement_span.line
                })
                .map(|policy| policy.source_route_spans[call_index].clone()),
        );
        candidates.sort_by_key(span_identity_key);
        candidates.dedup_by(|left, right| same_span_identity(left, right));
        if candidates.is_empty() {
            return None;
        }
        let route_key = active_call_route
            .iter()
            .map(span_identity_key)
            .collect::<Vec<_>>()
            .join("->");
        let key = (
            caller.to_string(),
            statement_span.line,
            callee.to_string(),
            route_key,
        );
        let mut cursors = self.output_task_call_cursors.borrow_mut();
        let cursor = cursors.entry(key).or_default();
        let span = candidates[*cursor % candidates.len()].clone();
        *cursor += 1;
        Some(span)
    }

    fn record_output_decision(
        &self,
        policy: &OutputPolicyFact,
        decision: GrantDecision,
        byte_count: usize,
    ) -> String {
        let mut events = self.authority_events.borrow_mut();
        let ordinal = events
            .iter()
            .filter(|event| event.event_kind == "operator_decision")
            .count()
            + 1;
        let request_id = format!("{}:request-{ordinal}", policy.policy_id);
        let event_sequence = events.len() + 1;
        events.push(output_audit_event(
            format!("{request_id}:decision"),
            event_sequence,
            request_id.clone(),
            policy,
            "operator_decision",
            decision,
            self.grant_policy.allows_stdout_write(),
            self.grant_policy.denies_stdout_write(),
            false,
            byte_count,
            "decision_recorded_v0",
        ));
        request_id
    }

    #[allow(clippy::too_many_arguments)]
    fn record_output_exercise(
        &self,
        request_id: &str,
        policy: &OutputPolicyFact,
        decision: GrantDecision,
        adapter_called: bool,
        byte_count: usize,
        result: &'static str,
    ) {
        let mut events = self.authority_events.borrow_mut();
        let event_sequence = events.len() + 1;
        events.push(output_audit_event(
            format!("{request_id}:exercise"),
            event_sequence,
            request_id.to_string(),
            policy,
            "operation_exercise",
            decision,
            self.grant_policy.allows_stdout_write(),
            self.grant_policy.denies_stdout_write(),
            adapter_called,
            byte_count,
            result,
        ));
    }

    fn record_replay_decision(
        &self,
        policy: &ReplayPolicyFact,
        decision: GrantDecision,
        replay_index: usize,
    ) -> String {
        let mut events = self.authority_events.borrow_mut();
        let ordinal = events
            .iter()
            .filter(|event| {
                event.event_kind == "operator_decision" && event.capability_id == "clock.replay"
            })
            .count()
            + 1;
        let request_id = format!("{}:request-{ordinal}", policy.policy_id);
        let event_sequence = events.len() + 1;
        events.push(replay_audit_event(
            format!("{request_id}:decision"),
            event_sequence,
            request_id.clone(),
            policy,
            "operator_decision",
            decision,
            self.grant_policy.allows_clock_replay(),
            self.grant_policy.denies_clock_replay(),
            false,
            replay_index,
            None,
            "decision_recorded_v0",
        ));
        request_id
    }

    #[allow(clippy::too_many_arguments)]
    fn record_replay_exercise(
        &self,
        request_id: &str,
        policy: &ReplayPolicyFact,
        decision: GrantDecision,
        adapter_called: bool,
        replay_index: usize,
        replay_tick: Option<i64>,
        result: &'static str,
    ) {
        let mut events = self.authority_events.borrow_mut();
        let event_sequence = events.len() + 1;
        events.push(replay_audit_event(
            format!("{request_id}:exercise"),
            event_sequence,
            request_id.to_string(),
            policy,
            "operation_exercise",
            decision,
            self.grant_policy.allows_clock_replay(),
            self.grant_policy.denies_clock_replay(),
            adapter_called,
            replay_index,
            replay_tick,
            result,
        ));
    }

    fn record_file_decision(
        &self,
        policy: &FilePolicyFact,
        decision: GrantDecision,
        path: &ValidatedNativePath,
        native_path_matched: bool,
        locality: LocalityBundle,
    ) -> String {
        let mut events = self.authority_events.borrow_mut();
        let ordinal = events
            .iter()
            .filter(|event| {
                event.event_kind == "operator_decision" && event.capability_id == "files.read"
            })
            .count()
            + 1;
        let request_id = format!("{}:request-{ordinal}", policy.policy_id);
        let event_sequence = events.len() + 1;
        events.push(file_audit_event(
            format!("{request_id}:decision"),
            event_sequence,
            request_id.clone(),
            policy,
            "operator_decision",
            decision,
            self.grant_policy.allows_files_read(),
            self.grant_policy.denies_files_read(),
            false,
            0,
            path.as_os_str().to_os_string(),
            native_path_matched,
            path.locality(),
            "decision_recorded_v0",
            locality,
            None,
        ));
        request_id
    }

    #[allow(clippy::too_many_arguments)]
    fn record_file_exercise(
        &self,
        request_id: &str,
        policy: &FilePolicyFact,
        decision: GrantDecision,
        path: &ValidatedNativePath,
        native_path_matched: bool,
        adapter_called: bool,
        byte_count: usize,
        result: &'static str,
        locality: LocalityBundle,
        requested_byte_limit: Option<i64>,
    ) -> usize {
        let mut events = self.authority_events.borrow_mut();
        let event_sequence = events.len() + 1;
        events.push(file_audit_event(
            format!("{request_id}:exercise"),
            event_sequence,
            request_id.to_string(),
            policy,
            "operation_exercise",
            decision,
            self.grant_policy.allows_files_read(),
            self.grant_policy.denies_files_read(),
            adapter_called,
            byte_count,
            path.as_os_str().to_os_string(),
            native_path_matched,
            path.locality(),
            result,
            locality,
            requested_byte_limit,
        ));
        event_sequence
    }

    /// Base locality bundle for a classified exercise: attestation/allow
    /// paths and the classifier reason come from the live policy and the
    /// revalidated path; the caller fills `evidence_lines` and
    /// `bound_identity` once they are known.
    fn locality_bundle_base(
        &self,
        classification: &'static str,
        revalidated: &ValidatedNativePath,
    ) -> LocalityBundle {
        LocalityBundle {
            classification: Some(classification),
            evidence_lines: Vec::new(),
            trust_attested: self.grant_policy.trust_locality_attested(),
            attested_path: self
                .grant_policy
                .trust_locality_grant()
                .map(|path| path.as_os_str().to_os_string()),
            allowed_path: self
                .grant_policy
                .files_read_grant()
                .map(|path| path.as_os_str().to_os_string()),
            // The classifier's exact `Unproven` reason, verbatim and
            // unnormalized; the legacy locality status only as fallback when
            // the classifier reported no `Unproven` reason (e.g. platforms
            // without stored evidence, or the defined-but-unreachable proof
            // path).
            classifier_reason: Some(
                revalidated
                    .classifier_unproven_reason()
                    .unwrap_or_else(|| revalidated.locality()),
            ),
            bound_identity: None,
        }
    }

    /// Trust evidence bundle: attestation / allow / classifier /
    /// bound-identity lines, the classifier's observed facts, and the P1–P4
    /// observation/enforcement outcomes. Never any proof claim: each P-line
    /// reports what was observed or enforced, qualified as unproven. The
    /// classifier line carries the classifier's exact `Unproven` reason
    /// verbatim — no normalization, no substitution. Observed facts are
    /// observations only, never admission.
    ///
    /// `bound` is the successfully bound identity: `Some` only when the
    /// walked-to-opened bind succeeded — never the merely-opened identity.
    /// `p2_line` is the P2 bind verdict. `progress` is the explicit open
    /// progress carried by the adapter result: P3/P4 report only
    /// established progress, never infer it from a returned identity.
    fn trust_evidence_lines(
        &self,
        revalidated: &ValidatedNativePath,
        bound: Option<FileObjectIdentity>,
        p2_line: String,
        progress: OpenProgress,
    ) -> Vec<String> {
        let attested = self
            .grant_policy
            .trust_locality_grant()
            .map(|path| path.as_os_str().to_string_lossy().into_owned())
            .unwrap_or_else(|| "<none>".to_string());
        let allowed = self
            .grant_policy
            .files_read_grant()
            .map(|path| path.as_os_str().to_string_lossy().into_owned())
            .unwrap_or_else(|| "<none>".to_string());
        let classifier_reason = revalidated
            .classifier_unproven_reason()
            .unwrap_or_else(|| revalidated.locality());
        let mut lines = vec![
            format!("attestation: operator attested files.read={attested}"),
            format!("allow: matching files.read={allowed}"),
            format!("classifier: {classifier_reason} (proof unavailable)"),
        ];
        // The classifier's observed facts, verbatim: observations only,
        // never admission. Distinguishes what was seen from what was proven.
        lines.extend(classifier_observed_facts(revalidated));
        // P1–P4 as observation/enforcement outcomes, never proof claims.
        // P1 is the classifier's verdict (unproven on the trust path); P2
        // is the walked-to-opened bind verdict; P3/P4 report exactly the
        // progress the adapter established: a late failure (walk done,
        // open done, check done, identity unavailable) reports completed
        // checks, never "did not run".
        lines.push(format!(
            "P1: observed classifier verdict: unproven ({classifier_reason}); proof unavailable"
        ));
        lines.push(p2_line);
        if progress.walk_completed {
            lines.push(
                "P3: enforced component walk: symlink_metadata per component, no links followed"
                    .to_string(),
            );
        } else {
            lines.push("P3: component walk did not complete".to_string());
        }
        if progress.ordinary_file_check_ran {
            lines.push("P4: enforced ordinary-file check on opened handle".to_string());
        } else {
            lines.push("P4: ordinary-file check did not run".to_string());
        }
        // The bound identity is the successfully bound one, or explicitly
        // unavailable: the text evidence can never render an opened-but-
        // unbound identity as "bound".
        lines.push(match bound {
            Some(identity) => format!("bound identity: {}", identity.render()),
            None => "bound identity: unavailable (bind did not succeed)".to_string(),
        });
        lines
    }

    /// Compose the audit bundle for a classified exercise.
    ///
    /// - `opened`: `Some` once `open_checked` succeeded; `None` when the
    ///   open itself failed.
    /// - `p2_override`: the P2 line when the bind did not reach its normal
    ///   verdict (open failure, walked-bind failure, late identity
    ///   failure); `None` derives the bound P2 line from
    ///   `walked`/`opened` — or, when the open itself failed before
    ///   reaching the identity stage, reports `P2: open failed before
    ///   identity bind`. Late failures (open succeeded, identity
    ///   unavailable) must pass an explicit override: the default line
    ///   would falsely claim the open failed.
    /// - `bind_succeeded`: whether the walked-to-opened bind succeeded.
    ///   The bound identity — structured `bound_identity` and the text
    ///   evidence's "bound identity" line — is set from one shared `bound`
    ///   value, so the two can never disagree: an opened-but-unbound
    ///   identity is not a bound identity.
    /// - `open_progress`: the explicit progress the adapter established.
    ///   P3/P4 report exactly this — never inferred from `opened`.
    #[allow(clippy::too_many_arguments)]
    fn classified_bundle(
        &self,
        classification: &'static str,
        revalidated: &ValidatedNativePath,
        walked: Option<FileObjectIdentity>,
        opened: Option<FileObjectIdentity>,
        p2_override: Option<String>,
        bind_succeeded: bool,
        open_progress: OpenProgress,
    ) -> LocalityBundle {
        let mut bundle = self.locality_bundle_base(classification, revalidated);
        let bound = if bind_succeeded { opened } else { None };
        bundle.bound_identity = bound.map(|identity| identity.render());
        let p2 = match (p2_override, opened) {
            (Some(line), _) => line,
            (None, Some(opened)) => p2_bound_line(walked, opened),
            (None, None) => "P2: open failed before identity bind".to_string(),
        };
        bundle.evidence_lines = match classification {
            "proved" => proof_evidence_lines(revalidated, p2.clone()),
            _ => self.trust_evidence_lines(revalidated, bound, p2, open_progress),
        };
        bundle
    }

    fn eval_list_append(
        &self,
        args: &str,
        env: &mut Env,
        span: &Span,
        task_name: &str,
    ) -> Result<Evaluated, String> {
        let raw_args = crate::typed_failure::split_call_arguments(args);
        if raw_args.len() != 2 {
            return Err(format!(
                "list_append expects 2 argument(s), got {}",
                raw_args.len()
            ));
        }
        let list_place = strip_keyword(raw_args[0].trim(), "change")
            .ok_or_else(|| "list_append first argument must be `change list`".to_string())?;
        let root = place_root(list_place);
        if let Some(loop_span) = self.active_iteration_for(&root) {
            return Err(self.iteration_mutation_trap(task_name, &root, span, &loop_span));
        }
        self.ensure_can_set(env, list_place, &root, span, task_name)?;
        let item = match self.eval_expr(raw_args[1], env, span, task_name)? {
            Evaluated::Value(value) => value,
            Evaluated::Failure(value) => return Ok(Evaluated::Failure(value)),
            Evaluated::ContractViolation => return Ok(Evaluated::ContractViolation),
        };
        let Some(binding) = env.get_mut(&root) else {
            return Err(format!("cannot append to unknown list `{root}`"));
        };
        if let Some(ListReplaceElement::List(element)) =
            binding.list_replace_checked_type.as_deref()
            && !list_replace_representation_matches(&item, element, true)
        {
            return Err(format!(
                "{}: append would invalidate the checked element type of `{root}`",
                location(span)
            ));
        }
        let Value::List(values) = &mut binding.value else {
            return Err(format!("`{root}` is not a list"));
        };
        values.push(item);
        binding.moved_at = None;
        binding.moved_by = None;
        invalidate_element_views_for_growth(env, &root, span);
        Ok(Evaluated::Value(Value::Unit))
    }

    fn certify_index_binding(&self, binding: &mut RuntimeBinding, name: &str, span: &Span) {
        if !self.index_execution.get() {
            return;
        }
        let admission = self.index_admission.borrow();
        if !admission.bindings.is_empty()
            && let Some(definition) =
                admission
                    .bindings
                    .get(&(span.file.replace('\\', "/"), span.line, name.to_string()))
        {
            binding.definition_id = Some(definition.clone());
        }
    }

    fn eval_text_row_index(
        &self,
        op: crate::resolve::TextRowIndexOp,
        text: &str,
        args: &str,
        env: &mut Env,
        span: &Span,
    ) -> Result<Evaluated, String> {
        use crate::resolve::TextRowIndexOp;
        use ownership_check::{IndexBinding, IndexOperand, IndexOperation};
        let unavailable = || {
            format!(
                "{}: checked TextRowIndex occurrence or operand is unavailable",
                location(span)
            )
        };
        let (start, len) = self.index_text_origin.get().ok_or_else(unavailable)?;
        let offset = (text.as_ptr() as usize)
            .checked_sub(start)
            .filter(|offset| offset.saturating_add(text.len()) <= len)
            .ok_or_else(unavailable)?;
        let tasks = self.active_task_definition_ids.borrow();
        let owner = tasks.last().ok_or_else(unavailable)?;
        let admission = self.index_admission.borrow();
        let operation = admission
            .operations
            .get(&(
                owner.clone(),
                span.file.replace('\\', "/"),
                span.line,
                span.column + offset,
            ))
            .ok_or_else(unavailable)?;
        let values = typed_failure::split_call_arguments(args);
        if values.len() != op.parameter_types().len()
            || typed_failure::has_stray_empty_argument(args)
        {
            return Err(unavailable());
        }
        let checked = |binding: &IndexBinding, source: &str, owned: bool| {
            env.get(&binding.name)
                .filter(|live| {
                    source == binding.name
                        && live.definition_id.as_ref() == Some(&binding.definition)
                        && live.moved_at.is_none()
                        && live.writable_alias_source.is_none()
                        && live.view.is_none()
                        && live.list_replace_borrow.is_none()
                        && (!owned
                            || (live.writable && live.permission == RuntimePermission::Local))
                })
                .ok_or_else(unavailable)
        };
        let key = match operation {
            IndexOperation::Insert(_, key, _) | IndexOperation::Lookup(_, key, _) => {
                Some(match key {
                    IndexOperand::Text(value) => value.as_str(),
                    IndexOperand::Binding(binding) => {
                        let source = values.get(1).ok_or_else(unavailable)?;
                        match &checked(binding, source, false)?.value {
                            Value::Text(value) => value.as_str(),
                            _ => return Err(unavailable()),
                        }
                    }
                    IndexOperand::UInt(_) => return Err(unavailable()),
                })
            }
            IndexOperation::New(_) => None,
        };
        let checked_index = |index, source: &str, permission: &str| {
            let place = strip_keyword(source, permission).ok_or_else(unavailable)?;
            match &checked(index, place, true)?.value {
                Value::TextRowIndex(table) => Ok(table.as_ref()),
                _ => Err(unavailable()),
            }
        };
        let value = match (op, operation, values.as_slice()) {
            (TextRowIndexOp::New, IndexOperation::New(_), []) => {
                Value::TextRowIndex(Rc::new(RefCell::new(std::collections::HashMap::new())))
            }
            (
                TextRowIndexOp::Insert,
                IndexOperation::Insert(index, _, position),
                [first, _, third],
            ) => {
                let table = checked_index(index, first, "change")?;
                let key = key.ok_or_else(unavailable)?;
                let row = match position {
                    IndexOperand::UInt(row) => *row,
                    IndexOperand::Binding(binding) => match checked(binding, third, false)?.value {
                        Value::Int(row) => row,
                        _ => return Err(unavailable()),
                    },
                    IndexOperand::Text(_) => return Err(unavailable()),
                };
                if row < 0 {
                    return Err(unavailable());
                }
                let mut table = table.borrow_mut();
                let inserted = !table.contains_key(key);
                if inserted {
                    table.insert(key.to_owned(), row);
                }
                Value::Bool(inserted)
            }
            (
                TextRowIndexOp::Lookup,
                IndexOperation::Lookup(index, _, output),
                [first, _, third],
            ) => {
                let row = {
                    let table = checked_index(index, first, "borrow")?;
                    let key = key.ok_or_else(unavailable)?;
                    let place = strip_keyword(third, "change").ok_or_else(unavailable)?;
                    if !matches!(checked(output, place, true)?.value, Value::Int(row) if row >= 0) {
                        return Err(unavailable());
                    }
                    table.borrow().get(key).copied()
                };
                if let Some(row) = row {
                    if row < 0 {
                        return Err(unavailable());
                    }
                    env.get_mut(&output.name).ok_or_else(unavailable)?.value = Value::Int(row);
                }
                Value::Bool(row.is_some())
            }
            _ => return Err(unavailable()),
        };
        Ok(Evaluated::Value(value))
    }

    fn eval_list_replace(
        &self,
        args: &str,
        env: &mut Env,
        span: &Span,
        task_name: &str,
    ) -> Result<Evaluated, String> {
        let failure = |message: &str| format!("{}: list_replace: {message}", location(span));
        let arguments = typed_failure::split_call_arguments(args);
        let [rows, index, incoming] = arguments.as_slice() else {
            return Err(failure("expected three arguments"));
        };
        let direct = |argument: &str| {
            strip_keyword(argument.trim(), "change")
                .filter(|binding| element_place::is_value_ident(binding))
                .map(str::to_string)
        };
        let rows =
            direct(rows).ok_or_else(|| failure("expected a direct `change` list binding"))?;
        let incoming = direct(incoming)
            .ok_or_else(|| failure("expected a direct `change` incoming binding"))?;
        if rows == incoming || typed_failure::has_stray_empty_argument(args) {
            return Err(failure(
                "checked ownership admission is unavailable for these operands",
            ));
        }
        let index = index.trim();
        let typed_index = if element_place::is_value_ident(index) {
            ListReplaceIndex::Binding(index.to_string())
        } else if index.bytes().all(|byte| byte.is_ascii_digit()) {
            ListReplaceIndex::Literal(
                index
                    .parse::<i64>()
                    .map_err(|_| failure("the literal exceeds the interpreter UInt range"))?,
            )
        } else {
            return Err(failure("expected a UInt literal or a direct UInt binding"));
        };
        let site = self
            .list_replace
            .iter()
            .find(|site| {
                site.span.line == span.line
                    && same_source_file(&site.span.file, &span.file)
                    && site.rows == rows
                    && site.incoming == incoming
                    && site.index == typed_index
            })
            .ok_or_else(|| {
                failure("checked ownership and types are unavailable for these operands")
            })?;
        let expired = self
            .list_replace_ownership
            .expired_borrows(site)
            .ok_or_else(|| {
                failure("checked borrow lifetimes are unavailable for these operands")
            })?;

        let check_binding = |name: &str, consumes: bool| {
            self.ensure_can_set(env, name, name, span, task_name)?;
            let binding = &env[name];
            if binding.linear
                || binding.view.is_some()
                || binding.writable_alias_source.is_some()
                || !(binding.permission == RuntimePermission::Local
                    || consumes && binding.permission == RuntimePermission::Consume)
            {
                return Err(failure("both operands must be ordinary owned bindings"));
            }
            if let Some(id) = &binding.storage_identity {
                if self.active_iterations.borrow().iter().any(|iteration| {
                    iteration
                        .binding
                        .as_ref()
                        .is_some_and(|root| Rc::ptr_eq(root, id))
                }) {
                    return Err(failure("an operand is being iterated"));
                }
                if env
                    .values()
                    .filter_map(|value| value.list_replace_borrow.as_ref())
                    .any(|borrow| {
                        Rc::ptr_eq(&borrow.root, id)
                            && !expired.iter().any(|at| same_span_identity(at, &borrow.at))
                    })
                {
                    return Err(failure("an operand has a live view or alias"));
                }
            }
            Ok(binding)
        };
        let rows_binding = check_binding(&rows, true)?;
        let incoming_binding = check_binding(&incoming, false)?;
        let Value::List(values) = &rows_binding.value else {
            return Err(failure("the checked list binding does not contain a list"));
        };
        if !matches!(rows_binding.list_replace_checked_type.as_deref(),
            Some(ListReplaceElement::List(element)) if element.as_ref() == &site.element)
            || incoming_binding.list_replace_checked_type.as_deref() != Some(&site.element)
        {
            return Err(failure(
                "the operands do not carry their checked binding representations",
            ));
        }
        if !list_replace_representation_matches(&incoming_binding.value, &site.element, false) {
            return Err(failure(
                "incoming value does not have the checked element representation",
            ));
        }
        let index = if let ListReplaceIndex::Binding(_) = typed_index {
            let Some(binding) = env.get(index) else {
                return Err(failure("the checked index binding is missing"));
            };
            if binding.moved_at.is_some()
                || binding.writable_alias_source.is_some()
                || binding
                    .view
                    .as_ref()
                    .is_some_and(|view| view.invalidated_by.is_some())
            {
                return Err(failure("the checked index binding cannot be read"));
            }
            let Value::Int(value) = binding.value else {
                return Err(failure("the checked index binding is not UInt"));
            };
            value
        } else {
            let ListReplaceIndex::Literal(value) = typed_index else {
                unreachable!()
            };
            value
        };
        if index < 0 {
            return Err(failure("the checked UInt index is negative"));
        }
        let Some(offset) = usize::try_from(index)
            .ok()
            .filter(|offset| *offset < values.len())
        else {
            return Ok(Evaluated::Value(Value::Bool(false)));
        };
        if !list_replace_representation_matches(&values[offset], &site.element, false) {
            return Err(failure(
                "selected value does not have the checked element representation",
            ));
        }

        // Everything that can refuse runs above. Move the incoming value
        // out temporarily, exchange the checked slot, and restore the
        // displaced value without evaluating or copying either operand.
        let incoming_value =
            std::mem::replace(&mut env.get_mut(&incoming).unwrap().value, Value::Unit);
        let Value::List(values) = &mut env.get_mut(&rows).unwrap().value else {
            unreachable!()
        };
        let displaced = std::mem::replace(&mut values[offset], incoming_value);
        env.get_mut(&incoming).unwrap().value = displaced;
        Ok(Evaluated::Value(Value::Bool(true)))
    }

    fn eval_slice_until(
        &self,
        args: &str,
        env: &mut Env,
        span: &Span,
        task_name: &str,
    ) -> Result<Evaluated, String> {
        let raw_args = crate::typed_failure::split_call_arguments(args);
        if raw_args.len() != 2 {
            return Err(format!(
                "slice_until expects 2 argument(s), got {}",
                raw_args.len()
            ));
        }
        let source_expr = strip_borrow_or_change_argument(raw_args[0]).unwrap_or(raw_args[0]);
        let separator_expr = strip_borrow_or_change_argument(raw_args[1]).unwrap_or(raw_args[1]);
        let source = match self.eval_expr(source_expr, env, span, task_name)? {
            Evaluated::Value(value) => as_text(&value)?.to_string(),
            Evaluated::Failure(value) => return Ok(Evaluated::Failure(value)),
            Evaluated::ContractViolation => return Ok(Evaluated::ContractViolation),
        };
        let separator = match self.eval_expr(separator_expr, env, span, task_name)? {
            Evaluated::Value(value) => as_text(&value)?.to_string(),
            Evaluated::Failure(value) => return Ok(Evaluated::Failure(value)),
            Evaluated::ContractViolation => return Ok(Evaluated::ContractViolation),
        };
        let prefix = if separator.is_empty() {
            ""
        } else {
            source
                .split_once(separator.as_str())
                .map_or(source.as_str(), |(head, _tail)| head)
        };
        Ok(Evaluated::Value(Value::Text(prefix.to_string())))
    }

    fn eval_list_len(
        &self,
        args: &str,
        env: &mut Env,
        span: &Span,
        task_name: &str,
    ) -> Result<Evaluated, String> {
        let raw_args = crate::typed_failure::split_call_arguments(args);
        if raw_args.len() != 1 {
            return Err(format!(
                "list_len expects 1 argument(s), got {}",
                raw_args.len()
            ));
        }
        let list_expr = strip_borrow_or_change_argument(raw_args[0]).unwrap_or(raw_args[0]);
        let value = match self.eval_expr(list_expr, env, span, task_name)? {
            Evaluated::Value(value) => value,
            Evaluated::Failure(value) => return Ok(Evaluated::Failure(value)),
            Evaluated::ContractViolation => return Ok(Evaluated::ContractViolation),
        };
        let Value::List(values) = value else {
            return Err(format!("list_len expects a list, got {list_expr}"));
        };
        Ok(Evaluated::Value(Value::Int(values.len() as i64)))
    }

    fn push_active_iteration(
        &self,
        root: Option<String>,
        derived: Option<&str>,
        span: Span,
        env: &mut Env,
    ) {
        let binding = if !self.list_replace.is_empty() {
            derived
                .or(root.as_deref())
                .and_then(|name| Self::replace_storage_identity(env, name))
        } else {
            None
        };
        self.active_iterations.borrow_mut().push(ActiveIteration {
            root,
            span,
            binding,
        });
    }

    fn replace_storage_identity(env: &mut Env, name: &str) -> Option<Rc<()>> {
        let binding = env.get_mut(name)?;
        if let Some(borrow) = &binding.list_replace_borrow {
            return Some(borrow.root.clone());
        }
        Some(
            binding
                .storage_identity
                .get_or_insert_with(|| Rc::new(()))
                .clone(),
        )
    }

    fn certify_replacement_binding(
        &self,
        binding: &mut RuntimeBinding,
        name: &str,
        span: &Span,
    ) -> Result<(), String> {
        let expected = self.list_replace.iter().find_map(|site| {
            let [rows, incoming] = self.list_replace_ownership.binding_sites(site)?;
            let matches = |(definition, candidate): (&Span, &str)| {
                candidate == name
                    && definition.line == span.line
                    && same_source_file(&definition.file, &span.file)
            };
            if matches(rows) {
                return Some(ListReplaceElement::List(Box::new(site.element.clone())));
            }
            matches(incoming).then(|| site.element.clone())
        });
        if let Some(expected) = expected {
            if !list_replace_representation_matches(&binding.value, &expected, true) {
                return Err(format!(
                    "{}: binding `{name}` does not have its checked list_replace representation",
                    location(span)
                ));
            }
            binding.list_replace_checked_type = Some(Rc::new(expected));
        }
        Ok(())
    }

    fn pop_active_iteration(&self) {
        self.active_iterations.borrow_mut().pop();
    }

    fn active_iteration_for(&self, root: &str) -> Option<Span> {
        self.active_iterations
            .borrow()
            .iter()
            .rev()
            .find(|iteration| iteration.root.as_deref() == Some(root))
            .map(|iteration| iteration.span.clone())
    }

    fn read_value(
        &self,
        env: &Env,
        name: &str,
        span: &Span,
        task_name: &str,
    ) -> Result<Value, String> {
        let root = place_root(name);
        let Some(binding) = env.get(&root) else {
            return Err(format!("unknown expression `{name}`"));
        };
        if let Some(move_span) = &binding.moved_at {
            return Err(use_after_move_invariant(task_name, &root, span, move_span));
        }
        if let Some(view) = &binding.view
            && let Some(invalidation) = &view.invalidated_by
        {
            return Err(self.stale_view_trap(task_name, &root, view, span, invalidation));
        }
        if let Some(source_place) = binding.writable_alias_source.clone() {
            return self.read_direct_field_value(env, &source_place, span, task_name);
        }
        Ok(binding.value.clone())
    }

    fn binding_by_definition_id<'env>(
        &self,
        env: &'env Env,
        definition_id: &str,
    ) -> Option<&'env RuntimeBinding> {
        env.values()
            .find(|binding| binding.definition_id.as_deref() == Some(definition_id))
    }

    fn read_value_by_definition_id(
        &self,
        env: &Env,
        definition_id: &str,
        span: &Span,
        task_name: &str,
    ) -> Result<Value, String> {
        let (name, _binding) = env
            .iter()
            .find(|(_name, binding)| binding.definition_id.as_deref() == Some(definition_id))
            .ok_or_else(|| "checked runtime binding definition is unavailable".to_string())?;
        self.read_value(env, name, span, task_name)
    }

    fn read_direct_field_value(
        &self,
        env: &Env,
        place: &str,
        span: &Span,
        task_name: &str,
    ) -> Result<Value, String> {
        let Some((root, field)) = field_place::split_field_place(place) else {
            return Err(format!("unsupported writable alias source `{place}`"));
        };
        let value = self.read_value(env, root, span, task_name)?;
        let Value::Record(fields) = value else {
            return Err(format!("`{root}` is not a record"));
        };
        fields
            .get(field)
            .cloned()
            .ok_or_else(|| format!("record `{root}` has no field `{field}`"))
    }

    fn resolve_writable_alias_place(&self, env: &Env, place: &str) -> Result<String, String> {
        let root = place_root(place);
        let Some(binding) = env.get(&root) else {
            return Ok(place.to_string());
        };
        let Some(source_place) = &binding.writable_alias_source else {
            return Ok(place.to_string());
        };
        if place != root {
            return Err(format!(
                "writable alias `{root}` supports only direct local reads and writes"
            ));
        }
        Ok(source_place.clone())
    }

    fn read_consume_value(
        &self,
        env: &Env,
        name: &str,
        span: &Span,
        task_name: &str,
    ) -> Result<Value, String> {
        let root = place_root(name);
        let Some(binding) = env.get(&root) else {
            return Err(format!("unknown expression `{name}`"));
        };
        if let Some(move_span) = &binding.moved_at {
            if binding.linear {
                return Err(self.linear_double_consume_trap(
                    task_name,
                    &root,
                    span,
                    move_span,
                    binding.moved_by.as_deref().unwrap_or("consume"),
                ));
            }
            return Err(use_after_move_invariant(task_name, &root, span, move_span));
        }
        Ok(binding.value.clone())
    }

    fn ensure_can_set(
        &self,
        env: &Env,
        place: &str,
        root: &str,
        span: &Span,
        task_name: &str,
    ) -> Result<(), String> {
        let Some(binding) = env.get(root) else {
            return Err(format!("cannot set unknown place `{root}`"));
        };
        if let Some(move_span) = &binding.moved_at {
            return Err(use_after_move_invariant(task_name, root, span, move_span));
        }
        if binding.permission == RuntimePermission::Borrow {
            return Err(self.borrow_mutation_trap(task_name, place, root, span));
        }
        if !binding.writable {
            return Err(format!("cannot set immutable place `{root}`"));
        }
        Ok(())
    }

    fn write_place(&self, env: &mut Env, place: &str, value: Value) -> Result<(), String> {
        let root = place_root(place);
        let Some(binding) = env.get_mut(&root) else {
            return Err(format!("cannot set unknown place `{place}`"));
        };
        if let Some(expected) = binding.list_replace_checked_type.as_deref() {
            let expected = if let Some((_, name)) = field_place::split_field_place(place) {
                let ListReplaceElement::Record(fields) = expected else {
                    return Err(format!("`{root}` has no checked record representation"));
                };
                fields
                    .iter()
                    .find(|(field, _)| field == name)
                    .map(|(_, field)| field)
                    .ok_or_else(|| format!("`{place}` has no checked field representation"))?
            } else {
                expected
            };
            if !list_replace_representation_matches(&value, expected, true) {
                return Err(format!(
                    "write to `{place}` would invalidate its checked list_replace representation"
                ));
            }
        }
        if let Some((_root, field)) = field_place::split_field_place(place) {
            let Value::Record(fields) = &mut binding.value else {
                return Err(format!("`{root}` is not a record"));
            };
            if !fields.contains_key(field) {
                return Err(format!("record `{root}` has no field `{field}`"));
            }
            fields.insert(field.to_string(), value);
        } else if place.contains('.') {
            return Err(format!("unsupported set place `{place}`"));
        } else {
            binding.value = value;
        }
        binding.moved_at = None;
        binding.moved_by = None;
        Ok(())
    }

    fn mark_moved(&self, env: &mut Env, root: &str, span: &Span, action: &str) {
        if let Some(binding) = env.get_mut(root)
            && matches!(
                binding.permission,
                RuntimePermission::Local | RuntimePermission::Consume
            )
        {
            binding.moved_at.get_or_insert_with(|| span.clone());
            if binding.moved_by.is_none() {
                binding.moved_by = Some(action.to_string());
            }
        }
    }

    fn ensure_linear_closed_on_exit(
        &self,
        env: &Env,
        task_name: &str,
        exit_kind: &str,
        span: &Span,
    ) -> Result<(), String> {
        if let Some((root, _binding)) = env
            .iter()
            .find(|(_root, binding)| binding.linear && binding.moved_at.is_none())
        {
            return Err(self.linear_not_consumed_trap(task_name, root, exit_kind, span));
        }
        Ok(())
    }

    fn borrow_mutation_trap(
        &self,
        task_name: &str,
        place: &str,
        root: &str,
        span: &Span,
    ) -> String {
        let message = if place == root {
            format!("borrowed parameter `{root}` cannot be written")
        } else {
            format!("borrowed parameter `{root}` cannot write `{place}`")
        };
        let diagnostic = Diagnostic::error(
                DiagnosticCode::BORROW_PARAMETER_MUTATION,
                message,
                Some(span.clone()),
            )
            .with_help(format!(
                "Fix task `{task_name}`: mark `{root}` as `change`, copy it into a `change` local, or remove the `set`."
            ));
        self.diagnostics.borrow_mut().push(diagnostic);
        format!(
            "{} {}",
            DiagnosticCode::BORROW_PARAMETER_MUTATION.as_str(),
            DiagnosticCode::BORROW_PARAMETER_MUTATION.title()
        )
    }

    fn iteration_mutation_trap(
        &self,
        task_name: &str,
        root: &str,
        mutation_span: &Span,
        loop_span: &Span,
    ) -> String {
        self.diagnostics.borrow_mut().push(
            Diagnostic::error(
                DiagnosticCode::ITERATION_MUTATION_CONFLICT,
                format!("cannot structurally mutate `{root}` while it is being iterated"),
                Some(mutation_span.clone()),
            )
            .with_help(format!(
                "Fix task `{task_name}`: `list_append` mutates `{root}` at {}:{}:{} during `for each` started at {}:{}:{}; collect changes after the loop or iterate over a separate list.",
                mutation_span.file,
                mutation_span.line,
                mutation_span.column,
                loop_span.file,
                loop_span.line,
                loop_span.column
            )),
        );
        format!(
            "{} {}",
            DiagnosticCode::ITERATION_MUTATION_CONFLICT.as_str(),
            DiagnosticCode::ITERATION_MUTATION_CONFLICT.title()
        )
    }

    fn stale_view_trap(
        &self,
        task_name: &str,
        view_name: &str,
        view: &RuntimeView,
        use_span: &Span,
        invalidation: &RuntimeViewInvalidation,
    ) -> String {
        let (message, help) = match (view.kind, invalidation.kind) {
            (RuntimeViewKind::Field, RuntimeViewInvalidationKind::FieldWrite) => (
                format!(
                    "field view {view_name} was used after {} changed",
                    view.source_place
                ),
                format!(
                    "Fix task {task_name}: {view_name} borrowed {} at {}:{}:{}, but {} was written at {}:{}:{} before this use; re-borrow after the write or bind a value copy before the write.",
                    view.source_place,
                    view.bound_at.file,
                    view.bound_at.line,
                    view.bound_at.column,
                    view.source_place,
                    invalidation.span.file,
                    invalidation.span.line,
                    invalidation.span.column
                ),
            ),
            (RuntimeViewKind::Element, RuntimeViewInvalidationKind::ListAppend) => {
                let root = place_root(&view.source_place);
                (
                    format!("element view {view_name} was used after {root} grew"),
                    format!(
                        "Fix task {task_name}: {view_name} borrowed {} at {}:{}:{}, but list_append grew {root} at {}:{}:{} before this use; re-borrow after the append or copy the element value before the append.",
                        view.source_place,
                        view.bound_at.file,
                        view.bound_at.line,
                        view.bound_at.column,
                        invalidation.span.file,
                        invalidation.span.line,
                        invalidation.span.column
                    ),
                )
            }
            (RuntimeViewKind::Field, RuntimeViewInvalidationKind::ListAppend)
            | (RuntimeViewKind::Element, RuntimeViewInvalidationKind::FieldWrite) => (
                format!("view {view_name} was used after its source changed"),
                format!(
                    "Fix task {task_name}: {view_name} borrowed {} at {}:{}:{}, but the source changed at {}:{}:{} before this use; re-borrow after the change or copy the value first.",
                    view.source_place,
                    view.bound_at.file,
                    view.bound_at.line,
                    view.bound_at.column,
                    invalidation.span.file,
                    invalidation.span.line,
                    invalidation.span.column
                ),
            ),
        };
        let diagnostic = Diagnostic::error(
            DiagnosticCode::STALE_FIELD_VIEW,
            message,
            Some(use_span.clone()),
        )
        .with_help(help);
        self.diagnostics.borrow_mut().push(diagnostic);
        format!(
            "{} {}",
            DiagnosticCode::STALE_FIELD_VIEW.as_str(),
            DiagnosticCode::STALE_FIELD_VIEW.title()
        )
    }
    fn return_dependency_trap(&self, task_name: &str, source: &str, span: &Span) -> String {
        let diagnostic = Diagnostic::error(
                DiagnosticCode::RETURN_DEPENDENCY_NOT_PARAMETER,
                format!("returned view does not visibly depend on parameter `{source}`"),
                Some(span.clone()),
            )
            .with_help(format!(
                "Fix task `{task_name}`: returned-view `from` source `{source}` must name a task parameter, and returns must visibly return that parameter or a closed-set view derivation such as `slice_until(source, separator)`; locals, internal references, and non-closed derivation chains remain rejected."
            ));
        self.diagnostics.borrow_mut().push(diagnostic);
        format!(
            "{} {}",
            DiagnosticCode::RETURN_DEPENDENCY_NOT_PARAMETER.as_str(),
            DiagnosticCode::RETURN_DEPENDENCY_NOT_PARAMETER.title()
        )
    }

    fn linear_not_consumed_trap(
        &self,
        task_name: &str,
        root: &str,
        exit_kind: &str,
        span: &Span,
    ) -> String {
        let diagnostic = Diagnostic::error(
                DiagnosticCode::LINEAR_RESOURCE_NOT_CONSUMED,
                format!("linear resource `{root}` reached {exit_kind} without being consumed"),
                Some(span.clone()),
            )
            .with_help(format!(
                "Fix task `{task_name}`: consume `{root}` exactly once with commit, rollback, close, or transfer before leaving this path."
            ));
        self.diagnostics.borrow_mut().push(diagnostic);
        format!(
            "{} {}",
            DiagnosticCode::LINEAR_RESOURCE_NOT_CONSUMED.as_str(),
            DiagnosticCode::LINEAR_RESOURCE_NOT_CONSUMED.title()
        )
    }

    fn linear_double_consume_trap(
        &self,
        task_name: &str,
        root: &str,
        span: &Span,
        move_span: &Span,
        moved_by: &str,
    ) -> String {
        let diagnostic = Diagnostic::error(
                DiagnosticCode::LINEAR_RESOURCE_CONSUMED_TWICE,
                format!("linear resource `{root}` was consumed twice"),
                Some(span.clone()),
            )
            .with_help(format!(
                "Fix task `{task_name}`: `{root}` was already consumed by {moved_by} at {}:{}:{}; keep exactly one commit, rollback, close, or transfer on each path.",
                move_span.file, move_span.line, move_span.column
            ));
        self.diagnostics.borrow_mut().push(diagnostic);
        format!(
            "{} {}",
            DiagnosticCode::LINEAR_RESOURCE_CONSUMED_TWICE.as_str(),
            DiagnosticCode::LINEAR_RESOURCE_CONSUMED_TWICE.title()
        )
    }
}

impl ContractKind {
    fn section_name(self) -> &'static str {
        match self {
            ContractKind::Needs => "needs",
            ContractKind::Ensures => "ensures",
        }
    }
}

fn old_places(ast: &PredicateAst) -> Vec<crate::predicate::Place> {
    fn collect(expr: &Expr, out: &mut Vec<crate::predicate::Place>) {
        match expr {
            Expr::Old(place, _) => {
                if !out.iter().any(|found| found.text() == place.text()) {
                    out.push(place.clone());
                }
            }
            Expr::ListCount(left, right, _) | Expr::Binary(left, _, right, _) => {
                collect(left, out);
                collect(right, out);
            }
            Expr::Group(inner, _) => collect(inner, out),
            Expr::Bool(_, _)
            | Expr::Integer(_, _)
            | Expr::Text(_, _)
            | Expr::ListText(_, _)
            | Expr::Place(_)
            | Expr::ListLen(_, _) => {}
        }
    }
    let mut places = Vec::new();
    collect(&ast.left, &mut places);
    collect(&ast.right, &mut places);
    places
}

fn executable_lines(lines: &[SectionLine]) -> Vec<ExecLine> {
    lines
        .iter()
        .filter_map(|line| {
            let text = line.text.trim();
            is_meaningful_line_text(text).then(|| ExecLine {
                text: text.to_string(),
                location: format!("{}:{}:{}", line.span.file, line.span.line, line.span.column),
                span: line.span.clone(),
            })
        })
        .collect()
}

#[derive(Debug)]
pub(crate) struct SelectedEntry<'program> {
    pub(crate) task: &'program Task,
    pub(crate) app: Option<&'program App>,
}

#[derive(Debug)]
pub(crate) enum EntrySelectionError {
    AppDiagnostic(Box<(Diagnostic, DiagnosticOccurrence)>),
    Message(String),
}

pub(crate) fn select_entry<'program>(
    program: &'program Program,
    entry: Option<&str>,
) -> Result<SelectedEntry<'program>, EntrySelectionError> {
    if let Some(name) = entry {
        return find_task_by_name(program, None, name)
            .map(|task| SelectedEntry { task, app: None })
            .ok_or_else(|| {
                EntrySelectionError::Message(format!("entry task `{name}` was not found"))
            });
    }

    let analysis = app_entry::analyze(program);
    if let Some(diagnostic) = analysis.diagnostic {
        let occurrence = analysis.diagnostic_occurrence.ok_or_else(|| {
            EntrySelectionError::Message(
                "diagnostic invariant failure: app-entry diagnostic has no occurrence".to_string(),
            )
        })?;
        return Err(EntrySelectionError::AppDiagnostic(Box::new((
            diagnostic, occurrence,
        ))));
    }
    if let Some(entry) = analysis.entry {
        return Ok(SelectedEntry {
            task: entry.task,
            app: Some(entry.app),
        });
    }

    let mut tasks = Vec::new();
    for file in &program.files {
        collect_tasks(&file.items, &mut tasks);
    }
    match tasks.as_slice() {
        [task] => Ok(SelectedEntry { task, app: None }),
        [] => Err(EntrySelectionError::Message(
            "no task is available to run".to_string(),
        )),
        _ => Err(EntrySelectionError::Message(
            "multiple tasks are available; pass `--entry <task>`".to_string(),
        )),
    }
}

fn find_task_by_name<'program>(
    program: &'program Program,
    app: Option<&'program App>,
    name: &str,
) -> Option<&'program Task> {
    if let Some(app) = app {
        return find_task_in_items(&app.items, name);
    }
    program
        .files
        .iter()
        .find_map(|file| find_task_in_items(&file.items, name))
}

// Direct probes have no active app. Bind ordinary calls to live tasks from
// the resolver's callee references before collecting or executing them.
// The spelling identifies a use in the caller's line, never a declaration.
struct ExplicitTaskCall<'program> {
    spelling: String,
    target: &'program Task,
}

#[derive(Default)]
pub(crate) struct ExplicitTaskCalls<'program> {
    task_ids: BTreeMap<usize, String>,
    by_owner: BTreeMap<String, BTreeMap<usize, Vec<ExplicitTaskCall<'program>>>>,
}

impl<'program> ExplicitTaskCalls<'program> {
    pub(crate) fn new(program: &'program Program) -> Self {
        let resolution = crate::resolve::resolve_callable_summaries(program);
        let owners = resolution
            .definitions
            .iter()
            .filter(|d| d.definition_kind == "task")
            .map(|d| (d.semantic_identity.as_str(), d.id.as_str()))
            .collect::<BTreeMap<_, _>>();
        let callers = resolution
            .scopes
            .iter()
            .filter_map(|scope| {
                let owner = owners.get(scope.owner_semantic_identity.as_str())?;
                Some((scope.id.as_str(), *owner))
            })
            .collect::<BTreeMap<_, _>>();
        let mut tasks = Vec::new();
        for file in &program.files {
            collect_tasks(&file.items, &mut tasks);
        }
        // Ordinary tasks remain valid even when an unnamed parameter keeps
        // them out of the callable-value analysis. Bind both ends directly
        // from this immutable program's resolver snapshot.
        let definitions = tasks
            .into_iter()
            .map(|task| (resolution.task_definition_id(task), task))
            .collect::<BTreeMap<_, _>>();
        let mut calls = Self::default();
        for reference in resolution.references {
            if reference.reference_kind != "callee_ref" {
                continue;
            }
            let Some(&owner) = callers.get(reference.scope_id.as_str()) else {
                continue;
            };
            let Some(&target) = reference
                .resolved_definition_id
                .as_deref()
                .and_then(|id| definitions.get(id))
            else {
                continue;
            };
            calls
                .by_owner
                .entry(owner.to_owned())
                .or_default()
                .entry(reference.source_span.line)
                .or_default()
                .push(ExplicitTaskCall {
                    spelling: reference.name,
                    target,
                });
        }
        calls.task_ids = definitions
            .into_iter()
            .map(|(id, task)| (std::ptr::from_ref(task) as usize, id))
            .collect();
        calls
    }

    fn definition_id(&self, task: &Task) -> Option<&str> {
        self.task_ids
            .get(&(std::ptr::from_ref(task) as usize))
            .map(String::as_str)
    }

    fn at(&self, owner: &str, line: usize) -> &[ExplicitTaskCall<'program>] {
        self.by_owner
            .get(owner)
            .and_then(|calls| calls.get(&line))
            .map_or(&[], Vec::as_slice)
    }
}

pub(crate) fn reachable_type_tasks<'program>(
    program: &'program Program,
    callable_analysis: &CallableAnalysis,
    entry: &'program Task,
    app: Option<&'program App>,
    explicit_calls: Option<&ExplicitTaskCalls<'program>>,
) -> Vec<&'program Task> {
    let mut pending = vec![entry];
    let mut visited = BTreeSet::new();
    let mut reachable = Vec::new();
    while let Some(task) = pending.pop() {
        let identity = (task.span.file.clone(), task.span.line, task.span.column);
        if !visited.insert(identity) {
            continue;
        }
        reachable.push(task);
        for target_definition_id in callable_analysis.callable_argument_target_definition_ids(task)
        {
            if let Some(target) =
                find_task_by_definition_id(program, callable_analysis, target_definition_id)
            {
                pending.push(target);
            }
        }
        let Some(does) = task.section("does") else {
            continue;
        };
        let body = core_body::analyze_does_section(
            program
                .canonical_core_expectation_for_task(task, does)
                .expect("live runtime task must have parser authority"),
        );
        for statement in &body.statements {
            let mut resolver_owned_callable_occurrence = false;
            if let Some(application) = callable_analysis.direct_application(task, &statement.span) {
                resolver_owned_callable_occurrence = true;
                if let Some(receiver) = find_task_by_definition_id(
                    program,
                    callable_analysis,
                    &application.receiver_definition_id,
                ) {
                    pending.push(receiver);
                }
                if let Some(target) = find_task_by_definition_id(
                    program,
                    callable_analysis,
                    &application.target_definition_id,
                ) {
                    pending.push(target);
                }
            }
            for receiver_definition_id in
                callable_analysis.callable_callee_target_definition_ids(task, &statement.span)
            {
                resolver_owned_callable_occurrence = true;
                if let Some(receiver) =
                    find_task_by_definition_id(program, callable_analysis, receiver_definition_id)
                {
                    pending.push(receiver);
                }
            }
            if resolver_owned_callable_occurrence {
                continue;
            }
            if let Some(calls) = explicit_calls {
                if let Some(owner) = calls.definition_id(task) {
                    pending.extend(
                        calls
                            .at(owner, statement.span.line)
                            .iter()
                            .map(|call| call.target),
                    );
                }
                continue;
            }
            let Some(expression) = typed_failure::statement_expression(statement) else {
                continue;
            };
            for call in typed_failure::calls_in_expression(expression) {
                if let Some(callee) = find_task_by_name(program, app, &call.callee) {
                    pending.push(callee);
                }
            }
        }
    }
    reachable
}

pub(crate) fn default_entry_missing_failure_declaration_occurrences(
    program: &Program,
) -> Vec<DiagnosticOccurrence> {
    let Ok(entry) = select_entry(program, None) else {
        return Vec::new();
    };
    let callable_analysis = callable::analyze_program(program);
    let reachable = reachable_type_tasks(program, &callable_analysis, entry.task, entry.app, None);
    let mut occurrences = reachable_typed_failure_occurrences(program, &reachable);
    occurrences.retain(|occurrence| {
        occurrence.code == DiagnosticCode::MISSING_FAILURE_DECLARATION
            && occurrence.owning_stage() == "effect_check"
    });
    occurrences.sort_by(occurrence_public_order);
    occurrences
}

fn reachable_typed_failure_occurrences(
    program: &Program,
    reachable_tasks: &[&Task],
) -> Vec<DiagnosticOccurrence> {
    let analysis = typed_failure::analyze_program(program);
    reachable_tasks
        .iter()
        .flat_map(|task| {
            let Some(does) = task.section("does") else {
                return Vec::new();
            };
            let body = core_body::analyze_does_section(
                program
                    .canonical_core_expectation_for_task(task, does)
                    .expect("live failure-preflight task must have parser authority"),
            );
            body.statements
                .into_iter()
                .enumerate()
                .filter_map(|(index, _statement)| {
                    (!does
                        .body_syntax
                        .get(index)
                        .and_then(Option::as_ref)
                        .is_some_and(type_check::is_constant_text_stdout_write_statement))
                    .then(|| analysis.fact(task, index))
                    .flatten()
                    .and_then(|fact| fact.occurrence.clone())
                })
                .collect::<Vec<_>>()
        })
        .collect()
}

fn find_task_by_definition_id<'program>(
    program: &'program Program,
    callable_analysis: &CallableAnalysis,
    definition_id: &str,
) -> Option<&'program Task> {
    let mut tasks = Vec::new();
    for file in &program.files {
        collect_tasks(&file.items, &mut tasks);
    }
    tasks
        .into_iter()
        .find(|task| callable_analysis.definition_id_for_task(task) == Some(definition_id))
}

fn collect_tasks<'a>(items: &'a [Item], tasks: &mut Vec<&'a Task>) {
    for item in items {
        match item {
            Item::Task(task) => tasks.push(task),
            Item::App(app) => collect_tasks(&app.items, tasks),
            Item::Type(_) | Item::Store(_) | Item::Test(_) => {}
        }
    }
}

fn find_task_in_items<'a>(items: &'a [Item], name: &str) -> Option<&'a Task> {
    for item in items {
        match item {
            Item::Task(task) if task.name == name => return Some(task),
            Item::App(app) => {
                if let Some(task) = find_task_in_items(&app.items, name) {
                    return Some(task);
                }
            }
            Item::Task(_) | Item::Type(_) | Item::Store(_) | Item::Test(_) => {}
        }
    }
    None
}

fn parse_arg(ty: &str, raw: &OsStr, app_mode: bool) -> Result<Value, String> {
    if ty.trim() == "Path" {
        if !app_mode {
            return Err(
                "opaque Path arguments can be constructed only by structural app entry; direct `--entry` is forbidden"
                    .to_string(),
            );
        }
        // Lexical validation only at arg-parse time: no host observation.
        // Host classification happens at runtime revalidation after the
        // allowed decision.
        return validate_native_path_lexical(raw)
            .map(Value::Path)
            .map_err(|issue| {
                format!(
                    "structural app Path argument rejected because {}; reason={}; no host access was attempted",
                    issue.description(),
                    issue.reason()
                )
            });
    }
    let raw = raw.to_str().ok_or_else(|| {
        format!(
            "non-Unicode argument is valid only for an opaque Path parameter, not `{}`",
            ty.trim()
        )
    })?;
    match ty.trim() {
        "Int" => parse_int_literal(raw).map(Value::Int),
        "UInt" => {
            let value = parse_int_literal(raw)?;
            if value < 0 {
                Err(format!("UInt argument `{raw}` must not be negative"))
            } else {
                Ok(Value::Int(value))
            }
        }
        "Bool" => parse_bool(raw).map(Value::Bool),
        "Text" => Ok(Value::Text(raw.to_string())),
        ty if ty.starts_with("List ") => {
            let element_ty = ty.trim_start_matches("List ").trim();
            parse_list_arg(element_ty, raw)
        }
        other => parse_record_arg(other, raw),
    }
}

fn parse_list_arg(element_ty: &str, raw: &str) -> Result<Value, String> {
    let raw = raw.trim();
    let inside = raw
        .strip_prefix('[')
        .and_then(|text| text.strip_suffix(']'))
        .ok_or_else(|| format!("list argument `{raw}` must use `[a, b]` syntax"))?;
    let mut values = Vec::new();
    for item in crate::typed_failure::split_call_arguments(inside) {
        values.push(parse_list_element(element_ty, item.trim())?);
    }
    Ok(Value::List(values))
}

fn parse_list_element(element_ty: &str, raw: &str) -> Result<Value, String> {
    match element_ty {
        "Bool" => parse_bool(raw).map(Value::Bool),
        "Int" | "UInt" | "Text" => parse_arg(element_ty, OsStr::new(raw), false),
        other => parse_record_arg(other, raw),
    }
}

fn parse_record_arg(ty: &str, raw: &str) -> Result<Value, String> {
    let raw = raw.trim();
    let inside = raw
        .strip_prefix('{')
        .and_then(|text| text.strip_suffix('}'))
        .ok_or_else(|| format!("record argument for `{ty}` must use `{{field: value}}` syntax"))?;

    let mut fields = BTreeMap::new();
    for field in crate::typed_failure::split_call_arguments(inside) {
        let (name, value_text) = field
            .split_once(':')
            .ok_or_else(|| format!("record field `{field}` is missing `:`"))?;
        let name = name.trim();
        if !is_record_field_name(name) {
            return Err(format!(
                "record field name `{name}` is not a valid Hum field name"
            ));
        }
        fields.insert(
            name.to_string(),
            parse_cli_literal_value(value_text.trim())?,
        );
    }

    Ok(Value::Record(fields))
}

fn parse_cli_literal_value(raw: &str) -> Result<Value, String> {
    let raw = raw.trim();
    if raw == "true" || raw == "false" {
        return parse_bool(raw).map(Value::Bool);
    }
    if let Ok(value) = parse_int_literal(raw) {
        return Ok(Value::Int(value));
    }
    if raw.starts_with('"') && raw.ends_with('"') && raw.len() >= 2 {
        return Ok(Value::Text(raw[1..raw.len() - 1].to_string()));
    }
    if raw.starts_with('[') && raw.ends_with(']') {
        let inside = &raw[1..raw.len() - 1];
        let mut values = Vec::new();
        for item in crate::typed_failure::split_call_arguments(inside) {
            values.push(parse_cli_literal_value(item)?);
        }
        return Ok(Value::List(values));
    }
    if raw.starts_with('{') && raw.ends_with('}') {
        return parse_record_arg("record", raw);
    }

    Err(format!("unsupported CLI literal `{raw}`"))
}

fn is_record_field_name(name: &str) -> bool {
    let mut chars = name.chars();
    let Some(first) = chars.next() else {
        return false;
    };
    (first.is_ascii_lowercase() || first == '_')
        && chars.all(|ch| ch.is_ascii_lowercase() || ch.is_ascii_digit() || ch == '_')
}

fn parse_bool(raw: &str) -> Result<bool, String> {
    match raw.trim() {
        "true" => Ok(true),
        "false" => Ok(false),
        other => Err(format!("Bool argument `{other}` must be `true` or `false`")),
    }
}

fn parse_int_literal(text: &str) -> Result<i64, String> {
    let text = text.trim();
    if text.is_empty() {
        return Err("empty integer literal".to_string());
    }
    let digits = text.strip_prefix('-').unwrap_or(text);
    if digits.is_empty() || !digits.chars().all(|ch| ch.is_ascii_digit()) {
        return Err(format!("`{text}` is not an integer literal"));
    }
    text.parse::<i64>()
        .map_err(|_| format!("integer literal `{text}` is outside Int range"))
}

fn as_int(value: &Value) -> Result<i64, String> {
    match value {
        Value::Int(value) => Ok(*value),
        other => Err(format!("expected Int value, got {}", value_kind(other))),
    }
}

fn as_bool(value: &Value) -> Result<bool, String> {
    match value {
        Value::Bool(value) => Ok(*value),
        other => Err(format!("expected Bool value, got {}", value_kind(other))),
    }
}

fn as_text(value: &Value) -> Result<&str, String> {
    match value {
        Value::Text(value) => Ok(value),
        other => Err(format!("expected Text value, got {}", value_kind(other))),
    }
}

fn display_value(value: &Value) -> Result<String, String> {
    match value {
        Value::Unit => Ok("()".to_string()),
        Value::Int(value) => Ok(value.to_string()),
        Value::Bool(value) => Ok(value.to_string()),
        Value::Text(value) => Ok(value.clone()),
        Value::Variant(value) => Ok(value.clone()),
        Value::Path(_) => Err("opaque Path values have no display surface".to_string()),
        Value::TextRowIndex(_) => Err("TextRowIndex has no display surface".to_string()),
        Value::Callable { .. } => {
            Err("runtime callable handles have no display surface".to_string())
        }
        #[cfg(test)]
        Value::CloneSentinel(_) => Err("clone sentinel has no display surface".to_string()),
        Value::List(values) => {
            let body = values
                .iter()
                .map(display_value)
                .collect::<Result<Vec<_>, _>>()?
                .join(", ");
            Ok(format!("[{body}]"))
        }
        Value::Record(fields) => {
            let body = fields
                .iter()
                .map(|(name, value)| display_value(value).map(|value| format!("{name}: {value}")))
                .collect::<Result<Vec<_>, _>>()?
                .join(", ");
            Ok(format!("{{{body}}}"))
        }
    }
}

fn value_kind(value: &Value) -> &'static str {
    match value {
        Value::TextRowIndex(_) => "TextRowIndex",
        Value::Unit => "Unit",
        Value::Int(_) => "Int",
        Value::Bool(_) => "Bool",
        Value::Text(_) => "Text",
        Value::Record(_) => "record",
        Value::List(_) => "list",
        Value::Variant(_) => "variant",
        Value::Path(_) => "opaque Path",
        Value::Callable { .. } => "runtime callable handle",
        #[cfg(test)]
        Value::CloneSentinel(_) => "clone sentinel",
    }
}

fn list_replace_representation_matches(
    value: &Value,
    expected: &ListReplaceElement,
    check_list_items: bool,
) -> bool {
    use ListReplaceElement as Element;
    match (value, expected) {
        (Value::Int(value), Element::UInt) => *value >= 0,
        (Value::Int(_), Element::Int)
        | (Value::Bool(_), Element::Bool)
        | (Value::Text(_), Element::Text)
        | (Value::Unit, Element::Unit)
        | (Value::Path(_), Element::Path) => true,
        (Value::List(values), Element::List(element)) => {
            !check_list_items
                || values
                    .iter()
                    .all(|value| list_replace_representation_matches(value, element, true))
        }
        (Value::Record(fields), Element::Record(expected)) => {
            fields.len() == expected.len()
                && expected.iter().all(|(name, member)| {
                    fields.get(name).is_some_and(|field| {
                        list_replace_representation_matches(field, member, check_list_items)
                    })
                })
        }
        _ => false,
    }
}

fn use_after_move_invariant(
    task_name: &str,
    root: &str,
    use_span: &Span,
    move_span: &Span,
) -> String {
    format!(
        "diagnostic invariant failure: ownership preflight allowed post-move access to `{root}` in task `{task_name}` at {}; move was recorded at {}",
        location(use_span),
        location(move_span),
    )
}

fn location(span: &Span) -> String {
    format!(
        "{}:{}:{}",
        span.file.replace('\\', "/"),
        span.line,
        span.column
    )
}

fn same_source_file(left: &str, right: &str) -> bool {
    crate::node_id::source_path_identity(left) == crate::node_id::source_path_identity(right)
}

fn same_span_identity(left: &Span, right: &Span) -> bool {
    same_source_file(&left.file, &right.file)
        && left.line == right.line
        && left.column == right.column
}

fn same_span_identities(left: &[Span], right: &[Span]) -> bool {
    left.len() == right.len()
        && left
            .iter()
            .zip(right)
            .all(|(left, right)| same_span_identity(left, right))
}

fn span_identity_key(span: &Span) -> String {
    format!(
        "{}:{}:{}",
        crate::node_id::source_path_identity(&span.file),
        span.line,
        span.column
    )
}

fn iteration_root(text: &str) -> Option<String> {
    let text = strip_borrow_or_change_argument(text).unwrap_or(text).trim();
    if text.is_empty()
        || text.contains('(')
        || text.contains(' ')
        || text.starts_with('"')
        || text.starts_with('[')
        || text.starts_with('{')
    {
        return None;
    }
    Some(place_root(text))
}

fn consume_argument_root(text: &str) -> Option<String> {
    let rest = strip_keyword(text.trim(), "consume")?;
    let root = place_root(rest);
    if root.is_empty() { None } else { Some(root) }
}

fn strip_borrow_or_change_argument(text: &str) -> Option<&str> {
    ["borrow", "change"]
        .iter()
        .find_map(|keyword| strip_keyword(text.trim(), keyword))
}

fn borrowed_view_source(text: &str) -> Option<(RuntimeViewKind, &str)> {
    let source = strip_keyword(text.trim(), "borrow")?;
    if field_place::split_field_place(source).is_some() {
        return Some((RuntimeViewKind::Field, source));
    }
    if element_place::split_element_place(source).is_some() {
        return Some((RuntimeViewKind::Element, source));
    }
    None
}

fn body_binding_name(statement: &BodyStatement) -> Option<&str> {
    if !matches!(statement.kind, "let_binding" | "mutable_binding") {
        return None;
    }
    let keyword = if statement.kind == "let_binding" {
        "let"
    } else {
        "change"
    };
    let rest = strip_keyword(&statement.text, keyword)?;
    let (left, _initializer) = rest.split_once('=')?;
    let name = left
        .split_once(':')
        .map_or(left, |(name, _annotation)| name)
        .trim();
    (!name.is_empty()).then_some(name)
}

fn invalidate_field_views(env: &mut Env, place: &str, span: &Span) {
    if field_place::split_field_place(place).is_none() {
        return;
    }
    for binding in env.values_mut() {
        if let Some(view) = &mut binding.view
            && view.kind == RuntimeViewKind::Field
            && view.source_place == place
            && view.invalidated_by.is_none()
        {
            view.invalidated_by = Some(RuntimeViewInvalidation {
                span: span.clone(),
                kind: RuntimeViewInvalidationKind::FieldWrite,
            });
        }
    }
}

fn invalidate_element_views_for_growth(env: &mut Env, root: &str, span: &Span) {
    for binding in env.values_mut() {
        if let Some(view) = &mut binding.view
            && view.kind == RuntimeViewKind::Element
            && place_root(&view.source_place) == root
            && view.invalidated_by.is_none()
        {
            view.invalidated_by = Some(RuntimeViewInvalidation {
                span: span.clone(),
                kind: RuntimeViewInvalidationKind::ListAppend,
            });
        }
    }
}

fn is_linear_binding(env: &Env, root: &str) -> bool {
    env.get(root).is_some_and(|binding| binding.linear)
}

fn is_linear_resource_type(type_text: &str) -> bool {
    type_tokens(type_text)
        .into_iter()
        .any(|token| token.eq_ignore_ascii_case("Transaction") || token.ends_with("Transaction"))
}

fn type_tokens(type_text: &str) -> Vec<String> {
    let mut tokens = Vec::new();
    let mut current = String::new();
    for ch in type_text.chars() {
        if ch.is_ascii_alphanumeric() || ch == '_' {
            current.push(ch);
        } else if !current.is_empty() {
            tokens.push(current.clone());
            current.clear();
        }
    }
    if !current.is_empty() {
        tokens.push(current);
    }
    tokens
}

fn place_root(text: &str) -> String {
    text.split(|ch: char| ch == '.' || ch == '[' || ch.is_whitespace() || ch == ',')
        .find(|part| !part.is_empty())
        .unwrap_or(text)
        .trim()
        .to_string()
}

fn restore_binding(env: &mut Env, name: &str, previous: Option<RuntimeBinding>) {
    if let Some(binding) = previous {
        env.insert(name.to_string(), binding);
    } else {
        env.remove(name);
    }
}

fn header_body<'a>(text: &'a str, keyword: &str) -> Option<&'a str> {
    let rest = strip_keyword(text, keyword)?;
    rest.strip_suffix('{').map(str::trim)
}

fn strip_keyword<'a>(text: &'a str, keyword: &str) -> Option<&'a str> {
    if text == keyword {
        return Some("");
    }
    text.strip_prefix(keyword)
        .and_then(|rest| rest.strip_prefix(char::is_whitespace))
        .map(str::trim)
}

fn matching_close(lines: &[ExecLine], open: usize) -> Result<usize, String> {
    let mut depth = 0usize;
    for (index, line) in lines.iter().enumerate().skip(open) {
        if line.text.ends_with('{') {
            depth = depth.saturating_add(1);
        }
        if line.text == "}" {
            depth = depth.saturating_sub(1);
            if depth == 0 {
                return Ok(index);
            }
        }
    }
    Err(format!(
        "{}: block is missing closing `}}`",
        lines[open].location
    ))
}

fn split_call(text: &str) -> Option<(&str, &str)> {
    if !text.ends_with(')') {
        return None;
    }
    let open = find_top_level_char(text, '(')?;
    Some((&text[..open], &text[open + 1..text.len() - 1]))
}

fn constant_text_stdout_write_try_call(text: &str) -> Option<&str> {
    let call = text.trim().strip_prefix("try ")?;
    let (callee, arguments) = split_call(call)?;
    let arguments = crate::typed_failure::split_call_arguments(arguments);
    let [argument] = arguments.as_slice() else {
        return None;
    };
    (callee.trim() == "stdout_write"
        && argument.starts_with('"')
        && argument.ends_with('"')
        && argument.len() >= 2)
        .then_some(call)
}

// WO27 Part 1b: the thin `split_arguments` wrapper is removed; call sites
// use `typed_failure::split_call_arguments` directly.
fn split_word_operator<'a>(text: &'a str, operator: &str) -> Option<(&'a str, &'a str)> {
    let pattern = format!(" {operator} ");
    let index = find_top_level_pattern(text, &pattern, Search::Leftmost)?;
    Some((&text[..index], &text[index + pattern.len()..]))
}

fn split_top_level_operator<'a>(
    text: &'a str,
    operators: &[&'a str],
) -> Option<(&'a str, &'a str, &'a str)> {
    for operator in operators {
        let pattern = format!(" {operator} ");
        if let Some(index) = find_top_level_pattern(text, &pattern, Search::Rightmost) {
            return Some((
                text[..index].trim(),
                *operator,
                text[index + pattern.len()..].trim(),
            ));
        }
    }
    None
}

/// Split at the rightmost top-level occurrence across the whole operator
/// group, so same-precedence arithmetic associates left to right
/// (`8 * 2 / 4` splits at `/`, not at the rightmost `*`).
/// `split_top_level_operator` keeps first-kind-wins order for the
/// comparison call site; only the arithmetic call sites use this
/// group-wide selection, so comparison and boolean behavior are unchanged.
fn split_top_level_operator_group<'a>(
    text: &'a str,
    operators: &[&'a str],
) -> Option<(&'a str, &'a str, &'a str)> {
    let mut best: Option<(usize, &'a str, usize)> = None;
    for operator in operators {
        let pattern = format!(" {operator} ");
        if let Some(index) = find_top_level_pattern(text, &pattern, Search::Rightmost) {
            let is_rightmost = best.is_none_or(|(best_index, _, _)| index > best_index);
            if is_rightmost {
                best = Some((index, *operator, pattern.len()));
            }
        }
    }
    best.map(|(index, operator, pattern_len)| {
        (
            text[..index].trim(),
            operator,
            text[index + pattern_len..].trim(),
        )
    })
}

#[derive(Debug, Clone, Copy)]
enum Search {
    Leftmost,
    Rightmost,
}

fn find_top_level_pattern(text: &str, pattern: &str, search: Search) -> Option<usize> {
    let mut found = None;
    let mut depth = 0isize;
    let mut in_string = false;
    for (index, ch) in text.char_indices() {
        match ch {
            '"' => in_string = !in_string,
            '(' | '[' | '{' if !in_string => depth += 1,
            ')' | ']' | '}' if !in_string => depth -= 1,
            _ => {}
        }
        if !in_string && depth == 0 && text[index..].starts_with(pattern) {
            match search {
                Search::Leftmost => return Some(index),
                Search::Rightmost => found = Some(index),
            }
        }
    }
    found
}

fn find_top_level_char(text: &str, needle: char) -> Option<usize> {
    let mut depth = 0isize;
    let mut in_string = false;
    for (index, ch) in text.char_indices() {
        if ch == '"' {
            in_string = !in_string;
            continue;
        }
        if in_string {
            continue;
        }
        if ch == needle && depth == 0 {
            return Some(index);
        }
        match ch {
            '(' | '[' | '{' => depth += 1,
            ')' | ']' | '}' => depth -= 1,
            _ => {}
        }
    }
    None
}

fn trim_outer_parens(mut text: &str) -> &str {
    loop {
        let trimmed = text.trim();
        if trimmed.starts_with('(') && trimmed.ends_with(')') && outer_parens_wrap(trimmed) {
            text = &trimmed[1..trimmed.len() - 1];
        } else {
            return trimmed;
        }
    }
}

fn outer_parens_wrap(text: &str) -> bool {
    let mut depth = 0isize;
    let mut in_string = false;
    for (index, ch) in text.char_indices() {
        match ch {
            '"' => in_string = !in_string,
            '(' if !in_string => depth += 1,
            ')' if !in_string => {
                depth -= 1;
                if depth == 0 && index != text.len() - 1 {
                    return false;
                }
            }
            _ => {}
        }
    }
    depth == 0
}

#[cfg(test)]
pub(crate) mod tests {
    use std::ffi::{OsStr, OsString};

    use super::split_text_owned;
    use crate::ast::Program;
    use crate::check;
    use crate::diagnostic::{
        DiagnosticCode, DiagnosticInvariantError, DiagnosticOccurrenceCollector,
        DiagnosticOccurrenceSet, Severity,
    };
    #[cfg(any(windows, unix))]
    use crate::file_read::{FileLocalityAdapter, FileLocalityError, FileReadAdapter};
    #[cfg(unix)]
    use crate::file_read::{
        FileObjectIdentity, HostFileLocalityAdapter, HostFileReadAdapter, OpenedCheckedFile,
    };
    #[cfg(windows)]
    use crate::file_read::{FileObjectIdentity, OpenedCheckedFile};
    use crate::file_read::{FileReadAdapterError, FileReadLimit};
    #[cfg(any(windows, unix))]
    use crate::file_read::{OpenCheckedFailure, OpenProgress};
    #[cfg(any(windows, unix))]
    use crate::native_path::ValidatedNativePath;
    use crate::operator_grant::OperatorGrantPolicy;
    use crate::parser;

    #[cfg(any(windows, unix))]
    use super::RunReport;
    #[cfg(any(windows, unix))]
    use super::run_program_with_file_adapters;
    use super::{
        OUTPUT_LIMIT_BYTES, OutputAdapter, OutputAdapterError, ReplayAdapter, RunAdapters,
        RunOutcome, run_native_constant_text, run_native_integer_sign, run_program,
        run_program_with_adapters, run_program_with_occurrences_and_adapters,
        run_program_with_occurrences_and_file_adapters, run_program_with_output,
        runtime_occurrence_authority,
    };
    #[cfg(windows)]
    use super::{Value, parse_arg};

    #[test]
    fn h0646_direct_library_run_keeps_legacy_text_addition_trap() {
        let program = fixture_program(
            "original.hum",
            r#"task render_issue() -> Text {
  does:
    let prefix: Text = "error="
    let field: Text = "hostname"
    return prefix + field
}
"#,
        );
        let report = run_program(&program, None, &[]);
        assert_eq!(
            report.outcome,
            RunOutcome::Trap("expected Int value, got Text".to_string())
        );
        assert!(report.diagnostics.is_empty());
        assert!(report.authority_events.is_empty());
        assert!(report.app_failure.is_none());
    }

    #[test]
    fn patch1_entry_selection_preserves_modes_and_errors() {
        let empty = fixture_program("empty.hum", "module empty\n");
        let single_text = "task only() -> UInt {\n  does:\n    return 7\n}\n";
        let single = fixture_program("single.hum", single_text);
        let multiple = fixture_program(
            "multiple.hum",
            &format!("{single_text}{}", single_text.replace("only", "other")),
        );

        for (program, entry, expected) in [
            (&empty, None, "no task is available to run"),
            (&single, Some("absent"), "entry task `absent` was not found"),
            (
                &multiple,
                None,
                "multiple tasks are available; pass `--entry <task>`",
            ),
        ] {
            let error = super::select_entry(program, entry).unwrap_err();
            assert!(
                matches!(error, super::EntrySelectionError::Message(message) if message == expected)
            );
        }

        for entry in [None, Some("only")] {
            let selection = super::select_entry(&single, entry).unwrap();
            assert_eq!(selection.task.name, "only");
            assert!(selection.app.is_none());
        }
        let selected = super::select_entry(&multiple, Some("other")).unwrap();
        assert_eq!(selected.task.name, "other");
        assert!(selected.app.is_none());

        let invalid = fixture_program(
            "external-start.hum",
            include_str!("../fixtures/app_entry/session_x_external_same_name_fail.hum"),
        );
        let Err(super::EntrySelectionError::AppDiagnostic(rejection)) =
            super::select_entry(&invalid, None)
        else {
            panic!("invalid app start should return the original occurrence");
        };
        assert_eq!(
            rejection.0.code,
            crate::diagnostic::DiagnosticCode::APP_START_NOT_CHILD
        );
        assert_eq!(&rejection.0, rejection.1.diagnostic());
        let direct = super::select_entry(&invalid, Some("run_tool")).unwrap();
        assert_eq!(direct.task.name, "run_tool");
        assert!(direct.app.is_none());
    }

    #[test]
    fn patch1_reachability_preserves_order_and_callable_identity() {
        let cases: [(&str, &str, &[&str]); 2] = [
            (
                "transitive",
                r#"module parity_transitive

app transitive {
  why:
    exercise the ordinary task closure

  starts with:
    start

  task start -> Unit {
    does:
      let value = middle()
      return
  }

  task middle() -> UInt {
    does:
      return leaf()
  }

  task leaf() -> UInt {
    does:
      return 23
  }

  task unreachable() -> UInt {
    does:
      return 99
  }
}
"#,
                &["def_1_task_start", "def_2_task_middle", "def_3_task_leaf"],
            ),
            (
                "callable-scoped",
                r#"module parity_callable

task increment(value: UInt) -> UInt {
  does:
    return 99
}

task apply_once(value: UInt) -> UInt {
  does:
    return 98
}

app lexical_callable_probe {
  why:
    preserve resolved definitions with same-named global tasks

  starts with:
    start

  task start -> Unit {
    does:
      let value = run_tool()
      return
  }

  task increment(value: UInt) -> UInt {
    does:
      return value + 1
  }

  task apply_once(operation: task(UInt) -> UInt, value: UInt) -> UInt {
    does:
      return operation(value)
  }

  task unrelated() -> UInt {
    does:
      return 12
  }

  task run_tool -> UInt {
    does:
      let ordinary = unrelated()
      return apply_once(increment, 41)
  }

  task unreachable() -> UInt {
    does:
      return 0
  }
}
"#,
                &[
                    "def_5_task_start",
                    "def_9_task_run_tool",
                    "def_7_task_apply_once",
                    "def_6_task_increment",
                ],
            ),
        ];
        for (name, text, expected) in cases {
            let program = fixture_program(&format!("{name}.hum"), text);
            let root = super::select_entry(&program, None).unwrap();
            assert_eq!(root.task.name, "start");
            assert!(root.app.is_some());
            let analysis = crate::callable::analyze_program(&program);
            let reachable =
                super::reachable_type_tasks(&program, &analysis, root.task, root.app, None);
            let ids = reachable
                .iter()
                .map(|task| analysis.definition_id_for_task(task).unwrap())
                .collect::<Vec<_>>();
            assert_eq!(ids, expected);

            let mut all = Vec::new();
            for file in &program.files {
                super::collect_tasks(&file.items, &mut all);
            }
            let identities = |tasks: &[&crate::ast::Task]| {
                tasks
                    .iter()
                    .map(|task| {
                        format!(
                            "{}@{}={}",
                            task.name,
                            task.span.line,
                            analysis.definition_id_for_task(task).unwrap()
                        )
                    })
                    .collect::<Vec<_>>()
            };
            println!("parity: {name} all={:?}", identities(&all));
            println!("parity: {name} reachable={:?}", identities(&reachable));

            if name == "callable-scoped" {
                let worker = reachable[1];
                let body = crate::core_body::analyze_does_section(
                    program
                        .canonical_core_expectation_for_task(
                            worker,
                            worker.section("does").unwrap(),
                        )
                        .unwrap(),
                );
                assert_eq!(body.statements.len(), 2);
                for statement in &body.statements {
                    let app = analysis
                        .direct_application(worker, &statement.span)
                        .unwrap();
                    let args = analysis.callable_argument_target_definition_ids(worker);
                    let callees =
                        analysis.callable_callee_target_definition_ids(worker, &statement.span);
                    assert_eq!(app.receiver_definition_id, "def_7_task_apply_once");
                    assert_eq!(app.target_definition_id, "def_6_task_increment");
                    assert_eq!(args, ["def_6_task_increment"]);
                    assert_eq!(callees, ["def_7_task_apply_once"]);
                    println!(
                        "parity: {name} statement={} direct_receiver={} direct_target={} argument_targets={args:?} callee_targets={callees:?}",
                        statement.span.line, app.receiver_definition_id, app.target_definition_id
                    );
                }
            }
        }
    }

    #[test]
    fn patch1_bounded_output_retains_typed_failure_exemption() {
        let text = include_str!("../programs/hello_world.hum")
            .replace("\r\n", "\n")
            .replace(
                "    fails when:\n      bounded output is denied or the output adapter rejects the write\n\n",
                "",
            )
            .replace("\"Hello, world!\"", "\"Hello world!\"");
        assert!(!text.contains("fails when:"));
        let program = fixture_program("bounded-output.hum", &text);
        let findings = crate::typed_failure::analyze_program(&program).occurrences();
        assert_eq!(findings.len(), 1, "{findings:#?}");
        let diagnostic = findings[0].diagnostic();
        assert_eq!(
            diagnostic.code,
            crate::diagnostic::DiagnosticCode::MISSING_FAILURE_DECLARATION
        );
        let span = diagnostic.span.as_ref().unwrap();
        assert_eq!((span.line, span.column), (24, 25));
        println!("parity: bounded raw {}", diagnostic.render());

        let mut output = RecordingOutput::default();
        let report = run_program_with_output(&program, None, &[], &allowed_stdout(), &mut output);
        assert_eq!(report.outcome, RunOutcome::AppSuccess);
        assert!(report.diagnostics.is_empty());
        assert_eq!(output.writes, [b"Hello world!".to_vec()]);
    }

    #[derive(Default)]
    struct RecordingOutput {
        writes: Vec<Vec<u8>>,
        fail_on_call: Option<usize>,
        calls: usize,
    }

    impl OutputAdapter for RecordingOutput {
        fn write(&mut self, bytes: &[u8]) -> Result<(), OutputAdapterError> {
            let call = self.calls;
            self.calls += 1;
            if self.fail_on_call == Some(call) {
                return Err(OutputAdapterError);
            }
            self.writes.push(bytes.to_vec());
            Ok(())
        }
    }

    #[test]
    fn declaration_scope_preserves_write_before_skipped_shadow() {
        let program = fixture_program(
            "skipped_shadow.hum",
            r#"task preserve_write(change slot: Int) -> Int {
  ensures:
    slot == 7
  does:
    if true {
      set slot = 7
      return 19
      let slot: Int = 3
    }
    return 19
}
"#,
        );
        let report = run_program(&program, Some("preserve_write"), &["1".to_string()]);
        assert_eq!(
            report.outcome,
            RunOutcome::Success("19".to_string()),
            "{:?}",
            report.diagnostics
        );
    }

    #[test]
    fn declaration_scope_restores_nested_shadows_on_early_exit() {
        use super::{
            Env, Flow, RuntimeBinding, RuntimePermission, RuntimeViewInvalidation,
            RuntimeViewInvalidationKind, RuntimeViewKind, Value,
        };
        use crate::diagnostic::Span;

        let program = fixture_program(
            "nested_shadows.hum",
            r#"type ScopeError {
  code: Text
}

type Point {
  x: Int
}

task reject(value: Int) -> Int {
  needs:
    value != 0
  does:
    return value
}

task probe(change slot: Int, stale: Int, point: Point, exit_kind: Int) -> Result Int, ScopeError {
  does:
    if true {
      set slot = 7
      change slot: Int = slot + 10
      if true {
        let stale = borrow point.x
        set slot = slot + stale
        if exit_kind == 0 {
          return slot
        }
        if exit_kind == 1 {
          fail ScopeError.expected
        }
        return reject(0)
      }
    }
    return 0
}
"#,
        );
        let authority = runtime_occurrence_authority(&program).expect("runtime authority");
        let mut output = RecordingOutput::default();
        let mut replay = RecordingReplay::new(&[]);
        let mut files = CountingFileRead::default();
        let mut locality = CountingLocality::default();
        let policy = OperatorGrantPolicy::default();
        let interpreter = test_interpreter(
            &program,
            &authority,
            &policy,
            RunAdapters {
                output: &mut output,
                replay: &mut replay,
                file: &mut files,
                file_locality: &mut locality,
            },
        )
        .expect("test interpreter");
        let mut tasks = Vec::new();
        super::collect_tasks(&program.files[0].items, &mut tasks);
        let probe = tasks.into_iter().find(|task| task.name == "probe").unwrap();
        let lines = super::executable_lines(&probe.section("does").unwrap().lines);
        let definition_id = interpreter
            .callable_analysis
            .definition_id_for_span(&probe.params[0].span)
            .expect("slot parameter definition identity");

        let bound_at = Span::new("nested_shadows.hum", 1, 1);
        let invalidated_at = Span::new("nested_shadows.hum", 2, 1);
        let moved_at = Span::new("nested_shadows.hum", 3, 1);
        for exit_kind in 0..3 {
            let mut env = Env::new();
            env.insert(
                "slot".to_string(),
                RuntimeBinding::parameter(
                    Value::Int(1),
                    probe.params[0].permission,
                    Some(definition_id.to_string()),
                ),
            );
            env.insert(
                "point".to_string(),
                RuntimeBinding::local(
                    Value::Record([("x".to_string(), Value::Int(5))].into()),
                    false,
                ),
            );
            env.insert(
                "exit_kind".to_string(),
                RuntimeBinding::local(Value::Int(exit_kind), false),
            );

            // Seed an enclosing binding whose metadata cannot be reconstructed from its value.
            let mut stale = RuntimeBinding::view(
                Value::Int(30),
                RuntimeViewKind::Field,
                "earlier.x".to_string(),
                bound_at.clone(),
            );
            stale.moved_at = Some(moved_at.clone());
            stale.moved_by = Some("return".to_string());
            stale.view.as_mut().unwrap().invalidated_by = Some(RuntimeViewInvalidation {
                span: invalidated_at.clone(),
                kind: RuntimeViewInvalidationKind::FieldWrite,
            });
            env.insert("stale".to_string(), stale);

            let flow = interpreter
                .eval_block(&lines, 0, lines.len(), &mut env, "probe")
                .unwrap();
            match (exit_kind, flow) {
                (
                    0,
                    Flow::Return {
                        value: Value::Int(22),
                        ..
                    },
                ) => {}
                (1, Flow::Fail(failure)) => {
                    assert_eq!(
                        failure.root,
                        crate::typed_failure::parse_failure_variant("ScopeError.expected").unwrap()
                    );
                }
                (2, Flow::ContractViolation) => {
                    let diagnostics = interpreter.diagnostics.borrow();
                    assert_eq!(diagnostics.len(), 1);
                    assert_eq!(
                        diagnostics[0].code,
                        DiagnosticCode::NEEDS_CONTRACT_VIOLATION
                    );
                }
                (exit_kind, flow) => panic!("unexpected flow for case {exit_kind}: {flow:?}"),
            }

            let slot = &env["slot"];
            assert_eq!(slot.value, Value::Int(7));
            assert_eq!(slot.permission, RuntimePermission::Change);
            assert!(slot.writable);
            assert_eq!(slot.definition_id.as_deref(), Some(definition_id));
            assert!(slot.moved_at.is_none());
            let stale = &env["stale"];
            assert_eq!(stale.value, Value::Int(30));
            assert_eq!(stale.moved_at.as_ref(), Some(&moved_at));
            assert_eq!(stale.moved_by.as_deref(), Some("return"));
            let view = stale.view.as_ref().unwrap();
            assert_eq!(view.kind, RuntimeViewKind::Field);
            assert_eq!(view.source_place, "earlier.x");
            assert_eq!(view.bound_at, bound_at);
            let invalidation = view.invalidated_by.as_ref().unwrap();
            assert_eq!(invalidation.span, invalidated_at);
            assert_eq!(invalidation.kind, RuntimeViewInvalidationKind::FieldWrite);
        }
    }

    #[test]
    fn declaration_scope_saves_fresh_bindings_per_iteration() {
        let program = fixture_program(
            "iteration_shadows.hum",
            r#"task iteration_total() -> Int {
  does:
    change total: Int = 0
    change shadow_sum: Int = 0
    for each step in [1, 2] {
      set total = total + step
      let total: Int = total + 10
      set shadow_sum = shadow_sum + total
    }
    return total * 100 + shadow_sum
}
"#,
        );
        let report = run_program(&program, Some("iteration_total"), &[]);
        assert_eq!(
            report.outcome,
            RunOutcome::Success("324".to_string()),
            "{:?}",
            report.diagnostics
        );
    }

    pub(crate) fn integer_sign_native_evidence() {
        let source = include_str!("../programs/integer_sign.hum");
        let parsed = parser::parse_source("programs/integer_sign.hum", source);
        let checked = check::check_parse_output(&parsed);
        assert!(parsed.diagnostics.is_empty());
        assert!(
            checked
                .diagnostics
                .iter()
                .all(|diagnostic| diagnostic.severity != Severity::Error)
        );
        let program = Program {
            files: vec![parsed.file],
        };
        let entry = crate::app_entry::analyze(&program)
            .entry
            .expect("canonical app entry");
        let layout = crate::app_entry::analyze_canonical_native_layout(
            &program,
            "programs/integer_sign.hum",
            Some(&entry),
        )
        .layout
        .expect("canonical native layout");
        let displacement = Program {
            files: vec![parser::parse_source("empty.hum", "").file],
        };
        let _ = crate::typed_failure::analyze_program(&displacement);
        let allowed = allowed_stdout();

        for (value, expected) in [
            (-7, b"negative".as_slice()),
            (-1, b"negative".as_slice()),
            (0, b"zero".as_slice()),
            (1, b"positive".as_slice()),
            (9, b"positive".as_slice()),
        ] {
            let mut output = RecordingOutput::default();
            let observed = run_native_integer_sign(
                &program,
                &checked.diagnostics,
                &layout,
                &[OsString::from(value.to_string())],
                &allowed,
                &mut output,
            )
            .expect("authenticated native run");
            assert_eq!(output.calls, 1);
            assert_eq!(output.writes[0].as_slice(), expected);
            assert_eq!(observed.output_bytes, expected.len());
            assert_eq!(
                (
                    observed.execution.ir_ready,
                    observed.execution.backend_ready
                ),
                (1, 1)
            );
            assert!(observed.execution.clif_sha256.starts_with("sha256:"));
            assert!(matches!(
                observed.execution.target_triple.as_str(),
                "x86_64-pc-windows-msvc" | "x86_64-unknown-linux-gnu"
            ));
        }

        let mut explicit_deny = OperatorGrantPolicy::default();
        explicit_deny.deny("stdout.write").expect("exact deny");
        for (denied, expected) in [
            (
                OperatorGrantPolicy::default(),
                "OutputError.default_empty_grant_set_v0: stdout.write operator consent denied",
            ),
            (
                explicit_deny,
                "OutputError.exact_deny_overrides_allow_v0: stdout.write operator consent denied",
            ),
        ] {
            for raw_args in [
                vec![OsString::from("-7")],
                Vec::new(),
                vec![OsString::from("-7"), OsString::from("9")],
                vec![OsString::from("not-an-int")],
            ] {
                let mut output = RecordingOutput::default();
                let error = run_native_integer_sign(
                    &program,
                    &checked.diagnostics,
                    &layout,
                    &raw_args,
                    &denied,
                    &mut output,
                )
                .expect_err("operator consent must precede native argument handling");
                assert_eq!(
                    error, expected,
                    "M04 denied native execution reached argument handling or backend work"
                );
                assert_eq!(output.calls, 0, "M04 denied native execution wrote output");
            }
        }

        for (raw_args, expected) in [
            (
                Vec::new(),
                "native integer_sign requires exactly one Int argument; got 0",
            ),
            (
                vec![OsString::from("-7"), OsString::from("9")],
                "native integer_sign requires exactly one Int argument; got 2",
            ),
            (
                vec![OsString::from("not-an-int")],
                "`not-an-int` is not an integer literal",
            ),
        ] {
            let mut output = RecordingOutput::default();
            let error = run_native_integer_sign(
                &program,
                &checked.diagnostics,
                &layout,
                &raw_args,
                &allowed,
                &mut output,
            )
            .expect_err("allowed invalid argument must retain its owning diagnostic");
            assert_eq!(error, expected);
            assert_eq!(output.calls, 0);
        }

        let mut rejecting = RecordingOutput {
            fail_on_call: Some(0),
            ..RecordingOutput::default()
        };
        let error = run_native_integer_sign(
            &program,
            &checked.diagnostics,
            &layout,
            &[OsString::from("9")],
            &allowed,
            &mut rejecting,
        )
        .expect_err("adapter rejection must remain typed");
        assert_eq!(
            error,
            "OutputError.adapter_rejected: native output write failed"
        );
        assert_eq!(rejecting.calls, 1);
        assert!(rejecting.writes.is_empty());
    }

    pub(crate) fn constant_text_native_evidence() {
        fn subject(source: &str) -> (Program, Vec<crate::diagnostic::Diagnostic>) {
            let parsed = parser::parse_source("programs/hello_world.hum", source);
            let checked = check::check_parse_output(&parsed);
            assert!(parsed.diagnostics.is_empty(), "{:#?}", parsed.diagnostics);
            assert!(
                checked
                    .diagnostics
                    .iter()
                    .all(|row| row.severity != Severity::Error)
            );
            (
                Program {
                    files: vec![parsed.file],
                },
                checked.diagnostics,
            )
        }
        fn execute(
            source: &str,
            policy: &OperatorGrantPolicy,
            args: &[OsString],
            output: &mut RecordingOutput,
        ) -> Result<super::NativeConstantTextRun, String> {
            let (program, diagnostics) = subject(source);
            let entry = crate::app_entry::analyze(&program).entry.expect("entry");
            let layout = crate::app_entry::analyze_canonical_native_layout(
                &program,
                "programs/hello_world.hum",
                Some(&entry),
            )
            .layout
            .expect("layout");
            let authority = crate::type_check::canonical_constant_text_type_authority(
                &program,
                &layout,
                &diagnostics,
            )
            .expect("constant Text authority");
            run_native_constant_text(
                &program,
                &diagnostics,
                &layout,
                &authority,
                args,
                policy,
                output,
            )
        }

        let source = include_str!("../programs/hello_world.hum");
        let allowed = allowed_stdout();
        let mut output = RecordingOutput::default();
        let observed = execute(source, &allowed, &[], &mut output).expect("native output");
        assert_eq!(output.calls, 1);
        assert_eq!(output.writes, [b"Hello, world!".to_vec()]);
        assert_eq!(observed.output_bytes, 13);
        assert_eq!(
            (
                observed.execution.ir_ready,
                observed.execution.backend_ready
            ),
            (1, 1)
        );

        let changed = source.replace("Hello, world!", "Source-derived!");
        let mut changed_output = RecordingOutput::default();
        execute(&changed, &allowed, &[], &mut changed_output).expect("mutated native output");
        assert_eq!(changed_output.writes, [b"Source-derived!".to_vec()]);

        let mut explicit_deny = OperatorGrantPolicy::default();
        explicit_deny.deny("stdout.write").expect("deny");
        for (policy, args) in [
            (
                OperatorGrantPolicy::default(),
                vec![OsString::from("unexpected")],
            ),
            (explicit_deny, Vec::new()),
        ] {
            let mut denied = RecordingOutput::default();
            let result = execute(source, &policy, &args, &mut denied);
            assert!(
                result
                    .as_ref()
                    .is_err_and(|error| error.starts_with("OutputError."))
                    && denied.calls == 0,
                "denied constant-Text execution reached authenticated JIT or output-adapter activity"
            );
        }
        let mut with_arg = RecordingOutput::default();
        assert_eq!(
            execute(
                source,
                &allowed,
                &[OsString::from("unexpected")],
                &mut with_arg
            )
            .expect_err("zero arguments"),
            "native constant-Text output requires zero arguments; got 1"
        );
        assert_eq!(with_arg.calls, 0);

        let mut rejecting = RecordingOutput {
            fail_on_call: Some(0),
            ..RecordingOutput::default()
        };
        assert_eq!(
            execute(source, &allowed, &[], &mut rejecting).expect_err("adapter rejection"),
            "OutputError.adapter_rejected: native output write failed"
        );
        assert_eq!(rejecting.calls, 1);
        assert!(rejecting.writes.is_empty());
    }

    #[derive(Default)]
    struct RecordingReplay {
        ticks: std::collections::VecDeque<i64>,
        calls: usize,
    }

    impl RecordingReplay {
        fn new(ticks: &[i64]) -> Self {
            Self {
                ticks: ticks.iter().copied().collect(),
                calls: 0,
            }
        }
    }

    impl ReplayAdapter for RecordingReplay {
        fn next_tick(&mut self) -> Option<i64> {
            self.calls += 1;
            self.ticks.pop_front()
        }
    }

    #[derive(Default)]
    struct CountingFileRead {
        calls: usize,
    }

    impl super::FileReadAdapter for CountingFileRead {
        fn open_checked(
            &mut self,
            _path: &OsStr,
        ) -> Result<crate::file_read::OpenedCheckedFile, OpenCheckedFailure> {
            self.calls += 1;
            Err(OpenCheckedFailure::new(
                FileReadAdapterError::IoFailed,
                OpenProgress::NONE,
            ))
        }

        fn read_opened(
            &mut self,
            _opened: crate::file_read::OpenedCheckedFile,
            _limit: FileReadLimit,
        ) -> Result<String, FileReadAdapterError> {
            self.calls += 1;
            Err(FileReadAdapterError::IoFailed)
        }
    }

    #[derive(Default)]
    struct CountingLocality {
        calls: usize,
    }

    impl super::FileLocalityAdapter for CountingLocality {
        fn revalidate(
            &mut self,
            _path: &crate::native_path::ValidatedNativePath,
        ) -> Result<crate::native_path::ValidatedNativePath, super::FileLocalityError> {
            self.calls += 1;
            Err(super::FileLocalityError::Unavailable)
        }
    }

    type CorruptedMovedStateProbe = Result<
        (
            Vec<(&'static str, String)>,
            Vec<crate::diagnostic::Diagnostic>,
        ),
        String,
    >;

    fn test_interpreter<'program, 'output>(
        program: &'program Program,
        diagnostic_occurrences: &DiagnosticOccurrenceSet,
        grant_policy: &'output OperatorGrantPolicy,
        adapters: RunAdapters<'output>,
    ) -> Result<super::Interpreter<'program, 'output>, String> {
        let collector = crate::diagnostic::DiagnosticOccurrenceCollector::from_authority(
            diagnostic_occurrences,
        )
        .map_err(|error| format!("diagnostic invariant failure: {error:?}"))?;
        Ok(super::Interpreter {
            program,
            explicit_calls: None,
            list_replace: Vec::new(),
            list_replace_ownership: Default::default(),
            index_admission: Default::default(),
            index_execution: Default::default(),
            index_text_origin: Default::default(),
            callable_analysis: crate::callable::analyze_program(program),
            predicate_analysis: crate::predicate::analyze_program(program),
            diagnostics: std::cell::RefCell::new(Vec::new()),
            diagnostic_occurrences: std::cell::RefCell::new(collector),
            active_iterations: std::cell::RefCell::new(Vec::new()),
            active_app: std::cell::RefCell::new(None),
            grant_policy,
            output: std::cell::RefCell::new(super::OutputRuntime {
                adapter: adapters.output,
                successful_bytes: 0,
            }),
            replay: std::cell::RefCell::new(super::ReplayRuntime {
                adapter: adapters.replay,
                consumed: 0,
            }),
            file_adapter: std::cell::RefCell::new(adapters.file),
            file_locality: std::cell::RefCell::new(adapters.file_locality),
            output_policies: std::collections::BTreeMap::new(),
            replay_policies: std::collections::BTreeMap::new(),
            file_policies: std::collections::BTreeMap::new(),
            output_call_cursors: std::cell::RefCell::new(std::collections::BTreeMap::new()),
            replay_call_cursors: std::cell::RefCell::new(std::collections::BTreeMap::new()),
            file_call_cursors: std::cell::RefCell::new(std::collections::BTreeMap::new()),
            output_task_call_cursors: std::cell::RefCell::new(std::collections::BTreeMap::new()),
            active_task_route: std::cell::RefCell::new(Vec::new()),
            active_task_definition_ids: std::cell::RefCell::new(Vec::new()),
            active_call_route: std::cell::RefCell::new(Vec::new()),
            active_callable_applications: std::cell::RefCell::new(Vec::new()),
            authority_events: std::cell::RefCell::new(Vec::new()),
        })
    }

    #[test]
    fn text_row_index_missing_facts_refuse_only_authenticated_index_uses() {
        let index = "      change table = text_row_index_new()\n";
        let source = r#"app proof {
  starts with:
    probe
  task probe() -> Unit {
    does:
INDEX      return
  }
}
"#;
        for (name, replacement) in [("missing", index), ("companion", "")] {
            let program = fixture_program("index_facts.hum", &source.replace("INDEX", replacement));
            let source = crate::ownership_check::text_row_index_source(&program);
            if let Some(source) = source {
                let checked = crate::ownership_check::text_row_index_admission(
                    &program,
                    &source.prepare(),
                    &[],
                    None,
                    true,
                );
                let [occurrence] = checked.diagnostics.as_slice() else {
                    panic!("missing index fact must yield exactly one diagnostic");
                };
                assert_eq!(
                    occurrence.cause_key(),
                    crate::diagnostic_catalog::DiagnosticCauseKey::producer_owned(200)
                );
                assert_eq!(occurrence.diagnostic().span.as_ref().unwrap().line, 6);
            } else {
                assert_eq!(name, "companion");
            }
            let authority = runtime_occurrence_authority(&program).unwrap();
            for entry in [None, Some("probe")] {
                let mut output = RecordingOutput::default();
                let mut replay = RecordingReplay::new(&[]);
                let mut files = CountingFileRead::default();
                let mut locality = CountingLocality::default();
                let result = super::run_program_with_admission(
                    &program,
                    &authority,
                    entry,
                    &[],
                    &OperatorGrantPolicy::default(),
                    RunAdapters {
                        output: &mut output,
                        replay: &mut replay,
                        file: &mut files,
                        file_locality: &mut locality,
                    },
                    false,
                    Some(Default::default()),
                );
                if name == "missing" {
                    let diagnostics = result.unwrap_err();
                    let [occurrence] = diagnostics.as_slice() else {
                        panic!("exactly one pre-execution refusal: {diagnostics:?}");
                    };
                    assert_eq!(
                        occurrence.cause_key(),
                        crate::diagnostic_catalog::DiagnosticCauseKey::producer_owned(200)
                    );
                    assert_eq!(occurrence.diagnostic().span.as_ref().unwrap().line, 6);
                } else {
                    let result = result.unwrap();
                    assert!(matches!(
                        result.outcome,
                        super::RunOutcome::AppSuccess | super::RunOutcome::Success(_)
                    ));
                    assert!(result.diagnostics.is_empty());
                }
                assert_eq!(output.calls, 0);
                assert_eq!(files.calls, 0);
            }
        }
    }

    #[test]
    fn text_row_index_runtime_representation_guard_preserves_storage() {
        use super::{Env, IndexTextOrigin, RuntimeBinding, Value};
        use crate::ownership_check::{IndexOperand, IndexOperation};
        use crate::resolve::TextRowIndexOp;
        let program = fixture_program(
            "index_guard.hum",
            r#"task probe(position: UInt) -> Bool {
  does:
    change table = text_row_index_new()
    let inserted = text_row_index_insert(change table, "x", position)
    change output: UInt = 41
    return text_row_index_lookup(borrow table, "x", change output)
}
"#,
        );
        let authority = runtime_occurrence_authority(&program).unwrap();
        let source = crate::ownership_check::text_row_index_source(&program).unwrap();
        let facts = crate::full_type_check::full_type_check_run_facts(&program, &[]).1;
        let admission = crate::ownership_check::text_row_index_admission(
            &program,
            &source.prepare(),
            &facts.text_row_index,
            None,
            true,
        );
        assert!(
            admission.diagnostics.is_empty(),
            "{:?}",
            admission.diagnostics
        );
        let mut output_adapter = RecordingOutput::default();
        let mut replay = RecordingReplay::new(&[]);
        let mut files = CountingFileRead::default();
        let mut locality = CountingLocality::default();
        let policy = OperatorGrantPolicy::default();
        let interpreter = test_interpreter(
            &program,
            &authority,
            &policy,
            RunAdapters {
                output: &mut output_adapter,
                replay: &mut replay,
                file: &mut files,
                file_locality: &mut locality,
            },
        )
        .unwrap();
        let table = std::rc::Rc::new(std::cell::RefCell::new(std::collections::HashMap::from([
            ("x".to_string(), 3),
        ])));
        let mut env = Env::new();
        let mut insert = None;
        let mut lookup = None;
        for ((task, file, line, column), op) in &admission.operations {
            match op {
                IndexOperation::Insert(index, _, IndexOperand::Binding(position)) => {
                    let mut index_slot =
                        RuntimeBinding::mutable_local(Value::TextRowIndex(table.clone()), false);
                    index_slot.definition_id = Some(index.definition.clone());
                    env.insert(index.name.clone(), index_slot);
                    let mut row_slot = RuntimeBinding::local(Value::Int(-5), false);
                    row_slot.definition_id = Some(position.definition.clone());
                    env.insert(position.name.clone(), row_slot);
                    interpreter
                        .active_task_definition_ids
                        .borrow_mut()
                        .push(task.clone());
                    insert = Some(crate::diagnostic::Span::new(file, *line, *column));
                }
                IndexOperation::Lookup(_, _, output) => {
                    let mut output_slot = RuntimeBinding::mutable_local(Value::Bool(false), false);
                    output_slot.definition_id = Some(output.definition.clone());
                    env.insert(output.name.clone(), output_slot);
                    lookup = Some(crate::diagnostic::Span::new(file, *line, *column));
                }
                _ => {}
            }
        }
        interpreter.index_admission.replace(admission);
        for (op, expression, args, span) in [
            (
                TextRowIndexOp::Insert,
                "text_row_index_insert(change table, \"x\", position)",
                "change table, \"x\", position",
                insert.unwrap(),
            ),
            (
                TextRowIndexOp::Lookup,
                "text_row_index_lookup(borrow table, \"x\", change output)",
                "borrow table, \"x\", change output",
                lookup.unwrap(),
            ),
        ] {
            let _origin = IndexTextOrigin::enter(
                &interpreter.index_text_origin,
                (expression.as_ptr() as usize, expression.len()),
            );
            assert!(
                interpreter
                    .eval_text_row_index(op, expression, args, &mut env, &span)
                    .is_err()
            );
            assert_eq!(
                *table.borrow(),
                std::collections::HashMap::from([("x".to_string(), 3)])
            );
            assert_eq!(env["output"].value, Value::Bool(false));
        }
    }

    #[test]
    fn list_replace_checked_dispatch_preserves_storage_without_cloning() {
        use super::{CloneSentinel, Env, Evaluated, RuntimeBinding, Value};
        let program = fixture_program(
            "replace_storage.hum",
            r#"task replace_at(index: UInt) -> Bool {
  does:
    change rows: List UInt = [1]
    change incoming: UInt = 42
    return list_replace(change rows, index, change incoming)
}
"#,
        );
        let authority = runtime_occurrence_authority(&program).unwrap();
        let checked = crate::full_type_check::check_stage_outcome(&program, &[], false).unwrap();
        assert!(checked.diagnostics.is_empty(), "{:?}", checked.diagnostics);
        let ownership = crate::ownership_check::list_replace_admission(&program, None);
        assert!(
            ownership.diagnostics.is_empty(),
            "{:?}",
            ownership.diagnostics
        );
        assert!(
            ownership
                .untyped_site(&checked.list_replace_types)
                .is_none()
        );
        assert_eq!(checked.list_replace_types.len(), 1);
        let mut output = RecordingOutput::default();
        let mut replay = RecordingReplay::new(&[]);
        let mut files = CountingFileRead::default();
        let mut locality = CountingLocality::default();
        let policy = OperatorGrantPolicy::default();
        let mut interpreter = test_interpreter(
            &program,
            &authority,
            &policy,
            RunAdapters {
                output: &mut output,
                replay: &mut replay,
                file: &mut files,
                file_locality: &mut locality,
            },
        )
        .unwrap();
        interpreter.list_replace = checked.list_replace_types;
        interpreter.list_replace_ownership = ownership;

        let mut rows = (0..8192).map(Value::Int).collect::<Vec<_>>();
        rows[10] = Value::CloneSentinel(CloneSentinel);
        let storage = rows.as_ptr();
        let capacity = rows.capacity();
        let mut env = Env::from([
            (
                "rows".into(),
                RuntimeBinding::mutable_local(Value::List(rows), false),
            ),
            (
                "incoming".into(),
                RuntimeBinding::mutable_local(Value::Int(42), false),
            ),
            (
                "index".into(),
                RuntimeBinding::local(Value::Int(4096), false),
            ),
        ]);
        env.get_mut("rows").unwrap().list_replace_checked_type = Some(std::rc::Rc::new(
            super::ListReplaceElement::List(Box::new(super::ListReplaceElement::UInt)),
        ));
        env.get_mut("incoming").unwrap().list_replace_checked_type =
            Some(std::rc::Rc::new(super::ListReplaceElement::UInt));
        let span = &interpreter.list_replace[0].span;
        let replace = |env: &mut Env| {
            interpreter.eval_expr(
                "list_replace(change rows, index, change incoming)",
                env,
                span,
                "replace_at",
            )
        };
        let inspect = |env: &Env, selected, incoming| {
            let Value::List(rows) = &env["rows"].value else {
                panic!("list representation changed")
            };
            assert_eq!(rows.as_ptr(), storage);
            assert_eq!(rows.capacity(), capacity);
            assert_eq!(rows.len(), 8192);
            for (index, row) in rows.iter().enumerate() {
                match index {
                    10 => assert_eq!(*row, Value::CloneSentinel(CloneSentinel)),
                    4096 => assert_eq!(*row, Value::Int(selected)),
                    _ => assert_eq!(*row, Value::Int(index as i64)),
                }
            }
            assert_eq!(env["incoming"].value, incoming);
        };
        assert_eq!(replace(&mut env), Ok(Evaluated::Value(Value::Bool(true))));
        inspect(&env, 42, Value::Int(4096));
        assert_eq!(replace(&mut env), Ok(Evaluated::Value(Value::Bool(true))));
        inspect(&env, 4096, Value::Int(42));
        env.get_mut("index").unwrap().value = Value::Int(i64::MAX);
        assert_eq!(replace(&mut env), Ok(Evaluated::Value(Value::Bool(false))));
        inspect(&env, 4096, Value::Int(42));
        env.get_mut("incoming").unwrap().value = Value::Int(-1);
        assert!(replace(&mut env).unwrap_err().contains("incoming value"));
        inspect(&env, 4096, Value::Int(-1));
    }

    fn probe_corrupted_moved_state_branches<'output>(
        program: &Program,
        diagnostic_occurrences: &DiagnosticOccurrenceSet,
        grant_policy: &'output OperatorGrantPolicy,
        adapters: RunAdapters<'output>,
    ) -> CorruptedMovedStateProbe {
        let interpreter =
            test_interpreter(program, diagnostic_occurrences, grant_policy, adapters)?;
        let move_span = crate::diagnostic::Span::new("corrupted-after-preflight.hum", 11, 5);
        let use_span = crate::diagnostic::Span::new("corrupted-after-preflight.hum", 12, 5);
        let mut binding = super::RuntimeBinding::mutable_local(super::Value::Int(7), false);
        binding.moved_at = Some(move_span);
        binding.moved_by = Some("test-only post-preflight corruption".to_string());
        let mut env = super::Env::new();
        env.insert("value".to_string(), binding);
        let results = vec![
            (
                "read_value",
                interpreter
                    .read_value(&env, "value", &use_span, "corrupted_probe")
                    .expect_err("corrupted read must hit the defensive moved-state branch"),
            ),
            (
                "read_consume_value",
                interpreter
                    .read_consume_value(&env, "value", &use_span, "corrupted_probe")
                    .expect_err("corrupted consume must hit the defensive moved-state branch"),
            ),
            (
                "ensure_can_set",
                interpreter
                    .ensure_can_set(&env, "value", "value", &use_span, "corrupted_probe")
                    .expect_err("corrupted set must hit the defensive moved-state branch"),
            ),
        ];
        let diagnostics = interpreter.diagnostics.borrow().clone();
        Ok((results, diagnostics))
    }

    /// Distinctive volume serial for the fabricated Windows test identity.
    /// `unproven_for_test` attaches `Windows(ClassifiedDrive)` evidence
    /// with no observed serial and no recorded disk numbers, so these
    /// fixtures exercise the live backing bind's missing-observation
    /// (trust-coverable) path; the bind's contradiction matrix is covered
    /// by direct unit tests below.
    #[cfg(windows)]
    const WINDOWS_TEST_VOLUME_SERIAL: u64 = 0xC0DE_1234;

    /// Distinctive 128-bit file ID for the fabricated Windows test identity.
    #[cfg(windows)]
    const WINDOWS_TEST_FILE_ID: [u8; 16] = [
        0xF0, 0x0D, 0x42, 0x42, 0x00, 0x00, 0x00, 0x00, //
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01,
    ];

    #[cfg(windows)]
    struct RecordingFileRead {
        open_error: Option<OpenCheckedFailure>,
        read_result: Result<String, FileReadAdapterError>,
        opened_identity: super::FileObjectIdentity,
        opened_volume: Option<windows_drive_locality::OpenedVolumeObservation>,
        calls: usize,
        read_calls: usize,
        paths: Vec<OsString>,
    }

    #[cfg(windows)]
    impl RecordingFileRead {
        fn success(text: &str) -> Self {
            Self {
                open_error: None,
                read_result: Ok(text.to_string()),
                opened_identity: super::FileObjectIdentity::WindowsVolumeFile {
                    volume_serial: WINDOWS_TEST_VOLUME_SERIAL,
                    file_id: WINDOWS_TEST_FILE_ID,
                },
                opened_volume: None,
                calls: 0,
                read_calls: 0,
                paths: Vec::new(),
            }
        }

        fn failure(error: FileReadAdapterError) -> Self {
            Self {
                open_error: Some(OpenCheckedFailure::new(error, OpenProgress::NONE)),
                read_result: Err(error),
                opened_identity: super::FileObjectIdentity::WindowsVolumeFile {
                    volume_serial: WINDOWS_TEST_VOLUME_SERIAL,
                    file_id: WINDOWS_TEST_FILE_ID,
                },
                opened_volume: None,
                calls: 0,
                read_calls: 0,
                paths: Vec::new(),
            }
        }
    }

    #[cfg(windows)]
    impl FileReadAdapter for RecordingFileRead {
        fn open_checked(&mut self, path: &OsStr) -> Result<OpenedCheckedFile, OpenCheckedFailure> {
            self.calls += 1;
            self.paths.push(path.to_os_string());
            match self.open_error {
                Some(failure) => Err(failure),
                None => Ok(OpenedCheckedFile {
                    handle: None,
                    // The test double fabricates a matching walked identity:
                    // production captures the walked identity from the final
                    // component's reparse-point-blind open. A mismatch is
                    // injected by overriding `opened_identity` after
                    // construction.
                    walked_identity: Some(self.opened_identity),
                    opened_identity: self.opened_identity,
                    opened_volume: self.opened_volume.clone(),
                }),
            }
        }

        fn read_opened(
            &mut self,
            _opened: OpenedCheckedFile,
            _limit: FileReadLimit,
        ) -> Result<String, FileReadAdapterError> {
            self.read_calls += 1;
            self.read_result.clone()
        }
    }

    #[cfg(windows)]
    #[derive(Debug, Clone, Copy)]
    enum InjectedLocality {
        // Grant-first (decision 0029 §14): the live classifier never emits
        // `FixedLocal`, so the injected Windows locality mirrors the live
        // insufficient-evidence verdict (`Unproven` + matching trust) rather
        // than the stale `FixedLocal` seam.
        Unproven,
        Unavailable,
        Unsafe,
    }

    #[cfg(windows)]
    struct RecordingLocality {
        result: InjectedLocality,
        calls: usize,
    }

    #[cfg(windows)]
    impl FileLocalityAdapter for RecordingLocality {
        fn revalidate(
            &mut self,
            path: &ValidatedNativePath,
        ) -> Result<ValidatedNativePath, FileLocalityError> {
            self.calls += 1;
            match self.result {
                InjectedLocality::Unproven => Ok(path.unproven_for_test()),
                InjectedLocality::Unavailable => Err(FileLocalityError::Unavailable),
                InjectedLocality::Unsafe => Err(FileLocalityError::UnsafePath),
            }
        }
    }

    fn allowed_stdout() -> OperatorGrantPolicy {
        let mut policy = OperatorGrantPolicy::default();
        policy.allow("stdout.write").expect("exact allow");
        policy
    }

    fn allowed_replay_and_stdout() -> OperatorGrantPolicy {
        let mut policy = allowed_stdout();
        policy.allow("clock.replay").expect("exact replay allow");
        policy
    }

    /// P1-5: human-vs-JSON execution parity with supplied replay ticks.
    /// The JSON capture path must honor the supplied replay ticks exactly
    /// as the human path does: same program, same ticks, same output bytes.
    #[test]
    fn json_and_human_replay_ticks_produce_identical_output() {
        let program = fixture_program(
            "examples/probes/runner_replay_clock.hum",
            include_str!("../examples/probes/runner_replay_clock.hum"),
        );
        let ticks = vec![1i64, 7];

        // Human path: run_program_with_adapters with RunnerReplayAdapter.
        let mut human_output = RecordingOutput::default();
        let mut human_replay = super::RunnerReplayAdapter::new(ticks.clone());
        let human_report = run_program_with_adapters(
            &program,
            None,
            &[],
            &allowed_replay_and_stdout(),
            &mut human_output,
            &mut human_replay,
        );
        assert_eq!(human_report.outcome, RunOutcome::AppSuccess);

        // JSON path: run_command_capture_json with the same ticks.
        let (_exit_code, json_bytes, json_report) = super::run_command_capture_json(
            &program,
            &[],
            &crate::diagnostic::DiagnosticOccurrenceSet::default(),
            None,
            &[],
            &allowed_replay_and_stdout(),
            &ticks,
            None,
            None,
        );
        assert_eq!(json_report.outcome, RunOutcome::AppSuccess);

        // The output bytes must be identical: the JSON path honored the
        // supplied ticks exactly as the human path did.
        let human_bytes: Vec<u8> = human_output
            .writes
            .iter()
            .flat_map(|w| w.iter().copied())
            .collect();
        assert_eq!(
            human_bytes, json_bytes,
            "human and JSON replay outputs must match"
        );
        // Both consumed the same ticks: the program wrote "seven" (tick 7
        // at index 1), proving tick order was preserved in both.
        assert_eq!(human_bytes, b"seven");
    }

    #[cfg(windows)]
    fn exact_file_policy(path: &OsStr, deny: bool) -> OperatorGrantPolicy {
        let mut policy = allowed_stdout();
        let mut grant = OsString::from("files.read=");
        grant.push(path);
        policy.allow_os(&grant).expect("exact native file allow");
        if deny {
            policy.deny("files.read").expect("exact file deny");
        }
        policy
    }

    #[cfg(windows)]
    fn integrated_policy(path: &OsStr) -> OperatorGrantPolicy {
        // The integrated app reads the file under external trust, so its
        // fixtures attest the exact path — matching the unix
        // `trust_admission_policy`. The authority-precedence fixtures stay
        // on the untrusted `exact_file_policy`: deny/outside-grant must
        // reject before locality regardless of attestation.
        let mut policy = exact_file_policy(path, false);
        let mut trust = OsString::from("files.read=");
        trust.push(path);
        policy
            .trust_locality_os(&trust)
            .expect("matching trust-locality attestation");
        policy.allow("clock.replay").expect("exact replay allow");
        policy
    }

    /// Windows trust-admission policy for a single file read: the exact
    /// `files.read` allow for `path` plus the matching `--trust-locality`
    /// attestation for the same path — the triple equality the
    /// external-trust gate requires. Mirrors the unix
    /// `trust_admission_policy`; used only by fixtures whose intended
    /// owner is admission (successful read, read-error, replay, and
    /// adapter-failure causes). The negative authority-precedence
    /// fixtures stay on the untrusted `exact_file_policy`.
    #[cfg(windows)]
    fn trusted_file_policy(path: &OsStr) -> OperatorGrantPolicy {
        let mut policy = exact_file_policy(path, false);
        let mut trust = OsString::from("files.read=");
        trust.push(path);
        policy
            .trust_locality_os(&trust)
            .expect("matching trust-locality attestation");
        policy
    }

    #[cfg(windows)]
    fn run_integrated_fixture(
        path: &OsStr,
        file_text: &str,
        ticks: &[i64],
        policy: &OperatorGrantPolicy,
    ) -> (
        RunReport,
        RecordingOutput,
        RecordingReplay,
        RecordingLocality,
        RecordingFileRead,
    ) {
        let program = fixture_program(
            "examples/probes/integrated_local_app.hum",
            include_str!("../examples/probes/integrated_local_app.hum"),
        );
        let mut output = RecordingOutput::default();
        let mut replay = RecordingReplay::new(ticks);
        let mut locality = RecordingLocality {
            result: InjectedLocality::Unproven,
            calls: 0,
        };
        let mut files = RecordingFileRead::success(file_text);
        let report = run_program_with_file_adapters(
            &program,
            None,
            &[path.to_os_string()],
            policy,
            RunAdapters {
                output: &mut output,
                replay: &mut replay,
                file_locality: &mut locality,
                file: &mut files,
            },
        );
        (report, output, replay, locality, files)
    }

    #[cfg(windows)]
    #[test]
    fn integrated_local_app_is_repeatable_for_complete_inputs() {
        let path = OsString::from(format!("C:{}session-ae{}input.txt", '\\', '\\'));
        let text = "Hum reads exact UTF-8: lambda=λ\n";
        let policy = integrated_policy(&path);

        let first = run_integrated_fixture(&path, text, &[7], &policy);
        let second = run_integrated_fixture(&path, text, &[7], &policy);

        assert_eq!(first.0, second.0);
        assert_eq!(first.0.outcome, RunOutcome::AppSuccess);
        assert!(first.0.diagnostics.is_empty());
        assert_eq!(
            first.1.writes,
            vec![text.as_bytes().to_vec(), b"seven".to_vec()]
        );
        assert_eq!(first.1.calls, 2);
        assert_eq!(first.2.calls, 1);
        assert_eq!(first.3.calls, 1);
        assert_eq!(first.4.calls, 1);
        assert_eq!(first.4.paths, vec![path.clone()]);
        assert_eq!(second.1.writes, first.1.writes);
        assert_eq!(second.2.calls, first.2.calls);
        assert_eq!(second.3.calls, first.3.calls);
        assert_eq!(second.4.calls, first.4.calls);

        let changed_tick = run_integrated_fixture(&path, text, &[8], &policy);
        assert_eq!(changed_tick.0.outcome, RunOutcome::AppSuccess);
        assert_eq!(
            changed_tick.1.writes,
            vec![text.as_bytes().to_vec(), b"other".to_vec()]
        );

        let changed_bytes = run_integrated_fixture(&path, "changed input\n", &[7], &policy);
        assert_eq!(changed_bytes.0.outcome, RunOutcome::AppSuccess);
        assert_eq!(
            changed_bytes.1.writes,
            vec![b"changed input\n".to_vec(), b"seven".to_vec()]
        );
    }

    #[cfg(windows)]
    #[test]
    fn integrated_local_app_missing_file_keeps_outer_to_root_cause() {
        let program = fixture_program(
            "examples/probes/integrated_local_app.hum",
            include_str!("../examples/probes/integrated_local_app.hum"),
        );
        let path = OsString::from(format!("C:{}session-ae{}missing.txt", '\\', '\\'));
        let mut output = RecordingOutput::default();
        let mut replay = RecordingReplay::new(&[7]);
        let mut locality = RecordingLocality {
            result: InjectedLocality::Unproven,
            calls: 0,
        };
        let mut files = RecordingFileRead::failure(FileReadAdapterError::NotFound);
        let report = run_program_with_file_adapters(
            &program,
            None,
            std::slice::from_ref(&path),
            &integrated_policy(&path),
            RunAdapters {
                output: &mut output,
                replay: &mut replay,
                file_locality: &mut locality,
                file: &mut files,
            },
        );
        let RunOutcome::AppFailure(ref chain) = report.outcome else {
            panic!("expected typed app failure, got {:?}", report.outcome);
        };
        assert!(chain.contains("failure: IntegratedAppError.file"));
        assert!(chain.contains("caused by: FileReadError.not_found"));
        assert!(chain.contains("while calling `files_read_text`"));
        assert!(chain.contains("originated at examples/probes/integrated_local_app.hum:33:22"));
        assert!(!chain.contains("runtime trap"));
        assert_eq!(locality.calls, 1);
        assert_eq!(files.calls, 1);
        assert_eq!(replay.calls, 0);
        assert_eq!(output.calls, 0);
    }

    #[cfg(windows)]
    #[test]
    fn integrated_local_app_exact_denies_precede_their_adapters() {
        let path = OsString::from(format!("C:{}session-ae{}input.txt", '\\', '\\'));
        let text = "must remain adapter-bounded";

        let mut file_denied = integrated_policy(&path);
        file_denied.deny("files.read").expect("exact file deny");
        let file = run_integrated_fixture(&path, text, &[7], &file_denied);
        assert!(
            matches!(&file.0.outcome, RunOutcome::AppFailure(chain) if chain.contains("FileReadError.denied"))
        );
        assert_eq!(
            (file.1.calls, file.2.calls, file.3.calls, file.4.calls),
            (0, 0, 0, 0)
        );

        let mut replay_denied = integrated_policy(&path);
        replay_denied
            .deny("clock.replay")
            .expect("exact replay deny");
        let replay = run_integrated_fixture(&path, text, &[7], &replay_denied);
        assert!(
            matches!(&replay.0.outcome, RunOutcome::AppFailure(chain) if chain.contains("ReplayClockError.denied"))
        );
        assert_eq!(
            (
                replay.1.calls,
                replay.2.calls,
                replay.3.calls,
                replay.4.calls
            ),
            (0, 0, 1, 1)
        );

        let mut output_denied = integrated_policy(&path);
        output_denied
            .deny("stdout.write")
            .expect("exact output deny");
        let output = run_integrated_fixture(&path, text, &[7], &output_denied);
        assert!(
            matches!(&output.0.outcome, RunOutcome::AppFailure(chain) if chain.contains("OutputError.denied"))
        );
        assert_eq!(
            (
                output.1.calls,
                output.2.calls,
                output.3.calls,
                output.4.calls
            ),
            (0, 1, 1, 1)
        );

        for report in [&file.0, &replay.0, &output.0] {
            assert!(report.authority_events.iter().any(|event| {
                event.operator_allow_present
                    && event.operator_deny_present
                    && event.effective_decision == "deny"
                    && !event.adapter_called
            }));
        }
    }

    #[cfg(windows)]
    #[test]
    fn opaque_native_path_entry_runs_fixed_output_without_candidate_access() {
        let program = fixture_program(
            "examples/probes/opaque_native_path.hum",
            include_str!("../examples/probes/opaque_native_path.hum"),
        );
        let mut output = RecordingOutput::default();
        let mut replay = RecordingReplay::new(&[]);
        let args = vec![OsString::from(format!(
            "C:{}hum-session-ab{}definitely-missing.bin",
            char::from(92),
            char::from(92)
        ))];
        let report = run_program_with_adapters(
            &program,
            None,
            &args,
            &allowed_stdout(),
            &mut output,
            &mut replay,
        );
        assert_eq!(report.outcome, RunOutcome::AppSuccess);
        assert_eq!(output.writes, vec![b"path accepted".to_vec()]);
        assert_eq!(output.calls, 1);
        assert_eq!(replay.calls, 0);

        let path_source = include_str!("native_path.rs");
        let grant_source = include_str!("operator_grant.rs");
        for forbidden in [
            concat!(".meta", "data("),
            concat!("File::", "open("),
            concat!("canonical", "ize("),
            concat!("read_", "to_string("),
            concat!("read_", "to_end("),
        ] {
            assert!(!path_source.contains(forbidden));
            assert!(!grant_source.contains(forbidden));
        }
    }

    #[cfg(windows)]
    #[test]
    fn runtime_path_value_preserves_non_string_code_units() {
        use std::os::windows::ffi::{OsStrExt, OsStringExt};

        let units = vec![
            u16::from(b'C'),
            u16::from(b':'),
            u16::from(b'\\'),
            u16::from(b'o'),
            u16::from(b'p'),
            u16::from(b'a'),
            u16::from(b'q'),
            u16::from(b'u'),
            u16::from(b'e'),
            u16::from(b'\\'),
            0xd800,
        ];
        let raw = OsString::from_wide(&units);
        let value = parse_arg("Path", &raw, true).expect("runner-owned native Path");
        let Value::Path(path) = value else {
            panic!("expected opaque Path value");
        };
        assert_eq!(path.as_os_str().encode_wide().collect::<Vec<_>>(), units);
        assert!(matches!(
            path.locality(),
            "fixed_local_v0" | "locality_unclassified"
        ));
        let direct = format!("C:{}opaque", char::from(92));
        assert!(
            parse_arg("Path", OsStr::new(&direct), false)
                .unwrap_err()
                .contains("structural app entry")
        );
    }

    #[cfg(windows)]
    #[test]
    fn exact_file_read_writes_checked_utf8_and_joins_forensic_events() {
        let program = fixture_program(
            "examples/probes/exact_file_read.hum",
            include_str!("../examples/probes/exact_file_read.hum"),
        );
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("fixtures/file_read/session_ad_utf8.txt")
            .into_os_string();
        let text = "Hum reads exact UTF-8: lambda=λ\n";
        let mut output = RecordingOutput::default();
        let mut replay = RecordingReplay::new(&[]);
        let mut locality = RecordingLocality {
            result: InjectedLocality::Unproven,
            calls: 0,
        };
        let mut files = RecordingFileRead::success(text);
        let report = run_program_with_file_adapters(
            &program,
            None,
            std::slice::from_ref(&path),
            &trusted_file_policy(&path),
            RunAdapters {
                output: &mut output,
                replay: &mut replay,
                file_locality: &mut locality,
                file: &mut files,
            },
        );

        assert_eq!(report.outcome, RunOutcome::AppSuccess);
        assert_eq!(output.writes, vec![text.as_bytes().to_vec()]);
        assert_eq!(output.calls, 1);
        assert_eq!(locality.calls, 1);
        assert_eq!(files.calls, 1);
        assert_eq!(files.paths.as_slice(), std::slice::from_ref(&path));
        let file_events = report
            .authority_events
            .iter()
            .filter(|event| event.capability_id == "files.read")
            .collect::<Vec<_>>();
        assert_eq!(file_events.len(), 2);
        assert_eq!(file_events[0].request_id, file_events[1].request_id);
        assert_eq!(file_events[0].native_path_identity, Some(path.clone()));
        assert_eq!(file_events[0].native_path_matched, Some(true));
        assert_eq!(
            file_events[1].locality_status,
            Some("locality_unclassified")
        );
        assert_eq!(
            file_events[1].locality_classification,
            Some("external-trust")
        );
        assert_eq!(file_events[1].byte_count, text.len());
        assert!(file_events[1].adapter_called);
        assert_eq!(
            file_events[1].source_route,
            ["exact_file_read_probe", "run_tool"]
        );
        assert_eq!(file_events[1].source_route_spans.len(), 1);
    }

    #[cfg(windows)]
    #[test]
    fn file_authority_precedence_rejects_before_locality_or_candidate_adapter() {
        let program = fixture_program(
            "examples/probes/exact_file_read.hum",
            include_str!("../examples/probes/exact_file_read.hum"),
        );
        let input = OsString::from(format!("C:{}session-ad{}input.txt", '\\', '\\'));
        let other = OsString::from(format!("C:{}session-ad{}other.txt", '\\', '\\'));

        let cases = [
            (allowed_stdout(), "FileReadError.denied"),
            (exact_file_policy(&input, true), "FileReadError.denied"),
            (
                exact_file_policy(&other, false),
                "FileReadError.outside_grant",
            ),
        ];
        for (policy, expected) in cases {
            let mut output = RecordingOutput::default();
            let mut replay = RecordingReplay::new(&[]);
            let mut locality = RecordingLocality {
                result: InjectedLocality::Unproven,
                calls: 0,
            };
            let mut files = RecordingFileRead::success("must not read");
            let report = run_program_with_file_adapters(
                &program,
                None,
                std::slice::from_ref(&input),
                &policy,
                RunAdapters {
                    output: &mut output,
                    replay: &mut replay,
                    file_locality: &mut locality,
                    file: &mut files,
                },
            );
            let RunOutcome::AppFailure(chain) = report.outcome else {
                panic!("expected typed app failure, got {:?}", report.outcome);
            };
            assert!(chain.contains("failure: FileAppError.file"));
            assert!(chain.contains(&format!("caused by: {expected}")));
            assert!(chain.contains("while calling `files_read_text`"));
            assert!(!chain.contains("runtime trap"));
            assert_eq!(locality.calls, 0);
            assert_eq!(files.calls, 0);
            assert_eq!(output.calls, 0);
            let exercise = report
                .authority_events
                .iter()
                .find(|event| {
                    event.capability_id == "files.read" && event.event_kind == "operation_exercise"
                })
                .expect("file exercise");
            assert!(!exercise.adapter_called);
        }
    }

    #[cfg(windows)]
    #[test]
    fn locality_and_every_file_adapter_failure_are_typed_and_causal() {
        let program = fixture_program(
            "examples/probes/exact_file_read.hum",
            include_str!("../examples/probes/exact_file_read.hum"),
        );
        let input = OsString::from(format!("C:{}session-ad{}input.txt", '\\', '\\'));

        for (locality_result, adapter_error, expected, expected_file_calls) in [
            (
                InjectedLocality::Unavailable,
                FileReadAdapterError::IoFailed,
                "FileReadError.unavailable",
                0,
            ),
            (
                InjectedLocality::Unsafe,
                FileReadAdapterError::IoFailed,
                "FileReadError.unsafe_path",
                0,
            ),
            (
                InjectedLocality::Unproven,
                FileReadAdapterError::UnsafePath,
                "FileReadError.unsafe_path",
                1,
            ),
            (
                InjectedLocality::Unproven,
                FileReadAdapterError::NotFound,
                "FileReadError.not_found",
                1,
            ),
            (
                InjectedLocality::Unproven,
                FileReadAdapterError::NotFile,
                "FileReadError.not_file",
                1,
            ),
            (
                InjectedLocality::Unproven,
                FileReadAdapterError::TooLarge,
                "FileReadError.too_large",
                1,
            ),
            (
                InjectedLocality::Unproven,
                FileReadAdapterError::InvalidUtf8,
                "FileReadError.invalid_utf8",
                1,
            ),
            (
                InjectedLocality::Unproven,
                FileReadAdapterError::IoFailed,
                "FileReadError.io_failed",
                1,
            ),
        ] {
            let mut output = RecordingOutput::default();
            let mut replay = RecordingReplay::new(&[]);
            let mut locality = RecordingLocality {
                result: locality_result,
                calls: 0,
            };
            let mut files = RecordingFileRead::failure(adapter_error);
            let report = run_program_with_file_adapters(
                &program,
                None,
                std::slice::from_ref(&input),
                &trusted_file_policy(&input),
                RunAdapters {
                    output: &mut output,
                    replay: &mut replay,
                    file_locality: &mut locality,
                    file: &mut files,
                },
            );
            let RunOutcome::AppFailure(chain) = report.outcome else {
                panic!("expected typed app failure, got {:?}", report.outcome);
            };
            assert!(chain.contains("failure: FileAppError.file"));
            assert!(chain.contains(&format!("caused by: {expected}")));
            assert!(chain.contains("originated at examples/probes/exact_file_read.hum:31:22"));
            assert_eq!(locality.calls, 1);
            assert_eq!(files.calls, expected_file_calls);
            assert_eq!(output.calls, 0);
        }
    }

    // WO29 Slice A focused controls (Leaf C).
    //
    // Unix trust-path controls execute the real `eval_files_read_text`
    // pipeline with injected adapters: the attestation and the allow name
    // the same absolute path, so admission classifies `external-trust`
    // without needing the (Leaf A) proof seam. The counting file double
    // asserts `read_opened` is never called after a rejection.
    //
    // Proof-path controls (a), (a2), (c)/(g) pin `bind_proof_evidence`
    // directly. They require Leaf A's `LocalityEvidence` (contract §
    // src/native_path.rs) and the `linux-drive-locality` crate, so they
    // compile at slice integration; the pipeline's step-6-before-step-7
    // ordering is executed by the trust-path rejection tests (same gate
    // shape, counting double).

    #[cfg(unix)]
    #[derive(Default)]
    struct PassthroughLocality {
        calls: usize,
    }

    #[cfg(unix)]
    impl FileLocalityAdapter for PassthroughLocality {
        fn revalidate(
            &mut self,
            path: &ValidatedNativePath,
        ) -> Result<ValidatedNativePath, FileLocalityError> {
            self.calls += 1;
            // The test double performs the runtime host classification that
            // the production `HostFileLocalityAdapter` does: the path
            // arrives lexically-validated (no evidence); classification
            // happens here, after the allowed decision.
            crate::native_path::classify_native_path(path)
                .map_err(|_| FileLocalityError::UnsafePath)
        }
    }

    /// Counting split-trait double: `open_checked` fabricates an
    /// `OpenedCheckedFile` (or fails with the injected error);
    /// `read_opened` overrides the `None`-handle fail-closed default and
    /// returns the canned text. `read_calls` proves rejections precede
    /// payload consumption.
    #[cfg(unix)]
    struct TrustPathFileRead {
        open_error: Option<OpenCheckedFailure>,
        text: String,
        walked_identity: Option<FileObjectIdentity>,
        opened_identity: FileObjectIdentity,
        open_calls: usize,
        read_calls: usize,
    }

    #[cfg(unix)]
    impl TrustPathFileRead {
        fn success(text: &str, opened_identity: FileObjectIdentity) -> Self {
            Self {
                open_error: None,
                text: text.to_string(),
                walked_identity: Some(opened_identity),
                opened_identity,
                open_calls: 0,
                read_calls: 0,
            }
        }
    }

    #[cfg(unix)]
    impl FileReadAdapter for TrustPathFileRead {
        fn open_checked(&mut self, _path: &OsStr) -> Result<OpenedCheckedFile, OpenCheckedFailure> {
            self.open_calls += 1;
            match self.open_error {
                Some(failure) => Err(failure),
                None => Ok(OpenedCheckedFile {
                    handle: None,
                    walked_identity: self.walked_identity,
                    opened_identity: self.opened_identity,
                }),
            }
        }

        fn read_opened(
            &mut self,
            _opened: OpenedCheckedFile,
            _limit: FileReadLimit,
        ) -> Result<String, FileReadAdapterError> {
            self.read_calls += 1;
            Ok(self.text.clone())
        }
    }

    /// stdout.write allowed, files.read allowed for `path`, and a matching
    /// `--trust-locality` attestation for the same path: the triple equality
    /// the trust path requires.
    #[cfg(unix)]
    fn trust_admission_policy(path: &OsStr) -> OperatorGrantPolicy {
        let mut policy = allowed_stdout();
        let mut allow = OsString::from("files.read=");
        allow.push(path);
        policy.allow_os(&allow).expect("exact native file allow");
        let mut trust = OsString::from("files.read=");
        trust.push(path);
        policy
            .trust_locality_os(&trust)
            .expect("trust-locality attestation");
        policy
    }

    /// P1-3 consent ordering: authority (allow decision) and exact-grant
    /// matching precede host classification. A trust attestation without a
    /// matching allow (trust-without-allow), and a denied request, are both
    /// rejected BEFORE the locality adapter runs: no mountinfo read, no
    /// path stat, no classifier call. The `PassthroughLocality` call count
    /// proves the classifier never ran.
    #[cfg(unix)]
    #[test]
    fn consent_precedes_classification_trust_without_allow_and_denied() {
        let path = OsString::from("/tmp/hum-wo29-slice-a-trust/input.txt");

        // Case 1: trust attestation WITHOUT a matching allow. The operator
        // attested the path, but there is no allow grant: the decision is
        // denied, and classification must not run.
        {
            let mut policy = allowed_stdout();
            let mut trust = OsString::from("files.read=");
            trust.push(&path);
            policy
                .trust_locality_os(&trust)
                .expect("trust-locality attestation");
            let opened_identity = FileObjectIdentity::UnixDeviceInode { dev: 8, ino: 4242 };
            let mut files = TrustPathFileRead::success("must never be read\n", opened_identity);
            let mut locality = PassthroughLocality::default();
            let mut output = RecordingOutput::default();

            let report = run_trust_probe(&path, &policy, &mut files, &mut locality, &mut output);

            let RunOutcome::AppFailure(chain) = report.outcome else {
                panic!(
                    "trust-without-allow must be denied, got {:?}",
                    report.outcome
                );
            };
            assert!(
                chain.contains("caused by: FileReadError.denied"),
                "trust-without-allow must fail as denied, got: {chain}"
            );
            assert_eq!(
                locality.calls, 0,
                "trust-without-allow: classifier must not run before the allow decision"
            );
            assert_eq!(files.read_calls, 0);
            assert!(output.writes.is_empty());
        }

        // Case 2: denied request (no allow, no trust). Rejected before
        // classification.
        {
            let policy = allowed_stdout();
            let opened_identity = FileObjectIdentity::UnixDeviceInode { dev: 8, ino: 4242 };
            let mut files = TrustPathFileRead::success("must never be read\n", opened_identity);
            let mut locality = PassthroughLocality::default();
            let mut output = RecordingOutput::default();

            let report = run_trust_probe(&path, &policy, &mut files, &mut locality, &mut output);

            let RunOutcome::AppFailure(chain) = report.outcome else {
                panic!("denied request must fail, got {:?}", report.outcome);
            };
            assert!(
                chain.contains("caused by: FileReadError.denied"),
                "denied request must fail as denied, got: {chain}"
            );
            assert_eq!(
                locality.calls, 0,
                "denied request: classifier must not run before the allow decision"
            );
            assert_eq!(files.read_calls, 0);
            assert!(output.writes.is_empty());
        }

        // Case 3: allow present but path outside the exact grant. Rejected
        // before classification.
        {
            let other = OsString::from("/tmp/hum-wo29-slice-a-trust/other.txt");
            let policy = trust_admission_policy(&other);
            let opened_identity = FileObjectIdentity::UnixDeviceInode { dev: 8, ino: 4242 };
            let mut files = TrustPathFileRead::success("must never be read\n", opened_identity);
            let mut locality = PassthroughLocality::default();
            let mut output = RecordingOutput::default();

            let report = run_trust_probe(&path, &policy, &mut files, &mut locality, &mut output);

            let RunOutcome::AppFailure(chain) = report.outcome else {
                panic!("outside-grant must fail, got {:?}", report.outcome);
            };
            assert!(
                chain.contains("caused by: FileReadError.outside_grant"),
                "outside-grant must fail as outside_grant, got: {chain}"
            );
            assert_eq!(
                locality.calls, 0,
                "outside-grant: classifier must not run before the exact-grant check"
            );
            assert_eq!(files.read_calls, 0);
            assert!(output.writes.is_empty());
        }
    }

    #[cfg(unix)]
    fn run_trust_probe(
        path: &OsString,
        policy: &OperatorGrantPolicy,
        files: &mut TrustPathFileRead,
        locality: &mut PassthroughLocality,
        output: &mut RecordingOutput,
    ) -> RunReport {
        let program = fixture_program(
            "examples/probes/exact_file_read.hum",
            include_str!("../examples/probes/exact_file_read.hum"),
        );
        let mut replay = RecordingReplay::new(&[]);
        run_program_with_file_adapters(
            &program,
            None,
            std::slice::from_ref(path),
            policy,
            RunAdapters {
                output,
                replay: &mut replay,
                file_locality: locality,
                file: files,
            },
        )
    }

    #[cfg(unix)]
    fn file_exercise_event(report: &RunReport) -> &super::AuthorityAuditEvent {
        report
            .authority_events
            .iter()
            .find(|event| {
                event.event_kind == "operation_exercise" && event.capability_id == "files.read"
            })
            .expect("files.read exercise event")
    }

    /// Control (b): Unproven classifier + matching attestation admits
    /// `external-trust` with trust evidence lines carrying the P1–P4
    /// observation/enforcement outcomes — never proof claims.
    #[cfg(unix)]
    #[test]
    fn unproven_with_matching_attestation_admits_external_trust() {
        let path = OsString::from("/tmp/hum-wo29-slice-a-trust/input.txt");
        let policy = trust_admission_policy(&path);
        let opened_identity = FileObjectIdentity::UnixDeviceInode { dev: 8, ino: 4242 };
        let mut files = TrustPathFileRead::success("trust payload\n", opened_identity);
        let mut locality = PassthroughLocality::default();
        let mut output = RecordingOutput::default();

        let report = run_trust_probe(&path, &policy, &mut files, &mut locality, &mut output);

        assert_eq!(report.outcome, RunOutcome::AppSuccess);
        assert_eq!(output.writes, vec![b"trust payload\n".to_vec()]);
        assert_eq!(files.open_calls, 1, "exactly one open_checked");
        assert_eq!(
            files.read_calls, 1,
            "exactly one read_opened after the binds"
        );
        assert_eq!(locality.calls, 1);

        let exercise = file_exercise_event(&report);
        assert_eq!(exercise.locality_classification, Some("external-trust"));
        assert!(exercise.trust_locality_present);
        // The selected classifier's exact `Unproven` reason, verbatim in the
        // bundle: the fixture path does not exist, so the host classifier
        // fails closed at the mountinfo stage on every unix host.
        assert_eq!(exercise.classifier_reason, Some("p1_no_mountinfo_entry_v0"));
        assert_eq!(
            exercise.bound_file_identity.as_deref(),
            Some("dev=8 ino=4242")
        );
        assert_eq!(exercise.result, "exact_utf8_read_succeeded_v0");
        let evidence = exercise
            .locality_evidence
            .as_ref()
            .expect("trust path carries evidence lines");
        assert!(
            evidence
                .iter()
                .any(|line| line.starts_with("attestation: operator attested files.read=")),
            "attestation line present: {evidence:?}"
        );
        assert!(
            evidence
                .iter()
                .any(|line| line.starts_with("allow: matching files.read=")),
            "allow line present: {evidence:?}"
        );
        assert!(
            evidence
                .iter()
                .any(|line| line == "classifier: p1_no_mountinfo_entry_v0 (proof unavailable)"),
            "classifier line carries the exact verbatim reason: {evidence:?}"
        );
        assert!(
            evidence
                .iter()
                .any(|line| line.starts_with("bound identity: ")),
            "bound identity fact present: {evidence:?}"
        );
        // P1–P4 are observation/enforcement outcomes, never proof claims:
        // each property reports what was observed or enforced. No line may
        // claim proof.
        for prefix in ["P1:", "P2:", "P3:", "P4:"] {
            assert!(
                evidence.iter().any(|line| line.starts_with(prefix)),
                "external-trust evidence must carry a {prefix} observation/enforcement outcome: {evidence:?}"
            );
        }
        for line in evidence {
            assert!(
                !line.contains("proved"),
                "no proof claims on the trust path: {line}"
            );
        }
    }

    /// Control (e): open returns `IdentityUnavailable` → reject fail-closed
    /// before any payload read.
    #[cfg(unix)]
    #[test]
    fn open_identity_unavailable_rejects_before_read() {
        let path = OsString::from("/tmp/hum-wo29-slice-a-trust/input.txt");
        let policy = trust_admission_policy(&path);
        let opened_identity = FileObjectIdentity::UnixDeviceInode { dev: 8, ino: 4242 };
        let mut files = TrustPathFileRead::success("must never be read\n", opened_identity);
        files.open_error = Some(OpenCheckedFailure::new(
            FileReadAdapterError::IdentityUnavailable,
            OpenProgress::COMPLETE,
        ));
        let mut locality = PassthroughLocality::default();
        let mut output = RecordingOutput::default();

        let report = run_trust_probe(&path, &policy, &mut files, &mut locality, &mut output);

        let RunOutcome::AppFailure(ref chain) = report.outcome else {
            panic!("expected typed app failure, got {:?}", report.outcome);
        };
        assert!(
            chain.contains("caused by: FileReadError.identity_unavailable"),
            "{chain}"
        );
        assert_eq!(files.open_calls, 1);
        assert_eq!(
            files.read_calls, 0,
            "rejection precedes payload consumption"
        );
        assert!(output.writes.is_empty());

        let exercise = file_exercise_event(&report);
        assert_eq!(exercise.locality_classification, Some("external-trust"));
        assert!(exercise.trust_locality_present);
        assert!(exercise.adapter_called);
        assert_eq!(exercise.result, "file_identity_unavailable_before_read_v0");
        assert!(
            exercise.bound_file_identity.is_none(),
            "late identity failure: nothing was bound"
        );
        // Late-failure evidence honesty: the adapter reported COMPLETE
        // progress (walk done, open done, ordinary-file check done —
        // only the identity is unavailable), so P3/P4 must report
        // completed checks, never "did not complete"/"did not run".
        let evidence = exercise
            .locality_evidence
            .as_ref()
            .expect("trust path carries evidence lines");
        assert!(
            evidence.iter().any(|line| line
                == "P3: enforced component walk: symlink_metadata per component, no links followed"),
            "late failure reports the completed walk: {evidence:?}"
        );
        assert!(
            evidence
                .iter()
                .any(|line| line == "P4: enforced ordinary-file check on opened handle"),
            "late failure reports the completed ordinary-file check: {evidence:?}"
        );
        // The open SUCCEEDED — only the identity is unavailable — so the
        // P2 line must report exactly that, never "open failed".
        assert!(
            evidence
                .iter()
                .any(|line| line == "P2: file opened; identity unavailable before bind"),
            "late identity failure reports the succeeded open honestly: {evidence:?}"
        );
        assert!(
            evidence.iter().all(|line| !line.contains("open failed")),
            "no late-failure evidence may claim the open failed: {evidence:?}"
        );
    }

    /// Control (f): the emitted event carries the OPENED handle's bound
    /// identity. The double substitutes a distinctive identity; the event
    /// must echo exactly that rendering, proving the emitter consumes the
    /// threaded value rather than re-deriving it.
    #[cfg(unix)]
    #[test]
    fn emitted_event_carries_opened_bound_identity() {
        let path = OsString::from("/tmp/hum-wo29-slice-a-trust/input.txt");
        let policy = trust_admission_policy(&path);
        let opened_identity = FileObjectIdentity::UnixDeviceInode {
            dev: 0xDEAD_BEEF,
            ino: 0xC0DE,
        };
        let mut files = TrustPathFileRead::success("bound\n", opened_identity);
        let mut locality = PassthroughLocality::default();
        let mut output = RecordingOutput::default();

        let report = run_trust_probe(&path, &policy, &mut files, &mut locality, &mut output);

        assert_eq!(report.outcome, RunOutcome::AppSuccess);
        let exercise = file_exercise_event(&report);
        assert_eq!(
            exercise.bound_file_identity.as_deref(),
            Some("dev=3735928559 ino=49374")
        );
        let evidence = exercise.locality_evidence.as_ref().expect("evidence lines");
        assert!(
            evidence
                .iter()
                .any(|line| line == "bound identity: dev=3735928559 ino=49374"),
            "trust evidence echoes the bound identity: {evidence:?}"
        );
    }

    /// Control (i): explicit trust never waives file identity or
    /// ordinary-file/path checks — the open phase and the step-5 binding run
    /// identically on both admission paths. All three fail closed with
    /// pinned reasons and never reach the payload.
    #[cfg(unix)]
    #[test]
    fn trust_path_never_waives_identity_or_file_checks() {
        let path = OsString::from("/tmp/hum-wo29-slice-a-trust/input.txt");
        let policy = trust_admission_policy(&path);

        struct Case {
            name: &'static str,
            open_error: Option<OpenCheckedFailure>,
            walked: Option<FileObjectIdentity>,
            opened: FileObjectIdentity,
            expected_caused_by: &'static str,
            expected_reason: &'static str,
            // The exact P2 evidence line for open-phase failures; `None`
            // for cases that reach the step-5 walked/opened bind (those
            // carry their own explicit bind-failure P2 line).
            expected_p2: Option<&'static str>,
        }
        let matched = FileObjectIdentity::UnixDeviceInode { dev: 8, ino: 4242 };
        for case in [
            Case {
                name: "walked/opened identity mismatch",
                open_error: None,
                walked: Some(matched),
                opened: FileObjectIdentity::UnixDeviceInode { dev: 8, ino: 4243 },
                expected_caused_by: "caused by: FileReadError.unsafe_path",
                expected_reason: "walked_opened_identity_mismatch_before_read_v0",
                expected_p2: None,
            },
            Case {
                name: "same volume, different file",
                open_error: None,
                walked: Some(matched),
                // Same device, different inode: a different file on the
                // same volume. The production consumer rejects — the test
                // double never fabricates a pass here.
                opened: FileObjectIdentity::UnixDeviceInode { dev: 8, ino: 9999 },
                expected_caused_by: "caused by: FileReadError.unsafe_path",
                expected_reason: "walked_opened_identity_mismatch_before_read_v0",
                expected_p2: None,
            },
            Case {
                name: "missing walked identity",
                open_error: None,
                walked: None,
                opened: matched,
                expected_caused_by: "caused by: FileReadError.unsafe_path",
                expected_reason: "walked_opened_identity_mismatch_before_read_v0",
                expected_p2: None,
            },
            Case {
                name: "open yields NotFile",
                open_error: Some(OpenCheckedFailure::new(
                    FileReadAdapterError::NotFile,
                    OpenProgress::COMPLETE,
                )),
                walked: Some(matched),
                opened: matched,
                expected_caused_by: "caused by: FileReadError.not_file",
                expected_reason: "candidate_is_not_one_regular_file_v0",
                // The open succeeded and the ordinary-file check ran: the
                // P2 line must not claim the open failed.
                expected_p2: Some("P2: opened object is not an ordinary file; no bind"),
            },
            Case {
                name: "WALK_ONLY failure keeps the open phase neutral",
                open_error: Some(OpenCheckedFailure::new(
                    FileReadAdapterError::IoFailed,
                    OpenProgress::WALK_ONLY,
                )),
                walked: Some(matched),
                opened: matched,
                expected_caused_by: "caused by: FileReadError.io_failed",
                expected_reason: "opaque_host_io_failure_v0",
                // The walk completed, but the open phase is not
                // established: the open may have failed, or it may have
                // succeeded and a later handle check failed. The P2 line
                // reports only what was established and must never claim
                // the open failed.
                expected_p2: Some(
                    "P2: component walk completed; open phase not established before identity bind",
                ),
            },
            Case {
                name: "open-phase path safeguard violation",
                open_error: Some(OpenCheckedFailure::new(
                    FileReadAdapterError::UnsafePath,
                    OpenProgress::NONE,
                )),
                walked: Some(matched),
                opened: matched,
                expected_caused_by: "caused by: FileReadError.unsafe_path",
                expected_reason: "reparse_or_unsafe_component_rejected_v0",
                // Nothing established (walk did not complete): the open
                // did fail before the bind, and the evidence says so.
                expected_p2: Some("P2: open failed before identity bind"),
            },
        ] {
            let mut files = TrustPathFileRead::success("must never be read\n", case.opened);
            files.open_error = case.open_error;
            files.walked_identity = case.walked;
            let mut locality = PassthroughLocality::default();
            let mut output = RecordingOutput::default();

            let report = run_trust_probe(&path, &policy, &mut files, &mut locality, &mut output);

            let RunOutcome::AppFailure(ref chain) = report.outcome else {
                panic!(
                    "{}: expected typed app failure, got {:?}",
                    case.name, report.outcome
                );
            };
            assert!(
                chain.contains(case.expected_caused_by),
                "{}: {chain}",
                case.name
            );
            assert_eq!(
                files.read_calls, 0,
                "{}: never read after rejection",
                case.name
            );
            assert!(output.writes.is_empty(), "{}", case.name);

            let exercise = file_exercise_event(&report);
            assert_eq!(
                exercise.locality_classification,
                Some("external-trust"),
                "{}",
                case.name
            );
            assert_eq!(exercise.result, case.expected_reason, "{}", case.name);
            if let Some(expected_p2) = case.expected_p2 {
                let evidence = exercise
                    .locality_evidence
                    .as_ref()
                    .expect("trust path carries evidence lines");
                assert!(
                    evidence.iter().any(|line| line == expected_p2),
                    "{}: P2 evidence line must be {expected_p2:?}: {evidence:?}",
                    case.name
                );
            }
        }
    }

    /// P1-2: the classifier's observed backing-device identity is bound to
    /// the opened handle's device on the live external-trust path, before
    /// any payload read. Uses a real temp file so the production
    /// classifier observes a real device; the file adapter fakes only the
    /// opened identity.
    ///
    /// - Matching: opened dev decodes to the observed (major, minor) →
    ///   admission, payload read.
    /// - Contradictory: opened dev decodes differently → rejection with
    ///   `observed_backing_identity_mismatch_before_read_v0`, zero payload
    ///   bytes.
    /// - Missing: classifier observes no device (nonexistent path) →
    ///   external trust covers the missing observation, admission.
    // Linux-only: asserts the Linux mountinfo device observation, which
    // does not exist on macOS (declared-unproven there).
    #[cfg(all(unix, not(target_os = "macos")))]
    #[test]
    fn observed_backing_evidence_binds_on_external_trust_path() {
        use std::os::unix::fs::MetadataExt;

        let scratch = std::env::temp_dir().join(format!("hum-wo29-p1-2-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&scratch);
        std::fs::create_dir_all(&scratch).expect("scratch dir");
        let path = scratch.join("input.txt");
        std::fs::write(&path, "p1-2 payload\n").expect("write temp file");
        let path_os = path.as_os_str().to_os_string();

        // The real device, as the production classifier will observe it.
        let metadata = std::fs::metadata(&path).expect("stat temp file");
        let real_dev = metadata.dev();
        let (real_major, real_minor) = linux_drive_locality::decode_dev(real_dev);

        // Sanity: the classifier must observe a usable device for this
        // path, otherwise the matching/contradictory cases are vacuous.
        let observed = crate::native_path::classify_native_path(
            &crate::native_path::validate_native_path_lexical(path.as_os_str()).expect("lexical"),
        )
        .expect("classification")
        .locality_evidence()
        .and_then(|evidence| match evidence {
            crate::native_path::LocalityEvidence::Linux(locality) => locality.observed_device(),
            // Unreachable on this platform (the test is Linux-only and
            // the classifier produces Linux evidence); required because
            // the MacOS variant is visible to test builds.
            #[cfg(any(target_os = "macos", test))]
            crate::native_path::LocalityEvidence::MacOS => None,
        });
        assert_eq!(
            observed,
            Some((real_major, real_minor)),
            "classifier must observe the temp file's device"
        );

        // Matching: opened dev is the real dev → admission.
        {
            let policy = trust_admission_policy(&path_os);
            let opened_identity = FileObjectIdentity::UnixDeviceInode {
                dev: real_dev,
                ino: 1,
            };
            let mut files = TrustPathFileRead::success("p1-2 payload\n", opened_identity);
            let mut locality = PassthroughLocality::default();
            let mut output = RecordingOutput::default();
            let report = run_trust_probe(&path_os, &policy, &mut files, &mut locality, &mut output);
            assert_eq!(report.outcome, RunOutcome::AppSuccess);
            assert_eq!(output.writes, vec![b"p1-2 payload\n".to_vec()]);
            assert_eq!(files.read_calls, 1, "matching identity reads the payload");
        }

        // Contradictory: opened dev decodes to a different device →
        // rejection before any payload read.
        {
            let policy = trust_admission_policy(&path_os);
            // Flip bits in the minor to guarantee a different device.
            let fake_dev = real_dev ^ 0xFF;
            let (fake_major, fake_minor) = linux_drive_locality::decode_dev(fake_dev);
            assert!(
                (fake_major, fake_minor) != (real_major, real_minor),
                "fake dev must decode differently"
            );
            let opened_identity = FileObjectIdentity::UnixDeviceInode {
                dev: fake_dev,
                ino: 1,
            };
            let mut files = TrustPathFileRead::success("must never be read\n", opened_identity);
            let mut locality = PassthroughLocality::default();
            let mut output = RecordingOutput::default();
            let report = run_trust_probe(&path_os, &policy, &mut files, &mut locality, &mut output);
            let RunOutcome::AppFailure(ref chain) = report.outcome else {
                panic!(
                    "contradictory backing device must be rejected, got {:?}",
                    report.outcome
                );
            };
            assert!(
                chain.contains("caused by: FileReadError.contradictory_backing_evidence"),
                "unexpected failure chain: {chain}"
            );
            assert_eq!(files.read_calls, 0, "zero payload bytes after rejection");
            assert!(output.writes.is_empty());
            let exercise = file_exercise_event(&report);
            assert_eq!(
                exercise.result, "observed_backing_identity_mismatch_before_read_v0",
                "rejection reason"
            );
        }

        // Missing: nonexistent path → classifier observes no device →
        // external trust covers it, admission.
        {
            let missing = scratch.join("missing.txt");
            let missing_os = missing.as_os_str().to_os_string();
            let policy = trust_admission_policy(&missing_os);
            let opened_identity = FileObjectIdentity::UnixDeviceInode {
                dev: 0xDEAD,
                ino: 2,
            };
            let mut files = TrustPathFileRead::success("trust payload\n", opened_identity);
            let mut locality = PassthroughLocality::default();
            let mut output = RecordingOutput::default();
            let report =
                run_trust_probe(&missing_os, &policy, &mut files, &mut locality, &mut output);
            assert_eq!(report.outcome, RunOutcome::AppSuccess);
            assert_eq!(output.writes, vec![b"trust payload\n".to_vec()]);
        }

        let _ = std::fs::remove_dir_all(&scratch);
    }

    /// macOS declared-unproven consumer controls (WO29 Item 3, Slice B):
    /// the production consumer arms read the named macOS reason — they do
    /// not reconstruct it — and both binds treat the declared verdict as
    /// missing observation (trust-coverable), never as proof and never as
    /// a contradiction.
    ///
    /// Host fixture: `macos_unproven_for_test` mirrors exactly what the
    /// real macOS entry point stores; native macOS execution is
    /// unavailable here, so this is a host fixture, not a macOS run.
    #[cfg(unix)]
    #[test]
    fn macos_declared_unproven_consumers_read_the_named_reason() {
        use super::{
            bind_observed_backing_evidence, bind_proof_evidence, classifier_evidence_lines,
            classifier_observed_facts,
        };
        use crate::native_path::{
            MACOS_REASON_DECLARED_UNPROVEN, ValidatedNativePath, macos_observed_facts,
        };

        let validated =
            ValidatedNativePath::macos_unproven_for_test(OsStr::new("/tmp/macos-probe"));

        // P1 evidence lines: the named reason verbatim, then the policy
        // facts verbatim — the consumer reads the constant and the
        // producer's facts; it rebuilds neither.
        let lines = classifier_evidence_lines(&validated);
        assert_eq!(
            lines[0],
            format!("unproven: {MACOS_REASON_DECLARED_UNPROVEN}")
        );
        assert_eq!(&lines[1..], &macos_observed_facts());

        // Trust-bundle facts: the policy facts verbatim.
        assert_eq!(
            classifier_observed_facts(&validated),
            macos_observed_facts()
        );

        // Binds: declared unproven observes nothing usable — covered by
        // external trust, never a contradiction, never proof.
        let opened = FileObjectIdentity::UnixDeviceInode { dev: 8, ino: 4242 };
        let evidence = validated.locality_evidence();
        assert!(bind_proof_evidence(evidence, opened).is_ok());
        assert!(bind_observed_backing_evidence(evidence, opened).is_ok());
    }

    /// P1-2 contradiction controls: an observed mountinfo/stat
    /// contradiction is a non-waivable outcome — it rejects independently
    /// of the opened-device comparison, before any payload read.
    ///
    /// - Contradiction + opened 8:1 (the contradictory device itself)
    ///   rejects: agreement does not waive a contradiction.
    /// - Contradiction + opened 8:2 (a different device) rejects
    ///   identically: the rejection does not depend on the opened device.
    /// - Genuinely missing evidence (no observed device, non-contradiction
    ///   reason) admits: external trust covers missing observations, never
    ///   contradictions.
    ///
    /// Zero payload: these rejections happen in
    /// `bind_observed_backing_evidence`, which the pipeline calls at Step
    /// 5b before `read_opened` (Step 7). The full-pipeline contradictory
    /// case in `observed_backing_evidence_binds_on_external_trust_path`
    /// proves a Step 5b rejection yields zero payload reads.
    #[cfg(unix)]
    #[test]
    fn linux_contradiction_is_non_waivable_before_read() {
        use super::bind_observed_backing_evidence;
        use crate::native_path::LocalityEvidence;

        fn contradiction() -> LocalityEvidence {
            LocalityEvidence::Linux(linux_drive_locality::LinuxLocality::Unproven {
                reason: "p1_mountinfo_stat_contradiction_v0",
                observed_facts: vec![
                    "mountinfo: / on /dev/sda1 8:1".to_string(),
                    "stat: st_dev decodes to 8:2".to_string(),
                ],
                device: Some((8, 1)),
            })
        }
        fn missing() -> LocalityEvidence {
            LocalityEvidence::Linux(linux_drive_locality::LinuxLocality::Unproven {
                reason: "p1_block_device_unresolved_v0",
                observed_facts: Vec::new(),
                device: None,
            })
        }
        fn opened(major: u32, minor: u32) -> FileObjectIdentity {
            // glibc userspace dev_t encoding, matching `decode_dev`:
            // 8:1 is 0x801, 8:2 is 0x802.
            FileObjectIdentity::UnixDeviceInode {
                dev: ((major as u64) << 8) | (minor as u64),
                ino: 7,
            }
        }

        let evidence = contradiction();
        // Contradiction + opened 8:1 (the contradictory device itself):
        // rejects — agreement does not waive a contradiction.
        assert_eq!(
            bind_observed_backing_evidence(Some(&evidence), opened(8, 1))
                .expect_err("contradiction must fail closed")
                .variant(),
            "contradictory_backing_evidence"
        );
        // Contradiction + opened 8:2 (a different device): rejects
        // identically — the rejection is independent of the opened device.
        assert_eq!(
            bind_observed_backing_evidence(Some(&evidence), opened(8, 2))
                .expect_err("contradiction must fail closed regardless of opened device")
                .variant(),
            "contradictory_backing_evidence"
        );
        // Genuinely missing evidence admits under attestation.
        assert_eq!(
            bind_observed_backing_evidence(Some(&missing()), opened(8, 1)),
            Ok(())
        );
        assert_eq!(bind_observed_backing_evidence(None, opened(8, 1)), Ok(()));
    }

    /// Control (a): honest proof admits when the backing device matches the
    /// opened object. Requires Leaf A's `LocalityEvidence`.
    #[test]
    fn honest_proof_admits_when_backing_device_matches_opened_object() {
        use super::bind_proof_evidence;
        use crate::native_path::LocalityEvidence;

        // Classifier evidence constructed INDEPENDENTLY from the handle
        // observation: device (8, 1) from literals...
        let evidence = LocalityEvidence::Linux(linux_drive_locality::LinuxLocality::Proven {
            device: (8, 1),
            evidence: vec!["mountinfo: / on /dev/sda1 8:1".to_string()],
        });
        // ...against a handle observing dev_t (8 << 20) | 1.
        let opened = FileObjectIdentity::UnixDeviceInode {
            dev: 0x80_0001,
            ino: 7,
        };
        assert_eq!(bind_proof_evidence(Some(&evidence), opened), Ok(()));
    }

    /// P1-2 (Windows): the live backing bind consumes the classifier's
    /// recorded serial and the complete recorded disk-number topology
    /// against observations taken from the OPENED OBJECT — the coherent
    /// `OpenedVolumeObservation` (serial + extent set from the volume
    /// actually containing the file) plus the opened file identity.
    ///
    /// - Matching serial + exact disk set → admission.
    /// - A serial with nonzero upper 32 bits binds exactly: the full
    ///   64-bit `FILE_ID_INFO` serial is compared directly, never
    ///   truncated or zero-extended.
    /// - Classifier serial mismatch → `ContradictoryBackingEvidence`.
    /// - Opened-volume observation serial vs. opened file identity serial
    ///   mismatch → `ContradictoryBackingEvidence` (the two must name the
    ///   same volume).
    /// - Disk-set mismatch (classifier recorded [0, 1], opened sees [0]) →
    ///   `ContradictoryBackingEvidence`: the bind is exact-set, never
    ///   subset, so a silently lost mirror member cannot hide.
    /// - Classifier recorded disks but no opened-volume observation →
    ///   `ContradictoryBackingEvidence` (unavailable opened evidence
    ///   against existing classifier evidence).
    /// - Classifier recorded nothing (no serial, empty disk record) →
    ///   missing observations, covered by external trust → admission.
    /// - Wrong identity family (a Unix identity against Windows evidence)
    ///   → contradiction.
    #[cfg(windows)]
    #[test]
    fn windows_backing_bind_consumes_serial_and_full_disk_topology() {
        use super::bind_observed_backing_evidence;
        use crate::native_path::LocalityEvidence;
        use windows_drive_locality::OpenedVolumeObservation;

        fn classified(serial: Option<u64>, disks: Vec<u32>) -> LocalityEvidence {
            LocalityEvidence::Windows(windows_drive_locality::ClassifiedDrive {
                // Grant-first: the test seam mirrors the live
                // insufficient-evidence verdict.
                locality: windows_drive_locality::DriveLocality::Unproven,
                backing_device_identity: disks,
                observed_facts: Vec::new(),
                unproven_reason: Some(windows_drive_locality::REASON_INSUFFICIENT_EVIDENCE),
                volume_serial: serial,
                contradiction: false,
            })
        }
        fn opened(serial: u64) -> FileObjectIdentity {
            FileObjectIdentity::WindowsVolumeFile {
                volume_serial: serial,
                file_id: [0x42; 16],
            }
        }
        fn observation(serial: u64, disks: Vec<u32>) -> OpenedVolumeObservation {
            OpenedVolumeObservation {
                volume_serial: serial,
                disk_numbers: disks,
            }
        }
        // Matching serial + exact disk set.
        let evidence = classified(Some(0xC0DE_1234), vec![0, 1]);
        let volume = observation(0xC0DE_1234, vec![0, 1]);
        assert_eq!(
            bind_observed_backing_evidence(Some(&evidence), opened(0xC0DE_1234), Some(&volume)),
            Ok(())
        );
        // Nonzero upper 32 bits bind exactly: the classifier's complete
        // 64-bit serial is compared directly against the opened serial.
        let wide = classified(Some(0x0001_0000_C0DE_1234), vec![0, 1]);
        let wide_volume = observation(0x0001_0000_C0DE_1234, vec![0, 1]);
        assert_eq!(
            bind_observed_backing_evidence(
                Some(&wide),
                opened(0x0001_0000_C0DE_1234),
                Some(&wide_volume)
            ),
            Ok(())
        );
        // Serial mismatch (classifier's low 32 bits match, upper bits do
        // not): contradiction, not a truncation-tolerant bind.
        assert_eq!(
            bind_observed_backing_evidence(
                Some(&wide),
                opened(0x0000_0000_C0DE_1234),
                Some(&observation(0x0000_0000_C0DE_1234, vec![0, 1]))
            )
            .expect_err("upper-32-bit serial mismatch must fail closed")
            .variant(),
            "contradictory_backing_evidence"
        );
        // Opened-volume observation serial vs. opened file identity serial
        // mismatch: the two must name the same volume.
        assert_eq!(
            bind_observed_backing_evidence(
                Some(&evidence),
                opened(0xC0DE_1234),
                Some(&observation(0xC0DE_9999, vec![0, 1]))
            )
            .expect_err("volume/file identity serial mismatch must fail closed")
            .variant(),
            "contradictory_backing_evidence"
        );
        // Disk-set mismatch: opened volume lost disk 1.
        assert_eq!(
            bind_observed_backing_evidence(
                Some(&evidence),
                opened(0xC0DE_1234),
                Some(&observation(0xC0DE_1234, vec![0]))
            )
            .expect_err("disk-set mismatch must fail closed")
            .variant(),
            "contradictory_backing_evidence"
        );
        // Unavailable opened disk observation against recorded disks.
        assert_eq!(
            bind_observed_backing_evidence(Some(&evidence), opened(0xC0DE_1234), None)
                .expect_err("unavailable opened disks must fail closed")
                .variant(),
            "contradictory_backing_evidence"
        );
        // Missing classifier observations: trust-coverable.
        let missing = classified(None, Vec::new());
        assert_eq!(
            bind_observed_backing_evidence(Some(&missing), opened(0xC0DE_1234), None),
            Ok(())
        );
        assert_eq!(
            bind_observed_backing_evidence(Some(&missing), opened(0xC0DE_1234), Some(&volume)),
            Ok(())
        );
        // No evidence at all: trust-coverable.
        assert_eq!(
            bind_observed_backing_evidence(None, opened(0xC0DE_1234), Some(&volume)),
            Ok(())
        );
        // Wrong identity family: contradiction, not a bind.
        let unix_opened = FileObjectIdentity::UnixDeviceInode { dev: 8, ino: 1 };
        assert_eq!(
            bind_observed_backing_evidence(Some(&evidence), unix_opened, Some(&volume))
                .expect_err("family mismatch must fail closed")
                .variant(),
            "contradictory_backing_evidence"
        );
    }

    /// WO29 Slice B (Item 2/Item 3 audit): a known before/after
    /// contradiction from the classifier's returned evidence rejects
    /// through the ACTUAL external-trust binder — matching trust never
    /// covers contradictory evidence. The rejection fires first, before
    /// any payload byte is consumed, and even when the serials and disk
    /// topology would otherwise agree: agreement does not waive a known
    /// contradiction. The bundle here is constructed (not observed), but
    /// it exercises the production bind against the exact shape the
    /// reducer returns — the reducer side is covered by
    /// `windows_drive_locality`'s
    /// `before_after_contradiction_carries_marker_to_binder`.
    #[cfg(windows)]
    #[test]
    fn windows_contradiction_rejects_through_binder_before_payload() {
        use super::bind_observed_backing_evidence;
        use crate::native_path::LocalityEvidence;
        use windows_drive_locality::OpenedVolumeObservation;

        // Mirrors the live contradiction verdict: closed `Unknown`,
        // no identity, the before/after facts preserved, marker set.
        fn contradicted() -> LocalityEvidence {
            LocalityEvidence::Windows(windows_drive_locality::ClassifiedDrive {
                locality: windows_drive_locality::DriveLocality::Unknown,
                backing_device_identity: Vec::new(),
                observed_facts: vec![
                    "before: drive_type Fixed mapping ...; after: drive_type Fixed mapping ...; equality: mismatch"
                        .to_string(),
                    "classification: Unknown (known before/after contradiction; matching trust must not cover contradictory evidence)"
                        .to_string(),
                ],
                unproven_reason: None,
                volume_serial: Some(0xC0DE_1234),
                contradiction: true,
            })
        }
        fn opened(serial: u64) -> FileObjectIdentity {
            FileObjectIdentity::WindowsVolumeFile {
                volume_serial: serial,
                file_id: [0x42; 16],
            }
        }
        fn observation(serial: u64, disks: Vec<u32>) -> OpenedVolumeObservation {
            OpenedVolumeObservation {
                volume_serial: serial,
                disk_numbers: disks,
            }
        }
        let contradicted = contradicted();
        let volume = observation(0xC0DE_1234, vec![]);
        // Rejects even though serial and (empty) topology agree.
        assert_eq!(
            bind_observed_backing_evidence(Some(&contradicted), opened(0xC0DE_1234), Some(&volume))
                .expect_err("a known contradiction must fail closed before payload consumption")
                .variant(),
            "contradictory_backing_evidence"
        );
        // Rejects with no opened-volume observation either: the marker
        // is checked first, independently of the opened evidence.
        assert_eq!(
            bind_observed_backing_evidence(Some(&contradicted), opened(0xC0DE_1234), None)
                .expect_err("contradiction rejects without an opened observation")
                .variant(),
            "contradictory_backing_evidence"
        );
        // Missing evidence stays trust-coverable: no marker, no serial,
        // no disks — the binder still admits.
        let missing = LocalityEvidence::Windows(windows_drive_locality::ClassifiedDrive {
            locality: windows_drive_locality::DriveLocality::Unknown,
            backing_device_identity: Vec::new(),
            observed_facts: Vec::new(),
            unproven_reason: None,
            volume_serial: None,
            contradiction: false,
        });
        assert_eq!(
            bind_observed_backing_evidence(Some(&missing), opened(0xC0DE_1234), None),
            Ok(())
        );
    }

    /// WO29 Slice B correction (finding 2): invalid producer evidence —
    /// outer disk 0 containing `Observed(inner disk 99)` — rejects
    /// through the ACTUAL external-trust binder. The classifier's
    /// `Unknown` alone does not deny the read, so the reducer's verdict
    /// preserves the observations AND carries the contradiction marker;
    /// the binder refuses it before payload consumption even though the
    /// serial matches. The bundle mirrors the live invalid-evidence
    /// verdict — the reducer side is covered by
    /// `windows_drive_locality`'s
    /// `inner_disk_identity_mismatch_rejects_before_cause_selection`
    /// and `orchestration_inner_identity_mismatch_rejects`.
    #[cfg(windows)]
    #[test]
    fn windows_invalid_inner_identity_rejects_through_binder_before_payload() {
        use super::bind_observed_backing_evidence;
        use crate::native_path::LocalityEvidence;

        // Mirrors the live invalid-evidence verdict: closed `Unknown`,
        // no identity, the invalid record preserved in the facts, the
        // rejecting marker set. (Backslash-bearing mappings elided with
        // `...`: the binder reads only the marker, and the text-hygiene
        // scan flags literal double-backslash in source.)
        let invalid = LocalityEvidence::Windows(windows_drive_locality::ClassifiedDrive {
            locality: windows_drive_locality::DriveLocality::Unknown,
            backing_device_identity: Vec::new(),
            observed_facts: vec![
                "dependency_walk: no_dependencies".to_string(),
                "extent: disk 0 starting_offset 1048576 extent_length 4194304".to_string(),
                "disk 99: bus_type 17 (NVMe) removable_media false (query: STORAGE_DEVICE_DESCRIPTOR.RemovableMedia via IOCTL_STORAGE_QUERY_PROPERTY on PhysicalDrive99)".to_string(),
                "before: drive_type Fixed, mapping ...; after: drive_type Fixed, mapping ...; equality: match".to_string(),
                "classification: Unknown (invalid disk evidence: inner observed-disk identity does not match the outer record disk number; contradictory evidence is never trust-coverable)".to_string(),
            ],
            unproven_reason: None,
            volume_serial: Some(0xC0DE_1234),
            contradiction: true,
        });
        let opened = FileObjectIdentity::WindowsVolumeFile {
            volume_serial: 0xC0DE_1234,
            file_id: [0x42; 16],
        };
        // Rejects even though the serial matches: the marker is checked
        // first, independently of serial agreement — and with no
        // opened-volume observation either.
        assert_eq!(
            bind_observed_backing_evidence(Some(&invalid), opened, None)
                .expect_err("invalid inner identity must fail closed before payload consumption")
                .variant(),
            "contradictory_backing_evidence"
        );
    }

    /// WO29 Slice B correction (finding P1): the classifier now
    /// retains the VALIDATED disk identities when the after mapping is
    /// unavailable, and the ACTUAL runtime binder compares them against
    /// the opened observation. Positive control: matching disks with
    /// otherwise consistent evidence stay trust-coverable (admitted).
    /// Codex repro (a): unavailable after mapping + observed disk 0
    /// against opened disk 9 — the retained identity now reaches the
    /// binder, and the mismatch rejects with
    /// `contradictory_backing_evidence` before payload consumption. The
    /// bundle mirrors the live after-unavailable verdict — the reducer
    /// side is covered by `windows_drive_locality`'s
    /// `unavailable_after_is_missing_evidence_not_contradiction` and
    /// `orchestration_unavailable_after_retains_identities_for_binder`.
    #[cfg(windows)]
    #[test]
    fn windows_unavailable_after_retained_identities_bind_against_opened_observation() {
        use super::bind_observed_backing_evidence;
        use crate::native_path::LocalityEvidence;
        use windows_drive_locality::OpenedVolumeObservation;

        // Mirrors the live after-unavailable verdict: closed `Unknown`,
        // validated identities retained ([0]), no contradiction marker,
        // facts name the after observation as unavailable. (Backslash-
        // bearing mappings elided with `...`: the binder reads only the
        // marker, the serial, and the identity vector, and the
        // text-hygiene scan flags literal double-backslash in source.)
        fn after_unavailable() -> LocalityEvidence {
            LocalityEvidence::Windows(windows_drive_locality::ClassifiedDrive {
                locality: windows_drive_locality::DriveLocality::Unknown,
                backing_device_identity: vec![0],
                observed_facts: vec![
                    "before: drive_type Fixed, mapping ...; after: query_failed (observation unavailable); equality: unavailable (cannot compare)".to_string(),
                    "dependency_walk: no_dependencies".to_string(),
                    "disk 0: bus_type 17 (NVMe) removable_media false (query: STORAGE_DEVICE_DESCRIPTOR.RemovableMedia via IOCTL_STORAGE_QUERY_PROPERTY on PhysicalDrive0)".to_string(),
                    "classification: Unknown (after observation unavailable; missing evidence is trust-coverable, never a contradiction)".to_string(),
                ],
                unproven_reason: None,
                volume_serial: Some(0xC0DE_1234),
                contradiction: false,
            })
        }
        fn opened(serial: u64) -> FileObjectIdentity {
            FileObjectIdentity::WindowsVolumeFile {
                volume_serial: serial,
                file_id: [0x42; 16],
            }
        }
        fn observation(serial: u64, disks: Vec<u32>) -> OpenedVolumeObservation {
            OpenedVolumeObservation {
                volume_serial: serial,
                disk_numbers: disks,
            }
        }
        // Positive control: matching opened disk identity with
        // otherwise consistent evidence stays trust-coverable.
        let matching = observation(0xC0DE_1234, vec![0]);
        assert_eq!(
            bind_observed_backing_evidence(
                Some(&after_unavailable()),
                opened(0xC0DE_1234),
                Some(&matching)
            ),
            Ok(())
        );
        // Codex repro (a): observed disk 0 against opened disk 9 — the
        // retained identity now reaches the binder, and the mismatch
        // rejects before payload consumption.
        let mismatched = observation(0xC0DE_1234, vec![9]);
        assert_eq!(
            bind_observed_backing_evidence(
                Some(&after_unavailable()),
                opened(0xC0DE_1234),
                Some(&mismatched)
            )
            .expect_err("retained disk identity must bind against the opened observation")
            .variant(),
            "contradictory_backing_evidence"
        );
    }

    /// WO29 Slice B correction (finding P1), Codex repro (c): an
    /// unavailable after mapping with an independently observed
    /// Fixed -> Remote drive-type change rejects through the ACTUAL
    /// external-trust binder. The classifier's `Unknown` carries the
    /// contradiction marker, and the binder refuses it before payload
    /// consumption even though the serials and disk topology would
    /// otherwise agree: agreement does not waive a known contradiction.
    /// The bundle mirrors the live independent-contradiction verdict —
    /// the reducer side is covered by `windows_drive_locality`'s
    /// `unavailable_after_with_observed_drive_type_change_is_contradiction`
    /// and
    /// `orchestration_unavailable_after_with_drive_type_change_rejects`.
    #[cfg(windows)]
    #[test]
    fn windows_unavailable_after_drive_type_change_rejects_through_binder() {
        use super::bind_observed_backing_evidence;
        use crate::native_path::LocalityEvidence;
        use windows_drive_locality::OpenedVolumeObservation;

        // Mirrors the live independent-contradiction verdict: closed
        // `Unknown`, the rejecting marker set, the observed drive-type
        // change preserved in the facts. (Backslash-bearing mappings
        // elided with `...`: the binder reads only the marker, and the
        // text-hygiene scan flags literal double-backslash in source.)
        let contradicted = LocalityEvidence::Windows(windows_drive_locality::ClassifiedDrive {
            locality: windows_drive_locality::DriveLocality::Unknown,
            backing_device_identity: Vec::new(),
            observed_facts: vec![
                "before: drive_type Fixed, mapping ...; after: drive_type Remote, mapping api_failure; equality: mismatch".to_string(),
                "classification: Unknown (known before/after contradiction; matching trust must not cover contradictory evidence)".to_string(),
            ],
            unproven_reason: None,
            volume_serial: Some(0xC0DE_1234),
            contradiction: true,
        });
        let opened = FileObjectIdentity::WindowsVolumeFile {
            volume_serial: 0xC0DE_1234,
            file_id: [0x42; 16],
        };
        let volume = OpenedVolumeObservation {
            volume_serial: 0xC0DE_1234,
            disk_numbers: vec![],
        };
        // Rejects even though serial and (empty) topology agree.
        assert_eq!(
            bind_observed_backing_evidence(Some(&contradicted), opened, Some(&volume))
                .expect_err("a known contradiction must fail closed before payload consumption")
                .variant(),
            "contradictory_backing_evidence"
        );
        // Rejects with no opened-volume observation either: the marker
        // is checked first, independently of the opened evidence.
        assert_eq!(
            bind_observed_backing_evidence(Some(&contradicted), opened, None)
                .expect_err("contradiction rejects without an opened observation")
                .variant(),
            "contradictory_backing_evidence"
        );
    }

    /// WO29 Slice B correction (remaining P1): an observed Fixed ->
    /// DRIVE_NO_ROOT_DIR transition rejects through the ACTUAL
    /// external-trust binder independently of the after mapping state —
    /// here with an UNAVAILABLE after mapping (`api_failure`). The
    /// classifier's `Unknown` carries the contradiction marker, and the
    /// binder refuses it before payload consumption even with a
    /// matching serial: matching trust must not waive a known
    /// contradiction. The bundle mirrors the live verdict produced by
    /// `windows_drive_locality`'s
    /// `orchestration_unavailable_after_with_invalid_root_rejects` —
    /// the invalid-root observation is preserved alongside the
    /// unavailable-mapping fact (the binder reads only the marker, the
    /// serial, and the identity vector).
    #[cfg(windows)]
    #[test]
    fn windows_unavailable_after_invalid_root_rejects_through_binder() {
        use super::bind_observed_backing_evidence;
        use crate::native_path::LocalityEvidence;
        use windows_drive_locality::OpenedVolumeObservation;

        // Mirrors the live invalid-root verdict: closed `Unknown`, the
        // rejecting marker set, the invalid-root observation preserved
        // next to the unavailable-mapping fact. (Backslash-bearing
        // mappings elided with `...`: the text-hygiene scan flags
        // literal double-backslash in source.)
        let contradicted = LocalityEvidence::Windows(windows_drive_locality::ClassifiedDrive {
            locality: windows_drive_locality::DriveLocality::Unknown,
            backing_device_identity: Vec::new(),
            observed_facts: vec![
                "before: drive_type Fixed, mapping ...; after: drive_type MissingRoot, mapping api_failure; equality: mismatch".to_string(),
                "classification: Unknown (known before/after contradiction; matching trust must not cover contradictory evidence)".to_string(),
            ],
            unproven_reason: None,
            volume_serial: Some(0xC0DE_1234),
            contradiction: true,
        });
        let opened = FileObjectIdentity::WindowsVolumeFile {
            volume_serial: 0xC0DE_1234,
            file_id: [0x42; 16],
        };
        // Rejects even though the serial matches: matching trust must
        // not waive a known contradiction.
        let volume = OpenedVolumeObservation {
            volume_serial: 0xC0DE_1234,
            disk_numbers: vec![],
        };
        assert_eq!(
            bind_observed_backing_evidence(Some(&contradicted), opened, Some(&volume))
                .expect_err(
                    "an invalid-root contradiction must fail closed before payload consumption"
                )
                .variant(),
            "contradictory_backing_evidence"
        );
        // Rejects with no opened-volume observation either: the marker
        // is checked first, independently of the opened evidence.
        assert_eq!(
            bind_observed_backing_evidence(Some(&contradicted), opened, None)
                .expect_err("contradiction rejects without an opened observation")
                .variant(),
            "contradictory_backing_evidence"
        );
    }

    /// WO29 Slice B correction (Codex finding 1): an undetermined
    /// after drive type (DRIVE_UNKNOWN) with an identical complete
    /// after mapping is missing evidence on that field — never a
    /// contradiction. The ACTUAL external-trust binder admits the
    /// mirrored live verdict on matching opened evidence
    /// (trust-coverable) and still rejects on a disk-identity
    /// mismatch: the retained identities bind.
    #[cfg(windows)]
    #[test]
    fn windows_undetermined_drive_type_stays_trust_coverable_through_binder() {
        use super::bind_observed_backing_evidence;
        use crate::native_path::LocalityEvidence;
        use windows_drive_locality::OpenedVolumeObservation;

        // Mirrors the live undetermined-drive-type verdict:
        // observed-but-unproven (insufficient-evidence demotion),
        // validated identities retained ([0]), no contradiction
        // marker, facts name the drive type as undetermined.
        // (Backslash-bearing mappings elided with `...`: the binder
        // reads only the marker, the serial, and the identity vector,
        // and the text-hygiene scan flags literal double-backslash in
        // source.)
        fn undetermined() -> LocalityEvidence {
            LocalityEvidence::Windows(windows_drive_locality::ClassifiedDrive {
                locality: windows_drive_locality::DriveLocality::Unproven,
                backing_device_identity: vec![0],
                observed_facts: vec![
                    "before: drive_type Fixed, mapping ...; after: drive_type Unknown, mapping ...; equality: undetermined (drive type)".to_string(),
                    "dependency_walk: no_dependencies".to_string(),
                    "disk 0: bus_type 17 (NVMe) removable_media false (query: STORAGE_DEVICE_DESCRIPTOR.RemovableMedia via IOCTL_STORAGE_QUERY_PROPERTY on PhysicalDrive0)".to_string(),
                    "classification: Unproven (observed-but-unproven; grant-first per decision 0029 §14; admits nothing)".to_string(),
                ],
                unproven_reason: Some(windows_drive_locality::REASON_INSUFFICIENT_EVIDENCE),
                volume_serial: Some(0xC0DE_1234),
                contradiction: false,
            })
        }
        fn opened(serial: u64) -> FileObjectIdentity {
            FileObjectIdentity::WindowsVolumeFile {
                volume_serial: serial,
                file_id: [0x42; 16],
            }
        }
        fn observation(serial: u64, disks: Vec<u32>) -> OpenedVolumeObservation {
            OpenedVolumeObservation {
                volume_serial: serial,
                disk_numbers: disks,
            }
        }
        // Positive control: undetermined with otherwise consistent
        // evidence and matching opened disks stays trust-coverable.
        let matching = observation(0xC0DE_1234, vec![0]);
        assert_eq!(
            bind_observed_backing_evidence(
                Some(&undetermined()),
                opened(0xC0DE_1234),
                Some(&matching)
            ),
            Ok(())
        );
        // The retained identity still binds: observed disk 0 against
        // opened disk 9 rejects before payload consumption.
        let mismatched = observation(0xC0DE_1234, vec![9]);
        assert_eq!(
            bind_observed_backing_evidence(
                Some(&undetermined()),
                opened(0xC0DE_1234),
                Some(&mismatched)
            )
            .expect_err("retained disk identity must bind against the opened observation")
            .variant(),
            "contradictory_backing_evidence"
        );
    }

    /// WO29 Slice B correction (Codex finding 2): a completely
    /// observed removable-media determination with an unavailable
    /// after mapping keeps its named `Unproven` cause alongside the
    /// unavailable-query facts and the retained binding identity.
    /// The ACTUAL external-trust binder admits the mirrored live
    /// verdict on matching opened evidence (the preserved cause is
    /// not a contradiction marker) and still rejects on a
    /// disk-identity mismatch.
    #[cfg(windows)]
    #[test]
    fn windows_unavailable_after_preserved_cause_binds_through_binder() {
        use super::bind_observed_backing_evidence;
        use crate::native_path::LocalityEvidence;
        use windows_drive_locality::OpenedVolumeObservation;

        // Mirrors the live preserved-cause verdict: closed `Unknown`
        // (the after query is never claimed succeeded), the named
        // cause preserved, validated identities retained ([0]), no
        // contradiction marker. (Backslash-bearing mappings elided
        // with `...`: the binder reads only the marker, the serial,
        // and the identity vector, and the text-hygiene scan flags
        // literal double-backslash in source.)
        fn preserved_cause() -> LocalityEvidence {
            LocalityEvidence::Windows(windows_drive_locality::ClassifiedDrive {
                locality: windows_drive_locality::DriveLocality::Unknown,
                backing_device_identity: vec![0],
                observed_facts: vec![
                    "before: drive_type Fixed, mapping ...".to_string(),
                    "after: query_failed (observation unavailable); equality: unavailable (cannot compare)".to_string(),
                    "dependency_walk: no_dependencies".to_string(),
                    "disk 0: bus_type 12 (SD) removable_media true (query: STORAGE_DEVICE_DESCRIPTOR.RemovableMedia via IOCTL_STORAGE_QUERY_PROPERTY on PhysicalDrive0)".to_string(),
                    "cause: windows_locality_unproven_removable_media_v0 (complete observed disk determination; the after query itself is unavailable)".to_string(),
                    "classification: Unknown (after observation unavailable; missing evidence is trust-coverable, never a contradiction)".to_string(),
                ],
                unproven_reason: Some(windows_drive_locality::REASON_REMOVABLE_MEDIA),
                volume_serial: Some(0xC0DE_1234),
                contradiction: false,
            })
        }
        fn opened(serial: u64) -> FileObjectIdentity {
            FileObjectIdentity::WindowsVolumeFile {
                volume_serial: serial,
                file_id: [0x42; 16],
            }
        }
        fn observation(serial: u64, disks: Vec<u32>) -> OpenedVolumeObservation {
            OpenedVolumeObservation {
                volume_serial: serial,
                disk_numbers: disks,
            }
        }
        // Positive control: the preserved cause stays
        // trust-coverable with matching opened evidence.
        let matching = observation(0xC0DE_1234, vec![0]);
        assert_eq!(
            bind_observed_backing_evidence(
                Some(&preserved_cause()),
                opened(0xC0DE_1234),
                Some(&matching)
            ),
            Ok(())
        );
        // The retained identity still binds: observed disk 0 against
        // opened disk 9 rejects before payload consumption.
        let mismatched = observation(0xC0DE_1234, vec![9]);
        assert_eq!(
            bind_observed_backing_evidence(
                Some(&preserved_cause()),
                opened(0xC0DE_1234),
                Some(&mismatched)
            )
            .expect_err("retained disk identity must bind against the opened observation")
            .variant(),
            "contradictory_backing_evidence"
        );
    }

    /// Control (a2): the proof path always carries evidence; `None` fails
    /// closed with the distinguishable `MissingProofEvidence` variant.
    /// Requires Leaf A's `LocalityEvidence`.
    #[test]
    fn missing_proof_evidence_refuses_proved_admission() {
        use super::bind_proof_evidence;

        let opened = FileObjectIdentity::UnixDeviceInode {
            dev: 0x80_0001,
            ino: 7,
        };
        let error =
            bind_proof_evidence(None, opened).expect_err("missing evidence must fail closed");
        assert_eq!(error.variant(), "missing_proof_evidence");
        assert_eq!(
            error.result_reason(),
            "proof_evidence_missing_before_read_v0"
        );
    }

    /// Controls (c)/(g): independently-supplied contradictory
    /// classification evidence rejects with the distinguishable
    /// `ContradictoryBackingEvidence` variant — never log-and-ignore.
    /// Requires Leaf A's `LocalityEvidence`. The pipeline's
    /// never-read-after-rejection half is executed by the trust-path
    /// rejection tests above (same gate shape, counting double).
    #[test]
    fn contradictory_classification_evidence_rejects_before_payload() {
        use super::bind_proof_evidence;
        use crate::native_path::LocalityEvidence;

        // Claimed device (8, 1) from literals, handle observing dev_t for
        // (8, 2): the two constructions share no fixture.
        let evidence = LocalityEvidence::Linux(linux_drive_locality::LinuxLocality::Proven {
            device: (8, 1),
            evidence: vec!["mountinfo: / on /dev/sda1 8:1".to_string()],
        });
        let opened = FileObjectIdentity::UnixDeviceInode {
            dev: 0x80_0002,
            ino: 7,
        };
        let error = bind_proof_evidence(Some(&evidence), opened)
            .expect_err("contradictory evidence must fail closed");
        assert_eq!(error.variant(), "contradictory_backing_evidence");
        assert_eq!(
            error.result_reason(),
            "backing_evidence_contradicts_opened_object_v0"
        );
    }

    #[test]
    fn runner_replay_consumes_ordered_ticks_and_records_forensic_events() {
        let program = fixture_program(
            "examples/probes/runner_replay_clock.hum",
            include_str!("../examples/probes/runner_replay_clock.hum"),
        );
        let mut output = RecordingOutput::default();
        let mut replay = RecordingReplay::new(&[1, 7]);
        let report = run_program_with_adapters(
            &program,
            None,
            &[],
            &allowed_replay_and_stdout(),
            &mut output,
            &mut replay,
        );
        assert_eq!(report.outcome, RunOutcome::AppSuccess);
        assert_eq!(output.writes, vec![b"seven".to_vec()]);
        assert_eq!(replay.calls, 2);
        let replay_events = report
            .authority_events
            .iter()
            .filter(|event| event.capability_id == "clock.replay")
            .collect::<Vec<_>>();
        assert_eq!(replay_events.len(), 4);
        assert_eq!(replay_events[1].replay_index, Some(0));
        assert_eq!(replay_events[1].replay_tick, Some(1));
        assert_eq!(replay_events[3].replay_index, Some(1));
        assert_eq!(replay_events[3].replay_tick, Some(7));
        assert_ne!(
            replay_events[0].source_policy_id,
            replay_events[2].source_policy_id
        );
        assert_eq!(replay_events[0].source_route_spans[0].line, 49);
        assert_eq!(replay_events[2].source_route_spans[0].line, 50);
        assert!(replay_events.iter().all(|event| {
            event.source_route == ["runner_replay_clock_probe", "run_tool", "read_tick"]
                && event.source_route_spans.len() == 2
                && event.source_policy_id.contains("clock-replay")
        }));
    }

    // Session AG unix (WO28 #7): property P1 (not network-backed) is
    // unproven on every non-Windows platform, so the app entry executes
    // through the type gate and refuses at the locality gate. The reason
    // strings are audit-only (the rendered failure is the typed
    // FileReadError.unavailable chain), so this test pins the exact
    // recorded reasons on the interpreter's exercise event: the platform
    // gate reason as `result`, and the selected classifier's exact
    // `Unproven` reason verbatim as `classifier_reason` — no normalization,
    // no substitution.
    #[cfg(unix)]
    #[test]
    fn unix_p1_unproven_locality_refusal_records_exact_reason() {
        let program = fixture_program(
            "examples/probes/exact_file_read.hum",
            include_str!("../examples/probes/exact_file_read.hum"),
        );
        // Lexically valid absolute unix path: the real host locality
        // adapter revalidates it Ok(Unclassified), so the fixed-local gate
        // refuses with the P1-unproven reason before any candidate access.
        let input = OsString::from("/session-ag/input.txt");
        let mut policy = allowed_stdout();
        let mut grant = OsString::from("files.read=");
        grant.push(&input);
        policy.allow_os(&grant).expect("exact native file allow");
        let mut output = RecordingOutput::default();
        let mut replay = RecordingReplay::new(&[]);
        let mut locality = HostFileLocalityAdapter;
        let mut files = HostFileReadAdapter;
        let report = run_program_with_file_adapters(
            &program,
            None,
            std::slice::from_ref(&input),
            &policy,
            RunAdapters {
                output: &mut output,
                replay: &mut replay,
                file_locality: &mut locality,
                file: &mut files,
            },
        );
        let RunOutcome::AppFailure(chain) = report.outcome else {
            panic!("expected typed app failure, got {:?}", report.outcome);
        };
        assert!(chain.contains("FileReadError.unavailable"));
        assert!(!chain.contains("runtime trap"));
        let exercise = report
            .authority_events
            .iter()
            .find(|event| {
                event.capability_id == "files.read" && event.event_kind == "operation_exercise"
            })
            .expect("file exercise event");
        assert_eq!(exercise.result, "p1_locality_unproven_on_this_platform_v0");
        // The selected classifier's exact `Unproven` reason, verbatim: the
        // fixture path does not exist, so the host classifier fails closed
        // at the mountinfo stage on every unix host — deterministic.
        assert_eq!(exercise.classifier_reason, Some("p1_no_mountinfo_entry_v0"));
        // No-grant admission refuses before any open: zero file opens, zero
        // payload reads. No contradiction diagnostic belongs on this path.
        assert!(!exercise.adapter_called);
        assert_eq!(exercise.byte_count, 0);
    }

    #[test]
    fn runner_replay_denials_do_not_call_adapter_or_grant_from_values() {
        let program = fixture_program(
            "examples/probes/runner_replay_clock.hum",
            include_str!("../examples/probes/runner_replay_clock.hum"),
        );
        for (reason, policy) in [
            ("default_empty_grant_set_v0", allowed_stdout()),
            ("exact_deny_overrides_allow_v0", {
                let mut policy = allowed_replay_and_stdout();
                policy.deny("clock.replay").expect("exact replay deny");
                policy
            }),
        ] {
            let mut output = RecordingOutput::default();
            let mut replay = RecordingReplay::new(&[1, 7]);
            let report =
                run_program_with_adapters(&program, None, &[], &policy, &mut output, &mut replay);
            assert!(matches!(
                report.outcome,
                RunOutcome::AppFailure(ref chain)
                    if chain.contains("ReplayAppError.replay")
                        && chain.contains("ReplayClockError.denied")
            ));
            assert_eq!(replay.calls, 0, "{reason}");
            assert_eq!(output.calls, 0, "{reason}");
            let exercise = report
                .authority_events
                .iter()
                .find(|event| event.event_kind == "operation_exercise")
                .expect("replay exercise event");
            assert_eq!(exercise.decision_reason, reason);
            assert!(!exercise.adapter_called);
        }
    }

    #[test]
    fn runner_replay_exhaustion_is_typed_and_causal() {
        let program = fixture_program(
            "examples/probes/runner_replay_clock.hum",
            include_str!("../examples/probes/runner_replay_clock.hum"),
        );
        let mut output = RecordingOutput::default();
        let mut replay = RecordingReplay::new(&[1]);
        let report = run_program_with_adapters(
            &program,
            None,
            &[],
            &allowed_replay_and_stdout(),
            &mut output,
            &mut replay,
        );
        assert!(matches!(
            report.outcome,
            RunOutcome::AppFailure(ref chain)
                if chain.contains("ReplayAppError.replay")
                    && chain.contains("while calling `read_tick`")
                    && chain.contains("ReplayClockError.exhausted")
                    && chain.contains("originated at examples/probes/runner_replay_clock.hum:30:22")
        ));
        assert_eq!(replay.calls, 2);
        assert_eq!(output.calls, 0);
        let exhausted = report
            .authority_events
            .iter()
            .find(|event| event.result == "sequence_exhausted_v0")
            .expect("exhausted exercise event");
        assert!(exhausted.adapter_called);
        assert_eq!(exhausted.replay_index, Some(1));
        assert_eq!(exhausted.replay_tick, None);
    }

    #[test]
    fn runner_replay_changed_tick_changes_only_selected_literal() {
        let program = fixture_program(
            "examples/probes/runner_replay_clock.hum",
            include_str!("../examples/probes/runner_replay_clock.hum"),
        );
        let run = |ticks: &[i64]| {
            let mut output = RecordingOutput::default();
            let mut replay = RecordingReplay::new(ticks);
            let report = run_program_with_adapters(
                &program,
                None,
                &[],
                &allowed_replay_and_stdout(),
                &mut output,
                &mut replay,
            );
            (report.outcome, output.writes)
        };
        assert_eq!(run(&[1, 7]), run(&[1, 7]));
        assert_eq!(run(&[1, 7]).1, vec![b"seven".to_vec()]);
        assert_eq!(run(&[1, 8]).1, vec![b"other".to_vec()]);
    }

    #[test]
    fn runner_replay_runtime_has_no_host_clock_symbols() {
        let source = include_str!("run.rs");
        assert!(!source.contains(concat!("System", "Time")));
        assert!(!source.contains(concat!("std::", "time")));
        assert!(!source.contains(concat!("Instant", "::now")));
    }

    #[test]
    fn runner_replay_path_separator_variants_keep_policy_identity_and_routes() {
        let source = include_str!("../examples/probes/runner_replay_clock.hum");
        let run = |path: &str| {
            let program = fixture_program(path, source);
            let mut output = RecordingOutput::default();
            let mut replay = RecordingReplay::new(&[1, 7]);
            let report = run_program_with_adapters(
                &program,
                None,
                &[],
                &allowed_replay_and_stdout(),
                &mut output,
                &mut replay,
            );
            assert_eq!(report.outcome, RunOutcome::AppSuccess);
            report
                .authority_events
                .into_iter()
                .filter(|event| {
                    event.capability_id == "clock.replay" && event.event_kind == "operator_decision"
                })
                .map(|event| {
                    (
                        event.source_policy_id,
                        event
                            .source_route_spans
                            .iter()
                            .map(|span| (span.line, span.column))
                            .collect::<Vec<_>>(),
                    )
                })
                .collect::<Vec<_>>()
        };
        let backward_spelling = "examples/probes/runner_replay_clock.hum"
            .chars()
            .map(|character| {
                if character == '/' {
                    char::from(92)
                } else {
                    character
                }
            })
            .collect::<String>();
        assert_eq!(
            run("examples/probes/runner_replay_clock.hum"),
            run(&backward_spelling)
        );
    }

    #[test]
    fn bounded_stdout_writes_exact_utf8_and_records_joined_events() {
        let program = fixture_program(
            "examples/probes/bounded_stdout.hum",
            include_str!("../examples/probes/bounded_stdout.hum"),
        );
        let mut output = RecordingOutput::default();
        let report = run_program_with_output(
            &program,
            None,
            &["Hum λ".to_string()],
            &allowed_stdout(),
            &mut output,
        );
        assert_eq!(report.outcome, RunOutcome::AppSuccess);
        assert_eq!(output.writes, vec!["Hum λ".as_bytes()]);
        assert_eq!(output.calls, 1);
        assert_eq!(report.authority_events.len(), 2);
        assert_eq!(report.authority_events[0].event_sequence, 1);
        assert_eq!(report.authority_events[1].event_sequence, 2);
        assert_eq!(
            report.authority_events[0].request_id,
            report.authority_events[1].request_id
        );
        assert_eq!(report.authority_events[0].authority_surface, "hum_run_cli");
        assert_eq!(
            report.authority_events[0].app_name.as_deref(),
            Some("bounded_stdout_probe")
        );
        assert_eq!(
            report.authority_events[0].source_route,
            ["bounded_stdout_probe", "run_tool", "emit"]
        );
        assert_eq!(report.authority_events[0].source_route_spans.len(), 2);
        assert!(report.authority_events[0].source_task_authorized);
        assert!(report.authority_events[0].source_app_authorized);
        assert!(report.authority_events[0].operator_allow_present);
        assert!(!report.authority_events[0].operator_deny_present);
        assert_eq!(report.authority_events[0].effective_decision, "allow");
        assert_eq!(report.authority_events[1].result, "write_succeeded_v0");
        assert!(report.authority_events[1].adapter_called);
        assert!(
            report.authority_events[0]
                .source_policy_id
                .contains("source-capability-output-operation-stdout-write")
        );
    }

    #[test]
    fn bounded_stdout_path_separator_variants_keep_policy_identity_and_route() {
        let source = include_str!("../examples/probes/bounded_stdout.hum");
        let forward = fixture_program("examples/probes/bounded_stdout.hum", source);
        let separator = char::from(92).to_string();
        let backward_path = ["examples", "probes", "bounded_stdout.hum"].join(&separator);
        let backward = fixture_program(&backward_path, source);
        let mut forward_output = RecordingOutput::default();
        let forward_report = run_program_with_output(
            &forward,
            None,
            &["same".to_string()],
            &allowed_stdout(),
            &mut forward_output,
        );
        let mut backward_output = RecordingOutput::default();
        let backward_report = run_program_with_output(
            &backward,
            None,
            &["same".to_string()],
            &allowed_stdout(),
            &mut backward_output,
        );
        assert_eq!(forward_report.outcome, RunOutcome::AppSuccess);
        assert_eq!(backward_report.outcome, RunOutcome::AppSuccess);
        assert_eq!(forward_output.writes, vec![b"same".to_vec()]);
        assert_eq!(backward_output.writes, forward_output.writes);
        let forward_decision = &forward_report.authority_events[0];
        let backward_decision = &backward_report.authority_events[0];
        assert_eq!(
            forward_decision.source_policy_id,
            backward_decision.source_policy_id
        );
        assert_eq!(
            forward_decision.source_route_spans,
            backward_decision.source_route_spans
        );
        assert_eq!(
            forward_decision.source_route,
            backward_decision.source_route
        );
    }

    #[test]
    fn bounded_stdout_default_and_explicit_denial_never_call_adapter() {
        let program = fixture_program(
            "examples/probes/bounded_stdout.hum",
            include_str!("../examples/probes/bounded_stdout.hum"),
        );
        for (expected_reason, mut policy) in [
            ("default_empty_grant_set_v0", OperatorGrantPolicy::default()),
            ("exact_deny_overrides_allow_v0", {
                let mut policy = allowed_stdout();
                policy.deny("stdout.write").expect("exact deny");
                policy
            }),
        ] {
            let mut output = RecordingOutput::default();
            let report = run_program_with_output(
                &program,
                None,
                &["blocked".to_string()],
                &policy,
                &mut output,
            );
            assert!(matches!(
                report.outcome,
                RunOutcome::AppFailure(ref chain) if chain.contains("OutputError.denied")
            ));
            assert!(output.writes.is_empty());
            assert_eq!(output.calls, 0);
            assert_eq!(report.authority_events[0].decision_reason, expected_reason);
            assert_eq!(
                report.authority_events[0].operator_allow_present,
                expected_reason == "exact_deny_overrides_allow_v0"
            );
            assert_eq!(
                report.authority_events[0].operator_deny_present,
                expected_reason == "exact_deny_overrides_allow_v0"
            );
            assert!(!report.authority_events[1].adapter_called);
            policy
                .allow("stdout.write")
                .expect("duplicate remains valid");
        }
    }

    #[test]
    fn bounded_stdout_write_failure_is_typed_and_opaque() {
        let program = fixture_program(
            "examples/probes/bounded_stdout.hum",
            include_str!("../examples/probes/bounded_stdout.hum"),
        );
        let mut output = RecordingOutput {
            fail_on_call: Some(0),
            ..Default::default()
        };
        let report = run_program_with_output(
            &program,
            None,
            &["fail".to_string()],
            &allowed_stdout(),
            &mut output,
        );
        assert!(matches!(
            report.outcome,
            RunOutcome::AppFailure(ref chain)
                if chain.contains("AppError.output")
                    && chain.contains("OutputError.write_failed")
                    && !chain.contains("host")
        ));
        assert!(output.writes.is_empty());
        assert_eq!(output.calls, 1);
        assert_eq!(report.authority_events[1].result, "write_failed_v0");
    }

    #[test]
    fn bounded_stdout_rolling_limit_rejects_before_second_adapter_call() {
        let source = r#"app limit_probe {
  uses:
    stdout.write
  starts with:
    run_tool
  task run_tool(first: Text, second: Text) -> Result Unit, OutputError {
    uses:
      stdout.write
    fails when:
      the rolling output limit is exceeded
    allocates:
      callee-defined allocation behavior
    does:
      let first_write = try stdout_write(first)
      let second_write = try stdout_write(second)
      return second_write
  }
}
"#;
        let program = fixture_program("limit.hum", source);
        let mut output = RecordingOutput::default();
        let first = "a".repeat(OUTPUT_LIMIT_BYTES);
        let report = run_program_with_output(
            &program,
            None,
            &[first.clone(), "b".to_string()],
            &allowed_stdout(),
            &mut output,
        );
        assert!(matches!(
            report.outcome,
            RunOutcome::AppFailure(ref chain) if chain.contains("OutputError.limit_exceeded")
        ));
        assert_eq!(output.writes, vec![first.into_bytes()]);
        assert_eq!(output.calls, 1);
        assert_eq!(report.authority_events.len(), 4);
        assert_eq!(
            report.authority_events[3].result,
            "limit_rejected_before_adapter_v0"
        );
        assert!(!report.authority_events[3].adapter_called);
    }

    #[test]
    fn bounded_stdout_keeps_prior_bytes_when_later_adapter_write_fails() {
        let source = r#"app partial_output_probe {
  uses:
    stdout.write
  starts with:
    run_tool
  task run_tool -> Result Unit, OutputError {
    uses:
      stdout.write
    fails when:
      an adapter write fails
    allocates:
      callee-defined allocation behavior
    does:
      let first = try stdout_write("first")
      let second = try stdout_write("second")
      return second
  }
}
"#;
        let program = fixture_program("partial.hum", source);
        let mut output = RecordingOutput {
            fail_on_call: Some(1),
            ..Default::default()
        };
        let report = run_program_with_output(&program, None, &[], &allowed_stdout(), &mut output);
        assert!(matches!(
            report.outcome,
            RunOutcome::AppFailure(ref chain) if chain.contains("OutputError.write_failed")
        ));
        assert_eq!(output.writes, vec![b"first".to_vec()]);
        assert_eq!(output.calls, 2);
    }

    #[test]
    fn bounded_stdout_audit_selects_complete_multiple_caller_routes_stably() {
        let source = r#"app replay_probe {
  uses:
    stdout.write
  starts with:
    run_tool
  task emit(text: Text) -> Result Unit, OutputError {
    uses:
      stdout.write
    fails when:
      output fails
    allocates:
      callee-defined allocation behavior
    does:
      let written = try stdout_write(text)
      return written
  }
  task left -> Result Unit, OutputError {
    uses:
      stdout.write
    fails when:
      left output fails
    allocates:
      callee-defined allocation behavior
    does:
      let written = try emit("L")
      return written
  }
  task right -> Result Unit, OutputError {
    uses:
      stdout.write
    fails when:
      right output fails
    allocates:
      callee-defined allocation behavior
    does:
      let written = try emit("R")
      return written
  }
  task run_tool -> Result Unit, OutputError {
    uses:
      stdout.write
    fails when:
      either output route fails
    allocates:
      callee-defined allocation behavior
    does:
      let left_done = try left()
      let right_done = try right()
      return right_done
  }
}
"#;
        let program = fixture_program("replay.hum", source);
        let mut first_output = RecordingOutput::default();
        let first =
            run_program_with_output(&program, None, &[], &allowed_stdout(), &mut first_output);
        let mut second_output = RecordingOutput::default();
        let second =
            run_program_with_output(&program, None, &[], &allowed_stdout(), &mut second_output);
        assert_eq!(first.outcome, RunOutcome::AppSuccess);
        assert_eq!(first_output.writes, vec![b"L".to_vec(), b"R".to_vec()]);
        assert_eq!(first_output.calls, 2);
        let first_decisions = first
            .authority_events
            .iter()
            .filter(|event| event.event_kind == "operator_decision")
            .collect::<Vec<_>>();
        let second_decisions = second
            .authority_events
            .iter()
            .filter(|event| event.event_kind == "operator_decision")
            .collect::<Vec<_>>();
        assert_eq!(first_decisions.len(), 2);
        assert_eq!(
            first_decisions[0].source_route,
            ["replay_probe", "run_tool", "left", "emit"]
        );
        assert_eq!(
            first_decisions[1].source_route,
            ["replay_probe", "run_tool", "right", "emit"]
        );
        assert_eq!(first_decisions[0].source_route_spans.len(), 3);
        assert_eq!(first_decisions[1].source_route_spans.len(), 3);
        assert_ne!(
            first_decisions[0].source_policy_id,
            first_decisions[1].source_policy_id
        );
        assert_eq!(
            first_decisions
                .iter()
                .map(|event| &event.source_policy_id)
                .collect::<Vec<_>>(),
            second_decisions
                .iter()
                .map(|event| &event.source_policy_id)
                .collect::<Vec<_>>()
        );
    }

    #[test]
    fn bounded_stdout_audit_selects_the_executed_conditional_call_occurrence() {
        let source = r#"app conditional_probe {
  uses:
    stdout.write
  starts with:
    run_tool
  task emit(text: Text) -> Result Unit, OutputError {
    uses:
      stdout.write
    fails when:
      output fails
    allocates:
      callee-defined allocation behavior
    does:
      let written = try stdout_write(text)
      return written
  }
  task run_tool(take_first: Bool) -> Result Unit, OutputError {
    uses:
      stdout.write
    fails when:
      selected output fails
    allocates:
      callee-defined allocation behavior
    does:
      if take_first {
        let first = try emit("first")
      }
      if true {
        let second = try emit("second")
      }
      return
  }
}
"#;
        let second_call_line = source
            .lines()
            .position(|line| line.contains("try emit(\"second\")"))
            .expect("second call")
            + 1;
        let program = fixture_program("conditional.hum", source);
        let mut first_output = RecordingOutput::default();
        let first = run_program_with_output(
            &program,
            None,
            &["false".to_string()],
            &allowed_stdout(),
            &mut first_output,
        );
        let mut second_output = RecordingOutput::default();
        let second = run_program_with_output(
            &program,
            None,
            &["false".to_string()],
            &allowed_stdout(),
            &mut second_output,
        );
        assert_eq!(first.outcome, RunOutcome::AppSuccess);
        assert_eq!(first_output.writes, vec![b"second".to_vec()]);
        let first_decision = first
            .authority_events
            .iter()
            .find(|event| event.event_kind == "operator_decision")
            .expect("decision event");
        let second_decision = second
            .authority_events
            .iter()
            .find(|event| event.event_kind == "operator_decision")
            .expect("repeat decision event");
        assert_eq!(first_decision.source_route_spans[0].line, second_call_line);
        assert_eq!(
            first_decision.source_policy_id,
            second_decision.source_policy_id
        );
        assert_eq!(
            first_decision.source_route_spans,
            second_decision.source_route_spans
        );
    }

    #[test]
    fn runs_add_program() {
        let program = fixture_program(
            "examples/core/add.hum",
            include_str!("../examples/core/add.hum"),
        );
        let report = run_program(&program, Some("add"), &["2".to_string(), "3".to_string()]);
        assert_eq!(report.outcome, RunOutcome::Success("5".to_string()));
        assert!(
            report.diagnostics.is_empty(),
            "diagnostics: {:#?}",
            report.diagnostics
        );
    }

    #[test]
    fn structural_app_runs_without_displaying_unit() {
        let program = fixture_program(
            "examples/probes/pure_app_entry.hum",
            include_str!("../examples/probes/pure_app_entry.hum"),
        );
        let report = run_program(&program, None, &["hello".to_string()]);
        assert_eq!(report.outcome, RunOutcome::AppSuccess);
        assert!(report.diagnostics.is_empty(), "{:#?}", report.diagnostics);
    }

    #[test]
    fn structural_app_keeps_typed_failure_distinct_from_legacy_display() {
        let program = fixture_program(
            "examples/probes/fallible_app_entry.hum",
            include_str!("../examples/probes/fallible_app_entry.hum"),
        );
        let report = run_program(&program, None, &["true".to_string()]);
        let RunOutcome::AppFailure(chain) = report.outcome else {
            panic!("expected app failure");
        };
        assert!(chain.contains("failure: LaunchError.requested"));
        assert!(chain.contains("originated at examples/probes/fallible_app_entry.hum:23:9"));
    }

    #[test]
    fn app_mode_rejects_external_same_name_but_entry_remains_direct_probe() {
        let program = fixture_program(
            "fixtures/app_entry/session_x_external_same_name_fail.hum",
            include_str!("../fixtures/app_entry/session_x_external_same_name_fail.hum"),
        );
        let app_report = run_program(&program, None, &[]);
        assert!(matches!(
            app_report.outcome,
            RunOutcome::Trap(ref message) if message == "H0614 app start task is not a child"
        ));
        assert_eq!(app_report.diagnostics.len(), 1);
        assert_eq!(
            app_report.diagnostics[0].code,
            DiagnosticCode::APP_START_NOT_CHILD
        );

        let direct_report = run_program(&program, Some("run_tool"), &[]);
        assert_eq!(direct_report.outcome, RunOutcome::Success("()".to_string()));
        assert!(direct_report.diagnostics.is_empty());
    }

    #[test]
    fn divide_zero_fails_needs_with_caller_blame() {
        let program = fixture_program(
            "examples/core/divide.hum",
            include_str!("../examples/core/divide.hum"),
        );
        let report = run_program(
            &program,
            Some("divide"),
            &["10".to_string(), "0".to_string()],
        );
        assert_eq!(report.outcome, RunOutcome::ContractViolation);
        assert_eq!(
            report.diagnostics.len(),
            1,
            "diagnostics: {:#?}",
            report.diagnostics
        );
        let diagnostic = &report.diagnostics[0];
        assert_eq!(diagnostic.code, DiagnosticCode::NEEDS_CONTRACT_VIOLATION);
        assert_eq!(diagnostic.severity, Severity::Error);
        let rendered = diagnostic.render();
        assert!(
            rendered.contains("examples/core/divide.hum:12:"),
            "{rendered}"
        );
        assert!(
            rendered.contains("caller did not satisfy needs: b != 0"),
            "{rendered}"
        );
    }

    #[test]
    fn unchecked_task_can_return_typed_failure() {
        let source = r#"module tests.typed_failure

type MathError {
  code: Text
}

task fail_now() -> Result Int, MathError {
  fails when:
    divisor is zero

  does:
    fail MathError.divide_by_zero
}
"#;
        let program = fixture_program("typed_failure.hum", source);
        let report = run_program(&program, Some("fail_now"), &[]);
        assert_eq!(
            report.outcome,
            RunOutcome::Failure(
                "failure: MathError.divide_by_zero\n  originated at typed_failure.hum:12:5"
                    .to_string()
            )
        );
        assert!(
            report.diagnostics.is_empty(),
            "diagnostics: {:#?}",
            report.diagnostics
        );
    }

    #[test]
    fn causal_failure_chain_keeps_outer_to_root_sites() {
        let program = fixture_program(
            "examples/probes/causal_failures.hum",
            include_str!("../examples/probes/causal_failures.hum"),
        );
        let report = run_program(&program, Some("outer_value"), &["true".to_string()]);
        let RunOutcome::Failure(chain) = report.outcome else {
            panic!("expected typed failure, got {:?}", report.outcome);
        };
        let expected = [
            "failure: OuterError.context",
            ":74:5 while calling `middle_value`",
            "caused by: MiddleError.context",
            ":59:5 while calling `root_value`",
            "caused by: RootError.origin",
            "originated at examples/probes/causal_failures.hum:27:7",
        ];
        for text in expected {
            assert!(chain.contains(text), "missing {text}: {chain}");
        }
    }

    #[test]
    fn causal_failure_renders_direct_origin_and_same_root_propagation_once() {
        let program = fixture_program(
            "examples/probes/causal_failures.hum",
            include_str!("../examples/probes/causal_failures.hum"),
        );

        let direct = run_program(&program, Some("root_value"), &["true".to_string()]);
        let RunOutcome::Failure(direct_chain) = direct.outcome else {
            panic!("expected direct typed failure, got {:?}", direct.outcome);
        };
        assert!(direct_chain.starts_with("failure: RootError.origin"));
        assert_eq!(direct_chain.matches("originated at").count(), 1);
        assert!(direct_chain.contains("causal_failures.hum:27:7"));

        let propagated = run_program(&program, Some("same_root"), &["true".to_string()]);
        let RunOutcome::Failure(propagated_chain) = propagated.outcome else {
            panic!(
                "expected propagated typed failure, got {:?}",
                propagated.outcome
            );
        };
        assert!(propagated_chain.starts_with("failure: RootError.origin"));
        assert_eq!(propagated_chain.matches("propagated at").count(), 1);
        assert_eq!(propagated_chain.matches("originated at").count(), 1);
        assert!(propagated_chain.contains("while calling `root_value`"));
    }

    #[test]
    fn implicit_fallible_call_rejects_with_shared_diagnostic() {
        let program = fixture_program(
            "fixtures/full_type_check/session_w_implicit_fallible_call_fail.hum",
            include_str!("../fixtures/full_type_check/session_w_implicit_fallible_call_fail.hum"),
        );
        let report = run_program(&program, Some("caller"), &[]);
        assert_eq!(report.outcome, RunOutcome::PreflightRejected);
        assert_eq!(report.diagnostics.len(), 1);
        assert_eq!(
            report.diagnostics[0].code,
            DiagnosticCode::FALLIBLE_CALL_REQUIRES_TRY
        );
        assert!(
            report.diagnostics[0]
                .render()
                .contains("callee declared at")
        );
    }

    #[test]
    fn count_completed_counts_done_records_with_prose_warning() {
        let program = fixture_program(
            "examples/core/count_completed.hum",
            include_str!("../examples/core/count_completed.hum"),
        );
        let report = run_program(
            &program,
            Some("count_completed"),
            &["[{done:true},{done:false},{done:true}]".to_string()],
        );
        assert_eq!(report.outcome, RunOutcome::Success("2".to_string()));
        assert_eq!(
            report.diagnostics.len(),
            1,
            "diagnostics: {:#?}",
            report.diagnostics
        );
        let diagnostic = &report.diagnostics[0];
        assert_eq!(diagnostic.code, DiagnosticCode::UNCHECKED_PROSE_CONTRACT);
        assert_eq!(diagnostic.severity, Severity::Warning);
        let rendered = diagnostic.render();
        assert!(
            rendered.contains(
                "unchecked prose ensures contract: result is at most the number of items"
            ),
            "{rendered}"
        );
    }

    #[test]
    fn wrong_add_fixture_fails_ensures_with_task_blame() {
        let program = fixture_program(
            "fixtures/run/wrong_add_contract.hum",
            include_str!("../fixtures/run/wrong_add_contract.hum"),
        );
        let report = run_program(&program, Some("add"), &["2".to_string(), "3".to_string()]);
        assert_eq!(report.outcome, RunOutcome::ContractViolation);
        assert_eq!(
            report.diagnostics.len(),
            1,
            "diagnostics: {:#?}",
            report.diagnostics
        );
        let diagnostic = &report.diagnostics[0];
        assert_eq!(diagnostic.code, DiagnosticCode::ENSURES_CONTRACT_VIOLATION);
        assert_eq!(diagnostic.severity, Severity::Error);
        let rendered = diagnostic.render();
        assert!(
            rendered.contains("fixtures/run/wrong_add_contract.hum:8:"),
            "{rendered}"
        );
        assert!(
            rendered.contains("task `add` did not satisfy ensures: result == a + b"),
            "{rendered}"
        );
    }

    #[test]
    fn wrong_swap_fixture_fails_old_ensures_with_task_blame() {
        let program = fixture_program(
            "fixtures/run/session_t_wrong_swap_contract.hum",
            include_str!("../fixtures/run/session_t_wrong_swap_contract.hum"),
        );
        let report = run_program(&program, Some("wrong_swap_demo"), &[]);
        assert_eq!(report.outcome, RunOutcome::ContractViolation);
        let diagnostic = &report.diagnostics[0];
        assert_eq!(diagnostic.code, DiagnosticCode::ENSURES_CONTRACT_VIOLATION);
        let rendered = diagnostic.render();
        assert!(
            rendered.contains("task `swap_xy` did not satisfy ensures: result.x == old(point.y)"),
            "{rendered}"
        );
    }

    #[test]
    fn complete_item_preservation_is_checked_not_prose() {
        let program = fixture_program(
            "fixtures/run/session_o_complete_item_field_place.hum",
            include_str!("../fixtures/run/session_o_complete_item_field_place.hum"),
        );
        let report = run_program(&program, Some("complete_item_demo"), &[]);
        assert_eq!(
            report.outcome,
            RunOutcome::Success("{done: true, title: hum}".to_string())
        );
        assert!(
            report.diagnostics.is_empty(),
            "preservation must be a checked old() contract with no prose warning: {:#?}",
            report.diagnostics
        );
    }

    #[test]
    fn word_count_uses_input_list_and_target() {
        const PATH: &str = "examples/probes/word_count.hum";
        const SOURCE: &str = include_str!("../examples/probes/word_count.hum");
        let program = fixture_program(PATH, SOURCE);
        let literal = run_program(&program, Some("count_hum_literal"), &[]);
        assert_eq!(literal.outcome, RunOutcome::Success("2".to_string()));
        assert!(literal.diagnostics.is_empty(), "{:#?}", literal.diagnostics);

        for (label, words, wanted, expected) in [
            ("empty", "[]", "hum", 0),
            ("absent", r#"["lang", "agent"]"#, "hum", 0),
            ("repeated", r#"["hum", "lang", "hum"]"#, "hum", 2),
            ("alternate target", r#"["hum", "lang", "hum"]"#, "lang", 1),
            ("case-sensitive mismatch", r#"["Hum", "HUM"]"#, "hum", 0),
        ] {
            // Exercise source-level calls, not a second counting implementation
            // or an assumption about command-line List Text serialization.
            let source = format!(
                "{SOURCE}\n\ntask word_count_case() -> UInt {{\n  why:\n    exercise the reusable example\n\n  does:\n    return count_word({words}, \"{wanted}\")\n}}\n"
            );
            let program = fixture_program(PATH, &source);
            let report = run_program(&program, Some("word_count_case"), &[]);
            assert_eq!(
                report.outcome,
                RunOutcome::Success(expected.to_string()),
                "{label}"
            );
            assert!(
                report.diagnostics.is_empty(),
                "{label}: {:#?}",
                report.diagnostics
            );
        }
    }

    #[test]
    fn word_count_contract_rejects_wrong_implementation() {
        const PATH: &str = "examples/probes/word_count.hum";
        const SOURCE: &str = include_str!("../examples/probes/word_count.hum");
        const INCREMENT: &str = "set count = count + 1";
        assert_eq!(SOURCE.matches(INCREMENT).count(), 1);
        let source = SOURCE.replacen(INCREMENT, "set count = count + 2", 1);
        let program = fixture_program(PATH, &source);
        let report = run_program(&program, Some("count_hum_literal"), &[]);
        assert_eq!(report.outcome, RunOutcome::ContractViolation);
        assert_eq!(report.diagnostics.len(), 1, "{:#?}", report.diagnostics);
        let diagnostic = &report.diagnostics[0];
        assert_eq!(diagnostic.code, DiagnosticCode::ENSURES_CONTRACT_VIOLATION);
        assert_eq!(diagnostic.severity, Severity::Error);
        assert_eq!(
            diagnostic.message,
            "task `count_word` did not satisfy ensures: result == list_count(words, wanted)"
        );
        let contract_line = SOURCE
            .lines()
            .position(|line| line.trim() == "result == list_count(words, wanted)")
            .expect("helper postcondition")
            + 1;
        assert_eq!(
            diagnostic.span,
            Some(crate::diagnostic::Span::new(PATH, contract_line, 5))
        );
        assert!(diagnostic.help.as_deref().is_some_and(|help| {
            help.contains("task blame") && help.contains("Fix the task body")
        }));
    }

    #[test]
    fn builder_list_len_and_exact_content_contracts_are_checked() {
        let program = fixture_program(
            "examples/probes/list_builder.hum",
            include_str!("../examples/probes/list_builder.hum"),
        );
        let report = run_program(&program, Some("builder_demo"), &[]);
        assert_eq!(
            report.outcome,
            RunOutcome::Success("[parse, check, run]".to_string())
        );
        assert!(report.diagnostics.is_empty(), "{:#?}", report.diagnostics);
    }

    #[test]
    fn spaced_old_is_malformed_executable_predicate() {
        let source = r#"module tests.spaced_old

task echo_amount(amount: UInt) -> UInt {
  why:
    pin the canonical-prefix rule for old

  ensures:
    result == old (amount)

  does:
    return amount
}
"#;
        let program = fixture_program("tests/spaced_old.hum", source);
        let report = run_program(&program, Some("echo_amount"), &["7".to_string()]);
        assert_eq!(report.outcome, RunOutcome::PreflightRejected);
        assert_eq!(report.diagnostics.len(), 1, "{:#?}", report.diagnostics);
        assert_eq!(
            report.diagnostics[0].code,
            DiagnosticCode::INVALID_EXECUTABLE_PREDICATE
        );
    }

    #[test]
    fn spaced_list_len_is_malformed_executable_predicate() {
        let source = r#"module tests.spaced_list_len

task make_items() -> List Text {
  why:
    pin the canonical-prefix rule for list_len

  ensures:
    list_len (result) == 2

  does:
    change items: List Text = []
    let added_a: Unit = list_append(change items, "a")
    let added_b: Unit = list_append(change items, "b")
    return items
}
"#;
        let program = fixture_program("tests/spaced_list_len.hum", source);
        let report = run_program(&program, Some("make_items"), &[]);
        assert_eq!(report.diagnostics.len(), 1, "{:#?}", report.diagnostics);
        assert_eq!(
            report.diagnostics[0].code,
            DiagnosticCode::INVALID_EXECUTABLE_PREDICATE
        );
    }

    #[test]
    fn list_len_is_reachable_from_task_bodies() {
        let source = r#"module tests.list_len_body

task count_items() -> Int {
  why:
    pin list_len as a documented body-reachable length read

  does:
    change items: List Text = []
    let added_a: Unit = list_append(change items, "a")
    let added_b: Unit = list_append(change items, "b")
    return list_len(items)
}
"#;
        let program = fixture_program("tests/list_len_body.hum", source);
        let report = run_program(&program, Some("count_items"), &[]);
        assert_eq!(report.outcome, RunOutcome::Success("2".to_string()));
    }

    #[test]
    fn old_in_task_body_traps_with_clear_message() {
        let source = r#"module tests.old_in_body

task echo_amount(amount: UInt) -> UInt {
  why:
    pin that old() stays contract-only vocabulary

  does:
    return old(amount)
}
"#;
        let program = fixture_program("tests/old_in_body.hum", source);
        let report = run_program(&program, Some("echo_amount"), &["7".to_string()]);
        let RunOutcome::Trap(message) = &report.outcome else {
            panic!("old() in a body must trap, got {:#?}", report.outcome);
        };
        assert!(
            message.contains("available only in `ensures:`"),
            "{message}"
        );
    }

    #[test]
    fn old_in_needs_is_semantically_rejected_before_evaluation() {
        let program = fixture_program(
            "fixtures/run/session_t_old_in_needs_prose.hum",
            include_str!("../fixtures/run/session_t_old_in_needs_prose.hum"),
        );
        let report = run_program(&program, Some("old_in_needs_demo"), &[]);
        assert_eq!(report.outcome, RunOutcome::PreflightRejected);
        assert_eq!(report.diagnostics.len(), 1);
        let rendered = report.diagnostics[0].render();
        assert!(
            rendered.contains("H0704") && rendered.contains("old_place_not_entry_readable_v2"),
            "{rendered}"
        );
    }

    #[test]
    fn task_call_expression_runs_called_task() {
        let source = r#"module tests.calls

task add(a: Int, b: Int) -> Int {
  does:
    return a + b
}

task add_one(value: Int) -> Int {
  does:
    return add(value, 1)
}
"#;
        let program = fixture_program("calls.hum", source);
        let report = run_program(&program, Some("add_one"), &["4".to_string()]);
        assert_eq!(report.outcome, RunOutcome::Success("5".to_string()));
        assert!(
            report.diagnostics.is_empty(),
            "diagnostics: {:#?}",
            report.diagnostics
        );
    }

    #[test]
    fn integer_overflow_traps() {
        let source = r#"module tests.overflow

task overflow(value: Int) -> Int {
  does:
    return value + 1
}
"#;
        let program = fixture_program("overflow.hum", source);
        let report = run_program(&program, Some("overflow"), &[i64::MAX.to_string()]);
        assert_eq!(
            report.outcome,
            RunOutcome::Trap("integer overflow while evaluating `value + 1`".to_string())
        );
        assert!(
            report.diagnostics.is_empty(),
            "diagnostics: {:#?}",
            report.diagnostics
        );
    }

    #[test]
    fn division_by_zero_traps() {
        let source = r#"module tests.divide_trap

task unchecked_divide(a: Int, b: Int) -> Int {
  does:
    return a / b
}
"#;
        let program = fixture_program("divide_trap.hum", source);
        let report = run_program(
            &program,
            Some("unchecked_divide"),
            &["10".to_string(), "0".to_string()],
        );
        assert_eq!(
            report.outcome,
            RunOutcome::Trap("division by zero while evaluating `a / b`".to_string())
        );
        assert!(
            report.diagnostics.is_empty(),
            "diagnostics: {:#?}",
            report.diagnostics
        );
    }

    #[test]
    fn arithmetic_same_precedence_associates_left_to_right() {
        let source = r#"module tests.arith_assoc

task chain_a() -> Int {
  why:
    prove mixed multiply/divide associates left to right

  ensures:
    result == 4

  does:
    return 8 * 2 / 4
}

task chain_b() -> Int {
  does:
    return 7 * 3 / 2
}

task chain_c() -> Int {
  does:
    return 7 * 3 * 2 / 5
}

task chain_d() -> Int {
  does:
    return 7 * 3 / 2 * 5
}
"#;
        let program = fixture_program("arith_assoc.hum", source);
        for (entry, expected) in [
            ("chain_a", "4"),
            ("chain_b", "10"),
            ("chain_c", "8"),
            ("chain_d", "50"),
        ] {
            let report = run_program(&program, Some(entry), &[]);
            assert_eq!(
                report.outcome,
                RunOutcome::Success(expected.to_string()),
                "entry {entry}"
            );
            assert!(
                report.diagnostics.is_empty(),
                "diagnostics: {:#?}",
                report.diagnostics
            );
        }
    }

    #[test]
    fn mixed_add_subtract_traps_on_intermediate_checked_addition() {
        let source = r#"module tests.arith_trap

task trap_mid(value: Int) -> Int {
  does:
    return value + 1 - 1
}
"#;
        let program = fixture_program("arith_trap.hum", source);
        let report = run_program(&program, Some("trap_mid"), &[i64::MAX.to_string()]);
        assert_eq!(
            report.outcome,
            RunOutcome::Trap("integer overflow while evaluating `value + 1`".to_string())
        );
        assert!(
            report.diagnostics.is_empty(),
            "diagnostics: {:#?}",
            report.diagnostics
        );
    }

    #[test]
    fn arithmetic_controls_preserved() {
        let source = r#"module tests.arith_controls

task paren_left() -> Int {
  does:
    return (8 * 2) / 4
}

task paren_right() -> Int {
  does:
    return 8 * (2 / 4)
}

task sub_chain() -> Int {
  does:
    return 10 - 3 - 2
}

task div_chain() -> Int {
  does:
    return 100 / 10 / 2
}

task precedence_mul() -> Int {
  does:
    return 10 - 2 * 3
}

task precedence_add() -> Int {
  does:
    return 10 + 2 * 3
}

task neg_operand() -> Int {
  does:
    return 0 - 7 * 3 / 2
}

task trunc_div() -> Int {
  does:
    return 7 / 2
}
"#;
        let program = fixture_program("arith_controls.hum", source);
        for (entry, expected) in [
            ("paren_left", "4"),
            ("paren_right", "0"),
            ("sub_chain", "5"),
            ("div_chain", "5"),
            ("precedence_mul", "4"),
            ("precedence_add", "16"),
            ("neg_operand", "-10"),
            ("trunc_div", "3"),
        ] {
            let report = run_program(&program, Some(entry), &[]);
            assert_eq!(
                report.outcome,
                RunOutcome::Success(expected.to_string()),
                "entry {entry}"
            );
            assert!(
                report.diagnostics.is_empty(),
                "diagnostics: {:#?}",
                report.diagnostics
            );
        }
    }

    #[test]
    fn app_call_argument_arithmetic_associates_left_to_right() {
        let source = r#"module tests.arith_call_arg

type AppError {
  code: Text
}

app arith_call_arg_probe {
  why:
    prove mixed multiply/divide call arguments associate left to right

  uses:
    stdout.write

  starts with:
    run_tool

  task scaled(value: Int) -> Int {
    why:
      scale the admitted call argument for observation

    uses:
      stdout.write

    allocates:
      nothing

    does:
      return value
  }

  task run_tool -> Result Unit, AppError {
    why:
      print the evaluated call argument through the admitted app entry

    uses:
      stdout.write

    fails when:
      bounded output fails while running the app

    allocates:
      callee-defined allocation behavior

    does:
      let text: Text = int_to_text(scaled(2 * 3 / 2 * 3))
      let written = try stdout_write(text) or fail AppError.output
      return written
  }
}
"#;
        let program = fixture_program("arith_call_arg.hum", source);
        let mut output = RecordingOutput::default();
        let report = run_program_with_output(&program, None, &[], &allowed_stdout(), &mut output);
        assert_eq!(report.outcome, RunOutcome::AppSuccess);
        assert_eq!(output.writes, vec![b"9".to_vec()]);
    }

    #[test]
    fn writable_field_alias_reads_and_writes_through_to_the_owner() {
        let program = fixture_program(
            "examples/probes/writable_field_aliases.hum",
            include_str!("../examples/probes/writable_field_aliases.hum"),
        );
        let report = run_program(
            &program,
            Some("swap_xy_with_aliases"),
            &["{x:1,y:2}".to_string()],
        );
        assert_eq!(
            report.outcome,
            RunOutcome::Success("{x: 2, y: 1}".to_string())
        );
        assert!(report.diagnostics.is_empty(), "{:#?}", report.diagnostics);
    }

    #[test]
    fn writable_field_alias_overlap_traps_with_shared_h0808_blame() {
        let program = fixture_program(
            "fixtures/ownership_check/session_v_program8_overlap_write_fail.hum",
            include_str!("../fixtures/ownership_check/session_v_program8_overlap_write_fail.hum"),
        );
        let report = run_program(
            &program,
            Some("overlapping_write"),
            &["{x:1,y:2}".to_string()],
        );
        assert_eq!(
            report.outcome,
            RunOutcome::Trap("H0808 writable alias overlap".to_string())
        );
        assert_eq!(report.diagnostics.len(), 1);
        assert_eq!(
            report.diagnostics[0].code,
            DiagnosticCode::WRITABLE_ALIAS_OVERLAP
        );
        let rendered = report.diagnostics[0].render();
        assert!(rendered.contains("alias_to_x"), "{rendered}");
        assert!(rendered.contains("point.x"), "{rendered}");
        assert!(rendered.contains(":13:5"), "{rendered}");
        assert!(rendered.contains(":14:5"), "{rendered}");
        assert!(rendered.contains(":15:5"), "{rendered}");
        assert!(
            rendered.contains("definitely distinct direct field"),
            "{rendered}"
        );
    }

    #[test]
    fn writable_field_alias_escape_traps_with_h0809() {
        let program = fixture_program(
            "fixtures/ownership_check/session_v_alias_escape_fail.hum",
            include_str!("../fixtures/ownership_check/session_v_alias_escape_fail.hum"),
        );
        let report = run_program(&program, Some("escaped_alias"), &["{x:1,y:2}".to_string()]);
        assert_eq!(
            report.outcome,
            RunOutcome::Trap("H0809 unsupported writable alias".to_string())
        );
        assert_eq!(
            report.diagnostics[0].code,
            DiagnosticCode::UNSUPPORTED_WRITABLE_ALIAS
        );
    }

    #[test]
    fn writable_alias_to_alias_traps_with_shared_h0809_fact() {
        let program = fixture_program(
            "fixtures/ownership_check/session_v_alias_to_alias_fail.hum",
            include_str!("../fixtures/ownership_check/session_v_alias_to_alias_fail.hum"),
        );
        let report = run_program(&program, Some("alias_to_alias"), &["{x:1,y:2}".to_string()]);
        assert_eq!(
            report.outcome,
            RunOutcome::Trap("H0809 unsupported writable alias".to_string())
        );
        assert_eq!(report.diagnostics.len(), 1);
        let rendered = report.diagnostics[0].render();
        assert!(rendered.contains("writable_alias_to_alias_binding_v0"));
        assert!(rendered.contains("writable alias `first`"));
    }

    #[test]
    fn writable_field_alias_requires_visible_mutation_authority() {
        let program = fixture_program(
            "fixtures/ownership_check/session_v_borrowed_owner_alias_fail.hum",
            include_str!("../fixtures/ownership_check/session_v_borrowed_owner_alias_fail.hum"),
        );
        let report = run_program(
            &program,
            Some("borrowed_owner_alias"),
            &["{x:1,y:2}".to_string()],
        );
        assert_eq!(
            report.outcome,
            RunOutcome::Trap("H0802 borrowed parameter written".to_string())
        );
        assert_eq!(
            report.diagnostics[0].code,
            DiagnosticCode::BORROW_PARAMETER_MUTATION
        );
    }

    #[test]
    fn writable_field_alias_permission_wrapper_traps_with_h0809() {
        let program = fixture_program(
            "fixtures/ownership_check/session_v_alias_permission_wrapper_fail.hum",
            include_str!("../fixtures/ownership_check/session_v_alias_permission_wrapper_fail.hum"),
        );
        let report = run_program(
            &program,
            Some("permission_wrapped_alias"),
            &["{x:1,y:2}".to_string()],
        );
        assert_eq!(
            report.outcome,
            RunOutcome::Trap("H0809 unsupported writable alias".to_string())
        );
        assert!(
            report.diagnostics[0]
                .render()
                .contains("writable_alias_permission_wrapper_v0")
        );
    }

    #[test]
    fn writable_field_alias_cannot_rebind_its_owner() {
        let program = fixture_program(
            "fixtures/ownership_check/session_v_alias_rebind_owner_fail.hum",
            include_str!("../fixtures/ownership_check/session_v_alias_rebind_owner_fail.hum"),
        );
        let report = run_program(
            &program,
            Some("alias_rebinds_owner"),
            &["{x:1,y:2}".to_string()],
        );
        assert_eq!(
            report.outcome,
            RunOutcome::Trap("H0809 unsupported writable alias".to_string())
        );
        assert!(
            report.diagnostics[0]
                .render()
                .contains("writable_alias_rebinds_its_owner_v0")
        );
    }

    #[test]
    fn writable_field_alias_cannot_shadow_an_existing_name() {
        let program = fixture_program(
            "fixtures/ownership_check/session_v_alias_name_collision_fail.hum",
            include_str!("../fixtures/ownership_check/session_v_alias_name_collision_fail.hum"),
        );
        let report = run_program(
            &program,
            Some("alias_name_collision"),
            &["{x:1,y:2}".to_string(), "7".to_string()],
        );
        assert_eq!(
            report.outcome,
            RunOutcome::Trap("H0809 unsupported writable alias".to_string())
        );
        assert!(
            report.diagnostics[0]
                .render()
                .contains("writable_alias_binding_rebinding_v0")
        );
    }

    #[test]
    fn writable_field_alias_cannot_shadow_a_declared_permission() {
        let program = fixture_program(
            "fixtures/ownership_check/session_v_alias_declared_name_collision_fail.hum",
            include_str!(
                "../fixtures/ownership_check/session_v_alias_declared_name_collision_fail.hum"
            ),
        );
        let report = run_program(
            &program,
            Some("alias_declared_name_collision"),
            &["{x:1,y:2}".to_string()],
        );
        assert_eq!(
            report.outcome,
            RunOutcome::Trap("H0809 unsupported writable alias".to_string())
        );
        assert!(
            report.diagnostics[0]
                .render()
                .contains("writable_alias_binding_rebinding_v0")
        );
    }

    #[test]
    fn writable_alias_authority_precedes_overlap_consistently() {
        let program = fixture_program(
            "fixtures/ownership_check/session_v_borrowed_owner_overlap_fail.hum",
            include_str!("../fixtures/ownership_check/session_v_borrowed_owner_overlap_fail.hum"),
        );
        let report = run_program(
            &program,
            Some("borrowed_owner_overlap"),
            &["{x:1,y:2}".to_string()],
        );
        assert_eq!(
            report.outcome,
            RunOutcome::Trap("H0802 borrowed parameter written".to_string())
        );
        assert_eq!(report.diagnostics.len(), 1);
        assert_eq!(
            report.diagnostics[0].code,
            DiagnosticCode::BORROW_PARAMETER_MUTATION
        );
    }

    #[test]
    fn predicate_preflight_aggregates_all_independent_h0704_rows() {
        let program = fixture_program(
            "fixtures/full_type_check/session_af_predicate_v2_boundary_fail.hum",
            include_str!("../fixtures/full_type_check/session_af_predicate_v2_boundary_fail.hum"),
        );
        let report = run_program(&program, Some("malformed_boundaries"), &[]);
        assert_eq!(report.outcome, RunOutcome::PreflightRejected);
        assert_eq!(report.diagnostics.len(), 19);
        assert!(
            report.diagnostics.iter().all(|diagnostic| {
                diagnostic.code == DiagnosticCode::INVALID_EXECUTABLE_PREDICATE
            })
        );
    }

    #[test]
    fn reachable_predicate_preflight_precedes_output_adapter() {
        let program = fixture_program(
            "fixtures/run/session_af_predicate_v2_reachable_callee_fail.hum",
            include_str!("../fixtures/run/session_af_predicate_v2_reachable_callee_fail.hum"),
        );
        let mut output = RecordingOutput::default();
        let report = run_program_with_output(&program, None, &[], &allowed_stdout(), &mut output);
        assert_eq!(report.outcome, RunOutcome::PreflightRejected);
        assert_eq!(output.calls, 0);
        assert_eq!(report.diagnostics.len(), 1);
        assert_eq!(
            report.diagnostics[0].code,
            DiagnosticCode::INVALID_EXECUTABLE_PREDICATE
        );
        assert!(report.diagnostics[0].render().contains("result = 1"));
    }

    #[test]
    fn passed_callable_runtime_depends_on_callable_identity_and_ordinary_value() {
        let cases = [
            ("increment", 41, "42"),
            ("increment", 40, "41"),
            ("double", 41, "82"),
        ];
        for (target, value, expected) in cases {
            let source = format!(
                r#"task increment(value: UInt) -> UInt {{
  does:
    return value + 1
}}

task double(value: UInt) -> UInt {{
  does:
    return value * 2
}}

task apply_once(transform: task(UInt) -> UInt, value: UInt) -> UInt {{
  does:
    return transform(value)
}}

task run -> UInt {{
  does:
    return apply_once({target}, {value})
}}
"#
            );
            let program = fixture_program("passed_callable_runtime.hum", &source);
            assert_eq!(
                run_program(&program, Some("run"), &[]).outcome,
                RunOutcome::Success(expected.to_string())
            );
        }
    }

    #[test]
    fn callable_preflight_rejects_before_output_adapter() {
        let program = fixture_program(
            "fixtures/callable/session_al_wrong_input_fail.hum",
            include_str!("../fixtures/callable/session_al_wrong_input_fail.hum"),
        );
        let mut output = RecordingOutput::default();
        let report = run_program_with_output(
            &program,
            Some("run"),
            &[],
            &OperatorGrantPolicy::default(),
            &mut output,
        );
        assert_eq!(report.outcome, RunOutcome::PreflightRejected);
        assert_eq!(output.calls, 0);
        assert_eq!(report.diagnostics.len(), 1);
        assert_eq!(
            report.diagnostics[0].code,
            DiagnosticCode::CALLABLE_SIGNATURE_MISMATCH
        );

        let escaped = fixture_program(
            "fixtures/callable/session_al_nested_callable_escape_fail.hum",
            include_str!("../fixtures/callable/session_al_nested_callable_escape_fail.hum"),
        );
        let mut output = RecordingOutput::default();
        let report = run_program_with_output(
            &escaped,
            Some("apply_once"),
            &[],
            &OperatorGrantPolicy::default(),
            &mut output,
        );
        assert_eq!(report.outcome, RunOutcome::PreflightRejected);
        assert_eq!(output.calls, 0);
        assert_eq!(report.diagnostics.len(), 1);
        assert_eq!(
            report.diagnostics[0].code,
            DiagnosticCode::INVALID_CALLABLE_FORM
        );
    }

    #[test]
    fn session_aq_static_runtime_causes_are_consumed_once_before_adapters() {
        let program = fixture_program(
            "fixtures/diagnostics/session_aq_static_runtime_shared_cause_fail.hum",
            include_str!("../fixtures/diagnostics/session_aq_static_runtime_shared_cause_fail.hum"),
        );
        let authority = runtime_occurrence_authority(&program).expect("runtime authority");

        let typed_occurrence = crate::typed_failure::analyze_program(&program)
            .occurrences()
            .into_iter()
            .find(|occurrence| occurrence.code == DiagnosticCode::FALLIBLE_CALL_REQUIRES_TRY)
            .expect("typed-failure occurrence");
        let mut collector =
            DiagnosticOccurrenceCollector::from_authority(&authority).expect("typed authority");
        collector
            .consume_exact(&typed_occurrence, typed_occurrence.diagnostic().clone())
            .expect("one typed consumption");
        assert_eq!(
            collector.consume_exact(&typed_occurrence, typed_occurrence.diagnostic().clone()),
            Err(DiagnosticInvariantError::DuplicateOccurrence)
        );

        let mut output = RecordingOutput::default();
        let typed = run_program_with_output(
            &program,
            Some("typed_failure_probe"),
            &[],
            &OperatorGrantPolicy::default(),
            &mut output,
        );
        assert_eq!(typed.outcome, RunOutcome::PreflightRejected);
        assert_eq!(
            typed.diagnostics,
            vec![typed_occurrence.diagnostic().clone()]
        );
        assert_eq!(output.calls, 0);

        let ownership_program = fixture_program(
            "fixtures/diagnostics/session_aq_static_runtime_shared_ownership_fail.hum",
            include_str!(
                "../fixtures/diagnostics/session_aq_static_runtime_shared_ownership_fail.hum"
            ),
        );
        let ownership_authority =
            runtime_occurrence_authority(&ownership_program).expect("ownership authority");
        let ownership = ownership_authority
            .normalized_occurrences()
            .into_iter()
            .find(|occurrence| {
                occurrence.owning_stage() == "ownership_check"
                    && occurrence.code == DiagnosticCode::USE_AFTER_MOVE
            })
            .expect("ownership occurrence");
        let mut collector = DiagnosticOccurrenceCollector::from_authority(&ownership_authority)
            .expect("ownership authority");
        let projection = ownership.diagnostic().clone();
        collector
            .consume_exact(ownership, projection.clone())
            .expect("one ownership consumption");
        assert_eq!(
            collector.consume_exact(ownership, projection),
            Err(DiagnosticInvariantError::DuplicateOccurrence)
        );

        let mut output = RecordingOutput::default();
        let ownership_report = run_program_with_output(
            &ownership_program,
            Some("ownership_probe"),
            &[],
            &OperatorGrantPolicy::default(),
            &mut output,
        );
        assert_eq!(
            ownership_report.outcome,
            RunOutcome::Trap("H0801 use after move".to_string())
        );
        assert_eq!(ownership_report.diagnostics.len(), 1);
        assert_eq!(
            ownership_report.diagnostics[0].code,
            DiagnosticCode::USE_AFTER_MOVE
        );
        assert_eq!(output.calls, 0);
    }

    #[test]
    fn session_aq_execution_time_use_after_move_survivor_is_internal_invariant() {
        let misuse_program = fixture_program(
            "session_aq_unreachable_moved_state_branches.hum",
            r#"task take(consume value: Int) -> Int {
  does:
    return value
}

task read_after_move() -> Int {
  does:
    let value: Int = 7
    let taken: Int = take(consume value)
    return value
}

task consume_after_move() -> Int {
  does:
    let value: Int = 7
    let taken: Int = take(consume value)
    return take(consume value)
}

task set_after_move() -> Int {
  does:
    change value: Int = 7
    let taken: Int = take(consume value)
    set value = 8
    return value
}
"#,
        );
        let misuse_authority =
            runtime_occurrence_authority(&misuse_program).expect("misuse authority");
        for entry in ["read_after_move", "consume_after_move", "set_after_move"] {
            let mut output = RecordingOutput::default();
            let mut replay = RecordingReplay::default();
            let mut locality = CountingLocality::default();
            let mut files = CountingFileRead::default();
            let report = run_program_with_occurrences_and_file_adapters(
                &misuse_program,
                &misuse_authority,
                Some(entry),
                &[],
                &OperatorGrantPolicy::default(),
                RunAdapters {
                    output: &mut output,
                    replay: &mut replay,
                    file_locality: &mut locality,
                    file: &mut files,
                },
            );
            assert_eq!(
                report.outcome,
                RunOutcome::Trap("H0801 use after move".to_string()),
                "ownership preflight must intercept {entry} before execution"
            );
            assert_eq!(report.diagnostics.len(), 1, "{entry}");
            assert_eq!(report.diagnostics[0].code, DiagnosticCode::USE_AFTER_MOVE);
            assert_eq!(output.calls, 0, "{entry}");
            assert_eq!(replay.calls, 0, "{entry}");
            assert_eq!(files.calls, 0, "{entry}");
            assert_eq!(locality.calls, 0, "{entry}");
        }

        let clean_program = fixture_program(
            "session_aq_successful_ownership_preflight.hum",
            r#"task clean(consume value: Int) -> Int {
  does:
    return value
}
"#,
        );
        let clean_authority =
            runtime_occurrence_authority(&clean_program).expect("clean runtime authority");
        let policy = OperatorGrantPolicy::default();
        let mut output = RecordingOutput::default();
        let mut replay = RecordingReplay::default();
        let mut locality = CountingLocality::default();
        let mut files = CountingFileRead::default();
        let report = run_program_with_occurrences_and_file_adapters(
            &clean_program,
            &clean_authority,
            Some("clean"),
            &[OsString::from("7")],
            &policy,
            RunAdapters {
                output: &mut output,
                replay: &mut replay,
                file_locality: &mut locality,
                file: &mut files,
            },
        );
        assert_eq!(report.outcome, RunOutcome::Success("7".to_string()));
        assert!(report.diagnostics.is_empty());

        let (branches, diagnostics) = probe_corrupted_moved_state_branches(
            &clean_program,
            &clean_authority,
            &policy,
            RunAdapters {
                output: &mut output,
                replay: &mut replay,
                file_locality: &mut locality,
                file: &mut files,
            },
        )
        .expect("test-only post-preflight moved-state corruption probe");
        assert_eq!(
            branches
                .iter()
                .map(|(branch, _)| *branch)
                .collect::<Vec<_>>(),
            ["read_value", "read_consume_value", "ensure_can_set"]
        );
        for (branch, message) in branches {
            assert!(
                message.starts_with("diagnostic invariant failure:"),
                "{branch}"
            );
            assert!(
                message.contains("ownership preflight allowed post-move access"),
                "{branch}"
            );
            assert!(!message.contains("H0801"), "{branch}");
        }
        assert!(diagnostics.is_empty());
        assert_eq!(output.calls, 0);
        assert!(output.writes.is_empty());
        assert_eq!(replay.calls, 0);
        assert_eq!(files.calls, 0);
        assert_eq!(locality.calls, 0);
    }

    #[test]
    fn session_aq_reachable_second_ownership_occurrence_is_consumed_exactly() {
        let program = fixture_program(
            "fixtures/diagnostics/session_aq_reachable_second_ownership_occurrence_fail.hum",
            include_str!(
                "../fixtures/diagnostics/session_aq_reachable_second_ownership_occurrence_fail.hum"
            ),
        );
        let authority = runtime_occurrence_authority(&program).expect("runtime authority");
        let mut ownership = authority
            .normalized_occurrences()
            .into_iter()
            .filter(|occurrence| {
                occurrence.owning_stage() == "ownership_check"
                    && occurrence.code == DiagnosticCode::USE_AFTER_MOVE
            })
            .cloned()
            .collect::<Vec<_>>();
        ownership.sort_by_key(|occurrence| {
            occurrence
                .diagnostic()
                .span
                .as_ref()
                .expect("ownership primary span")
                .line
        });
        assert_eq!(ownership.len(), 2);
        let first = &ownership[0];
        let second = &ownership[1];
        assert_ne!(first.id(), second.id());
        assert_eq!(
            second.diagnostic().message,
            "value `second` was used after it was moved"
        );
        assert_eq!(
            second.diagnostic().help.as_deref(),
            Some(
                "Fix task `reachable_second`: `second` moved at fixtures/diagnostics/session_aq_reachable_second_ownership_occurrence_fail.hum:38:7; use it before that move or create a fresh owned value."
            )
        );
        assert_eq!(
            second.diagnostic().span.as_ref().map(|span| span.line),
            Some(40)
        );
        assert!(second.diagnostic().related_spans.is_empty());

        let mut substitution =
            DiagnosticOccurrenceCollector::from_authority(&authority).expect("authority");
        assert_eq!(
            substitution.consume_exact(first, second.diagnostic().clone()),
            Err(DiagnosticInvariantError::DiagnosticProjectionMismatch)
        );
        for field in 0..7 {
            let mut projection = second.diagnostic().clone();
            match field {
                0 => projection.code = DiagnosticCode::LINEAR_RESOURCE_CONSUMED_TWICE,
                1 => projection.severity = Severity::Warning,
                2 => projection.message.push_str(" changed"),
                3 => projection.help = Some("wrong ownership repair".to_string()),
                4 => projection.span.as_mut().expect("H0801 span").column += 1,
                5 => projection
                    .related_spans
                    .push(crate::diagnostic::RelatedSpan {
                        label: "wrong move site".to_string(),
                        span: crate::diagnostic::Span::new("wrong.hum", 1, 1),
                    }),
                _ => {
                    projection.related_spans = vec![
                        crate::diagnostic::RelatedSpan {
                            label: "second".to_string(),
                            span: crate::diagnostic::Span::new("wrong.hum", 2, 1),
                        },
                        crate::diagnostic::RelatedSpan {
                            label: "first".to_string(),
                            span: crate::diagnostic::Span::new("wrong.hum", 1, 1),
                        },
                    ];
                }
            }
            assert_eq!(
                DiagnosticOccurrenceCollector::from_authority(&authority)
                    .expect("ownership authority")
                    .consume_exact(second, projection),
                Err(DiagnosticInvariantError::DiagnosticProjectionMismatch),
                "H0801 public field mutation {field} must fail closed"
            );
        }

        let authoritative = authority.occurrences().cloned().collect::<Vec<_>>();
        let mut reports = Vec::new();
        for reverse in [false, true] {
            let mut reordered = DiagnosticOccurrenceSet::default();
            let ordered = if reverse {
                authoritative.iter().rev().cloned().collect::<Vec<_>>()
            } else {
                authoritative.clone()
            };
            for occurrence in ordered {
                reordered
                    .insert_owned(occurrence)
                    .expect("unique occurrence");
            }
            let mut output = RecordingOutput::default();
            let mut replay = RecordingReplay::new(&[]);
            let report = run_program_with_occurrences_and_adapters(
                &program,
                &reordered,
                None,
                &[],
                &allowed_stdout(),
                &mut output,
                &mut replay,
            );
            assert_eq!(output.calls, 0, "ownership preflight must precede output");
            assert_eq!(
                report.outcome,
                RunOutcome::Trap("H0801 use after move".to_string())
            );
            assert_eq!(report.diagnostics, vec![second.diagnostic().clone()]);
            reports.push(report);
        }
        assert_eq!(reports[0], reports[1]);
    }

    #[test]
    fn session_aq_behavioral_legacy_classifier_witness_fails_wrong_occurrence() {
        let program = fixture_program(
            "fixtures/diagnostics/session_aq_reachable_second_ownership_occurrence_fail.hum",
            include_str!(
                "../fixtures/diagnostics/session_aq_reachable_second_ownership_occurrence_fail.hum"
            ),
        );
        let authority = runtime_occurrence_authority(&program).expect("runtime authority");
        let mut ownership = authority
            .normalized_occurrences()
            .into_iter()
            .filter(|occurrence| {
                occurrence.owning_stage() == "ownership_check"
                    && occurrence.code == DiagnosticCode::USE_AFTER_MOVE
            })
            .cloned()
            .collect::<Vec<_>>();
        ownership.sort_by_key(|occurrence| {
            occurrence
                .diagnostic()
                .span
                .as_ref()
                .expect("ownership span")
                .line
        });
        let [earlier, later] = ownership.as_slice() else {
            panic!("two H0801 witness occurrences");
        };
        let reachable_task = program
            .files
            .iter()
            .find_map(|file| super::find_task_in_items(&file.items, "reachable_second"))
            .expect("reachable task");
        let reachable_identity = crate::resolve::semantic_task_identity(&program, reachable_task);
        let canonical = crate::ownership_check::runtime_use_after_move_blockers(
            &program,
            &std::collections::BTreeSet::from([reachable_identity]),
        )
        .expect("canonical producer blockers");
        assert_eq!(canonical.len(), 1);
        assert_eq!(canonical[0].occurrence().id(), later.id());
        assert_ne!(earlier.id(), later.id());
        assert_ne!(earlier.semantic_origin(), later.semantic_origin());
        assert_ne!(earlier.relationship_route(), later.relationship_route());
        assert_eq!(earlier.semantic_owner(), later.semantic_owner());

        let legacy_code_first = ownership
            .iter()
            .find(|occurrence| occurrence.code == later.code)
            .expect("legacy code match");
        let legacy_prefix_first = ownership
            .iter()
            .find(|occurrence| {
                occurrence.origin_kind() == later.origin_kind()
                    && occurrence.owning_stage() == later.owning_stage()
            })
            .expect("legacy prefix match");
        let legacy_projection_first = ownership
            .iter()
            .find(|occurrence| {
                occurrence.diagnostic().code == later.diagnostic().code
                    && occurrence.diagnostic().severity == later.diagnostic().severity
            })
            .expect("legacy projection match");
        for legacy in [
            ownership.first().expect("legacy first match"),
            legacy_code_first,
            legacy_prefix_first,
            legacy_projection_first,
        ] {
            assert_eq!(legacy.id(), earlier.id());
            assert_ne!(legacy.id(), canonical[0].occurrence().id());
            assert!(
                DiagnosticOccurrenceCollector::from_authority(&authority)
                    .expect("legacy witness authority")
                    .consume_exact(legacy, later.diagnostic().clone())
                    .is_err(),
                "any legacy selector must fail the canonical consumption assertion"
            );
        }
    }

    #[test]
    fn session_aq_runtime_producer_substitutions_fail_closed() {
        let typed_program = fixture_program(
            "fixtures/diagnostics/session_aq_static_runtime_shared_cause_fail.hum",
            include_str!("../fixtures/diagnostics/session_aq_static_runtime_shared_cause_fail.hum"),
        );
        let typed_authority =
            runtime_occurrence_authority(&typed_program).expect("typed authority");
        let typed = crate::typed_failure::analyze_program(&typed_program)
            .occurrences()
            .into_iter()
            .next()
            .expect("typed occurrence");
        let mut typed_projection = typed.diagnostic().clone();
        typed_projection.severity = Severity::Warning;
        assert_eq!(
            DiagnosticOccurrenceCollector::from_authority(&typed_authority)
                .expect("typed collector")
                .consume_exact(&typed, typed_projection),
            Err(DiagnosticInvariantError::DiagnosticProjectionMismatch)
        );

        let callable_program = fixture_program(
            "fixtures/callable/session_al_wrong_input_fail.hum",
            include_str!("../fixtures/callable/session_al_wrong_input_fail.hum"),
        );
        let callable_authority =
            runtime_occurrence_authority(&callable_program).expect("callable authority");
        let callable = crate::callable::diagnostic_occurrences(&callable_program)
            .into_iter()
            .next()
            .expect("callable occurrence");
        let mut callable_projection = callable.diagnostic().clone();
        callable_projection.related_spans.reverse();
        if callable_projection.related_spans.len() < 2 {
            callable_projection.message.push_str(" changed");
        }
        assert_eq!(
            DiagnosticOccurrenceCollector::from_authority(&callable_authority)
                .expect("callable collector")
                .consume_exact(&callable, callable_projection),
            Err(DiagnosticInvariantError::DiagnosticProjectionMismatch)
        );

        let type_program = fixture_program(
            "session_aq_reachable_unknown_type_fail.hum",
            "task bad(value: MissingType) -> Int {\n  does:\n    return 0\n}\n",
        );
        let type_authority = runtime_occurrence_authority(&type_program).expect("type authority");
        let type_occurrence = crate::type_check::diagnostic_occurrence_set(&type_program, &[])
            .occurrences()
            .find(|occurrence| {
                occurrence.cause_key()
                    == crate::diagnostic_catalog::DiagnosticCauseKey::producer_owned(82)
            })
            .cloned()
            .expect("type occurrence");
        let mut type_projection = type_occurrence.diagnostic().clone();
        type_projection.help = Some("wrong type repair".to_string());
        assert_eq!(
            DiagnosticOccurrenceCollector::from_authority(&type_authority)
                .expect("type collector")
                .consume_exact(&type_occurrence, type_projection),
            Err(DiagnosticInvariantError::DiagnosticProjectionMismatch)
        );
        let type_report = run_program(&type_program, Some("bad"), &[]);
        assert_eq!(type_report.outcome, RunOutcome::PreflightRejected);
        assert_eq!(
            type_report.diagnostics,
            vec![type_occurrence.diagnostic().clone()]
        );

        let predicate_program = fixture_program(
            "fixtures/run/session_af_predicate_v2_reachable_callee_fail.hum",
            include_str!("../fixtures/run/session_af_predicate_v2_reachable_callee_fail.hum"),
        );
        let predicate_authority =
            runtime_occurrence_authority(&predicate_program).expect("predicate authority");
        let predicate_occurrence = crate::predicate::analyze_program(&predicate_program)
            .facts()
            .iter()
            .find_map(crate::predicate::PredicateFact::diagnostic_occurrence)
            .expect("predicate occurrence");
        let mut predicate_projection = predicate_occurrence.diagnostic().clone();
        predicate_projection
            .span
            .as_mut()
            .expect("predicate span")
            .column += 1;
        assert_eq!(
            DiagnosticOccurrenceCollector::from_authority(&predicate_authority)
                .expect("predicate collector")
                .consume_exact(&predicate_occurrence, predicate_projection),
            Err(DiagnosticInvariantError::DiagnosticProjectionMismatch)
        );
    }

    #[test]
    fn session_aq_same_code_and_app_scope_occurrences_remain_exact() {
        let same_code = fixture_program(
            "fixtures/diagnostics/session_aq_same_code_distinct_occurrences_fail.hum",
            include_str!(
                "../fixtures/diagnostics/session_aq_same_code_distinct_occurrences_fail.hum"
            ),
        );
        let authority = runtime_occurrence_authority(&same_code).expect("same-code authority");
        let matching = authority
            .normalized_occurrences()
            .into_iter()
            .filter(|occurrence| occurrence.code == DiagnosticCode::FALLIBLE_CALL_REQUIRES_TRY)
            .collect::<Vec<_>>();
        assert_eq!(matching.len(), 2);
        assert_ne!(matching[0].id(), matching[1].id());
        assert!(
            matching[0].diagnostic().span.as_ref().unwrap().line
                < matching[1].diagnostic().span.as_ref().unwrap().line
        );

        let app_scope = fixture_program(
            "fixtures/diagnostics/session_aq_app_scope_reanalysis_fail.hum",
            include_str!("../fixtures/diagnostics/session_aq_app_scope_reanalysis_fail.hum"),
        );
        let first = crate::capability_root::diagnostic_occurrence_set(&app_scope);
        let second = crate::capability_root::diagnostic_occurrence_set(&app_scope);
        assert_eq!(first, second);
        assert_eq!(first.occurrences().count(), 1);
        let occurrence = first.occurrences().next().expect("capability occurrence");
        assert!(!occurrence.relationship_route().is_empty());
        assert!(occurrence.resolver_call_occurrence().is_some());
    }

    fn fixture_program(path: &str, source: &str) -> Program {
        let parsed = parser::parse_source(path, source);
        let mut diagnostics = parsed.diagnostics.clone();
        diagnostics.extend(check::check_file(&parsed));
        let errors = diagnostics
            .iter()
            .filter(|diagnostic| diagnostic.severity == Severity::Error)
            .collect::<Vec<_>>();
        assert!(errors.is_empty(), "fixture diagnostics: {errors:#?}");
        Program {
            files: vec![parsed.file],
        }
    }

    // WO27 Part 1a: `text_split` exact-substring semantics (decision 0021).
    #[test]
    fn text_split_owned_matches_normative_edges() {
        let cases: &[(&str, &str, &[&str])] = &[
            ("aaa", "aa", &["", "a"]),
            (",a,b", ",", &["", "a", "b"]),
            ("a,b,", ",", &["a", "b", ""]),
            ("a,,b", ",", &["a", "", "b"]),
            ("abc", ",", &["abc"]),
            ("", ",", &[""]),
            ("a,b,c", ",", &["a", "b", "c"]),
            ("aaaa", "aa", &["", "", ""]),
            ("héllo wörld", " ", &["héllo", "wörld"]),
        ];
        for (text, separator, expected) in cases {
            assert_eq!(
                split_text_owned(text, separator),
                expected
                    .iter()
                    .map(|piece| (*piece).to_string())
                    .collect::<Vec<_>>(),
                "text={text:?} sep={separator:?}"
            );
        }
    }

    // WO27 Part 1a: every piece is an owned copy, never a view into the source.
    #[test]
    fn text_split_owned_returns_owned_pieces() {
        let text = String::from("a,b");
        let pieces = split_text_owned(&text, ",");
        assert_eq!(pieces.len(), 2);
        let text_start = text.as_ptr() as usize;
        let text_end = text_start + text.len();
        for (index, piece) in pieces.iter().enumerate() {
            let piece_ptr = piece.as_ptr() as usize;
            assert!(
                piece_ptr < text_start || piece_ptr >= text_end,
                "piece {index} must not alias the source text"
            );
        }
    }

    // WO27 Part 1a: the app probe exercises the production split path.
    #[test]
    fn text_split_app_probe_writes_marker_on_success() {
        let program = fixture_program(
            "examples/probes/text_split.hum",
            include_str!("../examples/probes/text_split.hum"),
        );
        let mut output = RecordingOutput::default();
        let report = run_program_with_output(
            &program,
            None,
            &["a,b,c".to_string(), ",".to_string()],
            &allowed_stdout(),
            &mut output,
        );
        assert_eq!(report.outcome, RunOutcome::AppSuccess);
        assert_eq!(output.writes, vec!["split-ok".as_bytes()]);
    }

    // WO27 Part 2: decision 0022 decode applies in the tree-walking runner,
    // not just the canonical AST. A `"\n"` literal evaluates to U+000A, so
    // splitting `"a\nb"` on `"\n"` yields two pieces.
    #[test]
    fn runner_text_literal_newline_escape_decodes() {
        let program = fixture_program(
            "examples/probes/decoded_newline_probe.hum",
            include_str!("../examples/probes/decoded_newline_probe.hum"),
        );
        let mut output = RecordingOutput::default();
        let report = run_program_with_output(
            &program,
            Some("decoded_newline_probe"),
            &[],
            &allowed_stdout(),
            &mut output,
        );
        assert_eq!(report.outcome, RunOutcome::Success("\n".to_string()));
    }

    // WO27 Part 1a: a runtime-computed empty separator fails closed as a
    // typed failure through the app path.
    #[test]
    fn text_split_app_probe_empty_separator_raises_sep_empty() {
        let program = fixture_program(
            "examples/probes/text_split.hum",
            include_str!("../examples/probes/text_split.hum"),
        );
        let mut output = RecordingOutput::default();
        let report = run_program_with_output(
            &program,
            None,
            &["a,b,c".to_string(), String::new()],
            &allowed_stdout(),
            &mut output,
        );
        let RunOutcome::AppFailure(chain) = report.outcome else {
            panic!("expected typed app failure, got {:?}", report.outcome);
        };
        assert!(chain.contains("failure: SplitError.split"));
        assert!(chain.contains("caused by: TextSplitError.SepEmpty"));
        assert!(chain.contains("while calling `text_split`"));
        assert_eq!(output.calls, 0);
    }

    // WO27 Part 1a: the pure entry probe observes exact boundary pieces.
    #[test]
    fn text_split_entry_probe_observes_boundary_pieces() {
        let program = fixture_program(
            "examples/probes/text_split_args.hum",
            include_str!("../examples/probes/text_split_args.hum"),
        );
        let cases: &[(&str, &str, &str)] = &[
            ("a,b,c", ",", "[a, b, c]"),
            ("a,,b", ",", "[a, , b]"),
            (",a,b", ",", "[, a, b]"),
            ("a,b,", ",", "[a, b, ]"),
            ("abc", ",", "[abc]"),
            ("", ",", "[]"),
            ("aaa", "aa", "[, a]"),
        ];
        for (text, separator, expected) in cases {
            let mut output = RecordingOutput::default();
            let report = run_program_with_output(
                &program,
                Some("split_args"),
                &[(*text).to_string(), (*separator).to_string()],
                &allowed_stdout(),
                &mut output,
            );
            assert_eq!(
                report.outcome,
                RunOutcome::Success((*expected).to_string()),
                "text={text:?} sep={separator:?}"
            );
        }
    }

    // WO27 Part 1a: a runtime-computed empty separator surfaces through the
    // pure entry probe as the task's declared failure, wrapping SepEmpty.
    #[test]
    fn text_split_entry_probe_empty_separator_wraps_sep_empty() {
        let program = fixture_program(
            "examples/probes/text_split_args.hum",
            include_str!("../examples/probes/text_split_args.hum"),
        );
        let mut output = RecordingOutput::default();
        let report = run_program_with_output(
            &program,
            Some("split_args"),
            &["a,b,c".to_string(), String::new()],
            &allowed_stdout(),
            &mut output,
        );
        let RunOutcome::Failure(chain) = report.outcome else {
            panic!("expected typed failure, got {:?}", report.outcome);
        };
        assert!(chain.contains("failure: SplitError.split"));
        assert!(chain.contains("caused by: TextSplitError.SepEmpty"));
    }

    // Decision 0028: infallible integer rendering. Normative cases: base 10,
    // `-` prefix for negatives (Int only), no leading zeros, ASCII digits,
    // deterministic. `i64::MIN` renders without negation overflow; it is
    // reached here by computation, while the bare `-9223372036854775808`
    // literal is covered by the WO30 Item 5 fixture below (the parser seals
    // it as a valid `Int` literal with value `i64::MIN`).
    #[test]
    fn uint_to_text_renders_normative_cases() {
        let program = fixture_program(
            "decision_0028_uint_to_text.hum",
            r#"app render_probe {
  why:
    decision 0028 normative rendering cases

  uses:
    stdout.write

  starts with:
    render

  task render() -> Result Unit, OutputError {
    why:
      render normative uint cases

    uses:
      stdout.write

    fails when:
      bounded output fails while running the app

    does:
      let t0 = uint_to_text(0)
      let t1 = uint_to_text(42)
      let t2 = uint_to_text(1000000)
      let t3 = uint_to_text(9223372036854775807)
      let w0 = try stdout_write(t0)
      let w1 = try stdout_write(t1)
      let w2 = try stdout_write(t2)
      let w3 = try stdout_write(t3)
  }
}
"#,
        );
        let mut output = RecordingOutput::default();
        let report = run_program_with_output(&program, None, &[], &allowed_stdout(), &mut output);
        assert_eq!(report.outcome, RunOutcome::AppSuccess);
        let text: Vec<String> = output
            .writes
            .iter()
            .map(|bytes| String::from_utf8(bytes.clone()).expect("ascii output"))
            .collect();
        assert_eq!(text, vec!["0", "42", "1000000", "9223372036854775807"]);
    }

    // Decision 0028 (rework): a negative reaching `uint_to_text` is an
    // invariant violation and traps (like division by zero) instead of
    // rendering "-5". The checker accepts the call exactly like a user-task
    // call, so the trap is the runtime's fail-closed backstop.
    #[test]
    fn uint_to_text_negative_value_traps() {
        let program = fixture_program(
            "decision_0028_uint_to_text_negative.hum",
            r#"app render_probe {
  why:
    decision 0028 negative uint traps

  uses:
    stdout.write

  starts with:
    render

  task render() -> Result Unit, OutputError {
    why:
      negative reaching uint_to_text traps

    uses:
      stdout.write

    fails when:
      bounded output fails while running the app

    does:
      let t = uint_to_text(0 - 5)
      let w0 = try stdout_write(t)
  }
}
"#,
        );
        let mut output = RecordingOutput::default();
        let report = run_program_with_output(&program, None, &[], &allowed_stdout(), &mut output);
        assert_eq!(
            report.outcome,
            RunOutcome::Trap(
                "uint_to_text invariant violation: received negative value -5, but UInt cannot be negative"
                    .to_string()
            )
        );
    }

    #[test]
    fn int_to_text_renders_normative_cases() {
        let program = fixture_program(
            "decision_0028_int_to_text.hum",
            r#"app render_probe {
  why:
    decision 0028 normative rendering cases

  uses:
    stdout.write

  starts with:
    render

  task render() -> Result Unit, OutputError {
    why:
      render normative int cases

    uses:
      stdout.write

    fails when:
      bounded output fails while running the app

    does:
      let t0 = int_to_text(0)
      let t1 = int_to_text(42)
      let t2 = int_to_text(-7)
      let t3 = int_to_text(9223372036854775807)
      let t4 = int_to_text(-9223372036854775807 - 1)
      let w0 = try stdout_write(t0)
      let w1 = try stdout_write(t1)
      let w2 = try stdout_write(t2)
      let w3 = try stdout_write(t3)
      let w4 = try stdout_write(t4)
  }
}
"#,
        );
        let mut output = RecordingOutput::default();
        let report = run_program_with_output(&program, None, &[], &allowed_stdout(), &mut output);
        assert_eq!(report.outcome, RunOutcome::AppSuccess);
        let text: Vec<String> = output
            .writes
            .iter()
            .map(|bytes| String::from_utf8(bytes.clone()).expect("ascii output"))
            .collect();
        assert_eq!(
            text,
            vec![
                "0",
                "42",
                "-7",
                "9223372036854775807",
                "-9223372036854775808"
            ]
        );
    }

    #[test]
    fn int_to_text_renders_bare_i64_min_literal() {
        // WO30 Item 5: the bare `-9223372036854775808` literal parses as a
        // valid `Int` with value `i64::MIN` (no diagnostic, no panic) and
        // round-trips through `int_to_text`.
        let program = fixture_program(
            "wo30_item5_bare_i64_min.hum",
            r#"app render_probe {
  why:
    WO30 Item 5 bare i64::MIN literal round-trip

  uses:
    stdout.write

  starts with:
    render

  task render() -> Result Unit, OutputError {
    why:
      render the bare i64::MIN literal

    uses:
      stdout.write

    fails when:
      bounded output fails while running the app

    does:
      let t = int_to_text(-9223372036854775808)
      let w = try stdout_write(t)
  }
}
"#,
        );
        let mut output = RecordingOutput::default();
        let report = run_program_with_output(&program, None, &[], &allowed_stdout(), &mut output);
        assert_eq!(report.outcome, RunOutcome::AppSuccess);
        let text: Vec<String> = output
            .writes
            .iter()
            .map(|bytes| String::from_utf8(bytes.clone()).expect("ascii output"))
            .collect();
        assert_eq!(text, vec!["-9223372036854775808"]);
    }

    #[test]
    fn int_render_builtins_compose_via_sequential_writes() {
        // Decision 0028's correction: "C alone solves wordfreq's output" —
        // conventional `word: count` lines compose by sequential writes, no
        // concatenation needed.
        let program = fixture_program(
            "decision_0028_word_count_line.hum",
            r#"app word_count_probe {
  why:
    wordfreq prints word-count lines without concatenation

  uses:
    stdout.write

  starts with:
    render

  task render(count: UInt) -> Result Unit, OutputError {
    why:
      print one word-count line

    uses:
      stdout.write

    fails when:
      bounded output fails while running the app

    does:
      let tc = uint_to_text(count)
      let w0 = try stdout_write("hum")
      let w1 = try stdout_write(": ")
      let w2 = try stdout_write(tc)
      let w3 = try stdout_write("\n")
  }
}
"#,
        );
        let mut output = RecordingOutput::default();
        let report = run_program_with_output(
            &program,
            None,
            &["3".to_string()],
            &allowed_stdout(),
            &mut output,
        );
        assert_eq!(report.outcome, RunOutcome::AppSuccess);
        let text: Vec<String> = output
            .writes
            .iter()
            .map(|bytes| String::from_utf8(bytes.clone()).expect("ascii output"))
            .collect();
        assert_eq!(text, vec!["hum", ": ", "3", "\n"]);
    }
}
