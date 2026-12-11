use std::collections::{BTreeMap, BTreeSet};

use crate::ast::{
    CanonicalExpression, CanonicalExpressionKind, Item, Param, ParamPermission,
    ParsedBlockRelationship, ParsedBodyStatement, ParsedBodyStatementKind, ParsedIdentifier,
    Program, Section, Task,
};
use crate::callable;
use crate::core_body::{self, BodyStatement};
use crate::core_contract;
use crate::diagnostic::{
    Diagnostic, DiagnosticCode, DiagnosticOccurrence, DiagnosticOccurrenceSet, Severity, Span,
};
use crate::effect_check;
use crate::element_place;
use crate::field_place;
use crate::graph::is_meaningful_line_text;
use crate::resolve::{
    self, CallableResolverSummaries, ResolveCallOccurrenceSummary, ResolveDefinitionSummary,
};
use crate::return_dependency::{self, ReturnDependency};
use crate::version;
use crate::writable_field_alias::{self, AliasAnalysis, AliasBinding, AliasIssueKind};

pub const OWNERSHIP_CHECK_SCHEMA: &str = "hum.ownership_check.v0";
pub const OWNERSHIP_CHECK_MODE: &str = "recognized_core_ownership_gate_v0";
pub const OWNERSHIP_CHECK_STATUS: &str = "recognized_core_ownership_gate_available_v0";

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct IndexBinding {
    pub(crate) name: String,
    pub(crate) definition: String,
    pub(crate) span: Span,
}

impl From<&ResolveDefinitionSummary> for IndexBinding {
    fn from(definition: &ResolveDefinitionSummary) -> Self {
        Self {
            name: definition.name.clone(),
            definition: definition.id.clone(),
            span: definition.source_span.clone(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum IndexOperand {
    Binding(IndexBinding),
    Text(String),
    UInt(i64),
}

#[derive(Debug)]
pub(crate) enum IndexOperation {
    New(IndexBinding),
    Insert(IndexBinding, IndexOperand, IndexOperand),
    Lookup(IndexBinding, IndexOperand, IndexBinding),
}

#[derive(Default)]
pub(crate) struct TextRowIndexAdmission {
    pub(crate) diagnostics: Vec<DiagnosticOccurrence>,
    pub(crate) operations: BTreeMap<(String, String, usize, usize), IndexOperation>,
    pub(crate) bindings: BTreeMap<(String, usize, String), String>,
}

pub(crate) fn text_row_index_maybe_used(program: &Program) -> bool {
    fn mentions(items: &[Item]) -> bool {
        items.iter().any(|item| {
            index_signature_span(item).is_some()
                || matches!(item, Item::App(app) if mentions(&app.items))
                || item_sections(item).iter().any(|section| {
                    section.lines.iter().any(|line| {
                        line.text.contains("text_row_index_") || line.text.contains("TextRowIndex")
                    })
                })
        })
    }
    program.files.iter().any(|file| mentions(&file.items))
}

fn has_index_type(text: &str) -> bool {
    text.split(|ch: char| !ch.is_alphanumeric() && ch != '_')
        .any(|token| token == "TextRowIndex")
}

pub(crate) fn row_index_declared_type(text: &str) -> bool {
    let left = text.split_once('=').map_or(text, |(left, _)| left);
    left.split_once(':')
        .is_some_and(|(_, ty)| has_index_type(ty))
}

fn index_signature_span(item: &Item) -> Option<&Span> {
    match item {
        Item::Task(task) => task
            .params
            .iter()
            .find(|param| has_index_type(&param.ty))
            .map(|param| &param.type_syntax.span)
            .or_else(|| {
                task.result.as_deref().filter(|ty| has_index_type(ty))?;
                task.result_syntax.as_ref().map(|ty| &ty.span)
            }),
        Item::Type(ty) => ty
            .fields
            .iter()
            .find(|field| has_index_type(&field.ty))
            .map(|field| &field.span),
        Item::Store(store) if has_index_type(&store.ty) => Some(&store.span),
        Item::Test(test) => test
            .params
            .iter()
            .find(|param| has_index_type(&param.ty))
            .map(|param| &param.type_syntax.span),
        _ => None,
    }
}

pub(crate) fn text_row_index_admission(
    program: &Program,
    shared: &IndexOwnershipContext<'_>,
    types: &[crate::full_type_check::TextRowIndexType],
    reachable: Option<&BTreeSet<String>>,
    project_existing_moves: bool,
) -> TextRowIndexAdmission {
    let resolver = shared.resolver;
    fn collect<'a>(items: &'a [Item], all: &mut Vec<&'a Item>) {
        for item in items {
            all.push(item);
            if let Item::App(app) = item {
                collect(&app.items, all);
            }
        }
    }
    let mut items = Vec::new();
    for file in &program.files {
        collect(&file.items, &mut items);
    }
    let types: BTreeMap<_, _> = types
        .iter()
        .map(|typed| (typed.node.as_str(), typed))
        .collect();
    let mut admission = TextRowIndexAdmission::default();
    let mut opaque_bindings = BTreeSet::new();
    let mut allowed_nodes = BTreeSet::new();
    let mut refused_nodes = BTreeSet::new();
    let mut reachable_sections = BTreeSet::new();
    for item in items {
        if reachable.is_some() && matches!(item, Item::Test(_)) {
            continue;
        }
        let owner = match item {
            Item::Task(task) => Some(resolver.task_definition_id(task)),
            _ => None,
        };
        let semantic_owner = owner
            .as_ref()
            .and_then(|id| {
                resolver
                    .definitions
                    .iter()
                    .find(|definition| definition.id == *id)
            })
            .map(|definition| definition.semantic_identity.as_str());
        if let (Some(reachable), Some(owner)) = (reachable, &owner)
            && !reachable.contains(owner)
        {
            continue;
        }
        if let Some(span) = index_signature_span(item) {
            admission.diagnostics.push(*index_refusal(
                197,
                span,
                &resolve::semantic_item_identity_for(program, item),
                "TextRowIndex is confined to a direct owned local in a task body",
            ));
        }
        for section in item_sections(item) {
            if section.name != "does" || (reachable.is_some() && owner.is_none()) {
                continue;
            }
            let body = shared.body(section);
            let local;
            let parsed = if let Some(body) = body {
                body.parsed
            } else {
                local = section
                    .body_syntax
                    .iter()
                    .flatten()
                    .cloned()
                    .collect::<Vec<_>>();
                &local
            };
            let calls: Vec<_> = resolve::text_row_index_calls(parsed).collect();
            if !section.lines.iter().any(|line| {
                line.text.contains("text_row_index_") || line.text.contains("TextRowIndex")
            }) && calls.is_empty()
            {
                continue;
            }
            if owner.is_none() {
                program
                    .canonical_core_expectation(item, section)
                    .expect("row index body must have parser authority")
                    .validate()
                    .expect(
                        "canonical Core section authority invariant failed before construction",
                    );
            }
            if let Some(owner) = semantic_owner {
                reachable_sections.insert(owner);
            }
            let validated_statements = resolver.retained_body(section);
            let ownership = std::cell::OnceCell::new();
            for (index, op, name, call, args) in calls {
                let node = call.node_id.as_str();
                let span = &call.range.start;
                // This occurrence belongs to the recognized call even if the
                // call must refuse its index operand, shape, or type.
                if op != resolve::TextRowIndexOp::New
                    && let Some(root) = args.first().and_then(list_replace_place_root)
                {
                    allowed_nodes.insert(root.node_id.as_str().to_string());
                }
                let decision = (|| {
                    let Some(owner) = &owner else {
                        if let Some(typed) = types.get(node)
                            && let Some(diagnostic) = &typed.diagnostic
                        {
                            return Err(Box::new(diagnostic.clone()));
                        }
                        return Err(index_refusal(
                            197,
                            span,
                            node,
                            "row index operations require a task body",
                        ));
                    };
                    let unavailable = || {
                        index_refusal(
                            200,
                            span,
                            node,
                            "checked row index admission facts are unavailable",
                        )
                    };
                    let occurrence = resolver
                        .call_occurrences
                        .iter()
                        .find(|occurrence| {
                            Some(occurrence.owner_definition_id.as_str()) == semantic_owner
                                && occurrence.canonical_call_node_id() == node
                                && occurrence.exact_call_span == portable_span(span)
                                && occurrence
                                    .canonical_argument_node_ids()
                                    .iter()
                                    .map(String::as_str)
                                    .eq(args.iter().map(|arg| arg.node_id.as_str()))
                        })
                        .ok_or_else(unavailable)?;
                    if occurrence.target_definition_id != format!("builtin_{name}") {
                        if resolver.references.iter().any(|reference| {
                            reference.reference_kind == "callable_callee_ref"
                                && reference.canonical_node_id.as_deref()
                                    == Some(occurrence.canonical_callee_node_id())
                                && reference.resolved_definition_semantic_identity.as_deref()
                                    == Some(occurrence.target_definition_id.as_str())
                        }) {
                            return Ok(());
                        }
                        return Err(unavailable());
                    }
                    let typed = types.get(node);
                    if let Some(diagnostic) = typed.and_then(|typed| typed.diagnostic.as_ref()) {
                        return Err(Box::new(diagnostic.clone()));
                    }
                    let statement = &parsed[index];
                    if statement.core_status == "unsupported_v0"
                        || !matches!(
                            statement.core_kind,
                            "let_binding"
                                | "mutable_binding"
                                | "set_place"
                                | "return"
                                | "if_header"
                                | "for_each_header"
                        )
                    {
                        return Err(index_refusal(
                            197,
                            span,
                            node,
                            "row index operation requires a supported task expression",
                        ));
                    }
                    typed.ok_or_else(unavailable)?;
                    let body = body.ok_or_else(unavailable)?;
                    let reuse_move = |binding: &ResolveDefinitionSummary, moved: &Span| {
                        if !project_existing_moves {
                            return None;
                        }
                        let statements = validated_statements?;
                        let report = ownership.get_or_init(|| {
                            let calls: Vec<_> = resolver
                                .call_occurrences
                                .iter()
                                .filter(|call| {
                                    Some(call.owner_definition_id.as_str()) == semantic_owner
                                })
                                .cloned()
                                .collect();
                            check_item_body(program, item, false, &calls, statements)
                        });
                        let finding = report.statements.get(index)?;
                        let fact = finding.use_after_move.as_ref()?;
                        if fact.moved_root == binding.name
                            && fact.move_site == portable_span(moved)
                            && fact.resolver_call.as_ref().is_some_and(|call| {
                                call.resolver_occurrence_id() == occurrence.resolver_occurrence_id()
                            })
                        {
                            finding.diagnostic_occurrence.clone()
                        } else {
                            None
                        }
                    };
                    let operation =
                        body.check_index(index, op, call, args, &mut allowed_nodes, reuse_move)?;
                    if let IndexOperation::New(binding) = &operation {
                        opaque_bindings.insert(binding.definition.clone());
                    }
                    let span = &occurrence.exact_call_span;
                    admission.register_bindings(&operation);
                    admission.operations.insert(
                        (owner.clone(), span.file.clone(), span.line, span.column),
                        operation,
                    );
                    Ok(())
                })();
                if let Err(diagnostic) = decision {
                    admission.diagnostics.push(*diagnostic);
                }
                if let CanonicalExpressionKind::Call { callee, .. } = &call.kind {
                    allowed_nodes.insert(callee.node_id.as_str().to_string());
                }
            }
            for (statement, line) in parsed.iter().zip(
                section
                    .lines
                    .iter()
                    .filter(|line| is_meaningful_line_text(&line.text)),
            ) {
                if let ParsedBodyStatementKind::Binding { value, .. } = &statement.kind
                    && row_index_declared_type(&line.text)
                    && !value.as_ref().is_some_and(|value| {
                        matches!(&value.canonical.kind, CanonicalExpressionKind::Call { callee, .. }
                            if matches!(&callee.kind, CanonicalExpressionKind::Identifier(name)
                                if name == "text_row_index_new"))
                    })
                {
                    admission.diagnostics.push(*index_refusal(
                        197,
                        &statement.span,
                        statement.source_node_id.as_str(),
                        "TextRowIndex requires a direct owned constructor initializer",
                    ));
                }
            }
        }
    }
    for reference in &resolver.references {
        let Some(node) = &reference.canonical_node_id else {
            continue;
        };
        if allowed_nodes.contains(node) {
            continue;
        }
        let opaque = reference
            .resolved_definition_id
            .as_ref()
            .is_some_and(|identity| opaque_bindings.contains(identity));
        let builtin_value = reference.resolution_status == "builtin_reference_v0"
            && resolve::TextRowIndexOp::from_name(&reference.name).is_some()
            && reference.reference_kind != "callee_ref";
        if (opaque || builtin_value)
            && (reachable.is_none()
                || index_reference_in_scope(resolver, &reference.scope_id, &reachable_sections))
            && refused_nodes.insert(node)
        {
            admission.diagnostics.push(*index_refusal(
                197,
                &reference.source_span,
                node,
                "opaque row index values cannot be copied, stored, reassigned or passed as values",
            ));
        }
    }
    admission.diagnostics.sort_by_key(|occurrence| {
        let span = occurrence
            .diagnostic()
            .span
            .as_ref()
            .expect("index refusals carry a span");
        (
            occurrence.diagnostic().code == DiagnosticCode::TEXT_ROW_INDEX_ADMISSION_REFUSED,
            span.file.replace('\\', "/"),
            span.line,
            span.column,
        )
    });
    admission
}

fn index_reference_in_scope<'a>(
    resolver: &'a CallableResolverSummaries<'_>,
    mut scope_id: &'a str,
    reachable: &BTreeSet<&str>,
) -> bool {
    while let Some(scope) = resolver.scopes.iter().find(|scope| scope.id == scope_id) {
        if reachable.contains(scope.owner_semantic_identity.as_str()) {
            return true;
        }
        let Some(parent) = scope.parent_scope_id.as_deref() else {
            break;
        };
        scope_id = parent;
    }
    false
}

pub(crate) fn task_has_index_signature(task: &Task) -> bool {
    task.params.iter().any(|param| has_index_type(&param.ty))
        || task.result.as_deref().is_some_and(has_index_type)
}

pub(crate) struct IndexOwnershipSource<'program> {
    resolver: CallableResolverSummaries<'program>,
    parsed: Vec<(&'program Section, Vec<ParsedBodyStatement>)>,
    returned_views: BTreeMap<String, Option<usize>>,
}

pub(crate) struct IndexOwnershipContext<'a> {
    resolver: &'a CallableResolverSummaries<'a>,
    bodies: BTreeMap<usize, ListReplaceBody<'a>>,
}

impl IndexOwnershipSource<'_> {
    pub(crate) fn prepare(&self) -> IndexOwnershipContext<'_> {
        IndexOwnershipContext {
            resolver: &self.resolver,
            bodies: self
                .parsed
                .iter()
                .filter_map(|(section, parsed)| {
                    let statements = self.resolver.retained_body(section)?;
                    Some((
                        std::ptr::from_ref(*section) as usize,
                        ListReplaceBody::new(
                            parsed,
                            statements,
                            &self.resolver,
                            &self.returned_views,
                        ),
                    ))
                })
                .collect(),
        }
    }
}

impl IndexOwnershipContext<'_> {
    fn body(&self, section: &Section) -> Option<&ListReplaceBody<'_>> {
        self.bodies.get(&(std::ptr::from_ref(section) as usize))
    }
}

pub(crate) fn text_row_index_source(program: &Program) -> Option<IndexOwnershipSource<'_>> {
    if !text_row_index_maybe_used(program) {
        return None;
    }
    fn collect<'a>(items: &'a [Item], sections: &mut Vec<&'a Section>) {
        for item in items {
            match item {
                Item::App(app) => collect(&app.items, sections),
                Item::Task(task) => {
                    if let Some(section) = task.section("does")
                        && section.lines.iter().any(|line| {
                            line.text.contains("text_row_index_")
                                || line.text.contains("TextRowIndex")
                                || line.text.contains("list_replace")
                        })
                    {
                        sections.push(section);
                    }
                }
                _ => {}
            }
        }
    }
    let mut sections = Vec::new();
    for file in &program.files {
        collect(&file.items, &mut sections);
    }
    let resolver = resolve::resolve_callable_summaries_retaining(program, &sections);
    let returned_views = returned_view_parameters(program, &resolver);
    let parsed = sections
        .into_iter()
        .map(|section| {
            (
                section,
                section.body_syntax.iter().flatten().cloned().collect(),
            )
        })
        .collect();
    Some(IndexOwnershipSource {
        resolver,
        parsed,
        returned_views,
    })
}

impl TextRowIndexAdmission {
    fn register_bindings(&mut self, operation: &IndexOperation) {
        let mut register = |binding: &IndexBinding| {
            self.bindings.insert(
                (
                    binding.span.file.clone(),
                    binding.span.line,
                    binding.name.clone(),
                ),
                binding.definition.clone(),
            );
        };
        match operation {
            IndexOperation::New(index) => register(index),
            IndexOperation::Insert(index, key, position) => {
                register(index);
                for operand in [key, position] {
                    if let IndexOperand::Binding(binding) = operand {
                        register(binding);
                    }
                }
            }
            IndexOperation::Lookup(index, key, output) => {
                register(index);
                register(output);
                if let IndexOperand::Binding(binding) = key {
                    register(binding);
                }
            }
        }
    }
}

fn index_refusal(cause: u16, span: &Span, node: &str, message: &str) -> Box<DiagnosticOccurrence> {
    Box::new(
        DiagnosticOccurrence::registered_cause(
            crate::diagnostic_catalog::DiagnosticCauseKey::producer_owned(cause),
            Diagnostic::error(
                DiagnosticCode::TEXT_ROW_INDEX_ADMISSION_REFUSED,
                message,
                Some(span.clone()),
            ),
            format!("text-row-index:{node}"),
            vec![format!("index_use={node}")],
        )
        .expect("row index admission refusal must use a registered ownership cause"),
    )
}

fn index_conflict(
    span: &Span,
    node: &str,
    message: &str,
    related: &Span,
) -> Box<DiagnosticOccurrence> {
    Box::new(
        DiagnosticOccurrence::registered_cause(
            crate::diagnostic_catalog::DiagnosticCauseKey::producer_owned(199),
            Diagnostic::error(
                DiagnosticCode::TEXT_ROW_INDEX_ADMISSION_REFUSED,
                message,
                Some(span.clone()),
            )
            .with_related_span("view or alias acquired here", related.clone()),
            format!("text-row-index:{node}"),
            vec![format!("index_use={node}")],
        )
        .expect("row index overlap refusal must use its registered cause"),
    )
}

#[derive(Default)]
pub(crate) struct ListReplaceAdmission {
    pub(crate) diagnostics: Vec<Diagnostic>,
    sites: Vec<ListReplaceSite>,
    borrow_sources: Vec<(Span, String)>,
    iteration_sources: Vec<(Span, String)>,
}

impl ListReplaceAdmission {
    pub(crate) fn borrow_source(&self, span: &Span) -> Option<&str> {
        self.borrow_sources
            .iter()
            .find(|(origin, _)| portable_span(origin) == portable_span(span))
            .map(|(_, root)| root.as_str())
    }

    pub(crate) fn iteration_source(&self, span: &Span) -> Option<&str> {
        self.iteration_sources
            .iter()
            .find(|(origin, _)| portable_span(origin) == portable_span(span))
            .map(|(_, root)| root.as_str())
    }
    pub(crate) fn has_sites(&self) -> bool {
        !self.sites.is_empty()
    }

    pub(crate) fn untyped_site(
        &self,
        types: &[crate::full_type_check::ListReplaceType],
    ) -> Option<&Span> {
        self.sites.iter().find_map(|site| {
            (!types.iter().any(|typed| {
                portable_span(&site.span) == portable_span(&typed.span)
                    && site.rows == typed.rows
                    && site.incoming == typed.incoming
            }))
            .then_some(&site.span)
        })
    }

    pub(crate) fn expired_borrows(
        &self,
        typed: &crate::full_type_check::ListReplaceType,
    ) -> Option<&[Span]> {
        self.sites
            .iter()
            .find(|site| {
                portable_span(&site.span) == portable_span(&typed.span)
                    && site.rows == typed.rows
                    && site.incoming == typed.incoming
            })
            .map(|site| site.expired_borrows.as_slice())
    }

    pub(crate) fn binding_sites<'a>(
        &'a self,
        typed: &'a crate::full_type_check::ListReplaceType,
    ) -> Option<[(&'a Span, &'a str); 2]> {
        self.sites
            .iter()
            .find(|site| {
                portable_span(&site.span) == portable_span(&typed.span)
                    && site.rows == typed.rows
                    && site.incoming == typed.incoming
            })
            .map(|site| {
                [
                    (&site.rows_definition, site.rows.as_str()),
                    (&site.incoming_definition, site.incoming.as_str()),
                ]
            })
    }

    pub(crate) fn invalid_literal(
        &self,
        types: &[crate::full_type_check::ListReplaceType],
    ) -> Option<Diagnostic> {
        use crate::full_type_check::ListReplaceElement;
        for typed in types {
            let Some(site) = self.sites.iter().find(|site| {
                portable_span(&site.span) == portable_span(&typed.span)
                    && site.rows == typed.rows
                    && site.incoming == typed.incoming
            }) else {
                continue;
            };
            let rows_type = ListReplaceElement::List(Box::new(typed.element.clone()));
            for (name, sources, expected) in [
                (&site.rows, &site.rows_sources, &rows_type),
                (&site.incoming, &site.incoming_sources, &typed.element),
            ] {
                if let Some(span) = sources
                    .iter()
                    .find_map(|value| expected.invalid_literal(value))
                {
                    return Some(Diagnostic::error(
                        DiagnosticCode::INVALID_CALL_ARGUMENT_TYPE,
                        format!(
                            "the literal for list_replace binding `{name}` does not match its checked type"
                        ),
                        Some(span.clone()),
                    ));
                }
            }
        }
        None
    }
}

struct ListReplaceSite {
    span: Span,
    rows: String,
    incoming: String,
    rows_definition: Span,
    incoming_definition: Span,
    rows_sources: Vec<CanonicalExpression>,
    incoming_sources: Vec<CanonicalExpression>,
    expired_borrows: Vec<Span>,
}

pub(crate) fn list_replace_admission(
    program: &Program,
    shared: Option<&IndexOwnershipContext<'_>>,
) -> ListReplaceAdmission {
    fn collect<'a>(items: &'a [Item], bodies: &mut Vec<(&'a Item, &'a Section)>) {
        for item in items {
            if let Item::App(app) = item {
                collect(&app.items, bodies);
            }
            if let Some(body) = item_sections(item)
                .iter()
                .find(|section| section.name == "does")
                && body
                    .lines
                    .iter()
                    .any(|line| line.text.contains("list_replace"))
            {
                bodies.push((item, body));
            }
        }
    }
    let mut bodies = Vec::new();
    for file in &program.files {
        collect(&file.items, &mut bodies);
    }
    let mut admission = ListReplaceAdmission::default();
    if bodies.is_empty() {
        return admission;
    }
    let task_sections: Vec<_> = bodies
        .iter()
        .filter(|(item, _)| matches!(item, Item::Task(_)))
        .map(|(_, section)| *section)
        .collect();
    let local;
    let resolver = if let Some(shared) = shared {
        shared.resolver
    } else {
        local = resolve::resolve_callable_summaries_retaining(program, &task_sections);
        &local
    };
    let returned_views = std::cell::OnceCell::new();
    for (item, section) in bodies {
        let cached = shared.and_then(|shared| shared.body(section));
        let local;
        let parsed = if let Some(body) = cached {
            body.parsed
        } else {
            local = section
                .body_syntax
                .iter()
                .flatten()
                .cloned()
                .collect::<Vec<_>>();
            &local
        };
        let calls: Vec<_> = resolve::list_replace_calls(parsed).collect();
        if calls.is_empty() {
            continue;
        }
        if !matches!(item, Item::Task(_)) {
            // A call outside a task always refuses. Authenticate the originating
            // section before reporting it, without building ownership flow facts.
            program
                .canonical_core_expectation(item, section)
                .expect("live list replacement body must have parser authority")
                .validate()
                .expect("canonical Core section authority invariant failed before construction");
            admission
                .diagnostics
                .extend(calls.into_iter().map(|(_, call, arguments)| {
                    if arguments.len() == 3 {
                        Diagnostic::error(
                            DiagnosticCode::UNSUPPORTED_WRITABLE_ALIAS,
                            "list_replace requires an owning task body",
                            Some(call.range.start.clone()),
                        )
                    } else {
                        list_replace_arity_error(call)
                    }
                }));
            continue;
        }
        let statements = resolver
            .retained_body(section)
            .expect("live list replacement task must have a validated resolver body");
        let local_facts;
        let facts = if let Some(body) = cached {
            body
        } else {
            local_facts = ListReplaceBody::new(
                parsed,
                statements,
                resolver,
                returned_views.get_or_init(|| returned_view_parameters(program, resolver)),
            );
            &local_facts
        };
        admission.borrow_sources.extend(
            facts
                .views
                .iter()
                .filter_map(|view| view.root.map(|root| (view.span.clone(), root.name.clone()))),
        );
        admission
            .iteration_sources
            .extend(facts.derived_iterations.iter().filter_map(|&(open, root)| {
                root.map(|root| (parsed[open].span.clone(), root.name.clone()))
            }));
        for (index, call, arguments) in calls {
            match facts.check(index, call, arguments) {
                Ok(site) => admission.sites.push(site),
                Err(diagnostic) => admission.diagnostics.push(diagnostic),
            }
        }
    }
    admission
}

fn returned_view_parameters(
    program: &Program,
    resolver: &CallableResolverSummaries<'_>,
) -> BTreeMap<String, Option<usize>> {
    fn collect(
        items: &[Item],
        resolver: &CallableResolverSummaries<'_>,
        views: &mut BTreeMap<String, Option<usize>>,
    ) {
        for item in items {
            match item {
                Item::App(app) => collect(&app.items, resolver, views),
                Item::Task(task) => {
                    if let Some(dependency) = task
                        .result
                        .as_deref()
                        .and_then(return_dependency::parse_return_dependency)
                    {
                        views.insert(
                            resolver.task_definition_id(task),
                            task.params
                                .iter()
                                .position(|param| param.name == dependency.source),
                        );
                    }
                }
                _ => {}
            }
        }
    }
    let mut views = BTreeMap::new();
    for file in &program.files {
        collect(&file.items, resolver, &mut views);
    }
    views
}

fn list_replace_arity_error(call: &CanonicalExpression) -> Diagnostic {
    Diagnostic::error(
        DiagnosticCode::INVALID_CALL_ARITY,
        "list_replace requires exactly three arguments",
        Some(call.range.start.clone()),
    )
}

struct ListReplaceView<'a> {
    root: Option<&'a ResolveDefinitionSummary>,
    binding: &'a ResolveDefinitionSummary,
    span: &'a Span,
    writable_alias: bool,
    aggregate: bool,
}

struct ListReplaceBody<'a> {
    parsed: &'a [ParsedBodyStatement],
    resolver: &'a CallableResolverSummaries<'a>,
    moves: Vec<(usize, &'a ResolveDefinitionSummary)>,
    loops: Vec<(usize, usize)>,
    flow: Vec<[Option<usize>; 2]>,
    views: Vec<ListReplaceView<'a>>,
    view_writes: Vec<(usize, &'a ResolveDefinitionSummary)>,
    escaping_sources: Vec<(usize, Option<&'a ResolveDefinitionSummary>)>,
    derived_iterations: Vec<(usize, Option<&'a ResolveDefinitionSummary>)>,
}

impl<'a> ListReplaceBody<'a> {
    fn check_index(
        &self,
        index: usize,
        op: resolve::TextRowIndexOp,
        call: &CanonicalExpression,
        args: &'a [CanonicalExpression],
        allowed_nodes: &mut BTreeSet<String>,
        reuse_move: impl Fn(&ResolveDefinitionSummary, &Span) -> Option<DiagnosticOccurrence>,
    ) -> Result<IndexOperation, Box<DiagnosticOccurrence>> {
        use resolve::TextRowIndexOp;
        let span = &call.range.start;
        let node = call.node_id.as_str();
        let refuse = |cause, message| index_refusal(cause, span, node, message);
        let unavailable = || refuse(200, "checked row index admission facts are unavailable");
        let local = |definition: &ResolveDefinitionSummary| {
            (definition.state_kind == "mutable_local"
                && definition.mutable
                && definition.status == "defined_v0")
                .then_some(())
                .ok_or_else(|| {
                    refuse(
                        198,
                        "operation requires an initialized, owned `change` local",
                    )
                })
        };
        if op == TextRowIndexOp::New {
            let ParsedBodyStatementKind::Binding {
                mutable: true,
                name: Some(name),
                value: Some(value),
            } = &self.parsed[index].kind
            else {
                return Err(refuse(
                    197,
                    "construct a row index as a direct `change` initializer",
                ));
            };
            if value.canonical.node_id != call.node_id {
                return Err(refuse(
                    197,
                    "construct a row index as a complete `change` initializer",
                ));
            }
            let definition = self
                .resolver
                .definitions
                .iter()
                .find(|definition| {
                    definition.source_span == portable_span(&name.span)
                        && definition.name == name.name
                })
                .ok_or_else(unavailable)?;
            local(definition)?;
            return Ok(IndexOperation::New(IndexBinding::from(definition)));
        }
        let [first, key, position] = args else {
            return Err(unavailable());
        };
        let permitted = |argument: &'a CanonicalExpression, expected| {
            if let CanonicalExpressionKind::Permission { permission, value } = &argument.kind
                && *permission == expected
                && matches!(&value.kind, CanonicalExpressionKind::Identifier(_))
            {
                return Ok(value.as_ref());
            }
            Err(refuse(
                198,
                "use a direct binding with the required row index operand permission",
            ))
        };
        let first = permitted(
            first,
            if op == TextRowIndexOp::Insert {
                ParamPermission::Change
            } else {
                ParamPermission::Borrow
            },
        )?;
        let definition = |arg: &CanonicalExpression| {
            let binding = resolve::list_replace_resolved_definition(self.resolver, arg)
                .ok_or_else(unavailable)?;
            if let Some(moved) = self.possible_move(binding, index) {
                return Err(reuse_move(binding, moved).map(Box::new).unwrap_or_else(|| {
                    refuse(198, "row index operand must be available at the call")
                }));
            }
            if binding.state_kind == "writable_field_alias" {
                return Err(index_conflict(
                    &arg.range.start,
                    node,
                    "row index operand overlaps an alias",
                    &binding.source_span,
                ));
            }
            if let Some(view) = self
                .views
                .iter()
                .find(|view| view.binding.semantic_identity == binding.semantic_identity)
            {
                return Err(index_conflict(
                    &arg.range.start,
                    node,
                    "row index requires a value binding without a borrowed view",
                    view.span,
                ));
            }
            Ok(binding)
        };
        let index_binding = definition(first)?;
        local(index_binding)?;
        let initialized = |binding| {
            self.binding_initializer(binding).ok_or_else(|| {
                refuse(
                    198,
                    "use an initialized local for a row index write or borrow",
                )
            })
        };
        if !matches!(&initialized(index_binding)?.kind,
            CanonicalExpressionKind::Call { callee, .. }
                if matches!(&callee.kind, CanonicalExpressionKind::Identifier(name)
                    if name == "text_row_index_new"))
        {
            return Err(refuse(
                198,
                "use the local that owns the row index constructor result",
            ));
        }
        allowed_nodes.insert(first.node_id.as_str().to_string());
        let read_operand = |arg: &CanonicalExpression| match &arg.kind {
            CanonicalExpressionKind::Identifier(_) => {
                definition(arg).map(|binding| IndexOperand::Binding(IndexBinding::from(binding)))
            }
            CanonicalExpressionKind::TextLiteral(value) => Ok(IndexOperand::Text(value.clone())),
            CanonicalExpressionKind::UIntLiteral(value) => i64::try_from(*value)
                .map(IndexOperand::UInt)
                .map_err(|_| refuse(198, "row position exceeds the supported UInt range")),
            CanonicalExpressionKind::IntLiteral(value) if *value >= 0 => {
                Ok(IndexOperand::UInt(*value))
            }
            _ => Err(refuse(
                198,
                "read a direct checked binding or a literal at a row index call",
            )),
        };
        let key = read_operand(key)?;
        if op == TextRowIndexOp::Insert {
            return Ok(IndexOperation::Insert(
                IndexBinding::from(index_binding),
                key,
                read_operand(position)?,
            ));
        }
        let output = definition(permitted(position, ParamPermission::Change)?)?;
        local(output)?;
        initialized(output)?;
        if output.id == index_binding.id
            || matches!(&key, IndexOperand::Binding(binding) if binding.definition == output.id)
            || self.view_writes.iter().any(|&(source, target)| {
                target.semantic_identity == output.semantic_identity
                    && self.may_precede(source, index, output)
            })
        {
            return Err(refuse(
                199,
                "row index output overlaps another operand or assigned view",
            ));
        }
        if let Some(view) = self.views.iter().find(|view| {
            view.root.is_some_and(|root| {
                self.borrow_root(root).semantic_identity == output.semantic_identity
            }) && view.span.line < span.line
                && (view.aggregate || self.view_remains_live(view, index))
        }) {
            return Err(index_conflict(
                span,
                node,
                "row index output overlaps a live view",
                view.span,
            ));
        }
        Ok(IndexOperation::Lookup(
            IndexBinding::from(index_binding),
            key,
            IndexBinding::from(output),
        ))
    }

    fn new(
        parsed: &'a [ParsedBodyStatement],
        statements: &[BodyStatement],
        resolver: &'a CallableResolverSummaries<'a>,
        returned_views: &BTreeMap<String, Option<usize>>,
    ) -> Self {
        let loops: Vec<_> = statements
            .iter()
            .enumerate()
            .filter_map(|(index, statement)| {
                if matches!(
                    statement.kind,
                    "for_each_header" | "for_index_header" | "while_header" | "loop_header"
                ) {
                    return matching_statement_close(statements, index).map(|close| (index, close));
                }
                None
            })
            .collect();
        let mut flow: Vec<_> = statements
            .iter()
            .enumerate()
            .map(|(index, statement)| {
                if matches!(statement.kind, "return" | "fail") {
                    [None, None]
                } else {
                    [Some(index + 1), None]
                }
            })
            .collect();
        for (index, statement) in statements.iter().enumerate() {
            if statement.kind == "if_header"
                && let Some(close) = matching_statement_close(statements, index)
            {
                flow[index] = match header_body(&statement.text, "if") {
                    Some("false") => [Some(close + 1), None],
                    Some("true") => [Some(index + 1), None],
                    _ => [Some(index + 1), Some(close + 1)],
                };
            }
        }
        for &(open, close) in &loops {
            if statements[open].kind != "loop_header" {
                flow[open][1] = Some(close + 1);
            }
            flow[close] = [Some(open), None];
        }
        let views = parsed
            .iter()
            .filter_map(|statement| {
                let ParsedBodyStatementKind::Binding {
                    name: Some(name),
                    value: Some(value),
                    ..
                } = &statement.kind
                else {
                    return None;
                };
                let (source, writable_alias) =
                    list_replace_view_source(&value.canonical, resolver, returned_views)?;
                let root = source
                    .and_then(list_replace_place_root)
                    .and_then(|root| resolve::list_replace_resolved_definition(resolver, root));
                let binding = resolver
                    .definitions
                    .iter()
                    .find(|definition| definition.source_span == portable_span(&name.span))?;
                Some(ListReplaceView {
                    root,
                    binding,
                    span: &statement.span,
                    writable_alias,
                    aggregate: list_replace_aggregate(&value.canonical),
                })
            })
            .collect();
        let view_writes = parsed
            .iter()
            .enumerate()
            .filter_map(|(index, statement)| {
                let (target, value) = resolve::list_replace_assignment(statement)?;
                list_replace_view_source(value, resolver, returned_views)?;
                let target = list_replace_place_root(target)?;
                Some((
                    index,
                    resolve::list_replace_resolved_definition(resolver, target)?,
                ))
            })
            .collect();
        let stores = parsed.iter().enumerate().filter_map(|(index, statement)| {
            resolve::list_replace_assignment(statement).map(|(_, value)| (index, value))
        });
        let escaping_sources = stores
            .chain(resolve::list_replace_append_items(parsed))
            .filter_map(|(index, value)| {
                let (source, _) = list_replace_view_source(value, resolver, returned_views)?;
                let origin = source
                    .and_then(list_replace_place_root)
                    .and_then(|root| resolve::list_replace_resolved_definition(resolver, root));
                Some((index, origin))
            })
            .collect();
        let derived_iterations = loops
            .iter()
            .filter_map(|&(open, _)| {
                let collection = resolve::list_replace_iteration_collection(&parsed[open])?;
                let (source, _) = list_replace_view_source(collection, resolver, returned_views)?;
                let origin = source
                    .and_then(list_replace_place_root)
                    .and_then(|root| resolve::list_replace_resolved_definition(resolver, root));
                Some((open, origin))
            })
            .collect();
        let moves = resolve::list_replace_consumed_places(parsed)
            .filter_map(|(index, place)| {
                let root = list_replace_place_root(place)?;
                Some((
                    index,
                    resolve::list_replace_resolved_definition(resolver, root)?,
                ))
            })
            .collect();
        Self {
            parsed,
            resolver,
            moves,
            loops,
            flow,
            views,
            view_writes,
            escaping_sources,
            derived_iterations,
        }
    }

    fn check<'call>(
        &self,
        index: usize,
        call: &CanonicalExpression,
        arguments: &'call [CanonicalExpression],
    ) -> Result<ListReplaceSite, Diagnostic> {
        let reason =
            |code, message| Diagnostic::error(code, message, Some(call.range.start.clone()));
        let unsupported = |message| reason(DiagnosticCode::UNSUPPORTED_WRITABLE_ALIAS, message);
        let [rows, offset, incoming] = arguments else {
            return Err(list_replace_arity_error(call));
        };
        let resolve_operand = |argument: &'call CanonicalExpression| {
            let operand = resolve::list_replace_operand(argument).ok_or_else(|| {
                unsupported("list_replace requires direct `change` bindings".into())
            })?;
            let CanonicalExpressionKind::Identifier(name) = &operand.kind else {
                unreachable!()
            };
            let definition = resolve::list_replace_resolved_definition(self.resolver, operand)
                .ok_or_else(|| {
                    unsupported(format!(
                        "cannot establish ownership of `{name}` for list_replace"
                    ))
                })?;
            Ok::<_, Diagnostic>((name.as_str(), definition))
        };
        let (rows_name, rows) = resolve_operand(rows)?;
        self.check_binding(rows, true, &unsupported, &reason)?;
        let (incoming_name, incoming) = resolve_operand(incoming)?;
        self.check_binding(incoming, false, &unsupported, &reason)?;
        if rows.semantic_identity == incoming.semantic_identity {
            return Err(unsupported(
                "list_replace requires two distinct owned bindings".into(),
            ));
        }
        let mut expired_borrows = Vec::new();
        for binding in [rows, incoming] {
            if self.view_writes.iter().any(|&(source, target)| {
                target.semantic_identity == binding.semantic_identity
                    && self.may_precede(source, index, binding)
            }) {
                return Err(unsupported(format!(
                    "list_replace cannot establish owned value `{}` after a view assignment",
                    binding.name
                )));
            }
            if self.escaping_sources.iter().any(|&(site, source)| {
                source.is_none_or(|root| {
                    self.borrow_root(root).semantic_identity == binding.semantic_identity
                }) && self.may_precede(site, index, binding)
            }) {
                return Err(unsupported(format!(
                    "list_replace cannot establish exclusivity for `{}` after assigning a view of it",
                    binding.name
                )));
            }
            if let Some(move_span) = self.possible_move(binding, index) {
                return Err(reason(
                    DiagnosticCode::USE_AFTER_MOVE,
                    format!("list_replace uses `{}` after a move", binding.name),
                )
                .with_related_span("move may occur here", move_span.clone()));
            }
            for &(open, close) in &self.loops {
                if open < index
                    && index < close
                    && self.parsed[open].core_kind == "for_each_header"
                    && self.iterates_binding(open, binding)
                {
                    return Err(reason(
                        DiagnosticCode::ITERATION_MUTATION_CONFLICT,
                        format!(
                            "list_replace cannot change `{}` during its active iteration",
                            binding.name
                        ),
                    )
                    .with_related_span("iteration starts here", self.parsed[open].span.clone()));
                }
            }
            for view in self.views.iter().filter(|view| {
                view.root.is_none_or(|root| {
                    self.borrow_root(root).semantic_identity == binding.semantic_identity
                }) && view.span.line < self.parsed[index].span.line
            }) {
                if view.aggregate || self.view_remains_live(view, index) {
                    let code = if view.aggregate {
                        DiagnosticCode::UNSUPPORTED_WRITABLE_ALIAS
                    } else if view.writable_alias {
                        DiagnosticCode::WRITABLE_ALIAS_OVERLAP
                    } else {
                        DiagnosticCode::STALE_FIELD_VIEW
                    };
                    return Err(reason(
                        code,
                        format!(
                            "list_replace would invalidate live view or alias `{}` of `{}`",
                            view.binding.name, binding.name
                        ),
                    )
                    .with_related_span("view or alias acquired here", view.span.clone()));
                }
                expired_borrows.push(view.span.clone());
            }
        }
        if matches!(offset.kind, CanonicalExpressionKind::Identifier(_)) {
            let definition = resolve::list_replace_resolved_definition(self.resolver, offset)
                .ok_or_else(|| {
                    unsupported(
                        "cannot establish the resolved UInt index binding for list_replace".into(),
                    )
                })?;
            if definition.state_kind == "writable_field_alias" {
                return Err(unsupported(
                    "list_replace requires a checked UInt value binding as its index".into(),
                ));
            }
            if let Some(move_span) = self.possible_move(definition, index) {
                return Err(reason(
                    DiagnosticCode::USE_AFTER_MOVE,
                    format!(
                        "list_replace reads index `{}` after a move",
                        definition.name
                    ),
                )
                .with_related_span("move may occur here", move_span.clone()));
            }
        }
        Ok(ListReplaceSite {
            span: call.range.start.clone(),
            rows: rows_name.to_string(),
            incoming: incoming_name.to_string(),
            rows_definition: rows.source_span.clone(),
            incoming_definition: incoming.source_span.clone(),
            rows_sources: self.binding_sources(rows),
            incoming_sources: self.binding_sources(incoming),
            expired_borrows,
        })
    }

    fn check_binding(
        &self,
        binding: &ResolveDefinitionSummary,
        is_rows: bool,
        unsupported: &impl Fn(String) -> Diagnostic,
        reason: &impl Fn(DiagnosticCode, String) -> Diagnostic,
    ) -> Result<(), Diagnostic> {
        if binding.state_kind == "borrow_parameter" {
            return Err(reason(
                DiagnosticCode::BORROW_PARAMETER_MUTATION,
                format!(
                    "list_replace cannot change borrowed parameter `{}`",
                    binding.name
                ),
            ));
        }
        if !binding.mutable {
            return Err(reason(
                DiagnosticCode::SET_TARGET_IMMUTABLE,
                format!(
                    "list_replace cannot change immutable binding `{}`",
                    binding.name
                ),
            ));
        }
        if is_rows && binding.state_kind == "consume_parameter" {
            return Ok(());
        }
        if binding.state_kind == "mutable_local"
            && binding.status == "defined_v0"
            && self.binding_initializer(binding).is_some()
            && !self
                .views
                .iter()
                .any(|view| view.binding.semantic_identity == binding.semantic_identity)
        {
            return Ok(());
        }
        Err(unsupported(format!(
            "list_replace requires `{}` to be an initialized, owned `change` local",
            binding.name
        )))
    }

    fn binding_initializer(
        &self,
        definition: &ResolveDefinitionSummary,
    ) -> Option<&CanonicalExpression> {
        self.parsed
            .iter()
            .find_map(|statement| match &statement.kind {
                ParsedBodyStatementKind::Binding {
                    name: Some(name),
                    value: Some(value),
                    ..
                } if portable_span(&name.span) == definition.source_span => Some(&value.canonical),
                _ => None,
            })
    }

    fn binding_sources(&self, definition: &ResolveDefinitionSummary) -> Vec<CanonicalExpression> {
        self.binding_initializer(definition)
            .into_iter()
            .chain(self.parsed.iter().filter_map(|statement| {
                let (target, value) = resolve::list_replace_assignment(statement)?;
                if !matches!(target.kind, CanonicalExpressionKind::Identifier(_)) {
                    return None;
                }
                let target = resolve::list_replace_resolved_definition(self.resolver, target)?;
                (target.semantic_identity == definition.semantic_identity).then_some(value)
            }))
            .cloned()
            .collect()
    }

    fn iterates_binding(&self, open: usize, binding: &ResolveDefinitionSummary) -> bool {
        if let Some((_, derived)) = self
            .derived_iterations
            .iter()
            .find(|(index, _)| *index == open)
        {
            return derived.is_none_or(|root| {
                self.borrow_root(root).semantic_identity == binding.semantic_identity
            });
        }
        resolve::list_replace_iteration_collection(&self.parsed[open])
            .and_then(list_replace_place_root)
            .and_then(|root| resolve::list_replace_resolved_definition(self.resolver, root))
            .is_some_and(|root| {
                self.borrow_root(root).semantic_identity == binding.semantic_identity
            })
    }

    fn possible_move(&self, binding: &ResolveDefinitionSummary, index: usize) -> Option<&Span> {
        self.moves.iter().find_map(|&(moved, source)| {
            if self.may_precede(moved, index, binding)
                && source.semantic_identity == binding.semantic_identity
            {
                return self.parsed.get(moved).map(|statement| &statement.span);
            }
            None
        })
    }

    fn may_precede(
        &self,
        earlier: usize,
        index: usize,
        binding: &ResolveDefinitionSummary,
    ) -> bool {
        let redeclaration = self.parsed.iter().position(|statement| {
            matches!(&statement.kind, ParsedBodyStatementKind::Binding { name: Some(name), .. }
                if portable_span(&name.span) == binding.source_span)
        });
        self.reaches(0, earlier, None) && self.reaches(earlier, index, redeclaration)
    }

    fn reaches(&self, start: usize, target: usize, reset: Option<usize>) -> bool {
        let mut pending = vec![start];
        let mut seen = vec![false; self.flow.len()];
        while let Some(index) = pending.pop() {
            if index >= seen.len() || Some(index) == reset || seen[index] {
                continue;
            }
            if index == target {
                return true;
            }
            seen[index] = true;
            pending.extend(self.flow[index].into_iter().flatten());
        }
        false
    }

    fn borrow_root(
        &self,
        mut definition: &'a ResolveDefinitionSummary,
    ) -> &'a ResolveDefinitionSummary {
        while let Some(root) = self.views.iter().find_map(|view| {
            let root = view.root?;
            (view.binding.semantic_identity == definition.semantic_identity
                && root.source_span.line < definition.source_span.line)
                .then_some(root)
        }) {
            definition = root;
        }
        definition
    }

    fn view_remains_live(&self, view: &ListReplaceView<'_>, index: usize) -> bool {
        let acquired = self
            .parsed
            .iter()
            .position(|statement| statement.span == *view.span);
        self.resolver.references.iter().any(|reference| {
            if reference.resolved_definition_semantic_identity.as_deref()
                != Some(&view.binding.semantic_identity)
            {
                return false;
            }
            self.parsed
                .iter()
                .position(|statement| statement.span.line == reference.source_span.line)
                .is_some_and(|used| self.reaches(index, used, acquired))
        })
    }
}

fn list_replace_aggregate(expression: &CanonicalExpression) -> bool {
    match &expression.kind {
        CanonicalExpressionKind::Group(inner)
        | CanonicalExpressionKind::Try { value: inner, .. } => list_replace_aggregate(inner),
        CanonicalExpressionKind::ListLiteral(_) | CanonicalExpressionKind::RecordLiteral { .. } => {
            true
        }
        _ => false,
    }
}

fn list_replace_view_source<'a>(
    expression: &'a CanonicalExpression,
    resolver: &CallableResolverSummaries<'_>,
    returned_views: &BTreeMap<String, Option<usize>>,
) -> Option<(Option<&'a CanonicalExpression>, bool)> {
    match &expression.kind {
        CanonicalExpressionKind::Permission { permission, value } => {
            let derived = list_replace_view_source(value, resolver, returned_views)
                .map_or(Some(value.as_ref()), |(source, _)| source);
            Some((derived, *permission == ParamPermission::Change))
        }
        CanonicalExpressionKind::Group(value) | CanonicalExpressionKind::Try { value, .. } => {
            list_replace_view_source(value, resolver, returned_views)
        }
        CanonicalExpressionKind::Call { callee, arguments } => {
            let index = if matches!(&callee.kind, CanonicalExpressionKind::Identifier(name) if return_dependency::is_closed_view_deriving_operation(name))
            {
                Some(0)
            } else {
                let target = resolve::list_replace_resolved_callee(resolver, callee)?;
                *returned_views.get(&target.id)?
            };
            let origin = index
                .and_then(|index| arguments.get(index))
                .and_then(|argument| {
                    list_replace_view_source(argument, resolver, returned_views)
                        .map_or(Some(argument), |(source, _)| source)
                });
            Some((origin, false))
        }
        CanonicalExpressionKind::ListLiteral(values) => {
            list_replace_aggregate_view(values.iter(), resolver, returned_views)
        }
        CanonicalExpressionKind::RecordLiteral { fields, .. } => list_replace_aggregate_view(
            fields.iter().map(|(_, value)| value),
            resolver,
            returned_views,
        ),
        _ => None,
    }
}

fn list_replace_aggregate_view<'a>(
    values: impl Iterator<Item = &'a CanonicalExpression>,
    resolver: &CallableResolverSummaries<'_>,
    returned_views: &BTreeMap<String, Option<usize>>,
) -> Option<(Option<&'a CanonicalExpression>, bool)> {
    let mut sources =
        values.filter_map(|value| list_replace_view_source(value, resolver, returned_views));
    let first = sources.next()?;
    Some(if sources.next().is_none() {
        first
    } else {
        (None, false)
    })
}

fn list_replace_place_root(expression: &CanonicalExpression) -> Option<&CanonicalExpression> {
    match &expression.kind {
        CanonicalExpressionKind::Identifier(_) => Some(expression),
        CanonicalExpressionKind::Field { base, .. }
        | CanonicalExpressionKind::ElementPlace { base, .. }
        | CanonicalExpressionKind::Group(base)
        | CanonicalExpressionKind::Permission { value: base, .. } => list_replace_place_root(base),
        _ => None,
    }
}

const NON_CLAIMS: &[&str] = &[
    "no executable semantics",
    "no Hum IR emission",
    "no backend lowering",
    "no proof artifact",
    "no memory-safety proof",
    "no complete ownership system",
    "no complete borrow checker",
    "no profile enforcement",
    "no allocation safety proof",
    "no optimization claim",
];

const AMBIENT_READ_ROOTS: &[&str] = &[
    "clock", "time", "random", "crypto", "file", "network", "socket", "env", "process", "os",
    "registry", "device", "sensor", "storage", "database", "http",
];

const SECURITY_SENSITIVE_ROOTS: &[&str] =
    &["random", "crypto", "password", "token", "network", "socket"];

const USE_AFTER_MOVE_CAUSE: crate::diagnostic_catalog::DiagnosticCauseKey =
    crate::diagnostic_catalog::DiagnosticCauseKey::producer_owned(110);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct OwnershipCheckSummary {
    pub schema: &'static str,
    pub status: &'static str,
    pub mode: &'static str,
    pub source_errors: usize,
    pub resolver_errors: usize,
    pub type_errors: usize,
    pub core_verify_errors: usize,
    pub full_type_check_errors: usize,
    pub effect_check_errors: usize,
    pub items: usize,
    pub ownership_items: usize,
    pub statements: usize,
    pub checked_statements: usize,
    pub accepted_statements: usize,
    pub rejected_statements: usize,
    pub unchecked_statements: usize,
    pub boundary_checks: usize,
    pub rejected_boundary_checks: usize,
    pub declared_uses: usize,
    pub declared_changes: usize,
    pub declared_failures: usize,
    pub declared_allocations: usize,
    pub declared_avoids: usize,
    pub declared_protects: usize,
    pub declared_trusts: usize,
    pub inferred_reads: usize,
    pub inferred_changes: usize,
    pub inferred_failures: usize,
    pub blocking_issues: usize,
    pub execution_ready: usize,
    pub ir_ready: usize,
}

struct OwnershipCheckReport {
    effect_check_summary: effect_check::EffectCheckSummary,
    items: Vec<OwnershipItem>,
    files: usize,
    item_count: usize,
    source_errors: usize,
    callable_blockers: usize,
    diagnostic_occurrences: DiagnosticOccurrenceSet,
}

pub(crate) struct OwnershipResourceReportAccess<'report> {
    report: &'report OwnershipCheckReport,
    effect: &'report effect_check::EffectOwnershipReportAccess<'report>,
}

pub(crate) struct VerifiedMinimalAddOwnership<'report>(
    effect_check::VerifiedMinimalAddEffect<'report>,
);

pub(crate) struct VerifiedIntegerSignOwnership<'report> {
    effect: effect_check::VerifiedIntegerSignEffect<'report>,
    _report: &'report OwnershipCheckReport,
}

pub(crate) struct VerifiedConstantTextOwnership<'report> {
    effect: effect_check::VerifiedConstantTextEffect<'report>,
    _report: &'report OwnershipCheckReport,
}

impl VerifiedMinimalAddOwnership<'_> {
    pub(crate) fn backend_identity(
        &self,
    ) -> crate::type_check::CanonicalMinimalAddBackendIdentity<'_> {
        self.0.backend_identity()
    }

    pub(crate) fn core_prerequisite_names(&self) -> impl Iterator<Item = &'static str> + '_ {
        self.0.core_prerequisite_names()
    }
}

struct OwnershipItem {
    id: String,
    semantic_identity: String,
    kind: &'static str,
    name: String,
    span: Span,
    status: &'static str,
    declarations: OwnershipDeclarations,
    statements: Vec<OwnershipStatement>,
    return_dependencies: Vec<OwnershipReturnDependency>,
    boundary_checks: Vec<OwnershipBoundaryCheck>,
}

#[derive(Default)]
struct OwnershipDeclarations {
    uses: Vec<DeclaredFact>,
    changes: Vec<DeclaredFact>,
    failures: Vec<DeclaredFact>,
    allocations: Vec<DeclaredFact>,
    avoids: Vec<DeclaredFact>,
    protects: Vec<DeclaredFact>,
    trusts: Vec<DeclaredFact>,
}

struct DeclaredFact {
    section: &'static str,
    text: String,
    resource: String,
    span: Span,
}

#[derive(Default)]
struct LocalOwnershipFacts {
    parameters: BTreeMap<String, ParamPermission>,
    immutable_locals: BTreeSet<String>,
    mutable_locals: BTreeSet<String>,
    writable_aliases: BTreeMap<String, AliasBinding>,
    duplicate_locals: BTreeSet<String>,
}

#[derive(Default)]
struct MoveTracker {
    moved: BTreeMap<String, MoveSite>,
}

#[derive(Clone)]
struct MoveSite {
    span: Span,
    kind: String,
}

#[derive(Clone)]
struct LinearResourceSite {
    span: Span,
    type_text: String,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum ViewKind {
    Field,
    Element,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum ViewInvalidationKind {
    FieldWrite,
    ListAppend,
}

#[derive(Clone)]
struct ViewInvalidation {
    span: Span,
    kind: ViewInvalidationKind,
}

#[derive(Clone)]
struct FieldViewSite {
    kind: ViewKind,
    source_place: String,
    bound_span: Span,
    invalidated_by: Option<ViewInvalidation>,
}

#[derive(Clone, Default)]
struct PathState {
    moved: BTreeMap<String, MoveSite>,
    linear_resources: BTreeMap<String, LinearResourceSite>,
    open_linear_roots: BTreeSet<String>,
    field_views: BTreeMap<String, FieldViewSite>,
    path: Vec<String>,
}

struct PathDiagnostic {
    index: usize,
    ownership_kind: &'static str,
    target: Option<String>,
    status: &'static str,
    reason: &'static str,
    diagnostic_cause_key: crate::diagnostic_catalog::DiagnosticCauseKey,
    help: String,
    resolver_call: Option<crate::resolve::ResolveCallOccurrenceSummary>,
    use_after_move: Option<UseAfterMoveFact>,
}

#[derive(Clone)]
struct UseAfterMoveFact {
    task_name: String,
    moved_root: String,
    move_site: Span,
    use_site: Span,
    path: Vec<String>,
    resolver_call: Option<crate::resolve::ResolveCallOccurrenceSummary>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct OwnershipRuntimeBlocker {
    task_identity: String,
    task_name: String,
    moved_root: String,
    move_site: Span,
    use_site: Span,
    path: Vec<String>,
    resolver_call_occurrence: Option<crate::resolve::ResolverCallOccurrenceId>,
    cause_key: crate::diagnostic_catalog::DiagnosticCauseKey,
    semantic_owner: &'static str,
    owning_stage: &'static str,
    origin_kind: &'static str,
    route_kind: &'static str,
    semantic_origin: String,
    relationship_route: Vec<String>,
    public_projection: Diagnostic,
    occurrence: DiagnosticOccurrence,
}

impl OwnershipRuntimeBlocker {
    fn from_statement(
        item: &OwnershipItem,
        statement: &OwnershipStatement,
    ) -> Result<Self, crate::diagnostic::DiagnosticInvariantError> {
        let fact = statement
            .use_after_move
            .as_ref()
            .ok_or(crate::diagnostic::DiagnosticInvariantError::ProjectionProvenanceMismatch)?;
        let occurrence = statement
            .diagnostic_occurrence
            .as_ref()
            .ok_or(crate::diagnostic::DiagnosticInvariantError::MissingPriorOccurrence)?;
        occurrence.validate()?;
        let cause_key = statement
            .diagnostic_cause_key
            .ok_or(crate::diagnostic::DiagnosticInvariantError::UnknownCause)?;
        if cause_key != USE_AFTER_MOVE_CAUSE {
            return Err(crate::diagnostic::DiagnosticInvariantError::CauseCodeMismatch);
        }
        let cause = ownership_cause_projection(cause_key);
        let resolver_call_occurrence = fact
            .resolver_call
            .as_ref()
            .map(|call| call.resolver_occurrence_id().clone());
        let blocker = Self {
            task_identity: item.semantic_identity.clone(),
            task_name: fact.task_name.clone(),
            moved_root: fact.moved_root.clone(),
            move_site: fact.move_site.clone(),
            use_site: fact.use_site.clone(),
            path: fact.path.clone(),
            resolver_call_occurrence,
            cause_key,
            semantic_owner: cause.semantic_owner,
            owning_stage: cause.owning_stage,
            origin_kind: cause.origin_kind,
            route_kind: cause.route_kind,
            semantic_origin: occurrence.semantic_origin().to_string(),
            relationship_route: occurrence.relationship_route().to_vec(),
            public_projection: occurrence.diagnostic().clone(),
            occurrence: occurrence.clone(),
        };
        blocker.validate()?;
        Ok(blocker)
    }

    pub(crate) fn validate(&self) -> Result<(), crate::diagnostic::DiagnosticInvariantError> {
        self.occurrence.validate()?;
        if self.cause_key != USE_AFTER_MOVE_CAUSE
            || self.occurrence.cause_key() != self.cause_key
            || self.occurrence.semantic_owner() != self.semantic_owner
            || self.occurrence.owning_stage() != self.owning_stage
            || self.occurrence.origin_kind() != self.origin_kind
            || self.occurrence.route_kind() != self.route_kind
            || self.occurrence.semantic_origin() != self.semantic_origin
            || self.occurrence.relationship_route() != self.relationship_route
            || self.occurrence.resolver_call_occurrence() != self.resolver_call_occurrence.as_ref()
            || self.occurrence.diagnostic() != &self.public_projection
            || self.task_name.is_empty()
            || self.moved_root.is_empty()
            || self.task_identity.is_empty()
            || self.use_site.line == 0
            || self.move_site.line == 0
        {
            return Err(crate::diagnostic::DiagnosticInvariantError::ProjectionProvenanceMismatch);
        }
        Ok(())
    }

    pub(crate) fn occurrence(&self) -> &DiagnosticOccurrence {
        &self.occurrence
    }

    #[cfg(test)]
    fn structured_fact(&self) -> (&str, &str, &str, &Span, &Span, &[String]) {
        (
            &self.task_identity,
            &self.task_name,
            &self.moved_root,
            &self.move_site,
            &self.use_site,
            &self.path,
        )
    }
}

struct OwnershipStatement {
    id: String,
    semantic_id: String,
    span: Span,
    statement_kind: &'static str,
    ownership_kind: &'static str,
    target: Option<String>,
    declaration: Option<String>,
    status: &'static str,
    reason: Option<&'static str>,
    diagnostic_code: Option<&'static str>,
    diagnostic_cause_key: Option<crate::diagnostic_catalog::DiagnosticCauseKey>,
    diagnostic_occurrence: Option<DiagnosticOccurrence>,
    use_after_move: Option<UseAfterMoveFact>,
    resolver_call: Option<crate::resolve::ResolveCallOccurrenceSummary>,
    help: Option<String>,
    alias: Option<String>,
    place: Option<String>,
    binding_span: Option<Span>,
    last_use_span: Option<Span>,
    conflict_place: Option<String>,
    conflict_span: Option<Span>,
}

struct OwnershipReturnDependency {
    id: String,
    semantic_id: String,
    span: Span,
    result_type: String,
    source: String,
    source_kind: &'static str,
    status: &'static str,
    reason: Option<&'static str>,
    diagnostic_code: Option<&'static str>,
    diagnostic_cause_key: Option<crate::diagnostic_catalog::DiagnosticCauseKey>,
    diagnostic_occurrence: Option<DiagnosticOccurrence>,
    help: Option<String>,
}

struct OwnershipBoundaryCheck {
    id: String,
    span: Span,
    check: &'static str,
    status: &'static str,
    reason: Option<&'static str>,
}

pub fn ownership_check_has_errors(program: &Program, diagnostics: &[Diagnostic]) -> bool {
    ownership_check_summary(program, diagnostics).blocking_issues > 0
}

pub fn ownership_check_summary(
    program: &Program,
    diagnostics: &[Diagnostic],
) -> OwnershipCheckSummary {
    let report = build_report(program, diagnostics);
    summary_from_report(&report)
}

fn summary_from_report(report: &OwnershipCheckReport) -> OwnershipCheckSummary {
    OwnershipCheckSummary {
        schema: OWNERSHIP_CHECK_SCHEMA,
        status: report.status(),
        mode: OWNERSHIP_CHECK_MODE,
        source_errors: report.source_errors,
        resolver_errors: report.effect_check_summary.resolver_errors,
        type_errors: report.effect_check_summary.type_errors,
        core_verify_errors: report.effect_check_summary.core_verify_errors,
        full_type_check_errors: report.effect_check_summary.full_type_check_errors,
        effect_check_errors: report.effect_check_errors(),
        items: report.item_count(),
        ownership_items: report.items.len(),
        statements: report.statement_count(),
        checked_statements: report.checked_statements(),
        accepted_statements: report.accepted_statements(),
        rejected_statements: report.rejected_statements(),
        unchecked_statements: report.unchecked_statements(),
        boundary_checks: report.boundary_checks(),
        rejected_boundary_checks: report.rejected_boundary_checks(),
        declared_uses: report.declared_uses(),
        declared_changes: report.declared_changes(),
        declared_failures: report.declared_failures(),
        declared_allocations: report.declared_allocations(),
        declared_avoids: report.declared_avoids(),
        declared_protects: report.declared_protects(),
        declared_trusts: report.declared_trusts(),
        inferred_reads: report.inferred_reads(),
        inferred_changes: report.inferred_changes(),
        inferred_failures: report.inferred_failures(),
        blocking_issues: report.blocking_issues(),
        execution_ready: 0,
        ir_ready: 0,
    }
}

pub fn ownership_check_text(program: &Program, diagnostics: &[Diagnostic]) -> String {
    let report = build_report(program, diagnostics);
    let mut out = String::new();
    out.push_str(&format!("Hum ownership check ({OWNERSHIP_CHECK_SCHEMA})\n"));
    out.push_str(&format!(
        "tool: hum {} {}\n",
        version::HUM_VERSION,
        version::HUM_STATUS
    ));
    out.push_str(&format!("milestone: {}\n", version::HUM_MILESTONE));
    out.push_str(&format!("mode: {OWNERSHIP_CHECK_MODE}\n"));
    out.push_str(&format!("status: {}\n", report.status()));
    out.push_str(&format!(
        "dependencies: core_contract={} effect_check={}\n",
        core_contract::CORE_CONTRACT_SCHEMA,
        effect_check::EFFECT_CHECK_SCHEMA
    ));
    out.push_str(&format!(
        "summary: files={} items={} ownership_items={} statements={} checked_statements={} accepted_statements={} rejected_statements={} unchecked_statements={} boundary_checks={} rejected_boundary_checks={} declared_uses={} declared_changes={} declared_failures={} declared_allocations={} declared_avoids={} declared_protects={} declared_trusts={} inferred_reads={} inferred_changes={} inferred_failures={} blocking_issues={} source_errors={} resolver_errors={} type_errors={} core_verify_errors={} full_type_check_errors={} effect_check_errors={} execution_ready=0 ir_ready=0\n",
        report.files(),
        report.item_count(),
        report.items.len(),
        report.statement_count(),
        report.checked_statements(),
        report.accepted_statements(),
        report.rejected_statements(),
        report.unchecked_statements(),
        report.boundary_checks(),
        report.rejected_boundary_checks(),
        report.declared_uses(),
        report.declared_changes(),
        report.declared_failures(),
        report.declared_allocations(),
        report.declared_avoids(),
        report.declared_protects(),
        report.declared_trusts(),
        report.inferred_reads(),
        report.inferred_changes(),
        report.inferred_failures(),
        report.blocking_issues(),
        report.source_errors,
        report.effect_check_summary.resolver_errors,
        report.effect_check_summary.type_errors,
        report.effect_check_summary.core_verify_errors,
        report.effect_check_summary.full_type_check_errors,
        report.effect_check_errors()
    ));

    if report.items.is_empty() {
        out.push_str("ownership_items: none\n");
    } else {
        out.push_str("ownership_items:\n");
        for item in &report.items {
            out.push_str(&format!(
                "  {}:{}:{} [{}] {} `{}` statements={} return_dependencies={} boundary_checks={}\n",
                item.span.file,
                item.span.line,
                item.span.column,
                item.status,
                item.kind,
                item.name,
                item.statements.len(),
                item.return_dependencies.len(),
                item.boundary_checks.len()
            ));
            for statement in &item.statements {
                out.push_str(&format!(
                    "    {}:{}:{} [{}] {} ownership={} target={}",
                    statement.span.file,
                    statement.span.line,
                    statement.span.column,
                    statement.status,
                    statement.statement_kind,
                    statement.ownership_kind,
                    statement.target.as_deref().unwrap_or("none")
                ));
                if let Some(declaration) = &statement.declaration {
                    out.push_str(&format!(" declaration={declaration}"));
                }
                if let Some(reason) = statement.reason {
                    out.push_str(&format!(" reason={reason}"));
                }
                if let Some(diagnostic_code) = statement.diagnostic_code {
                    out.push_str(&format!(" diagnostic={diagnostic_code}"));
                }
                if let Some(alias) = &statement.alias {
                    out.push_str(&format!(" alias={alias}"));
                }
                if let Some(place) = &statement.place {
                    out.push_str(&format!(" place={place}"));
                }
                if let Some(span) = &statement.binding_span {
                    out.push_str(&format!(
                        " binding_span={}:{}:{}",
                        span.file, span.line, span.column
                    ));
                }
                if let Some(span) = &statement.last_use_span {
                    out.push_str(&format!(
                        " last_use_span={}:{}:{}",
                        span.file, span.line, span.column
                    ));
                }
                if let Some(place) = &statement.conflict_place {
                    out.push_str(&format!(" conflict_place={place}"));
                }
                if let Some(span) = &statement.conflict_span {
                    out.push_str(&format!(
                        " conflict_span={}:{}:{}",
                        span.file, span.line, span.column
                    ));
                }
                if let Some(help) = &statement.help {
                    out.push_str(&format!(" help={help}"));
                }
                out.push('\n');
            }
            for dependency in &item.return_dependencies {
                out.push_str(&format!(
                    "    {}:{}:{} [{}] return_dependency result_type={} source={} source_kind={} reason={}",
                    dependency.span.file,
                    dependency.span.line,
                    dependency.span.column,
                    dependency.status,
                    dependency.result_type,
                    dependency.source,
                    dependency.source_kind,
                    dependency.reason.unwrap_or("none")
                ));
                if let Some(diagnostic_code) = dependency.diagnostic_code {
                    out.push_str(&format!(" diagnostic={diagnostic_code}"));
                }
                if let Some(help) = &dependency.help {
                    out.push_str(&format!(" help={help}"));
                }
                out.push('\n');
            }
            for check in &item.boundary_checks {
                out.push_str(&format!(
                    "    {}:{}:{} [{}] boundary={} reason={}\n",
                    check.span.file,
                    check.span.line,
                    check.span.column,
                    check.status,
                    check.check,
                    check.reason.unwrap_or("none")
                ));
            }
        }
    }

    out.push_str("non_claims:\n");
    for non_claim in NON_CLAIMS {
        out.push_str(&format!("  - {non_claim}\n"));
    }

    out
}

pub fn ownership_check_json(program: &Program, diagnostics: &[Diagnostic]) -> String {
    let report = build_report(program, diagnostics);
    let mut out = String::new();
    out.push_str("{\n");
    push_string_field(&mut out, 2, "schema", OWNERSHIP_CHECK_SCHEMA, true);
    push_string_field(&mut out, 2, "tool", "hum", true);
    push_string_field(&mut out, 2, "version", version::HUM_VERSION, true);
    push_string_field(&mut out, 2, "status", report.status(), true);
    push_string_field(&mut out, 2, "milestone", version::HUM_MILESTONE, true);
    push_string_field(&mut out, 2, "mode", OWNERSHIP_CHECK_MODE, true);
    push_string_field(
        &mut out,
        2,
        "core_contract_schema",
        core_contract::CORE_CONTRACT_SCHEMA,
        true,
    );
    push_string_field(
        &mut out,
        2,
        "effect_check_schema",
        effect_check::EFFECT_CHECK_SCHEMA,
        true,
    );
    push_dependency_summary(&mut out, &report, 2, true);
    push_summary(&mut out, &report, 2, true);
    push_items(&mut out, &report.items, 2, true);
    push_string_array(&mut out, 2, "non_claims_v0", NON_CLAIMS, false);
    out.push_str("}\n");
    out
}

fn build_report(program: &Program, diagnostics: &[Diagnostic]) -> OwnershipCheckReport {
    effect_check::with_effect_for_ownership(program, diagnostics, |access| {
        build_report_from_effect(program, diagnostics, &access)
    })
}

fn build_report_from_effect(
    program: &Program,
    diagnostics: &[Diagnostic],
    effect_access: &effect_check::EffectOwnershipReportAccess<'_>,
) -> OwnershipCheckReport {
    let (effect_check_summary, effect_occurrences) = effect_access.report_parts();
    let source_errors = diagnostics
        .iter()
        .filter(|diagnostic| diagnostic.severity == Severity::Error)
        .count();
    // The narrow place/move analysis consumes parsed spans, resolved places,
    // and type identity, but zero effect facts. Only input-pipeline
    // prerequisites gate this analysis: source errors plus the complete
    // upstream full-type blocker aggregate. Effect-owned statement/boundary
    // verdicts are excluded — they cannot inform ownership soundness, only
    // suppress it. Canonical ownership consumers still require effect
    // authority and the full gate set.
    let blocked = source_errors > 0 || effect_access.ownership_prerequisite_blocking_issues() > 0;
    let mut items = Vec::new();
    for file in &program.files {
        collect_items(program, &file.items, blocked, &mut items);
    }

    let mut diagnostic_occurrences = effect_occurrences.clone();
    let effect_projection = diagnostic_projection_from_effect(&diagnostic_occurrences)
        .expect("ownership check must carry one sealed effect projection");
    effect_projection
        .validate_against("ownership_check", &diagnostic_occurrences)
        .expect("ownership check must validate its effect authority");
    for item in &items {
        for statement in &item.statements {
            if let Some(occurrence) = &statement.diagnostic_occurrence {
                diagnostic_occurrences
                    .insert_owned(occurrence.clone())
                    .expect("ownership diagnostic occurrences must be unique");
            }
        }
        for dependency in &item.return_dependencies {
            if let Some(occurrence) = &dependency.diagnostic_occurrence {
                diagnostic_occurrences
                    .insert_owned(occurrence.clone())
                    .expect("return-dependency occurrences must be unique");
            }
        }
    }

    OwnershipCheckReport {
        effect_check_summary,
        items,
        files: program.files.len(),
        item_count: count_items(program),
        source_errors,
        callable_blockers: callable::stage_blockers(program, "ownership_check"),
        diagnostic_occurrences,
    }
}

fn build_report_with<R>(
    program: &Program,
    diagnostics: &[Diagnostic],
    consume: impl for<'report> FnOnce(OwnershipResourceReportAccess<'report>) -> R,
) -> (OwnershipCheckReport, R) {
    effect_check::with_effect_for_ownership(program, diagnostics, |effect_access| {
        #[allow(unused_mut)]
        let mut report = build_report_from_effect(program, diagnostics, &effect_access);
        #[cfg(test)]
        corrupt_wo19_report_for_test(&mut report);
        let result = consume(OwnershipResourceReportAccess {
            report: &report,
            effect: &effect_access,
        });
        (report, result)
    })
}

#[cfg(test)]
fn corrupt_wo19_report_for_test(report: &mut OwnershipCheckReport) {
    let Some(kind) = crate::type_check::take_wo19_stage_corruption("ownership_check") else {
        return;
    };
    match kind {
        "missing" => {
            if let Some(item) = report.items.first_mut() {
                item.statements.clear()
            }
        }
        "global" => report.source_errors = 1,
        kind => {
            let Some(row) = report
                .items
                .first_mut()
                .and_then(|item| item.statements.first_mut())
            else {
                return;
            };
            match kind {
                "move" | "borrow" => row.ownership_kind = kind,
                "alias" => row.alias = Some("foreign_alias".to_string()),
                "transfer" => row.place = Some("foreign_resource".to_string()),
                "rejected" => row.status = "rejected_ownership_transfer_v0",
                "foreign" => row.span.file = "foreign.hum".to_string(),
                _ => report.items.clear(),
            }
        }
    }
}

pub(crate) fn with_ownership_for_resource<R>(
    program: &Program,
    diagnostics: &[Diagnostic],
    consume: impl for<'report> FnOnce(OwnershipResourceReportAccess<'report>) -> R,
) -> R {
    build_report_with(program, diagnostics, consume).1
}

impl<'report> OwnershipResourceReportAccess<'report> {
    pub(crate) fn report_parts(&self) -> (OwnershipCheckSummary, &'report DiagnosticOccurrenceSet) {
        (
            summary_from_report(self.report),
            &self.report.diagnostic_occurrences,
        )
    }

    pub(crate) fn canonical_minimal_add_for(
        &self,
        item: &Item,
        statement: &crate::ast::ParsedBodyStatement,
    ) -> Option<VerifiedMinimalAddOwnership<'report>> {
        let effect = self.effect.canonical_minimal_add_for(item, statement)?;
        (self.report.blocking_issues() == 0).then_some(())?;
        let item_row = sole(self.report.items.iter().filter(|row| {
            row.kind == item.kind()
                && row.name == item.name()
                && row.span == portable_span(item.span())
        }))?;
        let statement_row = sole(
            item_row
                .statements
                .iter()
                .filter(|row| row.span == portable_span(&statement.span)),
        )?;
        (statement_row.ownership_kind == "pure_or_local"
            && statement_row.target.as_deref() == Some("a + b")
            && statement_row.declaration.is_none()
            && statement_row.status == "accepted_no_ownership_transfer_v0"
            && statement_row.reason.is_none()
            && statement_row.alias.is_none()
            && statement_row.place.is_none()
            && item_row.boundary_checks.iter().all(|row| {
                !row.status.starts_with("rejected_") && !row.status.starts_with("unchecked_")
            }))
        .then_some(VerifiedMinimalAddOwnership(effect))
    }

    pub(crate) fn canonical_integer_sign_for(
        &self,
        layout: &crate::app_entry::CanonicalNativeLayout<'_>,
        authority: &'report crate::type_check::CanonicalIntegerSignTypeAuthority,
    ) -> Option<VerifiedIntegerSignOwnership<'report>> {
        let effect = self.effect.canonical_integer_sign_for(layout, authority)?;
        (self.report.blocking_issues() == 0).then_some(VerifiedIntegerSignOwnership {
            effect,
            _report: self.report,
        })
    }

    pub(crate) fn canonical_constant_text_for(
        &self,
        layout: &crate::app_entry::CanonicalNativeLayout<'_>,
        authority: &'report crate::type_check::CanonicalConstantTextTypeAuthority,
    ) -> Option<VerifiedConstantTextOwnership<'report>> {
        let effect = self.effect.canonical_constant_text_for(layout, authority)?;
        (self.report.blocking_issues() == 0).then_some(VerifiedConstantTextOwnership {
            effect,
            _report: self.report,
        })
    }
}

impl VerifiedIntegerSignOwnership<'_> {
    pub(crate) fn authority(&self) -> &crate::type_check::CanonicalIntegerSignTypeAuthority {
        self.effect.authority()
    }
}

impl VerifiedConstantTextOwnership<'_> {
    pub(crate) fn authority(&self) -> &crate::type_check::CanonicalConstantTextTypeAuthority {
        self.effect.authority()
    }
}

pub(crate) use crate::effect_check::sole;

#[allow(dead_code)]
pub(crate) fn diagnostic_occurrence_set(
    program: &Program,
    diagnostics: &[Diagnostic],
) -> DiagnosticOccurrenceSet {
    build_report(program, diagnostics).diagnostic_occurrences
}

pub(crate) fn runtime_use_after_move_blockers(
    program: &Program,
    reachable_task_identities: &BTreeSet<String>,
) -> Result<Vec<OwnershipRuntimeBlocker>, crate::diagnostic::DiagnosticInvariantError> {
    let report = build_report(program, &[]);
    let mut blockers = Vec::new();
    for item in &report.items {
        if !reachable_task_identities.contains(&item.semantic_identity) {
            continue;
        }
        for statement in &item.statements {
            if statement.diagnostic_cause_key != Some(USE_AFTER_MOVE_CAUSE) {
                continue;
            }
            blockers.push(OwnershipRuntimeBlocker::from_statement(item, statement)?);
        }
    }
    Ok(blockers)
}

pub(crate) enum ScopedUseAfterMove {
    Inapplicable,
    Unavailable,
    Checked(Vec<DiagnosticOccurrence>),
}

struct ScopedMove<'program> {
    item: &'program Item,
    task: &'program Task,
    transfer: &'program ParsedBodyStatement,
    returned: &'program ParsedBodyStatement,
    binder: &'program ParsedIdentifier,
    call: &'program CanonicalExpression,
    callee: &'program CanonicalExpression,
    argument: &'program CanonicalExpression,
    consumed: &'program CanonicalExpression,
    receiver: &'program CanonicalExpression,
    field_return: bool,
}

struct ScopedMoveBindings<'report> {
    consumed: &'report ResolveDefinitionSummary,
    returned: &'report ResolveDefinitionSummary,
    callee: &'report ResolveDefinitionSummary,
}

struct CheckedScopedMove(Option<DiagnosticOccurrence>);

pub(crate) fn check_scoped_use_after_move(
    program: &Program,
    diagnostics: &[Diagnostic],
) -> ScopedUseAfterMove {
    let [file] = program.files.as_slice() else {
        return ScopedUseAfterMove::Inapplicable;
    };
    let candidates = file.items.iter().filter_map(ScopedMove::from_item);
    let mut candidates = candidates.peekable();
    if candidates.peek().is_none() {
        return ScopedUseAfterMove::Inapplicable;
    }

    effect_check::with_effect_for_ownership(program, diagnostics, |effect| {
        if effect.ownership_prerequisite_blocking_issues() > 0 {
            return ScopedUseAfterMove::Unavailable;
        }
        let summaries = resolve::resolve_callable_summaries(program);
        let calls = resolve::resolve_call_occurrence_summaries(program, &[]);
        // Only the qualifying items need ownership rows. Preserve their source
        // order and leave the whole-program report and runtime callers alone.
        let mut occurrences = Vec::new();
        let mut checked_any = false;
        for candidate in candidates {
            let Some(checked) = candidate.check(program, &summaries, &calls) else {
                // An unproven field return must not hide existing bare-return findings.
                if candidate.field_return {
                    continue;
                }
                return ScopedUseAfterMove::Unavailable;
            };
            checked_any = true;
            occurrences.extend(checked.0);
        }
        if checked_any {
            ScopedUseAfterMove::Checked(occurrences)
        } else {
            ScopedUseAfterMove::Unavailable
        }
    })
}

impl<'program> ScopedMove<'program> {
    fn from_item(item: &'program Item) -> Option<Self> {
        let Item::Task(task) = item else { return None };
        if !task.params.iter().any(is_scoped_move_parameter) {
            return None;
        }
        let section = task
            .sections
            .iter()
            .find(|section| section.name == "does")?;
        let mut body = section.body_syntax.iter().flatten();
        let (transfer, returned) = (body.next()?, body.next()?);
        if body.next().is_some()
            || [transfer, returned].iter().any(|statement| {
                statement.block_relationship != ParsedBlockRelationship::None
                    || statement.block_depth_before != 0
                    || statement.block_depth_after != 0
                    || statement.core_status == "unsupported_v0"
            })
        {
            return None;
        }
        let ParsedBodyStatementKind::Binding {
            mutable: false,
            name: Some(binder),
            value: Some(call),
        } = &transfer.kind
        else {
            return None;
        };
        let ParsedBodyStatementKind::Return(value) = &returned.kind else {
            return None;
        };
        let CanonicalExpressionKind::Call { callee, arguments } = &call.canonical.kind else {
            return None;
        };
        let [argument] = arguments.as_slice() else {
            return None;
        };
        let CanonicalExpressionKind::Permission {
            permission: ParamPermission::Consume,
            value: consumed,
        } = &argument.kind
        else {
            return None;
        };
        let (receiver, field_return) = match &value.canonical.kind {
            CanonicalExpressionKind::Identifier(_) => (&value.canonical, false),
            CanonicalExpressionKind::Field { base, .. } => (base.as_ref(), true),
            _ => return None,
        };
        let (
            CanonicalExpressionKind::Identifier(_),
            CanonicalExpressionKind::Identifier(consumed_name),
            CanonicalExpressionKind::Identifier(receiver_name),
        ) = (&callee.kind, &consumed.kind, &receiver.kind)
        else {
            return None;
        };
        // Filter with the producer's root spelling convention. The resolver
        // join below still has to prove the operand and return bindings.
        let consumed_root = first_resource(consumed_name);
        let returned_root = first_resource(receiver_name);
        if (returned_root != consumed_root && returned_root != first_resource(&binder.name))
            || !task.params.iter().any(|param| {
                is_scoped_move_parameter(param) && first_resource(&param.name) == consumed_root
            })
        {
            return None;
        }
        Some(Self {
            item,
            task,
            transfer,
            returned,
            binder,
            call: &call.canonical,
            callee,
            argument,
            consumed,
            receiver,
            field_return,
        })
    }

    fn bindings<'report>(
        &self,
        summaries: &'report CallableResolverSummaries<'_>,
    ) -> Option<ScopedMoveBindings<'report>> {
        let resolved_definition = |expression: &CanonicalExpression, kind| {
            let reference = sole(summaries.references.iter().filter(|reference| {
                reference.canonical_node_id.as_deref() == Some(expression.node_id.as_str())
                    && reference.reference_kind == kind
            }))?;
            let definition = summaries.definitions.iter().find(|definition| {
                Some(definition.id.as_str()) == reference.resolved_definition_id.as_deref()
                    && Some(definition.semantic_identity.as_str())
                        == reference.resolved_definition_semantic_identity.as_deref()
            })?;
            Some((reference, definition))
        };
        let (consumed_reference, consumed) = resolved_definition(self.consumed, "name_ref")?;
        let receiver_kind = if self.field_return {
            "path_root_ref"
        } else {
            "name_ref"
        };
        let (returned_reference, returned) = resolved_definition(self.receiver, receiver_kind)?;
        let (callee_reference, callee) = resolved_definition(self.callee, "callee_ref")?;
        if consumed_reference.scope_id != consumed.scope_id
            || returned_reference.scope_id != consumed.scope_id
            || returned.scope_id != consumed.scope_id
            || callee_reference.scope_id != consumed.scope_id
            || callee.definition_kind != "task"
            || consumed.definition_kind != "parameter"
            || !self.task.params.iter().any(|param| {
                consumed.source_span == portable_span(&param.span)
                    && is_scoped_move_parameter(param)
            })
            || (returned.id != consumed.id
                && (returned.definition_kind != "let_binding"
                    || returned.source_span != portable_span(&self.binder.span)))
        {
            return None;
        }
        Some(ScopedMoveBindings {
            consumed,
            returned,
            callee,
        })
    }

    fn check(
        &self,
        program: &Program,
        summaries: &CallableResolverSummaries<'_>,
        calls: &[ResolveCallOccurrenceSummary],
    ) -> Option<CheckedScopedMove> {
        let bindings = self.bindings(summaries)?;
        let owner = resolve::semantic_item_definition_identity_for(program, self.item);
        let call = sole(calls.iter().filter(|call| {
            call.owner_definition_id == owner
                && call.target_definition_id == bindings.callee.semantic_identity
                && call.statement_index() == 0
                && call.canonical_call_node_id() == self.call.node_id.as_str()
                && call.canonical_argument_node_ids() == [self.argument.node_id.as_str()]
        }))?;
        let argument = sole(call.identifier_uses())?;
        let moved_root = first_resource(&bindings.consumed.name);
        if !argument.consumed() || first_resource(argument.name()) != moved_root {
            return None;
        }
        let rows =
            check_item_with_resolver_calls(program, self.item, false, std::slice::from_ref(call))?;
        let [transfer, returned] = rows.statements.as_slice() else {
            return None;
        };
        if transfer.span != portable_span(&self.transfer.span)
            || returned.span != portable_span(&self.returned.span)
            || !transfer.status.starts_with("accepted_")
            || is_unchecked_statement(returned)
        {
            return None;
        }
        if bindings.consumed.id != bindings.returned.id {
            return returned
                .status
                .starts_with("accepted_")
                .then_some(CheckedScopedMove(None));
        }
        let fact = returned.use_after_move.as_ref()?;
        if returned.diagnostic_cause_key != Some(USE_AFTER_MOVE_CAUSE)
            || fact.move_site != transfer.span
            || fact.use_site != returned.span
            || fact.moved_root != moved_root
        {
            return None;
        }
        Some(CheckedScopedMove(Some(
            returned.diagnostic_occurrence.clone()?,
        )))
    }
}

fn is_scoped_move_parameter(param: &Param) -> bool {
    param.permission_explicit
        && param.permission == ParamPermission::Consume
        && !is_linear_resource_type(&param.ty)
}

pub(crate) fn diagnostic_occurrence_set_from_source(
    program: &Program,
    diagnostics: &[Diagnostic],
    source_occurrences: &DiagnosticOccurrenceSet,
) -> Result<DiagnosticOccurrenceSet, crate::diagnostic::DiagnosticInvariantError> {
    let report = build_report(program, diagnostics);
    let mut occurrences = effect_check::diagnostic_occurrence_set_from_source(
        program,
        diagnostics,
        source_occurrences,
    )?;
    let projection = diagnostic_projection_from_effect(&occurrences)?;
    projection.validate_against("ownership_check", &occurrences)?;
    let relationships = ownership_precedence_relationships(program, &occurrences);
    let consumptions =
        consume_ownership_precedence(&occurrences, &relationships, relationships.len())?;
    if consumptions.len() != relationships.len() {
        return Err(
            crate::diagnostic::DiagnosticInvariantError::PrecedenceConsumptionCountMismatch,
        );
    }
    occurrences.extend_owned_stage(&report.diagnostic_occurrences, "ownership_check")?;
    Ok(occurrences)
}

pub(crate) fn diagnostic_projection_from_effect(
    occurrences: &DiagnosticOccurrenceSet,
) -> Result<crate::diagnostic::DiagnosticProjection, crate::diagnostic::DiagnosticInvariantError> {
    crate::diagnostic::DiagnosticProjection::from_upstream("ownership_check", occurrences)
}

pub(crate) fn consume_ownership_precedence(
    occurrences: &DiagnosticOccurrenceSet,
    relationships: &[crate::diagnostic::DiagnosticPrecedenceRelationship],
    expected_count: usize,
) -> Result<
    Vec<crate::diagnostic::DiagnosticPrecedenceConsumption>,
    crate::diagnostic::DiagnosticInvariantError,
> {
    occurrences.consume_precedence_relationships("ownership_check", relationships, expected_count)
}

pub(crate) fn ownership_precedence_relationships(
    program: &Program,
    authoritative: &DiagnosticOccurrenceSet,
) -> Vec<crate::diagnostic::DiagnosticPrecedenceRelationship> {
    let mut unblocked_items = Vec::new();
    for file in &program.files {
        collect_items(program, &file.items, false, &mut unblocked_items);
    }
    let suppressed = unblocked_items
        .iter()
        .flat_map(|item| {
            item.statements
                .iter()
                .filter_map(|statement| statement.diagnostic_occurrence.clone())
                .chain(
                    item.return_dependencies
                        .iter()
                        .filter_map(|dependency| dependency.diagnostic_occurrence.clone()),
                )
        })
        .collect::<Vec<_>>();
    let mut relationships = Vec::new();
    for dominant in authoritative.occurrences() {
        for suppressed in &suppressed {
            let Some(rule) = [
                "authority_blocks_ownership_route_v0",
                "effect_failure_blocks_ownership_route_v0",
            ]
            .into_iter()
            .find_map(|relationship| {
                crate::diagnostic_catalog::exact_precedence_spec(
                    dominant.cause_key(),
                    suppressed.cause_key(),
                    relationship,
                    "ownership_check",
                    "ownership_check",
                )
            }) else {
                continue;
            };
            let (Some(dominant_call), Some(suppressed_call)) = (
                dominant.resolver_call_occurrence(),
                suppressed.resolver_call_occurrence(),
            ) else {
                continue;
            };
            if dominant_call != suppressed_call {
                continue;
            }
            let call_occurrence = dominant_call.stable_key();
            let relationship_id = format!(
                "ownership-precedence:{}:{call_occurrence}:{}",
                rule.id,
                suppressed.semantic_origin()
            );
            relationships.push(
                crate::diagnostic::DiagnosticPrecedenceRelationship::producer_owned(
                    rule.id,
                    "ownership_check",
                    "ownership_check",
                    relationship_id.clone(),
                    dominant,
                    suppressed,
                    [
                        dominant.semantic_origin().to_string(),
                        suppressed.semantic_origin().to_string(),
                    ],
                    vec![
                        relationship_id,
                        format!("resolver_call_occurrence={call_occurrence}"),
                    ],
                )
                .expect("ownership analyzer must seal exact competing task relationships"),
            );
        }
    }
    relationships
}

fn ownership_cause_projection(
    cause_key: crate::diagnostic_catalog::DiagnosticCauseKey,
) -> &'static crate::diagnostic_catalog::DiagnosticCauseSpec {
    crate::diagnostic_catalog::diagnostic_cause_for_key(cause_key)
        .expect("ownership semantic producer must carry one registered cause key")
}

fn collect_items(program: &Program, items: &[Item], blocked: bool, out: &mut Vec<OwnershipItem>) {
    for item in items {
        if let Some(ownership_item) = check_item(program, item, blocked) {
            out.push(ownership_item);
        }
        if let Item::App(app) = item {
            collect_items(program, &app.items, blocked, out);
        }
    }
}

fn check_item(program: &Program, item: &Item, blocked: bool) -> Option<OwnershipItem> {
    let owner_definition_id = crate::resolve::semantic_item_definition_identity_for(program, item);
    let resolver_calls = crate::resolve::resolve_call_occurrence_summaries(program, &[])
        .into_iter()
        .filter(|call| call.owner_definition_id == owner_definition_id)
        .collect::<Vec<_>>();
    check_item_with_resolver_calls(program, item, blocked, &resolver_calls)
}

fn check_item_with_resolver_calls(
    program: &Program,
    item: &Item,
    blocked: bool,
    resolver_calls: &[ResolveCallOccurrenceSummary],
) -> Option<OwnershipItem> {
    let does = item_sections(item)
        .iter()
        .find(|section| section.name == "does")?;
    let body = core_body::analyze_does_section(
        program
            .canonical_core_expectation(item, does)
            .expect("live ownership item must have parser authority"),
    );
    Some(check_item_body(
        program,
        item,
        blocked,
        resolver_calls,
        &body.statements,
    ))
}

fn check_item_body(
    program: &Program,
    item: &Item,
    blocked: bool,
    resolver_calls: &[ResolveCallOccurrenceSummary],
    body: &[BodyStatement],
) -> OwnershipItem {
    let item_identity = crate::resolve::semantic_item_identity_for(program, item);
    let declarations = collect_declarations(item_sections(item));
    let mut existing_names = item_parameters(item)
        .into_iter()
        .map(|parameter| first_resource(&parameter.name))
        .collect::<BTreeSet<_>>();
    existing_names.extend(
        declarations
            .uses
            .iter()
            .chain(&declarations.changes)
            .map(|fact| fact.resource.clone()),
    );
    let alias_analysis =
        writable_field_alias::analyze_item(body, matches!(item, Item::Task(_)), &existing_names);
    let ownership_facts = local_ownership_facts(item, body, &alias_analysis);
    let mut statements = Vec::new();
    for (index, statement) in body.iter().enumerate() {
        let mut move_tracker = MoveTracker::default();
        statements.push(check_statement_ownership(
            item.name(),
            statement,
            index,
            &declarations,
            &ownership_facts,
            &mut move_tracker,
            blocked,
        ));
    }
    if !blocked {
        apply_path_diagnostics(
            &mut statements,
            ownership_path_diagnostics(item.name(), body, &ownership_facts, resolver_calls),
        );
        apply_alias_diagnostics(
            &mut statements,
            item.name(),
            &alias_analysis,
            &ownership_facts,
        );
    }
    for (index, statement) in statements.iter_mut().enumerate() {
        statement.semantic_id = format!("{item_identity}:ownership-statement-{index}");
        seal_statement_occurrence(statement);
    }
    let mut return_dependencies = return_dependency_facts(item, &ownership_facts, body);
    for (index, dependency) in return_dependencies.iter_mut().enumerate() {
        dependency.semantic_id = format!("{item_identity}:return-dependency-{index}");
        seal_return_dependency_occurrence(dependency);
    }
    let boundary_checks = boundary_checks(item, &declarations, &ownership_facts, body, &statements);
    let status = item_status(&statements, &return_dependencies, &boundary_checks, blocked);
    OwnershipItem {
        id: prefixed_id(
            "hum_ownership_item",
            &format!("{}_{}_{}", item.kind(), item.name(), item.span().line),
        ),
        semantic_identity: item_identity,
        kind: item.kind(),
        name: item.name().to_string(),
        span: portable_span(item.span()),
        status,
        declarations,
        statements,
        return_dependencies,
        boundary_checks,
    }
}

fn check_statement_ownership(
    item_name: &str,
    statement: &BodyStatement,
    index: usize,
    declarations: &OwnershipDeclarations,
    ownership_facts: &LocalOwnershipFacts,
    move_tracker: &mut MoveTracker,
    blocked: bool,
) -> OwnershipStatement {
    if blocked {
        return ownership_statement(
            statement,
            index,
            "prior_blocker",
            None,
            None,
            "not_checked_blocked_by_prior_errors_v0",
            Some("source_or_effect_check_errors"),
        );
    }

    if statement.status == "unsupported_v0" {
        return ownership_statement(
            statement,
            index,
            "unsupported_statement",
            None,
            None,
            "unchecked_statement_ownership_v0",
            statement
                .reason
                .or(Some("statement_not_in_core_body_grammar_v0")),
        );
    }

    if let Some((target, move_site)) = moved_value_use(statement, move_tracker) {
        let mut rejected = ownership_statement_with_diagnostic(
            ownership_statement(
                statement,
                index,
                "use_after_move",
                Some(target.clone()),
                None,
                "rejected_use_after_move_v0",
                Some("value_used_after_move_v0"),
            ),
            USE_AFTER_MOVE_CAUSE,
            Some(move_help(item_name, &target, move_site)),
        );
        rejected.use_after_move = Some(UseAfterMoveFact {
            task_name: item_name.to_string(),
            moved_root: target,
            move_site: move_site.span.clone(),
            use_site: portable_span(&statement.span),
            path: Vec::new(),
            resolver_call: None,
        });
        return rejected;
    }

    let ownership = match statement.kind {
        "fail" => {
            if declarations.failures.is_empty() {
                ownership_statement(
                    statement,
                    index,
                    "no_ownership_transfer",
                    expression_text_for_statement(statement).map(str::to_string),
                    None,
                    "rejected_missing_fails_when_declaration_v0",
                    Some("fail_statement_requires_fails_when_section"),
                )
            } else {
                ownership_statement(
                    statement,
                    index,
                    "no_ownership_transfer",
                    expression_text_for_statement(statement).map(str::to_string),
                    Some("fails when".to_string()),
                    "accepted_no_ownership_transfer_v0",
                    None,
                )
            }
        }
        "let_binding" => {
            check_binding_statement(item_name, statement, index, ownership_facts, false)
        }
        "mutable_binding" => {
            check_binding_statement(item_name, statement, index, ownership_facts, true)
        }
        "set_place" => {
            check_set_statement(item_name, statement, index, declarations, ownership_facts)
        }
        "save_in_store" => check_save_statement(statement, index, declarations),
        "test_expectation" => ownership_statement(
            statement,
            index,
            "test_expectation",
            None,
            None,
            "unchecked_statement_ownership_v0",
            Some("test_expectation_ownerships_not_checked_v0"),
        ),
        "for_each_header" | "for_index_header" => ownership_statement(
            statement,
            index,
            "iteration",
            expression_text_for_statement(statement).map(str::to_string),
            None,
            "unchecked_statement_ownership_v0",
            Some("iterator_ownerships_not_checked_v0"),
        ),
        "nested_intent_header" => ownership_statement(
            statement,
            index,
            "nested_intent",
            None,
            None,
            "unchecked_statement_ownership_v0",
            Some("nested_intent_ownerships_not_checked_v0"),
        ),
        _ => expression_or_pure_ownership(statement, index, declarations, ownership_facts),
    };

    if !is_rejected_statement(&ownership) && !is_unchecked_statement(&ownership) {
        record_statement_moves(statement, ownership_facts, move_tracker);
    }

    ownership
}

fn check_binding_statement(
    item_name: &str,
    statement: &BodyStatement,
    index: usize,
    ownership_facts: &LocalOwnershipFacts,
    mutable: bool,
) -> OwnershipStatement {
    let Some(target) = binding_name(statement).map(|name| first_resource(&name)) else {
        return ownership_statement(
            statement,
            index,
            "local_binding",
            None,
            None,
            "unchecked_statement_ownership_v0",
            Some("binding_name_unknown_v0"),
        );
    };
    if ownership_facts.duplicate_locals.contains(&target) {
        return ownership_statement(
            statement,
            index,
            "duplicate_local_place",
            Some(target),
            None,
            "rejected_duplicate_local_place_v0",
            Some("local_place_names_must_be_unique_in_v0"),
        );
    }
    if let Some(binding) = ownership_facts.writable_aliases.get(&target) {
        let authority = writable_alias_authority(ownership_facts, binding);
        let statement = match authority {
            WritableAliasAuthority::Accepted(declaration) => ownership_statement(
                statement,
                index,
                "writable_field_alias",
                Some(binding.name.clone()),
                Some(format!("{declaration} {}", binding.source_place)),
                "accepted_writable_field_alias_v0",
                None,
            ),
            WritableAliasAuthority::Borrow => ownership_statement_with_diagnostic(
                ownership_statement(
                    statement,
                    index,
                    "writable_field_alias",
                    Some(binding.name.clone()),
                    Some(format!("change {}", binding.source_place)),
                    "rejected_writable_field_alias_without_mutation_authority_v0",
                    Some("borrow_owner_cannot_supply_writable_field_alias_v0"),
                ),
                crate::diagnostic_catalog::DiagnosticCauseKey::producer_owned(149),
                Some(writable_field_alias::authority_help(
                    item_name, binding, "borrow",
                )),
            ),
            WritableAliasAuthority::Immutable => ownership_statement_with_diagnostic(
                ownership_statement(
                    statement,
                    index,
                    "writable_field_alias",
                    Some(binding.name.clone()),
                    Some(format!("change {}", binding.source_place)),
                    "rejected_unsupported_writable_field_alias_v0",
                    Some("immutable_owner_cannot_supply_writable_field_alias_v0"),
                ),
                crate::diagnostic_catalog::DiagnosticCauseKey::producer_owned(161),
                Some(writable_field_alias::authority_help(
                    item_name,
                    binding,
                    "immutable let",
                )),
            ),
            WritableAliasAuthority::Unknown => ownership_statement_with_diagnostic(
                ownership_statement(
                    statement,
                    index,
                    "writable_field_alias",
                    Some(binding.name.clone()),
                    Some(format!("change {}", binding.source_place)),
                    "rejected_unsupported_writable_field_alias_v0",
                    Some("writable_alias_owner_authority_unknown_v0"),
                ),
                crate::diagnostic_catalog::DiagnosticCauseKey::producer_owned(162),
                Some(writable_field_alias::authority_help(
                    item_name, binding, "unknown",
                )),
            ),
        };
        return ownership_statement_with_alias_facts(statement, binding);
    }
    if mutable {
        ownership_statement(
            statement,
            index,
            "mutable_local_owner",
            Some(target),
            Some("change".to_string()),
            "accepted_mutable_local_owner_v0",
            None,
        )
    } else if let Some((_view_name, source_place)) = field_view_binding(statement) {
        ownership_statement(
            statement,
            index,
            "field_view_borrow",
            Some(target),
            Some(format!("borrow {source_place}")),
            "accepted_field_view_borrow_v0",
            None,
        )
    } else if let Some((_view_name, source_place)) = element_view_binding(statement) {
        ownership_statement(
            statement,
            index,
            "element_view_borrow",
            Some(target),
            Some(format!("borrow {source_place}")),
            "accepted_element_view_borrow_v0",
            None,
        )
    } else {
        ownership_statement(
            statement,
            index,
            "immutable_local_owner",
            Some(target),
            Some("let".to_string()),
            "accepted_immutable_local_owner_v0",
            None,
        )
    }
}

fn check_set_statement(
    item_name: &str,
    statement: &BodyStatement,
    index: usize,
    declarations: &OwnershipDeclarations,
    ownership_facts: &LocalOwnershipFacts,
) -> OwnershipStatement {
    let Some(target) = set_place_name(statement) else {
        return ownership_statement(
            statement,
            index,
            "mutation",
            None,
            None,
            "unchecked_statement_ownership_v0",
            Some("set_target_unknown_v0"),
        );
    };
    let resource = first_resource(&target);
    if let Some(binding) = ownership_facts.writable_aliases.get(&resource) {
        ownership_statement_with_alias_facts(
            ownership_statement(
                statement,
                index,
                "writable_field_alias_write_through",
                Some(binding.source_place.clone()),
                Some(format!("change {}", binding.source_place)),
                "accepted_writable_field_alias_write_through_v0",
                None,
            ),
            binding,
        )
    } else if ownership_facts.mutable_locals.contains(&resource) {
        accepted_set_statement(
            statement,
            index,
            target,
            resource,
            "change".to_string(),
            "local_mutation",
            "accepted_exclusive_local_mutation_v0",
        )
    } else if ownership_facts.immutable_locals.contains(&resource) {
        let display_target = if field_place::split_field_place(&target).is_some() {
            target
        } else {
            resource
        };
        ownership_statement(
            statement,
            index,
            "immutable_local_mutation",
            Some(display_target),
            None,
            "rejected_mutating_immutable_local_v0",
            Some("set_requires_change_local_not_let_binding"),
        )
    } else if let Some(permission) = ownership_facts.parameters.get(&resource).copied() {
        match permission {
            ParamPermission::Borrow => ownership_statement_with_diagnostic(
                ownership_statement(
                    statement,
                    index,
                    "parameter_mutation",
                    Some(target.clone()),
                    Some(permission.as_str().to_string()),
                    "rejected_mutating_borrowed_parameter_v0",
                    Some("borrow_parameter_requires_change_permission_for_set_v0"),
                ),
                crate::diagnostic_catalog::DiagnosticCauseKey::producer_owned(111),
                Some(borrow_mutation_help(
                    item_name, &target, &resource, statement,
                )),
            ),
            ParamPermission::Change | ParamPermission::Consume => accepted_set_statement(
                statement,
                index,
                target,
                resource,
                permission.as_str().to_string(),
                "parameter_mutation",
                "accepted_parameter_mutation_v0",
            ),
        }
    } else if declares_resource(&declarations.changes, &resource) {
        ownership_statement(
            statement,
            index,
            "external_change_deferred",
            Some(resource),
            Some("changes".to_string()),
            "accepted_external_change_deferred_to_resource_check_v0",
            None,
        )
    } else {
        ownership_statement(
            statement,
            index,
            "external_change_deferred",
            Some(target),
            None,
            "rejected_missing_mutation_authority_v0",
            Some("set_statement_requires_change_binding_or_changes_section"),
        )
    }
}

fn accepted_set_statement(
    statement: &BodyStatement,
    index: usize,
    target: String,
    resource: String,
    declaration: String,
    root_kind: &'static str,
    root_status: &'static str,
) -> OwnershipStatement {
    if field_place::split_field_place(&target).is_some() {
        ownership_statement(
            statement,
            index,
            "field_mutation",
            Some(target),
            Some(declaration),
            "accepted_disjoint_field_mutation_v0",
            None,
        )
    } else {
        ownership_statement(
            statement,
            index,
            root_kind,
            Some(resource),
            Some(declaration),
            root_status,
            None,
        )
    }
}

fn check_save_statement(
    statement: &BodyStatement,
    index: usize,
    declarations: &OwnershipDeclarations,
) -> OwnershipStatement {
    let Some(target) = save_target(&statement.text) else {
        return ownership_statement(
            statement,
            index,
            "store_change",
            None,
            None,
            "unchecked_statement_ownership_v0",
            Some("save_target_unknown_v0"),
        );
    };
    let resource = first_resource(target);
    if declares_resource(&declarations.changes, &resource) {
        ownership_statement(
            statement,
            index,
            "store_change",
            Some(resource),
            Some("changes".to_string()),
            "accepted_external_change_deferred_to_resource_check_v0",
            None,
        )
    } else {
        ownership_statement(
            statement,
            index,
            "store_change",
            Some(resource),
            None,
            "rejected_missing_mutation_authority_v0",
            Some("save_statement_requires_changes_section"),
        )
    }
}

fn expression_or_pure_ownership(
    statement: &BodyStatement,
    index: usize,
    declarations: &OwnershipDeclarations,
    ownership_facts: &LocalOwnershipFacts,
) -> OwnershipStatement {
    let expression = expression_text_for_statement(statement);
    if let Some(resource) = expression
        .and_then(first_consume_move_root)
        .filter(|resource| ownership_facts.is_movable_root(resource))
    {
        return ownership_statement(
            statement,
            index,
            "consume_argument_move",
            Some(resource),
            Some("consume".to_string()),
            "accepted_consume_argument_move_v0",
            None,
        );
    }
    if let Some(resource) = returned_move_root(statement, ownership_facts) {
        return ownership_statement(
            statement,
            index,
            "return_move",
            Some(resource),
            Some("return".to_string()),
            "accepted_return_move_v0",
            None,
        );
    }
    if let Some(resource) = expression.and_then(first_ambient_resource) {
        if declares_resource(&declarations.uses, &resource) {
            ownership_statement(
                statement,
                index,
                "ambient_read",
                Some(resource),
                Some("uses".to_string()),
                "accepted_no_ownership_transfer_v0",
                None,
            )
        } else {
            ownership_statement(
                statement,
                index,
                "ambient_read",
                Some(resource),
                None,
                "rejected_missing_uses_declaration_v0",
                Some("ambient_read_requires_uses_section"),
            )
        }
    } else {
        ownership_statement(
            statement,
            index,
            "pure_or_local",
            expression.map(str::to_string),
            None,
            "accepted_no_ownership_transfer_v0",
            None,
        )
    }
}

fn ownership_statement(
    statement: &BodyStatement,
    index: usize,
    ownership_kind: &'static str,
    target: Option<String>,
    declaration: Option<String>,
    status: &'static str,
    reason: Option<&'static str>,
) -> OwnershipStatement {
    OwnershipStatement {
        id: prefixed_id(
            "hum_ownership_stmt",
            &format!("{}_{}_{}", statement.kind, statement.span.line, index),
        ),
        semantic_id: String::new(),
        span: portable_span(&statement.span),
        statement_kind: statement.kind,
        ownership_kind,
        target,
        declaration,
        status,
        reason,
        diagnostic_code: None,
        diagnostic_cause_key: None,
        diagnostic_occurrence: None,
        use_after_move: None,
        resolver_call: None,
        help: None,
        alias: None,
        place: None,
        binding_span: None,
        last_use_span: None,
        conflict_place: None,
        conflict_span: None,
    }
}

fn ownership_statement_with_alias_facts(
    mut statement: OwnershipStatement,
    binding: &AliasBinding,
) -> OwnershipStatement {
    statement.alias = Some(binding.name.clone());
    statement.place = Some(binding.source_place.clone());
    statement.binding_span = Some(portable_span(&binding.binding_span));
    statement.last_use_span = Some(portable_span(&binding.last_use_span));
    statement
}

fn ownership_statement_with_diagnostic(
    mut statement: OwnershipStatement,
    cause_key: crate::diagnostic_catalog::DiagnosticCauseKey,
    help: Option<String>,
) -> OwnershipStatement {
    let cause = ownership_cause_projection(cause_key);
    statement.diagnostic_code = Some(cause.code.as_str());
    statement.diagnostic_cause_key = Some(cause_key);
    statement.help = help;
    statement
}

fn apply_path_diagnostics(
    statements: &mut [OwnershipStatement],
    diagnostics: BTreeMap<usize, PathDiagnostic>,
) {
    for (_index, diagnostic) in diagnostics {
        if let Some(statement) = statements.get_mut(diagnostic.index) {
            statement.ownership_kind = diagnostic.ownership_kind;
            statement.target = diagnostic.target;
            statement.declaration = None;
            statement.status = diagnostic.status;
            statement.reason = Some(diagnostic.reason);
            statement.diagnostic_cause_key = Some(diagnostic.diagnostic_cause_key);
            statement.diagnostic_code = Some(
                ownership_cause_projection(diagnostic.diagnostic_cause_key)
                    .code
                    .as_str(),
            );
            statement.help = Some(diagnostic.help);
            statement.resolver_call = diagnostic.resolver_call;
            statement.use_after_move = diagnostic.use_after_move;
        }
    }
}

fn apply_alias_diagnostics(
    statements: &mut [OwnershipStatement],
    item_name: &str,
    analysis: &AliasAnalysis,
    ownership_facts: &LocalOwnershipFacts,
) {
    for issue in &analysis.issues {
        issue
            .validate_cause()
            .expect("ownership must consume one sealed producer-owned alias cause");
        if let Some(binding) = ownership_facts.writable_aliases.get(&issue.alias_name)
            && !matches!(
                writable_alias_authority(ownership_facts, binding),
                WritableAliasAuthority::Accepted(_)
            )
            && issue.index != binding.binding_index
        {
            continue;
        }
        let Some(statement) = statements.get_mut(issue.index) else {
            continue;
        };
        if statement.diagnostic_code == Some(DiagnosticCode::UNSUPPORTED_WRITABLE_ALIAS.as_str())
            && issue.kind == AliasIssueKind::Overlap
        {
            continue;
        }
        let (ownership_kind, status, code, message) = match issue.kind {
            AliasIssueKind::Overlap => (
                "writable_field_alias_overlap",
                "rejected_writable_field_alias_overlap_v0",
                DiagnosticCode::WRITABLE_ALIAS_OVERLAP,
                writable_field_alias::overlap_message(issue),
            ),
            AliasIssueKind::Unsupported => (
                "unsupported_writable_field_alias",
                "rejected_unsupported_writable_field_alias_v0",
                DiagnosticCode::UNSUPPORTED_WRITABLE_ALIAS,
                writable_field_alias::unsupported_message(issue),
            ),
        };
        statement.ownership_kind = ownership_kind;
        statement.target = Some(issue.alias_name.clone());
        statement.declaration = Some(format!("change {}", issue.source_place));
        statement.status = status;
        statement.reason = Some(issue.reason());
        statement.diagnostic_code = Some(code.as_str());
        let cause_key = issue.cause.key();
        assert_eq!(
            ownership_cause_projection(cause_key).code,
            code,
            "alias public projection must match its already selected cause"
        );
        statement.diagnostic_cause_key = Some(cause_key);
        statement.help = Some(format!(
            "{}. {}",
            message,
            writable_field_alias::issue_help(item_name, issue)
        ));
        statement.alias = Some(issue.alias_name.clone());
        statement.place = Some(issue.source_place.clone());
        statement.binding_span = Some(portable_span(&issue.binding_span));
        statement.last_use_span = Some(portable_span(&issue.last_use_span));
        statement.conflict_place = Some(issue.conflict_place.clone());
        statement.conflict_span = Some(portable_span(&issue.conflict_span));
    }
}

fn ownership_path_diagnostics(
    item_name: &str,
    statements: &[BodyStatement],
    ownership_facts: &LocalOwnershipFacts,
    resolver_calls: &[crate::resolve::ResolveCallOccurrenceSummary],
) -> BTreeMap<usize, PathDiagnostic> {
    let mut diagnostics = BTreeMap::new();
    let states = analyze_statement_range(
        item_name,
        statements,
        0,
        statements.len(),
        vec![PathState::default()],
        ownership_facts,
        resolver_calls,
        &mut diagnostics,
    );
    if let Some(exit_index) = last_non_close_statement(statements) {
        for state in states {
            record_missing_linear_diagnostics(
                item_name,
                statements,
                exit_index,
                "fallthrough",
                &state,
                &mut diagnostics,
            );
        }
    }
    diagnostics
}

#[allow(clippy::too_many_arguments)]
fn analyze_statement_range(
    item_name: &str,
    statements: &[BodyStatement],
    start: usize,
    end: usize,
    mut states: Vec<PathState>,
    ownership_facts: &LocalOwnershipFacts,
    resolver_calls: &[crate::resolve::ResolveCallOccurrenceSummary],
    diagnostics: &mut BTreeMap<usize, PathDiagnostic>,
) -> Vec<PathState> {
    let mut index = start;
    while index < end {
        let statement = &statements[index];
        if statement.kind == "block_close" {
            index += 1;
            continue;
        }
        if statement.kind == "if_header"
            && let Some(close) = matching_statement_close(statements, index)
            && close <= end
        {
            let true_states = states
                .iter()
                .cloned()
                .map(|mut state| {
                    state
                        .path
                        .push(format!("if line {} true", statement.span.line));
                    state
                })
                .collect::<Vec<_>>();
            let false_states = states
                .into_iter()
                .map(|mut state| {
                    state
                        .path
                        .push(format!("if line {} false", statement.span.line));
                    state
                })
                .collect::<Vec<_>>();
            let mut next_states = analyze_statement_range(
                item_name,
                statements,
                index + 1,
                close,
                true_states,
                ownership_facts,
                resolver_calls,
                diagnostics,
            );
            next_states.extend(false_states);
            states = next_states;
            index = close + 1;
            continue;
        }

        states = analyze_single_statement(
            item_name,
            statements,
            index,
            states,
            ownership_facts,
            resolver_calls,
            diagnostics,
        );
        if states.is_empty() {
            break;
        }
        index += 1;
    }
    states
}

fn analyze_single_statement(
    item_name: &str,
    statements: &[BodyStatement],
    index: usize,
    states: Vec<PathState>,
    ownership_facts: &LocalOwnershipFacts,
    resolver_calls: &[crate::resolve::ResolveCallOccurrenceSummary],
    diagnostics: &mut BTreeMap<usize, PathDiagnostic>,
) -> Vec<PathState> {
    let statement = &statements[index];
    let mut next_states = Vec::new();
    for mut state in states {
        if statement.status == "unsupported_v0" {
            next_states.push(state);
            continue;
        }

        let mut call_use_roots = BTreeSet::new();
        let mut resolver_consumed_roots = BTreeSet::new();
        let mut rejected = false;
        for resolver_call in resolver_calls
            .iter()
            .filter(|call| call.statement_index() == index)
        {
            for identifier_use in resolver_call.identifier_uses() {
                let root = first_resource(identifier_use.name());
                call_use_roots.insert(root.clone());
                if identifier_use.consumed() {
                    resolver_consumed_roots.insert(root.clone());
                }
                if let Some(move_site) = state.moved.get(&root) {
                    record_path_diagnostic(
                        diagnostics,
                        if identifier_use.consumed() && state.linear_resources.contains_key(&root) {
                            linear_double_consume_diagnostic(
                                item_name,
                                statements,
                                index,
                                &root,
                                move_site,
                                &state,
                                Some(resolver_call),
                            )
                        } else {
                            use_after_move_diagnostic(
                                item_name,
                                index,
                                &root,
                                move_site,
                                &statement.span,
                                &state,
                                Some(resolver_call),
                            )
                        },
                    );
                    rejected = true;
                    break;
                }
            }
            if rejected {
                break;
            }
        }
        if rejected {
            continue;
        }

        let mut consume_roots = consume_move_roots(statement);
        for root in resolver_consumed_roots {
            if !consume_roots.contains(&root) {
                consume_roots.push(root);
            }
        }
        for root in &consume_roots {
            if let Some(move_site) = state.moved.get(root) {
                record_path_diagnostic(
                    diagnostics,
                    if state.linear_resources.contains_key(root) {
                        linear_double_consume_diagnostic(
                            item_name, statements, index, root, move_site, &state, None,
                        )
                    } else {
                        use_after_move_diagnostic(
                            item_name,
                            index,
                            root,
                            move_site,
                            &statement.span,
                            &state,
                            None,
                        )
                    },
                );
                rejected = true;
                break;
            }
        }
        if rejected {
            continue;
        }

        for root in statement_roots(statement)
            .into_iter()
            .filter(|root| !call_use_roots.contains(root))
        {
            if let Some(move_site) = state.moved.get(&root) {
                record_path_diagnostic(
                    diagnostics,
                    use_after_move_diagnostic(
                        item_name,
                        index,
                        &root,
                        move_site,
                        &statement.span,
                        &state,
                        None,
                    ),
                );
                rejected = true;
                break;
            }
        }
        if rejected {
            continue;
        }

        if let Some((view_name, site)) = stale_field_view_use(statement, &state) {
            record_path_diagnostic(
                diagnostics,
                stale_field_view_diagnostic(item_name, statements, index, &view_name, site, &state),
            );
            continue;
        }

        let consume_action = consume_action(statement);
        for root in consume_roots {
            if ownership_facts.is_movable_root(&root) {
                state.moved.entry(root.clone()).or_insert_with(|| MoveSite {
                    span: portable_span(&statement.span),
                    kind: consume_action.clone(),
                });
                state.open_linear_roots.remove(&root);
            }
        }

        if let Some((root, type_text)) = linear_binding(statement) {
            state.linear_resources.insert(
                root.clone(),
                LinearResourceSite {
                    span: portable_span(&statement.span),
                    type_text,
                },
            );
            state.open_linear_roots.insert(root);
        }

        if let Some((view_name, source_place)) = field_view_binding(statement) {
            state.field_views.insert(
                view_name,
                FieldViewSite {
                    kind: ViewKind::Field,
                    source_place,
                    bound_span: portable_span(&statement.span),
                    invalidated_by: None,
                },
            );
        }

        if let Some((view_name, source_place)) = element_view_binding(statement) {
            state.field_views.insert(
                view_name,
                FieldViewSite {
                    kind: ViewKind::Element,
                    source_place,
                    bound_span: portable_span(&statement.span),
                    invalidated_by: None,
                },
            );
        }

        if let Some(target) = set_place_name(statement) {
            let target_root = first_resource(&target);
            let effective_target = ownership_facts
                .writable_aliases
                .get(&target_root)
                .map_or(target.as_str(), |binding| binding.source_place.as_str());
            if field_place::split_field_place(effective_target).is_some() {
                invalidate_path_field_views(&mut state, effective_target, &statement.span);
            }
        }
        if let Some(root) = list_append_change_root(statement) {
            invalidate_path_element_views(&mut state, &root, &statement.span);
        }

        if let Some(root) = returned_move_root(statement, ownership_facts) {
            state.moved.entry(root).or_insert_with(|| MoveSite {
                span: portable_span(&statement.span),
                kind: "return".to_string(),
            });
        }

        if matches!(statement.kind, "return" | "fail") {
            record_missing_linear_diagnostics(
                item_name,
                statements,
                index,
                statement.kind,
                &state,
                diagnostics,
            );
            continue;
        }

        next_states.push(state);
    }
    next_states
}

fn record_path_diagnostic(
    diagnostics: &mut BTreeMap<usize, PathDiagnostic>,
    diagnostic: PathDiagnostic,
) {
    diagnostics.entry(diagnostic.index).or_insert(diagnostic);
}

fn record_missing_linear_diagnostics(
    item_name: &str,
    statements: &[BodyStatement],
    index: usize,
    exit_kind: &str,
    state: &PathState,
    diagnostics: &mut BTreeMap<usize, PathDiagnostic>,
) {
    for root in &state.open_linear_roots {
        let Some(site) = state.linear_resources.get(root) else {
            continue;
        };
        record_path_diagnostic(
            diagnostics,
            PathDiagnostic {
                index,
                ownership_kind: "linear_resource_missing_consume",
                target: Some(root.clone()),
                status: "rejected_linear_resource_not_consumed_v0",
                reason: "linear_resource_must_be_consumed_exactly_once_on_every_path_v0",
                diagnostic_cause_key: crate::diagnostic_catalog::DiagnosticCauseKey::producer_owned(
                    112,
                ),
                help: linear_missing_help(
                    item_name,
                    root,
                    site,
                    &statements[index],
                    exit_kind,
                    state,
                ),
                resolver_call: None,
                use_after_move: None,
            },
        );
    }
}

fn use_after_move_diagnostic(
    item_name: &str,
    index: usize,
    target: &str,
    move_site: &MoveSite,
    use_site: &Span,
    state: &PathState,
    resolver_call: Option<&crate::resolve::ResolveCallOccurrenceSummary>,
) -> PathDiagnostic {
    PathDiagnostic {
        index,
        ownership_kind: "use_after_move",
        target: Some(target.to_string()),
        status: "rejected_use_after_move_v0",
        reason: "value_used_after_move_v0",
        diagnostic_cause_key: USE_AFTER_MOVE_CAUSE,
        help: path_move_help(item_name, target, move_site, state),
        resolver_call: resolver_call.cloned(),
        use_after_move: Some(UseAfterMoveFact {
            task_name: item_name.to_string(),
            moved_root: target.to_string(),
            move_site: move_site.span.clone(),
            use_site: portable_span(use_site),
            path: state.path.clone(),
            resolver_call: resolver_call.cloned(),
        }),
    }
}

fn stale_field_view_diagnostic(
    item_name: &str,
    statements: &[BodyStatement],
    index: usize,
    view_name: &str,
    site: &FieldViewSite,
    state: &PathState,
) -> PathDiagnostic {
    let (ownership_kind, status, reason, cause_key) = match site.kind {
        ViewKind::Field => (
            "stale_field_view_use",
            "rejected_stale_field_view_use_v0",
            "field_view_invalidated_by_exact_field_write_v0",
            crate::diagnostic_catalog::DiagnosticCauseKey::producer_owned(115),
        ),
        ViewKind::Element => (
            "stale_element_view_use",
            "rejected_stale_element_view_use_v0",
            "element_view_invalidated_by_list_growth_v0",
            crate::diagnostic_catalog::DiagnosticCauseKey::producer_owned(157),
        ),
    };
    PathDiagnostic {
        index,
        ownership_kind,
        target: Some(view_name.to_string()),
        status,
        reason,
        diagnostic_cause_key: cause_key,
        help: stale_field_view_help(item_name, view_name, site, &statements[index], state),
        resolver_call: None,
        use_after_move: None,
    }
}

fn linear_double_consume_diagnostic(
    item_name: &str,
    statements: &[BodyStatement],
    index: usize,
    target: &str,
    move_site: &MoveSite,
    state: &PathState,
    resolver_call: Option<&crate::resolve::ResolveCallOccurrenceSummary>,
) -> PathDiagnostic {
    PathDiagnostic {
        index,
        ownership_kind: "linear_resource_double_consume",
        target: Some(target.to_string()),
        status: "rejected_linear_resource_consumed_twice_v0",
        reason: "linear_resource_consumed_more_than_once_v0",
        diagnostic_cause_key: crate::diagnostic_catalog::DiagnosticCauseKey::producer_owned(113),
        help: linear_double_consume_help(item_name, target, move_site, &statements[index], state),
        resolver_call: resolver_call.cloned(),
        use_after_move: None,
    }
}

fn linear_binding(statement: &BodyStatement) -> Option<(String, String)> {
    if !matches!(statement.kind, "let_binding" | "mutable_binding") {
        return None;
    }
    let type_text = binding_annotation(statement)?;
    if !is_linear_resource_type(&type_text) {
        return None;
    }
    let root = binding_name(statement).map(|name| first_resource(&name))?;
    Some((root, type_text))
}

fn field_view_binding(statement: &BodyStatement) -> Option<(String, String)> {
    if statement.kind != "let_binding" {
        return None;
    }
    let view_name = binding_name(statement).map(|name| first_resource(&name))?;
    let source_place = field_view_source(binding_initializer(statement)?)?;
    Some((view_name, source_place.to_string()))
}

fn field_view_source(text: &str) -> Option<&str> {
    let source = strip_keyword(text.trim(), "borrow")?;
    field_place::split_field_place(source)
        .is_some()
        .then_some(source)
}

fn element_view_binding(statement: &BodyStatement) -> Option<(String, String)> {
    if statement.kind != "let_binding" {
        return None;
    }
    let view_name = binding_name(statement).map(|name| first_resource(&name))?;
    let source_place = element_view_source(binding_initializer(statement)?)?;
    Some((view_name, source_place.to_string()))
}

fn element_view_source(text: &str) -> Option<&str> {
    let source = strip_keyword(text.trim(), "borrow")?;
    element_place::split_element_place(source)
        .is_some()
        .then_some(source)
}

fn binding_annotation(statement: &BodyStatement) -> Option<String> {
    if !matches!(statement.kind, "let_binding" | "mutable_binding") {
        return None;
    }
    let keyword = if statement.kind == "let_binding" {
        "let"
    } else {
        "change"
    };
    let rest = strip_keyword(&statement.text, keyword)?;
    let left = rest.split_once('=').map(|(left, _value)| left.trim())?;
    let (_name, type_text) = left.split_once(':')?;
    let type_text = type_text.trim();
    if type_text.is_empty() {
        None
    } else {
        Some(type_text.to_string())
    }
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

fn consume_action(statement: &BodyStatement) -> String {
    expression_text_for_statement(statement)
        .and_then(call_callee_name)
        .unwrap_or_else(|| "consume_argument".to_string())
}

fn call_callee_name(text: &str) -> Option<String> {
    let (callee, _args) = text.trim().split_once('(')?;
    let callee = callee.trim();
    if callee.is_empty()
        || !callee
            .chars()
            .all(|ch| ch.is_ascii_alphanumeric() || ch == '_' || ch == '.')
    {
        None
    } else {
        Some(first_resource(callee))
    }
}

fn matching_statement_close(statements: &[BodyStatement], open: usize) -> Option<usize> {
    let mut depth = 0usize;
    for (index, statement) in statements.iter().enumerate().skip(open) {
        if statement.text.ends_with('{') {
            depth = depth.saturating_add(1);
        }
        if statement.kind == "block_close" {
            depth = depth.saturating_sub(1);
            if depth == 0 {
                return Some(index);
            }
        }
    }
    None
}

fn last_non_close_statement(statements: &[BodyStatement]) -> Option<usize> {
    statements
        .iter()
        .enumerate()
        .rev()
        .find(|(_index, statement)| statement.kind != "block_close")
        .map(|(index, _statement)| index)
}

fn format_path(path: &[String]) -> String {
    if path.is_empty() {
        "straight-line path".to_string()
    } else {
        path.join(" -> ")
    }
}

fn stale_field_view_help(
    item_name: &str,
    view_name: &str,
    site: &FieldViewSite,
    statement: &BodyStatement,
    state: &PathState,
) -> String {
    let Some(invalidation) = &site.invalidated_by else {
        return format!(
            "Fix task {item_name} on {}: view {view_name} has no recorded invalidation; re-borrow after changes or bind a value copy before the change.",
            format_path(&state.path)
        );
    };
    match (site.kind, invalidation.kind) {
        (ViewKind::Field, ViewInvalidationKind::FieldWrite) => format!(
            "Fix task {item_name} on {}: {view_name} borrowed {} at {}:{}:{}, but {} was written at {}:{}:{} before the use at {}:{}:{}; re-borrow after the write or copy the field value before the write.",
            format_path(&state.path),
            site.source_place,
            site.bound_span.file,
            site.bound_span.line,
            site.bound_span.column,
            site.source_place,
            invalidation.span.file,
            invalidation.span.line,
            invalidation.span.column,
            statement.span.file,
            statement.span.line,
            statement.span.column
        ),
        (ViewKind::Element, ViewInvalidationKind::ListAppend) => {
            let root = first_resource(&site.source_place);
            format!(
                "Fix task {item_name} on {}: {view_name} borrowed {} at {}:{}:{}, but list_append grew {root} at {}:{}:{} before the use at {}:{}:{}; re-borrow after the append or copy the element value before the append.",
                format_path(&state.path),
                site.source_place,
                site.bound_span.file,
                site.bound_span.line,
                site.bound_span.column,
                invalidation.span.file,
                invalidation.span.line,
                invalidation.span.column,
                statement.span.file,
                statement.span.line,
                statement.span.column
            )
        }
        _ => format!(
            "Fix task {item_name} on {}: {view_name} borrowed {} at {}:{}:{}, but the source changed at {}:{}:{} before the use at {}:{}:{}; re-borrow after the change or copy the value first.",
            format_path(&state.path),
            site.source_place,
            site.bound_span.file,
            site.bound_span.line,
            site.bound_span.column,
            invalidation.span.file,
            invalidation.span.line,
            invalidation.span.column,
            statement.span.file,
            statement.span.line,
            statement.span.column
        ),
    }
}
fn path_move_help(
    item_name: &str,
    target: &str,
    move_site: &MoveSite,
    state: &PathState,
) -> String {
    format!(
        "Fix task {item_name} on {}: {target} was moved by {} at {}:{}:{}; use it before that move or create a fresh owned value.",
        format_path(&state.path),
        move_site.kind,
        move_site.span.file,
        move_site.span.line,
        move_site.span.column
    )
}

fn linear_missing_help(
    item_name: &str,
    target: &str,
    site: &LinearResourceSite,
    exit_statement: &BodyStatement,
    exit_kind: &str,
    state: &PathState,
) -> String {
    format!(
        "Fix task {item_name} on {}: linear resource {target} declared as {} at {}:{}:{} reaches {exit_kind} at {}:{}:{} without commit, rollback, close, or transfer; consume it exactly once before leaving this path.",
        format_path(&state.path),
        site.type_text,
        site.span.file,
        site.span.line,
        site.span.column,
        exit_statement.span.file,
        exit_statement.span.line,
        exit_statement.span.column
    )
}

fn linear_double_consume_help(
    item_name: &str,
    target: &str,
    move_site: &MoveSite,
    statement: &BodyStatement,
    state: &PathState,
) -> String {
    format!(
        "Fix task {item_name} on {}: linear resource {target} was already consumed by {} at {}:{}:{} before the second consume at {}:{}:{}; keep exactly one commit, rollback, close, or transfer on each path.",
        format_path(&state.path),
        move_site.kind,
        move_site.span.file,
        move_site.span.line,
        move_site.span.column,
        statement.span.file,
        statement.span.line,
        statement.span.column
    )
}

fn boundary_checks(
    item: &Item,
    declarations: &OwnershipDeclarations,
    ownership_facts: &LocalOwnershipFacts,
    body_statements: &[BodyStatement],
    ownership_statements: &[OwnershipStatement],
) -> Vec<OwnershipBoundaryCheck> {
    let mut checks = Vec::new();
    let item_span = portable_span(item.span());
    for duplicate in &ownership_facts.duplicate_locals {
        checks.push(boundary_check(
            "local_place_names_unique",
            &item_span,
            "rejected_duplicate_local_place_v0",
            Some("duplicate_local_place_would_hide_ownership_identity_v0"),
        ));
        let _ = duplicate;
    }

    if !declarations.trusts.is_empty() {
        checks.push(boundary_check(
            "trust_requires_protects",
            &item_span,
            if declarations.protects.is_empty() {
                "rejected_trust_without_protects_v0"
            } else {
                "accepted_trust_boundary_has_protects_v0"
            },
            if declarations.protects.is_empty() {
                Some("trusts_section_requires_visible_protects_section")
            } else {
                None
            },
        ));
    }

    if has_security_sensitive_ownership(declarations, body_statements) {
        checks.push(boundary_check(
            "security_ownership_requires_protects",
            &item_span,
            if declarations.protects.is_empty() {
                "rejected_security_ownership_without_protects_v0"
            } else {
                "accepted_security_ownership_has_protects_v0"
            },
            if declarations.protects.is_empty() {
                Some("security_sensitive_ownership_requires_protects_section")
            } else {
                None
            },
        ));
    }

    for avoid in &declarations.avoids {
        if let Some(reason) = avoid_contradiction(&avoid.text, ownership_statements) {
            checks.push(boundary_check(
                "avoids_not_contradicted",
                &avoid.span,
                "rejected_avoids_contradicted_v0",
                Some(reason),
            ));
        }
    }

    checks
}

fn return_dependency_facts(
    item: &Item,
    ownership_facts: &LocalOwnershipFacts,
    body_statements: &[BodyStatement],
) -> Vec<OwnershipReturnDependency> {
    let Some((item_name, result, item_span)) = item_return_annotation(item) else {
        return Vec::new();
    };
    let Some(dependency) = return_dependency::parse_return_dependency(result) else {
        return Vec::new();
    };

    vec![return_dependency_fact(
        item_name,
        &dependency,
        item_span,
        ownership_facts,
        body_statements,
    )]
}

fn return_dependency_fact(
    item_name: &str,
    dependency: &ReturnDependency,
    item_span: &Span,
    ownership_facts: &LocalOwnershipFacts,
    body_statements: &[BodyStatement],
) -> OwnershipReturnDependency {
    let returned_roots = returned_roots(body_statements);
    let (source_kind, status, reason, span, diagnostic_code, diagnostic_cause, help) =
        if !return_dependency::is_bare_source_name(&dependency.source) {
            (
                "internal_reference",
                "rejected_return_dependency_internal_reference_v0",
                Some("internal_reference_return_dependency_not_implemented_v0"),
                portable_span(item_span),
                Some(DiagnosticCode::RETURN_DEPENDENCY_NOT_PARAMETER),
                Some(crate::diagnostic_catalog::DiagnosticCauseKey::producer_owned(150)),
                Some(return_dependency_help(item_name, &dependency.source)),
            )
        } else if ownership_facts.parameters.contains_key(&dependency.source) {
            return_dependency_parameter_status(
                item_name,
                dependency,
                item_span,
                ownership_facts,
                &returned_roots,
            )
        } else if ownership_facts.is_local_root(&dependency.source) {
            (
                "local",
                "rejected_return_dependency_local_v0",
                Some("returned_view_cannot_depend_on_local_place_v0"),
                portable_span(item_span),
                Some(DiagnosticCode::RETURN_DEPENDENCY_NOT_PARAMETER),
                Some(crate::diagnostic_catalog::DiagnosticCauseKey::producer_owned(151)),
                Some(return_dependency_help(item_name, &dependency.source)),
            )
        } else {
            (
                "unknown",
                "rejected_return_dependency_unknown_source_v0",
                Some("return_dependency_source_must_name_parameter_v0"),
                portable_span(item_span),
                Some(DiagnosticCode::RETURN_DEPENDENCY_NOT_PARAMETER),
                Some(crate::diagnostic_catalog::DiagnosticCauseKey::producer_owned(114)),
                Some(return_dependency_help(item_name, &dependency.source)),
            )
        };

    OwnershipReturnDependency {
        id: prefixed_id(
            "hum_ownership_return_dependency",
            &format!("{item_name}_{}_{}", dependency.source, span.line),
        ),
        semantic_id: String::new(),
        span,
        result_type: dependency.result_type.clone(),
        source: dependency.source.clone(),
        source_kind,
        status,
        reason,
        diagnostic_code: diagnostic_code.map(DiagnosticCode::as_str),
        diagnostic_cause_key: diagnostic_code
            .zip(diagnostic_cause)
            .map(|(code, cause_key)| {
                assert_eq!(
                    ownership_cause_projection(cause_key).code,
                    code,
                    "return-dependency public projection must match its already selected cause"
                );
                cause_key
            }),
        diagnostic_occurrence: None,
        help,
    }
}

fn seal_statement_occurrence(statement: &mut OwnershipStatement) {
    let Some(cause_key) = statement.diagnostic_cause_key else {
        return;
    };
    let cause = ownership_cause_projection(cause_key);
    let code = cause.code;
    assert_eq!(
        statement.diagnostic_code,
        Some(code.as_str()),
        "ownership public code must validate after opaque cause selection"
    );
    let reason = statement
        .reason
        .expect("ownership producer cause requires a detail reason");
    let mut relationship_route = vec![
        format!("semantic_statement={}", statement.semantic_id),
        format!("ownership_relationship={}", statement.ownership_kind),
    ];
    if let Some(resolver_call) = &statement.resolver_call {
        relationship_route.extend(resolver_call.relationship_route());
    }
    let identity = DiagnosticOccurrence::semantic_relationship_identity(
        cause.origin_kind,
        cause.route_kind,
        statement.semantic_id.clone(),
        relationship_route,
    );
    let public_projection = if cause_key == USE_AFTER_MOVE_CAUSE {
        let fact = statement
            .use_after_move
            .as_ref()
            .expect("H0801 producer must carry its structured move/use fact");
        Diagnostic::error(
            code,
            format!("value `{}` was used after it was moved", fact.moved_root),
            Some(fact.use_site.clone()),
        )
        .with_help(format!(
            "Fix task `{}`: `{}` moved at {}:{}:{}; use it before that move or create a fresh owned value.",
            fact.task_name,
            fact.moved_root,
            fact.move_site.file,
            fact.move_site.line,
            fact.move_site.column
        ))
    } else {
        Diagnostic::error(code, reason, Some(statement.span.clone())).with_help(
            statement
                .help
                .clone()
                .unwrap_or_else(|| "Repair the rejected ownership relationship.".to_string()),
        )
    };
    let mut occurrence = DiagnosticOccurrence::registered(cause, identity, public_projection)
        .expect("ownership occurrence must seal at its semantic producer");
    if let Some(resolver_call) = &statement.resolver_call {
        occurrence = occurrence
            .with_resolver_call(resolver_call)
            .expect("ownership occurrence must carry its exact resolver call");
    }
    statement.diagnostic_occurrence = Some(occurrence);
}

fn seal_return_dependency_occurrence(dependency: &mut OwnershipReturnDependency) {
    let Some(cause_key) = dependency.diagnostic_cause_key else {
        return;
    };
    let cause = ownership_cause_projection(cause_key);
    let code = cause.code;
    assert_eq!(
        dependency.diagnostic_code,
        Some(code.as_str()),
        "return-dependency public code must validate after opaque cause selection"
    );
    let reason = dependency
        .reason
        .expect("return-dependency cause requires a detail reason");
    let identity = DiagnosticOccurrence::semantic_relationship_identity(
        cause.origin_kind,
        cause.route_kind,
        dependency.semantic_id.clone(),
        vec![
            format!("semantic_dependency={}", dependency.semantic_id),
            "ownership_relationship=return_dependency".to_string(),
        ],
    );
    dependency.diagnostic_occurrence = Some(
        DiagnosticOccurrence::registered(
            cause,
            identity,
            Diagnostic::error(code, reason, Some(dependency.span.clone())).with_help(
                dependency.help.clone().unwrap_or_else(|| {
                    "Return only a supported parameter-rooted view.".to_string()
                }),
            ),
        )
        .expect("return-dependency occurrence must seal at its semantic producer"),
    );
}

type ReturnDependencyParameterStatus = (
    &'static str,
    &'static str,
    Option<&'static str>,
    Span,
    Option<DiagnosticCode>,
    Option<crate::diagnostic_catalog::DiagnosticCauseKey>,
    Option<String>,
);

fn return_dependency_parameter_status(
    item_name: &str,
    dependency: &ReturnDependency,
    item_span: &Span,
    ownership_facts: &LocalOwnershipFacts,
    returned_roots: &[ReturnedRoot],
) -> ReturnDependencyParameterStatus {
    let mut accepted_status = "accepted_return_dependency_parameter_v0";
    for returned in returned_roots {
        match returned.root.as_deref() {
            Some(root) if root == dependency.source => {
                if returned.derivation == "closed_view_derivation" {
                    accepted_status = "accepted_return_dependency_closed_view_derivation_v0";
                }
            }
            Some(root) if ownership_facts.is_local_root(root) => {
                return (
                    "parameter",
                    "rejected_return_dependency_returned_local_v0",
                    Some("returned_view_expression_uses_local_place_v0"),
                    portable_span(&returned.span),
                    Some(DiagnosticCode::RETURN_DEPENDENCY_NOT_PARAMETER),
                    Some(crate::diagnostic_catalog::DiagnosticCauseKey::producer_owned(152)),
                    Some(return_dependency_help(item_name, &dependency.source)),
                );
            }
            Some(_) => {
                return (
                    "parameter",
                    "rejected_return_dependency_source_mismatch_v0",
                    Some("returned_view_expression_does_not_match_from_source_v0"),
                    portable_span(&returned.span),
                    Some(DiagnosticCode::RETURN_DEPENDENCY_NOT_PARAMETER),
                    Some(crate::diagnostic_catalog::DiagnosticCauseKey::producer_owned(153)),
                    Some(return_dependency_help(item_name, &dependency.source)),
                );
            }
            None => {
                return (
                    "parameter",
                    "rejected_return_dependency_complex_expression_v0",
                    Some(returned.reason),
                    portable_span(&returned.span),
                    Some(DiagnosticCode::RETURN_DEPENDENCY_NOT_PARAMETER),
                    Some(returned.cause_key),
                    Some(return_dependency_help(item_name, &dependency.source)),
                );
            }
        }
    }

    (
        "parameter",
        accepted_status,
        None,
        portable_span(item_span),
        None,
        None,
        None,
    )
}

struct ReturnedRoot {
    root: Option<String>,
    span: Span,
    derivation: &'static str,
    reason: &'static str,
    cause_key: crate::diagnostic_catalog::DiagnosticCauseKey,
}

fn returned_roots(body_statements: &[BodyStatement]) -> Vec<ReturnedRoot> {
    body_statements
        .iter()
        .filter(|statement| statement.kind == "return")
        .map(|statement| {
            let expression = expression_text_for_statement(statement).unwrap_or("");
            if let Some(root) = bare_place_root(expression) {
                return ReturnedRoot {
                    root: Some(root),
                    span: statement.span.clone(),
                    derivation: "bare_place",
                    reason: "returned_view_expression_not_bare_place_v0",
                    cause_key: crate::diagnostic_catalog::DiagnosticCauseKey::producer_owned(155),
                };
            }
            if let Some(root) = return_dependency::closed_view_derivation_source(expression) {
                return ReturnedRoot {
                    root: Some(root),
                    span: statement.span.clone(),
                    derivation: "closed_view_derivation",
                    reason: "returned_view_expression_not_closed_view_derivation_v0",
                    cause_key: crate::diagnostic_catalog::DiagnosticCauseKey::producer_owned(156),
                };
            }
            ReturnedRoot {
                root: None,
                span: statement.span.clone(),
                derivation: "unknown",
                reason: if return_dependency::is_closed_view_derivation_expression(expression) {
                    "returned_view_expression_has_no_visible_source_root_v0"
                } else {
                    "returned_view_expression_not_closed_view_derivation_v0"
                },
                cause_key: if return_dependency::is_closed_view_derivation_expression(expression) {
                    crate::diagnostic_catalog::DiagnosticCauseKey::producer_owned(154)
                } else {
                    crate::diagnostic_catalog::DiagnosticCauseKey::producer_owned(156)
                },
            }
        })
        .collect()
}

fn item_return_annotation(item: &Item) -> Option<(&str, &str, &Span)> {
    match item {
        Item::Task(task) => task
            .result
            .as_deref()
            .map(|result| (task.name.as_str(), result, &task.span)),
        _ => None,
    }
}

fn return_dependency_help(item_name: &str, source: &str) -> String {
    format!(
        "Fix task `{item_name}`: returned-view `from` source `{source}` must name a task parameter, and returns must visibly return that parameter or a closed-set view derivation such as `slice_until(source, separator)`; locals, internal references, and non-closed derivation chains remain rejected."
    )
}

fn boundary_check(
    check: &'static str,
    span: &Span,
    status: &'static str,
    reason: Option<&'static str>,
) -> OwnershipBoundaryCheck {
    OwnershipBoundaryCheck {
        id: prefixed_id(
            "hum_ownership_boundary",
            &format!("{}_{}_{}", check, span.line, span.column),
        ),
        span: portable_span(span),
        check,
        status,
        reason,
    }
}

fn collect_declarations(sections: &[Section]) -> OwnershipDeclarations {
    OwnershipDeclarations {
        uses: declared_facts(sections, "uses"),
        changes: declared_facts(sections, "changes"),
        failures: declared_facts(sections, "fails when"),
        allocations: declared_facts(sections, "allocates"),
        avoids: declared_facts(sections, "avoids"),
        protects: declared_facts(sections, "protects"),
        trusts: declared_facts(sections, "trusts"),
    }
}

fn declared_facts(sections: &[Section], name: &'static str) -> Vec<DeclaredFact> {
    sections
        .iter()
        .filter(|section| section.name == name)
        .flat_map(|section| {
            section.lines.iter().filter_map(move |line| {
                let text = line.text.trim();
                if !is_meaningful_line_text(text) {
                    return None;
                }
                Some(DeclaredFact {
                    section: name,
                    text: text.to_string(),
                    resource: first_resource(text),
                    span: portable_span(&line.span),
                })
            })
        })
        .collect()
}

impl LocalOwnershipFacts {
    fn is_local_root(&self, root: &str) -> bool {
        self.immutable_locals.contains(root)
            || self.mutable_locals.contains(root)
            || self.writable_aliases.contains_key(root)
    }

    fn is_movable_root(&self, root: &str) -> bool {
        self.immutable_locals.contains(root)
            || self.mutable_locals.contains(root)
            || self
                .parameters
                .get(root)
                .is_some_and(|permission| *permission == ParamPermission::Consume)
    }
}

enum WritableAliasAuthority {
    Accepted(String),
    Borrow,
    Immutable,
    Unknown,
}

fn writable_alias_authority(
    facts: &LocalOwnershipFacts,
    binding: &AliasBinding,
) -> WritableAliasAuthority {
    if let Some(permission) = facts.parameters.get(&binding.owner_root) {
        return match permission {
            ParamPermission::Borrow => WritableAliasAuthority::Borrow,
            ParamPermission::Change | ParamPermission::Consume => {
                WritableAliasAuthority::Accepted(permission.as_str().to_string())
            }
        };
    }
    if facts.mutable_locals.contains(&binding.owner_root) {
        return WritableAliasAuthority::Accepted("change".to_string());
    }
    if facts.immutable_locals.contains(&binding.owner_root) {
        return WritableAliasAuthority::Immutable;
    }
    WritableAliasAuthority::Unknown
}

fn local_ownership_facts(
    item: &Item,
    statements: &[BodyStatement],
    alias_analysis: &AliasAnalysis,
) -> LocalOwnershipFacts {
    let mut facts = LocalOwnershipFacts::default();
    for parameter in item_parameters(item) {
        facts
            .parameters
            .insert(first_resource(&parameter.name), parameter.permission);
    }

    let mut seen = BTreeSet::new();
    let mut scope = Vec::<usize>::new();
    let mut next_scope = 0usize;
    for statement in statements {
        if statement.kind == "block_close" {
            scope.pop();
        }
        if !matches!(statement.kind, "let_binding" | "mutable_binding") {
            if statement.text.ends_with('{') {
                scope.push(next_scope);
                next_scope += 1;
            }
            continue;
        }
        let Some(name) = binding_name(statement) else {
            continue;
        };
        let name = first_resource(&name);
        if !seen.insert((scope.clone(), name.clone())) {
            facts.duplicate_locals.insert(name.clone());
        }
        if let Some(binding) = alias_analysis
            .bindings
            .iter()
            .find(|binding| binding.name == name)
        {
            facts.writable_aliases.insert(name, binding.clone());
        } else if statement.kind == "mutable_binding" {
            facts.mutable_locals.insert(name);
        } else {
            facts.immutable_locals.insert(name);
        }
    }

    facts
}

fn item_parameters(item: &Item) -> Vec<&crate::ast::Param> {
    match item {
        Item::Task(task) => task.params.iter().collect(),
        Item::Test(test) => test.params.iter().collect(),
        _ => Vec::new(),
    }
}

fn moved_value_use<'a>(
    statement: &BodyStatement,
    move_tracker: &'a MoveTracker,
) -> Option<(String, &'a MoveSite)> {
    for root in statement_roots(statement) {
        if let Some(move_site) = move_tracker.moved.get(&root) {
            return Some((root, move_site));
        }
    }
    None
}

fn stale_field_view_use<'a>(
    statement: &BodyStatement,
    state: &'a PathState,
) -> Option<(String, &'a FieldViewSite)> {
    let expression = expression_text_for_statement(statement)?;
    for token in identifier_tokens(expression) {
        let root = first_resource(&token);
        if let Some(site) = state.field_views.get(&root)
            && site.invalidated_by.is_some()
        {
            return Some((root, site));
        }
    }
    None
}

fn invalidate_path_field_views(state: &mut PathState, target: &str, span: &Span) {
    for site in state.field_views.values_mut() {
        if site.kind == ViewKind::Field
            && site.source_place == target
            && site.invalidated_by.is_none()
        {
            site.invalidated_by = Some(ViewInvalidation {
                span: portable_span(span),
                kind: ViewInvalidationKind::FieldWrite,
            });
        }
    }
}

fn invalidate_path_element_views(state: &mut PathState, root: &str, span: &Span) {
    for site in state.field_views.values_mut() {
        if site.kind == ViewKind::Element
            && first_resource(&site.source_place) == root
            && site.invalidated_by.is_none()
        {
            site.invalidated_by = Some(ViewInvalidation {
                span: portable_span(span),
                kind: ViewInvalidationKind::ListAppend,
            });
        }
    }
}

fn list_append_change_root(statement: &BodyStatement) -> Option<String> {
    let expression = expression_text_for_statement(statement)?.trim();
    let args = expression.strip_prefix("list_append(")?.strip_suffix(')')?;
    let (first, _second) = args.split_once(',')?;
    let list_place = strip_keyword(first.trim(), "change")?;
    Some(first_resource(list_place))
}
fn record_statement_moves(
    statement: &BodyStatement,
    ownership_facts: &LocalOwnershipFacts,
    move_tracker: &mut MoveTracker,
) {
    for root in consume_move_roots(statement) {
        if ownership_facts.is_movable_root(&root) {
            move_tracker.moved.entry(root).or_insert_with(|| MoveSite {
                span: portable_span(&statement.span),
                kind: "consume_argument".to_string(),
            });
        }
    }

    if let Some(root) = returned_move_root(statement, ownership_facts) {
        move_tracker.moved.entry(root).or_insert_with(|| MoveSite {
            span: portable_span(&statement.span),
            kind: "return".to_string(),
        });
    }
}

fn statement_roots(statement: &BodyStatement) -> Vec<String> {
    let mut roots = Vec::new();
    if let Some(expression) = expression_text_for_statement(statement) {
        roots.extend(identifier_roots(expression));
    }
    if statement.kind == "set_place"
        && let Some(target) = set_place_name(statement)
    {
        roots.push(first_resource(&target));
    }
    roots
}

fn consume_move_roots(statement: &BodyStatement) -> Vec<String> {
    expression_text_for_statement(statement)
        .map(consume_roots)
        .unwrap_or_default()
}

fn first_consume_move_root(expression: &str) -> Option<String> {
    consume_roots(expression).into_iter().next()
}

fn consume_roots(expression: &str) -> Vec<String> {
    let tokens = identifier_tokens(expression);
    let mut roots = Vec::new();
    for index in 0..tokens.len() {
        if tokens[index] == "consume"
            && let Some(next) = tokens.get(index + 1)
        {
            roots.push(first_resource(next));
        }
    }
    roots
}

fn returned_move_root(
    statement: &BodyStatement,
    ownership_facts: &LocalOwnershipFacts,
) -> Option<String> {
    if statement.kind != "return" {
        return None;
    }
    let expression = expression_text_for_statement(statement)?;
    let root = bare_place_root(expression)?;
    ownership_facts.is_movable_root(&root).then_some(root)
}

fn bare_place_root(expression: &str) -> Option<String> {
    let expression = expression.trim();
    if expression.is_empty()
        || expression.contains('(')
        || expression.contains(' ')
        || expression.starts_with('"')
    {
        return None;
    }
    let root = first_resource(expression);
    if root
        .chars()
        .next()
        .is_some_and(|ch| ch.is_ascii_lowercase() || ch == '_')
    {
        Some(root)
    } else {
        None
    }
}

fn identifier_roots(expression: &str) -> Vec<String> {
    identifier_tokens(expression)
        .into_iter()
        .filter(|token| {
            !matches!(
                token.as_str(),
                "borrow" | "change" | "consume" | "true" | "false"
            )
        })
        .filter(|token| {
            token
                .chars()
                .next()
                .is_some_and(|ch| ch.is_ascii_lowercase() || ch == '_')
        })
        .map(|token| first_resource(&token))
        .collect()
}

fn identifier_tokens(expression: &str) -> Vec<String> {
    let mut tokens = Vec::new();
    let mut current = String::new();
    let mut in_string = false;
    for ch in expression.chars() {
        if ch == '"' {
            in_string = !in_string;
            if !current.is_empty() {
                tokens.push(current.clone());
                current.clear();
            }
            continue;
        }
        if in_string {
            continue;
        }
        if ch.is_ascii_alphanumeric() || ch == '_' || ch == '.' {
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

fn move_help(item_name: &str, target: &str, move_site: &MoveSite) -> String {
    format!(
        "Fix task `{item_name}`: `{target}` was moved by {} at {}:{}:{}; use it before that move or create a fresh owned value.",
        move_site.kind, move_site.span.file, move_site.span.line, move_site.span.column
    )
}

fn borrow_mutation_help(
    item_name: &str,
    target: &str,
    root: &str,
    statement: &BodyStatement,
) -> String {
    format!(
        "Fix task `{item_name}`: `{target}` writes through borrowed parameter `{root}` at {}:{}:{}; mark the parameter `change`, copy into a `change` local, or remove the `set`.",
        statement.span.file, statement.span.line, statement.span.column
    )
}

fn expression_text_for_statement(statement: &BodyStatement) -> Option<&str> {
    match statement.kind {
        "return" => strip_keyword(&statement.text, "return"),
        "fail" => strip_keyword(&statement.text, "fail"),
        "let_binding" => binding_initializer(statement),
        "mutable_binding" => binding_initializer(statement),
        "set_place" => statement
            .text
            .split_once('=')
            .map(|(_place, value)| value.trim()),
        "if_header" => header_body(&statement.text, "if"),
        "while_header" => header_body(&statement.text, "while"),
        "for_each_header" => header_body(&statement.text, "for each"),
        "for_index_header" => header_body(&statement.text, "for index"),
        "record_field_initializer" => statement
            .text
            .split_once(':')
            .map(|(_field, value)| value.trim()),
        "test_expectation" => strip_keyword(&statement.text, "expect"),
        _ => None,
    }
}

fn binding_initializer(statement: &BodyStatement) -> Option<&str> {
    if !matches!(statement.kind, "let_binding" | "mutable_binding") {
        return None;
    }
    statement
        .text
        .split_once('=')
        .map(|(_left, value)| value.trim())
}

fn binding_name(statement: &BodyStatement) -> Option<String> {
    if !matches!(statement.kind, "let_binding" | "mutable_binding") {
        return None;
    }
    let keyword = if statement.kind == "let_binding" {
        "let"
    } else {
        "change"
    };
    let rest = strip_keyword(&statement.text, keyword)?;
    let left = rest.split_once('=').map(|(left, _value)| left.trim())?;
    let name = left.split_once(':').map_or(left, |(name, _type_text)| name);
    let name = name.trim();
    if name.is_empty() {
        None
    } else {
        Some(name.to_string())
    }
}

fn set_place_name(statement: &BodyStatement) -> Option<String> {
    let rest = strip_keyword(&statement.text, "set")?;
    let (place, _value) = rest.split_once('=')?;
    let place = place.trim();
    if place.is_empty() {
        None
    } else {
        Some(place.to_string())
    }
}

fn save_target(text: &str) -> Option<&str> {
    let rest = strip_keyword(text, "save")?;
    let (_value, target) = rest.split_once(" in ")?;
    let target = target.trim();
    if target.is_empty() {
        None
    } else {
        Some(target)
    }
}

/// Blanks Hum text-literal spans (quotes included) with spaces, mirroring the
/// lexer's own literal state machine (`Parser::find_matching_close`): `"`
/// toggles quoted, a backslash inside quotes arms the escaped flag (exactly odd/even
/// backslash-run parity), and literals are line-scoped — an unterminated quote
/// shields to end of line. Spaces keep executable text after literals intact
/// while removing literal contents from lexical matching.
fn blank_string_literal_spans(text: &str) -> String {
    let mut blanked = String::with_capacity(text.len());
    let mut quoted = false;
    let mut escaped = false;
    for ch in text.chars() {
        if ch == '\n' {
            quoted = false;
            escaped = false;
            blanked.push(ch);
            continue;
        }
        if quoted {
            if escaped {
                escaped = false;
            } else if ch == '\\' {
                escaped = true;
            } else if ch == '"' {
                quoted = false;
            }
            blanked.push(' ');
            continue;
        }
        if ch == '"' {
            quoted = true;
            blanked.push(' ');
            continue;
        }
        blanked.push(ch);
    }
    blanked
}

fn first_ambient_resource(text: &str) -> Option<String> {
    let shielded = blank_string_literal_spans(text);
    let lowered = shielded.to_ascii_lowercase();
    AMBIENT_READ_ROOTS
        .iter()
        .find(|root| contains_word_or_path(&lowered, root))
        .map(|root| root.to_string())
}

fn has_security_sensitive_ownership(
    declarations: &OwnershipDeclarations,
    body_statements: &[BodyStatement],
) -> bool {
    declarations.uses.iter().any(|fact| {
        SECURITY_SENSITIVE_ROOTS
            .iter()
            .any(|root| fact.resource == *root || fact.text.to_ascii_lowercase().contains(root))
    }) || body_statements.iter().any(|statement| {
        let lowered = statement.text.to_ascii_lowercase();
        SECURITY_SENSITIVE_ROOTS
            .iter()
            .any(|root| contains_word_or_path(&lowered, root))
    })
}

fn avoid_contradiction(
    avoid_text: &str,
    ownership_statements: &[OwnershipStatement],
) -> Option<&'static str> {
    let lowered = avoid_text.to_ascii_lowercase();
    for statement in ownership_statements {
        if statement.ownership_kind == "no_ownership_transfer" && lowered.contains("fail") {
            return Some("avoids_failure_but_body_can_fail_v0");
        }
        if let Some(target) = &statement.target {
            let target = target.to_ascii_lowercase();
            if !target.is_empty() && lowered.contains(&target) {
                return Some("avoids_named_resource_but_body_uses_it_v0");
            }
        }
    }
    None
}

fn declares_resource(facts: &[DeclaredFact], target: &str) -> bool {
    let target = target.to_ascii_lowercase();
    facts.iter().any(|fact| {
        fact.resource == target || fact.text.to_ascii_lowercase().contains(target.as_str())
    })
}

fn contains_word_or_path(text: &str, needle: &str) -> bool {
    text.split(|ch: char| !(ch.is_ascii_alphanumeric() || ch == '_' || ch == '.'))
        .any(|part| {
            part == needle
                || part
                    .split_once('.')
                    .is_some_and(|(root, _rest)| root == needle)
        })
}

fn first_resource(text: &str) -> String {
    let token = text
        .split_whitespace()
        .next()
        .unwrap_or(text)
        .trim_matches(|ch: char| ch == ',' || ch == '.');
    token
        .split(['.', '['])
        .next()
        .unwrap_or(token)
        .to_ascii_lowercase()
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

fn item_status(
    statements: &[OwnershipStatement],
    return_dependencies: &[OwnershipReturnDependency],
    boundary_checks: &[OwnershipBoundaryCheck],
    blocked: bool,
) -> &'static str {
    if blocked {
        "blocked_by_prior_errors"
    } else if statements.iter().any(is_rejected_statement)
        || return_dependencies
            .iter()
            .any(is_rejected_return_dependency)
        || boundary_checks.iter().any(is_rejected_boundary_check)
    {
        "ownership_errors_v0"
    } else if statements.iter().any(is_unchecked_statement) {
        "blocked_by_unchecked_ownership_facts_v0"
    } else {
        "recognized_core_ownership_facts_checked_v0"
    }
}

fn is_rejected_statement(statement: &OwnershipStatement) -> bool {
    statement.status.starts_with("rejected_")
}

fn is_unchecked_statement(statement: &OwnershipStatement) -> bool {
    statement.status.starts_with("unchecked_") || statement.status.starts_with("not_checked_")
}

fn is_rejected_return_dependency(dependency: &OwnershipReturnDependency) -> bool {
    dependency.status.starts_with("rejected_")
}

fn is_rejected_boundary_check(check: &OwnershipBoundaryCheck) -> bool {
    check.status.starts_with("rejected_")
}

impl OwnershipCheckReport {
    fn status(&self) -> &'static str {
        if self.source_errors > 0 {
            "blocked_by_source_errors"
        } else if self.effect_check_summary.resolver_errors > 0 {
            "blocked_by_resolver_errors"
        } else if self.effect_check_summary.type_errors > 0 {
            "blocked_by_type_errors"
        } else if self.effect_check_summary.core_verify_errors > 0 {
            "blocked_by_core_verify_errors"
        } else if self.effect_check_summary.full_type_check_errors > 0 {
            "blocked_by_full_type_check_errors"
        } else if self.effect_check_errors() > 0 {
            "blocked_by_effect_check_errors"
        } else if self.callable_blockers > 0 {
            "blocked_by_callable_errors_v0"
        } else if self.rejected_statements() > 0
            || self.rejected_return_dependencies() > 0
            || self.rejected_boundary_checks() > 0
        {
            "ownership_errors_v0"
        } else if self.unchecked_statements() > 0 {
            "blocked_by_unchecked_ownership_facts_v0"
        } else {
            "recognized_core_ownership_facts_checked_v0"
        }
    }

    fn files(&self) -> usize {
        self.files
    }

    fn item_count(&self) -> usize {
        self.item_count
    }

    fn effect_check_errors(&self) -> usize {
        self.effect_check_summary
            .blocking_issues
            .saturating_sub(self.source_errors)
            .saturating_sub(self.effect_check_summary.resolver_errors)
            .saturating_sub(self.effect_check_summary.type_errors)
            .saturating_sub(self.effect_check_summary.core_verify_errors)
            .saturating_sub(self.effect_check_summary.full_type_check_errors)
    }

    fn statement_count(&self) -> usize {
        self.items.iter().map(|item| item.statements.len()).sum()
    }

    fn checked_statements(&self) -> usize {
        self.items
            .iter()
            .flat_map(|item| item.statements.iter())
            .filter(|statement| {
                !is_unchecked_statement(statement)
                    && statement.status != "not_checked_blocked_by_prior_errors_v0"
            })
            .count()
    }

    fn accepted_statements(&self) -> usize {
        self.items
            .iter()
            .flat_map(|item| item.statements.iter())
            .filter(|statement| statement.status.starts_with("accepted_"))
            .count()
    }

    fn rejected_statements(&self) -> usize {
        self.items
            .iter()
            .flat_map(|item| item.statements.iter())
            .filter(|statement| is_rejected_statement(statement))
            .count()
    }

    fn unchecked_statements(&self) -> usize {
        self.items
            .iter()
            .flat_map(|item| item.statements.iter())
            .filter(|statement| is_unchecked_statement(statement))
            .count()
    }

    fn boundary_checks(&self) -> usize {
        self.items
            .iter()
            .map(|item| item.boundary_checks.len())
            .sum()
    }

    fn rejected_return_dependencies(&self) -> usize {
        self.items
            .iter()
            .flat_map(|item| item.return_dependencies.iter())
            .filter(|dependency| is_rejected_return_dependency(dependency))
            .count()
    }

    fn rejected_boundary_checks(&self) -> usize {
        self.items
            .iter()
            .flat_map(|item| item.boundary_checks.iter())
            .filter(|check| is_rejected_boundary_check(check))
            .count()
    }

    fn declared_uses(&self) -> usize {
        self.items
            .iter()
            .map(|item| item.declarations.uses.len())
            .sum()
    }

    fn declared_changes(&self) -> usize {
        self.items
            .iter()
            .map(|item| item.declarations.changes.len())
            .sum()
    }

    fn declared_failures(&self) -> usize {
        self.items
            .iter()
            .map(|item| item.declarations.failures.len())
            .sum()
    }

    fn declared_allocations(&self) -> usize {
        self.items
            .iter()
            .map(|item| item.declarations.allocations.len())
            .sum()
    }

    fn declared_avoids(&self) -> usize {
        self.items
            .iter()
            .map(|item| item.declarations.avoids.len())
            .sum()
    }

    fn declared_protects(&self) -> usize {
        self.items
            .iter()
            .map(|item| item.declarations.protects.len())
            .sum()
    }

    fn declared_trusts(&self) -> usize {
        self.items
            .iter()
            .map(|item| item.declarations.trusts.len())
            .sum()
    }

    fn inferred_reads(&self) -> usize {
        self.items
            .iter()
            .flat_map(|item| item.statements.iter())
            .filter(|statement| statement.ownership_kind == "ambient_read")
            .count()
    }

    fn inferred_changes(&self) -> usize {
        self.items
            .iter()
            .flat_map(|item| item.statements.iter())
            .filter(|statement| {
                matches!(
                    statement.ownership_kind,
                    "external_change_deferred"
                        | "store_change"
                        | "local_mutation"
                        | "parameter_mutation"
                        | "field_mutation"
                        | "writable_field_alias_write_through"
                )
            })
            .count()
    }

    fn inferred_failures(&self) -> usize {
        self.items
            .iter()
            .flat_map(|item| item.statements.iter())
            .filter(|statement| statement.ownership_kind == "no_ownership_transfer")
            .count()
    }

    fn blocking_issues(&self) -> usize {
        self.source_errors
            + self.effect_check_summary.resolver_errors
            + self.effect_check_summary.type_errors
            + self.effect_check_summary.core_verify_errors
            + self.effect_check_summary.full_type_check_errors
            + self.effect_check_errors()
            + self.rejected_statements()
            + self.unchecked_statements()
            + self.rejected_return_dependencies()
            + self.rejected_boundary_checks()
    }
}

fn count_items(program: &Program) -> usize {
    program
        .files
        .iter()
        .map(|file| count_items_in(&file.items))
        .sum()
}

fn count_items_in(items: &[Item]) -> usize {
    items
        .iter()
        .map(|item| {
            1 + match item {
                Item::App(app) => count_items_in(&app.items),
                _ => 0,
            }
        })
        .sum()
}

fn item_sections(item: &Item) -> &[Section] {
    match item {
        Item::App(app) => &app.sections,
        Item::Type(type_def) => &type_def.sections,
        Item::Store(store) => &store.sections,
        Item::Task(task) => &task.sections,
        Item::Test(test) => &test.sections,
    }
}

fn portable_span(span: &Span) -> Span {
    Span {
        file: span.file.replace('\\', "/"),
        line: span.line,
        column: span.column,
    }
}

fn prefixed_id(prefix: &str, text: &str) -> String {
    let mut body = snake_identifier(text);
    if body.len() < 4 {
        body.push_str("_item");
    }
    if body.len() > 96 {
        body.truncate(96);
        body = body.trim_matches('_').to_string();
    }
    format!("{prefix}_{body}")
}

fn snake_identifier(text: &str) -> String {
    let mut out = String::new();
    let mut previous_was_separator = false;
    for ch in text.chars() {
        if ch.is_ascii_alphanumeric() {
            out.push(ch.to_ascii_lowercase());
            previous_was_separator = false;
        } else if !previous_was_separator && !out.is_empty() {
            out.push('_');
            previous_was_separator = true;
        }
    }
    out.trim_matches('_').to_string()
}

fn push_dependency_summary(
    out: &mut String,
    report: &OwnershipCheckReport,
    indent: usize,
    comma: bool,
) {
    push_indent(out, indent);
    push_json_string(out, "dependencies");
    out.push_str(": {\n");
    push_indent(out, indent + 2);
    push_json_string(out, "effect_check");
    out.push_str(": {\n");
    push_string_field(
        out,
        indent + 4,
        "schema",
        report.effect_check_summary.schema,
        true,
    );
    push_string_field(
        out,
        indent + 4,
        "status",
        report.effect_check_summary.status,
        true,
    );
    push_usize_field(
        out,
        indent + 4,
        "blocking_issues",
        report.effect_check_summary.blocking_issues,
        false,
    );
    push_indent(out, indent + 2);
    out.push_str("}\n");
    push_indent(out, indent);
    out.push('}');
    push_comma_newline(out, comma);
}

fn push_summary(out: &mut String, report: &OwnershipCheckReport, indent: usize, comma: bool) {
    push_indent(out, indent);
    push_json_string(out, "summary");
    out.push_str(": {\n");
    push_usize_field(out, indent + 2, "files", report.files(), true);
    push_usize_field(out, indent + 2, "items", report.item_count(), true);
    push_usize_field(out, indent + 2, "ownership_items", report.items.len(), true);
    push_usize_field(
        out,
        indent + 2,
        "statements",
        report.statement_count(),
        true,
    );
    push_usize_field(
        out,
        indent + 2,
        "checked_statements",
        report.checked_statements(),
        true,
    );
    push_usize_field(
        out,
        indent + 2,
        "accepted_statements",
        report.accepted_statements(),
        true,
    );
    push_usize_field(
        out,
        indent + 2,
        "rejected_statements",
        report.rejected_statements(),
        true,
    );
    push_usize_field(
        out,
        indent + 2,
        "unchecked_statements",
        report.unchecked_statements(),
        true,
    );
    push_usize_field(
        out,
        indent + 2,
        "boundary_checks",
        report.boundary_checks(),
        true,
    );
    push_usize_field(
        out,
        indent + 2,
        "rejected_boundary_checks",
        report.rejected_boundary_checks(),
        true,
    );
    push_usize_field(
        out,
        indent + 2,
        "declared_uses",
        report.declared_uses(),
        true,
    );
    push_usize_field(
        out,
        indent + 2,
        "declared_changes",
        report.declared_changes(),
        true,
    );
    push_usize_field(
        out,
        indent + 2,
        "declared_failures",
        report.declared_failures(),
        true,
    );
    push_usize_field(
        out,
        indent + 2,
        "declared_allocations",
        report.declared_allocations(),
        true,
    );
    push_usize_field(
        out,
        indent + 2,
        "declared_avoids",
        report.declared_avoids(),
        true,
    );
    push_usize_field(
        out,
        indent + 2,
        "declared_protects",
        report.declared_protects(),
        true,
    );
    push_usize_field(
        out,
        indent + 2,
        "declared_trusts",
        report.declared_trusts(),
        true,
    );
    push_usize_field(
        out,
        indent + 2,
        "inferred_reads",
        report.inferred_reads(),
        true,
    );
    push_usize_field(
        out,
        indent + 2,
        "inferred_changes",
        report.inferred_changes(),
        true,
    );
    push_usize_field(
        out,
        indent + 2,
        "inferred_failures",
        report.inferred_failures(),
        true,
    );
    push_usize_field(
        out,
        indent + 2,
        "blocking_issues",
        report.blocking_issues(),
        true,
    );
    push_usize_field(out, indent + 2, "source_errors", report.source_errors, true);
    push_usize_field(
        out,
        indent + 2,
        "resolver_errors",
        report.effect_check_summary.resolver_errors,
        true,
    );
    push_usize_field(
        out,
        indent + 2,
        "type_errors",
        report.effect_check_summary.type_errors,
        true,
    );
    push_usize_field(
        out,
        indent + 2,
        "core_verify_errors",
        report.effect_check_summary.core_verify_errors,
        true,
    );
    push_usize_field(
        out,
        indent + 2,
        "full_type_check_errors",
        report.effect_check_summary.full_type_check_errors,
        true,
    );
    push_usize_field(
        out,
        indent + 2,
        "effect_check_errors",
        report.effect_check_errors(),
        true,
    );
    push_usize_field(out, indent + 2, "execution_ready", 0, true);
    push_usize_field(out, indent + 2, "ir_ready", 0, false);
    push_indent(out, indent);
    out.push('}');
    push_comma_newline(out, comma);
}

fn push_items(out: &mut String, items: &[OwnershipItem], indent: usize, comma: bool) {
    push_indent(out, indent);
    push_json_string(out, "ownership_items");
    out.push_str(": [");
    if !items.is_empty() {
        out.push('\n');
        for (index, item) in items.iter().enumerate() {
            if index > 0 {
                out.push_str(",\n");
            }
            push_item(out, item, indent + 2);
        }
        out.push('\n');
        push_indent(out, indent);
    }
    out.push(']');
    push_comma_newline(out, comma);
}

fn push_item(out: &mut String, item: &OwnershipItem, indent: usize) {
    push_indent(out, indent);
    out.push_str("{\n");
    push_string_field(out, indent + 2, "id", &item.id, true);
    push_string_field(out, indent + 2, "kind", item.kind, true);
    push_string_field(out, indent + 2, "name", &item.name, true);
    push_span_field(out, indent + 2, "source_span", &item.span, true);
    push_string_field(out, indent + 2, "status", item.status, true);
    push_declarations(out, &item.declarations, indent + 2, true);
    push_statements(out, &item.statements, indent + 2, true);
    push_return_dependencies(out, &item.return_dependencies, indent + 2, true);
    push_boundary_checks(out, &item.boundary_checks, indent + 2, false);
    push_indent(out, indent);
    out.push('}');
}

fn push_declarations(
    out: &mut String,
    declarations: &OwnershipDeclarations,
    indent: usize,
    comma: bool,
) {
    push_indent(out, indent);
    push_json_string(out, "declarations");
    out.push_str(": {\n");
    push_declared_facts(out, indent + 2, "uses", &declarations.uses, true);
    push_declared_facts(out, indent + 2, "changes", &declarations.changes, true);
    push_declared_facts(out, indent + 2, "failures", &declarations.failures, true);
    push_declared_facts(
        out,
        indent + 2,
        "allocations",
        &declarations.allocations,
        true,
    );
    push_declared_facts(out, indent + 2, "avoids", &declarations.avoids, true);
    push_declared_facts(out, indent + 2, "protects", &declarations.protects, true);
    push_declared_facts(out, indent + 2, "trusts", &declarations.trusts, false);
    push_indent(out, indent);
    out.push('}');
    push_comma_newline(out, comma);
}

fn push_declared_facts(
    out: &mut String,
    indent: usize,
    key: &str,
    facts: &[DeclaredFact],
    comma: bool,
) {
    push_indent(out, indent);
    push_json_string(out, key);
    out.push_str(": [");
    if !facts.is_empty() {
        out.push('\n');
        for (index, fact) in facts.iter().enumerate() {
            if index > 0 {
                out.push_str(",\n");
            }
            push_declared_fact(out, fact, indent + 2);
        }
        out.push('\n');
        push_indent(out, indent);
    }
    out.push(']');
    push_comma_newline(out, comma);
}

fn push_declared_fact(out: &mut String, fact: &DeclaredFact, indent: usize) {
    push_indent(out, indent);
    out.push_str("{\n");
    push_string_field(out, indent + 2, "section", fact.section, true);
    push_string_field(out, indent + 2, "text", &fact.text, true);
    push_string_field(out, indent + 2, "resource", &fact.resource, true);
    push_span_field(out, indent + 2, "source_span", &fact.span, false);
    push_indent(out, indent);
    out.push('}');
}

fn push_statements(
    out: &mut String,
    statements: &[OwnershipStatement],
    indent: usize,
    comma: bool,
) {
    push_indent(out, indent);
    push_json_string(out, "statements");
    out.push_str(": [");
    if !statements.is_empty() {
        out.push('\n');
        for (index, statement) in statements.iter().enumerate() {
            if index > 0 {
                out.push_str(",\n");
            }
            push_statement(out, statement, indent + 2);
        }
        out.push('\n');
        push_indent(out, indent);
    }
    out.push(']');
    push_comma_newline(out, comma);
}

fn push_statement(out: &mut String, statement: &OwnershipStatement, indent: usize) {
    push_indent(out, indent);
    out.push_str("{\n");
    push_string_field(out, indent + 2, "id", &statement.id, true);
    push_span_field(out, indent + 2, "source_span", &statement.span, true);
    push_string_field(
        out,
        indent + 2,
        "statement_kind",
        statement.statement_kind,
        true,
    );
    push_string_field(
        out,
        indent + 2,
        "ownership_kind",
        statement.ownership_kind,
        true,
    );
    push_optional_string_field(out, indent + 2, "target", statement.target.as_deref(), true);
    push_optional_string_field(
        out,
        indent + 2,
        "declaration",
        statement.declaration.as_deref(),
        true,
    );
    push_string_field(out, indent + 2, "status", statement.status, true);
    push_optional_string_field(out, indent + 2, "reason", statement.reason, true);
    push_optional_string_field(
        out,
        indent + 2,
        "diagnostic_code",
        statement.diagnostic_code,
        true,
    );
    push_optional_string_field(out, indent + 2, "alias", statement.alias.as_deref(), true);
    push_optional_string_field(out, indent + 2, "place", statement.place.as_deref(), true);
    push_optional_span_field(
        out,
        indent + 2,
        "binding_span",
        statement.binding_span.as_ref(),
        true,
    );
    push_optional_span_field(
        out,
        indent + 2,
        "last_use_span",
        statement.last_use_span.as_ref(),
        true,
    );
    push_optional_string_field(
        out,
        indent + 2,
        "conflict_place",
        statement.conflict_place.as_deref(),
        true,
    );
    push_optional_span_field(
        out,
        indent + 2,
        "conflict_span",
        statement.conflict_span.as_ref(),
        true,
    );
    push_optional_string_field(out, indent + 2, "help", statement.help.as_deref(), false);
    push_indent(out, indent);
    out.push('}');
}

fn push_return_dependencies(
    out: &mut String,
    dependencies: &[OwnershipReturnDependency],
    indent: usize,
    comma: bool,
) {
    push_indent(out, indent);
    push_json_string(out, "return_dependencies");
    out.push_str(": [");
    if !dependencies.is_empty() {
        out.push('\n');
        for (index, dependency) in dependencies.iter().enumerate() {
            if index > 0 {
                out.push_str(",\n");
            }
            push_return_dependency(out, dependency, indent + 2);
        }
        out.push('\n');
        push_indent(out, indent);
    }
    out.push(']');
    push_comma_newline(out, comma);
}

fn push_return_dependency(out: &mut String, dependency: &OwnershipReturnDependency, indent: usize) {
    push_indent(out, indent);
    out.push_str("{\n");
    push_string_field(out, indent + 2, "id", &dependency.id, true);
    push_span_field(out, indent + 2, "source_span", &dependency.span, true);
    push_string_field(
        out,
        indent + 2,
        "result_type",
        &dependency.result_type,
        true,
    );
    push_string_field(out, indent + 2, "source", &dependency.source, true);
    push_string_field(out, indent + 2, "source_kind", dependency.source_kind, true);
    push_string_field(out, indent + 2, "status", dependency.status, true);
    push_optional_string_field(out, indent + 2, "reason", dependency.reason, true);
    push_optional_string_field(
        out,
        indent + 2,
        "diagnostic_code",
        dependency.diagnostic_code,
        true,
    );
    push_optional_string_field(out, indent + 2, "help", dependency.help.as_deref(), false);
    push_indent(out, indent);
    out.push('}');
}

fn push_boundary_checks(
    out: &mut String,
    checks: &[OwnershipBoundaryCheck],
    indent: usize,
    comma: bool,
) {
    push_indent(out, indent);
    push_json_string(out, "boundary_checks");
    out.push_str(": [");
    if !checks.is_empty() {
        out.push('\n');
        for (index, check) in checks.iter().enumerate() {
            if index > 0 {
                out.push_str(",\n");
            }
            push_boundary_check(out, check, indent + 2);
        }
        out.push('\n');
        push_indent(out, indent);
    }
    out.push(']');
    push_comma_newline(out, comma);
}

fn push_boundary_check(out: &mut String, check: &OwnershipBoundaryCheck, indent: usize) {
    push_indent(out, indent);
    out.push_str("{\n");
    push_string_field(out, indent + 2, "id", &check.id, true);
    push_span_field(out, indent + 2, "source_span", &check.span, true);
    push_string_field(out, indent + 2, "check", check.check, true);
    push_string_field(out, indent + 2, "status", check.status, true);
    push_optional_string_field(out, indent + 2, "reason", check.reason, false);
    push_indent(out, indent);
    out.push('}');
}

fn push_string_array(out: &mut String, indent: usize, key: &str, values: &[&str], comma: bool) {
    push_indent(out, indent);
    push_json_string(out, key);
    out.push_str(": [");
    for (index, value) in values.iter().enumerate() {
        if index > 0 {
            out.push_str(", ");
        }
        push_json_string(out, value);
    }
    out.push(']');
    push_comma_newline(out, comma);
}

fn push_span_field(out: &mut String, indent: usize, key: &str, span: &Span, comma: bool) {
    push_indent(out, indent);
    push_json_string(out, key);
    out.push_str(": {");
    out.push_str("\"file\": ");
    push_json_string(out, &span.file);
    out.push_str(&format!(
        ", \"line\": {}, \"column\": {}",
        span.line, span.column
    ));
    out.push('}');
    push_comma_newline(out, comma);
}

fn push_optional_span_field(
    out: &mut String,
    indent: usize,
    key: &str,
    span: Option<&Span>,
    comma: bool,
) {
    match span {
        Some(span) => push_span_field(out, indent, key, span, comma),
        None => {
            push_indent(out, indent);
            push_json_string(out, key);
            out.push_str(": null");
            push_comma_newline(out, comma);
        }
    }
}

fn push_optional_string_field(
    out: &mut String,
    indent: usize,
    key: &str,
    value: Option<&str>,
    comma: bool,
) {
    push_indent(out, indent);
    push_json_string(out, key);
    out.push_str(": ");
    match value {
        Some(value) => push_json_string(out, value),
        None => out.push_str("null"),
    }
    push_comma_newline(out, comma);
}

fn push_string_field(out: &mut String, indent: usize, key: &str, value: &str, comma: bool) {
    push_indent(out, indent);
    push_json_string(out, key);
    out.push_str(": ");
    push_json_string(out, value);
    push_comma_newline(out, comma);
}

fn push_usize_field(out: &mut String, indent: usize, key: &str, value: usize, comma: bool) {
    push_indent(out, indent);
    push_json_string(out, key);
    out.push_str(": ");
    out.push_str(&value.to_string());
    push_comma_newline(out, comma);
}

fn push_json_string(out: &mut String, value: &str) {
    out.push('"');
    for ch in value.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            ch if ch.is_control() => out.push_str(&format!("\\u{:04x}", ch as u32)),
            ch => out.push(ch),
        }
    }
    out.push('"');
}

fn push_indent(out: &mut String, indent: usize) {
    for _ in 0..indent {
        out.push(' ');
    }
}

fn push_comma_newline(out: &mut String, comma: bool) {
    if comma {
        out.push(',');
    }
    out.push('\n');
}

#[cfg(test)]
mod tests {
    use std::collections::BTreeSet;

    use crate::ast::{Item, Program};
    use crate::diagnostic::DiagnosticCode;
    use crate::parser::parse_source;

    use super::{
        check_item, ownership_check_has_errors, ownership_check_json, ownership_check_summary,
        ownership_check_text, runtime_use_after_move_blockers,
    };

    #[test]
    fn list_replace_admission_preserves_non_task_arity_and_context_refusals() {
        let program = parse_program(
            "list-replace-context.hum",
            r#"module list_replace_context

type Example {
  does:
    let short = list_replace(change rows, 0)
    let wrong = list_replace(change rows, 0, change incoming)
}
"#,
        );
        let admission = super::list_replace_admission(&program, None);
        assert!(!admission.has_sites());
        let [arity, context] = admission.diagnostics.as_slice() else {
            panic!("expected one arity and one context refusal");
        };
        assert_eq!(arity.code, DiagnosticCode::INVALID_CALL_ARITY);
        assert_eq!(arity.span.as_ref().unwrap().line, 5);
        assert_eq!(context.code, DiagnosticCode::UNSUPPORTED_WRITABLE_ALIAS);
        assert_eq!(context.span.as_ref().unwrap().line, 6);
    }

    // These two fixtures differ only in the returned binding.
    const RENAMED_MOVE: &str = r#"module ownership_relabel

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

    #[test]
    fn scoped_h0801_uses_the_resolved_parameter_and_local_bindings() {
        let field_move = RENAMED_MOVE
            .replace("serial: Int", "incoming: Int")
            .replace(
                "finish_ticket(consume incoming: Ticket) -> Ticket",
                "finish_ticket(consume incoming: Ticket) -> Int",
            )
            .replace("return incoming", "return incoming.incoming");
        for (source, misuse, field_return) in [
            (RENAMED_MOVE.to_string(), true, false),
            (
                RENAMED_MOVE.replace("return incoming", "return replacement"),
                false,
                false,
            ),
            (field_move.clone(), true, true),
            (
                field_move.replace("return incoming.incoming", "return replacement.incoming"),
                false,
                true,
            ),
        ] {
            let program = parse_program("renamed.hum", &source);
            let item = super::sole(
                program.files[0]
                    .items
                    .iter()
                    .filter_map(super::ScopedMove::from_item),
            )
            .expect("one syntactically qualifying task");
            let summaries = crate::resolve::resolve_callable_summaries(&program);
            let bindings = item.bindings(&summaries).expect("resolved move and return");
            assert_eq!(item.field_return, field_return);
            assert_eq!(bindings.consumed.definition_kind, "parameter");
            assert_eq!(bindings.consumed.name, "incoming");
            assert_eq!(
                (
                    bindings.consumed.source_span.line,
                    bindings.consumed.source_span.column
                ),
                (12, 20)
            );
            if field_return {
                let field = super::sole(summaries.definitions.iter().filter(|definition| {
                    definition.definition_kind == "field" && definition.name == "incoming"
                }))
                .expect("same-spelled field");
                assert_ne!(field.id, bindings.consumed.id);
                assert_ne!(field.id, bindings.returned.id);
            }
            if misuse {
                assert_eq!(bindings.consumed.id, bindings.returned.id);
                assert_eq!(
                    bindings.consumed.semantic_identity,
                    bindings.returned.semantic_identity
                );
            } else {
                assert_ne!(bindings.consumed.id, bindings.returned.id);
                assert_eq!(bindings.returned.definition_kind, "let_binding");
                assert_eq!(bindings.returned.source_span.line, 14);
                let callee_parameter =
                    super::sole(summaries.definitions.iter().filter(|definition| {
                        definition.definition_kind == "parameter"
                            && definition.source_span.line == 7
                    }))
                    .expect("callee parameter");
                assert_eq!(bindings.returned.name, callee_parameter.name);
                assert_ne!(bindings.returned.id, callee_parameter.id);
                assert_ne!(bindings.returned.scope_id, callee_parameter.scope_id);
            }
            let super::ScopedUseAfterMove::Checked(occurrences) =
                super::check_scoped_use_after_move(&program, &[])
            else {
                panic!("the qualifying transfer must have been checked");
            };
            assert_eq!(occurrences.len(), usize::from(misuse));
            if let Some(occurrence) = occurrences.first() {
                assert_eq!(occurrence.owning_stage(), "ownership_check");
                assert_eq!(occurrence.diagnostic().code, DiagnosticCode::USE_AFTER_MOVE);
                assert_eq!(occurrence.cause_key(), super::USE_AFTER_MOVE_CAUSE);
                let reachable = [crate::resolve::semantic_item_identity_for(
                    &program, item.item,
                )]
                .into_iter()
                .collect();
                let run_blockers = runtime_use_after_move_blockers(&program, &reachable).unwrap();
                assert_eq!(run_blockers.len(), 1);
                assert_eq!(occurrence, run_blockers[0].occurrence());
            }
        }
    }

    #[test]
    fn scoped_h0801_keeps_unavailable_and_inapplicable_distinct() {
        let sibling = r#"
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
        let source = format!("{RENAMED_MOVE}{sibling}");
        let program = parse_program("blocked.hum", &source);
        assert!(
            program.files[0]
                .items
                .iter()
                .any(|item| super::ScopedMove::from_item(item).is_some())
        );
        assert_eq!(
            ownership_check_summary(&program, &[]).status,
            "blocked_by_full_type_check_errors"
        );
        assert!(matches!(
            super::check_scoped_use_after_move(&program, &[]),
            super::ScopedUseAfterMove::Unavailable
        ));

        let unrelated = parse_program(
            "unrelated.hum",
            "task answer() -> Int {\n  does:\n    return 42\n}\n",
        );
        assert!(matches!(
            super::check_scoped_use_after_move(&unrelated, &[]),
            super::ScopedUseAfterMove::Inapplicable
        ));
    }

    #[test]
    fn scoped_h0801_emits_once_per_transfer_in_producer_order() {
        let source = format!(
            "{RENAMED_MOVE}{}",
            r#"
task return_spare(consume incoming: Ticket, spare: Ticket) -> Ticket {
  does:
    let replacement: Ticket = relay_ticket(consume incoming)
    return spare
}

task finish_again(consume incoming: Ticket) -> Ticket {
  does:
    let replacement: Ticket = relay_ticket(consume incoming)
    return incoming
}
"#
        );
        let program = parse_program("ordered.hum", &source);
        let super::ScopedUseAfterMove::Checked(occurrences) =
            super::check_scoped_use_after_move(&program, &[])
        else {
            panic!("the two qualifying transfers must have been checked");
        };
        let [first, second] = occurrences.as_slice() else {
            panic!("expected exactly two scoped H0801 occurrences");
        };
        assert!(
            first
                .diagnostic()
                .help
                .as_deref()
                .unwrap()
                .contains("finish_ticket")
        );
        assert!(
            second
                .diagnostic()
                .help
                .as_deref()
                .unwrap()
                .contains("finish_again")
        );
    }

    #[test]
    fn runtime_h0801_blocker_carries_structured_producer_facts() {
        let program = parse_program(
            "fixtures/diagnostics/session_aq_reachable_second_ownership_occurrence_fail.hum",
            include_str!(
                "../fixtures/diagnostics/session_aq_reachable_second_ownership_occurrence_fail.hum"
            ),
        );
        fn find_task<'a>(items: &'a [Item], name: &str) -> Option<&'a crate::ast::Task> {
            items.iter().find_map(|item| match item {
                Item::App(app) => find_task(&app.items, name),
                Item::Task(task) if task.name == name => Some(task),
                _ => None,
            })
        }
        let task = program
            .files
            .iter()
            .find_map(|file| find_task(&file.items, "reachable_second"))
            .expect("reachable task");
        let task_identity = crate::resolve::semantic_task_identity(&program, task);
        let blockers =
            runtime_use_after_move_blockers(&program, &BTreeSet::from([task_identity.clone()]))
                .expect("producer-owned H0801 blocker");
        assert_eq!(blockers.len(), 1);
        let blocker = &blockers[0];
        let (identity, name, root, move_site, use_site, path) = blocker.structured_fact();
        assert_eq!(identity, task_identity);
        assert_eq!(name, "reachable_second");
        assert_eq!(root, "second");
        assert_eq!((move_site.line, use_site.line), (38, 40));
        assert!(path.is_empty());
        assert_eq!(
            blocker.occurrence().cause_key(),
            super::USE_AFTER_MOVE_CAUSE
        );
        assert_eq!(blocker.occurrence().owning_stage(), "ownership_check");
    }

    #[test]
    fn json_accepts_local_ownership_and_mutation_facts() {
        let program = ownership_demo_program();
        let json = ownership_check_json(&program, &[]);

        assert!(!ownership_check_has_errors(&program, &[]));
        assert!(json.contains("\"schema\": \"hum.ownership_check.v0\""));
        assert!(json.contains("\"status\": \"recognized_core_ownership_facts_checked_v0\""));
        assert!(json.contains("\"accepted_mutable_local_owner_v0\""));
        assert!(json.contains("\"accepted_exclusive_local_mutation_v0\""));
        assert!(json.contains("\"execution_ready\": 0"));
        assert!(json.contains("\"ir_ready\": 0"));
        assert!(json.contains("\"no complete ownership system\""));
    }

    #[test]
    fn json_blocks_when_effect_check_has_errors() {
        let program = missing_failure_program();
        let json = ownership_check_json(&program, &[]);

        assert!(ownership_check_has_errors(&program, &[]));
        assert!(json.contains("\"status\": \"blocked_by_effect_check_errors\""));
        assert!(json.contains("\"effect_check_errors\":"));
    }

    #[test]
    fn summary_counts_full_type_check_prior_blockers() {
        let program = unchecked_full_type_program();
        let summary = ownership_check_summary(&program, &[]);

        assert_eq!(summary.status, "blocked_by_full_type_check_errors");
        assert!(summary.full_type_check_errors > 0);
        assert!(summary.blocking_issues >= summary.full_type_check_errors);
    }

    #[test]
    fn json_rejects_duplicate_local_place() {
        let program = duplicate_local_program();
        let json = ownership_check_json(&program, &[]);

        assert!(ownership_check_has_errors(&program, &[]));
        assert!(json.contains("\"rejected_duplicate_local_place_v0\""));
    }

    #[test]
    fn text_reports_ownership_gate_without_safety_claims() {
        let program = ownership_demo_program();
        let text = ownership_check_text(&program, &[]);

        assert!(text.contains("Hum ownership check (hum.ownership_check.v0)"));
        assert!(text.contains("status: recognized_core_ownership_facts_checked_v0"));
        assert!(text.contains("no memory-safety proof"));
    }

    #[test]
    fn json_exposes_writable_alias_place_and_last_use_facts() {
        let program = parse_program(
            "examples/probes/writable_field_aliases.hum",
            include_str!("../examples/probes/writable_field_aliases.hum"),
        );
        let json = ownership_check_json(&program, &[]);

        assert!(!ownership_check_has_errors(&program, &[]), "{json}");
        assert!(json.contains("\"accepted_writable_field_alias_v0\""));
        assert!(json.contains("\"accepted_writable_field_alias_write_through_v0\""));
        assert!(json.contains("\"alias\": \"alias_to_x\""));
        assert!(json.contains("\"place\": \"point.x\""));
        assert!(json.contains("\"binding_span\": {"));
        assert!(json.contains("\"last_use_span\": {"));
        assert!(json.contains("\"accepted_disjoint_field_mutation_v0\""));
    }

    #[test]
    fn human_and_json_reject_pinned_overlap_with_structured_h0808_blame() {
        let program = parse_program(
            "fixtures/ownership_check/session_v_program8_overlap_write_fail.hum",
            include_str!("../fixtures/ownership_check/session_v_program8_overlap_write_fail.hum"),
        );
        let text = ownership_check_text(&program, &[]);
        let json = ownership_check_json(&program, &[]);

        assert!(ownership_check_has_errors(&program, &[]));
        for expected in [
            "H0808",
            "alias_to_x",
            "point.x",
            "not known independent",
            "definitely distinct direct field",
        ] {
            assert!(text.contains(expected), "missing {expected}: {text}");
            assert!(json.contains(expected), "missing {expected}: {json}");
        }
        assert!(json.contains("\"conflict_place\": \"point.x\""));
        assert!(json.contains("\"conflict_span\": {"));
        assert!(json.contains("\"line\": 13"));
        assert!(json.contains("\"line\": 14"));
        assert!(json.contains("\"line\": 15"));
    }

    #[test]
    fn ownership_rejects_writable_alias_escape_with_h0809() {
        let program = parse_program(
            "fixtures/ownership_check/session_v_alias_escape_fail.hum",
            include_str!("../fixtures/ownership_check/session_v_alias_escape_fail.hum"),
        );
        let json = ownership_check_json(&program, &[]);
        assert!(json.contains("\"diagnostic_code\": \"H0809\""));
        assert!(json.contains("\"rejected_unsupported_writable_field_alias_v0\""));
        assert!(json.contains("writable_alias_escape_v0"));
    }

    #[test]
    fn ownership_keeps_borrowed_alias_authority_ahead_of_overlap() {
        let program = parse_program(
            "fixtures/ownership_check/session_v_borrowed_owner_overlap_fail.hum",
            include_str!("../fixtures/ownership_check/session_v_borrowed_owner_overlap_fail.hum"),
        );
        let json = ownership_check_json(&program, &[]);
        assert!(json.contains("\"diagnostic_code\": \"H0802\""));
        assert!(!json.contains("\"diagnostic_code\": \"H0808\""));
    }

    #[test]
    fn nested_use_after_move_binds_the_innermost_resolver_call() {
        let program = parse_program(
            "ownership-nested-call.hum",
            r#"task consume_text(consume value: Text) -> Text {
  does:
    return value
}

task outer(value: Text) -> Text {
  does:
    return value
}

task caller() -> Text {
  does:
    let value: Text = "owned"
    let first: Text = consume_text(consume value)
    return outer(consume_text(value))
}
"#,
        );
        let caller_item = program.files[0]
            .items
            .iter()
            .find(|item| item.name() == "caller")
            .expect("caller item");
        let ownership = check_item(&program, caller_item, false).expect("ownership item");
        let occurrence = ownership
            .statements
            .iter()
            .filter_map(|statement| statement.diagnostic_occurrence.as_ref())
            .find(|occurrence| occurrence.code == DiagnosticCode::USE_AFTER_MOVE)
            .expect("use-after-move occurrence");
        let consume_task = program.files[0]
            .items
            .iter()
            .find_map(|item| match item {
                Item::Task(task) if task.name == "consume_text" => Some(task),
                _ => None,
            })
            .expect("consume task");
        let consume_target =
            crate::resolve::semantic_task_definition_identity(&program, consume_task);
        let inner_call = crate::resolve::resolve_call_occurrence_summaries(&program, &[])
            .into_iter()
            .find(|call| {
                call.owner_definition_id
                    == crate::resolve::semantic_item_definition_identity_for(&program, caller_item)
                    && call.target_definition_id == consume_target
                    && call.exact_call_span.line == 15
            })
            .expect("nested consume call");
        assert_eq!(
            occurrence.resolver_call_occurrence(),
            Some(inner_call.resolver_occurrence_id())
        );
    }

    #[test]
    fn linear_double_consume_preserves_h0804_and_the_exact_second_call() {
        let program = parse_program(
            "fixtures/ownership_check/session_k_double_consume_fail.hum",
            include_str!("../fixtures/ownership_check/session_k_double_consume_fail.hum"),
        );
        let caller_item = program.files[0]
            .items
            .iter()
            .find(|item| item.name() == "transfer_double_consume")
            .expect("double-consume task");
        let ownership = check_item(&program, caller_item, false).expect("ownership item");
        let occurrence = ownership
            .statements
            .iter()
            .filter_map(|statement| statement.diagnostic_occurrence.as_ref())
            .find(|occurrence| occurrence.code == DiagnosticCode::LINEAR_RESOURCE_CONSUMED_TWICE)
            .expect("linear double-consume occurrence");
        let rollback = program.files[0]
            .items
            .iter()
            .find(|item| item.name() == "rollback")
            .expect("rollback task");
        let rollback_target =
            crate::resolve::semantic_item_definition_identity_for(&program, rollback);
        let second_call = crate::resolve::resolve_call_occurrence_summaries(&program, &[])
            .into_iter()
            .find(|call| {
                call.target_definition_id == rollback_target && call.exact_call_span.line == 29
            })
            .expect("second consuming call");
        assert_eq!(
            occurrence.resolver_call_occurrence(),
            Some(second_call.resolver_occurrence_id())
        );
    }

    fn ownership_demo_program() -> Program {
        parse_program(
            "ownership_demo.hum",
            r#"type WorkError {
  code: Text
}

task retry(flag: Bool) -> Result UInt, WorkError {
  why:
    keep the ownership gate small
  fails when:
    flag is false

  does:
    change attempts: UInt = 0
    if flag == false {
      fail WorkError.no_flag
    }

    set attempts = attempts + 1
    return attempts
}
"#,
        )
    }

    fn missing_failure_program() -> Program {
        parse_program(
            "missing_failure.hum",
            r#"type WorkError {
  code: Text
}

task bad(flag: Bool) -> Result UInt, WorkError {
  does:
    if flag == false {
      fail WorkError.no_flag
    }
    return 0
}
"#,
        )
    }

    fn duplicate_local_program() -> Program {
        parse_program(
            "duplicate_local.hum",
            r#"task duplicate() -> UInt {
  does:
    let count: UInt = 0
    let count: UInt = 1
    return count
}
"#,
        )
    }

    fn unchecked_full_type_program() -> Program {
        parse_program(
            "unchecked_full_type.hum",
            r#"type WorkItem {
  title: Text
  done: Bool
}

type WorkError {
  code: Text
}

store work_items: list WorkItem {
  why:
    keep work_items
}

task remember(title: Text) -> Result WorkItem, WorkError {
  changes:
    work_items

  fails when:
    title is empty

  does:
    let item = WorkItem {
      title: title
      done: false
    }

    save item in work_items
    return item
}
"#,
        )
    }

    fn parse_program(path: &str, source: &str) -> Program {
        Program {
            files: vec![parse_source(path, source).file],
        }
    }

    #[test]
    fn minimal_add_effect_and_ownership_authority_stays_operation_owned() {
        let parsed = parse_source(
            "examples/core/minimal_add.hum",
            include_str!("../examples/core/minimal_add.hum"),
        );
        let diagnostics = parsed.diagnostics;
        let program = Program {
            files: vec![parsed.file],
        };
        let item = &program.files[0].items[0];
        let Item::Task(task) = item else {
            panic!("minimal add task")
        };
        let statement = &task.body_syntax[0];
        let delivered = super::with_ownership_for_resource(&program, &diagnostics, |access| {
            let result = access
                .canonical_minimal_add_for(item, statement)
                .expect("operation-owned effect and ownership authority");
            let identity = result.backend_identity();
            let left = identity.operand(0).unwrap();
            let right = identity.operand(1).unwrap();
            assert_ne!(left.0, right.0);
            assert_ne!(left.2, right.2);
            assert_ne!(left.3, right.3);
            true
        });
        assert!(delivered);

        let swapped = parse_source(
            "swapped.hum",
            "task add(a: Int, b: Int) -> Int {\n  allocates:\n    nothing\n\n  does:\n    return b + a\n}\n",
        );
        let swapped_program = Program {
            files: vec![swapped.file],
        };
        let swapped_item = &swapped_program.files[0].items[0];
        let Item::Task(swapped_task) = swapped_item else {
            panic!("swapped task")
        };
        let withheld =
            super::with_ownership_for_resource(&swapped_program, &swapped.diagnostics, |access| {
                access
                    .canonical_minimal_add_for(swapped_item, &swapped_task.body_syntax[0])
                    .is_some()
            });
        assert!(!withheld);
    }

    fn cr021_misuse_program(extra_does: &str, extra_items: &str) -> Program {
        let source = format!(
            "task take(consume value: Int) -> Int {{\n  does:\n    return value\n}}\n\ntask probe() -> Int {{\n  does:\n    let second: Int = 9\n{extra_does}    let taken: Int = take(consume second)\n    let reused: Int = second\n    return reused\n}}\n{extra_items}"
        );
        parse_program("cr021_probe.hum", &source)
    }

    fn cr021_probe_identity(program: &Program) -> BTreeSet<String> {
        let task = program
            .files
            .iter()
            .flat_map(|file| file.items.iter())
            .find_map(|item| match item {
                Item::Task(task) if task.name == "probe" => Some(task),
                _ => None,
            })
            .expect("probe task");
        BTreeSet::from([crate::resolve::semantic_task_identity(program, task)])
    }

    fn assert_single_h0801_blocker(program: &Program) {
        let blockers = runtime_use_after_move_blockers(program, &cr021_probe_identity(program))
            .expect("producer-owned H0801 blocker");
        // Exactly one producer-owned H0801 blocker returned by the runtime
        // selector.
        assert_eq!(blockers.len(), 1);
        let blocker = &blockers[0];
        assert_eq!(
            blocker.occurrence().cause_key(),
            super::USE_AFTER_MOVE_CAUSE
        );
        assert_eq!(blocker.occurrence().owning_stage(), "ownership_check");
        let (_identity, name, root, move_site, use_site, path) = blocker.structured_fact();
        assert_eq!(name, "probe");
        assert_eq!(root, "second");
        assert!(move_site.line < use_site.line);
        assert!(path.is_empty());
    }

    #[test]
    fn neutral_misuse_reaches_h0801_preflight() {
        let program = cr021_misuse_program("", "");
        assert_single_h0801_blocker(&program);
        let json = ownership_check_json(&program, &[]);
        assert!(json.contains("rejected_use_after_move_v0"));
        // Analysis ran: unavailable-analysis markers must be absent.
        assert!(!json.contains("not_checked_blocked_by_prior_errors_v0"));
    }

    #[test]
    fn quoted_clock_literal_no_longer_shadows_h0801() {
        let program = cr021_misuse_program("    let label = \"clock\"\n", "");
        // The effect face records no ambient rejection for the literal...
        let effect_json = crate::effect_check::effect_check_json(&program, &[]);
        assert!(!effect_json.contains("rejected_missing_uses_declaration_v0"));
        // ...and the ownership preflight now finds the genuine H0801.
        assert_single_h0801_blocker(&program);
        let json = ownership_check_json(&program, &[]);
        assert!(json.contains("rejected_use_after_move_v0"));
        assert!(!json.contains("not_checked_blocked_by_prior_errors_v0"));
    }

    #[test]
    fn uncalled_foreach_helper_no_longer_shadows_h0801() {
        let program = cr021_misuse_program(
            "",
            "task helper_unused(words: List Text) -> UInt {\n  does:\n    for each word in words {\n    }\n    return 0\n}\n",
        );
        // The unrelated effect-owned verdict still exists in the effect face...
        let effect_summary = crate::effect_check::effect_check_summary(&program, &[]);
        assert!(effect_summary.unchecked_statements > 0);
        assert!(crate::effect_check::effect_check_has_errors(&program, &[]));
        // ...but it no longer gates ownership analysis or the H0801 preflight.
        assert_single_h0801_blocker(&program);
        let json = ownership_check_json(&program, &[]);
        assert!(json.contains("rejected_use_after_move_v0"));
        assert!(!json.contains("not_checked_blocked_by_prior_errors_v0"));
    }

    #[test]
    fn genuine_type_error_keeps_ownership_analysis_unavailable() {
        let program = cr021_misuse_program("    let bad: Int = \"text\"\n", "");
        let json = ownership_check_json(&program, &[]);
        // Unavailable analysis is still reported as unavailable — never as
        // successfully checked absence.
        assert!(json.contains("not_checked_blocked_by_prior_errors_v0"));
        assert!(!json.contains("rejected_use_after_move_v0"));
    }

    #[test]
    fn ownership_text_and_json_agree_on_partitioned_status() {
        let program = cr021_misuse_program(
            "",
            "task helper_unused(words: List Text) -> UInt {\n  does:\n    for each word in words {\n    }\n    return 0\n}\n",
        );
        let text = ownership_check_text(&program, &[]);
        let json = ownership_check_json(&program, &[]);
        // The effect face still reports its own verdict in both renderings...
        assert!(text.contains("status: blocked_by_effect_check_errors"));
        assert!(json.contains("\"status\": \"blocked_by_effect_check_errors\""));
        // ...while ownership analysis ran in both.
        assert!(json.contains("rejected_use_after_move_v0"));
        assert!(!json.contains("not_checked_blocked_by_prior_errors_v0"));
    }
}
