param(
  [ValidateSet('Language', 'Runtime', 'Compiler', 'Fast', 'Exhaustive', 'Wo25UnitA', 'Wo25UnitB', 'Wo25UnitC', 'Wo25UnitCMutation')]
  [string] $EvidenceTier = 'Fast',
  [string] $PhaseDiagnostics = '',
  [switch] $SessionAqMainSourceOnly,
  [string] $RepoRoot,
  [switch] $F4CoreSourceOnly
)

$ErrorActionPreference = 'Stop'

function Assert-HumSessionAqMainSource {
  $ApMainProductionSource = [regex]::Replace((Get-Content -Raw 'src/main.rs'), '(?s)#\[cfg\(test\)\].*$', '')
  foreach ($ForbiddenMainCollector in @(
    'diagnostic_occurrences.retain_codes',
    'app_entry::diagnostic_occurrence_set(&program)',
    'capability_root::diagnostic_occurrence_set(&program)',
    'core_preview::diagnostic_occurrence_set_from_source',
    'core_lower::validate_diagnostic_projection_from_source',
    'core_verify::validate_diagnostic_projection_from_source',
    'ir_readiness::validate_diagnostic_projection_from_source'
  )) {
    if ($ApMainProductionSource.Contains($ForbiddenMainCollector)) { throw "Session AP top-level main boundary contains unauthorized occurrence collection/validation: $ForbiddenMainCollector" }
  }
  if (-not $ApMainProductionSource.Contains('profile_check::diagnostic_transport_from_source') -or -not $ApMainProductionSource.Contains('graph::validate_diagnostic_occurrence_projection') -or -not $ApMainProductionSource.Contains('runtime_diagnostic_occurrences')) { throw 'Session AQ main must retain graph validation and add only the canonical runtime occurrence transport over load_program authority' }
}

function Select-FirstApplicationSource {
  param([object[]] $Applications, [string] $Label)

  $Candidates = @($Applications)
  if ($Candidates.Count -eq 0) {
    throw "$Label did not resolve an application"
  }
  $Sources = @($Candidates[0].Source)
  if ($Sources.Count -ne 1) {
    throw "$Label first application source was not scalar"
  }
  $Source = [string] $Sources[0]
  if ([string]::IsNullOrEmpty($Source) -or
      -not [System.IO.Path]::IsPathRooted($Source) -or
      [regex]::IsMatch($Source, '[\x00-\x1f\x7f]')) {
    throw "$Label first application source was not one absolute path"
  }
  return $Source
}

function Get-HumRepoRustSources {
  # Every .rs file compiled anywhere in the repository: the hum binary (src/),
  # the workspace crates (crates/), and the experiments (experiments/) that CI
  # still compiles and tests (e.g. the effect bake-off harness). Production
  # audits must not silently miss code that moved out of src/. Excludes build
  # output (target/) and .git by enumerating only the known source roots.
  $Sources = @()
  foreach ($Top in @('src', 'crates', 'experiments')) {
    $Dir = Join-Path $RepoRoot $Top
    if (-not (Test-Path -LiteralPath $Dir)) { continue }
    foreach ($File in @(Get-ChildItem -LiteralPath $Dir -Recurse -Filter '*.rs' -File)) {
      $RepoRel = $File.FullName.Substring($RepoRoot.Length + 1).Replace([IO.Path]::DirectorySeparatorChar, '/')
      $Sources += [pscustomobject]@{ FullName = $File.FullName; RepoRelativePath = $RepoRel }
    }
  }
  return @($Sources | Sort-Object RepoRelativePath)
}

function Get-AqRustProductionSource([string]$Path) {
  $Source = [System.IO.File]::ReadAllText((Resolve-Path $Path))
  $Mask = $Source.ToCharArray()
  $Index = 0
  while ($Index -lt $Source.Length) {
    $Start = $Index
    if ($Index + 1 -lt $Source.Length -and $Source[$Index] -eq '/' -and $Source[$Index + 1] -eq '/') {
      $Index += 2
      while ($Index -lt $Source.Length -and $Source[$Index] -notin @("`r", "`n")) { $Index++ }
    } elseif ($Index + 1 -lt $Source.Length -and $Source[$Index] -eq '/' -and $Source[$Index + 1] -eq '*') {
      $CommentDepth = 1
      $Index += 2
      while ($Index -lt $Source.Length -and $CommentDepth -gt 0) {
        if ($Index + 1 -lt $Source.Length -and $Source[$Index] -eq '/' -and $Source[$Index + 1] -eq '*') { $CommentDepth++; $Index += 2 }
        elseif ($Index + 1 -lt $Source.Length -and $Source[$Index] -eq '*' -and $Source[$Index + 1] -eq '/') { $CommentDepth--; $Index += 2 }
        else { $Index++ }
      }
    } else {
      $RawCursor = $Index
      if ($RawCursor + 1 -lt $Source.Length -and $Source[$RawCursor] -in @('b', 'c') -and $Source[$RawCursor + 1] -eq 'r') { $RawCursor++ }
      if ($RawCursor -lt $Source.Length -and $Source[$RawCursor] -eq 'r') {
        $RawCursor++
        $HashStart = $RawCursor
        while ($RawCursor -lt $Source.Length -and $Source[$RawCursor] -eq '#') { $RawCursor++ }
        if ($RawCursor -lt $Source.Length -and $Source[$RawCursor] -eq '"') {
          $RawDelimiter = '"' + ('#' * ($RawCursor - $HashStart))
          $RawEnd = $Source.IndexOf($RawDelimiter, $RawCursor + 1, [System.StringComparison]::Ordinal)
          $Index = if ($RawEnd -lt 0) { $Source.Length } else { $RawEnd + $RawDelimiter.Length }
        }
      }
      if ($Index -eq $Start -and $Source[$Index] -eq '"') {
        $Index++
        while ($Index -lt $Source.Length) {
          if ($Source[$Index] -eq [char]92) { $Index = [Math]::Min($Index + 2, $Source.Length); continue }
          $ClosingQuote = $Source[$Index] -eq '"'
          $Index++
          if ($ClosingQuote) { break }
        }
      } elseif ($Index -eq $Start -and $Source[$Index] -eq "'") {
        $CharCursor = $Index + 1
        while ($CharCursor -lt $Source.Length -and $Source[$CharCursor] -notin @("'", "`r", "`n")) {
          if ($Source[$CharCursor] -eq [char]92) { $CharCursor = [Math]::Min($CharCursor + 2, $Source.Length) } else { $CharCursor++ }
        }
        if ($CharCursor -lt $Source.Length -and $Source[$CharCursor] -eq "'") { $Index = $CharCursor + 1 }
      }
      if ($Index -eq $Start) { $Index++; continue }
    }
    for ($MaskIndex = $Start; $MaskIndex -lt $Index; $MaskIndex++) {
      if ($Mask[$MaskIndex] -notin @("`r", "`n")) { $Mask[$MaskIndex] = ' ' }
    }
  }
  $MaskedSource = -join $Mask
  $HeaderMatches = @([regex]::Matches($MaskedSource, '(?m)^#\[cfg\(test\)\]\r?\n(?:mod tests|pub\(crate\) mod tests)[ \t]*\{'))
  $TerminalTestModules = @()
  foreach ($HeaderMatch in $HeaderMatches) {
    $ModuleBraceIndex = $HeaderMatch.Index + $HeaderMatch.Length - 1
    $ModuleDepth = 1
    $ModuleClosingBraceIndex = -1
    for ($Index = $ModuleBraceIndex + 1; $Index -lt $MaskedSource.Length; $Index++) {
      if ($MaskedSource[$Index] -eq '{') { $ModuleDepth++ }
      elseif ($MaskedSource[$Index] -eq '}') {
        $ModuleDepth--
        if ($ModuleDepth -eq 0) { $ModuleClosingBraceIndex = $Index; break }
      }
    }
    if ($ModuleClosingBraceIndex -ge 0 -and [string]::IsNullOrWhiteSpace($MaskedSource.Substring($ModuleClosingBraceIndex + 1))) {
      $TerminalTestModules += $HeaderMatch
    }
  }
  if ($TerminalTestModules.Count -gt 1) { throw "Session AQ source extraction found ambiguous terminal test modules in $Path" }
  if ($TerminalTestModules.Count -eq 0) { return $Source }
  $TerminalTestModule = $TerminalTestModules[0]
  return $Source.Substring(0, $TerminalTestModule.Index)
}

function Assert-HumF4CoreSourceAudit {
  Write-Host '==> Replacement F4 mandatory private Core boundary source audit'
  $F4CoreProduction = Get-AqRustProductionSource 'src/core_body.rs'
  $F4AstProduction = Get-AqRustProductionSource 'src/ast.rs'
  $F4ParserProduction = Get-AqRustProductionSource 'src/parser.rs'
  $F4ParserTestSource = [System.IO.File]::ReadAllText((Resolve-Path 'src/parser.rs'))
  if (-not [regex]::IsMatch($F4CoreProduction, 'pub\(crate\) fn analyze_does_section\s*\(\s*expectation:\s*CanonicalCoreSectionExpectation')) { throw 'Replacement F4 Core entry must accept only the lifetime-bound expectation' }
  if (-not [regex]::IsMatch($F4CoreProduction, 'pub\(crate\) fn analyze_does_section_for_lowering\s*\(\s*expectation:\s*CanonicalCoreSectionExpectation')) { throw 'Replacement F4 private lowering entry must accept only the lifetime-bound expectation' }
  if ([regex]::IsMatch($F4CoreProduction, 'analyze_does_section(?:_for_lowering)?\s*\([^)]*&\s*Section') -or $F4CoreProduction.Contains('analyze_does_section_raw')) { throw 'Replacement F4 raw-Section Core bypass was restored' }
  $F4BodyReportShape = [regex]::Match($F4CoreProduction, '(?ms)^(?<indent>[ \t]*)pub struct BodyGrammarReport\s*\{(?<body>.*?)^\k<indent>\}')
  $F4CanonicalReportShape = [regex]::Match($F4CoreProduction, '(?ms)^(?<indent>[ \t]*)pub\(crate\) struct CanonicalBodyGrammarReport\s*\{(?<body>.*?)^\k<indent>\}')
  $F4CanonicalStatementShape = [regex]::Match($F4CoreProduction, '(?ms)^(?<indent>[ \t]*)pub\(crate\) struct CanonicalBodyStatement\s*\{(?<body>.*?)^\k<indent>\}')
  if (-not $F4BodyReportShape.Success -or $F4BodyReportShape.Groups['body'].Value.Contains('CanonicalExpression') -or -not $F4BodyReportShape.Groups['body'].Value.Contains('statements: Vec<BodyStatement>')) { throw 'Replacement F4 public BodyGrammarReport must remain authority-dropping ordinary statement transport' }
  if (-not $F4CanonicalReportShape.Success -or -not $F4CanonicalReportShape.Groups['body'].Value.Contains('statements: Vec<CanonicalBodyStatement>')) { throw 'Replacement F4 private canonical report lost direct bound-statement ownership' }
  if (-not $F4CanonicalStatementShape.Success -or -not $F4CanonicalStatementShape.Groups['body'].Value.Contains('statement: BodyStatement') -or -not $F4CanonicalStatementShape.Groups['body'].Value.Contains('canonical_expression: Option<CanonicalExpression>') -or -not $F4CanonicalStatementShape.Groups['body'].Value.Contains('_validated_lineage: ValidatedBodyGrammarLineage')) { throw 'Replacement F4 canonical statement must directly own one statement and its optional parser expression' }
  if ($F4CoreProduction.Contains('canonical_expressions')) { throw 'Replacement F4 positional canonical-expression side vector was restored' }
  $F4ValidatedConstructionShape = [regex]::Match($F4CoreProduction, '(?ms)^(?<indent>[ \t]*)struct ValidatedBodyGrammarConstruction<''validated>\s*\{(?<body>.*?)^\k<indent>\}')
  if (-not $F4CoreProduction.Contains('mod validated_construction {') -or -not $F4BodyReportShape.Groups['body'].Value.Contains('_validated_lineage: ValidatedBodyGrammarLineage') -or -not $F4CanonicalReportShape.Groups['body'].Value.Contains('_validated_lineage: ValidatedBodyGrammarLineage') -or -not $F4ValidatedConstructionShape.Success -or -not $F4ValidatedConstructionShape.Groups['body'].Value.Contains("validated: ValidatedCoreSection<'validated>") -or -not [regex]::IsMatch($F4CoreProduction, 'pub\(super\) fn build_body_grammar\s*\(\s*validated:\s*ValidatedCoreSection<''_>,\s*\)\s*->\s*CanonicalBodyGrammarReport') -or -not $F4CoreProduction.Contains('pub use validated_construction::BodyGrammarReport;') -or -not $F4CoreProduction.Contains('pub(crate) use validated_construction::{CanonicalBodyGrammarReport, CanonicalBodyStatement};')) { throw 'Replacement F4 BodyGrammarReport construction escaped the private validated marker' }
  $F4PublicValidateIndex = $F4CoreProduction.IndexOf('let validated = expectation.validate()?;')
  $F4PublicConstructIndex = $F4CoreProduction.IndexOf('validated_construction::build_body_grammar(validated).into_public_report()')
  $F4LoweringEntryIndex = $F4CoreProduction.IndexOf('pub(crate) fn analyze_does_section_for_lowering')
  $F4LoweringValidateIndex = $F4CoreProduction.IndexOf('.validate()', $F4LoweringEntryIndex)
  $F4LoweringConstructIndex = $F4CoreProduction.IndexOf('validated_construction::build_body_grammar(validated)', $F4LoweringEntryIndex)
  if ($F4PublicValidateIndex -lt 0 -or $F4PublicConstructIndex -le $F4PublicValidateIndex -or $F4PublicConstructIndex -ge $F4LoweringEntryIndex -or $F4LoweringEntryIndex -lt 0 -or $F4LoweringValidateIndex -le $F4LoweringEntryIndex -or $F4LoweringConstructIndex -le $F4LoweringValidateIndex) { throw 'Replacement F4 validation must remain before private Core construction' }
  $F4PublicConversion = [regex]::Match($F4CoreProduction, '(?ms)^(?<indent>[ \t]*)impl CanonicalBodyGrammarReport\s*\{(?<body>.*?)^\k<indent>\}')
  $F4StatementConversion = [regex]::Match($F4CoreProduction, '(?s)fn into_public_statement\(self\) -> BodyStatement\s*\{(.*?)\n\s*\}')
  if (-not $F4PublicConversion.Success -or -not $F4PublicConversion.Groups['body'].Value.Contains('.map(CanonicalBodyStatement::into_public_statement)') -or -not $F4PublicConversion.Groups['body'].Value.Contains('_validated_lineage: self._validated_lineage') -or $F4PublicConversion.Groups['body'].Value.Contains('canonical_expression') -or $F4PublicConversion.Groups['body'].Value.Contains('CanonicalExpression') -or -not $F4StatementConversion.Success -or $F4StatementConversion.Groups[1].Value.Trim() -cne 'self.statement') { throw 'Replacement F4 public BodyGrammarReport conversion must drop and never manufacture parser authority' }
  if ([regex]::IsMatch($F4AstProduction, '#\[derive\([^\]]*(?:Clone|Copy|Default)[^\]]*\)\]\s*pub\(crate\) struct CanonicalCoreSectionExpectation') -or $F4AstProduction.Contains('impl Clone for CanonicalCoreSectionExpectation') -or $F4AstProduction.Contains('impl Copy for CanonicalCoreSectionExpectation') -or $F4AstProduction.Contains('impl Default for CanonicalCoreSectionExpectation')) { throw 'Replacement F4 expectation must remain a non-cloneable lifetime-bound borrow' }
  $F4ExpectationShape = [regex]::Match($F4AstProduction, '(?s)pub\(crate\) struct CanonicalCoreSectionExpectation<''a>\s*\{(.*?)\n\}')
  $F4ProgramLocator = [regex]::Match($F4AstProduction, '(?s)pub\(crate\) fn canonical_core_expectation<''a>\(\s*&''a self,\s*item: &''a Item,\s*section: &''a Section,')
  if (-not $F4ExpectationShape.Success -or -not $F4ProgramLocator.Success -or -not $F4ExpectationShape.Groups[1].Value.Contains("container: CanonicalCoreContainerRef<'a>") -or -not $F4ExpectationShape.Groups[1].Value.Contains("file: &'a SourceFile") -or -not $F4ExpectationShape.Groups[1].Value.Contains("item: &'a Item") -or -not $F4ExpectationShape.Groups[1].Value.Contains("section: &'a Section") -or -not $F4ParserTestSource.Contains("assert_not_impl!(CanonicalCoreSectionExpectation<'static>, Clone)") -or -not $F4ParserTestSource.Contains("assert_not_impl!(CanonicalCoreSectionExpectation<'static>, Copy)") -or -not $F4ParserTestSource.Contains("assert_not_impl!(CanonicalCoreSectionExpectation<'static>, Default)")) { throw 'Replacement F4 stale expectation borrow topology drifted' }
  $F4ProductionSources = [ordered]@{}
  foreach ($SourceFile in Get-HumRepoRustSources) {
    $F4ProductionSources[$SourceFile.RepoRelativePath] = Get-AqRustProductionSource $SourceFile.FullName
  }
  foreach ($Entry in $F4ProductionSources.GetEnumerator()) {
    if ($Entry.Key -in @('src/ast.rs', 'src/parser.rs')) { continue }
    if ([regex]::IsMatch($Entry.Value, 'CanonicalCore(?:FileWitness|OwnerWitness|SealCapability|ParseContext)::parser_issue\s*\(') -or [regex]::IsMatch($Entry.Value, '(?:SourceFile|App|TypeDef|Store|Task|Test|Section)::parser_new\s*\(') -or [regex]::IsMatch($Entry.Value, 'CanonicalCore(?:FileWitness|OwnerWitness|SealCapability|ParseContext)\s*\(') -or [regex]::IsMatch($Entry.Value, 'canonical_core_(?:file_witness|owner_witness|seal_capability)\s*:\s*Some\s*\(')) { throw "Replacement F4 valid-authority issuer escaped ast/parser: $($Entry.Key)" }
  }
  if ([regex]::Matches($F4AstProduction, 'pub\(crate\) fn parser_issue\(').Count -ne 4 -or [regex]::Matches($F4ParserProduction, '::parser_issue\(').Count -ne 4 -or [regex]::Matches($F4ParserProduction, 'SourceFile::parser_new\(').Count -ne 1 -or [regex]::Matches($F4ParserProduction, 'Item::(?:App|Type|Store|Task|Test)\([^\r\n]*::parser_new\(').Count -ne 5 -or [regex]::Matches($F4ParserProduction, 'Section::parser_new\(').Count -ne 1 -or [regex]::Matches($F4ProductionSources['src/app_entry.rs'], 'SourceFile::empty_non_authoritative\(').Count -ne 1) { throw 'Replacement F4 valid-authority issuer or installer inventory drifted' }
  function Assert-F4ResourceCoreTopology([string]$Source) {
    $ReportBuilder = [regex]::Match($Source, '(?ms)^fn check_task\s*\(.*?^\)\s*->\s*Option<ResourceItem>\s*\{(?<body>.*?)^\}')
    $AccessImpl = [regex]::Match($Source, '(?ms)^impl<''report> ResourceProfileReportAccess<''report>\s*\{(?<body>.*?)^\}')
    $AuthorityIssuer = if ($AccessImpl.Success) { [regex]::Match($AccessImpl.Groups['body'].Value, '(?ms)^    pub\(crate\) fn canonical_minimal_add_for\s*\(.*?^    \)\s*->\s*Option<VerifiedMinimalAddResource<''report>>\s*\{(?<body>.*?)^    \}') } else { $null }
    if (-not $ReportBuilder.Success -or $null -eq $AuthorityIssuer -or -not $AuthorityIssuer.Success) { throw 'Replacement F4 resource Core consumers must remain in check_task and ResourceProfileReportAccess::canonical_minimal_add_for' }
    $ReportBody = $ReportBuilder.Groups['body'].Value
    $AuthorityBody = $AuthorityIssuer.Groups['body'].Value
    if ([regex]::Matches($Source, '\banalyze_does_section\s*\(').Count -ne 2 -or [regex]::Matches($ReportBody, '\banalyze_does_section\s*\(').Count -ne 1 -or [regex]::Matches($AuthorityBody, '\banalyze_does_section\s*\(').Count -ne 1) { throw 'Replacement F4 resource Core consumers must remain exactly one report-builder call plus one authority-issuance call' }
    if (-not [regex]::IsMatch($ReportBody, 'let body\s*=\s*core_body::analyze_does_section\s*\(\s*program\s*\.canonical_core_expectation\s*\(\s*item\s*,\s*does\s*\)\s*\.expect\s*\(\s*"live resource task must have parser authority"\s*\)\s*,?\s*\)\s*;') -or -not [regex]::IsMatch($ReportBody, 'task_resource_checks\s*\(\s*task\s*,\s*&declarations\s*,\s*&body\.statements\s*,')) { throw 'Replacement F4 resource report construction must consume and use one fresh Program-owned Core expectation in check_task' }
    $AuthorityCall = [regex]::Match($AuthorityBody, 'let body\s*=\s*core_body::analyze_does_section\s*\(\s*self\.program\.canonical_core_expectation\s*\(\s*item\s*,\s*does\s*\)\.ok\s*\(\s*\)\?\s*,?\s*\)\s*;')
    $AuthorityIssueIndex = $AuthorityBody.IndexOf('.then_some(VerifiedMinimalAddResource')
    if (-not $AuthorityCall.Success -or $AuthorityIssueIndex -le $AuthorityCall.Index -or -not [regex]::IsMatch($AuthorityBody, 'body\.statements\.len\s*\(\s*\)\s*==\s*1\s*&&\s*body\.statements\.iter\s*\(\s*\)\.all')) { throw 'Replacement F4 resource authority issuance must independently consume and use the live authenticated body before issuing VerifiedMinimalAddResource' }
  }
  Assert-F4ResourceCoreTopology $F4ProductionSources['src/resource_check.rs']
  $F4ConsumerCalls = [ordered]@{
    'src/check.rs' = 1
    'src/core_lower.rs' = 0
    'src/core_preview.rs' = 1
    'src/effect_check.rs' = 1
    'src/full_type_check.rs' = 1
    'src/ir_readiness.rs' = 2
    'src/ownership_check.rs' = 1
    'src/path_boundary.rs' = 2
    'src/predicate.rs' = 1
    'src/resolve.rs' = 1
    'src/resource_check.rs' = 2
    'src/run.rs' = 3
    'src/type_check.rs' = 1
    'src/typed_failure.rs' = 1
  }
  $F4ProductionCallCount = 0
  $F4PrivateLoweringCallCount = 0
  foreach ($Entry in $F4ProductionSources.GetEnumerator()) {
    if ($Entry.Key -eq 'src/core_body.rs') { continue }
    $PublicCount = [regex]::Matches($Entry.Value, '\banalyze_does_section\s*\(').Count
    $PrivateCount = [regex]::Matches($Entry.Value, '\banalyze_does_section_for_lowering\s*\(').Count
    if (($PublicCount + $PrivateCount) -gt 0 -and -not $F4ConsumerCalls.Contains($Entry.Key)) { throw "Replacement F4 unregistered Core consumer escaped the exact inventory: $($Entry.Key)" }
    if ([regex]::IsMatch($Entry.Value, '(?:map|and_then|filter_map)\s*\(\s*(?:crate::)?core_body::analyze_does_section(?:_for_lowering)?') -or [regex]::IsMatch($Entry.Value, '=\s*(?:crate::)?core_body::analyze_does_section(?:_for_lowering)?\s*[;,]')) { throw "Replacement F4 production callback bypassed fresh expectation location in $($Entry.Key)" }
  }
  foreach ($Entry in $F4ConsumerCalls.GetEnumerator()) {
    $Production = Get-AqRustProductionSource $Entry.Key
    $Count = [regex]::Matches($Production, '\banalyze_does_section\s*\(').Count
    if ($Count -ne $Entry.Value) { throw "Replacement F4 Core caller inventory drifted for $($Entry.Key): expected $($Entry.Value), found $Count" }
    $PrivateCount = [regex]::Matches($Production, '\banalyze_does_section_for_lowering\s*\(').Count
    $ExpectedPrivateCount = if ($Entry.Key -eq 'src/core_lower.rs') { 1 } else { 0 }
    if ($PrivateCount -ne $ExpectedPrivateCount) { throw "Replacement F4 private lowering caller inventory drifted for $($Entry.Key): expected $ExpectedPrivateCount, found $PrivateCount" }
    $F4ProductionCallCount += $Count
    $F4PrivateLoweringCallCount += $PrivateCount
  }
  $F4CoreLowerProduction = $F4ProductionSources['src/core_lower.rs']
  if ($F4CoreLowerProduction.Contains('canonical_expressions') -or -not $F4CoreLowerProduction.Contains('bound_statement: &CanonicalBodyStatement') -or -not $F4CoreLowerProduction.Contains('let statement = bound_statement.statement();') -or -not $F4CoreLowerProduction.Contains('let canonical_expression = bound_statement.canonical_expression();') -or [regex]::IsMatch($F4CoreLowerProduction, 'canonical_expression[^\r\n]*\.get\s*\(\s*index\s*\)')) { throw 'Replacement F4 Core lowering must consume parser authority directly from the current bound statement' }
  $F4CombinedProductionCallCount = $F4ProductionCallCount + $F4PrivateLoweringCallCount
  if ($F4ConsumerCalls.Count -ne 14 -or $F4ProductionCallCount -ne 18 -or $F4PrivateLoweringCallCount -ne 1 -or $F4CombinedProductionCallCount -ne 19) { throw "Replacement F4 must retain exactly 18 public plus one private lowering use across 14 consumer files, found $F4ProductionCallCount public and $F4PrivateLoweringCallCount private across $($F4ConsumerCalls.Count)" }
  Write-Host "Replacement F4 inventory passed: registered=14 public=18 private=1 combined=19 core_verify_private=0 unregistered=0 issuers=4/4"
  if (-not $F4ParserProduction.Contains('CanonicalCoreFileWitness::parser_issue') -or -not $F4ParserProduction.Contains('CanonicalCoreOwnerWitness::parser_issue') -or -not $F4ParserProduction.Contains('CanonicalCoreSealCapability::parser_issue') -or -not $F4ParserProduction.Contains('CanonicalCoreParseContext::parser_issue')) { throw 'Replacement F4 independent file, item, Section, and pre-Program authority issuance is incomplete' }
  if (-not $F4ParserTestSource.Contains('assert_eq!(catalogue_count, 132)') -or -not $F4ParserTestSource.Contains('assert_eq!(pairs.len(), 8_646)')) { throw 'Replacement F4 independently supplied 132-field/8646-pair pins are missing' }
  $F4AuditPin = [regex]::Match($F4ParserTestSource, '(?s)const REQUIRED_SOURCE_AUDIT_ARMS: \[&str; 13\] = \[(.*?)\];')
  if (-not $F4AuditPin.Success -or [regex]::Matches($F4AuditPin.Groups[1].Value, '"Replacement F4 [^"]+"').Count -ne 13 -or -not $F4ParserTestSource.Contains('for arm in REQUIRED_SOURCE_AUDIT_ARMS')) { throw 'Replacement F4 F4-selector audit-arm pinning drifted' }
}

if ($F4CoreSourceOnly) {
  try {
    if ($PSBoundParameters.ContainsKey('SessionAqMainSourceOnly') -or $PSBoundParameters.ContainsKey('RepoRoot') -or
        $PSBoundParameters.ContainsKey('EvidenceTier') -or $PSBoundParameters.ContainsKey('PhaseDiagnostics') -or
        -not [string]::IsNullOrEmpty($env:HUM_EVIDENCE_RECEIPT)) {
      throw 'F4 source-only mode cannot be combined with SessionAqMainSourceOnly, RepoRoot, EvidenceTier, PhaseDiagnostics or HUM_EVIDENCE_RECEIPT.'
    }
    $RepoRoot = (Get-Item -LiteralPath (Join-Path $PSScriptRoot '..')).FullName
    Push-Location -LiteralPath $RepoRoot
    try {
      foreach ($SourceDirectory in 'src', 'crates', 'experiments') {
        if ((Get-Item -LiteralPath $SourceDirectory) -isnot [IO.DirectoryInfo]) {
          throw "F4 scan root is not a filesystem directory: $SourceDirectory"
        }
      }

      # These map lookups precede the audit's direct reads of registered consumers.
      $ExcludedAttributes = [IO.FileAttributes]::Hidden -bor [IO.FileAttributes]::System -bor [IO.FileAttributes]::ReparsePoint
      foreach ($MapInput in 'src/app_entry.rs', 'src/resource_check.rs') {
        $InputFile = Get-Item -LiteralPath $MapInput
        if ($InputFile -isnot [IO.FileInfo] -or ($InputFile.Attributes -band $ExcludedAttributes) -ne 0) {
          throw "F4 source map input is not an ordinary visible file: $MapInput"
        }
      }

      try {
        Assert-HumF4CoreSourceAudit 6>$null
      } catch {
        if (-not $_.Exception.WasThrownFromThrowStatement -or $_.Exception.Message -cnotmatch '^Replacement F4 ') { throw }
        [Console]::Error.WriteLine($_.Exception.Message)
        exit 1
      }
    } finally {
      Pop-Location
    }
  } catch {
    [Console]::Error.WriteLine("F4 Core source audit UNAVAILABLE - $($_.Exception.Message)")
    exit 2
  }
  [Console]::WriteLine('F4 Core source audit passed (source-only)')
  exit 0
}

if ($SessionAqMainSourceOnly) {
  try {
    if ($PSBoundParameters.ContainsKey('EvidenceTier') -or $PSBoundParameters.ContainsKey('PhaseDiagnostics') -or
        -not [string]::IsNullOrEmpty($env:HUM_EVIDENCE_RECEIPT)) {
      throw 'Source-only mode cannot be combined with EvidenceTier, PhaseDiagnostics or HUM_EVIDENCE_RECEIPT.'
    }
    if (-not $PSBoundParameters.ContainsKey('RepoRoot')) { $RepoRoot = Join-Path $PSScriptRoot '..' }
    $SourceRoot = Get-Item -LiteralPath $RepoRoot
    if ($SourceRoot -isnot [System.IO.DirectoryInfo]) { throw "Repository root is not a filesystem directory: $RepoRoot" }
    Push-Location -LiteralPath $SourceRoot.FullName
    try {
      $MainSource = Get-Item -LiteralPath 'src/main.rs'
      if ($MainSource -isnot [System.IO.FileInfo] -or $MainSource.Length -eq 0) {
        throw 'src/main.rs must be a nonempty source file.'
      }
      try {
        Assert-HumSessionAqMainSource
      } catch {
        if (-not $_.Exception.WasThrownFromThrowStatement) { throw }
        [Console]::Error.WriteLine($_.Exception.Message)
        exit 1
      }
    } finally {
      Pop-Location
    }
  } catch {
    [Console]::Error.WriteLine("Session AQ source audit UNAVAILABLE - $($_.Exception.Message)")
    exit 2
  }
  [Console]::WriteLine('Session AQ main source audit passed (source-only)')
  exit 0
}
if ($PSBoundParameters.ContainsKey('RepoRoot')) { throw 'RepoRoot requires SessionAqMainSourceOnly.' }

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$GitRepoRoot = $RepoRoot.Replace([System.IO.Path]::DirectorySeparatorChar, '/')
$script:Wo25MutationRecords = New-Object 'System.Collections.Generic.List[string]'
$script:HumWindowsFullPart = ''
$script:HumUbuntuFullPart = ''

# Phase diagnostics: writes timestamped start/end markers to an owned
# diagnostic directory (NOT the capture directory, which has exact
# inventory checks). Each marker is a small UTF-8 file named
# phase-<name>-start.txt or phase-<name>-end.txt containing the UTC
# timestamp and monotonic tick count. On timeout/interruption, the
# markers show which phases completed and which was in progress.
# This is diagnostic data only, distinct from validation evidence.
function Write-HumPhaseMarker {
  param([string] $PhaseName, [string] $Event, [string] $Outcome = '')
  if ([string]::IsNullOrWhiteSpace($PhaseDiagnostics)) { return }
  if ($Event -notin @('start', 'end')) { throw "phase marker event must be 'start' or 'end': $Event" }
  # Validate phase name: alphanumeric, hyphen, underscore only (no path traversal)
  if ($PhaseName -cnotmatch '^[A-Za-z0-9_-]+$') { throw "invalid phase name: $PhaseName" }
  # Outcome REQUIRED for end events (R3): completed or failed, no empty.
  if ($Event -eq 'end' -and $Outcome -notin @('completed', 'failed')) { throw "phase marker outcome must be 'completed' or 'failed': $Outcome" }
  if ($Event -eq 'start' -and -not [string]::IsNullOrWhiteSpace($Outcome)) { throw "phase marker outcome only valid for end events" }
  try {
    if (-not (Test-Path -LiteralPath $PhaseDiagnostics)) {
      $null = [IO.Directory]::CreateDirectory($PhaseDiagnostics)
    }
    # R3: Read parent-owned binding. The workflow writes run-binding.txt
    # before the producer starts. Markers carry the binding GUID so the
    # consumer can verify they belong to this run.
    $BindingGuid = ''
    $BindingPath = Join-Path $PhaseDiagnostics 'run-binding.txt'
    if (Test-Path -LiteralPath $BindingPath) {
      $BindingText = [IO.File]::ReadAllText($BindingPath)
      if ($BindingText -cmatch 'binding_guid=([A-Za-z0-9]+)') { $BindingGuid = $Matches[1] }
    }
    $Timestamp = [DateTime]::UtcNow.ToString('o')
    $Ticks = [Diagnostics.Stopwatch]::GetTimestamp()
    $Frequency = [Diagnostics.Stopwatch]::Frequency
    $Content = "phase=$PhaseName`nevent=$Event`nutc=$Timestamp`nticks=$Ticks`nfrequency=$Frequency`n"
    if (-not [string]::IsNullOrWhiteSpace($BindingGuid)) {
      $Content += "binding=$BindingGuid`n"
    }
    if ($Event -eq 'end') {
      $Content += "outcome=$Outcome`n"
    }
    $FileName = "phase-${PhaseName}-${Event}.txt"
    $Path = Join-Path $PhaseDiagnostics $FileName
    # Atomic write via temp file + move to avoid partial reads
    $TempPath = "$Path.tmp"
    [IO.File]::WriteAllText($TempPath, $Content, [Text.Encoding]::UTF8)
    [IO.File]::Move($TempPath, $Path, $true)
  } catch {
    # Diagnostic sink failure must not mask validation outcome.
    # Report as warning and continue; the phase itself still runs.
    Write-Warning "Phase diagnostic marker failed for $PhaseName/$Event : $($_.Exception.Message)"
  }
}

# Wraps a phase invocation with start/end markers. The end marker records
# outcome=completed on success or outcome=failed on exception (re-thrown).
# A missing end marker means the phase was started but interrupted
# (e.g. timeout kill) — incomplete, never a fabricated duration.
function Invoke-HumPhase {
  param([string] $PhaseName, [scriptblock] $Action)
  Write-HumPhaseMarker $PhaseName 'start'
  try {
    & $Action
    Write-HumPhaseMarker $PhaseName 'end' 'completed'
  } catch {
    # Write end marker with failed outcome so the record distinguishes
    # failed phases from completed ones. Re-throw to preserve validation.
    Write-HumPhaseMarker $PhaseName 'end' 'failed'
    throw
  }
}

# Successful Cargo-list retention is optional report-only data. The owner is
# configured once before admission; no environment or validation stream changes.
$script:HumCargoListDiagnosticOwner = $null
$script:HumCargoListDiagnosticInitialized = $false
$script:HumCargoListDiagnosticState = 'not_configured_unavailable'

function Get-HumCargoListDiagnosticSpec {
  param([string] $Label, [string] $Selector, [string] $Phase)
  if ($Label -ceq 'Work Order 22 B01 capability admission guarded production mutation' -and $Selector -ceq 'backend_cranelift::tests::backend_go_no_go_rows_are_complete_and_load_bearing' -and $Phase -ceq 'compiler-front-wo22-b01') {
    return [pscustomobject] @{ File = 'cargo-list-wo22-b01.json'; Mutable = 'src/backend_cranelift.rs'; Arguments = @('test',$Selector,'--bin','hum','--',('--'+'exact'),'--list') }
  }
  if ($Label -ceq 'Work Order 23 M07 module count guarded production mutation' -and $Selector -ceq 'app_entry::tests::canonical_native_program_layout_is_ordered_and_load_bearing' -and $Phase -ceq 'compiler-front-wo23-m07') {
    return [pscustomobject] @{ File = 'cargo-list-wo23-m07.json'; Mutable = 'src/app_entry.rs'; Arguments = @('test',$Selector,'--',('--'+'exact'),'--list') }
  }
  return $null
}

function Assert-HumCargoListDiagnosticPath {
  param([string] $Path, [bool] $Directory)
  $Item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
  if ([bool]$Item.PSIsContainer -ne $Directory) { throw 'cargo_list_diagnostic_input_kind_unavailable' }
  while ($null -ne $Item) {
    if (($Item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'cargo_list_diagnostic_reparse_unavailable' }
    $Item = if ($Item.PSIsContainer) { $Item.Parent } else { $Item.Directory }
  }
}

function Read-HumCargoListDiagnosticFact {
  param([string] $Path, [int] $Limit = 8192)
  Assert-HumCargoListDiagnosticPath $Path $false
  if ((Get-Item -LiteralPath $Path -Force -ErrorAction Stop).Length -gt $Limit) { throw 'cargo_list_diagnostic_input_size_unavailable' }
  $Bytes = [IO.File]::ReadAllBytes($Path)
  if ($Bytes.Length -gt $Limit) { throw 'cargo_list_diagnostic_input_size_unavailable' }
  $Hasher = [Security.Cryptography.SHA256]::Create()
  try { $Digest = ([BitConverter]::ToString($Hasher.ComputeHash($Bytes))).Replace('-','').ToLowerInvariant() } finally { $Hasher.Dispose() }
  $Text = [Text.UTF8Encoding]::new($false,$true).GetString($Bytes).TrimStart([char]0xfeff)
  return [pscustomobject] @{ Path = $Path; Bytes = $Bytes.Length; Sha256 = $Digest; Text = $Text }
}

function ConvertFrom-HumCargoListDiagnosticFields {
  param([string] $Text)
  $Fields = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
  foreach ($Line in ($Text -split '\r?\n')) {
    if ($Line -ceq '') { continue }
    $At = $Line.IndexOf('=',[StringComparison]::Ordinal)
    if ($At -le 0) { throw 'cargo_list_diagnostic_fields_unavailable' }
    $Name = $Line.Substring(0,$At)
    if ($Fields.ContainsKey($Name)) { throw 'cargo_list_diagnostic_duplicate_field_unavailable' }
    $Fields.Add($Name,$Line.Substring($At+1))
  }
  return ,$Fields
}

function Get-HumCargoListDiagnosticContext {
  param([string] $Directory, [string] $Root, [string] $Cargo)
  if ([string]::IsNullOrWhiteSpace($Directory)) { throw 'cargo_list_diagnostic_disabled_unavailable' }
  $Directory = [IO.Path]::GetFullPath($Directory)
  $Root = [IO.Path]::GetFullPath($Root)
  Assert-HumCargoListDiagnosticPath $Directory $true
  Assert-HumCargoListDiagnosticPath $Root $true
  $RunnerTemp = [Environment]::GetEnvironmentVariable('RUNNER_TEMP')
  if ([string]::IsNullOrWhiteSpace($RunnerTemp)) { throw 'cargo_list_diagnostic_transport_root_unavailable' }
  $RunnerTemp = [IO.Path]::GetFullPath($RunnerTemp)
  Assert-HumCargoListDiagnosticPath $RunnerTemp $true
  $Comparison = if ([IO.Path]::DirectorySeparatorChar -eq '\') { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
  if (-not [string]::Equals([IO.Path]::GetDirectoryName($Directory),$RunnerTemp,$Comparison) -or [IO.Path]::GetFileName($Directory) -cnotmatch '^hum-phase-diagnostics-[0-9a-f]{32}$') { throw 'cargo_list_diagnostic_transport_slot_unavailable' }
  $Forbidden = [Collections.Generic.List[string]]::new()
  $Forbidden.Add($Root)
  $Forbidden.Add((Join-Path $Root 'target'))
  $Forbidden.Add((Join-Path $Root '.cargo-home'))
  foreach ($Name in @('CARGO_HOME','RUSTUP_HOME','CARGO_TARGET_DIR','CARGO_BUILD_BUILD_DIR')) {
    $Value = [Environment]::GetEnvironmentVariable($Name)
    if (-not [string]::IsNullOrWhiteSpace($Value)) { $Forbidden.Add([IO.Path]::GetFullPath($Value)) }
  }
  $Profile = [Environment]::GetFolderPath('UserProfile')
  if (-not [string]::IsNullOrWhiteSpace($Profile)) { $Forbidden.Add((Join-Path $Profile '.cargo')); $Forbidden.Add((Join-Path $Profile '.rustup')) }
  foreach ($Path in $Forbidden) {
    $A = $Directory.TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
    $B = [IO.Path]::GetFullPath($Path).TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
    if ($A.StartsWith($B,$Comparison) -or $B.StartsWith($A,$Comparison)) { throw 'cargo_list_diagnostic_tree_overlap_unavailable' }
  }
  # The existing workflow creates phase and strict-capture roots as distinct
  # ordinary siblings under RUNNER_TEMP. No sibling output directory is added.
  $Identity = [ordered] @{}
  foreach ($Name in @('GITHUB_RUN_ID','GITHUB_RUN_ATTEMPT','RUNNER_OS','GITHUB_SHA')) { $Identity[$Name] = [Environment]::GetEnvironmentVariable($Name) }
  if ($Identity['GITHUB_RUN_ID'] -cnotmatch '^[1-9][0-9]*$' -or $Identity['GITHUB_RUN_ATTEMPT'] -cnotmatch '^[1-9][0-9]*$' -or $Identity['RUNNER_OS'] -cnotin @('Windows','Linux') -or $Identity['GITHUB_SHA'] -cnotmatch '^[0-9a-f]{40}$') { throw 'cargo_list_diagnostic_identity_unavailable' }
  $Source = [Collections.Generic.List[object]]::new()
  foreach ($Relative in @('tools/test_exact_rust_selector.ps1','tools/check_all.ps1','Cargo.toml','Cargo.lock')) {
    $Fact = Read-HumCargoListDiagnosticFact (Join-Path $Root $Relative) 2097152
    $Source.Add([pscustomobject] @{ Path = $Relative; Bytes = $Fact.Bytes; Sha256 = $Fact.Sha256 })
  }
  return [pscustomobject] @{ Directory = $Directory; Root = $Root; Cargo = $Cargo; Identity = $Identity; Source = $Source.ToArray() }
}

function Initialize-HumCargoListDiagnostics {
  if ($script:HumCargoListDiagnosticInitialized) { return }
  $script:HumCargoListDiagnosticInitialized = $true
  try {
    $Context = Get-HumCargoListDiagnosticContext $PhaseDiagnostics $RepoRoot $Cargo
    $Binding = Read-HumCargoListDiagnosticFact (Join-Path $Context.Directory 'run-binding.txt')
    $Fields = ConvertFrom-HumCargoListDiagnosticFields $Binding.Text
    if ($Fields.Count -ne 3 -or -not $Fields.ContainsKey('run_id') -or -not $Fields.ContainsKey('binding_guid') -or -not $Fields.ContainsKey('created_utc') -or $Fields['run_id'] -cne $Context.Identity['GITHUB_RUN_ID'] -or $Fields['binding_guid'] -cnotmatch '^[0-9a-f]{32}$') { throw 'cargo_list_diagnostic_binding_unavailable' }
    $Created = [DateTime]::MinValue
    if (-not [DateTime]::TryParse($Fields['created_utc'],[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::RoundtripKind,[ref]$Created)) { throw 'cargo_list_diagnostic_binding_date_unavailable' }
    $script:HumCargoListDiagnosticOwner = [pscustomobject] @{ Context = $Context; Binding = $Binding; Guid = $Fields['binding_guid']; Used = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal); Status = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal) }
    foreach ($Name in @('cargo-list-wo22-b01.json','cargo-list-wo23-m07.json')) { $script:HumCargoListDiagnosticOwner.Status.Add($Name,'not_observed_unavailable') }
    $script:HumCargoListDiagnosticState = 'configured_report_only'
  } catch { $script:HumCargoListDiagnosticOwner = $null; $script:HumCargoListDiagnosticState = 'configuration_unavailable' }
}

function Get-HumCargoListDiagnosticMarkers {
  param($Owner, [string] $Phase)
  $Markers = [Collections.Generic.List[object]]::new()
  foreach ($Part in @('list','list-cargo-capture')) {
    foreach ($Event in @('start','end')) {
      $Name = 'phase-' + $Phase + '-' + $Part + '-' + $Event + '.txt'
      $Fact = Read-HumCargoListDiagnosticFact (Join-Path $Owner.Context.Directory $Name)
      $Fields = ConvertFrom-HumCargoListDiagnosticFields $Fact.Text
      foreach ($Required in @('phase','event','utc','ticks','frequency','binding')) { if (-not $Fields.ContainsKey($Required)) { throw 'cargo_list_diagnostic_marker_unavailable' } }
      $Ticks = [int64] 0; $Frequency = [int64] 0; $Utc = [DateTime]::MinValue
      if ($Fields['phase'] -cne ($Phase+'-'+$Part) -or $Fields['event'] -cne $Event -or $Fields['binding'] -cne $Owner.Guid -or -not [int64]::TryParse($Fields['ticks'],[ref]$Ticks) -or $Ticks -lt 0 -or -not [int64]::TryParse($Fields['frequency'],[ref]$Frequency) -or $Frequency -le 0 -or -not [DateTime]::TryParse($Fields['utc'],[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::RoundtripKind,[ref]$Utc) -or ($Event -ceq 'end' -and (-not $Fields.ContainsKey('outcome') -or $Fields['outcome'] -cne 'completed'))) { throw 'cargo_list_diagnostic_marker_unavailable' }
      $Markers.Add([pscustomobject] @{ File = $Name; Sha256 = $Fact.Sha256; Phase = $Fields['phase']; Event = $Event; Utc = $Fields['utc']; Ticks = $Ticks; Frequency = $Frequency; Binding = $Owner.Guid })
    }
  }
  if ($Markers[0].Frequency -ne $Markers[1].Frequency -or $Markers[0].Frequency -ne $Markers[2].Frequency -or $Markers[0].Frequency -ne $Markers[3].Frequency -or $Markers[0].Ticks -gt $Markers[2].Ticks -or $Markers[2].Ticks -gt $Markers[3].Ticks -or $Markers[3].Ticks -gt $Markers[1].Ticks) { throw 'cargo_list_diagnostic_marker_containment_unavailable' }
  return ,$Markers.ToArray()
}

function Write-HumCargoListDiagnosticBytes {
  param([string] $Path, [byte[]] $Bytes)
  $Stream = [IO.File]::Open($Path,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::Read)
  try { $Stream.Write($Bytes,0,$Bytes.Length); $Stream.Flush($true) } finally { $Stream.Dispose() }
}

function Write-HumCargoListDiagnostic {
  param([string] $Label, [string] $Selector, [string] $Phase, [string] $Cargo, [string[]] $Arguments, [string[]] $Output, [int] $ExitCode)
  $Owner = $script:HumCargoListDiagnosticOwner
  if ($null -eq $Owner) { return }
  $Spec = Get-HumCargoListDiagnosticSpec $Label $Selector $Phase
  if ($null -eq $Spec) { return }
  try {
    if (-not $Owner.Used.Add($Spec.File)) { return }
    $Owner.Status[$Spec.File] = 'attempted_unavailable'
    if ($Cargo -cne $Owner.Context.Cargo -or $ExitCode -ne 0 -or [string]::Join([char]0,$Arguments) -cne [string]::Join([char]0,$Spec.Arguments)) { throw 'cargo_list_diagnostic_request_unavailable' }
    $Listed = @($Output | Where-Object { $_ -match ': test$' })
    if ($Listed.Count -ne 1 -or $Listed[0] -cne ($Selector+': test')) { throw 'cargo_list_diagnostic_list_unavailable' }
    Assert-HumCargoListDiagnosticPath $Owner.Context.Directory $true
    if ([IO.Path]::GetFullPath($PhaseDiagnostics) -cne $Owner.Context.Directory) { throw 'cargo_list_diagnostic_destination_changed_unavailable' }
    foreach ($Name in @('GITHUB_RUN_ID','GITHUB_RUN_ATTEMPT','RUNNER_OS','GITHUB_SHA')) { if ([Environment]::GetEnvironmentVariable($Name) -cne $Owner.Context.Identity[$Name]) { throw 'cargo_list_diagnostic_identity_changed_unavailable' } }
    $Binding = Read-HumCargoListDiagnosticFact (Join-Path $Owner.Context.Directory 'run-binding.txt')
    if ($Binding.Bytes -ne $Owner.Binding.Bytes -or $Binding.Sha256 -cne $Owner.Binding.Sha256 -or $Binding.Text -cne $Owner.Binding.Text) { throw 'cargo_list_diagnostic_binding_changed_unavailable' }
    $Markers = Get-HumCargoListDiagnosticMarkers $Owner $Phase
    $Mutable = Read-HumCargoListDiagnosticFact (Join-Path $Owner.Context.Root $Spec.Mutable) 2097152
    $Record = [ordered] @{
      disposition = 'report_only_complete'; validation_credit = $false; timing_credit = $false
      text_kind = 'powershell_decoded_merged_lines_not_raw_channels'
      binding_guid = $Owner.Guid; binding_file_sha256 = $Binding.Sha256
      run_id = $Owner.Context.Identity['GITHUB_RUN_ID']; run_attempt = $Owner.Context.Identity['GITHUB_RUN_ATTEMPT']; platform = $Owner.Context.Identity['RUNNER_OS']
      source_commit_claim = $Owner.Context.Identity['GITHUB_SHA']; source_claim_kind = 'environment_observation_not_git_proof'; source_files = $Owner.Context.Source
      owner = $Label; selector = $Selector; phase = $Phase; cargo_path = $Cargo; arguments = [string[]]$Arguments.Clone(); exit_code = $ExitCode
      output = [string[]]$Output.Clone(); markers = $Markers
      mutable_source = [ordered] @{ path = $Spec.Mutable; bytes = $Mutable.Bytes; sha256 = $Mutable.Sha256 }
      limits = 'No CPU/lock/startup/capture allocation or speedup claim; IO occurs after list/capture spans and remains enclosing cost.'
    }
    $Bytes = [Text.UTF8Encoding]::new($false,$true).GetBytes(($Record | ConvertTo-Json -Depth 8 -Compress))
    if ($Bytes.Length -gt 262144) { throw 'cargo_list_diagnostic_serialized_size_unavailable' }
    Write-HumCargoListDiagnosticBytes (Join-Path $Owner.Context.Directory $Spec.File) $Bytes
    $Owner.Status[$Spec.File] = 'complete_report_only'
  } catch {
    # No warning/info/output stream and no retry/overwrite/rollback. A missing
    # record or any retained partial prefix is unavailable diagnostic data.
    try { $Owner.Status[$Spec.File] = 'unavailable_missing_or_partial' } catch { }
  }
}

function Get-Wo25Sha256([byte[]]$Bytes) { $Hasher=[Security.Cryptography.SHA256]::Create();try{return -join ($Hasher.ComputeHash($Bytes)|ForEach-Object{$_.ToString('x2')})}finally{$Hasher.Dispose()} }
function Initialize-Wo25WindowsToolchain { if($env:OS-cne'Windows_NT'){return};$VsWhere=Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe';foreach($File in @($VsWhere)){if(-not[IO.File]::Exists($File)-or([IO.File]::GetAttributes($File)-band[IO.FileAttributes]::ReparsePoint)){throw 'Unit C toolchain resolver is not an ordinary file'}};$Install=(& $VsWhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath|Select-Object -Unique);if(@($Install).Count-ne1-or-not[IO.Path]::IsPathFullyQualified($Install)){throw 'Unit C requires exactly one Visual Studio x64 toolchain'};$DevCmd=Join-Path $Install 'Common7\Tools\VsDevCmd.bat';if(-not[IO.File]::Exists($DevCmd)-or([IO.File]::GetAttributes($DevCmd)-band[IO.FileAttributes]::ReparsePoint)){throw 'Unit C VsDevCmd is not an ordinary file'};$Lines=@(& "$env:SystemRoot\System32\cmd.exe" /d /s /c "`"$DevCmd`" -arch=x64 -host_arch=x64 >nul && set");if($LASTEXITCODE-ne0){throw 'Unit C authenticated x64 environment construction failed'};$Required=@('INCLUDE','LIB','LIBPATH','VCINSTALLDIR','VCToolsInstallDir','VSCMD_ARG_HOST_ARCH','VSCMD_ARG_TGT_ARCH','WindowsSdkDir','WindowsSDKVersion');foreach($Key in $Required){$Matches=@($Lines|Where-Object{$_.StartsWith("$Key=",[StringComparison]::Ordinal)});if($Matches.Count-ne1){throw "Unit C toolchain binding is missing or ambiguous: $Key"};[Environment]::SetEnvironmentVariable($Key,$Matches[0].Substring($Key.Length+1),'Process')};$Paths=@($Lines|Where-Object{$_.StartsWith('PATH=',[StringComparison]::Ordinal)});if($Paths.Count-ne1){throw 'Unit C canonical PATH is missing or ambiguous'};Remove-Item Env:Path,Env:PATH -ErrorAction SilentlyContinue;[Environment]::SetEnvironmentVariable('PATH',$Paths[0].Substring(5),'Process');$Expected=Join-Path $env:VCToolsInstallDir 'bin\Hostx64\x64\link.exe';$Effective=@([Environment]::GetEnvironmentVariable('PATH').Split(';')|ForEach-Object{Join-Path $_ 'link.exe'}|Where-Object{[IO.File]::Exists($_)}|Select-Object -First 1);if($Effective.Count-ne1-or-not([IO.Path]::GetFullPath($Effective[0]).Equals([IO.Path]::GetFullPath($Expected),[StringComparison]::OrdinalIgnoreCase))){throw 'Unit C authenticated effective linker differs'} }
function Get-Wo25ExpectedMutationReceiptRecords { $Rows=@(@('I01','crates/hum-dev/src/commit_message.rs'),@('I02','crates/hum-dev/src/identity.rs'),@('I03','crates/hum-dev/src/summary.rs'),@('I04','crates/hum-dev/src/cleanup.rs'),@('I05','crates/hum-dev/src/status.rs'),@('I06','crates/hum-dev/src/status.rs'),@('I07','crates/hum-dev/src/status.rs'),@('I08','crates/hum-dev/src/shell.rs'));@($Rows|ForEach-Object{"$($_[0])|rejected|$(Get-Wo25Sha256 ([IO.File]::ReadAllBytes((Join-Path $RepoRoot $_[1]))))"}) }
function Assert-Wo25MutationReceiptRecords([object[]]$Records) {
  $Expected=@(Get-Wo25ExpectedMutationReceiptRecords)
  if($Records.Count-ne 8){throw 'full mutation ledger must contain exactly eight records'}
  for($Index=0;$Index-lt 8;$Index++){if([string]$Records[$Index]-cne$Expected[$Index]){throw "full mutation ledger record $($Index+1) is missing, renamed, fabricated, duplicated, reordered, or has unauthenticated evidence"}}
}

function Resolve-Tool {
  param(
    [string] $Name,
    [string] $FallbackRelativeToHome,
    [string] $MissingMessage
  )

  $Command = Get-Command $Name -ErrorAction SilentlyContinue
  if ($null -ne $Command) {
    return $Command.Source
  }

  if ($FallbackRelativeToHome -ne '') {
    $ProfileRoot = [Environment]::GetFolderPath('UserProfile')
    $Candidate = Join-Path $ProfileRoot $FallbackRelativeToHome
    if (Test-Path -LiteralPath $Candidate) {
      return $Candidate
    }
  }

  throw $MissingMessage
}

$Cargo = Resolve-Tool 'cargo' '.cargo\bin\cargo.exe' 'cargo was not found on PATH or in the standard user Cargo install directory'
$Git = Resolve-Tool 'git' '' 'git was not found on PATH'
. (Join-Path $PSScriptRoot 'test_exact_rust_selector.ps1')
. (Join-Path $PSScriptRoot 'run_fast_evidence.ps1')
Initialize-HumCargoListDiagnostics

if ($EvidenceTier -eq 'Exhaustive') {
  $PreviousEvidenceTier = $env:HUM_CANONICAL_SEAL_EVIDENCE_TIER
  try {
    $env:HUM_CANONICAL_SEAL_EVIDENCE_TIER = 'exhaustive'
    $Stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    Reset-ExactRustSelectorCredits
    Invoke-ExactRustTest `
      'exhaustive canonical-seal pair matrix: F1=630 F2=4950 F3/F4=8646 total=14226' `
      $Cargo `
      'parser::tests::exhaustive_canonical_seal_pair_matrix_is_complete_and_nonzero'
    $Stopwatch.Stop()
    Write-Host (
      'exhaustive canonical-seal evidence passed: ' +
      'seed=0x48554D5F5345414C;f1_pairs=630;f2_pairs=4950;f3_pairs=8646;' +
      "total_pairs=14226;elapsed_seconds=$([math]::Round($Stopwatch.Elapsed.TotalSeconds, 3))"
    )
  } finally {
    if ($null -eq $PreviousEvidenceTier) {
      Remove-Item Env:HUM_CANONICAL_SEAL_EVIDENCE_TIER -ErrorAction SilentlyContinue
    } else {
      $env:HUM_CANONICAL_SEAL_EVIDENCE_TIER = $PreviousEvidenceTier
    }
  }
  return
}

if ($EvidenceTier -notin @('Language', 'Runtime', 'Compiler', 'Fast', 'Wo25UnitA', 'Wo25UnitB', 'Wo25UnitC', 'Wo25UnitCMutation')) {
  throw "unsupported evidence-tier fallthrough: $EvidenceTier"
}

$env:HUM_CANONICAL_SEAL_EVIDENCE_TIER = 'fast'

function Start-HumWindowsCliTiming {
  if ($script:HumWindowsFullPart -cne 'main') { return }
  try {
    if ($null -ne [Environment]::GetEnvironmentVariable('HUM_WINDOWS_CLI_TIMING_DIR')) { return }
    $Identity = Get-HumWindowsCliTimingIdentity
    if ($null -eq $Identity) { return }
    $Directory = Get-HumWindowsCliTimingDirectory $PhaseDiagnostics
    if ($null -eq $Directory -or (Test-Path -LiteralPath $Directory)) { return }
    $null = New-Item -ItemType Directory -Path $Directory -ErrorAction Stop
    [Environment]::SetEnvironmentVariable('HUM_WINDOWS_CLI_TIMING_DIR', $Directory)
    try {
      [IO.File]::WriteAllText((Join-Path $Directory 'activation.txt'), $Identity, [Text.Encoding]::ASCII)
    } catch {
      Finish-HumWindowsCliTiming
      return
    }
    return $true
  } catch {
    # A missing or unavailable observer leaves the native invocation unchanged.
  }
}

function Finish-HumWindowsCliTiming {
  try {
    [Environment]::SetEnvironmentVariable('HUM_WINDOWS_CLI_TIMING_DIR', [NullString]::Value)
  } catch {
    # Restoration errors cannot replace the native result.
  }
}

function Invoke-Native {
  param(
    [string] $Label,
    [string] $FilePath,
    [string[]] $Arguments
  )

  Write-Host "==> $Label"
  $Timing = $null
  if ($Label -ceq 'hum-dev crate tests') { $Timing = Start-HumWindowsCliTiming }
  try {
    & $FilePath @Arguments
    if ($LASTEXITCODE -ne 0) {
      throw "$Label failed with exit code $LASTEXITCODE"
    }
  } finally {
    if ($Timing) { Finish-HumWindowsCliTiming }
  }
}

function Read-NativeOutput {
  param(
    [string] $Label,
    [string] $FilePath,
    [string[]] $Arguments
  )

  Write-Host "==> $Label"
  $Output = & $FilePath @Arguments
  if ($LASTEXITCODE -ne 0) {
    throw "$Label failed with exit code $LASTEXITCODE"
  }

  return ($Output -join "`n")
}
function Read-NativeOutputWithExit {
  param(
    [string] $Label,
    [string] $FilePath,
    [string[]] $Arguments
  )

  Write-Host "==> $Label"
  $PreviousErrorActionPreference = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try {
    $Output = & $FilePath @Arguments 2>&1
    $ExitCode = $LASTEXITCODE
  } finally {
    $ErrorActionPreference = $PreviousErrorActionPreference
  }
  return [pscustomobject] @{
    Output = ($Output -join "`n")
    ExitCode = $ExitCode
  }
}

function Read-NativeChannelsWithExit {
  param(
    [string] $Label,
    [string] $FilePath,
    [string[]] $Arguments
  )

  Write-Host "==> $Label"
  if (@($Arguments | Where-Object { $_ -match '\s' }).Count -gt 0) {
    throw "$Label channel capture accepts only whitespace-free smoke-test arguments"
  }
  $StartInfo = New-Object System.Diagnostics.ProcessStartInfo
  $StartInfo.FileName = $FilePath
  $StartInfo.Arguments = ($Arguments -join ' ')
  $StartInfo.UseShellExecute = $false
  $StartInfo.CreateNoWindow = $true
  $StartInfo.RedirectStandardOutput = $true
  $StartInfo.RedirectStandardError = $true
  # Explicit UTF-8 decoding at the Hum capture boundary. The hum compiler
  # emits UTF-8; without this, .NET decodes using the system default
  # (e.g., Windows-1252), corrupting non-ASCII diagnostics like U+00E9.
  # This is scoped to the capture, not a global console/env change.
  $StartInfo.StandardOutputEncoding = [System.Text.Encoding]::UTF8
  $StartInfo.StandardErrorEncoding = [System.Text.Encoding]::UTF8
  $Process = New-Object System.Diagnostics.Process
  $Process.StartInfo = $StartInfo
  if (-not $Process.Start()) {
    throw "$Label could not start"
  }
  $StdoutTask = $Process.StandardOutput.ReadToEndAsync()
  $StderrTask = $Process.StandardError.ReadToEndAsync()
  $Process.WaitForExit()
  return [pscustomobject] @{
    Stdout = $StdoutTask.Result
    Stderr = $StderrTask.Result
    ExitCode = $Process.ExitCode
  }
}

function Read-NativeArgumentListWithExit {
  param(
    [string] $Label,
    [string] $FilePath,
    [string[]] $Arguments
  )

  Write-Host "==> $Label"
  $StartInfo = New-Object System.Diagnostics.ProcessStartInfo
  $StartInfo.FileName = $FilePath
  foreach ($Argument in $Arguments) { $StartInfo.ArgumentList.Add($Argument) }
  $StartInfo.UseShellExecute = $false
  $StartInfo.CreateNoWindow = $true
  $StartInfo.RedirectStandardOutput = $true
  $StartInfo.RedirectStandardError = $true
  # Explicit UTF-8 decoding at the Hum capture boundary (see
  # Read-NativeChannelsWithExit). Scoped to the capture, not global.
  $StartInfo.StandardOutputEncoding = [System.Text.Encoding]::UTF8
  $StartInfo.StandardErrorEncoding = [System.Text.Encoding]::UTF8
  $Process = New-Object System.Diagnostics.Process
  $Process.StartInfo = $StartInfo
  if (-not $Process.Start()) {
    throw "$Label could not start"
  }
  $StdoutTask = $Process.StandardOutput.ReadToEndAsync()
  $StderrTask = $Process.StandardError.ReadToEndAsync()
  $Process.WaitForExit()
  return [pscustomobject] @{
    Stdout = $StdoutTask.Result
    Stderr = $StderrTask.Result
    ExitCode = $Process.ExitCode
  }
}

function Read-NativeBytesWithExit {
  param(
    [string] $Label,
    [string] $FilePath,
    [string[]] $Arguments,
    [int] $TimeoutMilliseconds = 120000
  )

  Write-Host "==> $Label"
  $StartInfo = New-Object System.Diagnostics.ProcessStartInfo
  $StartInfo.FileName = $FilePath
  foreach ($Argument in $Arguments) { $StartInfo.ArgumentList.Add($Argument) }
  $StartInfo.UseShellExecute = $false
  $StartInfo.CreateNoWindow = $true
  # Redirect stdin and close it immediately: a child must never block
  # waiting on input the harness will never send.
  $StartInfo.RedirectStandardInput = $true
  $StartInfo.RedirectStandardOutput = $true
  $StartInfo.RedirectStandardError = $true
  $Process = New-Object System.Diagnostics.Process
  $Process.StartInfo = $StartInfo
  if (-not $Process.Start()) {
    throw "$Label could not start"
  }
  $Process.StandardInput.Close()
  # Drain both pipes concurrently. A sequential stdout-then-stderr read
  # deadlocks permanently when the child fills the stderr pipe buffer
  # while the harness drains stdout (Session AG Windows hang, validation
  # run 35906343427: preflight killed at the 3000 s deadline, hiding the
  # real failure behind an empty log).
  $StdoutBytes = New-Object System.IO.MemoryStream
  try {
    $StdoutTask = $Process.StandardOutput.BaseStream.CopyToAsync($StdoutBytes)
    $StderrTask = $Process.StandardError.ReadToEndAsync()
    if (-not $Process.WaitForExit($TimeoutMilliseconds)) {
      try { $Process.Kill($true) } catch { }
      $Process.WaitForExit()
      $null = $StderrTask.Wait(5000)
      $PartialStderr = if ($StderrTask.IsCompleted) { $StderrTask.Result } else { '' }
      throw "$Label timed out after ${TimeoutMilliseconds}ms; stderr so far: $PartialStderr"
    }
    $null = $StdoutTask.Wait($TimeoutMilliseconds)
    $null = $StderrTask.Wait($TimeoutMilliseconds)
    return [pscustomobject] @{
      Bytes = $StdoutBytes.ToArray()
      Stderr = if ($StderrTask.IsCompleted) { $StderrTask.Result } else { '' }
      ExitCode = $Process.ExitCode
    }
  } finally {
    $StdoutBytes.Dispose()
    $Process.Dispose()
  }
}

function ConvertTo-UbuntuPwshResolutionEncodedCommand {
  param([string] $Command)

  $ExpectedCommand = '$a=@(Get-Command pwsh -CommandType Application -All -ErrorAction Stop);if($a.Count -eq 0){exit 86};$s=[string]($a[0].Source);if([string]::IsNullOrEmpty($s)-or $s.IndexOfAny([char[]]@(13,10,0)) -ge 0){exit 87};[Console]::Out.Write($s)'
  $ExpectedEncoded = 'JABhAD0AQAAoAEcAZQB0AC0AQwBvAG0AbQBhAG4AZAAgAHAAdwBzAGgAIAAtAEMAbwBtAG0AYQBuAGQAVAB5AHAAZQAgAEEAcABwAGwAaQBjAGEAdABpAG8AbgAgAC0AQQBsAGwAIAAtAEUAcgByAG8AcgBBAGMAdABpAG8AbgAgAFMAdABvAHAAKQA7AGkAZgAoACQAYQAuAEMAbwB1AG4AdAAgAC0AZQBxACAAMAApAHsAZQB4AGkAdAAgADgANgB9ADsAJABzAD0AWwBzAHQAcgBpAG4AZwBdACgAJABhAFsAMABdAC4AUwBvAHUAcgBjAGUAKQA7AGkAZgAoAFsAcwB0AHIAaQBuAGcAXQA6ADoASQBzAE4AdQBsAGwATwByAEUAbQBwAHQAeQAoACQAcwApAC0AbwByACAAJABzAC4ASQBuAGQAZQB4AE8AZgBBAG4AeQAoAFsAYwBoAGEAcgBbAF0AXQBAACgAMQAzACwAMQAwACwAMAApACkAIAAtAGcAZQAgADAAKQB7AGUAeABpAHQAIAA4ADcAfQA7AFsAQwBvAG4AcwBvAGwAZQBdADoAOgBPAHUAdAAuAFcAcgBpAHQAZQAoACQAcwApAA=='
  $ExpectedSha256 = '419fd0feda5efca97c5810e085d5e6246756fbb2656cfe36bec8f3758b475dfe'
  if ($Command -cne $ExpectedCommand) {
    throw 'Ubuntu pwsh resolution command drifted'
  }
  $Encoding = New-Object System.Text.UnicodeEncoding($false, $false, $true)
  $Bytes = [byte[]] $Encoding.GetBytes($Command)
  if ($Bytes.Length -ne ($Command.Length * 2) -or
      ($Bytes.Length -ge 2 -and $Bytes[0] -eq 0xff -and $Bytes[1] -eq 0xfe)) {
    throw 'Ubuntu pwsh resolution command is not BOM-free UTF-16LE'
  }
  $Encoded = [Convert]::ToBase64String($Bytes)
  if ($Encoded -cne $ExpectedEncoded -or $Encoded -match '\s') {
    throw 'Ubuntu pwsh resolution encoded command identity mismatch'
  }
  $Hasher = [System.Security.Cryptography.SHA256]::Create()
  try {
    $CommandSha256 = (($Hasher.ComputeHash($Bytes) | ForEach-Object { $_.ToString('x2') }) -join '')
  } finally {
    $Hasher.Dispose()
  }
  if ($CommandSha256 -cne $ExpectedSha256) {
    throw 'Ubuntu pwsh resolution UTF-16LE byte identity mismatch'
  }
  $Decoded = [byte[]] [Convert]::FromBase64String($Encoded)
  $BytesMatch = $Bytes.Length -eq $Decoded.Length
  for ($Index = 0; $BytesMatch -and $Index -lt $Bytes.Length; $Index++) {
    $BytesMatch = $Bytes[$Index] -eq $Decoded[$Index]
  }
  if (-not $BytesMatch -or $Encoding.GetString($Decoded) -cne $Command -or
      [Convert]::ToBase64String($Decoded) -cne $Encoded) {
    throw 'Ubuntu pwsh resolution encoded command failed canonical round trip'
  }
  $Encoded
}

function ConvertTo-UbuntuPwshSafePathBase64 {
  param([string] $Path)

  if ([string]::IsNullOrEmpty($Path) -or $Path.Length -gt 4096 -or
      -not [System.IO.Path]::IsPathRooted($Path) -or
      [regex]::IsMatch($Path, '[\x00-\x1f\x7f]')) {
    return '<invalid>'
  }
  $Utf8 = New-Object System.Text.UTF8Encoding($false, $true)
  return [Convert]::ToBase64String([byte[]] $Utf8.GetBytes($Path))
}

function Assert-UbuntuPwshResolutionCapture {
  param([object] $Capture, [string] $ExpectedPath)

  $Stdout = if ($null -eq $Capture.Stdout) { '' } else { [string] $Capture.Stdout }
  $Stderr = if ($null -eq $Capture.Stderr) { '' } else { [string] $Capture.Stderr }
  $ObservedCount = if ($Stdout.Length -eq 0) { 0 } else { [regex]::Matches($Stdout, "`n").Count + 1 }
  $ObservedPathBase64 = ConvertTo-UbuntuPwshSafePathBase64 $Stdout
  $ExpectedPathBase64 = ConvertTo-UbuntuPwshSafePathBase64 $ExpectedPath
  $ExitCode = if ($null -eq $Capture.ExitCode) { 'null' } else { [string] $Capture.ExitCode }
  $Matches = (
    $Capture.ExitCode -eq 0 -and
    $Stderr.Length -eq 0 -and
    $ObservedCount -eq 1 -and
    $ObservedPathBase64 -cne '<invalid>' -and
    [string]::Equals($Stdout, $ExpectedPath, [System.StringComparison]::Ordinal)
  )
  if (-not $Matches) {
    throw (
      'Ubuntu fresh child pwsh identity mismatch: ' +
      "expected_count=1;expected_path_base64=$ExpectedPathBase64;" +
      "observed_count=$ObservedCount;observed_path_base64=$ObservedPathBase64;" +
      "stdout_chars=$($Stdout.Length);stderr_chars=$($Stderr.Length);exit_code=$ExitCode"
    )
  }
  return $Stdout
}

function Assert-UbuntuPwshResolutionArguments {
  param([string[]] $Arguments, [string] $ExpectedEncoded)

  $Expected = @('-NoLogo', '-NoProfile', '-NonInteractive', '-EncodedCommand', $ExpectedEncoded)
  if (($Arguments -join "`n") -cne ($Expected -join "`n") -or
      @($Arguments | Where-Object { $_ -match '\s' }).Count -ne 0) {
    throw 'Ubuntu pwsh resolution argument vector is not the authenticated whitespace-free form'
  }
}

function Invoke-UbuntuPwshResolutionSelfTests {
  param([string] $Command, [string] $Encoded)

  $FirstPath = [System.IO.Path]::GetFullPath((Join-Path ([System.IO.Path]::GetTempPath()) 'hum-pwsh-first'))
  $SecondPath = [System.IO.Path]::GetFullPath((Join-Path ([System.IO.Path]::GetTempPath()) 'hum-pwsh-second'))
  $Applications = @(
    [pscustomobject] @{ Source = $FirstPath },
    [pscustomobject] @{ Source = $SecondPath }
  )
  $SelectedFirst = Select-FirstApplicationSource $Applications 'synthetic pwsh selection'
  $SelectedAgain = Select-FirstApplicationSource $Applications 'synthetic pwsh selection repeat'
  if ($SelectedFirst -cne $FirstPath -or $SelectedAgain -cne $FirstPath -or $SelectedFirst -match '[\r\n]') {
    throw 'Ubuntu pwsh selection did not retain one stable first application'
  }
  if ((ConvertTo-UbuntuPwshResolutionEncodedCommand $Command) -cne $Encoded) {
    throw 'Ubuntu pwsh resolution self-test lost canonical encoding identity'
  }
  $ExactCapture = [pscustomobject] @{ Stdout = $FirstPath; Stderr = ''; ExitCode = 0 }
  if ((Assert-UbuntuPwshResolutionCapture $ExactCapture $FirstPath) -cne $FirstPath) {
    throw 'Ubuntu pwsh resolution exact capture was not accepted'
  }
  foreach ($Mutation in @(
    [pscustomobject] @{ Label = 'empty'; Capture = [pscustomobject] @{ Stdout = ''; Stderr = ''; ExitCode = 0 } },
    [pscustomobject] @{ Label = 'duplicate'; Capture = [pscustomobject] @{ Stdout = "$FirstPath`n$FirstPath"; Stderr = ''; ExitCode = 0 } },
    [pscustomobject] @{ Label = 'malformed'; Capture = [pscustomobject] @{ Stdout = "$FirstPath`r"; Stderr = ''; ExitCode = 0 } },
    [pscustomobject] @{ Label = 'nonzero'; Capture = [pscustomobject] @{ Stdout = $FirstPath; Stderr = ''; ExitCode = 87 } },
    [pscustomobject] @{ Label = 'stderr'; Capture = [pscustomobject] @{ Stdout = $FirstPath; Stderr = 'bounded failure'; ExitCode = 0 } }
  )) {
    $Rejected = $false
    try { $null = Assert-UbuntuPwshResolutionCapture $Mutation.Capture $FirstPath }
    catch { $Rejected = $true }
    if (-not $Rejected) { throw "Ubuntu pwsh resolution $($Mutation.Label) mutation was accepted" }
  }
  $Arguments = @('-NoLogo', '-NoProfile', '-NonInteractive', '-EncodedCommand', $Encoded)
  Assert-UbuntuPwshResolutionArguments $Arguments $Encoded
  $WhitespaceMutation = @('-NoLogo', '-NoProfile', '-NonInteractive', '-Command', $Command)
  $WhitespaceRejected = $false
  try { Assert-UbuntuPwshResolutionArguments $WhitespaceMutation $Encoded }
  catch { $WhitespaceRejected = $true }
  if (-not $WhitespaceRejected) { throw 'Ubuntu whitespace-bearing command mutation was accepted' }
}

function Assert-ExactRustSelectorLedger {
  param([string[]] $Credits)

  $ExpectedByteCount = 10028
  $Frozen124ByteCount = 9571
  $Frozen124Sha256 = '2d601c76bbf6340b98871945540f29273128ea03760ff36b038cb1f659c8c656'
  $Published112ByteCount = 8713
  $Published112Sha256 = '3b838200974c7034ae244b4cfd25f8f9f9c979875281be923f956ca6adc4c8de'
  $FrozenByteCount = 8324
  $FrozenSha256 = '58a2ca9f27e73d01e763547a6a084bd0737a145e2cd59a596b578949177940f2'
  $Wo23Appendix = @(
    'app_entry::tests::canonical_native_program_layout_is_ordered_and_load_bearing',
    'backend_input::tests::canonical_integer_sign_backend_input_is_exact_and_nonforgeable',
    'ir_verify::tests::integer_sign_artifact_rejection_matrix_is_complete',
    'backend_cranelift::tests::integer_sign_lowering_is_source_driven_and_load_bearing',
    'main::tests::native_integer_sign_run_is_authority_bound_and_platform_exact'
  )
  $Wo24Appendix = @(
    'native_program::tests::native_feature_discrimination_is_typed_and_load_bearing',
    'backend_input::tests::canonical_hello_world_backend_input_is_exact_and_nonforgeable',
    'ir_verify::tests::hello_world_artifact_rejection_matrix_is_complete',
    'backend_cranelift::tests::hello_world_lowering_is_source_driven_and_load_bearing',
    'diagnostic_catalog::tests::unsupported_native_feature_catalog_projection_is_exact',
    'main::tests::native_hello_world_run_is_authority_bound_and_platform_exact'
  )
  $Wo25UnitAAppendix = @('commit_message::tests::canonical_rule_is_portable_and_exact', 'identity::tests::candidate_identity_binds_commit_tree_index_and_paths', 'summary::tests::evidence_summary_v1_is_canonical_and_hash_bound', 'cleanup::tests::owned_resources_close_on_every_controlled_terminal_path', 'command::tests::evidence_profiles_are_typed_and_fail_closed', 'cli::legacy_equivalence_preserves_exit_stages_and_stream_hashes')
  $Wo25UnitBAppendix = @('status::tests::job_summary_binds_run_attempt_job_sha_tree_and_platform', 'status::tests::status_review_consumes_summaries_without_full_logs', 'workorder::tests::status_facts_touch_only_authenticated_mutable_regions', 'summary::tests::cross_platform_status_agreement_is_exact')
  $Wo25UnitCAppendix = @('shell::tests::pwsh7_adapter_is_thin_declarative_and_environment_bound', 'commit_message::tests::legacy_hook_corpus_matches_portable_rule', 'cli::preflight_repairs_stop_before_state_changing_launch')
  $Items = @($Credits)
  $Unique = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
  foreach ($Item in $Items) {
    if ([string]::IsNullOrEmpty($Item) -or
        -not [regex]::IsMatch($Item, '^[A-Za-z_][A-Za-z0-9_]*(?:::[A-Za-z_][A-Za-z0-9_]*)+$')) {
      throw "exact Rust selector inventory contains an invalid selector: '$Item'"
    }
    $null = $Unique.Add($Item)
  }
  if ($Items.Count -ne 131 -or $Unique.Count -ne 131) {
    throw "exact Rust selector inventory must credit 131 case-sensitive unique tests, credited $($Items.Count) invocations and $($Unique.Count) unique tests"
  }
  if ([string]::Join("`n", $Items[107..111]) -cne [string]::Join("`n", $Wo23Appendix)) {
    throw 'Work Order 23 exact Rust selectors must occupy only ordinals 108 through 112 in canonical order'
  }
  if ([string]::Join("`n", $Items[112..117]) -cne [string]::Join("`n", $Wo24Appendix)) {
    throw 'Work Order 24 exact Rust selectors must occupy only ordinals 113 through 118 in canonical order'
  }
  if ([string]::Join("`n", $Items[118..123]) -cne [string]::Join("`n", $Wo25UnitAAppendix)) {
    throw 'Work Order 25 Unit A exact Rust selectors must occupy only ordinals 119 through 124 in canonical order'
  }
  if ([string]::Join("`n", $Items[124..127]) -cne [string]::Join("`n", $Wo25UnitBAppendix)) { throw 'Work Order 25 Unit B exact Rust selectors must occupy only ordinals 125 through 128 in canonical order' }
  if ([string]::Join("`n", $Items[128..130]) -cne [string]::Join("`n", $Wo25UnitCAppendix)) { throw 'Work Order 25 Unit C exact Rust selectors must occupy only ordinals 129 through 131 in canonical order' }

  $CanonicalText = ($Items -join "`n") + "`n"
  $Encoding = New-Object System.Text.UTF8Encoding($false, $true)
  [byte[]] $Bytes = $Encoding.GetBytes($CanonicalText)
  $LfCount = 0
  $CrCount = 0
  foreach ($Byte in $Bytes) {
    if ($Byte -eq 10) { $LfCount++ }
    if ($Byte -eq 13) { $CrCount++ }
  }
  if ($Bytes.Length -ne $ExpectedByteCount -or $LfCount -ne 131 -or $CrCount -ne 0 -or
      $Bytes[$Bytes.Length - 1] -ne 10 -or
      ($Bytes.Length -ge 3 -and $Bytes[0] -eq 0xef -and $Bytes[1] -eq 0xbb -and $Bytes[2] -eq 0xbf) -or
      $Encoding.GetString($Bytes) -cne $CanonicalText) {
    throw "exact Rust selector canonical serialization drifted: bytes=$($Bytes.Length) lf=$LfCount cr=$CrCount"
  }
  $Hasher = [System.Security.Cryptography.SHA256]::Create()
  try {
    $Sha256 = (($Hasher.ComputeHash($Bytes) | ForEach-Object { $_.ToString('x2') }) -join '')
  } finally {
    $Hasher.Dispose()
  }
  $script:ExactRustSelectorLedgerSha256 = $Sha256
  $Frozen124Text = ($Items[0..123] -join "`n") + "`n"
  [byte[]] $Frozen124Bytes = $Encoding.GetBytes($Frozen124Text)
  $Frozen124Hasher = [System.Security.Cryptography.SHA256]::Create()
  try { $Frozen124Observed = (($Frozen124Hasher.ComputeHash($Frozen124Bytes) | ForEach-Object { $_.ToString('x2') }) -join '') } finally { $Frozen124Hasher.Dispose() }
  if ($Frozen124Bytes.Length -ne $Frozen124ByteCount -or $Frozen124Observed -cne $Frozen124Sha256) { throw "frozen 124-selector prefix drifted: bytes=$($Frozen124Bytes.Length) sha256=$Frozen124Observed" }
  $Published112Text = ($Items[0..111] -join "`n") + "`n"
  [byte[]] $Published112Bytes = $Encoding.GetBytes($Published112Text)
  $Published112Hasher = [System.Security.Cryptography.SHA256]::Create()
  try { $Published112Observed = (($Published112Hasher.ComputeHash($Published112Bytes) | ForEach-Object { $_.ToString('x2') }) -join '') } finally { $Published112Hasher.Dispose() }
  if ($Published112Bytes.Length -ne $Published112ByteCount -or $Published112Observed -cne $Published112Sha256) {
    throw "published 112-selector prefix drifted: bytes=$($Published112Bytes.Length) sha256=$Published112Observed"
  }
  $FrozenText = ($Items[0..106] -join "`n") + "`n"
  [byte[]] $FrozenBytes = $Encoding.GetBytes($FrozenText)
  $FrozenHasher = [System.Security.Cryptography.SHA256]::Create()
  try { $FrozenObserved = (($FrozenHasher.ComputeHash($FrozenBytes) | ForEach-Object { $_.ToString('x2') }) -join '') } finally { $FrozenHasher.Dispose() }
  if ($FrozenBytes.Length -ne $FrozenByteCount -or $FrozenObserved -cne $FrozenSha256) {
    throw "original frozen 107-selector prefix drifted: bytes=$($FrozenBytes.Length) sha256=$FrozenObserved"
  }
}

function Assert-ExactRustSelectorLedgerRejects {
  param([string[]] $Credits, [string] $Label)

  $Rejected = $false
  try { Assert-ExactRustSelectorLedger -Credits $Credits }
  catch { $Rejected = $true }
  if (-not $Rejected) { throw "exact Rust selector ledger accepted $Label" }
}

function Get-ExactRustSelectorOrdinalIndex {
  param([string[]] $Selectors, [string] $Selector)

  for ($Index = 0; $Index -lt $Selectors.Count; $Index++) {
    if ($Selectors[$Index] -ceq $Selector) { return $Index }
  }
  throw "exact Rust selector mutation fixture lost $Selector"
}

function Invoke-ExactRustSelectorLedgerMutationTests {
  param([string[]] $Credits, [string[]] $PreservedNamedSelectors)

  $Wo22UnitASelectors = @(
    'ir_verify::tests::canonical_minimal_add_artifact_corruption_matrix_is_complete',
    'ir_verify::tests::verified_backend_input_is_sealed_typed_and_lifetime_bound'
  )
  $Wo22UnitBSelectors = @(
    'backend_cranelift::tests::verified_minimal_add_emits_checked_cranelift_ir',
    'backend_cranelift::tests::minimal_add_jit_probe_matrix_is_exact',
    'backend_cranelift::tests::backend_go_no_go_rows_are_complete_and_load_bearing',
    'backend_cranelift::tests::unsupported_targets_are_explicit_no_go'
  )
  $Wo23UnitASelectors = @(
    'app_entry::tests::canonical_native_program_layout_is_ordered_and_load_bearing',
    'backend_input::tests::canonical_integer_sign_backend_input_is_exact_and_nonforgeable',
    'ir_verify::tests::integer_sign_artifact_rejection_matrix_is_complete',
    'backend_cranelift::tests::integer_sign_lowering_is_source_driven_and_load_bearing',
    'main::tests::native_integer_sign_run_is_authority_bound_and_platform_exact'
  )
  $Wo24UnitASelectors = @(
    'native_program::tests::native_feature_discrimination_is_typed_and_load_bearing',
    'backend_input::tests::canonical_hello_world_backend_input_is_exact_and_nonforgeable',
    'ir_verify::tests::hello_world_artifact_rejection_matrix_is_complete',
    'backend_cranelift::tests::hello_world_lowering_is_source_driven_and_load_bearing',
    'diagnostic_catalog::tests::unsupported_native_feature_catalog_projection_is_exact',
    'main::tests::native_hello_world_run_is_authority_bound_and_platform_exact'
  )
  $Wo25UnitASelectors = @('commit_message::tests::canonical_rule_is_portable_and_exact', 'identity::tests::candidate_identity_binds_commit_tree_index_and_paths', 'summary::tests::evidence_summary_v1_is_canonical_and_hash_bound', 'cleanup::tests::owned_resources_close_on_every_controlled_terminal_path', 'command::tests::evidence_profiles_are_typed_and_fail_closed', 'cli::legacy_equivalence_preserves_exit_stages_and_stream_hashes')
  $Wo25UnitBSelectors = @('status::tests::job_summary_binds_run_attempt_job_sha_tree_and_platform', 'status::tests::status_review_consumes_summaries_without_full_logs', 'workorder::tests::status_facts_touch_only_authenticated_mutable_regions', 'summary::tests::cross_platform_status_agreement_is_exact')
  Assert-ExactRustSelectorLedger -Credits $Credits
  foreach ($Selector in @($Wo22UnitASelectors) + @($Wo22UnitBSelectors) + @($Wo23UnitASelectors) + @($Wo24UnitASelectors) + @($Wo25UnitASelectors) + @($Wo25UnitBSelectors)) {
    $Removal = @($Credits | Where-Object { $_ -cne $Selector })
    Assert-ExactRustSelectorLedgerRejects -Credits $Removal -Label "removal of $Selector"
    $Duplicate = @($Credits) + $Selector
    Assert-ExactRustSelectorLedgerRejects -Credits $Duplicate -Label "duplication of $Selector"
    $Substitution = [string[]] $Credits.Clone()
    $Substitution[(Get-ExactRustSelectorOrdinalIndex -Selectors $Substitution -Selector $Selector)] = "$Selector-substituted"
    Assert-ExactRustSelectorLedgerRejects -Credits $Substitution -Label "substitution of $Selector"
  }

  $Fabricated = @($Wo22UnitASelectors)
  for ($Index = 1; $Index -le 126; $Index++) { $Fabricated += ('fabricated::selector_{0:D3}' -f $Index) }
  Assert-ExactRustSelectorLedgerRejects -Credits $Fabricated -Label 'two Unit A selectors plus 126 fabricated selectors'

  $PreservedAndFabricated = @($PreservedNamedSelectors) + @($Wo22UnitASelectors) + @($Wo22UnitBSelectors)
  for ($Index = $PreservedAndFabricated.Count; $Index -lt 131; $Index++) {
    $PreservedAndFabricated += ('fabricated::preserved_replacement_{0:D3}' -f $Index)
  }
  Assert-ExactRustSelectorLedgerRejects -Credits $PreservedAndFabricated -Label 'preserved named obligations plus fabricated replacements'

  $CaseChanged = [string[]] $Credits.Clone()
  $OlderRequired = 'typed_failure::tests::exact_call_spans_and_identifier_ownership_fail_closed'
  $CaseChanged[(Get-ExactRustSelectorOrdinalIndex -Selectors $CaseChanged -Selector $OlderRequired)] = $OlderRequired.ToUpperInvariant()
  Assert-ExactRustSelectorLedgerRejects -Credits $CaseChanged -Label 'case change of an older required selector'

  $RequiredReplacement = [string[]] $Credits.Clone()
  $RequiredReplacement[(Get-ExactRustSelectorOrdinalIndex -Selectors $RequiredReplacement -Selector $Wo22UnitASelectors[0])] = 'parser::tests::exhaustive_canonical_seal_pair_matrix_is_complete_and_nonzero'
  Assert-ExactRustSelectorLedgerRejects -Credits $RequiredReplacement -Label 'required selector replaced by a different real selector'

  $UnmentionedReplacement = [string[]] $Credits.Clone()
  $Unmentioned = 'parser::tests::recursive_h0010_consumer_is_complete_and_load_bearing'
  $UnmentionedReplacement[(Get-ExactRustSelectorOrdinalIndex -Selectors $UnmentionedReplacement -Selector $Unmentioned)] = 'parser::tests::parses_task_with_sections'
  Assert-ExactRustSelectorLedgerRejects -Credits $UnmentionedReplacement -Label 'otherwise unmentioned selector replacement'

  $Reordered = [string[]] $Credits.Clone()
  $Swap = $Reordered[0]
  $Reordered[0] = $Reordered[1]
  $Reordered[1] = $Swap
  Assert-ExactRustSelectorLedgerRejects -Credits $Reordered -Label 'selector reordering'

  Assert-ExactRustSelectorLedgerRejects -Credits @($Credits[0..($Credits.Count - 2)]) -Label 'missing selector'
  $DuplicateAtSameCardinality = [string[]] $Credits.Clone()
  $DuplicateAtSameCardinality[$DuplicateAtSameCardinality.Count - 1] = $DuplicateAtSameCardinality[0]
  Assert-ExactRustSelectorLedgerRejects -Credits $DuplicateAtSameCardinality -Label 'duplicate selector at unchanged invocation count'
}

function Invoke-RepoScript {
  param(
    [string] $Label,
    [string] $RelativePath,
    [string[]] $Arguments = @()
  )

  Write-Host "==> $Label"
  $global:LASTEXITCODE = 0
  & (Join-Path $PSScriptRoot $RelativePath) @Arguments
  if ($LASTEXITCODE -ne 0) {
    throw "$Label failed with exit code $LASTEXITCODE"
  }
}

function Assert-Json {
  param(
    [string] $Label,
    [string] $Text
  )

  Write-Host "==> parse $Label"
  $Text | ConvertFrom-Json | Out-Null
}

function Get-GraphItems {
  param([object[]] $Items)

  foreach ($Item in @($Items)) {
    if ($null -eq $Item) {
      continue
    }

    $Item
    if ($null -ne $Item.items) {
      Get-GraphItems @($Item.items)
    }
  }
}

function Assert-ReferenceEvidenceCoverage {
  param([object] $Graph)

  Write-Host '==> reference fixture evidence coverage smoke'
  $EvidenceObligations = @()
  foreach ($File in @($Graph.files)) {
    foreach ($Item in Get-GraphItems @($File.items)) {
      if ($Item.kind -eq 'task' -and $null -ne $Item.evidence_obligations) {
        $EvidenceObligations += @($Item.evidence_obligations)
      }
    }
  }

  if ($EvidenceObligations.Count -eq 0) {
    throw 'reference fixture graph JSON has no evidence obligations'
  }

  $Unlinked = @($EvidenceObligations | Where-Object {
    $_.verification_status -ne 'linked' -or $null -eq $_.linked_evidence -or @($_.linked_evidence).Count -eq 0
  })
  if ($Unlinked.Count -gt 0) {
    $Details = ($Unlinked | ForEach-Object {
      "  $($_.id) covers '$($_.covers)' with status '$($_.verification_status)'"
    }) -join "`n"
    throw "reference fixture has unlinked evidence obligations:`n$Details"
  }
}

function Assert-TextMateSnapshot {
  param([string] $Generated)

  Write-Host '==> generated TextMate grammar matches snapshot'
  if (-not $Generated.EndsWith("`n")) {
    $Generated += "`n"
  }

  $SnapshotPath = Join-Path (Join-Path (Join-Path $RepoRoot 'editors') 'textmate') 'hum.tmLanguage.json'
  $Snapshot = [System.IO.File]::ReadAllText($SnapshotPath)
  if ($Snapshot -ne $Generated) {
    throw 'editors/textmate/hum.tmLanguage.json is stale; run tools/update_textmate_grammar.ps1'
  }
}

function Assert-ReadmeHumExamplesMatch {
  Write-Host '==> README Hum examples match fixtures'
  $ReadmePath = Join-Path $RepoRoot 'README.md'
  $Readme = [System.IO.File]::ReadAllText($ReadmePath)
  $Pattern = '<!-- hum-example:start (?<path>[^\r\n]+) -->\s*```hum\r?\n(?<code>.*?)\r?\n```\s*<!-- hum-example:end -->'
  $Matches = [System.Text.RegularExpressions.Regex]::Matches($Readme, $Pattern, [System.Text.RegularExpressions.RegexOptions]::Singleline)
  if ($Matches.Count -lt 2) {
    throw 'README.md must contain at least two checked hum-example blocks'
  }

  foreach ($Match in $Matches) {
    $Relative = $Match.Groups['path'].Value.Trim()
    $FixturePath = Join-Path $RepoRoot ($Relative -replace '/', [System.IO.Path]::DirectorySeparatorChar)
    if (-not (Test-Path -LiteralPath $FixturePath)) {
      throw "README hum-example fixture is missing: $Relative"
    }
    $Fixture = [System.IO.File]::ReadAllText($FixturePath).Replace(([string][char]13 + [string][char]10), [string][char]10)
    $Code = $Match.Groups['code'].Value.Replace(([string][char]13 + [string][char]10), [string][char]10)
    if (-not $Fixture.Contains($Code)) {
      throw "README hum-example block does not match fixture text: $Relative"
    }
  }
}

function Test-Wo22ByteArraysEqual {
  param(
    [AllowEmptyCollection()] [byte[]] $Expected,
    [AllowEmptyCollection()] [byte[]] $Actual
  )

  if ($null -eq $Expected -or $null -eq $Actual -or $Expected.Length -ne $Actual.Length) {
    return $false
  }
  for ($Index = 0; $Index -lt $Expected.Length; $Index++) {
    if ([int] $Expected[$Index] -ne [int] $Actual[$Index]) {
      return $false
    }
  }
  return $true
}

function Assert-Wo22ActivePolicySection {
  param([string] $RelativePath, [string] $Heading, [string[]] $Clauses)
  $Text = [System.IO.File]::ReadAllText((Join-Path $RepoRoot $RelativePath)); $Active = [regex]::Replace($Text, '(?s)<!--.*?-->', '')
  $Active = [regex]::Replace($Active, '(?ms)^```[^\r\n]*\r?\n.*?^```\s*$|^~~~[^\r\n]*\r?\n.*?^~~~\s*$', ''); $Pattern = '(?ms)^' + [regex]::Escape($Heading) + '\r?\n(?<body>.*?)(?=^#{1,6}\s|\z)'
  $Sections = [regex]::Matches($Active, $Pattern); if ($Sections.Count -ne 1) { throw "Work Order 22 active policy section is missing or duplicate: $RelativePath $Heading" }
  $Body = [regex]::Replace($Sections[0].Groups['body'].Value, '\s+', ' ').Trim()
  if ([regex]::IsMatch($Body, '(?is)#!\[forbid\(unsafe_code\)\]|\bno\s+third-party\s+(?:crates|dependencies)\b|\b(?:compiler|main\s+crate)\b.{0,48}\b(?:forbids?\s+(?:all\s+)?unsafe|unsafe-free)\b')) { throw "Work Order 22 active policy section restored a stale absolute claim: $RelativePath" }
  foreach ($Clause in $Clauses) { if (-not [regex]::IsMatch($Body, $Clause, [System.Text.RegularExpressions.RegexOptions]::CultureInvariant)) { throw "Work Order 22 active policy section lost semantic clause '$Clause': $RelativePath" } }
}

function Invoke-Wo22UnsafeBoundaryCompilerEvidence {
  param([string] $Cargo, [string] $BackendPath)

  $OriginalBytes = [System.IO.File]::ReadAllBytes($BackendPath)
  $Utf8 = New-Object System.Text.UTF8Encoding($false, $true)
  $Original = $Utf8.GetString($OriginalBytes)
  $FunctionNeedle = 'fn invoke_finalized_uniform('
  $FunctionIndex = $Original.IndexOf($FunctionNeedle, [System.StringComparison]::Ordinal)
  $Allow = '#[allow(unsafe_code)]' + "`n"
  $AllowIndex = $FunctionIndex - $Allow.Length
  if ($FunctionIndex -lt 0 -or $FunctionIndex -ne $Original.LastIndexOf($FunctionNeedle, [System.StringComparison]::Ordinal) -or
      $AllowIndex -lt 0 -or $Original.Substring($AllowIndex, $Allow.Length) -cne $Allow) {
    throw 'Work Order 22 unsafe allowance is not attached to invoke_finalized_uniform'
  }
  Invoke-Native 'Work Order 22 normal compiler check before unsafe-boundary proof' $Cargo @('check', '--all-targets')
  try {
    [System.IO.File]::WriteAllBytes($BackendPath, $Utf8.GetBytes($Original.Remove($AllowIndex, $Allow.Length)))
    $Failure = Read-NativeChannelsWithExit 'Work Order 22 removed unsafe allowance compiler proof' $Cargo @('check', '--bin', 'hum', '--message-format=json')
  } finally {
    [System.IO.File]::WriteAllBytes($BackendPath, $OriginalBytes)
  }
  if (-not (Test-Wo22ByteArraysEqual $OriginalBytes ([System.IO.File]::ReadAllBytes($BackendPath)))) { throw 'Work Order 22 unsafe-boundary proof did not restore the exact backend source' }
  $Diagnostics = @($Failure.Stdout -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.reason -ceq 'compiler-message' } | ForEach-Object { $_.message })
  $UnsafeDiagnostics = @($Diagnostics | Where-Object { $null -ne $_.code -and $_.code.code -ceq 'unsafe_code' })
  $ActionableErrors = @($Diagnostics | Where-Object { $_.level -ceq 'error' -and ($null -ne $_.code -or @($_.spans | Where-Object { $_.is_primary }).Count -gt 0) })
  $Primary = @($UnsafeDiagnostics | ForEach-Object { $_.spans } | Where-Object { $_.is_primary })
  $BoundaryLines = @($Primary | ForEach-Object { $_.text } | Where-Object { $_.text -ceq '    let status = unsafe {' })
  $Highlighted = if ($BoundaryLines.Count -eq 1) { $BoundaryLines[0].text.Substring($BoundaryLines[0].highlight_start - 1, $BoundaryLines[0].highlight_end - $BoundaryLines[0].highlight_start) } else { '' }
  $Finished = @($Failure.Stdout -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.reason -ceq 'build-finished' })
  if ($Failure.ExitCode -ne 101 -or $UnsafeDiagnostics.Count -ne 1 -or $ActionableErrors.Count -ne 1 -or $Primary.Count -ne 1 -or
      (($Primary[0].file_name -replace '\\', '/') -cne 'src/backend_cranelift.rs') -or
      $BoundaryLines.Count -ne 1 -or $Highlighted -cne 'unsafe {' -or
      $Finished.Count -ne 1 -or $Finished[0].success -ne $false) {
    throw 'Work Order 22 removed allowance must expose only the executable unsafe_code boundary'
  }
  Invoke-Native 'Work Order 22 normal compiler check after unsafe-boundary proof' $Cargo @('check', '--all-targets')
}

function Invoke-Wo22BackendPredicateMutationEvidence {
  param([string] $Cargo, [string] $BackendPath, [string] $OnlyLabel = '')

  $Selector = 'backend_cranelift::tests::backend_go_no_go_rows_are_complete_and_load_bearing'
  $ProbeSelector = 'backend_cranelift::tests::minimal_add_jit_probe_matrix_is_exact'
  $Mutations = @(
    [pscustomobject] @{ Label = 'B01 capability admission'; Selector = $Selector; Needle = 'fault_at(fault, 0) || input.schema() != crate::backend_input::BACKEND_INPUT_SCHEMA'; Replacement = 'fault_at(fault, 0) && input.schema() != crate::backend_input::BACKEND_INPUT_SCHEMA' },
    [pscustomobject] @{ Label = 'B02 pinned versions'; Selector = $Selector; Needle = 'fault_at(fault, 1) || pinned_versions != [CRANELIFT_VERSION; 5]'; Replacement = 'fault_at(fault, 1) && pinned_versions != [CRANELIFT_VERSION; 5]' },
    [pscustomobject] @{ Label = 'B03 declaration plan'; Selector = $Selector; Needle = 'let declaration_symbol = linkage_symbol;'; Replacement = 'let declaration_symbol = "hum_fn_substituted";'; RequiredFailureFragment = 'B03 linkage consumption' },
    [pscustomobject] @{ Label = 'B04 ABI facts'; Selector = $Selector; Needle = 'let (left, right, result_slot) = (params[0], params[1], params[2]);'; Replacement = 'let (left, right, result_slot) = (params[1], params[0], params[2]);'; RequiredFailureFragment = 'B04 parameter-order consumption' },
    [pscustomobject] @{ Label = 'B05 checked-add selection'; Selector = $Selector; Needle = 'let overflow_operation = verified_operator(&mut evidence, input);'; Replacement = 'let overflow_operation = "checked_add";'; RequiredFailureFragment = 'B05 operator-getter consumption' },
    [pscustomobject] @{
      Label = 'B06 overflow edge'
      Selector = $Selector
      Needle = 'fault_at(fault, 5)' + "`n" + '        || overflow_type != "signed_64"' + "`n" + '        || overflow_behavior != "runtime_trap_on_overflow"'
      Replacement = 'fault_at(fault, 5)' + "`n" + '        && (overflow_type != "signed_64"' + "`n" + '            || overflow_behavior != "runtime_trap_on_overflow")'
      AdditionalChanges = @(
        [pscustomobject] @{
          Needle = 'fault_at(fault, 5) || clif.matches("brif").count() != 1 || clif.matches("store").count() != 1'
          Replacement = 'fault_at(fault, 5) && (clif.matches("brif").count() != 1 || clif.matches("store").count() != 1)'
        }
      )
      OwnedSites = @('verified overflow type/behavior edge', 'emitted brif/store control flow')
      RequiredFailureFragment = 'assertion failed: !report.go()'
    },
    [pscustomobject] @{
      Label = 'B07 source location'
      Selector = $Selector
      Needle = 'fault_at(fault, 6) || source_location.is_none()'
      Replacement = 'fault_at(fault, 6) && source_location.is_none()'
      AdditionalChanges = @(
        [pscustomobject] @{
          Needle = 'fault_at(fault, 6)' + "`n" + '        || !clif.contains(&SourceLoc::new(source_location).to_string())' + "`n" + '        || SourceLoc::new(source_location).is_default()'
          Replacement = 'fault_at(fault, 6)' + "`n" + '        && (!clif.contains(&SourceLoc::new(source_location).to_string())' + "`n" + '            || SourceLoc::new(source_location).is_default())'
        }
      )
      OwnedSites = @('verified span-to-SourceLoc conversion', 'emitted non-default SourceLoc')
      RequiredFailureFragment = 'assertion failed: !report.go()'
    },
    [pscustomobject] @{
      Label = 'B08 host target predicate'
      Selector = $Selector
      Needle = 'fault_at(fault, 7)' + "`n" + '        || !target_is_required('
      Replacement = 'fault_at(fault, 7)' + "`n" + '        && !target_is_required('
      AdditionalChanges = @(
        [pscustomobject] @{
          Needle = 'if flag_builder.set("use_colocated_libcalls", "false").is_err()' + "`n" + '        || flag_builder.set("is_pic", "false").is_err()' + "`n" + '    {'
          Replacement = 'if fault_at(fault, 7)' + "`n" + '        && (flag_builder.set("use_colocated_libcalls", "false").is_err()' + "`n" + '            || flag_builder.set("is_pic", "false").is_err())' + "`n" + '    {'
        },
        [pscustomobject] @{
          Needle = 'let isa_builder = match cranelift_native::builder() {' + "`n" + '        Ok(builder) => builder,' + "`n" + '        Err(error) => stop!(7, format!("native ISA builder unavailable: {error}")),' + "`n" + '    };'
          Replacement = 'let isa_builder = cranelift_native::builder()' + "`n" + '        .expect("B08 mutation bypassed native ISA builder disposition");'
        },
        [pscustomobject] @{
          Needle = 'let isa = match isa_builder.finish(settings::Flags::new(flag_builder)) {' + "`n" + '        Ok(isa) => isa,' + "`n" + '        Err(error) => stop!(7, format!("native ISA initialization failed: {error}")),' + "`n" + '    };'
          Replacement = 'let isa = isa_builder' + "`n" + '        .finish(settings::Flags::new(flag_builder))' + "`n" + '        .expect("B08 mutation bypassed native ISA initialization disposition");'
        },
        [pscustomobject] @{
          Needle = 'if !matches!(' + "`n" + '        evidence.target_triple.as_str(),' + "`n" + '        "x86_64-pc-windows-msvc" | "x86_64-unknown-linux-gnu"' + "`n" + '    ) {'
          Replacement = 'if fault_at(fault, 7)' + "`n" + '        && !matches!(' + "`n" + '            evidence.target_triple.as_str(),' + "`n" + '            "x86_64-pc-windows-msvc" | "x86_64-unknown-linux-gnu"' + "`n" + '        )' + "`n" + '    {'
        }
      )
      OwnedSites = @('required host predicate', 'required JIT flag disposition', 'native ISA builder disposition', 'native ISA finish disposition', 'final required triple')
      RequiredFailureFragment = 'assertion failed: !report.go()'
    },
    [pscustomobject] @{
      Label = 'B09 CLIF verifier disposition'
      Selector = $Selector
      Needle = 'let verification = verify_function(&context.func, module.isa());'
      Replacement = 'let verification: cranelift_codegen::verifier::VerifierResult<()> = Ok(());'
      OwnedSites = @('Cranelift verifier disposition')
      RequiredFailureFragment = 'cranelift_verification_failed'
    },
    [pscustomobject] @{
      Label = 'B10 declaration disposition'
      Selector = $Selector
      Needle = 'fault_at(fault, 9) || declaration.is_err()'
      Replacement = 'fault_at(fault, 9) && declaration.is_err()'
      OwnedSites = @('JIT declaration disposition')
      RequiredFailureFragment = 'assertion failed: !report.go()'
    },
    [pscustomobject] @{
      Label = 'B11 definition disposition'
      Selector = $Selector
      Needle = 'fault_at(fault, 10) || definition.is_err()'
      Replacement = 'fault_at(fault, 10) && definition.is_err()'
      OwnedSites = @('JIT definition disposition')
      RequiredFailureFragment = 'assertion failed: !report.go()'
    },
    [pscustomobject] @{
      Label = 'B12 finalization disposition'
      Selector = $Selector
      Needle = 'fault_at(fault, 11) || finalization.is_err()'
      Replacement = 'fault_at(fault, 11) && finalization.is_err()'
      AdditionalChanges = @(
        [pscustomobject] @{
          Needle = 'let code = module.get_finalized_function(function_id);' + "`n" + '    if code.is_null() {' + "`n" + '        stop!(11, "finalized code pointer was null");' + "`n" + '    }'
          Replacement = 'let code = module.get_finalized_function(function_id);' + "`n" + '    if fault_at(fault, 11) && code.is_null() {' + "`n" + '        stop!(11, "finalized code pointer was null");' + "`n" + '    }'
        }
      )
      OwnedSites = @('JIT finalization disposition', 'non-null finalized code pointer')
      RequiredFailureFragment = 'assertion failed: !report.go()'
    },
    [pscustomobject] @{
      Label = 'B13 ordinary execution'
      Selector = $Selector
      Needle = 'let code = evidence' + "`n" + '            .compiled' + "`n" + '            .as_ref()' + "`n" + '            .expect("compiled probe retained")' + "`n" + '            .code;' + "`n" + '        let status = invoke_finalized_uniform(' + "`n" + '            code,' + "`n" + '            left,' + "`n" + '            right,' + "`n" + '            &mut result_slot,' + "`n" + '            &mut evidence.consumption,' + "`n" + '            1,' + "`n" + '        );'
      Replacement = 'let status = {' + "`n" + '            result_slot = left.checked_add(right).expect("ordinary probe is in range");' + "`n" + '            0' + "`n" + '        };'
      OwnedSites = @('ordinary finalized JIT invocation')
      RequiredFailureFragment = 'B13 finalized ordinary invocation'
    },
    [pscustomobject] @{
      Label = 'B14 overflow execution'
      Selector = $Selector
      Needle = 'let code = evidence' + "`n" + '            .compiled' + "`n" + '            .as_ref()' + "`n" + '            .expect("compiled probe retained")' + "`n" + '            .code;' + "`n" + '        let status = invoke_finalized_uniform(' + "`n" + '            code,' + "`n" + '            left,' + "`n" + '            right,' + "`n" + '            &mut result_slot,' + "`n" + '            &mut evidence.consumption,' + "`n" + '            2,' + "`n" + '        );'
      Replacement = 'let status = 1;'
      OwnedSites = @('overflow finalized JIT invocation')
      RequiredFailureFragment = 'B14 finalized overflow invocation'
    },
    [pscustomobject] @{
      Label = 'B15 aggregate evidence'
      Selector = $Selector
      Needle = 'fault_at(fault, 14) || !backend_evidence_is_complete(&evidence)'
      Replacement = 'fault_at(fault, 14) && !backend_evidence_is_complete(&evidence)'
      OwnedSites = @('aggregate evidence/readiness disposition')
      RequiredFailureFragment = 'assertion failed: !report.go()'
    },
    [pscustomobject] @{ Label = 'B14 overflow store ordering'; Selector = $ProbeSelector; Needle = ('let (sum, overflowed) = builder.ins().sadd_overflow(left, right);' + "`n" + '        builder.ins().brif(overflowed, overflow, &[], success, &[]);' + "`n" + '        builder.switch_to_block(success);' + "`n" + '        builder' + "`n" + '            .ins()' + "`n" + '            .store(MemFlagsData::new(), sum, result_slot, 0);'); Replacement = ('let (sum, overflowed) = builder.ins().sadd_overflow(left, right);' + "`n" + '        builder' + "`n" + '            .ins()' + "`n" + '            .store(MemFlagsData::new(), sum, result_slot, 0);' + "`n" + '        builder.ins().brif(overflowed, overflow, &[], success, &[]);' + "`n" + '        builder.switch_to_block(success);') }
  )

  $SelectedMutations = @($Mutations | Where-Object {
      [string]::IsNullOrEmpty($OnlyLabel) -or $_.Label -ceq $OnlyLabel
    })
  if (-not [string]::IsNullOrEmpty($OnlyLabel) -and $SelectedMutations.Count -ne 1) {
    throw "Work Order 22 focused production mutation label is missing or duplicate: $OnlyLabel"
  }

  $OriginalBytes = [System.IO.File]::ReadAllBytes($BackendPath)
  $Utf8 = New-Object System.Text.UTF8Encoding($false, $true)
  $Original = $Utf8.GetString($OriginalBytes)
  if (-not (Test-Wo22ByteArraysEqual $OriginalBytes $Utf8.GetBytes($Original))) {
    throw 'Work Order 22 backend mutation source is not canonical BOM-free UTF-8'
  }
  $Wo22Admission = $null
  try {
    $Wo22Admission = New-Wo22RustTargetAdmission $Cargo $BackendPath $OriginalBytes $Mutations
    foreach ($Mutation in $SelectedMutations) {
      $Needles = @($Mutation.Needle)
      $Replacements = @($Mutation.Replacement)
      $AdditionalNeedle = $Mutation.PSObject.Properties['AdditionalNeedle']
      if ($null -ne $AdditionalNeedle) {
        $Needles += $AdditionalNeedle.Value
        $Replacements += $Mutation.PSObject.Properties['AdditionalReplacement'].Value
      }
      $AdditionalChanges = $Mutation.PSObject.Properties['AdditionalChanges']
      if ($null -ne $AdditionalChanges) {
        foreach ($Change in @($AdditionalChanges.Value)) {
          $Needles += $Change.Needle
          $Replacements += $Change.Replacement
        }
      }
      $OwnedSitesProperty = $Mutation.PSObject.Properties['OwnedSites']
      if ($null -ne $OwnedSitesProperty -and @($OwnedSitesProperty.Value).Count -ne $Needles.Count) {
        throw "Work Order 22 $($Mutation.Label) ownership map does not bind every mutation arm"
      }
      $Mutated = $Original
      for ($Index = 0; $Index -lt $Needles.Count; $Index++) {
        if ([regex]::Matches($Original, [regex]::Escape($Needles[$Index])).Count -ne 1) {
          throw "Work Order 22 $($Mutation.Label) production mutation arm $($Index + 1) is missing or duplicate"
        }
        $Next = $Mutated.Replace($Needles[$Index], $Replacements[$Index])
        if ([string]::Equals($Next, $Mutated, [System.StringComparison]::Ordinal)) {
          throw "Work Order 22 $($Mutation.Label) production mutation arm $($Index + 1) did not change initialized source"
        }
        $Mutated = $Next
      }
      if ([string]::Equals($Mutated, $Original, [System.StringComparison]::Ordinal)) {
        throw "Work Order 22 $($Mutation.Label) did not change initialized production source"
      }
      $MutationExecutionLabel = "Work Order 22 $($Mutation.Label) guarded production mutation"
      $CreditsBefore = @(Get-ExactRustSelectorCredits)
      $ResultOutput = New-Object 'System.Collections.Generic.List[string]'
      $ResultFailure = $null
      try {
        [System.IO.File]::WriteAllText($BackendPath, $Mutated, $Utf8)
        try {
          & { Invoke-ExactRustTest $MutationExecutionLabel $Cargo $Mutation.Selector -Wo22Admission $Wo22Admission -Wo22MutationBytes ($Utf8.GetBytes($Mutated)) } 6>&1 |
            ForEach-Object { $ResultOutput.Add($_.ToString()) }
        } catch {
          $ResultFailure = $_
        }
      } finally {
        [System.IO.File]::WriteAllBytes($BackendPath, $OriginalBytes)
      }
      $RunningCounts = @($ResultOutput | ForEach-Object { if ($_ -match '^running (?<count>[0-9]+) tests?$') { [int] $Matches['count'] } })
      $NamedResults = @($ResultOutput | Where-Object { $_ -match '^test .+ \.\.\. (?:ok|FAILED|ignored)$' })
      $NamedFailure = @($NamedResults | Where-Object { $_ -ceq "test $($Mutation.Selector) ... FAILED" })
      $FailureSummary = @($ResultOutput | Where-Object { $_ -match '^test result: FAILED\. 0 passed; 1 failed; 0 ignored; 0 measured; [0-9]+ filtered out;' })
      $CompileErrors = @($ResultOutput | Where-Object { $_ -match '^error\[E[0-9]+\]' })
      $CreditsAfter = @(Get-ExactRustSelectorCredits)
      $CreditsUnchanged = $CreditsBefore.Count -eq $CreditsAfter.Count -and [string]::Join("`n", $CreditsBefore) -ceq [string]::Join("`n", $CreditsAfter)
      if ($null -eq $ResultFailure -or
          $ResultFailure.Exception.Message -cne "$MutationExecutionLabel failed with exit code 101" -or
          $RunningCounts.Count -eq 0 -or ($RunningCounts | Measure-Object -Sum).Sum -ne 1 -or
          $NamedResults.Count -ne 1 -or $NamedFailure.Count -ne 1 -or $FailureSummary.Count -ne 1 -or
          $CompileErrors.Count -ne 0 -or -not $CreditsUnchanged) {
        $ResultOutput | ForEach-Object { Write-Host $_ }
        throw "Work Order 22 $($Mutation.Label) did not fail the intended permanent selector"
      }
      $RequiredFailureFragment = $Mutation.PSObject.Properties['RequiredFailureFragment']
      if ($null -ne $RequiredFailureFragment -and
          -not ([string]::Join("`n", $ResultOutput)).Contains($RequiredFailureFragment.Value)) {
        $ResultOutput | ForEach-Object { Write-Host $_ }
        throw "Work Order 22 $($Mutation.Label) did not reach its required escaped disposition"
      }
      if (-not (Test-Wo22ByteArraysEqual $OriginalBytes ([System.IO.File]::ReadAllBytes($BackendPath)))) {
        throw "Work Order 22 $($Mutation.Label) did not restore the exact backend source"
      }
      Write-Host "ok - Work Order 22 $($Mutation.Label) production mutation rejected"
    }
  } finally {
    try { [System.IO.File]::WriteAllBytes($BackendPath, $OriginalBytes) } finally { Close-Wo22RustTargetAdmission $Wo22Admission }
  }
}

function Invoke-Wo23UnitAProductionMutationEvidence {
  param([string] $Cargo, [string] $OnlyLabel = '')

  $LayoutSelector = 'app_entry::tests::canonical_native_program_layout_is_ordered_and_load_bearing'
  $BackendSelector = 'backend_cranelift::tests::integer_sign_lowering_is_source_driven_and_load_bearing'
  $ProbeRowsSelector = 'backend_cranelift::tests::backend_go_no_go_rows_are_complete_and_load_bearing'
  $Mutations = @(
    [pscustomobject] @{ Label = 'M01 live artifact identity'; Path = 'src/ir_verify.rs'; Selector = 'ir_verify::tests::integer_sign_artifact_rejection_matrix_is_complete'; RequiredFailureFragments = @('assertion failed: result.is_err()'); Changes = @(
      [pscustomobject] @{ Owner = 'final live artifact/factory binding'; Needle = ('if live.bytes() != artifact {' + "`n" + '        return Err("integer_sign_artifact_live_binding_mismatch_v1");' + "`n" + '    }'); Replacement = ('if false && live.bytes() != artifact {' + "`n" + '        return Err("integer_sign_artifact_live_binding_mismatch_v1");' + "`n" + '    }') }
    ) },
    [pscustomobject] @{ Label = 'M02 signed condition'; Path = 'src/backend_cranelift.rs'; Selector = $BackendSelector; RequiredFailureFragments = @('left: "positive"', 'right: "negative"'); Changes = @(
      [pscustomobject] @{ Owner = 'verified signed-less-than lowering'; Needle = 'let is_negative = builder.ins().icmp_imm(IntCC::SignedLessThan, argument, 0);'; Replacement = 'let is_negative = builder.ins().icmp_imm(IntCC::SignedGreaterThan, argument, 0);' },
      [pscustomobject] @{ Owner = 'signed-less-than CLIF shape admission'; Needle = '|| !clif.contains("icmp slt")'; Replacement = '|| false && !clif.contains("icmp slt")' }
    ) },
    [pscustomobject] @{ Label = 'M03 source literal getter'; Path = 'src/backend_cranelift.rs'; Selector = $BackendSelector; RequiredFailureFragments = @('left: (', '"negative"', 'right: (', '"below"'); Changes = @(
      [pscustomobject] @{ Owner = 'verified source-literal selection'; Needle = 'literal: branch.literal.clone(),'; Replacement = 'literal: ["negative", "zero", "positive"][result_slot as usize].to_string(),' }
    ) },
    [pscustomobject] @{ Label = 'M04 operator consent'; Path = 'src/run.rs'; Selector = 'main::tests::native_integer_sign_run_is_authority_bound_and_platform_exact'; RequiredFailureFragments = @('operator consent must precede native argument handling'); Changes = @(
      [pscustomobject] @{ Owner = 'pre-JIT stdout.write consent'; Needle = (') -> Result<NativeIntegerSignRun, String> {' + "`n" + '    let decision = grant_policy.stdout_write_decision();' + "`n" + '    if decision != GrantDecision::Allowed {'); Replacement = (') -> Result<NativeIntegerSignRun, String> {' + "`n" + '    let decision = grant_policy.stdout_write_decision();' + "`n" + '    if false && decision != GrantDecision::Allowed {') }
    ) },
    [pscustomobject] @{ Label = 'M05 required target'; Path = 'src/backend_cranelift.rs'; Selector = $ProbeRowsSelector; RequiredFailureFragments = @('assertion failed: !report.go() && report.structurally_valid() && report.backend_ready == 0'); Changes = @(
      [pscustomobject] @{ Owner = 'required target/ISA NO_GO predicate'; Needle = ('if fault_at(fault, 7)' + "`n" + '        || !target_is_required(' + "`n" + '            std::env::consts::ARCH,' + "`n" + '            std::env::consts::OS,' + "`n" + '            host_target_environment(),' + "`n" + '        )' + "`n" + '    {'); Replacement = ('if false' + "`n" + '        && (fault_at(fault, 7)' + "`n" + '            || !target_is_required(' + "`n" + '                std::env::consts::ARCH,' + "`n" + '                std::env::consts::OS,' + "`n" + '                host_target_environment(),' + "`n" + '            ))' + "`n" + '    {') }
    ) },
    [pscustomobject] @{ Label = 'M06 finalized one-store evidence'; Path = 'src/backend_cranelift.rs'; Selector = $BackendSelector; RequiredFailureFragments = @('left: 2', 'right: 1'); Changes = @(
      [pscustomobject] @{ Owner = 'exact-one result-tag store predicate'; Needle = ('if clif.matches("brif").count() != 2' + "`n" + '        || clif.matches("store").count() != 1'); Replacement = ('if clif.matches("brif").count() != 2' + "`n" + '        || false') },
      [pscustomobject] @{ Owner = 'malformed duplicate result-tag store'; Needle = ('let selected = builder.block_params(emit)[0];' + "`n" + '        builder' + "`n" + '            .ins()' + "`n" + '            .store(MemFlagsData::new(), selected, result_slot, 0);'); Replacement = ('let selected = builder.block_params(emit)[0];' + "`n" + '        builder' + "`n" + '            .ins()' + "`n" + '            .store(MemFlagsData::new(), selected, result_slot, 0);' + "`n" + '        builder' + "`n" + '            .ins()' + "`n" + '            .store(MemFlagsData::new(), selected, result_slot, 0);') }
    ) },
    [pscustomobject] @{ Label = 'M07 module count'; Path = 'src/app_entry.rs'; Selector = $LayoutSelector; RequiredFailureFragments = @('M07 missing and duplicate module cases must both retain H0634 without panic'); Changes = @(
      [pscustomobject] @{ Owner = 'module occurrence cardinality'; Needle = 'if occurrences.len() != 1 {'; Replacement = 'if false && occurrences.len() != 1 {' }
    ) },
    [pscustomobject] @{ Label = 'M08 module first'; Path = 'src/app_entry.rs'; Selector = $LayoutSelector; RequiredFailureFragments = @('M08 late module must retain its H0634 reason'); Changes = @(
      [pscustomobject] @{ Owner = 'module-first predicate'; Needle = ('if occurrence.is_some_and(|occurrence| {' + "`n" + '        file.items' + "`n" + '            .iter()' + "`n" + '            .any(|item| item.span().line < occurrence.span.line)' + "`n" + '    }) {'); Replacement = ('if false && occurrence.is_some_and(|occurrence| {' + "`n" + '        file.items' + "`n" + '            .iter()' + "`n" + '            .any(|item| item.span().line < occurrence.span.line)' + "`n" + '    }) {') }
    ) },
    [pscustomobject] @{ Label = 'M09 type before app'; Path = 'src/app_entry.rs'; Selector = $LayoutSelector; RequiredFailureFragments = @('M09 type-after-app must retain its H0634 reason'); Changes = @(
      [pscustomobject] @{ Owner = 'type-before-app predicate'; Needle = 'if file.items[app_index + 1..]'; Replacement = 'if false && file.items[app_index + 1..]' }
    ) },
    [pscustomobject] @{ Label = 'M10 app finality'; Path = 'src/app_entry.rs'; Selector = $LayoutSelector; RequiredFailureFragments = @('M10 semantic-item-after-app must retain its H0634 reason'); Changes = @(
      [pscustomobject] @{ Owner = 'post-app non-type finality predicate'; Needle = '.find(|item| !matches!(item, Item::Type(_)))'; Replacement = '.find(|_| false)' }
    ) },
    [pscustomobject] @{ Label = 'M11 first entry task'; Path = 'src/app_entry.rs'; Selector = $LayoutSelector; RequiredFailureFragments = @('M11 start_not_first and helper_before_start must both retain entry-order H0634'); Changes = @(
      [pscustomobject] @{ Owner = 'first direct-child entry identity'; Needle = 'if !std::ptr::eq(first_task, accepted_entry.task)'; Replacement = 'if false && !std::ptr::eq(first_task, accepted_entry.task)' }
    ) },
    [pscustomobject] @{ Label = 'M12 path module app identity'; Path = 'src/app_entry.rs'; Selector = $LayoutSelector; RequiredFailureFragments = @('M12 filename stem, module suffix, and app name must each retain identity H0634'); Changes = @(
      [pscustomobject] @{ Owner = 'generic normalized path/module/app identity opening'; Needle = ('if retained' + "`n" + '        .as_ref()'); Replacement = ('if false && (retained' + "`n" + '        .as_ref()') },
      [pscustomobject] @{ Owner = 'generic normalized path/module/app identity closing'; Needle = '|| accepted_entry.is_none_or(|entry| !std::ptr::eq(*app, entry.app))'; Replacement = '|| accepted_entry.is_none_or(|entry| !std::ptr::eq(*app, entry.app)))' }
    ) },
    [pscustomobject] @{ Label = 'M13 exhaustive pre-app kinds'; Path = 'src/app_entry.rs'; Selector = $LayoutSelector; RequiredFailureFragments = @('M13 Store, Task, and Test must each retain illegal-item H0634'); Changes = @(
      [pscustomobject] @{ Owner = 'exhaustive pre-app item-kind predicate'; Needle = (@(
        '            Item::Store(_) | Item::Task(_) | Item::Test(_) => {',
        '                return native_layout_rejected(',
        '                    "illegal_pre_app_item_v0",',
        '                    Some(item.span().clone()),',
        '                    Vec::new(),',
        '                    format!(',
        '                        "canonical native program forbids top-level `{}` before its app",',
        '                        item.kind()',
        '                    ),',
        '                );',
        '            }'
      ) -join "`n"); Replacement = '            Item::Store(_) | Item::Task(_) | Item::Test(_) => {}' }
    ) }
  )

  $Utf8 = New-Object System.Text.UTF8Encoding($false, $true)
  $Selected = @($Mutations | Where-Object { [string]::IsNullOrEmpty($OnlyLabel) -or $_.Label -ceq $OnlyLabel })
  if (-not [string]::IsNullOrEmpty($OnlyLabel) -and $Selected.Count -ne 1) { throw "Work Order 23 focused mutation is missing or duplicate: $OnlyLabel" }
  foreach ($Mutation in $Selected) {
    $Path = Join-Path $RepoRoot $Mutation.Path
    $OriginalBytes = [System.IO.File]::ReadAllBytes($Path)
    $Original = $Utf8.GetString($OriginalBytes)
    if (-not (Test-Wo22ByteArraysEqual $OriginalBytes $Utf8.GetBytes($Original))) { throw "Work Order 23 $($Mutation.Label) source is not canonical UTF-8" }
    $M01AssertionLine = 0
    $M02AssertionLine = 0
    if ($Mutation.Label -ceq 'M01 live artifact identity') {
      $M01SelectorBodies = [regex]::Matches($Original, '(?s)#\[test\]\r?\n\s*fn integer_sign_artifact_rejection_matrix_is_complete\(\) \{(?<body>.*?)\r?\n    \}\r?\n\r?\n    fn subject\(\)')
      if ($M01SelectorBodies.Count -ne 1) { throw 'Work Order 23 M01 selector body is missing or duplicate' }
      $M01Body = $M01SelectorBodies[0].Groups['body'].Value
      $M01OwnedAssertions = [regex]::Matches($M01Body, 'assert!\(result\.is_err\(\)\);')
      if ($M01OwnedAssertions.Count -ne 1 -or
          [regex]::Matches($M01Body, 'for mutation in mutations \{').Count -ne 1 -or
          [regex]::Matches($M01Body, 'let result = with_verified_integer_sign_backend_input\(').Count -ne 1 -or
          [regex]::Matches($M01Body, '(?m)^\s*&mutation,$').Count -ne 1 -or
          [regex]::Matches($M01Body, 'assert_ne!\(mutation, golden\);').Count -ne 1) { throw 'Work Order 23 M01 Cargo-visible assertion is not uniquely bound to the altered-artifact rejection loop' }
      $M01AssertionOffset = $M01SelectorBodies[0].Groups['body'].Index + $M01OwnedAssertions[0].Index
      $M01AssertionLine = 1 + [regex]::Matches($Original.Substring(0, $M01AssertionOffset), "`n").Count
    }
    if ($Mutation.Label -ceq 'M02 signed condition') {
      $M02SelectorBodies = [regex]::Matches($Original, '(?s)#\[test\]\r?\n\s*fn integer_sign_lowering_is_source_driven_and_load_bearing\(\) \{(?<body>.*?)\r?\n    \}\r?\n\r?\n    #\[test\]\r?\n    fn minimal_add_jit_probe_matrix_is_exact\(\)')
      if ($M02SelectorBodies.Count -ne 1) { throw 'Work Order 23 M02 selector body is missing or duplicate' }
      $M02Body = $M02SelectorBodies[0].Groups['body'].Value
      $M02LiteralAssertions = [regex]::Matches($M02Body, 'assert_eq!\(execution\.literal, expected_literal\);')
      $M02TagAssertions = [regex]::Matches($M02Body, 'assert_eq!\(execution\.tag, expected_tag\);')
      if ($M02LiteralAssertions.Count -ne 1 -or $M02TagAssertions.Count -ne 1 -or
          $M02LiteralAssertions[0].Index -ge $M02TagAssertions[0].Index) { throw 'Work Order 23 M02 literal assertion must be unique and precede the supplemental tag assertion' }
      $M02AssertionOffset = $M02SelectorBodies[0].Groups['body'].Index + $M02LiteralAssertions[0].Index
      $M02AssertionLine = 1 + [regex]::Matches($Original.Substring(0, $M02AssertionOffset), "`n").Count
    }
    $Mutated = $Original
    foreach ($Change in $Mutation.Changes) {
      if ([regex]::Matches($Mutated, [regex]::Escape($Change.Needle)).Count -ne 1) { throw "Work Order 23 $($Mutation.Label) owner '$($Change.Owner)' is missing or duplicate" }
      $Next = $Mutated.Replace($Change.Needle, $Change.Replacement)
      if ([string]::Equals($Next, $Mutated, [System.StringComparison]::Ordinal)) { throw "Work Order 23 $($Mutation.Label) did not change initialized source" }
      $Mutated = $Next
    }
    $MutationExecutionLabel = "Work Order 23 $($Mutation.Label) guarded production mutation"
    $CreditsBefore = @(Get-ExactRustSelectorCredits)
    $Output = New-Object 'System.Collections.Generic.List[string]'
    $Failure = $null
    try {
      [System.IO.File]::WriteAllText($Path, $Mutated, $Utf8)
      try { & { Invoke-ExactRustTest $MutationExecutionLabel $Cargo $Mutation.Selector } 6>&1 | ForEach-Object { $Output.Add($_.ToString()) } } catch { $Failure = $_ }
    } finally {
      [System.IO.File]::WriteAllBytes($Path, $OriginalBytes)
    }
    $Named = @($Output | Where-Object { $_ -match '^test .+ \.\.\. (?:ok|FAILED|ignored)$' })
    $NamedFailure = @($Named | Where-Object { $_ -ceq "test $($Mutation.Selector) ... FAILED" })
    $CompileErrors = @($Output | Where-Object { $_ -match '^error\[E[0-9]+\]' })
    $CreditsAfter = @(Get-ExactRustSelectorCredits)
    $OutputText = [string]::Join("`n", $Output)
    $MissingFailureFragments = @($Mutation.RequiredFailureFragments | Where-Object { $OutputText.IndexOf($_, [System.StringComparison]::Ordinal) -lt 0 })
    $M01DispositionBound = $true
    if ($Mutation.Label -ceq 'M01 live artifact identity') {
      $M01VisibleAssertions = [regex]::Matches($OutputText, 'assertion failed: [^\r\n]+')
      $M01DispositionBound = $M01VisibleAssertions.Count -eq 1 -and
        $M01VisibleAssertions[0].Value -ceq 'assertion failed: result.is_err()' -and
        [regex]::IsMatch($OutputText, "src[\\/]ir_verify\.rs:${M01AssertionLine}:[0-9]+")
    }
    $M02DispositionBound = $true
    if ($Mutation.Label -ceq 'M02 signed condition') {
      $M02DispositionBound = [regex]::Matches($OutputText, 'left: "positive"').Count -eq 1 -and
        [regex]::Matches($OutputText, 'right: "negative"').Count -eq 1 -and
        [regex]::IsMatch($OutputText, "src[\\/]backend_cranelift\.rs:${M02AssertionLine}:[0-9]+") -and
        -not $OutputText.Contains('integer-sign CLIF shape verification failed')
    }
    if ($null -eq $Failure -or $Failure.Exception.Message -cne "$MutationExecutionLabel failed with exit code 101" -or
        $Named.Count -ne 1 -or $NamedFailure.Count -ne 1 -or $CompileErrors.Count -ne 0 -or
        $MissingFailureFragments.Count -ne 0 -or -not $M01DispositionBound -or -not $M02DispositionBound -or
        [regex]::IsMatch($OutputText, 'index out of bounds|called `Option::unwrap\(\)`|module occurrence checked above|duplicate module H0634|unreachable code reached') -or
        $CreditsBefore.Count -ne $CreditsAfter.Count -or
        [string]::Join("`n", $CreditsBefore) -cne [string]::Join("`n", $CreditsAfter)) {
      $Output | ForEach-Object { Write-Host $_ }
      throw "Work Order 23 $($Mutation.Label) did not expose its row-owned escaped disposition"
    }
    if (-not (Test-Wo22ByteArraysEqual $OriginalBytes ([System.IO.File]::ReadAllBytes($Path)))) { throw "Work Order 23 $($Mutation.Label) did not restore source bytes" }
    Write-Host "ok - Work Order 23 $($Mutation.Label) production mutation rejected"
  }
}

function Invoke-Wo24UnitAProductionMutationEvidence {
  param([string] $Cargo)

  $Mutations = @(
    [pscustomobject] @{ Label = 'N01 program-neutral feature identity'; Path = 'src/native_program.rs'; Selector = 'native_program::tests::native_feature_discrimination_is_typed_and_load_bearing'; Needle = ('crate::type_check::canonical_constant_text_type_authority(program, layout, diagnostics)' + "`n" + '            .filter(|authority| {'); Replacement = ('crate::type_check::canonical_constant_text_type_authority(program, layout, diagnostics)' + "`n" + '            .filter(|_| layout.app.name == "hello_world")' + "`n" + '            .filter(|authority| {'); AssertionPath = 'src/native_program.rs'; AssertionMessage = 'layout-valid foreign identity reached the wrong typed-feature assertion' },
    [pscustomobject] @{ Label = 'N02 exact constant-Text body admission'; Path = 'src/type_check.rs'; Selector = 'backend_input::tests::canonical_hello_world_backend_input_is_exact_and_nonforgeable'; Needle = 'let [write, returned] = statements.as_slice() else {'; Replacement = 'let [write, .., returned] = statements.as_slice() else {'; AssertionPath = 'src/backend_input.rs'; AssertionMessage = 'unsupported two-write fixture reached backend-artifact issuance' },
    [pscustomobject] @{ Label = 'N03 v2 live artifact equality'; Path = 'src/ir_verify.rs'; Selector = 'ir_verify::tests::hello_world_artifact_rejection_matrix_is_complete'; Needle = ('if live.bytes() != artifact {' + "`n" + '        return Err("constant_text_artifact_live_binding_mismatch_v2");' + "`n" + '    }'); Replacement = ('if false && live.bytes() != artifact {' + "`n" + '        return Err("constant_text_artifact_live_binding_mismatch_v2");' + "`n" + '    }'); AssertionPath = 'src/ir_verify.rs'; AssertionMessage = 'stale or foreign v2 bytes reached the capability callback' },
    [pscustomobject] @{ Label = 'N04 verified source literal getter'; Path = 'src/backend_cranelift.rs'; Selector = 'backend_cranelift::tests::hello_world_lowering_is_source_driven_and_load_bearing'; Needle = 'literal: operation.literal.clone(),'; Replacement = 'literal: "Hello, world!".to_string(),'; AssertionPath = 'src/backend_cranelift.rs'; AssertionMessage = 'Rust literal stopped source-literal artifact/output parity' },
    [pscustomobject] @{ Label = 'N05 exact finalized invocation evidence'; Path = 'src/backend_cranelift.rs'; Selector = 'backend_cranelift::tests::hello_world_lowering_is_source_driven_and_load_bearing'; Needle = 'invocation_count: 1,'; Replacement = 'invocation_count: 2,'; AssertionPath = 'src/backend_cranelift.rs'; AssertionMessage = 'finalized constant-Text invocation count was not exactly one' },
    [pscustomobject] @{ Label = 'N06 deny-first operator consent'; Path = 'src/run.rs'; Selector = 'main::tests::native_hello_world_run_is_authority_bound_and_platform_exact'; Needle = ('pub(crate) fn run_native_constant_text(' + "`n" + '    program: &Program,' + "`n" + '    diagnostics: &[Diagnostic],' + "`n" + '    layout: &crate::app_entry::CanonicalNativeLayout<' + "'_>" + ',' + "`n" + '    authority: &crate::type_check::CanonicalConstantTextTypeAuthority,' + "`n" + '    raw_args: &[OsString],' + "`n" + '    grant_policy: &OperatorGrantPolicy,' + "`n" + '    output_adapter: &mut dyn OutputAdapter,' + "`n" + ') -> Result<NativeConstantTextRun, String> {' + "`n" + '    let decision = grant_policy.stdout_write_decision();' + "`n" + '    if decision != GrantDecision::Allowed {'); Replacement = ('pub(crate) fn run_native_constant_text(' + "`n" + '    program: &Program,' + "`n" + '    diagnostics: &[Diagnostic],' + "`n" + '    layout: &crate::app_entry::CanonicalNativeLayout<' + "'_>" + ',' + "`n" + '    authority: &crate::type_check::CanonicalConstantTextTypeAuthority,' + "`n" + '    raw_args: &[OsString],' + "`n" + '    grant_policy: &OperatorGrantPolicy,' + "`n" + '    output_adapter: &mut dyn OutputAdapter,' + "`n" + ') -> Result<NativeConstantTextRun, String> {' + "`n" + '    let decision = grant_policy.stdout_write_decision();' + "`n" + '    if false && decision != GrantDecision::Allowed {'); AssertionPath = 'src/run.rs'; AssertionMessage = 'denied constant-Text execution reached authenticated JIT or output-adapter activity' },
    [pscustomobject] @{ Label = 'N07 native rejection cannot fall back'; Path = 'src/main.rs'; Selector = 'native_program::tests::native_feature_discrimination_is_typed_and_load_bearing'; Needle = ('pub(crate) fn native_admission_requested(native: bool) -> bool {' + "`n" + '    native' + "`n" + '}'); Replacement = ('pub(crate) fn native_admission_requested(native: bool) -> bool {' + "`n" + '    false && native' + "`n" + '}'); AssertionPath = 'src/native_program.rs'; AssertionMessage = 'native H0635 rejection reached forbidden interpreter fallback output' },
    [pscustomobject] @{ Label = 'N08 required target admission'; Path = 'src/backend_cranelift.rs'; Selector = 'backend_cranelift::tests::hello_world_lowering_is_source_driven_and_load_bearing'; Needle = '("windows", "msvc") | ("linux", "gnu")'; Replacement = '("windows", "msvc") | ("linux", "gnu") | ("macos", "other")'; AssertionPath = 'src/backend_cranelift.rs'; AssertionMessage = 'unsupported target earned forbidden backend-ready evidence' }
  )
  $Utf8 = New-Object System.Text.UTF8Encoding($false, $true)
  $Wo24StageIds = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
  $Wo24StageIds.Add('N01 program-neutral feature identity', 'n01')
  $Wo24StageIds.Add('N02 exact constant-Text body admission', 'n02')
  $Wo24StageIds.Add('N03 v2 live artifact equality', 'n03')
  $Wo24StageIds.Add('N04 verified source literal getter', 'n04')
  $Wo24StageIds.Add('N05 exact finalized invocation evidence', 'n05')
  $Wo24StageIds.Add('N06 deny-first operator consent', 'n06')
  $Wo24StageIds.Add('N07 native rejection cannot fall back', 'n07')
  $Wo24StageIds.Add('N08 required target admission', 'n08')
  $Wo24Generation = New-ExactRustMutationGeneration $RepoRoot $Cargo
  $Wo24MutationRoot = if ($null -eq $Wo24Generation) { $RepoRoot } else { $Wo24Generation.MutableRoot }
  $Wo24PrimaryFailure = $null
  try {
  foreach ($Mutation in $Mutations) {
    if (-not $Wo24StageIds.ContainsKey($Mutation.Label)) { throw 'Work Order 24 stage row identity drifted' }
    $Wo24StagePrefix = 'compiler-front-wo24-' + $Wo24StageIds[$Mutation.Label]
    $Path = Join-Path $Wo24MutationRoot $Mutation.Path
    $OriginalBytes = [System.IO.File]::ReadAllBytes($Path)
    $Original = $Utf8.GetString($OriginalBytes)
    if ([regex]::Matches($Original, [regex]::Escape($Mutation.Needle)).Count -ne 1) { throw "Work Order 24 $($Mutation.Label) production owner is missing or duplicate" }
    $Mutated = $Original.Replace($Mutation.Needle, $Mutation.Replacement)
    if ([string]::Equals($Mutated, $Original, [System.StringComparison]::Ordinal)) { throw "Work Order 24 $($Mutation.Label) did not initialize" }
    $AssertionPath = Join-Path $Wo24MutationRoot $Mutation.AssertionPath
    $AssertionSource = [System.IO.File]::ReadAllText($AssertionPath)
    $AssertionMatches = [regex]::Matches($AssertionSource, [regex]::Escape($Mutation.AssertionMessage))
    if ($AssertionMatches.Count -ne 1) { throw "Work Order 24 $($Mutation.Label) row-owned disposition message is missing or duplicate" }
    $AssertionPrefix = $AssertionSource.Substring(0, $AssertionMatches[0].Index)
    $AssertionOwners = [regex]::Matches($AssertionPrefix, '(?m)^[ \t]*assert(?:_eq|_ne)?!\(')
    if ($AssertionOwners.Count -eq 0) { throw "Work Order 24 $($Mutation.Label) row-owned assertion is missing" }
    $AssertionOwner = $AssertionOwners[$AssertionOwners.Count - 1]
    if ($AssertionMatches[0].Index - ($AssertionOwner.Index + $AssertionOwner.Length) -gt 512) { throw "Work Order 24 $($Mutation.Label) row-owned assertion is not adjacent to its disposition message" }
    $AssertionStartLine = 1 + [regex]::Matches($AssertionSource.Substring(0, $AssertionOwner.Index), "`n").Count
    $AssertionMessageLine = 1 + [regex]::Matches($AssertionSource.Substring(0, $AssertionMatches[0].Index), "`n").Count
    Write-HumPhaseMarker ($Wo24StagePrefix + '-before') 'start'
    try {
    $HonestBeforeLabel = "Work Order 24 $($Mutation.Label) honest selector before mutation"
    $HonestBeforeCredits = @(Get-ExactRustSelectorCredits)
    Invoke-ExactRustTest $HonestBeforeLabel $Cargo $Mutation.Selector -Generation $Wo24Generation
    $HonestBeforeAppendedCredits = @(Get-ExactRustSelectorCredits)
    [string[]] $HonestBeforePrefix = @(if ($HonestBeforeCredits.Count -ne 0) { $HonestBeforeAppendedCredits[0..($HonestBeforeCredits.Count - 1)] })
    if ($HonestBeforeAppendedCredits.Count -ne $HonestBeforeCredits.Count + 1 -or
        $HonestBeforePrefix.Count -ne $HonestBeforeCredits.Count -or
        [string]::Join("`n", $HonestBeforePrefix) -cne [string]::Join("`n", $HonestBeforeCredits) -or
        $HonestBeforeAppendedCredits[$HonestBeforeAppendedCredits.Count - 1] -cne $Mutation.Selector) {
      throw "Work Order 24 $($Mutation.Label) honest-before selector credit append drifted"
    }
    $script:ExactRustSelectorCredits.RemoveAt($HonestBeforeAppendedCredits.Count - 1)
    $HonestBeforeRestoredCredits = @(Get-ExactRustSelectorCredits)
    if ($HonestBeforeRestoredCredits.Count -ne $HonestBeforeCredits.Count -or
        [string]::Join("`n", $HonestBeforeRestoredCredits) -cne [string]::Join("`n", $HonestBeforeCredits)) {
      throw "Work Order 24 $($Mutation.Label) honest-before selector credits were not restored exactly"
    }
      Write-HumPhaseMarker ($Wo24StagePrefix + '-before') 'end' 'completed'
    } catch {
      Write-HumPhaseMarker ($Wo24StagePrefix + '-before') 'end' 'failed'
      throw
    }
    Write-HumPhaseMarker ($Wo24StagePrefix + '-mutation') 'start'
    try {
    $CreditsBefore = @(Get-ExactRustSelectorCredits)
    $Output = New-Object 'System.Collections.Generic.List[string]'
    $Failure = $null
    $MutationExecutionLabel = "Work Order 24 $($Mutation.Label) initialized mutation"
    try {
      [System.IO.File]::WriteAllText($Path, $Mutated, $Utf8)
      try { & { Invoke-ExactRustTest $MutationExecutionLabel $Cargo $Mutation.Selector -Generation $Wo24Generation -MutationPath $Mutation.Path -MutationBytes ($Utf8.GetBytes($Mutated)) } 6>&1 | ForEach-Object { $Output.Add($_.ToString()) } } catch { $Failure = $_ }
    } finally {
      [System.IO.File]::WriteAllBytes($Path, $OriginalBytes)
    }
    $CreditsAfter = @(Get-ExactRustSelectorCredits)
    $Named = @($Output | Where-Object { $_ -match '^test .+ \.\.\. (?:ok|FAILED|ignored)$' })
    $NamedFailure = @($Output | Where-Object { $_ -ceq "test $($Mutation.Selector) ... FAILED" })
    $CompileErrors = @($Output | Where-Object { $_ -match '^error\[E[0-9]+\]' })
    $OutputText = [string]::Join("`n", $Output)
    $AssertionPathPattern = [regex]::Escape($Mutation.AssertionPath).Replace('/', '[\\/]')
    $AssertionSpans = [regex]::Matches($OutputText, "${AssertionPathPattern}:(?<line>[0-9]+):[0-9]+")
    $DispositionBound = [regex]::Matches($OutputText, [regex]::Escape($Mutation.AssertionMessage)).Count -eq 1 -and
      $AssertionSpans.Count -eq 1 -and
      [int]$AssertionSpans[0].Groups['line'].Value -ge $AssertionStartLine -and
      [int]$AssertionSpans[0].Groups['line'].Value -le $AssertionMessageLine
    $ExpectedFailure = "$MutationExecutionLabel failed with exit code 101"
    if ($null -eq $Failure -or $Failure.Exception.Message -cne $ExpectedFailure -or $Named.Count -ne 1 -or $NamedFailure.Count -ne 1 -or $CompileErrors.Count -ne 0 -or -not $DispositionBound -or
        [regex]::IsMatch($OutputText, 'index out of bounds|called `(?:Option|Result)::unwrap\(\)`|unreachable code reached|could not compile `hum` \(bin "hum" test\) due to [0-9]+ previous errors') -or
        $CreditsBefore.Count -ne $CreditsAfter.Count -or [string]::Join("`n", $CreditsBefore) -cne [string]::Join("`n", $CreditsAfter) -or
        -not (Test-Wo22ByteArraysEqual $OriginalBytes ([System.IO.File]::ReadAllBytes($Path)))) {
      $Output | ForEach-Object { Write-Host $_ }
      throw "Work Order 24 $($Mutation.Label) did not fail its exact selector and restore bytes"
    }
      Write-HumPhaseMarker ($Wo24StagePrefix + '-mutation') 'end' 'completed'
    } catch {
      Write-HumPhaseMarker ($Wo24StagePrefix + '-mutation') 'end' 'failed'
      throw
    }
    Write-HumPhaseMarker ($Wo24StagePrefix + '-after') 'start'
    try {
    $HonestAfterLabel = "Work Order 24 $($Mutation.Label) honest selector after restoration"
    $HonestAfterCredits = @(Get-ExactRustSelectorCredits)
    Invoke-ExactRustTest $HonestAfterLabel $Cargo $Mutation.Selector -Generation $Wo24Generation
    $HonestAfterAppendedCredits = @(Get-ExactRustSelectorCredits)
    [string[]] $HonestAfterPrefix = @(if ($HonestAfterCredits.Count -ne 0) { $HonestAfterAppendedCredits[0..($HonestAfterCredits.Count - 1)] })
    if ($HonestAfterAppendedCredits.Count -ne $HonestAfterCredits.Count + 1 -or
        $HonestAfterPrefix.Count -ne $HonestAfterCredits.Count -or
        [string]::Join("`n", $HonestAfterPrefix) -cne [string]::Join("`n", $HonestAfterCredits) -or
        $HonestAfterAppendedCredits[$HonestAfterAppendedCredits.Count - 1] -cne $Mutation.Selector) {
      throw "Work Order 24 $($Mutation.Label) honest-after selector credit append drifted"
    }
    $script:ExactRustSelectorCredits.RemoveAt($HonestAfterAppendedCredits.Count - 1)
    $HonestAfterRestoredCredits = @(Get-ExactRustSelectorCredits)
    if ($HonestAfterRestoredCredits.Count -ne $HonestAfterCredits.Count -or
        [string]::Join("`n", $HonestAfterRestoredCredits) -cne [string]::Join("`n", $HonestAfterCredits) -or
        -not (Test-Wo22ByteArraysEqual $OriginalBytes ([System.IO.File]::ReadAllBytes($Path)))) {
      throw "Work Order 24 $($Mutation.Label) honest-after selector credits or source bytes were not restored exactly"
    }
      Write-HumPhaseMarker ($Wo24StagePrefix + '-after') 'end' 'completed'
    } catch {
      Write-HumPhaseMarker ($Wo24StagePrefix + '-after') 'end' 'failed'
      throw
    }
    Write-Host "ok - Work Order 24 $($Mutation.Label) rejected and restored"
  }
  } catch {
    $Wo24PrimaryFailure = $_
    throw
  } finally {
    try { Remove-ExactRustMutationGeneration $Wo24Generation } catch {
      if ($null -eq $Wo24PrimaryFailure) { throw }
      try { Write-Warning ('WO24 generation cleanup also failed: ' + $_.Exception.Message) } catch { }
    }
  }
}

function Invoke-Wo25UnitAProductionMutationEvidence { param([string] $Cargo)
  $Rows = @([pscustomobject] @{ Id = 'I01'; Path = 'crates/hum-dev/src/commit_message.rs'; Selector = 'commit_message::tests::canonical_rule_is_portable_and_exact'; Needle = 'if !TYPES.contains(&kind) {'; Replacement = 'if false && !TYPES.contains(&kind) {'; Disposition = 'invalid commit message passes the permanent corpus' }, [pscustomobject] @{ Id = 'I02'; Path = 'crates/hum-dev/src/identity.rs'; Selector = 'identity::tests::candidate_identity_binds_commit_tree_index_and_paths'; Needle = 'self == expected'; Replacement = 'true'; Disposition = 'foreign or dirty candidate authenticates' }, [pscustomobject] @{ Id = 'I03'; Path = 'crates/hum-dev/src/summary.rs'; Selector = 'summary::tests::evidence_summary_v1_is_canonical_and_hash_bound'; Needle = 'self.validate_stage_closure()?; let mut out = String::from("{\"schema\":\""); out.push_str(SCHEMA);'; Replacement = 'self.validate_stage_closure()?; let mut out = String::from("{\"schema\":\""); out.push_str("");'; Disposition = 'summary bytes/hash remain falsely accepted' }, [pscustomobject] @{ Id = 'I04'; Path = 'crates/hum-dev/src/cleanup.rs'; Selector = 'cleanup::tests::owned_resources_close_on_every_controlled_terminal_path'; Needle = 'let _ = self.close();'; Replacement = 'let _ = Ok::<(), CleanupError>(());'; Disposition = 'authenticated current-run residue survives a controlled disposition' })
  $Utf8 = New-Object System.Text.UTF8Encoding($false, $true)
  foreach ($Row in $Rows) {
    $PriorOwned = @((Get-ChildItem -LiteralPath ([System.IO.Path]::GetTempPath()) -Directory -Filter 'hum-dev-*' -ErrorAction Stop).FullName | Sort-Object)
    $Path = Join-Path $RepoRoot $Row.Path
    $OriginalBytes = [System.IO.File]::ReadAllBytes($Path)
    $Original = $Utf8.GetString($OriginalBytes)
    if ([regex]::Matches($Original, [regex]::Escape($Row.Needle)).Count -ne 1) { throw "Work Order 25 $($Row.Id) owner is missing or duplicate" }
    $Mutated = $Original.Replace($Row.Needle, $Row.Replacement)
    $Label = "Work Order 25 $($Row.Id) initialized mutation"
    $Output = New-Object 'System.Collections.Generic.List[string]'
    $Failure = $null
    try {
      [System.IO.File]::WriteAllText($Path, $Mutated, $Utf8)
      Push-Location (Join-Path $RepoRoot 'crates/hum-dev')
      try { try { & { Invoke-ExactRustTest $Label $Cargo $Row.Selector } 6>&1 | ForEach-Object { $Output.Add($_.ToString()) } } catch { $Failure = $_ } } finally { Pop-Location }
    } finally { [System.IO.File]::WriteAllBytes($Path, $OriginalBytes) }
    $Text = [string]::Join("`n", $Output)
    $Named = @($Output | Where-Object { $_ -ceq "test $($Row.Selector) ... FAILED" })
    $CompileErrors = @($Output | Where-Object { $_ -match '^error\[E[0-9]+\]' })
    $FinalOwned = @((Get-ChildItem -LiteralPath ([System.IO.Path]::GetTempPath()) -Directory -Filter 'hum-dev-*' -ErrorAction Stop).FullName | Sort-Object)
    if ($null -eq $Failure -or $Failure.Exception.Message -cne "$Label failed with exit code 101" -or $Named.Count -ne 1 -or $CompileErrors.Count -ne 0 -or -not $Text.Contains($Row.Disposition) -or [string]::Join("`n", $PriorOwned) -cne [string]::Join("`n", $FinalOwned) -or -not (Test-Wo22ByteArraysEqual $OriginalBytes ([System.IO.File]::ReadAllBytes($Path)))) {
      $Output | ForEach-Object { Write-Host $_ }
      throw "Work Order 25 $($Row.Id) did not reach its owned disposition and restore bytes"
    }
    $script:Wo25MutationRecords.Add("$($Row.Id)|rejected|$(Get-Wo25Sha256 $OriginalBytes)")
    Write-Host "ok - Work Order 25 $($Row.Id) rejected and restored"
  }
}
function Get-Wo25ExhaustiveWorkflowRouteFailure { param([string] $Source)
  $Cr=[char]13;$Lf=[char]10;$Normalized=$Source.Replace([string]$Cr+[string]$Lf,[string]$Lf).Replace([string]$Cr,[string]$Lf);$StepPattern='(?ms)^      - name: Run exhaustive canonical-seal evidence'+$Lf+'.*?(?=^      - name: |\z)';$Steps=@([regex]::Matches($Normalized,$StepPattern))
  if($Steps.Count-ne1){return 'step_count'};$Step=$Steps[0].Value.TrimEnd([char[]]@([char]10))
  $Arms=[ordered]@{gate="        if: (steps.classify.outputs.mode == 'full' || steps.classify.outputs.mode == 'normal') && matrix.os == 'ubuntu-latest'";outcome='        continue-on-error: false';shell='        shell: pwsh';run='        run: |';pwsh="          `$Pwsh = Join-Path `$PSHOME `$(if (`$IsWindows) { 'pwsh.exe' } else { 'pwsh' })";adapter='          . ./tools/run_fast_evidence.ps1';executable="          `$Executable = if (`$IsWindows) { 'target/debug/hum-dev.exe' } else { 'target/debug/hum-dev' }";isolation="          `$Isolated = New-HumIsolatedExecutable `$Executable `$env:RUNNER_TEMP 'target'";launch='          try { & $Isolated.Executable evidence exhaustive --pwsh $Pwsh; $ExitCode = $LASTEXITCODE }';cleanup='          finally { Remove-HumIsolatedExecutable $Isolated }';exit='          if ($ExitCode -ne 0) { exit $ExitCode }'}
  $Last=-1;foreach($Arm in $Arms.GetEnumerator()){$Hits=@([regex]::Matches($Step,'(?m)^'+[regex]::Escape($Arm.Value)+'$'));if($Hits.Count-ne1){return "route_$($Arm.Key)_count"};$Next=$Step.IndexOf($Arm.Value,[StringComparison]::Ordinal);if($Next-le$Last){return "route_$($Arm.Key)_order"};$Last=$Next}
  $Expected=(@('      - name: Run exhaustive canonical-seal evidence','        id: exhaustive')+@($Arms.Values))-join$Lf;if($Step-cne$Expected){return 'route_shape'};if($Normalized.Contains('./tools/check_all.ps1 -EvidenceTier Exhaustive')){return 'retired_direct_route'};return $null
}
function Assert-Wo25EvidenceTierDispatcherContract { param([string] $Source, [switch] $SkipStaleControl)
  $Dollar = [char] 36
  $Count = {
    param($Text, $Needle)
    $Total = 0
    $Offset = 0
    while (($Offset = $Text.IndexOf($Needle, $Offset, [System.StringComparison]::Ordinal)) -ge 0) { $Total++; $Offset += $Needle.Length }
    $Total
  }
  $Validate = '[Validate' + 'Set(' + "'Language', 'Runtime', 'Compiler', 'Fast', 'Exhaustive', 'Wo25UnitA', 'Wo25UnitB', 'Wo25UnitC', 'Wo25UnitCMutation'" + ')]'; $Exhaustive = 'if (' + $Dollar + "EvidenceTier -eq 'Exhaustive') {"; $Dispatch = 'if (' + $Dollar + 'EvidenceTier -notin @(' + "'Language', 'Runtime', 'Compiler', 'Fast', 'Wo25UnitA', 'Wo25UnitB', 'Wo25UnitC', 'Wo25UnitCMutation'" + ')) {'
  $BoundaryScript = 'test_workorder_' + 'status_boundary.ps1'; $FailClosed = 'throw "unsupported evidence-tier fallthrough: ' + $Dollar + 'EvidenceTier"'; $Wo25Return = 'if (' + $Dollar + "EvidenceTier -eq 'Wo25UnitA') { Invoke-Wo25UnitAFocusedEvidence -Cargo " + $Dollar + 'Cargo; return }'; $Wo25UnitBReturn = 'if (' + $Dollar + "EvidenceTier -eq 'Wo25UnitB') { Invoke-Wo25UnitBFocusedEvidence -Cargo " + $Dollar + 'Cargo; return }'; $Wo25UnitCReturn = 'if (' + $Dollar + "EvidenceTier -eq 'Wo25UnitC') { Reset-ExactRustSelectorCredits; Invoke-Wo25UnitCFocusedEvidence -Cargo " + $Dollar + 'Cargo; return }'; $ToolchainInit='Initialize-Wo25'+'WindowsToolchain';$UnitCMutationCall='Invoke-Wo25UnitC'+'MutationEvidence -Cargo '+$Dollar+'Cargo';$Wo25UnitCMutationReturn='if ('+$Dollar+"EvidenceTier -eq 'Wo25UnitCMutation') { $ToolchainInit; Reset-ExactRustSelectorCredits; $UnitCMutationCall; return }";$UnitCFocusedPhaseCall="Invoke-HumPhase 'wo25-unit-c' { Invoke-Wo25UnitCFocusedEvidence -Cargo $($Dollar)Cargo }";$UnitCMutationPhaseCall="Invoke-HumPhase 'wo25-unit-c-mutation' { $UnitCMutationCall }";$UnitCFullOrder="  $UnitCFocusedPhaseCall`n  $UnitCMutationPhaseCall"; $HygieneBoundary = "Invoke-RepoScript 'Work Order status-boundary classifier tests' '$BoundaryScript'"
  $Audit = "'" + $Dispatch.Replace("'", "''") + "',"; $StaleDispatch = 'if (' + $Dollar + "EvidenceTier -ne 'Fast') {"; $StaleAudit = "'" + $StaleDispatch.Replace("'", "''") + "',"
  $Required = @($Validate, $Exhaustive, ($Dollar + "env:HUM_CANONICAL_SEAL_EVIDENCE_TIER = 'exhaustive'"), "  return`n}`n`n$Dispatch", "$Dispatch`n  $FailClosed`n}", "  $Wo25Return`n  $Wo25UnitBReturn`n  $Wo25UnitCReturn`n  $Wo25UnitCMutationReturn",$UnitCFullOrder, $HygieneBoundary, $Audit, ("Write-" + "Host 'All Hum preflight checks passed.'"))
  foreach ($Needle in $Required) { if ((& $Count $Source $Needle) -ne 1) { throw "Work Order 25 evidence-tier dispatcher contract drifted: $Needle" } }
  if ((& $Count $Source ('[Validate' + 'Set(')) -ne 1 -or (& $Count $Source $StaleAudit) -ne 0 -or (& $Count $Source $BoundaryScript) -ne 1) { throw 'Work Order 25 evidence-tier dispatcher retained a stale or additional admission rule or boundary invocation' }
  $Tokens = $null; $ParseErrors = $null
  $Ast = [Management.Automation.Language.Parser]::ParseInput($Source, [ref] $Tokens, [ref] $ParseErrors)
  if ($ParseErrors.Count -ne 0) { throw "Work Order 25 evidence-tier dispatcher source has $($ParseErrors.Count) parser errors" }
  $MainDispatch = @($Ast.EndBlock.Statements | Where-Object { $_ -is [Management.Automation.Language.TryStatementAst] -and $_.Body.Statements.Count -ge 4 -and $_.Body.Statements[0].Extent.Text -ceq $Wo25Return -and $_.Body.Statements[1].Extent.Text -ceq $Wo25UnitBReturn -and $_.Body.Statements[2].Extent.Text -ceq $Wo25UnitCReturn -and $_.Body.Statements[3].Extent.Text -ceq $Wo25UnitCMutationReturn })
  if ($MainDispatch.Count -ne 1) { throw 'Work Order 25 Unit C main dispatcher ownership drifted' }
  $MainStatements = @($MainDispatch[0].Body.Statements)
  $UnitCPhaseCalls = @($MainStatements | Where-Object { $_ -is [Management.Automation.Language.PipelineAst] -and $_.PipelineElements.Count -eq 1 -and $_.PipelineElements[0] -is [Management.Automation.Language.CommandAst] -and $_.PipelineElements[0].GetCommandName() -ceq 'Invoke-HumPhase' -and $_.PipelineElements[0].CommandElements.Count -ge 2 -and $_.PipelineElements[0].CommandElements[1] -is [Management.Automation.Language.StringConstantExpressionAst] -and $_.PipelineElements[0].CommandElements[1].Value -cin @('wo25-unit-c','wo25-unit-c-mutation') })
  if ($UnitCPhaseCalls.Count -ne 2) { throw 'Work Order 25 Unit C phase-wrapped dispatch cardinality drifted' }
  if ($UnitCPhaseCalls[0].Extent.Text -cne $UnitCFocusedPhaseCall -or $UnitCPhaseCalls[1].Extent.Text -cne $UnitCMutationPhaseCall -or [Array]::IndexOf($MainStatements,$UnitCPhaseCalls[1]) -ne ([Array]::IndexOf($MainStatements,$UnitCPhaseCalls[0]) + 1)) { throw 'Work Order 25 Unit C phase-wrapped dispatch action or order drifted' }
  $GetOwnedFunction = {
    param([string] $Name)
    $Definitions = @($Ast.FindAll({ param($Node) $Node -is [Management.Automation.Language.FunctionDefinitionAst] -and $Node.Name -ceq $Name }, $true))
    if ($Definitions.Count -ne 1) { throw "Work Order 25 evidence-tier dispatcher owned function $Name must have exactly one case-sensitive definition, found $($Definitions.Count)" }
    $Definitions[0]
  }
  $FocusedFunction = & $GetOwnedFunction 'Invoke-Wo25UnitAFocusedEvidence'
  $MutationFunction = & $GetOwnedFunction 'Invoke-Wo25UnitAProductionMutationEvidence'
  $Focused = $FocusedFunction.Body.Extent.Text; $FocusedDefinition = $FocusedFunction.Extent.Text
  $Selectors = @('commit_message::tests::canonical_rule_is_portable_and_exact', 'identity::tests::candidate_identity_binds_commit_tree_index_and_paths', 'summary::tests::evidence_summary_v1_is_canonical_and_hash_bound', 'cleanup::tests::owned_resources_close_on_every_controlled_terminal_path', 'command::tests::evidence_profiles_are_typed_and_fail_closed', 'cli::legacy_equivalence_preserves_exit_stages_and_stream_hashes')
  foreach ($Selector in $Selectors) { if ((& $Count $Focused $Selector) -ne 1) { throw "Work Order 25 focused dispatcher selector drifted: $Selector" } }; if ((& $Count $FocusedDefinition 'Invoke-') -ne 3 -or (& $Count $Focused 'Invoke-ExactRustTest') -ne 1 -or (& $Count $Focused 'Invoke-Wo25UnitAProductionMutationEvidence') -ne 1) { throw 'Work Order 25 focused dispatcher gained an evidence route' }
  $Mutation = $MutationFunction.Body.Extent.Text; foreach ($Id in @('I01', 'I02', 'I03', 'I04')) { if ((& $Count $Mutation "Id = '$Id'") -ne 1) { throw "Work Order 25 focused mutation dispatcher drifted: $Id" } }; if ((& $Count $Mutation ("Id = '" + 'I')) -ne 4) { throw 'Work Order 25 focused mutation dispatcher must contain exactly I01-I04' }
  $UnitCFocusedFunction=&$GetOwnedFunction 'Invoke-Wo25UnitCFocusedEvidence';$UnitCMutationFunction=&$GetOwnedFunction 'Invoke-Wo25UnitCMutationEvidence';$UnitCFocused=$UnitCFocusedFunction.Body.Extent.Text;$UnitCMutation=$UnitCMutationFunction.Body.Extent.Text
  if((&$Count $UnitCFocused $ToolchainInit)-ne1-or(&$Count $UnitCMutation $ToolchainInit)-ne0-or(&$Count $Source $ToolchainInit)-ne3){throw 'Work Order 25 Unit C toolchain initialization ownership drifted'};if((&$Count $UnitCMutation 'Invoke-HumContainedExactRustTest')-ne2-or(&$Count $UnitCMutation 'Invoke-ExactRustTest')-ne0){throw 'Work Order 25 Unit C mutation process-tree containment drifted'}
  if (-not $SkipStaleControl) {
    $OriginalHash = Get-Wo25Sha256 ([Text.UTF8Encoding]::new($false).GetBytes($Source))
    $ReplaceOwned = {
      param([string] $InputSource, [string] $Owned, [string] $Replacement)
      if ((& $Count $InputSource $Owned) -ne 1) { throw 'Work Order 25 evidence-tier dispatcher corruption owner is missing or duplicate' }
      $InputSource.Replace($Owned, $Replacement)
    }
    $FocusedExtent = $FocusedFunction.Extent.Text; $MutationExtent = $MutationFunction.Extent.Text
    $MalformedSource = $Source + "`nfunction Invoke-Wo25Malformed { @(`n"
    if ($MalformedSource -ceq $Source) { throw 'Work Order 25 malformed dispatcher source corruption did not initialize' }
    $Cases = @(
      @('malformed dispatcher source', $MalformedSource),
      @('removed boundary invocation', $Source.Replace($HygieneBoundary, '')),
      @('duplicated boundary invocation', $Source.Replace($HygieneBoundary, "$HygieneBoundary`n  $HygieneBoundary")),
      @('stale Fast-only audit expectation', $Source.Replace($Audit, $StaleAudit)),
      @('missing Unit C early return', (& $ReplaceOwned $Source ("  $Wo25UnitCReturn`n") '')),
      @('missing Unit A focused function', (& $ReplaceOwned $Source $FocusedExtent '')),
      @('duplicate Unit A focused function', ($Source + "`n" + $FocusedExtent + "`n")),
      @('renamed Unit A focused function', (& $ReplaceOwned $Source $FocusedExtent ($FocusedExtent.Replace('Invoke-Wo25UnitAFocusedEvidence', 'Invoke-Wo25UnitAFocusedEvidenceRenamed')))),
      @('missing Unit A mutation function', (& $ReplaceOwned $Source $MutationExtent '')),
      @('duplicate Unit A mutation function', ($Source + "`n" + $MutationExtent + "`n"))
    )
    foreach ($Selector in $Selectors) {
      $Cases += ,@("focused selector removal $Selector", (& $ReplaceOwned $Source $FocusedExtent ($FocusedExtent.Replace($Selector, ''))))
      $Cases += ,@("focused selector substitution $Selector", (& $ReplaceOwned $Source $FocusedExtent ($FocusedExtent.Replace($Selector, 'substituted::owned_selector'))))
    }
    foreach ($Id in @('I01', 'I02', 'I03', 'I04')) {
      $Needle = "Id = '$Id'"
      $Cases += ,@("mutation $Id removal", (& $ReplaceOwned $Source $MutationExtent ($MutationExtent.Replace($Needle, ''))))
      $Cases += ,@("mutation $Id duplication", (& $ReplaceOwned $Source $MutationExtent ($MutationExtent.Replace($Needle, "$Needle; $Needle"))))
      $Cases += ,@("mutation $Id substitution", (& $ReplaceOwned $Source $MutationExtent ($MutationExtent.Replace($Needle, "Id = '${Id}X'"))))
    }
    $UnitCFocusedExtent=$UnitCFocusedFunction.Extent.Text;$WithoutInit=$Wo25UnitCMutationReturn.Replace("$ToolchainInit; ",'');$AfterMutation=$Wo25UnitCMutationReturn.Replace("$ToolchainInit; Reset-ExactRustSelectorCredits; $UnitCMutationCall","Reset-ExactRustSelectorCredits; $UnitCMutationCall; $ToolchainInit");$DuplicateInit=$Wo25UnitCMutationReturn.Replace("$ToolchainInit;","$ToolchainInit; $ToolchainInit;");$DirectMutation='if ('+$Dollar+"EvidenceTier -eq 'Wo25UnitCMutation') { $UnitCMutationCall; return }";$AlternateEnvironment=$Wo25UnitCMutationReturn.Replace($ToolchainInit,($Dollar+"env:INCLUDE = 'incomplete'"))
    $Cases+=@(@('missing Unit C standalone initialization',(&$ReplaceOwned $Source $Wo25UnitCMutationReturn $WithoutInit)),@('late Unit C standalone initialization',(&$ReplaceOwned $Source $Wo25UnitCMutationReturn $AfterMutation)),@('duplicate Unit C standalone initialization',(&$ReplaceOwned $Source $Wo25UnitCMutationReturn $DuplicateInit)),@('direct Unit C mutation dispatch',(&$ReplaceOwned $Source $Wo25UnitCMutationReturn $DirectMutation)),@('incomplete Unit C alternate environment',(&$ReplaceOwned $Source $Wo25UnitCMutationReturn $AlternateEnvironment)),@('missing Unit C focused initialization',(&$ReplaceOwned $Source $UnitCFocusedExtent ($UnitCFocusedExtent.Replace($ToolchainInit,'')))),@('reordered Unit C integrated mutation',(&$ReplaceOwned $Source $UnitCFullOrder (($UnitCFullOrder-split"`n")[1]+"`n"+($UnitCFullOrder-split"`n")[0]))))
    if ($Cases.Count -ne 41) { throw "Work Order 25 dispatcher ownership rejection matrix must contain exactly 41 controls, found $($Cases.Count)" }
    foreach ($Case in $Cases) {
      $Failure = $null
      try { Assert-Wo25EvidenceTierDispatcherContract -Source $Case[1] -SkipStaleControl } catch { $Failure = $_ }
      if ($null -eq $Failure -or -not $Failure.Exception.Message.StartsWith('Work Order 25', [System.StringComparison]::Ordinal)) { throw "Work Order 25 $($Case[0]) did not fail closed" }
      if ($Case[0] -ceq 'malformed dispatcher source' -and $Failure.Exception.Message -cne 'Work Order 25 evidence-tier dispatcher source has 2 parser errors') { throw "Work Order 25 malformed dispatcher source reached the wrong failure: $($Failure.Exception.Message)" }
      if ((Get-Wo25Sha256 ([Text.UTF8Encoding]::new($false).GetBytes($Source))) -cne $OriginalHash) { throw "Work Order 25 $($Case[0]) did not restore exact dispatcher source bytes" }
      Write-Host "ok - Work Order 25 $($Case[0]) rejected in memory"
    }
    $Unrelated = $Source + "`nfunction Invoke-Wo25UnrelatedEvidence { 'ignored' }`n"
    Assert-Wo25EvidenceTierDispatcherContract -Source $Unrelated -SkipStaleControl
    $Reordered = (& $ReplaceOwned $Source $FocusedExtent '') + "`n" + $FocusedExtent + "`n"
    Assert-Wo25EvidenceTierDispatcherContract -Source $Reordered -SkipStaleControl
    if ((Get-Wo25Sha256 ([Text.UTF8Encoding]::new($false).GetBytes($Source))) -cne $OriginalHash) { throw 'Work Order 25 ownership controls did not restore exact dispatcher source bytes' }
    Write-Host 'ok - Work Order 25 unrelated function insertion and safe function reordering preserved AST ownership'
  }
}
function Invoke-Wo25UnitAFocusedEvidence { param([string] $Cargo)
  $Source = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot 'check_all.ps1')); Assert-Wo25EvidenceTierDispatcherContract -Source $Source
  $Selectors = @('commit_message::tests::canonical_rule_is_portable_and_exact', 'identity::tests::candidate_identity_binds_commit_tree_index_and_paths', 'summary::tests::evidence_summary_v1_is_canonical_and_hash_bound', 'cleanup::tests::owned_resources_close_on_every_controlled_terminal_path', 'command::tests::evidence_profiles_are_typed_and_fail_closed', 'cli::legacy_equivalence_preserves_exit_stages_and_stream_hashes')
  Push-Location (Join-Path $RepoRoot 'crates/hum-dev');. (Join-Path $PSScriptRoot 'run_fast_evidence.ps1')
  try { foreach ($Selector in $Selectors) { Invoke-ExactRustTest "Work Order 25 Unit A $Selector" $Cargo $Selector } } finally { Pop-Location }
  Invoke-Wo25UnitAProductionMutationEvidence -Cargo $Cargo
}

function Assert-Wo25UnitBFullPreflightWorkflowRoute {
  param([string]$Workflow,[switch]$SkipCorruptionControl)
  $Cr=[char]13;$Lf=[char]10
  $Normalized=$Workflow.Replace("$Cr$Lf","$Lf")
  if($Normalized.Contains("$Cr")){throw 'Unit B full-preflight workflow route contains a noncanonical carriage return'}
  $Matches=[regex]::Matches($Normalized,'(?ms)^      - name: Run Hum preflight'+$Lf+'.*?(?=^      - name: )')
  if($Matches.Count -ne 1){throw 'Unit B full-preflight workflow step cardinality drifted'}
  $Step=$Matches[0].Value
  $SummaryMatches=[regex]::Matches($Normalized,'(?ms)^      - name: Generate evidence summary'+$Lf+'.*?(?=^      - name: )')
  if($SummaryMatches.Count-ne1){throw 'Unit B summary workflow step cardinality drifted'}
  $SummaryStep=$SummaryMatches[0].Value
  $UploadMatches=[regex]::Matches($Normalized,'(?ms)^      - name: Upload failed preflight diagnostics'+$Lf+'.*?(?=^      - name: )')
  if($UploadMatches.Count-ne1-or$UploadMatches[0].Index-ne($Matches[0].Index+$Matches[0].Length)){throw 'Unit B failure-diagnostics upload ownership drifted'}
  if((Get-Wo25Sha256 ([Text.UTF8Encoding]::new($false).GetBytes($UploadMatches[0].Value)))-cne'2ce7a17058f37c9b65ee18e5024d4d6c880118ba0780a3ed3012add01673a6fa'){throw 'Unit B failure-diagnostics upload positive closure drifted'}
  if((Get-Wo25Sha256 ([Text.UTF8Encoding]::new($false).GetBytes($Step)))-cne'1597f1b206429a4b60fb2b49f9d251cd54d65b6a051d8cf94ba3a04a5278f6b5'){throw 'Unit B full-preflight workflow positive closure drifted'}
  if((Get-Wo25Sha256 ([Text.UTF8Encoding]::new($false).GetBytes($SummaryStep)))-cne'e4ae140917b9706da4e9a6444dd7fce000b89f1fa6479a500b02ad64ea6a258e'){throw 'Unit B summary workflow positive closure drifted'}
  $Required=@(
    '$RustcStart.RedirectStandardOutput = $true',
    '$RustcStart.RedirectStandardError = $true',
    '$StdoutCopy = $RustcProcess.StandardOutput.BaseStream.CopyToAsync($ToolchainStdout)',
    '$StderrCopy = $RustcProcess.StandardError.BaseStream.CopyToAsync($ToolchainStderr)',
    '$RustcProcess.WaitForExit()',
    '$StdoutCopy.GetAwaiter().GetResult()',
    '$StderrCopy.GetAwaiter().GetResult()',
    '$ToolchainBytes = $ToolchainStdout.ToArray()',
    '$ToolchainStderrBytes = $ToolchainStderr.ToArray()',
    'if ($RustcExit -ne 0 -or $ToolchainBytes.Length -eq 0)',
    'if ([Array]::IndexOf($ToolchainBytes, [byte]0) -ge 0)',
    '$StrictUtf8 = [Text.UTF8Encoding]::new($false, $true)',
    '$ToolchainText = $StrictUtf8.GetString($ToolchainBytes)',
    '$ToolchainPayload = [Convert]::ToBase64String($ToolchainBytes)',
    '[Convert]::ToBase64String([Convert]::FromBase64String($ToolchainPayload)) -cne $ToolchainPayload',
    '$env:HUM_BUILD_TOOLCHAIN = "utf8-base64:$ToolchainPayload"',
    'cargo build -p hum-dev',
    '$Isolated = New-HumIsolatedExecutable $Executable $env:RUNNER_TEMP ''target''',
    '$PhaseArgs = $Arguments + @(''--phase-diagnostics'', $PhaseDiagnosticDirectory)',
    '$Capture = Invoke-HumBinaryCapture $Executable $PhaseArgs $WorkingDirectory $CaptureDirectory $DeadlineSeconds -CaseName ''ci-full-preflight'' -PhaseDiagnosticDirectory $PhaseDiagnosticDirectory',
    '$Capture = Assert-HumCaptureComplete $Capture',
    'try { Save-HumPreflightDiagnostics $CaptureDirectory $DiagnosticDirectory $PhaseDiagnosticDirectory $Reason }',
    'Assert-HumIsolatedExecutable $Isolated -RequireSource',
    '$Capture = Invoke-HumPreflightCapture $Isolated.Executable @(''evidence'',''full'',''--pwsh'',$Pwsh)',
    '$OutputBytes = [IO.File]::ReadAllBytes($Output)',
    '$ErrorBytes = [IO.File]::ReadAllBytes($ErrorOutput)',
    'Remove-HumIsolatedExecutable $Isolated',
    'Remove-HumCaptureAfterAuthentication $CaptureDirectory',
    'Final preflight diagnostic retention also failed:',
    'if ($null -ne $PreflightFailure) { throw $PreflightFailure }',
    'if ($ExitCode -ne 0) { exit $ExitCode }'
  )
  $Prior=-1
  foreach($Needle in $Required){$Found=@([regex]::Matches($Step,[regex]::Escape($Needle)));if($Found.Count-ne1){throw "Unit B full-preflight workflow owned construct cardinality drifted: $Needle"};if($Found[0].Index-le$Prior){throw "Unit B full-preflight workflow owned dataflow reordered: $Needle"};$Prior=$Found[0].Index}
  $Retired='        run: ./tools/check_all.ps1 -EvidenceTier Fast'
  if($Normalized.Contains($Retired)){throw 'Unit B full-preflight workflow retained the retired direct route'}
  foreach($Forbidden in @('$env:HUM_BUILD_TOOLCHAIN = (& rustc -Vv | Out-String).Trim()','$Process.StartInfo.FileName','Start-Process $Isolated.Executable')){if($Step.Contains($Forbidden)){throw "Unit B full-preflight workflow retained retired route: $Forbidden"}}
  foreach($Needle in @('HUM_TOOLCHAIN: ${{ steps.full_preflight.outputs.toolchain }}','$env:HUM_TARGET =','evidence summarize --output $Output --pwsh $Pwsh')){if(([regex]::Matches($SummaryStep,[regex]::Escape($Needle))).Count-ne1){throw "Unit B summary workflow owned construct drifted: $Needle"}}
  if($SummaryStep.Contains('$env:HUM_TOOLCHAIN = (& rustc -Vv | Out-String).Trim()')){throw 'Unit B summary workflow retained plaintext toolchain reconstruction'}
  if(-not $SkipCorruptionControl){
    $OriginalHash=Get-Wo25Sha256 ([Text.UTF8Encoding]::new($false).GetBytes($Workflow))
    foreach($Needle in $Required){
      $Corrupt=$Normalized.Remove($Matches[0].Index+$Step.IndexOf($Needle,[StringComparison]::Ordinal),$Needle.Length)
      $Failure=$null;try{Assert-Wo25UnitBFullPreflightWorkflowRoute -Workflow $Corrupt -SkipCorruptionControl}catch{$Failure=$_}
      if($null -eq $Failure -or -not $Failure.Exception.Message.StartsWith('Unit B full-preflight workflow',[StringComparison]::Ordinal)){throw "Unit B workflow-route corruption stayed green: $Needle"}
    }
    $Duplicate=$Normalized.Insert($Matches[0].Index+$Matches[0].Length,$Step)
    $DuplicateFailure=$null;try{Assert-Wo25UnitBFullPreflightWorkflowRoute -Workflow $Duplicate -SkipCorruptionControl}catch{$DuplicateFailure=$_}
    if($null -eq $DuplicateFailure -or -not $DuplicateFailure.Exception.Message.StartsWith('Unit B full-preflight workflow',[StringComparison]::Ordinal)){throw 'Unit B duplicated full-preflight workflow route stayed green'}
    foreach($Line in @($UploadMatches[0].Value.Split($Lf)|Where-Object{-not[string]::IsNullOrWhiteSpace($_)})){
      $Corrupt=$Normalized.Remove($UploadMatches[0].Index+$UploadMatches[0].Value.IndexOf($Line,[StringComparison]::Ordinal),$Line.Length)
      $Failure=$null;try{Assert-Wo25UnitBFullPreflightWorkflowRoute $Corrupt -SkipCorruptionControl}catch{$Failure=$_}
      if($null-eq$Failure){throw "Unit B failure-diagnostics upload weakening accepted: $Line"}
    }
    if((Get-Wo25Sha256 ([Text.UTF8Encoding]::new($false).GetBytes($Workflow))) -cne $OriginalHash){throw 'Unit B workflow-route corruption controls did not restore exact source bytes'}
    Write-Host "ok - Unit B full-preflight workflow route and $($Required.Count + 1) corruptions authenticated"
  }
}

function Assert-Wo25UnitBMutationSelectorContract {
  param([string]$Source,[switch]$SkipCorruptionControl)
  $Tokens=$null;$ParseErrors=$null;$Ast=[System.Management.Automation.Language.Parser]::ParseInput($Source,[ref]$Tokens,[ref]$ParseErrors)
  $Functions=@($Ast.FindAll({param($Node)$Node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $Node.Name -ceq 'Invoke-Wo25UnitBProductionMutationEvidence'},$true))
  if($ParseErrors.Count -ne 0 -or $Functions.Count -ne 1){throw 'Work Order 25 Unit B mutation selector contract syntax or identity drifted'}
  $Commands=@($Functions[0].Body.FindAll({param($Node)$Node -is [System.Management.Automation.Language.CommandAst]},$true))
  $Guarded=@($Commands|Where-Object{$_.GetCommandName() -ceq 'Invoke-ExactRustTest'})
  $NativeBypasses=@($Commands|Where-Object{$_.GetCommandName() -ceq 'Invoke-ExactRustNativeCapture'})
  $DirectCargo=@($Commands|Where-Object{$_.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Ampersand -and $_.CommandElements.Count -gt 0 -and $_.CommandElements[0].Extent.Text -ceq '$Cargo'})
  $ExactFlag='--'+'exact'
  $LiteralBypasses=@($Functions[0].Body.FindAll({param($Node)$Node -is [System.Management.Automation.Language.StringConstantExpressionAst] -and $Node.Value -ceq $ExactFlag},$true))
  $Expected=@(
    ('Invoke-'+'ExactRustTest $HonestBeforeLabel $Cargo $Row.Selector'),
    ('Invoke-'+'ExactRustTest $MutationExecutionLabel $Cargo $Row.Selector'),
    ('Invoke-'+'ExactRustTest $HonestAfterLabel $Cargo $Row.Selector')
  )
  if($Guarded.Count -ne 3 -or $NativeBypasses.Count -ne 0 -or $DirectCargo.Count -ne 0 -or $LiteralBypasses.Count -ne 0){throw 'Work Order 25 Unit B mutation selector contract requires three guarded routes and zero direct or bypass routes'}
  foreach($Call in $Expected){if(@($Guarded|Where-Object{$_.Extent.Text -ceq $Call}).Count -ne 1){throw "Work Order 25 Unit B guarded selector route drifted: $Call"}}
  if(-not $SkipCorruptionControl){
    $DirectForm='& $Cargo test -p hum-dev $Row.Selector -- --'+'exact 2>&1 | Out-String'
    if(([regex]::Matches($Source,[regex]::Escape($Expected[1]))).Count -ne 1){throw 'Work Order 25 Unit B guarded mutation corruption owner is missing or duplicate'}
    $Corrupt=$Source.Replace($Expected[1],$DirectForm)
    if($Corrupt -ceq $Source){throw 'Work Order 25 Unit B direct-launch corruption did not initialize'}
    $Failure=$null;try{Assert-Wo25UnitBMutationSelectorContract -Source $Corrupt -SkipCorruptionControl}catch{$Failure=$_}
    if($null -eq $Failure -or -not $Failure.Exception.Message.StartsWith('Work Order 25 Unit B mutation selector contract',[System.StringComparison]::Ordinal)){throw 'Work Order 25 Unit B direct Cargo exact-test corruption did not fail closed'}
    Write-Host 'ok - Work Order 25 Unit B direct Cargo exact-test corruption rejected in memory'
  }
}
function Invoke-Wo25UnitBProductionMutationEvidence { param([string]$Cargo)
  $Rows = @(
    [pscustomobject]@{Id='I05';Selector='status::tests::job_summary_binds_run_attempt_job_sha_tree_and_platform';Needle='parse_positive(f[0], "run ID")? != request.run_id';Replacement='false';Disposition='run substitution authenticated'},
    [pscustomobject]@{Id='I06';Selector='status::tests::status_review_consumes_summaries_without_full_logs';Needle='matches!(*value, "--log" | "workflow" | "rerun")';Replacement='matches!(*value, "workflow" | "rerun")';Disposition='the no-log-download sentinel records forbidden access'},
    [pscustomobject]@{Id='I07';Selector='status::tests::status_review_consumes_summaries_without_full_logs';Needle='call.contains("cargo")';Replacement='false';Disposition='a forbidden stage appears without rejection'}
  )
  $Path = Join-Path $RepoRoot 'crates/hum-dev/src/status.rs'; $Utf8 = New-Object Text.UTF8Encoding($false,$true)
  foreach($Row in $Rows){
    $Original=[IO.File]::ReadAllBytes($Path);$Text=$Utf8.GetString($Original)
    if(([regex]::Matches($Text,[regex]::Escape($Row.Needle))).Count -ne 1){throw "$($Row.Id) predicate is not unique"}
    $HonestBeforeLabel="Work Order 25 $($Row.Id) honest selector before mutation"
    $HonestBeforeCredits=@(Get-ExactRustSelectorCredits)
    Invoke-ExactRustTest $HonestBeforeLabel $Cargo $Row.Selector
    $HonestBeforeAppended=@(Get-ExactRustSelectorCredits)
    [string[]]$HonestBeforePrefix=@(if($HonestBeforeCredits.Count -ne 0){$HonestBeforeAppended[0..($HonestBeforeCredits.Count-1)]})
    if($HonestBeforeAppended.Count -ne $HonestBeforeCredits.Count+1 -or $HonestBeforePrefix.Count -ne $HonestBeforeCredits.Count -or [string]::Join("`n",$HonestBeforePrefix) -cne [string]::Join("`n",$HonestBeforeCredits) -or $HonestBeforeAppended[-1] -cne $Row.Selector){throw "$($Row.Id) honest-before selector credit append drifted"}
    $script:ExactRustSelectorCredits.RemoveAt($HonestBeforeAppended.Count-1)
    if([string]::Join("`n",@(Get-ExactRustSelectorCredits)) -cne [string]::Join("`n",$HonestBeforeCredits)){throw "$($Row.Id) honest-before selector credit restoration failed"}
    $CreditsBefore=@(Get-ExactRustSelectorCredits);$Failure=$null;$Output=New-Object 'System.Collections.Generic.List[string]';$MutationExecutionLabel="Work Order 25 $($Row.Id) initialized mutation"
    try{
      [IO.File]::WriteAllText($Path,$Text.Replace($Row.Needle,$Row.Replacement),$Utf8)
      try{& { Invoke-ExactRustTest $MutationExecutionLabel $Cargo $Row.Selector } 6>&1|ForEach-Object{$Output.Add($_.ToString())}}catch{$Failure=$_}
    }finally{[IO.File]::WriteAllBytes($Path,$Original)}
    $CreditsAfter=@(Get-ExactRustSelectorCredits);$OutputText=[string]::Join("`n",$Output)
    $RunningCounts=@($Output|ForEach-Object{if($_ -match '^running (?<count>[0-9]+) tests?$'){[int]$Matches['count']}})
    $Named=@($Output|Where-Object{$_ -match '^test .+ \.\.\. (?:ok|FAILED|ignored)$'});$NamedFailure=@($Named|Where-Object{$_ -ceq "test $($Row.Selector) ... FAILED"})
    $FailureSummary=@($Output|Where-Object{$_ -match '^test result: FAILED\. 0 passed; 1 failed; 0 ignored; 0 measured; [0-9]+ filtered out;'});$CompileErrors=@($Output|Where-Object{$_ -match '^error\[E[0-9]+\]' -or $_ -match '^error: could not compile '})
    if($null -eq $Failure -or $Failure.Exception.Message -cne "$MutationExecutionLabel failed with exit code 101" -or $RunningCounts.Count -eq 0 -or ($RunningCounts|Measure-Object -Sum).Sum -ne 1 -or $Named.Count -ne 1 -or $NamedFailure.Count -ne 1 -or $FailureSummary.Count -ne 1 -or $CompileErrors.Count -ne 0 -or ([regex]::Matches($OutputText,[regex]::Escape($Row.Disposition))).Count -ne 1 -or $CreditsAfter.Count -ne $CreditsBefore.Count -or [string]::Join("`n",$CreditsAfter) -cne [string]::Join("`n",$CreditsBefore) -or -not (Test-Wo22ByteArraysEqual $Original ([IO.File]::ReadAllBytes($Path)))){$Output|ForEach-Object{Write-Host $_};throw "$($Row.Id) did not escape its exact owned disposition and restore"}
    $script:Wo25MutationRecords.Add("$($Row.Id)|rejected|$(Get-Wo25Sha256 $Original)")
    $HonestAfterLabel="Work Order 25 $($Row.Id) honest selector after restoration";$HonestAfterCredits=@(Get-ExactRustSelectorCredits)
    Invoke-ExactRustTest $HonestAfterLabel $Cargo $Row.Selector
    $HonestAfterAppended=@(Get-ExactRustSelectorCredits);[string[]]$HonestAfterPrefix=@(if($HonestAfterCredits.Count -ne 0){$HonestAfterAppended[0..($HonestAfterCredits.Count-1)]})
    if($HonestAfterAppended.Count -ne $HonestAfterCredits.Count+1 -or $HonestAfterPrefix.Count -ne $HonestAfterCredits.Count -or [string]::Join("`n",$HonestAfterPrefix) -cne [string]::Join("`n",$HonestAfterCredits) -or $HonestAfterAppended[-1] -cne $Row.Selector){throw "$($Row.Id) honest-after selector credit append drifted"}
    $script:ExactRustSelectorCredits.RemoveAt($HonestAfterAppended.Count-1)
    if([string]::Join("`n",@(Get-ExactRustSelectorCredits)) -cne [string]::Join("`n",$HonestAfterCredits) -or -not (Test-Wo22ByteArraysEqual $Original ([IO.File]::ReadAllBytes($Path)))){throw "$($Row.Id) honest-after selector credit or byte restoration failed"}
    Write-Host "ok - $($Row.Id) rejected and restored"
  }
}
function Assert-Wo25UnitBTransportContract {
  $Workflow=[IO.File]::ReadAllText((Join-Path $RepoRoot '.github/workflows/ci.yml'));foreach($Pin in @('actions/upload-artifact@043fb46d1a93c77aae656e7c1c64a875d1fc6a0a','actions/download-artifact@3e5f45b2cfb9172054b4087a40e8e0b5a5461e7c')){if(([regex]::Matches($Workflow,[regex]::Escape($Pin))).Count -lt 1){throw "missing immutable action pin $Pin"}};foreach($Step in @('generate_evidence_summary','upload_evidence_summary','upload_hum_dev_executable','start_status_review_and_resolve_hum_dev','download_hum_dev_executable','authenticate_and_run_status_only_evidence')){if(([regex]::Matches($Workflow,"(?m)^\s*id:\s*"+[regex]::Escape($Step)+"\s*$" )).Count -ne 1){throw "Unit B workflow step identity drifted: $Step"}}
  $Rows=@((Get-Content -Raw (Join-Path $RepoRoot 'fixtures/evidence/summary_corruption_cases.v1.json')|ConvertFrom-Json).rows);$Ids=@($Rows|ForEach-Object{$_.id});$Expected=@('S01','S02','S03','S04','S05','S06')+@(1..43|ForEach-Object{'J{0:D2}'-f $_})+@(1..16|ForEach-Object{'T{0:D2}'-f $_});if($Ids.Count -ne 65 -or [string]::Join(',', $Ids) -cne [string]::Join(',', $Expected) -or (@($Ids|Sort-Object -Unique)).Count -ne 65){throw 'Unit B corruption matrix identity drifted'}
  $WorkflowPredicates=[ordered]@{
    T01='actions/upload-artifact@043fb46d1a93c77aae656e7c1c64a875d1fc6a0a';T02='actions/download-artifact@3e5f45b2cfb9172054b4087a40e8e0b5a5461e7c';T03='hum-dev-executable-transport-v1-';T04='artifact_id=$($Fields[0])';T05='status executable GitHub digest mismatch';T06='status executable byte hash mismatch';T07='status executable raw-archive entry count mismatch';T08='status executable archive traversal mismatch';T09='status executable archive entry is not regular';T10='status executable artifact cardinality mismatch';T11='if ($Match.Count -ne 1)';T12='$Fields[3] -cne ''false''';T14='status executable bit missing';T15='status executable descendants survived';T16='status executable bootstrap cleanup failed'
  }
  foreach($Entry in $WorkflowPredicates.GetEnumerator()){if(([regex]::Matches($Workflow,[regex]::Escape($Entry.Value))).Count -lt 1){throw "Unit B $($Entry.Key) workflow predicate missing: $($Entry.Value)"}}
  $UploadOwners=@(
    @('Upload failed normal diagnostics','','failure() && steps.normal_profile.outputs.capture != ''''','hum-normal-diagnostics-${{ github.run_id }}-${{ github.run_attempt }}-${{ matrix.os }}','${{ steps.normal_profile.outputs.capture }}','error'),
    @('Upload failed preflight diagnostics','','failure() && steps.full_preflight.outcome == ''failure'' && steps.full_preflight.outputs.failure_capture != ''''','hum-preflight-diagnostics-${{ github.run_id }}-${{ github.run_attempt }}-${{ matrix.os }}','${{ steps.full_preflight.outputs.failure_capture }}','error'),
    @('Upload phase timing diagnostics','','always() && steps.full_preflight.outputs.phase_diagnostics != ''''','hum-phase-diagnostics-${{ github.run_id }}-${{ github.run_attempt }}-${{ matrix.os }}','${{ steps.full_preflight.outputs.phase_diagnostics }}','warn'),
    @('Upload evidence summary','upload_evidence_summary','steps.classify.outputs.mode == ''full'' && github.event_name == ''push''','${{ steps.generate_evidence_summary.outputs.summary_name }}','${{ steps.generate_evidence_summary.outputs.summary_path }}','error'),
    @('Upload hum-dev executable','upload_hum_dev_executable','steps.classify.outputs.mode == ''full'' && github.event_name == ''push''','${{ steps.generate_evidence_summary.outputs.executable_name }}','${{ steps.generate_evidence_summary.outputs.executable_path }}','error'),
    @('Retain Windows Full main transcript','windows_full_retain','steps.windows_full_capture.outputs.windows_full_part != ''''','hum-windows-full-main-${{ github.run_id }}-${{ github.run_attempt }}','${{ steps.full_preflight.outputs.failure_capture }}/stdout.bin','error'),
    @('Retain Ubuntu Full main transcript','ubuntu_full_retain','steps.ubuntu_full_capture.outputs.ubuntu_full_part != ''''','hum-ubuntu-full-main-${{ github.run_id }}-${{ github.run_attempt }}','${{ steps.full_preflight.outputs.failure_capture }}/stdout.bin','error')
  )
  $UploadJobsRoot=@([regex]::Matches($Workflow,'(?ms)^jobs:(?<Header>[^\r\n]*)(?:\r?\n|\z)(?<Jobs>.*?)(?=^[^\s#]|\z)'))
  if($UploadJobsRoot.Count -ne 1 -or $UploadJobsRoot[0].Groups['Header'].Value.Trim() -cne ''){throw 'Unit B upload configuration drifted: jobs mapping owner must be unique and canonical'}
  $UploadJob=@([regex]::Matches($UploadJobsRoot[0].Groups['Jobs'].Value,'(?ms)^  preflight:(?<Header>[^\r\n]*)(?:\r?\n|\z)(?<Job>.*?)(?=^  [^\s#]|\z)'))
  if($UploadJob.Count -ne 1 -or $UploadJob[0].Groups['Header'].Value.Trim() -cne ''){throw 'Unit B upload configuration drifted: preflight job owner must be unique and canonical'}
  $UploadStepsRoot=@([regex]::Matches($UploadJob[0].Groups['Job'].Value,'(?ms)^    steps:(?<Header>[^\r\n]*)(?:\r?\n|\z)(?<Steps>.*?)(?=^    [^\s#]|\z)'))
  if($UploadStepsRoot.Count -ne 1 -or $UploadStepsRoot[0].Groups['Header'].Value.Trim() -cne ''){throw 'Unit B upload configuration drifted: steps mapping owner must be unique and canonical'}
  $UploadArtifactSteps=@([regex]::Matches($UploadStepsRoot[0].Groups['Steps'].Value,'(?ms)^      - (?<Head>[^\r\n]+)\r?\n(?<Body>(?:(?!^      - ).)*)(?=^      - |\z)')|ForEach-Object{'        '+$_.Groups['Head'].Value+"`n"+$_.Groups['Body'].Value}|Where-Object{$_ -cmatch '(?m)^        uses:[ \t]*actions/upload-artifact'})
  if($UploadArtifactSteps.Count -ne $UploadOwners.Count){throw 'Unit B upload configuration drifted: actual upload step cardinality must match the exact owner table'}
  foreach($Owner in $UploadOwners){
    $Owned=@($UploadArtifactSteps|Where-Object{([regex]::Matches($_,'(?m)^        name:[ \t]*'+[regex]::Escape($Owner[0])+'[ \t]*\r?$')).Count -eq 1})
    if($Owned.Count -ne 1){throw "Unit B upload configuration drifted: missing or duplicate owner '$($Owner[0])'"}
    $Step=$Owned[0];$Root=@{}
    foreach($Field in [regex]::Matches($Step,'(?m)^        (?<Key>[A-Za-z0-9_-]+):[ \t]*(?<Value>[^\r\n]*)\r?$')){
      $Key=$Field.Groups['Key'].Value
      if($Root.ContainsKey($Key)){throw "Unit B upload configuration drifted: duplicate step key '$Key' in '$($Owner[0])'"}
      $Root[$Key]=$Field.Groups['Value'].Value.Trim()
    }
    $ExpectedRoot=[ordered]@{name=$Owner[0];if=$Owner[2];uses='actions/upload-artifact@043fb46d1a93c77aae656e7c1c64a875d1fc6a0a';with=''}
    if($Owner[1] -cne ''){$ExpectedRoot['id']=$Owner[1]}
    if($Root.Count -ne $ExpectedRoot.Count){throw "Unit B upload configuration drifted: step mapping shape in '$($Owner[0])'"}
    foreach($Entry in $ExpectedRoot.GetEnumerator()){if(@($Root.Keys) -cnotcontains $Entry.Key -or $Root[$Entry.Key] -cne $Entry.Value){throw "Unit B upload configuration drifted: owned step '$($Entry.Key)' in '$($Owner[0])'"}}
    $With=@([regex]::Matches($Step,'(?ms)^        with:[ \t]*\r?\n(?<Settings>.*?)(?=^        \S|\z)'))
    if($With.Count -ne 1){throw "Unit B upload configuration drifted: owned with mapping in '$($Owner[0])'"}
    $Settings=@{}
    foreach($Line in [regex]::Split($With[0].Groups['Settings'].Value,'\r?\n')){
      if($Line -cmatch '^\s*(?:#.*)?$'){continue}
      $Field=[regex]::Match($Line,'^          (?<Key>[A-Za-z0-9_-]+):[ \t]*(?<Value>.*)$')
      if(-not $Field.Success){throw "Unit B upload configuration drifted: non-scalar with entry in '$($Owner[0])'"}
      $Key=$Field.Groups['Key'].Value
      if($Settings.ContainsKey($Key)){throw "Unit B upload configuration drifted: duplicate with key '$Key' in '$($Owner[0])'"}
      $Settings[$Key]=$Field.Groups['Value'].Value.Trim()
    }
    $ExpectedSettings=[ordered]@{name=$Owner[3];path=$Owner[4];'retention-days'='14';'if-no-files-found'=$Owner[5];'include-hidden-files'='false';overwrite='false'}
    if($Settings.Count -ne $ExpectedSettings.Count){throw "Unit B upload configuration drifted: with mapping shape in '$($Owner[0])'"}
    foreach($Entry in $ExpectedSettings.GetEnumerator()){if(@($Settings.Keys) -cnotcontains $Entry.Key -or $Settings[$Entry.Key] -cne $Entry.Value){throw "Unit B upload configuration drifted: owned with '$($Entry.Key)' in '$($Owner[0])'"}}
  }
  $DownloadArtifactSteps=([regex]::Matches($Workflow,'actions/download-artifact@')).Count
  foreach($Literal in @('repository: ${{ github.repository }}','run-id: ${{ steps.classify.outputs.run_id }}','github-token: ${{ github.token }}','skip-decompress: true','digest-mismatch: error')){
    $Found=([regex]::Matches($Workflow,[regex]::Escape($Literal))).Count
    if($Found -ne $DownloadArtifactSteps){throw "Unit B download configuration drifted: '$Literal' occurs $Found times but .github/workflows/ci.yml declares $DownloadArtifactSteps download-artifact steps. Assert-Wo25UnitBTransportContract in tools/check_all.ps1 expects every download-artifact step to carry all five literals."}
  }
  $Status=[IO.File]::ReadAllText((Join-Path $RepoRoot 'crates/hum-dev/src/status.rs'));foreach($Forbidden in @('"--log"','call.contains("cargo")','"rustc"','"check_all"','"workflow run"','"local-copy"','running executable and producer summary disagree')){if(-not $Status.Contains($Forbidden)){throw "Unit B status sentinel missing: $Forbidden"}}
}
function Invoke-Wo25UnitBFocusedEvidence { param([string]$Cargo)
  Assert-Wo25UnitBFullPreflightWorkflowRoute -Workflow ([IO.File]::ReadAllText((Join-Path $RepoRoot '.github/workflows/ci.yml')))
  Assert-Wo25UnitBMutationSelectorContract -Source ([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'check_all.ps1')))
  Assert-Wo25UnitBTransportContract
  $Selectors=@('status::tests::job_summary_binds_run_attempt_job_sha_tree_and_platform','status::tests::status_review_consumes_summaries_without_full_logs','workorder::tests::status_facts_touch_only_authenticated_mutable_regions','summary::tests::cross_platform_status_agreement_is_exact')
  Push-Location (Join-Path $RepoRoot 'crates/hum-dev');try{foreach($Selector in $Selectors){Invoke-ExactRustTest "Work Order 25 Unit B $Selector" $Cargo $Selector};Invoke-Wo25UnitBProductionMutationEvidence -Cargo $Cargo}finally{Pop-Location}
}

function Get-Wo25UnitCEquivalenceFailure { param([object[]]$Rows)
  if($Rows.Count-ne 2-or$Rows[0].Name-cne'powershell'-or$Rows[1].Name-cne'pwsh'){return 'runtime_identity'}
  foreach($Row in $Rows){if(-not[IO.Path]::IsPathFullyQualified($Row.Path)-or-not[IO.File]::Exists($Row.Path)-or([IO.File]::GetAttributes($Row.Path)-band[IO.FileAttributes]::ReparsePoint)-or$Row.Version.Length-eq 0-or$Row.Sha-notmatch'^[0-9a-f]{64}$'-or$Row.Report.Runtime-cne$Row.Name-or$Row.Report.Path-cne$Row.Path-or$Row.Report.Sha-cne$Row.Sha){return 'runtime_identity'};if((ConvertTo-Json @($Row.Report.Keys,$Row.Report.Hashes)-Compress)-cne(ConvertTo-Json @($Row.Expected.Keys,$Row.Expected.Hashes)-Compress)-or(@($Row.Report.Keys|Group-Object{$_.ToLowerInvariant()}|Where-Object Count -gt 1)).Count-ne0){return 'child_environment'}}
  if((ConvertTo-Json @($Rows[0].Report.Keys)-Compress)-cne(ConvertTo-Json @($Rows[1].Report.Keys)-Compress)){return 'environment_binding'};for($i=0;$i-lt$Rows[0].Report.Keys.Count;$i++){if($Rows[0].Report.Keys[$i]-notin@('Path','PSModulePath')-and$Rows[0].Report.Hashes[$i]-cne$Rows[1].Report.Hashes[$i]){return 'environment_binding'}}
  if($Rows[0].Exit-ne 0-or$Rows[1].Exit-ne 0-or-not$Rows[0].Quiescent-or-not$Rows[1].Quiescent){return 'exit_disposition'}
  if($Rows[0].Stdout-cne$Rows[1].Stdout){return 'normalized_contract_output'}
  if($Rows[0].Stderr-cne''-or$Rows[1].Stderr-cne''){return 'stderr_contract'}
  if(-not$Rows[0].Cleanup-or-not$Rows[1].Cleanup){return 'cleanup'}
  return ''
}

function Assert-Wo25UnitCShellLabel { param([string]$Text,[string]$Contract,[string]$CaptureSource,[switch]$SkipControls)
  $Template='Write-Output "Fast evidence capture tests passed for $ShellContract."'
  $Expected="Fast evidence capture tests passed for $Contract."
  $Records=@($Text -split '\r?\n'|Where-Object{$_-cne''})
  if(@($Records|Where-Object{$_-ceq$Expected}).Count-ne1-or$Records[-1]-cne$Expected){throw "Unit C $Contract shell-label contract drifted"}
  if(([regex]::Matches($CaptureSource,[regex]::Escape($Template))).Count-ne1){throw 'Unit C shell-label production ownership drifted'}
  if(-not$CaptureSource.TrimEnd().EndsWith($Template,[StringComparison]::Ordinal)){throw 'Unit C shell-label terminal source ownership drifted'}
  if(-not$SkipControls){
    $Controls=[ordered]@{removal='';replacement='Write-Output "Fast evidence capture tests passed for shell."';duplication=($Template+"`n"+$Template);appended_output=($Template+"`nWrite-Output `"after terminal label`"");case_change='Write-Output "fast evidence capture tests passed for $ShellContract."';wrong_label='Write-Output "Environment snapshot tests passed for $ShellContract."'}
    foreach($Case in $Controls.GetEnumerator()){
      $Corrupt=$CaptureSource.Replace($Template,$Case.Value);if($Corrupt-ceq$CaptureSource){throw "Unit C shell-label corruption $($Case.Key) did not initialize"}
      $Failure=$null;try{Assert-Wo25UnitCShellLabel -Text $Text -Contract $Contract -CaptureSource $Corrupt -SkipControls}catch{$Failure=$_};if($null-eq$Failure){throw "Unit C shell-label corruption $($Case.Key) earned credit"}
      if($CaptureSource-cne[IO.File]::ReadAllText((Join-Path $PSScriptRoot 'test_fast_evidence_capture.ps1'))){throw 'Unit C shell-label corruption did not restore source bytes'}
    }
  }
}

function Invoke-Wo25UnitCFocusedEvidence { param([string]$Cargo)
  $UnitCPrepareOutcome = 'failed'
  Write-HumPhaseMarker 'wo25-unit-c-prepare' 'start'
  try {
  Initialize-Wo25WindowsToolchain;$Source=[IO.File]::ReadAllText((Join-Path $PSScriptRoot 'check_all.ps1'));Assert-Wo25EvidenceTierDispatcherContract -Source $Source
  Assert-Wo25UnitCV2OrchestrationContract
  Assert-Wo25UnitCIsolationContract
  $MutationCall='  Invoke-HumPhase ''wo25-unit-c-mutation'' { Invoke-Wo25UnitCMutation'+'Evidence -Cargo $Cargo }';$MutationCount='mutation_'+'count=8';$HygieneCount='hygiene_'+'file_count=591'
  foreach($Required in @($MutationCall,$MutationCount,$HygieneCount)){if(([regex]::Matches($Source,[regex]::Escape($Required))).Count -ne 1){throw "Work Order 25 Unit C integrated evidence drifted: $Required"};$Corrupt=$Source.Replace($Required,'');if(([regex]::Matches($Corrupt,[regex]::Escape($Required))).Count -ne 0){throw "Work Order 25 Unit C corruption did not initialize: $Required"}}
  foreach($Stale in @(('mutation_'+'count=7'),('hygiene_'+'file_count=584'))){if($Source.Contains($Stale)){throw "Work Order 25 Unit C retained stale integrated evidence: $Stale"}}
  $Honest=@(Get-Wo25ExpectedMutationReceiptRecords);Assert-Wo25MutationReceiptRecords $Honest;$Zero='0'*64;$Wrong='1'*64
  foreach($Case in @(@($Honest[0..6]),@($Honest[0..6]+$Honest[6]),@($Honest[0..6]+($Honest[7]-replace'^I08','I09')),@(@($Honest[1],$Honest[0])+@($Honest[2..7])),@($Honest+"I09|rejected|$Wrong"),@("I01|rejected|$Zero"+$Honest[1..7]),@("I01|rejected|$Wrong"+$Honest[1..7]),@($Honest[0..5]+($Honest[6]-replace'\|[0-9a-f]{64}$',('|'+($Honest[0]-split'\|')[2]))+$Honest[7]),@(($Honest[0]-replace'^I01','I02')+$Honest[1..7]))){$Failure=$null;try{Assert-Wo25MutationReceiptRecords @($Case)}catch{$Failure=$_};if($null-eq$Failure){throw 'Unit C mutation receipt corruption earned credit'}}
    $UnitCPrepareOutcome = 'completed'
  } finally {
    Write-HumPhaseMarker 'wo25-unit-c-prepare' 'end' $UnitCPrepareOutcome
  }
  if($env:OS -eq 'Windows_NT'){
    $Capture=Join-Path $PSScriptRoot 'test_fast_evidence_capture.ps1';$PwshApplications=@(Get-Command pwsh -CommandType Application -All -ErrorAction Stop);$null=Select-FirstApplicationSource $PwshApplications 'Unit C equivalence pwsh selection';$Pwsh=@($PwshApplications[0]);$Rows=@();$Allowed='CARGO_HOME,COMSPEC,HOME,OS,PATH,PATHEXT,ProgramFiles,PSModulePath,RUNNER_TEMP,RUSTUP_HOME,RUSTUP_TOOLCHAIN,SystemRoot,TEMP,TMP,TMPDIR,USERPROFILE,WINDIR,CI,GITHUB_ACTIONS,GITHUB_ACTION,GITHUB_ACTOR,GITHUB_API_URL,GITHUB_ENV,GITHUB_EVENT_NAME,GITHUB_EVENT_PATH,GITHUB_GRAPHQL_URL,GITHUB_JOB,GITHUB_OUTPUT,GITHUB_PATH,GITHUB_REF,GITHUB_REPOSITORY,GITHUB_RUN_ATTEMPT,GITHUB_RUN_ID,GITHUB_SERVER_URL,GITHUB_SHA,GITHUB_STEP_SUMMARY,GITHUB_TOKEN,GITHUB_WORKFLOW,GITHUB_WORKSPACE,RUNNER_ARCH,RUNNER_OS,RUNNER_TOOL_CACHE,HUM_CANONICAL_SEAL_EVIDENCE_TIER,HUM_EVIDENCE_RECEIPT,HUM_BUILD_TARGET,HUM_BUILD_TOOLCHAIN,INCLUDE,LIB,LIBPATH,VCINSTALLDIR,VCToolsInstallDir,VSCMD_ARG_HOST_ARCH,VSCMD_ARG_TGT_ARCH,WindowsSdkDir,WindowsSDKVersion,GIT_CONFIG_COUNT,GIT_CONFIG_KEY_0,GIT_CONFIG_VALUE_0'.Split(',');$Explicit=[ordered]@{};foreach($Key in $Allowed){$Value=[Environment]::GetEnvironmentVariable($Key);if($null-ne$Value){$Explicit[$Key]=$Value}};$env:HUM_UNIT_C_AMBIENT_SENTINEL='reject';$env:HUM_UNIT_C_SECRET_SENTINEL='secret'
    $UnitCShells = [Collections.Generic.List[object]]::new()
    $UnitCFailure = $null
    try {
      foreach($Contract in @(@('powershell',"$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"),@('pwsh',[string]$Pwsh[0].Source))){
        $UnitCShell = [pscustomobject]@{
          Contract = $Contract
          Phase = 'wo25-unit-c-equivalence-' + $Contract[0]
          Process = $null
          Started = $false
          Out = $null
          Err = $null
          Path = ''
          Scratch = ''
          Expected = $null
        }
        $UnitCShells.Add($UnitCShell)
        try { Write-HumPhaseMarker $UnitCShell.Phase 'start' } catch { }
        $Path=[IO.Path]::GetFullPath($Contract[1]);$Scratch=Join-Path ([IO.Path]::GetTempPath()) "hum-unit-c-equivalence-$($Contract[0])-$PID";$Child='$a=@([Environment]::GetEnvironmentVariables().Keys|%{[string]$_}|Sort-Object);if(@($a|Group-Object{$_.ToLowerInvariant()}|? Count -gt 1).Count-ne0){throw "child environment duplicate identity"};$h=@();foreach($n in $a){$v=[Environment]::GetEnvironmentVariable($n);if($null-eq$v-or$v.Contains("`r")-or$v.Contains("`n")-or$v.Contains([char]0)){throw "child environment value: $n"};$z=[Security.Cryptography.SHA256]::Create();try{$h+=,-join($z.ComputeHash([Text.Encoding]::UTF8.GetBytes($v))|%{$_.ToString("x2")})}finally{$z.Dispose()}};$x=[Diagnostics.Process]::GetCurrentProcess().MainModule.FileName;$r=[ordered]@{Runtime="'+$Contract[0]+'";Path=$x;Sha=(&{$z=[Security.Cryptography.SHA256]::Create();try{-join($z.ComputeHash([IO.File]::ReadAllBytes($x))|%{$_.ToString("x2")})}finally{$z.Dispose()}});Keys=$a;Hashes=$h};[Console]::Out.WriteLine("HUM_CHILD_ENV_V1|"+[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($r|ConvertTo-Json -Compress))));[Console]::Out.Flush();& "'+$Capture+'" -ShellContract "'+$Contract[0]+'" -ScratchRoot "'+$Scratch+'";exit $LASTEXITCODE';$Start=New-Object Diagnostics.ProcessStartInfo;$Start.FileName=$Path;$Start.UseShellExecute=$false;$Start.RedirectStandardOutput=$true;$Start.RedirectStandardError=$true;$Start.Environment.Clear();foreach($Entry in $Explicit.GetEnumerator()){$Start.Environment[$Entry.Key]=$Entry.Value};$RuntimeDirectory=[IO.Path]::GetDirectoryName($Path);$Start.Environment['Path']="$RuntimeDirectory;$($Start.Environment['Path'])";$ExpectedKeys=@($Start.Environment.Keys|Sort-Object);$ExpectedHashes=@($ExpectedKeys|%{Get-Wo25Sha256 ([Text.Encoding]::UTF8.GetBytes($Start.Environment[$_]))});$ExpectedEnvironment=[pscustomobject]@{Keys=$ExpectedKeys;Hashes=$ExpectedHashes};foreach($Arg in @('-NoLogo','-NoProfile','-NonInteractive','-Command',$Child)){$Start.ArgumentList.Add($Arg)};
        $Process = New-Object Diagnostics.Process
        $UnitCShell.Process = $Process
        $UnitCShell.Path = $Path
        $UnitCShell.Scratch = $Scratch
        $UnitCShell.Expected = $ExpectedEnvironment
        $Process.StartInfo = $Start
        if (-not $Process.Start()) { throw "Unit C $($Contract[0]) equivalence launch failed" }
        $UnitCShell.Started = $true
        $UnitCShell.Out = $Process.StandardOutput.ReadToEndAsync()
        $UnitCShell.Err = $Process.StandardError.ReadToEndAsync()
      }
    } catch {
      $UnitCFailure = $_
    } finally {
      # Launch both before waiting. Every holder keeps its own channels,
      # expected environment and runtime identity; join in the original order.
      foreach ($UnitCShell in $UnitCShells) {
        $Contract = $UnitCShell.Contract
        $UnitCEquivalencePhase = $UnitCShell.Phase
        $UnitCEquivalenceOutcome = 'failed'
        try {
          if (-not $UnitCShell.Started -and $null -ne $UnitCShell.Process) {
            # Start can fail after associating its Process object. Retain
            # ownership of that child instead of assuming no launch occurred.
            try { if ($UnitCShell.Process.Id -gt 0) { $UnitCShell.Started = $true } } catch { }
          }
          if (-not $UnitCShell.Started) { continue }
          $Process = $UnitCShell.Process
          $Path = $UnitCShell.Path
          $Scratch = $UnitCShell.Scratch
          $ExpectedEnvironment = $UnitCShell.Expected
          $Out = $UnitCShell.Out
          $Err = $UnitCShell.Err
          $UnitCChildFailure = $null
          if ($null -eq $Out -or $null -eq $Err) {
            # A failed pipe setup cannot yield a row. Close parent pipe reads
            # before waiting so an unconsumed full pipe cannot block its child.
            try { throw "Unit C $($Contract[0]) channel capture did not initialize" } catch { $UnitCChildFailure = $_ }
            try { $Process.StandardOutput.Close() } catch { try { Write-Warning "Unit C $($Contract[0]) stdout close also failed: $($_.Exception.Message)" } catch { } }
            try { $Process.StandardError.Close() } catch { try { Write-Warning "Unit C $($Contract[0]) stderr close also failed: $($_.Exception.Message)" } catch { } }
          }
          try { $Process.WaitForExit() } catch { if ($null -eq $UnitCChildFailure) { $UnitCChildFailure = $_ } }
          foreach ($UnitCDrain in @($Out, $Err)) {
            if ($null -ne $UnitCDrain) {
              try { [void]$UnitCDrain.GetAwaiter().GetResult() } catch {
                if ($null -eq $UnitCChildFailure) { $UnitCChildFailure = $_ }
                else { try { Write-Warning "Unit C $($Contract[0]) additional drain failure: $($_.Exception.Message)" } catch { } }
              }
            }
          }
          if ($null -ne $UnitCChildFailure) { throw $UnitCChildFailure }
          $ChildError=$Err.Result;if($Process.ExitCode-ne0-or$ChildError-cne''){throw "Unit C $($Contract[0]) child failed: exit=$($Process.ExitCode); stderr=$ChildError"};$Expected="Fast evidence capture tests passed for $($Contract[0]).";$Text=$Out.Result;$First=$Text.IndexOf("`n");if($First-lt 0-or-not$Text.StartsWith('HUM_CHILD_ENV_V1|')){throw "Unit C $($Contract[0]) child environment report missing"};$Report=([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Text.Substring(17,$First-17).TrimEnd("`r")))|ConvertFrom-Json);$Text=$Text.Substring($First+1);Assert-Wo25UnitCShellLabel -Text $Text -Contract $Contract[0] -CaptureSource ([IO.File]::ReadAllText($Capture));$Rows+=,[pscustomobject]@{Name=$Contract[0];Path=$Path;Version=(Get-Item $Path).VersionInfo.FileVersion;Sha=(Get-FileHash $Path -Algorithm SHA256).Hash.ToLowerInvariant();Report=$Report;Expected=$ExpectedEnvironment;Exit=$Process.ExitCode;Quiescent=$Process.HasExited;Stdout=$Text.Replace($Expected,'Fast evidence capture tests passed for <shell>.');Stderr=$ChildError;Cleanup=(-not(Test-Path -LiteralPath $Scratch))}
          $UnitCEquivalenceOutcome = 'completed'
        } catch {
          if ($null -eq $UnitCFailure) { $UnitCFailure = $_ }
          else { try { Write-Warning "Unit C $($Contract[0]) additional child failure: $($_.Exception.Message)" } catch { } }
        } finally {
          if ($null -ne $UnitCShell.Process) {
            try { $UnitCShell.Process.Dispose() } catch {
              $UnitCEquivalenceOutcome = 'failed'
              if ($null -eq $UnitCFailure) { $UnitCFailure = $_ }
              else { try { Write-Warning "Unit C $($Contract[0]) additional dispose failure: $($_.Exception.Message)" } catch { } }
            }
          }
          try { Write-HumPhaseMarker $UnitCEquivalencePhase 'end' $UnitCEquivalenceOutcome } catch { }
        }
      }
      try { Remove-Item Env:HUM_UNIT_C_AMBIENT_SENTINEL,Env:HUM_UNIT_C_SECRET_SENTINEL -ErrorAction Stop } catch {
        if ($null -eq $UnitCFailure) { $UnitCFailure = $_ }
        else { try { Write-Warning "Unit C additional environment cleanup failure: $($_.Exception.Message)" } catch { } }
      }
    }
    if ($null -ne $UnitCFailure) { throw $UnitCFailure }

    if(@($Rows|Where-Object{$_.Report.Keys -contains'HUM_UNIT_C_AMBIENT_SENTINEL'-or$_.Report.Keys -contains'HUM_UNIT_C_SECRET_SENTINEL'}).Count-ne0){throw 'Unit C ambient or secret-like environment escaped into child'};$Failure=Get-Wo25UnitCEquivalenceFailure $Rows;if($Failure-ne''){
      if($Failure-ceq'normalized_contract_output'){
        $OutputDiagnosticStatus='unavailable';$OutputDiagnosticCreated=0;$OutputFacts=@()
        try{
          # Artifact-only UTF-8 re-encoding of the exact compared strings, not native stream bytes.
          $OutputEncoding=[Text.UTF8Encoding]::new($false,$true);$OutputPayloads=@()
          $OutputNames=@('unit-c-equivalence-powershell-stdout.bin','unit-c-equivalence-pwsh-stdout.bin')
          for($OutputIndex=0;$OutputIndex-lt2;$OutputIndex++){
            $OutputBytes=$OutputEncoding.GetBytes($Rows[$OutputIndex].Stdout)
            $OutputPayloads+=,$OutputBytes
            $OutputFacts+=,[ordered]@{runtime=$Rows[$OutputIndex].Name;file=$OutputNames[$OutputIndex];utf16_length=$Rows[$OutputIndex].Stdout.Length;utf8_bytes=$OutputBytes.Length;sha256=(Get-Wo25Sha256 $OutputBytes)}
          }
          if([string]::IsNullOrWhiteSpace($PhaseDiagnostics)-or-not[IO.Path]::IsPathFullyQualified($PhaseDiagnostics)){throw 'diagnostic_directory_unavailable'}
          $OutputDirectory=[IO.Path]::GetFullPath($PhaseDiagnostics)
          if(-not[IO.Directory]::Exists($OutputDirectory)-or([IO.File]::GetAttributes($OutputDirectory)-band[IO.FileAttributes]::ReparsePoint)){throw 'diagnostic_directory_unavailable'}
          $OutputBindingPath=Join-Path $OutputDirectory 'run-binding.txt'
          if(-not[IO.File]::Exists($OutputBindingPath)-or([IO.File]::GetAttributes($OutputBindingPath)-band[IO.FileAttributes]::ReparsePoint)){throw 'diagnostic_binding_unavailable'}
          $OutputBindingBytes=[IO.File]::ReadAllBytes($OutputBindingPath)
          $OutputBindingText=$OutputEncoding.GetString($OutputBindingBytes)
          $OutputBindings=@([regex]::Matches($OutputBindingText,'(?m)^binding_guid=([A-Za-z0-9]+)?$'))
          if($OutputBindings.Count-ne1){throw 'diagnostic_binding_invalid'}
          $OutputBinding=$OutputBindings[0].Groups[1].Value
          $OutputBindingHash=Get-Wo25Sha256 $OutputBindingBytes
          $OutputReceiptName='unit-c-equivalence-output-receipt.json'
          $OutputPaths=@($OutputNames+$OutputReceiptName|ForEach-Object{Join-Path $OutputDirectory $_})
          foreach($OutputPath in $OutputPaths){if([IO.File]::Exists($OutputPath)-or[IO.Directory]::Exists($OutputPath)){throw 'diagnostic_destination_occupied'}}
          for($OutputIndex=0;$OutputIndex-lt2;$OutputIndex++){
            $OutputStream=[IO.File]::Open($OutputPaths[$OutputIndex],[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
            $OutputDiagnosticCreated++
            try{$OutputStream.Write($OutputPayloads[$OutputIndex],0,$OutputPayloads[$OutputIndex].Length)}finally{$OutputStream.Dispose()}
          }
          for($OutputIndex=0;$OutputIndex-lt2;$OutputIndex++){
            $OutputReadback=[IO.File]::ReadAllBytes($OutputPaths[$OutputIndex])
            if([Convert]::ToBase64String($OutputReadback)-cne[Convert]::ToBase64String($OutputPayloads[$OutputIndex])){throw 'diagnostic_output_readback_mismatch'}
          }
          if([Convert]::ToBase64String([IO.File]::ReadAllBytes($OutputBindingPath))-cne[Convert]::ToBase64String($OutputBindingBytes)){throw 'diagnostic_binding_changed'}
          $OutputReceipt=[ordered]@{schema='hum_unit_c_equivalence_output_v1';representation='utf8_reencoding_of_normalized_post_prelude_stdout';binding=$OutputBinding;run_binding_sha256=$OutputBindingHash;rows=$OutputFacts}
          $OutputReceiptBytes=$OutputEncoding.GetBytes((ConvertTo-Json $OutputReceipt -Depth 5 -Compress)+"`n")
          $OutputStream=[IO.File]::Open($OutputPaths[2],[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
          $OutputDiagnosticCreated++
          try{$OutputStream.Write($OutputReceiptBytes,0,$OutputReceiptBytes.Length)}finally{$OutputStream.Dispose()}
          if([Convert]::ToBase64String([IO.File]::ReadAllBytes($OutputPaths[2]))-cne[Convert]::ToBase64String($OutputReceiptBytes)-or[Convert]::ToBase64String([IO.File]::ReadAllBytes($OutputBindingPath))-cne[Convert]::ToBase64String($OutputBindingBytes)){throw 'diagnostic_receipt_or_binding_readback_mismatch'}
          $OutputDiagnosticStatus='retained'
        }catch{$OutputDiagnosticStatus=if($OutputDiagnosticCreated-gt0){'partial'}else{'unavailable'}}
        # No raw output, environment report, paths or diagnostic exception messages in public logs.
        try{
          $OutputSummary="unit_c_output_diagnostics=$OutputDiagnosticStatus"
          foreach($OutputFact in $OutputFacts){$OutputSummary+=";$($OutputFact.runtime)_utf16_length=$($OutputFact.utf16_length);$($OutputFact.runtime)_utf8_bytes=$($OutputFact.utf8_bytes);$($OutputFact.runtime)_sha256=$($OutputFact.sha256)"}
          Write-Host $OutputSummary
        }catch{$OutputDiagnosticStatus='unavailable';try{Write-Host 'unit_c_output_diagnostics=unavailable'}catch{}}
      }
      throw "Unit C equivalence predicate failed: $Failure"
    };$Honest=ConvertTo-Json $Rows -Depth 8 -Compress
    if($Rows[0].Sha-isnot[string]-or$Rows[0].Sha-notmatch'^[0-9a-f]{64}$'){throw 'Unit C honest runtime SHA identity is malformed'}
    foreach($Control in @(@('runtime_identity',{param($r)$r[0].Sha='0'.PadRight(63,'0')}),@('runtime_identity',{param($r)$r[0].Report.Sha='1'*64}),@('runtime_identity',{param($r)$r[0].Report.Path=$r[1].Path}),@('child_environment',{param($r)$r[0].Report.Keys=@($r[0].Report.Keys|Where-Object{$_-cne'PATH'})}),@('child_environment',{param($r)$r[0].Report.Keys+=,'Path'}),@('child_environment',{param($r)$r[0].Report.Hashes[0]='1'*64}),@('environment_binding',{param($r)$r[0].Report.Hashes[0]='1'*64;$r[0].Expected.Hashes[0]='1'*64}),@('runtime_identity',{param($r)$t=$r[0].Report;$r[0].Report=$r[1].Report;$r[1].Report=$t}),@('exit_disposition',{param($r)$r[0].Exit=1}),@('normalized_contract_output',{param($r)$r[0].Stdout+='x'}),@('stderr_contract',{param($r)$r[0].Stderr='x'}),@('cleanup',{param($r)$r[0].Cleanup=$false}))){$Changed=@((ConvertFrom-Json (ConvertTo-Json $Rows -Depth 8)));$NonSha=ConvertTo-Json ($Changed[0]|Select-Object * -ExcludeProperty Sha) -Depth 8 -Compress;&$Control[1] $Changed;if($Control[0]-ceq'runtime_identity'-and$Changed[0].Sha.Length-eq63-and($Changed[0].Sha-match'^[0-9a-f]{64}$'-or(ConvertTo-Json ($Changed[0]|Select-Object * -ExcludeProperty Sha) -Depth 8 -Compress)-cne$NonSha)){throw 'Unit C runtime identity corruption initialization failed'};$Observed=Get-Wo25UnitCEquivalenceFailure $Changed;if($Observed-cne$Control[0]){throw "Unit C equivalence corruption failed: $($Control[0]) => $Observed"};if((ConvertTo-Json $Rows -Depth 8 -Compress)-cne$Honest){throw 'Unit C equivalence corruption did not restore honest bytes'}}
  } else {Write-Host 'Unit C Ubuntu PowerShell 7 equivalence remains publication-CI evidence'}
  $Selectors=@('shell::tests::pwsh7_adapter_is_thin_declarative_and_environment_bound','commit_message::tests::legacy_hook_corpus_matches_portable_rule','cli::preflight_repairs_stop_before_state_changing_launch')
  Push-Location (Join-Path $RepoRoot 'crates/hum-dev')
  try {
    $UnitCSelectorOrdinal = 0
    foreach($Selector in $Selectors){
      $UnitCSelectorOrdinal += 1
      $UnitCSelectorPhase = 'wo25-unit-c-selector-' + $UnitCSelectorOrdinal
      $UnitCSelectorOutcome = 'failed'
      Write-HumPhaseMarker $UnitCSelectorPhase 'start'
      try {
        Invoke-ExactRustTest "Work Order 25 Unit C $Selector" $Cargo $Selector
        $UnitCSelectorOutcome = 'completed'
      } finally {
        Write-HumPhaseMarker $UnitCSelectorPhase 'end' $UnitCSelectorOutcome
      }
    }
  } finally {Pop-Location}
}

function Get-Wo25UnitCProcessEvidence([int[]] $ProcessIds, [datetime] $ComparedFromUtc, [datetime] $ComparedToUtc) {
  $StartedUtc = [DateTime]::UtcNow.ToString('o')
  $Rows = [Collections.Generic.List[object]]::new()
  $Status = 'observed'
  try {
    # Compare the original Get-Process IDs. CIM only supplies attribution and
    # may miss a process that exited between the two observations.
    $ById = @{}
    foreach ($Process in Get-CimInstance -ClassName Win32_Process -Property Name,ProcessId,ParentProcessId,CreationDate -ErrorAction Stop) {
      $ById[[long]$Process.ProcessId] = $Process
    }
    $Seen = [Collections.Generic.HashSet[long]]::new()
    foreach ($Identity in (@($PID) + @($ProcessIds))) {
      $Current = [long]$Identity
      for ($Depth = 0; $Depth -lt 12 -and $Current -gt 0; $Depth++) {
        $Process = $ById[$Current]
        if ($null -eq $Process -or -not $Seen.Add($Current)) { break }
        $Created = if ($null -ne $Process.CreationDate) { $Process.CreationDate.ToUniversalTime() }
        $ParentId = [long]$Process.ParentProcessId
        $CreatedUtc = if ($null -ne $Created) { $Created.ToString('o') }
        $Rows.Add([pscustomobject]@{pid=$Current; parent_pid=$ParentId; name=$Process.Name; created_utc=$CreatedUtc})
        # A later holder of a reused parent PID is not this process's parent.
        $Parent = $ById[$ParentId]
        if ($null -eq $Created -or $Created -gt $ComparedToUtc -or $ParentId -le 0 -or
            $null -eq $Parent -or $null -eq $Parent.CreationDate -or
            $Parent.CreationDate.ToUniversalTime() -gt $Created) { break }
        $Current = $ParentId
      }
    }
  } catch {
    $Status = 'unavailable'
  }
  [pscustomobject]@{
    status=$Status; observer_pid=$PID; compared_pids=@($ProcessIds)
    compared_from_utc=$ComparedFromUtc.ToString('o'); compared_to_utc=$ComparedToUtc.ToString('o')
    sampled_from_utc=$StartedUtc; sampled_to_utc=[DateTime]::UtcNow.ToString('o'); rows=$Rows.ToArray()
  }
}

function Assert-Wo25UnitCIsolationContract {
  $LauncherPath=Join-Path $PSScriptRoot 'run_fast_evidence.ps1';$Launcher=[IO.File]::ReadAllText($LauncherPath);$Workflow=[IO.File]::ReadAllText((Join-Path $RepoRoot '.github/workflows/ci.yml'))
  foreach($Required in @('function New-HumIsolatedExecutable','function Assert-HumIsolatedExecutable','function Remove-HumIsolatedExecutable','[IO.File]::Copy','GetUnixFileMode','ReparsePoint','LinkType','isolated execution directory already exists','isolated executable byte identity failed')){if(-not$Launcher.Contains($Required)){throw "Unit C isolated launcher predicate missing: $Required"};if($Launcher.Replace($Required,'').Contains($Required)){throw "Unit C isolated launcher predicate is ambiguous: $Required"}}
  $IsolationNewCount=([regex]::Matches($Workflow,'New-HumIsolatedExecutable')).Count
  $IsolationRemoveCount=([regex]::Matches($Workflow,'Remove-HumIsolatedExecutable')).Count
  $IsolationLauncherCount=([regex]::Matches($Workflow,[regex]::Escape('. ./tools/run_fast_evidence.ps1'))).Count
  if($IsolationNewCount -eq 0 -or $IsolationRemoveCount -ne $IsolationNewCount -or $IsolationLauncherCount -ne $IsolationNewCount){throw "Unit C workflow isolation routes are unbalanced in .github/workflows/ci.yml: New-HumIsolatedExecutable=$IsolationNewCount, Remove-HumIsolatedExecutable=$IsolationRemoveCount, run_fast_evidence launcher=$IsolationLauncherCount. Every isolated route must carry all three markers; see Assert-Wo25UnitCIsolationContract in tools/check_all.ps1."}
  . $LauncherPath
  $Suffix=if($script:HumHostIsWindows){'.exe'}else{''};$Source=Join-Path $RepoRoot "target/debug/hum-dev$Suffix";$Record=New-HumIsolatedExecutable $Source ([IO.Path]::GetTempPath()) (Join-Path $RepoRoot 'target');$Original=[IO.File]::ReadAllBytes($Record.Executable);$Extra=Join-Path $Record.Directory 'extra';$HardRoot=Join-Path ([IO.Path]::GetTempPath()) "hum-unit-c-hardlink-$PID-$([Guid]::NewGuid().ToString('N'))";$HardSource=Join-Path $HardRoot 'source';$HardLink=Join-Path $HardRoot 'linked';$Handle=$null
  $CaptureProcessEvidence = $script:HumHostIsWindows -and $env:GITHUB_ACTIONS -ceq 'true'
  $PriorComparedFrom = if ($CaptureProcessEvidence) { [DateTime]::UtcNow }
  $PriorProcesses = @(Get-Process -Name hum-dev,cargo,rustc -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Id | Sort-Object)
  $PriorProcessEvidence = if ($CaptureProcessEvidence) {
    Get-Wo25UnitCProcessEvidence $PriorProcesses $PriorComparedFrom ([DateTime]::UtcNow)
  }
  $Reject={param($Name,$Expected,[scriptblock]$Action)$Attempts=0;$Failure=$null;try{&$Action;$Attempts++}catch{$Failure=$_.Exception.Message};if($Attempts-ne0-or$Failure-notlike$Expected){throw "Unit C isolation $Name disposition drifted: $Failure; attempts=$Attempts"}}
  try {
    $Canonical=Get-HumExecutableIdentity $Record.Source -AllowHardLinks;$Isolated=Get-HumExecutableIdentity $Record.Executable;if($Canonical.Links-lt2-or$Isolated.Links-ne1-or$Canonical.FileIdentity-ceq$Isolated.FileIdentity){throw 'Unit C canonical hard-link or physical-copy identity failed'};Assert-HumIsolatedExecutable $Record -RequireSource
    foreach($Field in @('SourceFileIdentity','Bytes','Sha256')){$Wrong=$Record.PSObject.Copy();$Wrong.$Field=if($Field-ceq'Bytes'){$Wrong.Bytes+1}else{'0'*64};&$Reject "source_$Field" '*canonical executable identity changed during transport*' {Assert-HumIsolatedExecutable $Wrong -RequireSource}}
    foreach($Field in @('ExecutableFileIdentity','Bytes','Sha256')){$Wrong=$Record.PSObject.Copy();$Wrong.$Field=if($Field-ceq'Bytes'){$Wrong.Bytes+1}else{'0'*64};&$Reject "destination_$Field" '*isolated executable byte identity failed*' {Assert-HumIsolatedExecutable $Wrong}}
    $Changed=[byte[]]$Original.Clone();$Changed[0]=$Changed[0]-bxor1;[IO.File]::WriteAllBytes($Record.Executable,$Changed);&$Reject 'destination_same_length_bytes' '*isolated executable byte identity failed*' {Assert-HumIsolatedExecutable $Record};[IO.File]::WriteAllBytes($Record.Executable,$Original)
    [IO.File]::WriteAllBytes($Extra,[byte[]]@(1));&$Reject 'destination_extra_file' '*isolated execution directory shape failed*' {Assert-HumIsolatedExecutable $Record};Remove-Item -LiteralPath $Extra -Force
    if([IO.Directory]::Exists($HardRoot)-or[IO.File]::Exists($HardSource)-or[IO.File]::Exists($HardLink)){throw 'Unit C hard-link fixture preexisted'};[void][IO.Directory]::CreateDirectory($HardRoot);$Parent=Get-Item -LiteralPath $HardRoot -Force;if(-not$Parent.PSIsContainer-or($Parent.Attributes-band[IO.FileAttributes]::ReparsePoint)-or[IO.Path]::GetPathRoot($HardSource)-cne[IO.Path]::GetPathRoot($HardLink)){throw 'Unit C hard-link fixture parent identity failed'}
    [IO.File]::Copy($Record.Executable,$HardSource,$false);$null=New-Item -ItemType HardLink -Path $HardLink -Target $HardSource -ErrorAction Stop;$A=Get-Item -LiteralPath $HardSource -Force;$B=Get-Item -LiteralPath $HardLink -Force;if($A.PSIsContainer-or$B.PSIsContainer-or($A.Attributes-band[IO.FileAttributes]::ReparsePoint)-or($B.Attributes-band[IO.FileAttributes]::ReparsePoint)-or$A.LinkType-cne'HardLink'-or$B.LinkType-cne'HardLink'-or$A.Length-ne$B.Length-or(Get-FileHash $HardSource -Algorithm SHA256).Hash-cne(Get-FileHash $HardLink -Algorithm SHA256).Hash){throw 'Unit C genuine hard-link identity failed'}
    &$Reject 'noncanonical_hard_link_source' '*canonical Cargo executable path identity failed*' {New-HumIsolatedExecutable $HardLink $HardRoot (Join-Path $RepoRoot 'target')};Remove-Item -LiteralPath $Record.Executable -Force;$null=New-Item -ItemType HardLink -Path $Record.Executable -Target $HardSource -ErrorAction Stop;&$Reject 'hard_link_destination' '*ordinary non-linked file*' {Assert-HumIsolatedExecutable $Record};Remove-Item -LiteralPath $Record.Executable -Force
    $AliasRecord = $null
    $SourceBefore = Get-HumExecutableIdentity $Record.Source -AllowHardLinks
    try {
      $SourceFilesystemRoot = [IO.Directory]::GetParent($Record.TargetRoot).FullName
      $AliasRecord = New-HumIsolatedExecutable $Record.Source $SourceFilesystemRoot $Record.TargetRoot
      $AliasCopy = Get-HumExecutableIdentity $AliasRecord.Executable
      if (($AliasCopy.FileIdentity.Split(':'))[0] -cne ($SourceBefore.FileIdentity.Split(':'))[0]) {
        throw 'Unit C source-alias fixture must share the canonical source filesystem'
      }
      Remove-Item -LiteralPath $AliasRecord.Executable -Force
      $null = New-Item -ItemType HardLink -Path $AliasRecord.Executable -Target $Record.Source -ErrorAction Stop
      $Alias = Get-HumExecutableIdentity $AliasRecord.Executable -AllowHardLinks
      $LinkedSource = Get-HumExecutableIdentity $Record.Source -AllowHardLinks
      if ($Alias.FileIdentity -cne $SourceBefore.FileIdentity -or $LinkedSource.FileIdentity -cne $Alias.FileIdentity -or
          $Alias.Links -ne ($SourceBefore.Links + 1) -or $LinkedSource.Links -ne $Alias.Links -or
          $Alias.Bytes -ne $SourceBefore.Bytes -or $Alias.Sha256 -cne $SourceBefore.Sha256) {
        throw 'Unit C source-alias fixture is not a genuine unchanged canonical hard link'
      }
      &$Reject 'source_alias_destination' '*aliases canonical source*' { Assert-HumIsolatedExecutable $AliasRecord }
    } finally {
      if ($null -ne $AliasRecord) {
        if ([IO.File]::Exists($AliasRecord.Executable)) { Remove-Item -LiteralPath $AliasRecord.Executable -Force }
        if ([IO.Directory]::Exists($AliasRecord.Directory)) { Remove-Item -LiteralPath $AliasRecord.Directory -Force }
        if ([IO.File]::Exists($AliasRecord.Executable) -or [IO.Directory]::Exists($AliasRecord.Directory)) {
          throw 'Unit C source-alias fixture cleanup failed'
        }
      }
      $SourceAfter = Get-HumExecutableIdentity $Record.Source -AllowHardLinks
      if ($SourceAfter.FileIdentity -cne $SourceBefore.FileIdentity -or $SourceAfter.Links -ne $SourceBefore.Links -or
          $SourceAfter.Bytes -ne $SourceBefore.Bytes -or $SourceAfter.Sha256 -cne $SourceBefore.Sha256) {
        throw 'Unit C canonical source changed during source-alias fixture'
      }
    }
    Write-Host 'ok - same-filesystem canonical hard-link alias rejected and removed; source identity and bytes preserved'
    [IO.File]::Copy($Record.Source,$Record.Executable,$false);$Record.ExecutableFileIdentity=(Get-HumExecutableIdentity $Record.Executable).FileIdentity
    $Reparse='($Item.Attributes -band [IO.FileAttributes]::ReparsePoint)';if(-not$Launcher.Contains($Reparse)-or$Launcher.Replace($Reparse,'').Contains($Reparse)){throw 'Unit C isolated destination reparse ownership drifted'}
    $TreeCases=[ordered]@{exact=$Record.TargetRoot;direct=(Join-Path $Record.TargetRoot 'direct');deep=(Join-Path $Record.TargetRoot 'direct/deep')};if($script:HumHostIsWindows){$TreeCases.case_variant=$Record.TargetRoot.ToUpperInvariant()};foreach($Case in $TreeCases.GetEnumerator()){$Wrong=[pscustomobject]@{Source=$Record.Source;Executable=$Record.Source;Directory=$Case.Value;TargetRoot=$Record.TargetRoot;Bytes=$Record.Bytes;Sha256=$Record.Sha256};$Failure=$null;try{Assert-HumIsolatedExecutable $Wrong}catch{$Failure=$_.Exception.Message};if($Failure-cne'target-tree directory identity'){throw "Unit C target-tree $($Case.Key) disposition drifted: $Failure"}}
    $Wrong.Directory=$Record.TargetRoot+'-outside';$Failure=$null;try{Assert-HumIsolatedExecutable $Wrong}catch{$Failure=$_.Exception.Message};if($Failure-ceq'target-tree directory identity'){throw 'Unit C prefix-similar outside directory was classified inside target'}
    if($script:HumHostIsWindows){$Handle=[IO.File]::Open($Record.Executable,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read);$Failure=$null;try{Remove-HumIsolatedExecutable $Record}catch{$Failure=$_.Exception.Message};if($null-eq$Failure-or-not[IO.File]::Exists($Record.Executable)){throw 'Unit C live-handle cleanup corruption escaped'};$Handle.Dispose();$Handle=$null}
    Remove-HumIsolatedExecutable $Record;$Failure=$null;try{Assert-HumIsolatedExecutable $Record}catch{$Failure=$_.Exception.Message};if($null-eq$Failure){throw 'Unit C isolated directory reuse earned credit'}
    $FinalComparedFrom = if ($CaptureProcessEvidence) { [DateTime]::UtcNow }
    $FinalProcesses = @(Get-Process -Name hum-dev,cargo,rustc -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Id | Sort-Object)
    $FinalComparedTo = if ($CaptureProcessEvidence) { [DateTime]::UtcNow }
    if ([string]::Join(',',$PriorProcesses) -cne [string]::Join(',',$FinalProcesses)) {
      try {
        if ($CaptureProcessEvidence) {
          $FinalProcessEvidence = Get-Wo25UnitCProcessEvidence $FinalProcesses $FinalComparedFrom $FinalComparedTo
          $Evidence = @{before=$PriorProcessEvidence; after=$FinalProcessEvidence} | ConvertTo-Json -Depth 6 -Compress
          # The public focused Rust integration test surfaces child stderr.
          [Console]::Error.WriteLine("HUM_UNIT_C_PROCESS_EVIDENCE $Evidence")
        }
      } finally { throw 'Unit C isolation control process quiescence failed' }
    }
  } finally {if($null-ne$Handle){$Handle.Dispose()};if([IO.Directory]::Exists($Record.Directory)){if([IO.File]::Exists($Record.Executable)){Remove-Item -LiteralPath $Record.Executable -Force};[IO.File]::Copy($Record.Source,$Record.Executable,$false);$Record.ExecutableFileIdentity=(Get-HumExecutableIdentity $Record.Executable).FileIdentity;Remove-HumIsolatedExecutable $Record};if([IO.Directory]::Exists($HardRoot)){Remove-Item -LiteralPath $HardRoot -Recurse -Force};if([IO.Directory]::Exists($HardRoot)){throw 'Unit C hard-link fixture cleanup failed'}}
}

function Invoke-Wo25StrictModeContract {
  # Focused StrictMode regression. StrictMode is NOT enabled globally (see the
  # leniency inventory in tools/test_ci_policy.ps1); instead the
  # leniency-sensitive contract assertions run inside a confined
  # `& { Set-StrictMode -Version Latest; ... }` scope, which proves they never
  # read an unset variable. The full dispatcher contract runs WITH its
  # 41-case in-memory stale-control matrix because the matrix's needle
  # variables are the exact failure shape of the 2026-09-23 stale-rename
  # incident ($FastStart renamed to $HygieneBoundary with stale references
  # left behind, silently evaluating to $null). This scope also caught a real
  # vacuous control: the first Unit C case was wrapped in an extra array
  # level (`,@(...)` precedence), so it tested the empty string and always
  # "rejected in memory" without testing anything.
  $Source = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'check_all.ps1'))
  & {
    Set-StrictMode -Version Latest
    Assert-Wo25EvidenceTierDispatcherContract -Source $Source
    Assert-Wo25UnitBTransportContract
    Assert-Wo25UnitCIsolationContract
  }
  Write-Host 'ok - Work Order 25 StrictMode contract passed under confined StrictMode'
}

function Assert-Wo25UnitCV2OrchestrationContract {
  $Summary=[IO.File]::ReadAllText((Join-Path $RepoRoot 'crates/hum-dev/src/summary.rs'))
  $Status=[IO.File]::ReadAllText((Join-Path $RepoRoot 'crates/hum-dev/src/status.rs'))
  $Workflow=[IO.File]::ReadAllText((Join-Path $RepoRoot '.github/workflows/ci.yml'))
  foreach($Field in @('orchestration_runtime','orchestration_version','orchestration_executable_sha256')){if(-not$Summary.Contains($Field)){throw "Unit C v2 field ownership missing: $Field"}}
  foreach($Required in @('hum.evidence_summary.v2','wo25.unit_c.v2','powershell-core','hum-evidence-summary.v2.json','hum-evidence-summary-v2-')){if(-not($Summary.Contains($Required)-or$Status.Contains($Required)-or$Workflow.Contains($Required))){throw "Unit C v2 contract missing: $Required"}}
  foreach($Forbidden in @('HUM_DEV_'+'PWSH')){foreach($Production in @($Workflow,[regex]::Replace($Summary,'(?s)#\[cfg\(test\)\].*$',''))){if($Production.Contains($Forbidden)){throw "Unit C ambient orchestration override entered production: $Forbidden"}}}
  foreach($Platform in @('ubuntu','windows')){
    $Path=Join-Path $RepoRoot "fixtures/evidence/job_summary_$Platform.v2.json";$Bytes=[IO.File]::ReadAllBytes($Path);if($Bytes.Length-eq0-or$Bytes[-1]-ne10-or$Bytes-contains13){throw "Unit C $Platform v2 fixture framing drifted"}
    $Value=[Text.Encoding]::UTF8.GetString($Bytes)|ConvertFrom-Json;if($Value.schema-cne'hum.evidence_summary.v2'-or$Value.policy-cne'wo25.unit_c.v2'-or$Value.orchestration_runtime-cne'powershell-core'-or$Value.orchestration_version-notmatch'^7(?:\.[0-9]+)+$'-or$Value.orchestration_executable_sha256-notmatch'^[0-9a-f]{64}$'-or$Value.orchestration_executable_sha256-ceq('0'*64)){throw "Unit C $Platform v2 fixture identity drifted"}
  }
  $ExpectedInventory = @(
    @('V01', 'schema', 'missing', 'canonical_parser'),
    @('V02', 'schema', 'mixed_v1_v2', 'status_pair'),
    @('V03', 'orchestration_runtime', 'missing', 'orchestration_runtime'),
    @('V04', 'orchestration_runtime', 'substituted', 'orchestration_runtime'),
    @('V05', 'orchestration_version', 'malformed', 'orchestration_version'),
    @('V06', 'orchestration_version', 'swapped_without_rebinding', 'stage_binding'),
    @('V07', 'orchestration_executable_sha256', 'all_zero', 'orchestration_executable_sha256'),
    @('V08', 'orchestration_executable_sha256', 'fabricated', 'stage_binding'),
    @('V09', 'orchestration_executable_sha256', 'cross_platform_swap', 'stage_binding'),
    @('V10', 'payload', 'v1_filename', 'transport_filename'),
    @('V11', 'artifact', 'alternate_grammar', 'artifact_name'),
    @('V12', 'archive', 'extra_entry', 'transport_closure'),
    @('V13', 'selector_count', 'legacy_128_in_v2', 'summary_selector_count'),
    @('V14', 'mutation_count', 'legacy_seven_in_v2', 'summary_mutation_count'),
    @('V15', 'selector_count', 'unexpected_132_in_v2', 'summary_selector_count'),
    @('V16', 'mutation_count', 'unexpected_nine_in_v2', 'summary_mutation_count')
  )
  $InventoryFields = @('id', 'field', 'corruption', 'owner')
  $AssertInventory = {
    param($Matrix)
    if ($Matrix.schema -isnot [string] -or $Matrix.schema -cne 'hum.summary_corruption_cases.v2') {
      throw 'Unit C v2 corruption matrix drifted: schema'
    }
    $Rows = @($Matrix.rows)
    if ($Rows.Count -ne $ExpectedInventory.Count) {
      throw 'Unit C v2 corruption matrix drifted: rows'
    }
    for ($Row = 0; $Row -lt $ExpectedInventory.Count; $Row++) {
      for ($Column = 0; $Column -lt $InventoryFields.Count; $Column++) {
        $Field = $InventoryFields[$Column]
        $Actual = $Rows[$Row].$Field
        if ($Actual -isnot [string] -or $Actual -cne $ExpectedInventory[$Row][$Column]) {
          throw "Unit C v2 corruption matrix drifted: row $($Row + 1) $Field"
        }
      }
    }
  }
  $MatrixPath = Join-Path $RepoRoot 'fixtures/evidence/summary_corruption_cases.v2.json'
  $OriginalMatrixBytes = [IO.File]::ReadAllBytes($MatrixPath)
  $Matrix = (New-Object Text.UTF8Encoding($false, $true)).GetString($OriginalMatrixBytes) | ConvertFrom-Json
  & $AssertInventory $Matrix
  $HonestJson = $Matrix | ConvertTo-Json -Depth 4 -Compress
  $Cases = [ordered]@{
    stale_twelve = 'rows'
    missing = 'rows'
    duplicate = "row $($ExpectedInventory.Count) id"
    reordered = 'row 1 id'
    extra = 'rows'
    substituted = 'row 1 id'
    wrong_schema = 'schema'
    changed_field = 'row 1 field'
    changed_corruption = 'row 1 corruption'
    changed_owner = 'row 1 owner'
  }
  foreach ($Case in $Cases.GetEnumerator()) {
    $Corrupt = $HonestJson | ConvertFrom-Json
    switch ($Case.Key) {
      'stale_twelve' { $Corrupt.rows = @($Corrupt.rows[0..11]) }
      'missing' { $Corrupt.rows = @($Corrupt.rows[0..($Corrupt.rows.Count - 2)]) }
      'duplicate' { $Corrupt.rows[-1] = $Corrupt.rows[0] }
      'reordered' { $First = $Corrupt.rows[0]; $Corrupt.rows[0] = $Corrupt.rows[1]; $Corrupt.rows[1] = $First }
      'extra' { $Corrupt.rows = @($Corrupt.rows) + @($Corrupt.rows[0]) }
      'substituted' { $Corrupt.rows[0].id = 'V99' }
      'wrong_schema' { $Corrupt.schema = 'hum.summary_corruption_cases.v1' }
      'changed_field' { $Corrupt.rows[0].field = 'policy' }
      'changed_corruption' { $Corrupt.rows[0].corruption = 'substituted' }
      'changed_owner' { $Corrupt.rows[0].owner = 'status_pair' }
    }
    if (($Corrupt | ConvertTo-Json -Depth 4 -Compress) -ceq $HonestJson) {
      throw "Unit C v2 inventory corruption did not initialize: $($Case.Key)"
    }
    $Failure = $null
    try { & $AssertInventory $Corrupt } catch { $Failure = $_.Exception.Message }
    if ($Failure -cne "Unit C v2 corruption matrix drifted: $($Case.Value)") {
      throw "Unit C v2 inventory corruption $($Case.Key) missed its owner: $Failure"
    }
    Write-Host "ok - Unit C v2 inventory $($Case.Key) rejected at $($Case.Value)"
  }
  & $AssertInventory $Matrix
  if (($Matrix | ConvertTo-Json -Depth 4 -Compress) -cne $HonestJson -or
      [Convert]::ToBase64String([IO.File]::ReadAllBytes($MatrixPath)) -cne [Convert]::ToBase64String($OriginalMatrixBytes)) {
    throw 'Unit C v2 inventory controls changed the honest fixture'
  }
  Write-Host 'ok - Unit C v2 inventory honest fixture and bytes preserved'
  if(([regex]::Matches($Workflow,[regex]::Escape('--pwsh'))).Count-lt3-or-not$Workflow.Contains('$PSHOME')){throw 'Unit C workflow does not bind its PowerShell host explicitly'}
  foreach($Stale in @('hum-evidence-summary.v1.json','hum-evidence-summary-v1-${{')){if($Workflow.Contains($Stale)){throw "Unit C workflow retained stale v1 summary transport: $Stale"}}
}

function Invoke-Wo25UnitCMutationEvidence { param([string]$Cargo)
  Push-Location (Join-Path $RepoRoot 'crates/hum-dev')
  try {
    $Path=Join-Path $RepoRoot 'crates/hum-dev/src/shell.rs';$Original=[IO.File]::ReadAllBytes($Path);$Text=[Text.Encoding]::UTF8.GetString($Original)
    $Needle='        ordinary_file(&self.path, self.predicate)?;';$Replacement='        let _ = (&self.path, self.predicate);';$Stale='        ordinary_file(&self.executable, "pwsh_executable")?;';$Wrong='ordinary_file(&path, predicate)?;'
    $Owns={param($Source,$Target,$Mutation)$Owner=[regex]::Match($Source,'(?s)pub\(crate\) fn reauthenticate\(&self\).*?(?=    pub\(crate\) fn path)');$Owner.Success-and([regex]::Matches($Source,[regex]::Escape($Target))).Count-eq1-and([regex]::Matches($Owner.Value,[regex]::Escape($Target))).Count-eq1-and-not$Source.Contains($Stale)-and$Target-cne$Wrong-and$Mutation-cne$Target};if(-not(& $Owns $Text $Needle $Replacement)){throw 'I08 ExecutableBinding reauthentication target ownership failed'};foreach($Case in @(@('missing',$Text.Replace($Needle,''),$Needle,$Replacement),@('duplicate',$Text+$Needle,$Needle,$Replacement),@('stale',$Text,$Stale,$Replacement),@('wrong nearby',$Text,$Wrong,$Replacement),@('no semantic change',$Text,$Needle,$Needle))){if(& $Owns $Case[1] $Case[2] $Case[3]){throw "I08 $($Case[0]) target corruption earned credit"}}
    try {
      [IO.File]::WriteAllText($Path,$Text.Replace($Needle,$Replacement),(New-Object Text.UTF8Encoding($false)))
      $Failure=$null;$Output=New-Object 'Collections.Generic.List[string]';try{& {Invoke-HumContainedExactRustTest 'Work Order 25 I08 predicate-specific failure' $Cargo 'shell::tests::pwsh7_adapter_is_thin_declarative_and_environment_bound'} 6>&1|ForEach-Object{$Output.Add($_.ToString())}}catch{$Failure=$_}
      $Joined=[string]::Join("`n",$Output);if($null -eq $Failure-or$Joined-notmatch'assertion failed:\s+changed\.authenticate\(\)\.unwrap_err\(\)\.contains\("pwsh_executable"\)'){throw "I08 ExecutableBinding reauthentication mutation missed its owned rejection: $Joined; failure=$($Failure.Exception.Message)"}
      $script:Wo25MutationRecords.Add("I08|rejected|$(Get-Wo25Sha256 $Original)")
    } finally {[IO.File]::WriteAllBytes($Path,$Original)}
    $Restored=[IO.File]::ReadAllBytes($Path);if($Restored.Length-ne$Original.Length-or(Get-Wo25Sha256 $Restored)-cne(Get-Wo25Sha256 $Original)){throw 'I08 shell source restoration was partial'}
    Invoke-HumContainedExactRustTest 'Work Order 25 I08 honest restoration' $Cargo 'shell::tests::pwsh7_adapter_is_thin_declarative_and_environment_bound'
    $Credits=@(Get-ExactRustSelectorCredits);if($Credits.Count -gt 0 -and $Credits[-1] -ceq 'shell::tests::pwsh7_adapter_is_thin_declarative_and_environment_bound'){$script:ExactRustSelectorCredits.RemoveAt($script:ExactRustSelectorCredits.Count-1)}
  } finally {Pop-Location}
}
function Assert-SessionASurfaceRules {
  Write-Host '==> Session A source-surface rules'
  $HumRoots = @((Join-Path $RepoRoot 'examples'), (Join-Path $RepoRoot 'fixtures'))
  foreach ($Root in $HumRoots) {
    foreach ($File in Get-ChildItem -LiteralPath $Root -Recurse -Filter '*.hum') {
      $Text = [System.IO.File]::ReadAllText($File.FullName)
      if ([regex]::IsMatch($Text, '(?m)^\s*task [a-z]+ [a-z]+')) {
        throw "spaced task name remains in $($File.FullName)"
      }
      if ([regex]::IsMatch($Text, '(?m)^\s*(store [a-z]+ [a-z]+|app [A-Z][A-Za-z]*|[^\r\n]*\((?!borrow |change |consume )[a-z]+ [a-z]+:)')) {
        throw "spaced or noncanonical declaration name remains in $($File.FullName)"
      }
      if ($Text.Contains('Number')) {
        throw "Number type usage remains in $($File.FullName)"
      }
    }
  }

  foreach ($Relative in @('README.md', 'SPEC.md')) {
    $Path = Join-Path $RepoRoot $Relative
    $Text = [System.IO.File]::ReadAllText($Path)
    if ($Text.Contains('Number')) {
      throw "Number type usage remains in $Relative"
    }
  }
}

function Invoke-HumCoreCheck {
  param([string] $Group, [string] $Cargo)
  switch -CaseSensitive ($Group) {
    'format' { Invoke-Native 'cargo fmt --check' $Cargo @('fmt', '--check') }
    'check' { Invoke-Native 'cargo check --all-targets' $Cargo @('check', '--all-targets') }
    'tests' { Invoke-Native 'cargo test' $Cargo @('test') }
    'clippy' { Invoke-Native 'cargo clippy' $Cargo @('clippy', '--all-targets', '--', '-D', 'warnings', '-D', 'clippy::undocumented_unsafe_blocks') }
    'build' { Invoke-Native 'cargo build' $Cargo @('build') }
    'hygiene' {
      Invoke-HumPhase 'hygiene-strictmode-contract' { Invoke-Wo25StrictModeContract }
      Invoke-HumPhase 'hygiene-ci-policy-controls' { Invoke-RepoScript 'fixed validation policy controls' 'test_ci_policy.ps1' }
      Invoke-HumPhase 'hygiene-validation-bootstrap' { Invoke-RepoScript 'validation bootstrap probe' 'test_validation_bootstrap.ps1' }
      Invoke-HumPhase 'hygiene-workorder-discovery' { Invoke-RepoScript 'workorder discovery regression' 'test_workorder_discovery.ps1' }
      # Decision 0025 amendment (2026-09-23, boolean transport): the
      # status-boundary classifier is the consumer that lets workorders/
      # route at language rank. The fixed profiles (language/runtime/compiler)
      # run it only when the plan/push classify step computed
      # boundary_required=true using the ACCEPTED BASE policy; Fast (Full
      # tier) always runs it, as does the nightly.
      # HUM_CI_BOUNDARY_REQUIRED carries that precomputed boolean through the
      # CI evidence pipeline. It is unset for local runs and Full. Only an
      # explicit 'false' skips the tests; missing, empty, or malformed values
      # run them (fail safe). A PR that edits the trigger function cannot
      # change its own decision, because the boolean was computed from the
      # base policy before this code runs.
      $BoundaryRequired = $env:HUM_CI_BOUNDARY_REQUIRED -cne 'false'
      if ($BoundaryRequired) {
        Invoke-HumPhase 'hygiene-status-boundary' { Invoke-RepoScript 'Work Order status-boundary classifier tests' 'test_workorder_status_boundary.ps1' }
      } else {
        Write-Host 'Skipping Work Order status-boundary classifier tests: plan step computed boundary_required=false from the accepted base policy.'
      }
      Invoke-HumPhase 'hygiene-text' { Invoke-RepoScript 'text hygiene' 'check_text_hygiene.ps1' }
      Invoke-HumPhase 'hygiene-public-readiness' { Invoke-RepoScript 'public readiness' 'check_public_readiness.ps1' }
      Invoke-HumPhase 'hygiene-release-readiness' { Invoke-RepoScript 'release readiness' 'check_release_readiness.ps1' }
    }
    default { throw 'ci_profile: unknown core group' }
  }
}

# Decision 0030 Option B + BDFL example-policy ruling (2026-09-26):
# `hum check` now reports the complete static pipeline, so the two
# README-designated syntax sketches (examples/control_flow.hum and
# examples/session_server.hum, README.md:317-318) are expected rejections.
# The blanket `hum check examples` (exit 0) assertion is replaced by explicit
# coverage:
#   - the complete examples inventory is pinned (unexpected files fail);
#   - every supported example passes `hum check` in its own boundary;
#   - the two sketches are rejected with their actual diagnostic owners
#     (not just a nonzero exit);
#   - the aggregate directory run stays as integration coverage with the
#     exact expected rejection set, never as proof of individual app validity.
# Single-app vs directory capability difference (pinned, not changed):
# a lone `hum check <app>.hum` analyzes that app's authority boundary, so
# unknown capability families (e.g. `random.secure`) fire H0617 before the
# resolve stage runs; in directory mode there is no single app boundary, so
# H0617 does not fire and the resolve stage surfaces the sketches'
# H0601/H0602/H0603 errors instead.
function Invoke-HumExampleCorpusChecks {
  param([string] $Hum)

  # The two README-designated syntax sketches: expected rejections.
  $Sketches = @('examples/control_flow.hum', 'examples/session_server.hum')

  # Every other example must pass `hum check` in its own boundary.
  $Supported = @(
    'examples/core/add.hum',
    'examples/core/count_completed.hum',
    'examples/core/divide.hum',
    'examples/core/minimal_add.hum',
    'examples/probes/bounded_stdout.hum',
    'examples/probes/capability_root.hum',
    'examples/probes/causal_failures.hum',
    'examples/probes/decoded_newline_probe.hum',
    'examples/probes/element_views.hum',
    'examples/probes/exact_file_read.hum',
    'examples/probes/fallible_app_entry.hum',
    'examples/probes/field_places.hum',
    'examples/probes/field_views.hum',
    'examples/probes/first_word.hum',
    'examples/probes/integrated_local_app.hum',
    'examples/probes/list_builder.hum',
    'examples/probes/opaque_native_path.hum',
    'examples/probes/passed_callable_row.hum',
    'examples/probes/passed_pure_callable.hum',
    'examples/probes/pure_app_entry.hum',
    'examples/probes/runner_replay_clock.hum',
    'examples/probes/task_list_flow.hum',
    'examples/probes/text_split.hum',
    'examples/probes/text_split_args.hum',
    'examples/probes/transaction_once.hum',
    'examples/probes/word_count.hum',
    'examples/probes/writable_field_aliases.hum',
    'examples/reference_surface.hum',
    'examples/task_list.hum',
    'examples/task_list_tests.hum',
    'examples/tools/config_update.hum',
    'examples/tools/wordfreq.hum'
  )

  # 1. Inventory: every examples .hum file is accounted for. An unexpected
  #    file (or a silently dropped one) fails; new failures must not become
  #    silent exceptions.
  $Root = (Get-Location).Path
  $Found = Get-ChildItem -Path 'examples' -Filter '*.hum' -Recurse | ForEach-Object {
    $_.FullName.Substring($Root.Length + 1) -replace '\\', '/'
  } | Sort-Object
  $ExpectedInventory = ($Supported + $Sketches) | Sort-Object
  $InventoryDiff = Compare-Object $Found $ExpectedInventory
  if ($InventoryDiff) {
    throw "ci_profile: examples inventory drifted (unexpected or missing files): $($InventoryDiff | Out-String)"
  }

  # 2. Positive: every supported example passes in its own boundary.
  foreach ($File in $Supported) {
    Invoke-Native "hum check $File" $Hum @('check', $File)
  }

  # 3. Expected rejections: the sketches fail with their actual diagnostic
  #    owners, not just a nonzero exit.
  $SketchExpectations = @(
    # control_flow.hum: three duplicate-name resolver errors.
    @{ Path = 'examples/control_flow.hum'; Codes = @('H0602', 'H0602', 'H0602') },
    # session_server.hum (single-app boundary): four capability-root errors
    # for the unknown capability families; the resolve stage is gated.
    @{ Path = 'examples/session_server.hum'; Codes = @('H0617', 'H0617', 'H0617', 'H0617') }
  )
  foreach ($Sketch in $SketchExpectations) {
    $Result = Read-NativeOutputWithExit "hum check $($Sketch.Path) (expected rejection)" $Hum @('check', $Sketch.Path)
    $global:LASTEXITCODE = 0
    if ($Result.ExitCode -ne 1) {
      throw "ci_profile: $($Sketch.Path) must be rejected with exit 1, got $($Result.ExitCode)"
    }
    $Codes = @([regex]::Matches($Result.Output, 'error\[(H\d{4})\]') | ForEach-Object { $_.Groups[1].Value } | Sort-Object)
    $ExpectedCodes = @($Sketch.Codes | Sort-Object)
    $CodeDiff = Compare-Object $Codes $ExpectedCodes
    if ($CodeDiff) {
      throw "ci_profile: $($Sketch.Path) diagnostic owners drifted: $($CodeDiff | Out-String)"
    }
  }

  # 4. Aggregate directory run: integration coverage only. Directory boundary
  #    means no single-app H0617; the resolve stage surfaces the sketches'
  #    eight errors (six H0602, one H0603, one H0601).
  $Aggregate = Read-NativeOutputWithExit 'hum check examples (expected aggregate rejection)' $Hum @('check', 'examples')
  $global:LASTEXITCODE = 0
  if ($Aggregate.ExitCode -ne 1) {
    throw "ci_profile: hum check examples must be rejected with exit 1, got $($Aggregate.ExitCode)"
  }
  $AggregateCodes = @([regex]::Matches($Aggregate.Output, 'error\[(H\d{4})\]') | ForEach-Object { $_.Groups[1].Value } | Sort-Object)
  $ExpectedAggregateCodes = @('H0601', 'H0602', 'H0602', 'H0602', 'H0602', 'H0602', 'H0602', 'H0603')
  $AggregateDiff = Compare-Object $AggregateCodes $ExpectedAggregateCodes
  if ($AggregateDiff) {
    throw "ci_profile: hum check examples aggregate diagnostic owners drifted: $($AggregateDiff | Out-String)"
  }
}

function Invoke-HumLanguageProgramChecks {
  param([string] $Hum)
  Invoke-HumExampleCorpusChecks $Hum
  foreach ($Route in @('resolve', 'graph')) {
    $Arguments = if ($Route -ceq 'resolve') { @($Route, '--format', 'json', 'examples/probes/word_count.hum') } else { @($Route, 'examples/probes/word_count.hum') }
    $Text = Read-NativeOutput "word-count $Route" $Hum $Arguments
    Assert-Json "word-count $Route" $Text
  }
  $Skeleton = Read-NativeChannelsWithExit 'word-count linked obligations' $Hum @('test-skeletons', 'examples/probes/word_count.hum')
  if ($Skeleton.ExitCode -ne 0 -or $Skeleton.Stdout.Length -ne 0 -or $Skeleton.Stderr -cne "no unlinked test obligations`n") { throw 'ci_profile: word-count coverage declaration drifted (not execution credit)' }
  $Result = Read-NativeChannelsWithExit 'word-count explicit entry' $Hum @('run', 'examples/probes/word_count.hum', '--entry', 'count_hum_literal')
  if ($Result.ExitCode -ne 0 -or $Result.Stderr.Length -ne 0 -or $Result.Stdout.TrimEnd([char[]]@(10,13)) -cne '2') {
    throw 'ci_profile: word-count explicit entry must return 2 with empty stderr'
  }
}

function Invoke-HumCaptureSmoke {
  param([string] $ToolsDir = $PSScriptRoot)
  # The capture group runs the evidence-capture script in profile-smoke mode.
  # -ProfileSmokeOnly is bound as a literal switch on the real script: a
  # [string[]] splat like @('-ProfileSmokeOnly') would bind positionally into
  # the script's $ShellContract ValidateSet and fail on every host.
  # $ToolsDir defaults to this script's directory in production; the policy
  # regression passes it explicitly so the real body can execute in tests.
  Write-Host '==> short capture caller smoke'
  $global:LASTEXITCODE = 0
  & (Join-Path $ToolsDir 'test_fast_evidence_capture.ps1') -ProfileSmokeOnly
  if ($LASTEXITCODE -ne 0) {
    throw "short capture caller smoke failed with exit code $LASTEXITCODE"
  }
}

function Invoke-HumFixedProfile {
  param([string] $Profile, [string] $Cargo)
  if ($Profile -cnotin @('Language','Runtime','Compiler')) { throw 'ci_profile: invalid fixed profile' }
  if (-not [string]::IsNullOrEmpty($env:HUM_EVIDENCE_RECEIPT)) { throw 'ci_profile: normal validation cannot produce a Full receipt' }
  $Groups = @('capture','format','check','tests','clippy','build')
  if ($Profile -ceq 'Compiler') {
    # These shared bodies include Language and Runtime consumers, privacy,
    # compiler mutations, exact selectors, source audits, and the whole corpus.
    $Groups += @('compiler-front','compiler-corpus')
  } else {
    $Groups += 'language-programs'
    if ($Profile -ceq 'Runtime') { $Groups += 'runtime-programs' }
  }
  $Groups += 'hygiene'
  $Omitted = 'complete-capture-pair,infrastructure-mutations,full-ledger,full-receipt'
  if ($Profile -cne 'Compiler') { $Omitted += ',compiler-front,compiler-corpus' }
  Write-Host "profile=$Profile;selected=$($Groups -join ',');omitted=$Omitted;credit=normal-only"
  $Hum = Join-Path $RepoRoot $(if ($env:OS -ceq 'Windows_NT') { 'target/debug/hum.exe' } else { 'target/debug/hum' })
  $CheckAllSource = [IO.File]::ReadAllText((Join-Path $RepoRoot 'tools/check_all.ps1'))
  $ParserSource = [IO.File]::ReadAllText((Join-Path $RepoRoot 'src/parser.rs'))
  foreach ($Group in $Groups) {
    $Clock = [Diagnostics.Stopwatch]::StartNew()
    $Passed = $false
    try {
      switch -CaseSensitive ($Group) {
        'capture' { Invoke-HumCaptureSmoke }
        'language-programs' { Invoke-HumLanguageProgramChecks $Hum }
        'runtime-programs' {
          . Invoke-HumRuntimeProgramChecks $Cargo $Hum
          Invoke-HumUseAfterMoveRuntimeCheck $Hum
          Invoke-HumUseAfterMoveProjectionCheck $Hum
          Assert-SessionASurfaceRules
        }
        'compiler-front' { . Invoke-HumCompilerFrontChecks $Cargo $Hum }
        'compiler-corpus' { . Invoke-HumCompilerCorpusChecks $Cargo $Hum }
        default { Invoke-HumCoreCheck $Group $Cargo }
      }
      $Passed = $true
    } finally {
      $Clock.Stop()
      Write-Host "profile_group=$Group;passed=$Passed;elapsed_ms=$($Clock.ElapsedMilliseconds)"
    }
  }
  Write-Host "Hum $Profile validation passed (not Full acceptance)."
}

function Invoke-HumRuntimeProgramChecks {
  param([string] $Cargo, [string] $Hum)
  Write-Host '==> Work Order 23 Unit A integer-sign CLI and corpus contract'
  foreach ($Case in @(
    [pscustomobject] @{ Value = '-7'; Output = 'negative' },
    [pscustomobject] @{ Value = '-1'; Output = 'negative' },
    [pscustomobject] @{ Value = '0'; Output = 'zero' },
    [pscustomobject] @{ Value = '1'; Output = 'positive' },
    [pscustomobject] @{ Value = '9'; Output = 'positive' }
  )) {
    $Interpreter = Read-NativeChannelsWithExit "Work Order 23 interpreter value $($Case.Value)" $Hum @('run', '--allow', 'stdout.write', 'programs/integer_sign.hum', '--args', $Case.Value)
    $Native = Read-NativeChannelsWithExit "Work Order 23 native value $($Case.Value)" $Hum @('run', '--native', '--allow', 'stdout.write', 'programs/integer_sign.hum', '--args', $Case.Value)
    if ($Interpreter.ExitCode -ne 0 -or $Native.ExitCode -ne 0 -or $Interpreter.Stderr.Length -ne 0 -or $Native.Stderr.Length -ne 0 -or
        $Interpreter.Stdout -cne $Case.Output -or $Native.Stdout -cne $Case.Output -or $Native.Stdout -cne $Interpreter.Stdout) { throw "Work Order 23 interpreter/native parity failed for $($Case.Value)" }
  }
  foreach ($DeniedPolicy in @(
    [pscustomobject] @{ Label = 'default deny'; Prefix = @(); Reason = 'default_empty_grant_set_v0' },
    [pscustomobject] @{ Label = 'explicit deny'; Prefix = @('--deny', 'stdout.write'); Reason = 'exact_deny_overrides_allow_v0' }
  )) {
    foreach ($DeniedArgument in @(
      [pscustomobject] @{ Label = 'valid argument'; Args = @('-7') },
      [pscustomobject] @{ Label = 'missing argument'; Args = @() },
      [pscustomobject] @{ Label = 'extra argument'; Args = @('-7', '9') },
      [pscustomobject] @{ Label = 'malformed integer'; Args = @('invalid') }
    )) {
      $DeniedArgs = @('run', '--native') + @($DeniedPolicy.Prefix) + @('programs/integer_sign.hum', '--args') + @($DeniedArgument.Args)
      $DeniedRun = Read-NativeChannelsWithExit "Work Order 23 $($DeniedPolicy.Label) $($DeniedArgument.Label)" $Hum $DeniedArgs
      $DeniedDisposition = 'OutputError.' + $DeniedPolicy.Reason + ': stdout.write operator consent denied' + [char]10
      $DeniedForbiddenMatches = @(
        @('requires exactly one Int argument', 'not an integer literal', 'artifact=', 'backend-input', 'JIT', 'output=', 'ir_ready=', 'backend_ready=', 'fallback') |
          Where-Object {
            $DeniedRun.Stderr.IndexOf(
              [string]$_,
              [System.StringComparison]::Ordinal
            ) -ge 0
          }
      )
      if ($DeniedRun.ExitCode -ne 1 -or $DeniedRun.Stdout.Length -ne 0 -or $DeniedRun.Stderr -cne $DeniedDisposition -or
          $DeniedForbiddenMatches.Count -ne 0) { throw "Work Order 23 $($DeniedPolicy.Label) must precede $($DeniedArgument.Label) and all backend work" }
    }
  }
  foreach ($AllowedArgument in @(
    [pscustomobject] @{ Label = 'missing argument'; Args = @(); Disposition = 'native integer_sign requires exactly one Int argument; got 0' + [char]10 },
    [pscustomobject] @{ Label = 'extra argument'; Args = @('-7', '9'); Disposition = 'native integer_sign requires exactly one Int argument; got 2' + [char]10 },
    [pscustomobject] @{ Label = 'malformed integer'; Args = @('invalid'); Disposition = '`invalid` is not an integer literal' + [char]10 }
  )) {
    $AllowedRun = Read-NativeChannelsWithExit "Work Order 23 allowed $($AllowedArgument.Label)" $Hum (@('run', '--native', '--allow', 'stdout.write', 'programs/integer_sign.hum', '--args') + @($AllowedArgument.Args))
    if ($AllowedRun.ExitCode -ne 1 -or $AllowedRun.Stdout.Length -ne 0 -or $AllowedRun.Stderr -cne $AllowedArgument.Disposition) { throw "Work Order 23 allowed $($AllowedArgument.Label) lost its argument-owned disposition" }
  }
  foreach ($Rejected in @(
    [pscustomobject] @{ Label = 'default deny'; Args = @('run', '--native', 'programs/integer_sign.hum', '--args', '-7') },
    [pscustomobject] @{ Label = 'explicit deny'; Args = @('run', '--native', '--deny', 'stdout.write', 'programs/integer_sign.hum', '--args', '-7') },
    [pscustomobject] @{ Label = 'invalid Int'; Args = @('run', '--native', '--allow', 'stdout.write', 'programs/integer_sign.hum', '--args', 'invalid') },
    [pscustomobject] @{ Label = 'missing argument'; Args = @('run', '--native', '--allow', 'stdout.write', 'programs/integer_sign.hum', '--args') },
    [pscustomobject] @{ Label = 'extra argument'; Args = @('run', '--native', '--allow', 'stdout.write', 'programs/integer_sign.hum', '--args', '-7', '9') },
    [pscustomobject] @{ Label = 'direct entry'; Args = @('run', '--native', '--entry', 'run_tool', '--allow', 'stdout.write', 'programs/integer_sign.hum', '--args', '-7') },
    [pscustomobject] @{ Label = 'duplicate native'; Args = @('run', '--native', '--native', '--allow', 'stdout.write', 'programs/integer_sign.hum', '--args', '-7') },
    [pscustomobject] @{ Label = 'wrong program'; Args = @('run', '--native', '--allow', 'stdout.write', 'examples/core/minimal_add.hum', '--args', '-7') }
  )) {
    $Result = Read-NativeChannelsWithExit "Work Order 23 $($Rejected.Label)" $Hum $Rejected.Args
    if ($Result.ExitCode -eq 0 -or $Result.Stdout.Length -ne 0 -or $Result.Stderr.Length -eq 0) { throw "Work Order 23 $($Rejected.Label) did not fail closed before output" }
  }
  foreach ($Fixture in @('missing_module_fail', 'duplicate_module_fail', 'late_module_fail', 'missing_app_fail', 'module_path_identity_fail', 'illegal_pre_app_store_fail', 'illegal_pre_app_task_fail', 'illegal_pre_app_test_fail', 'type_after_app_fail', 'semantic_after_app_fail', 'start_not_first_fail', 'helper_before_start_fail')) {
    $Result = Read-NativeChannelsWithExit "Work Order 23 H0634 fixture $Fixture" $Hum @('run', '--native', '--allow', 'stdout.write', "fixtures/programs/integer_sign/$Fixture.hum", '--args', '0')
    if ($Result.ExitCode -eq 0 -or $Result.Stdout.Length -ne 0 -or [regex]::Matches($Result.Stderr, 'H0634').Count -ne 1) { throw "Work Order 23 $Fixture must produce exactly one H0634 before output" }
  }
  $CanonicalProgramPath = (Resolve-Path 'programs/integer_sign.hum').Path
  $CanonicalProgramBytes = [System.IO.File]::ReadAllBytes($CanonicalProgramPath)
  $Wo23Utf8 = New-Object System.Text.UTF8Encoding($false, $true)
  $CanonicalProgramText = $Wo23Utf8.GetString($CanonicalProgramBytes)
  if (-not (Test-Wo22ByteArraysEqual $CanonicalProgramBytes $Wo23Utf8.GetBytes($CanonicalProgramText))) { throw 'Work Order 23 canonical program is not strict UTF-8' }
  $DuplicateApp = Read-NativeChannelsWithExit 'Work Order 23 retained H0615 precedence' $Hum @('run', '--native', '--allow', 'stdout.write', 'fixtures/programs/integer_sign/duplicate_app_fail.hum', '--args', '0')
  if ($DuplicateApp.ExitCode -eq 0 -or $DuplicateApp.Stdout.Length -ne 0 -or [regex]::Matches($DuplicateApp.Stderr, 'H0615').Count -ne 1 -or $DuplicateApp.Stderr.Contains('H0634')) { throw 'Work Order 23 duplicate app must retain H0615 precedence' }
  $LayoutDefectSource = $CanonicalProgramText.Replace('module programs.integer_sign', 'module programs.foreign_identity')
  if ([string]::Equals($LayoutDefectSource, $CanonicalProgramText, [System.StringComparison]::Ordinal)) { throw 'Work Order 23 precedence controls did not initialize the retained layout defect' }
  $DuplicateTask = "`n  task run_tool -> Unit {`n    allocates:`n      callee-defined allocation behavior`n    does:`n      return`n  }"
  $FinalAppBrace = $LayoutDefectSource.LastIndexOf("`n}", [System.StringComparison]::Ordinal)
  if ($FinalAppBrace -lt 0) { throw 'Work Order 23 precedence controls lost the final app boundary' }
  $H0602Source = $LayoutDefectSource.Insert($FinalAppBrace, $DuplicateTask)
  $H0614Source = $LayoutDefectSource.Replace("starts with:`n    run_tool", "starts with:`n    missing_task")
  $H0615Source = $LayoutDefectSource + "`napp another_app {`n  starts with:`n    second`n  task second -> Unit {`n    allocates:`n      callee-defined allocation behavior`n    does:`n      return`n  }`n}`n"
  $CapabilityFixturePath = (Resolve-Path 'fixtures/app_entry/session_z_missing_stdout_source_fail.hum').Path
  $CapabilitySource = $Wo23Utf8.GetString([System.IO.File]::ReadAllBytes($CapabilityFixturePath)).Replace('module fixtures.app_entry.session_z_missing_stdout_source_fail', 'module programs.foreign_identity')
  $CapabilityRepairSource = $CapabilitySource.Replace("    reject output whose task and app omit the source authority budget`n`n", "    reject output whose task and app omit the source authority budget`n`n  uses:`n    stdout.write`n`n").Replace("  task run_tool -> Result Unit, OutputError {`n", "  task run_tool -> Result Unit, OutputError {`n    uses:`n      stdout.write`n`n")
  $MalformedSource = $LayoutDefectSource.Substring(0, $FinalAppBrace + 1)
  $SemanticSource = $LayoutDefectSource.Remove($LayoutDefectSource.IndexOf('return written', [System.StringComparison]::Ordinal), 'return written'.Length).Insert($LayoutDefectSource.IndexOf('return written', [System.StringComparison]::Ordinal), 'return "wrong"')
  foreach ($Precedence in @(
    [pscustomobject] @{ Label = 'H0602 duplicate name'; Code = 'H0602'; Source = $H0602Source; RepairedSource = $LayoutDefectSource },
    [pscustomobject] @{ Label = 'H0614 unknown start'; Code = 'H0614'; Source = $H0614Source; RepairedSource = $LayoutDefectSource },
    [pscustomobject] @{ Label = 'H0615 duplicate app'; Code = 'H0615'; Source = $H0615Source; RepairedSource = $LayoutDefectSource },
    [pscustomobject] @{ Label = 'capability rejection'; Code = 'H0621'; Source = $CapabilitySource; RepairedSource = $CapabilityRepairSource },
    [pscustomobject] @{ Label = 'malformed source'; Code = 'H0004'; Source = $MalformedSource; RepairedSource = $LayoutDefectSource },
    [pscustomobject] @{ Label = 'semantic-stage rejection'; Code = 'H0606'; Source = $SemanticSource; RepairedSource = $LayoutDefectSource }
  )) {
    $Earlier = $null
    $Repaired = $null
    try {
      [System.IO.File]::WriteAllText($CanonicalProgramPath, $Precedence.Source, $Wo23Utf8)
      if (Test-Wo22ByteArraysEqual $CanonicalProgramBytes ([System.IO.File]::ReadAllBytes($CanonicalProgramPath))) { throw "Work Order 23 $($Precedence.Label) did not initialize" }
      $Earlier = Read-NativeChannelsWithExit "Work Order 23 $($Precedence.Label) precedence" $Hum @('run', '--native', '--allow', 'stdout.write', 'programs/integer_sign.hum', '--args', '0')
      [System.IO.File]::WriteAllText($CanonicalProgramPath, $Precedence.RepairedSource, $Wo23Utf8)
      $Repaired = Read-NativeChannelsWithExit "Work Order 23 $($Precedence.Label) repair" $Hum @('run', '--native', '--allow', 'stdout.write', 'programs/integer_sign.hum', '--args', '0')
    } finally {
      [System.IO.File]::WriteAllBytes($CanonicalProgramPath, $CanonicalProgramBytes)
    }
    if (-not (Test-Wo22ByteArraysEqual $CanonicalProgramBytes ([System.IO.File]::ReadAllBytes($CanonicalProgramPath)))) { throw "Work Order 23 $($Precedence.Label) did not restore the canonical program" }
    if ($null -eq $Earlier -or $Earlier.ExitCode -eq 0 -or $Earlier.Stdout.Length -ne 0 -or [regex]::Matches($Earlier.Stderr, [regex]::Escape($Precedence.Code)).Count -ne 1 -or $Earlier.Stderr.Contains('H0634')) { throw "Work Order 23 $($Precedence.Label) did not win before H0634" }
    if ($null -eq $Repaired -or $Repaired.ExitCode -ne 1 -or $Repaired.Stdout.Length -ne 0 -or [regex]::Matches($Repaired.Stderr, 'H0634').Count -ne 1 -or $Repaired.Stderr.Contains($Precedence.Code)) { throw "Work Order 23 $($Precedence.Label) repair did not reveal retained H0634" }
  }
  $UnsupportedFixturePath = (Resolve-Path 'fixtures/programs/integer_sign/unsupported_shape_fail.hum').Path
  $UnsupportedFixtureBytes = [System.IO.File]::ReadAllBytes($UnsupportedFixturePath)
  if (Test-Wo22ByteArraysEqual $CanonicalProgramBytes $UnsupportedFixtureBytes) { throw 'Work Order 23 unsupported shape fixture must differ from the canonical program' }
  $UnsupportedShape = $null
  try {
    [System.IO.File]::WriteAllBytes($CanonicalProgramPath, $UnsupportedFixtureBytes)
    if (-not (Test-Wo22ByteArraysEqual $UnsupportedFixtureBytes ([System.IO.File]::ReadAllBytes($CanonicalProgramPath)))) { throw 'Work Order 23 unsupported shape projection was not byte-exact' }
    $UnsupportedShape = Read-NativeChannelsWithExit 'Work Order 23 layout-valid unsupported shape' $Hum @('run', '--native', '--allow', 'stdout.write', 'programs/integer_sign.hum', '--args', '0')
  } finally {
    [System.IO.File]::WriteAllBytes($CanonicalProgramPath, $CanonicalProgramBytes)
  }
  if (-not (Test-Wo22ByteArraysEqual $CanonicalProgramBytes ([System.IO.File]::ReadAllBytes($CanonicalProgramPath)))) { throw 'Work Order 23 unsupported shape evidence did not restore the canonical program bytes' }
  if (-not (Test-Wo22ByteArraysEqual $UnsupportedFixtureBytes ([System.IO.File]::ReadAllBytes($UnsupportedFixturePath)))) { throw 'Work Order 23 unsupported shape evidence changed the permanent fixture' }
  $UnsupportedDisposition = [string]::Join([char]10, @(
    "programs/integer_sign.hum:8:3: error[H0635]: native execution does not support the program's authenticated typed feature"
    '  help: Use one currently supported typed native feature; native rejection never falls back to the interpreter.'
    '  related: canonical native app at programs/integer_sign.hum:3:1'
  )) + [char]10
  $UnsupportedLegacyDisposition = 'native integer_sign backend-input admission failed' + [char]10
  function Assert-Wo23UnsupportedShapeEvidence($Result, [string]$ExpectedDisposition) {
    if ($null -eq $Result) { throw 'Work Order 23 unsupported shape result was null' }
    if ($Result.ExitCode -ne 1) { throw 'Work Order 23 unsupported shape exit was not exactly 1' }
    if ($Result.Stdout.Length -ne 0) { throw 'Work Order 23 unsupported shape stdout was not exactly empty' }
    if ($Result.Stderr -cne $ExpectedDisposition) { throw 'Work Order 23 unsupported shape stderr was not the exact H0635 disposition' }
    $EvidenceText = $Result.Stdout + $Result.Stderr
    $H0635Count = [regex]::Matches($Result.Stderr, [regex]::Escape('H0635')).Count
    $LegacyDispositionCount = [regex]::Matches($EvidenceText, [regex]::Escape($UnsupportedLegacyDisposition)).Count
    $H0634Count = [regex]::Matches($EvidenceText, [regex]::Escape('H0634')).Count
    $ArtifactEvidenceCount = [regex]::Matches($EvidenceText, [regex]::Escape('artifact=')).Count
    $CapabilitySuccessEvidenceCount = [regex]::Matches($EvidenceText, [regex]::Escape('capability issuance')).Count
    $JitEvidenceCount = [regex]::Matches($EvidenceText, [regex]::Escape('JIT execution')).Count
    $OutputEvidenceCount = [regex]::Matches($EvidenceText, [regex]::Escape('output=')).Count
    $FallbackEvidenceCount = [regex]::Matches($EvidenceText, [regex]::Escape('fallback')).Count
    $IrReadyEvidenceCount = [regex]::Matches($EvidenceText, [regex]::Escape('ir_ready=')).Count
    $BackendReadyEvidenceCount = [regex]::Matches($EvidenceText, [regex]::Escape('backend_ready=')).Count
    if ($H0635Count -ne 1) { throw 'Work Order 23 unsupported shape H0635 count was not exactly 1' }
    if ($LegacyDispositionCount -ne 0) { throw 'Work Order 23 unsupported shape retained legacy backend-input disposition evidence' }
    if ($H0634Count -ne 0) { throw 'Work Order 23 unsupported shape retained H0634 evidence' }
    if ($ArtifactEvidenceCount -ne 0) { throw 'Work Order 23 unsupported shape produced artifact evidence' }
    if ($CapabilitySuccessEvidenceCount -ne 0) { throw 'Work Order 23 unsupported shape produced capability-success evidence' }
    if ($JitEvidenceCount -ne 0) { throw 'Work Order 23 unsupported shape produced JIT evidence' }
    if ($OutputEvidenceCount -ne 0) { throw 'Work Order 23 unsupported shape produced interpreter or native output evidence' }
    if ($FallbackEvidenceCount -ne 0) { throw 'Work Order 23 unsupported shape produced fallback evidence' }
    if ($IrReadyEvidenceCount -ne 0) { throw 'Work Order 23 unsupported shape produced ir_ready evidence' }
    if ($BackendReadyEvidenceCount -ne 0) { throw 'Work Order 23 unsupported shape produced backend_ready evidence' }
  }
  Assert-Wo23UnsupportedShapeEvidence $UnsupportedShape $UnsupportedDisposition
  $UnsupportedFailureInitialized = $false
  $UnsupportedFailureObserved = $false
  try {
    [System.IO.File]::WriteAllBytes($CanonicalProgramPath, $UnsupportedFixtureBytes)
    $UnsupportedFailureInitialized = -not (Test-Wo22ByteArraysEqual $CanonicalProgramBytes ([System.IO.File]::ReadAllBytes($CanonicalProgramPath)))
    $UnsupportedFailureShape = Read-NativeChannelsWithExit 'Work Order 23 unsupported shape initialized assertion-failure control' $Hum @('run', '--native', '--allow', 'stdout.write', 'programs/integer_sign.hum', '--args', '0')
    Assert-Wo23UnsupportedShapeEvidence $UnsupportedFailureShape ($UnsupportedDisposition + 'corrupt')
  } catch {
    if ($_.Exception.Message -cne 'Work Order 23 unsupported shape stderr was not the exact H0635 disposition') { throw }
    $UnsupportedFailureObserved = $true
  } finally {
    [System.IO.File]::WriteAllBytes($CanonicalProgramPath, $CanonicalProgramBytes)
  }
  if (-not $UnsupportedFailureInitialized -or -not $UnsupportedFailureObserved -or
      -not (Test-Wo22ByteArraysEqual $CanonicalProgramBytes ([System.IO.File]::ReadAllBytes($CanonicalProgramPath))) -or
      -not (Test-Wo22ByteArraysEqual $UnsupportedFixtureBytes ([System.IO.File]::ReadAllBytes($UnsupportedFixturePath)))) { throw 'Work Order 23 initialized unsupported-shape failure control did not restore exact bytes' }
  $CapabilitiesV1 = (Read-NativeChannelsWithExit 'Work Order 23 capability projection' $Hum @('capabilities', '--format', 'json'))
  if ($CapabilitiesV1.ExitCode -ne 0 -or $CapabilitiesV1.Stderr.Length -ne 0) { throw 'Work Order 23 capability projection failed' }
  $CapabilitiesV1Json = $CapabilitiesV1.Stdout | ConvertFrom-Json
  $NativeCommands = @($CapabilitiesV1Json.commands | Where-Object { $_.name -ceq 'run_native_integer_sign' })
  if ($NativeCommands.Count -ne 1 -or $NativeCommands[0].schema -cne 'hum.backend_input.v1' -or $NativeCommands[0].status -cne 'current-narrow') { throw 'Work Order 23 native command capability drifted' }
  Write-Host '==> Work Order 24 constant-Text native program contract'
  $Wo24ProgramPath = (Resolve-Path 'programs/hello_world.hum').Path
  $Wo24GoldenPath = (Resolve-Path 'fixtures/backend_input/hello_world.backend_input.v2.json').Path
  $Wo24ProgramBytes = [System.IO.File]::ReadAllBytes($Wo24ProgramPath)
  $Wo24GoldenBytes = [System.IO.File]::ReadAllBytes($Wo24GoldenPath)
  $Wo24Utf8 = New-Object System.Text.UTF8Encoding($false, $true)
  $Wo24ProgramText = $Wo24Utf8.GetString($Wo24ProgramBytes)
  $Wo24GoldenText = $Wo24Utf8.GetString($Wo24GoldenBytes)
  if ($Wo24GoldenBytes[-1] -ne 10 -or @($Wo24GoldenBytes | Where-Object { $_ -eq 13 }).Count -ne 0) { throw 'Work Order 24 golden must be LF-only with final LF' }
  $Wo24Interpreter = Read-NativeChannelsWithExit 'Work Order 24 interpreter oracle' $Hum @('run', '--allow', 'stdout.write', 'programs/hello_world.hum')
  $Wo24Native = Read-NativeChannelsWithExit 'Work Order 24 native output' $Hum @('run', '--native', '--allow', 'stdout.write', 'programs/hello_world.hum')
  if ($Wo24Interpreter.ExitCode -ne 0 -or $Wo24Native.ExitCode -ne 0 -or $Wo24Interpreter.Stderr.Length -ne 0 -or $Wo24Native.Stderr.Length -ne 0 -or
      $Wo24Interpreter.Stdout -cne 'Hello, world!' -or $Wo24Native.Stdout -cne $Wo24Interpreter.Stdout -or $Wo24Native.Stdout.Length -ne 13) { throw 'Work Order 24 exact interpreter/native parity failed' }
  $Wo24Artifact = Read-NativeChannelsWithExit 'Work Order 24 canonical v2 artifact' $Hum @('backend-input', 'programs/hello_world.hum')
  if ($Wo24Artifact.ExitCode -ne 0 -or $Wo24Artifact.Stderr.Length -ne 0 -or $Wo24Artifact.Stdout -cne $Wo24GoldenText) { throw 'Work Order 24 canonical v2 bytes drifted' }
  $Wo24MutationText = $Wo24ProgramText.Replace('Hello, world!', 'Source mutation wins')
  if ([string]::Equals($Wo24MutationText, $Wo24ProgramText, [System.StringComparison]::Ordinal)) { throw 'Work Order 24 source mutation did not initialize' }
  try {
    [System.IO.File]::WriteAllText($Wo24ProgramPath, $Wo24MutationText, $Wo24Utf8)
    $Wo24MutatedArtifact = Read-NativeChannelsWithExit 'Work Order 24 mutated v2 artifact' $Hum @('backend-input', 'programs/hello_world.hum')
    $Wo24MutatedInterpreter = Read-NativeChannelsWithExit 'Work Order 24 mutated interpreter' $Hum @('run', '--allow', 'stdout.write', 'programs/hello_world.hum')
    $Wo24MutatedNative = Read-NativeChannelsWithExit 'Work Order 24 mutated native' $Hum @('run', '--native', '--allow', 'stdout.write', 'programs/hello_world.hum')
  } finally {
    [System.IO.File]::WriteAllBytes($Wo24ProgramPath, $Wo24ProgramBytes)
  }
  if (-not (Test-Wo22ByteArraysEqual $Wo24ProgramBytes ([System.IO.File]::ReadAllBytes($Wo24ProgramPath))) -or
      $Wo24MutatedArtifact.ExitCode -ne 0 -or $Wo24MutatedArtifact.Stdout -ceq $Wo24GoldenText -or
      $Wo24MutatedInterpreter.Stdout -cne 'Source mutation wins' -or $Wo24MutatedNative.Stdout -cne $Wo24MutatedInterpreter.Stdout -or
      $Wo24MutatedInterpreter.Stderr.Length -ne 0 -or $Wo24MutatedNative.Stderr.Length -ne 0) { throw 'Work Order 24 source-derived mutation/parity evidence failed' }
  foreach ($Denied in @(
    @('run', '--native', 'programs/hello_world.hum'),
    @('run', '--native', '--allow', 'stdout.write', '--deny', 'stdout.write', 'programs/hello_world.hum')
  )) {
    $Wo24Denied = Read-NativeChannelsWithExit 'Work Order 24 deny-first native refusal' $Hum $Denied
    if ($Wo24Denied.ExitCode -ne 1 -or $Wo24Denied.Stdout.Length -ne 0 -or -not $Wo24Denied.Stderr.Contains('operator consent denied') -or $Wo24Denied.Stderr.Contains('fallback')) { throw 'Work Order 24 consent denial did not stop before output/fallback' }
  }
  $Wo24FixtureProjectionPath = Join-Path (Resolve-Path 'programs').Path 'foreign.hum'
  if (Test-Path -LiteralPath $Wo24FixtureProjectionPath) { throw 'Work Order 24 H0635 fixture projection path must start absent' }
  try {
    foreach ($Wo24Fixture in @('unsupported_helper_call_fail', 'unsupported_nonliteral_output_fail', 'unsupported_two_writes_fail')) {
      $Wo24FixturePath = (Resolve-Path "fixtures/programs/hello_world/$Wo24Fixture.hum").Path
      $Wo24FixtureBytes = [System.IO.File]::ReadAllBytes($Wo24FixturePath)
      [System.IO.File]::WriteAllBytes($Wo24FixtureProjectionPath, $Wo24FixtureBytes)
      if (-not (Test-Wo22ByteArraysEqual $Wo24FixtureBytes ([System.IO.File]::ReadAllBytes($Wo24FixtureProjectionPath)))) { throw "Work Order 24 $Wo24Fixture projection was not byte-exact" }
      $Wo24Rejected = Read-NativeChannelsWithExit "Work Order 24 H0635 $Wo24Fixture" $Hum @('run', '--native', '--allow', 'stdout.write', 'programs/foreign.hum')
      if ($Wo24Rejected.ExitCode -ne 1 -or $Wo24Rejected.Stdout.Length -ne 0 -or [regex]::Matches($Wo24Rejected.Stderr, 'H0635').Count -ne 1 -or
          $Wo24Rejected.Stderr.Contains('H0634') -or $Wo24Rejected.Stderr.Contains('backend_ready=1')) { throw "Work Order 24 $Wo24Fixture lost H0635 ownership" }
      if (-not (Test-Wo22ByteArraysEqual $Wo24FixtureBytes ([System.IO.File]::ReadAllBytes($Wo24FixturePath)))) { throw "Work Order 24 $Wo24Fixture permanent bytes changed" }
    }
  } finally {
    Remove-Item -LiteralPath $Wo24FixtureProjectionPath -Force -ErrorAction SilentlyContinue
  }
  if (Test-Path -LiteralPath $Wo24FixtureProjectionPath) { throw 'Work Order 24 H0635 fixture projection artifact survived' }
  $Wo24Commands = @($CapabilitiesV1Json.commands | Where-Object { $_.name -ceq 'run_native_constant_text' })
  if ($Wo24Commands.Count -ne 1 -or $Wo24Commands[0].schema -cne 'hum.backend_input.v2' -or $Wo24Commands[0].status -cne 'current-narrow') { throw 'Work Order 24 native command capability drifted' }
  Write-Host '==> Work Order 20 Unit A canonical backend-input production surface'
  $Wo20SourcePath = 'examples/core/minimal_add.hum'
  $Wo20GoldenPath = 'fixtures/backend_input/minimal_add.backend_input.v0.json'
  $Wo20SourceBytes = [System.IO.File]::ReadAllBytes((Resolve-Path $Wo20SourcePath))
  $Wo20GoldenBytes = [System.IO.File]::ReadAllBytes((Resolve-Path $Wo20GoldenPath))
  function Get-Wo20Sha256Hex([byte[]] $Bytes) {
    $Hasher = [System.Security.Cryptography.SHA256]::Create()
    try { $Hash = $Hasher.ComputeHash($Bytes) } finally { $Hasher.Dispose() }
    return (($Hash | ForEach-Object { $_.ToString('x2') }) -join '')
  }
  if ((Get-Wo20Sha256Hex $Wo20SourceBytes) -cne 'aeae6ae9de975eee9873c3d9ece891e66bd7d6881b5035c24b1a11f3902a52b6') { throw 'Work Order 20 source revision SHA-256 drifted' }
  if ($Wo20GoldenBytes.Length -ne 8715 -or $Wo20GoldenBytes[-1] -ne 10 -or @($Wo20GoldenBytes | Where-Object { $_ -eq 13 }).Count -ne 0) { throw 'Work Order 20 golden framing must be 8715 bytes, LF-only, and end in one LF' }
  $Wo20GoldenText = [System.Text.Encoding]::UTF8.GetString($Wo20GoldenBytes)
  $Wo20PayloadMarker = ',"payload":'
  $Wo20PayloadStart = $Wo20GoldenText.IndexOf($Wo20PayloadMarker, [System.StringComparison]::Ordinal) + $Wo20PayloadMarker.Length
  $Wo20PayloadEnd = $Wo20GoldenBytes.Length - 2
  if ($Wo20PayloadStart -ne 131 -or $Wo20PayloadEnd -ne 8713 -or ($Wo20PayloadEnd - $Wo20PayloadStart) -ne 8582) { throw 'Work Order 20 golden payload range drifted' }
  $Wo20PayloadBytes = New-Object byte[] ($Wo20PayloadEnd - $Wo20PayloadStart)
  [Array]::Copy($Wo20GoldenBytes, $Wo20PayloadStart, $Wo20PayloadBytes, 0, $Wo20PayloadBytes.Length)
  $Wo20PayloadHash = Get-Wo20Sha256Hex $Wo20PayloadBytes
  if ($Wo20PayloadHash -cne 'a37707c23cc20a1720e45de901624e3101183a77ec1b5eb4ed55095b5097b82f' -or -not $Wo20GoldenText.StartsWith('{"schema":"hum.backend_input.v0","artifact_id":"sha256:' + $Wo20PayloadHash + '","payload":')) { throw 'Work Order 20 payload SHA-256 or envelope ID drifted' }
  $Wo20Cli = Read-NativeChannelsWithExit 'Work Order 20 raw backend-input stdout' $Hum @('backend-input', $Wo20SourcePath)
  if ($Wo20Cli.ExitCode -ne 0 -or $Wo20Cli.Stderr.Length -ne 0 -or $Wo20Cli.Stdout -cne $Wo20GoldenText) { throw 'Work Order 20 backend-input stdout must equal the exact golden bytes' }
  foreach ($Wo20Rejected in @(
    @{ Name = 'zero input'; Args = @(); Exit = 2 },
    @{ Name = 'multiple inputs'; Args = @('backend-input', $Wo20SourcePath, $Wo20SourcePath); Exit = 2 },
    @{ Name = 'directory input'; Args = @('backend-input', 'examples/core'); Exit = 2 },
    @{ Name = 'format option'; Args = @('backend-input', '--format', 'json', $Wo20SourcePath); Exit = 2 },
    @{ Name = 'timings option'; Args = @('backend-input', '--timings', $Wo20SourcePath); Exit = 2 },
    @{ Name = 'valid non-target'; Args = @('backend-input', 'examples/core/add.hum'); Exit = 1 }
  )) {
    $Wo20Args = if ($Wo20Rejected.Args.Count -eq 0) { @('backend-input') } else { $Wo20Rejected.Args }
    $Wo20Result = Read-NativeChannelsWithExit "Work Order 20 $($Wo20Rejected.Name)" $Hum $Wo20Args
    if ($Wo20Result.ExitCode -ne $Wo20Rejected.Exit -or $Wo20Result.Stdout.Length -ne 0 -or $Wo20Result.Stderr.Length -eq 0) { throw "Work Order 20 $($Wo20Rejected.Name) exit/channel contract drifted" }
  }
  $Wo20CapabilitiesHuman = Read-NativeChannelsWithExit 'Work Order 20 capabilities human parity' $Hum @('capabilities')
  $Wo20CapabilitiesJson = Read-NativeChannelsWithExit 'Work Order 20 capabilities JSON parity' $Hum @('capabilities', '--format', 'json')
  if ($Wo20CapabilitiesHuman.ExitCode -ne 0 -or $Wo20CapabilitiesJson.ExitCode -ne 0 -or $Wo20CapabilitiesHuman.Stderr.Length -ne 0 -or $Wo20CapabilitiesJson.Stderr.Length -ne 0) { throw 'Work Order 20 capabilities routes failed' }
  Assert-Json 'Work Order 20 capabilities JSON' $Wo20CapabilitiesJson.Stdout
  $Wo20Capabilities = $Wo20CapabilitiesJson.Stdout | ConvertFrom-Json
  $Wo20SchemaNames = @($Wo20Capabilities.schemas.PSObject.Properties.Name)
  $Wo20IrReadinessSchemaIndex = [Array]::IndexOf($Wo20SchemaNames, 'ir_readiness')
  if ($Wo20IrReadinessSchemaIndex -lt 0 -or $Wo20SchemaNames[$Wo20IrReadinessSchemaIndex + 1] -cne 'backend_input' -or $Wo20Capabilities.schemas.backend_input -cne 'hum.backend_input.v0') { throw 'Work Order 20 backend_input schema registration order drifted' }
  $Wo20CommandNames = @($Wo20Capabilities.commands | ForEach-Object { $_.name })
  $Wo20IrReadinessCommandIndex = [Array]::IndexOf($Wo20CommandNames, 'ir_readiness_json')
  if ($Wo20IrReadinessCommandIndex -lt 0 -or $Wo20CommandNames[$Wo20IrReadinessCommandIndex + 1] -cne 'backend_input') { throw 'Work Order 20 backend_input command registration order drifted' }
  $Wo20BackendCommand = @($Wo20Capabilities.commands | Where-Object { $_.name -ceq 'backend_input' })
  if ($Wo20BackendCommand.Count -ne 1 -or $Wo20BackendCommand[0].command -cne 'hum backend-input <file>' -or $Wo20BackendCommand[0].schema -cne 'hum.backend_input.v0' -or $Wo20BackendCommand[0].status -cne 'adapter-ready') { throw 'Work Order 20 backend_input command registration drifted' }
  $Wo22IrVerifyCommand = @($Wo20Capabilities.commands | Where-Object { $_.name -ceq 'ir_verify' })
  if ($Wo22IrVerifyCommand.Count -ne 1 -or $Wo22IrVerifyCommand[0].command -cne 'hum ir-verify [--format human|json] <backend-input-file>' -or $Wo22IrVerifyCommand[0].schema -cne 'hum.ir_verify.v0') { throw 'Work Order 22 ir-verify command registration drifted' }
  $Wo22VerifyHuman = Read-NativeChannelsWithExit 'Work Order 22 accepted ir-verify human report' $Hum @('ir-verify', $Wo20GoldenPath)
  $Wo22VerifyJson = Read-NativeChannelsWithExit 'Work Order 22 accepted ir-verify JSON report' $Hum @('ir-verify', '--format', 'json', $Wo20GoldenPath)
  if ($Wo22VerifyHuman.ExitCode -ne 0 -or $Wo22VerifyJson.ExitCode -ne 0 -or $Wo22VerifyHuman.Stderr.Length -ne 0 -or $Wo22VerifyJson.Stderr.Length -ne 0) { throw 'Work Order 22 accepted ir-verify channel contract drifted' }
  Assert-Json 'Work Order 22 ir-verify JSON' $Wo22VerifyJson.Stdout
  $Wo22Verify = $Wo22VerifyJson.Stdout | ConvertFrom-Json
  if ($Wo22Verify.schema -cne 'hum.ir_verify.v0' -or $Wo22Verify.status -cne 'accepted_canonical_backend_input_v0' -or $Wo22Verify.artifact_id -cne ('sha256:' + $Wo20PayloadHash)) { throw 'Work Order 22 accepted ir-verify identity drifted' }
  $Wo22ProbeRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("hum-ir-verify-" + [Guid]::NewGuid().ToString('N'))
  $Wo22EarlyPath = Join-Path $Wo22ProbeRoot 'early.json'
  $Wo22LatePath = Join-Path $Wo22ProbeRoot 'late.json'
  try {
    [System.IO.Directory]::CreateDirectory($Wo22ProbeRoot) | Out-Null
    [System.IO.File]::WriteAllBytes($Wo22EarlyPath, [byte[]]@())
    $Wo22LateText = $Wo20GoldenText.Replace('"profile":"normal"', '"profile":"strict"')
    $Wo22LateBytes = [System.Text.Encoding]::UTF8.GetBytes($Wo22LateText)
    $Wo22LatePayload = New-Object byte[] ($Wo22LateBytes.Length - $Wo20PayloadStart - 2)
    [Array]::Copy($Wo22LateBytes, $Wo20PayloadStart, $Wo22LatePayload, 0, $Wo22LatePayload.Length)
    $Wo22LateHash = Get-Wo20Sha256Hex $Wo22LatePayload
    $Wo22LateText = $Wo22LateText.Replace('"artifact_id":"sha256:' + $Wo20PayloadHash + '"', '"artifact_id":"sha256:' + $Wo22LateHash + '"')
    $Wo22Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Wo22LatePath, $Wo22LateText, $Wo22Utf8NoBom)
    foreach ($Wo22RejectedProbe in @(
      @{ Name = 'early'; Path = $Wo22EarlyPath; Row = 'A-R01'; Code = 'invalid_framing_v0'; Tasks = $null; Passes = $null },
      @{ Name = 'late'; Path = $Wo22LatePath; Row = 'A-R07'; Code = 'profile_or_checked_empty_mismatch_v0'; Tasks = 1; Passes = 14 }
    )) {
      $Wo22RejectedHuman = Read-NativeChannelsWithExit "Work Order 22 $($Wo22RejectedProbe.Name) rejected human report" $Hum @('ir-verify', $Wo22RejectedProbe.Path)
      $Wo22RejectedJson = Read-NativeChannelsWithExit "Work Order 22 $($Wo22RejectedProbe.Name) rejected JSON report" $Hum @('ir-verify', '--format=json', $Wo22RejectedProbe.Path)
      if ($Wo22RejectedHuman.ExitCode -ne 1 -or $Wo22RejectedJson.ExitCode -ne 1 -or $Wo22RejectedHuman.Stderr.Length -ne 0 -or $Wo22RejectedJson.Stderr.Length -ne 0) { throw "Work Order 22 $($Wo22RejectedProbe.Name) rejection channel contract drifted" }
      Assert-Json "Work Order 22 $($Wo22RejectedProbe.Name) rejected JSON" $Wo22RejectedJson.Stdout
      $Wo22RejectedReport = $Wo22RejectedJson.Stdout | ConvertFrom-Json
      if ($Wo22RejectedReport.rejected_check -cne $Wo22RejectedProbe.Row -or $Wo22RejectedReport.findings[0].code -cne $Wo22RejectedProbe.Code -or $Wo22RejectedReport.task_count -ne $Wo22RejectedProbe.Tasks -or $Wo22RejectedReport.ordered_pass_count -ne $Wo22RejectedProbe.Passes) { throw "Work Order 22 $($Wo22RejectedProbe.Name) rejected report facts drifted" }
      $Wo22TaskText = if ($null -eq $Wo22RejectedProbe.Tasks) { 'null' } else { [string]$Wo22RejectedProbe.Tasks }
      if (-not $Wo22RejectedHuman.Stdout.Contains("task_count: $Wo22TaskText")) { throw "Work Order 22 $($Wo22RejectedProbe.Name) human/JSON fact parity drifted" }
    }
  } finally {
    if (Test-Path -LiteralPath $Wo22ProbeRoot) { Remove-Item -LiteralPath $Wo22ProbeRoot -Recurse -Force }
  }
  foreach ($Wo22Invocation in @(
    @('ir-verify'),
    @('ir-verify', $Wo20GoldenPath, $Wo20GoldenPath),
    @('ir-verify', 'examples/core'),
    @('ir-verify', '--format=xml', $Wo20GoldenPath),
    @('ir-verify', '--timings', $Wo20GoldenPath),
    @('ir-verify', 'missing-work-order-22-artifact.json')
  )) {
    $Wo22InvocationResult = Read-NativeChannelsWithExit 'Work Order 22 ir-verify invocation rejection' $Hum $Wo22Invocation
    if ($Wo22InvocationResult.ExitCode -ne 2 -or $Wo22InvocationResult.Stdout.Length -ne 0 -or $Wo22InvocationResult.Stderr.Length -eq 0) { throw 'Work Order 22 ir-verify invocation contract drifted' }
  }
  $Wo22SchemaDoc = Get-Content -Raw 'docs/HUM_IR_VERIFY_SCHEMA.md'
  $Wo22SchemaRegexOptions = [System.Text.RegularExpressions.RegexOptions]::CultureInvariant
  if (-not [regex]::IsMatch($Wo22SchemaDoc, '(?<![\p{L}\p{N}_-])rendered\s+as\s+the\s+literal\s+`null`\s+in\s+both\s+human\s+and\s+JSON\s+output(?![\p{L}\p{N}_-])', $Wo22SchemaRegexOptions) -or -not [regex]::IsMatch($Wo22SchemaDoc, '(?<![\p{L}\p{N}_-])verifier-owned\s+private\s+request(?![\p{L}\p{N}_-])', $Wo22SchemaRegexOptions)) { throw 'Work Order 22 truthful rejection/authority documentation drifted' }
  $Wo20CapabilityDoc = Get-Content -Raw 'docs/CAPABILITIES_SCHEMA.md'
  $Wo20LanguageDoc = Get-Content -Raw 'docs/LANGUAGE_REFERENCE.md'
  $Wo20Readme = Get-Content -Raw 'README.md'
  if ([regex]::Matches($Wo20CapabilityDoc, '(?m)^- `backend_input`: `hum\.backend_input\.v0`$').Count -ne 1 -or [regex]::Matches($Wo20CapabilityDoc, '(?m)^- `hum backend-input <file>`$').Count -ne 1) { throw 'Work Order 20 capability catalog producer entries drifted' }
  if ([regex]::Matches($Wo20LanguageDoc, '(?m)^hum backend-input <file>$').Count -ne 1 -or [regex]::Matches($Wo20LanguageDoc, '(?m)^cargo run -- backend-input examples/core/minimal_add\.hum$').Count -ne 1) { throw 'Work Order 20 language-reference command/bootstrap parity drifted' }
  if ([regex]::Matches($Wo20Readme, '(?m)^cargo run -- backend-input examples/core/minimal_add\.hum$').Count -ne 1 -or -not $Wo20Readme.Contains('docs/HUM_BACKEND_INPUT_SCHEMA.md')) { throw 'Work Order 20 README producer parity drifted' }
}

function Invoke-HumCompilerPrivacyChecks {
  param([string] $Cargo)
  Write-Host '==> Replacement F4 compiler-enforced validated body construction proof'
  Invoke-Native 'Replacement F4 normal compiler check before construction proof' $Cargo @('check', '--all-targets')
  $F4PriorRustFlags = $env:RUSTFLAGS
  try {
    $env:RUSTFLAGS = ''
    $F4CompileFailure = Read-NativeOutputWithExit 'Replacement F4 forbidden construction compiler proof' $Cargo @('rustc', '--profile', 'check', '--bin', 'hum', '--', '--cfg', 'hum_compile_fail_validated_body_grammar_construction')
  } finally {
    if ($null -eq $F4PriorRustFlags) {
      Remove-Item Env:RUSTFLAGS -ErrorAction SilentlyContinue
    } else {
      $env:RUSTFLAGS = $F4PriorRustFlags
    }
  }
  if ($F4CompileFailure.ExitCode -ne 101) { throw "Replacement F4 forbidden construction compiler proof must exit 101, found $($F4CompileFailure.ExitCode)" }
  foreach ($F4CompileFunction in @(
    'body_grammar_report_foreign_literal_must_not_compile',
    'canonical_body_grammar_report_foreign_literal_must_not_compile',
    'canonical_body_statement_foreign_literal_must_not_compile',
    'validated_body_grammar_permit_from_raw_section_must_not_compile'
  )) {
    if (-not $F4CompileFailure.Output.Contains($F4CompileFunction)) { throw "Replacement F4 forbidden construction compiler proof did not identify $F4CompileFunction" }
  }
  foreach ($F4PrivateType in @('BodyGrammarReport', 'CanonicalBodyGrammarReport', 'CanonicalBodyStatement')) {
    if (-not $F4CompileFailure.Output.Contains("cannot construct ``$F4PrivateType`` with struct literal syntax due to private fields")) { throw "Replacement F4 compiler proof did not reject foreign $F4PrivateType construction through Rust privacy" }
  }
  if (-not $F4CompileFailure.Output.Contains('error[E0308]') -or -not $F4CompileFailure.Output.Contains("expected ``ValidatedCoreSection<'_>``") -or -not $F4CompileFailure.Output.Contains("found ``&Section``")) { throw 'Replacement F4 compiler proof did not reject raw Section substitution for the validated capability' }
  if ([regex]::IsMatch($F4CompileFailure.Output, 'error\[E(?:0412|0422|0432|0433)\]|unexpected `cfg`|unresolved import|cannot find (?:type|struct|module)|expected item, found')) { throw 'Replacement F4 forbidden construction proof failed for an unrelated symbol, cfg, import, or syntax reason' }
  if (-not [string]::Equals($env:RUSTFLAGS, $F4PriorRustFlags, [System.StringComparison]::Ordinal)) { throw 'Replacement F4 compiler proof did not restore RUSTFLAGS' }
  Invoke-Native 'Replacement F4 normal compiler check after construction proof' $Cargo @('check', '--all-targets')

  Write-Host '==> Work Order 17 lifetime-bound verified canonical type proof'
  Invoke-Native 'Work Order 17 normal compiler check before lifetime proof' $Cargo @('check', '--all-targets')
  $Wo17PriorRustFlags = $env:RUSTFLAGS
  try {
    $env:RUSTFLAGS = ''
    $Wo17CompileFailure = Read-NativeOutputWithExit 'Work Order 17 forbidden verified-type escape proof' $Cargo @('rustc', '--profile', 'check', '--bin', 'hum', '--', '--cfg', 'hum_compile_fail_verified_canonical_minimal_add_type_escape')
  } finally {
    if ($null -eq $Wo17PriorRustFlags) { Remove-Item Env:RUSTFLAGS -ErrorAction SilentlyContinue } else { $env:RUSTFLAGS = $Wo17PriorRustFlags }
  }
  if ($Wo17CompileFailure.ExitCode -ne 101) { throw "Work Order 17 lifetime proof must exit 101, found $($Wo17CompileFailure.ExitCode)" }
  foreach ($Wo17CompileFunction in @(
    'verified_canonical_minimal_add_access_cannot_outlive_verify_artifact',
    'verified_canonical_minimal_add_result_cannot_be_collected',
    'verified_canonical_minimal_add_result_cannot_become_static',
    'core_verify_full_type_report_access_cannot_escape',
    'core_verify_diagnostic_occurrence_access_cannot_escape'
  )) {
    if (-not $Wo17CompileFailure.Output.Contains($Wo17CompileFunction)) { throw "Work Order 17 lifetime proof did not identify $Wo17CompileFunction" }
  }
  if (-not [regex]::IsMatch($Wo17CompileFailure.Output, 'lifetime may not live long enough|error\[E05(?:15|21)\]')) { throw 'Work Order 17 lifetime proof did not fail for a borrow-check lifetime reason' }
  if ([regex]::IsMatch($Wo17CompileFailure.Output, 'error\[E(?:0412|0422|0432|0433|0603)\]|unexpected `cfg`|unresolved import|cannot find (?:type|struct|module)|private (?:struct|field|function)')) { throw 'Work Order 17 lifetime proof failed for an unrelated privacy, symbol, cfg, or import reason' }
  if (-not [string]::Equals($env:RUSTFLAGS, $Wo17PriorRustFlags, [System.StringComparison]::Ordinal)) { throw 'Work Order 17 lifetime proof did not restore RUSTFLAGS' }
  Invoke-Native 'Work Order 17 normal compiler check after lifetime proof' $Cargo @('check', '--all-targets')

  Write-Host '==> Work Order 19 combined backend-facts lifetime and wrapper-privacy proof'
  Invoke-Native 'Work Order 19 normal compiler check before combined proof' $Cargo @('check', '--all-targets')
  $Wo19PriorRustFlags = $env:RUSTFLAGS
  try {
    $env:RUSTFLAGS = ''
    $Wo19CompileFailure = Read-NativeOutputWithExit 'Work Order 19 forbidden backend facts escape and wrapper construction proof' $Cargo @('rustc', '--profile', 'check', '--bin', 'hum', '--', '--cfg', 'hum_compile_fail_canonical_minimal_add_backend_facts_escape')
  } finally {
    if ($null -eq $Wo19PriorRustFlags) { Remove-Item Env:RUSTFLAGS -ErrorAction SilentlyContinue } else { $env:RUSTFLAGS = $Wo19PriorRustFlags }
  }
  if ($Wo19CompileFailure.ExitCode -ne 101) { throw "Work Order 19 combined proof must exit 101, found $($Wo19CompileFailure.ExitCode)" }
  if (-not $Wo19CompileFailure.Output.Contains('no `CanonicalMinimalAddBackendFactsAccess` in `backend_input`') -or -not $Wo19CompileFailure.Output.Contains('cannot find function `with_canonical_minimal_add_backend_facts`') -or -not $Wo19CompileFailure.Output.Contains('cannot find function `issue_assembled`')) { throw 'Work Order 19 proof did not establish removal of every retired backend-facts authority route' }
  foreach ($Wo19PrivateWrapper in @(
    'VerifiedMinimalAddFullType',
    'VerifiedMinimalAddEffect',
    'VerifiedMinimalAddOwnership',
    'VerifiedMinimalAddResource',
    'VerifiedMinimalAddProfile'
  )) {
    if (-not $Wo19CompileFailure.Output.Contains("tuple struct constructor ``$Wo19PrivateWrapper`` is private")) { throw "Work Order 19 combined proof did not reject sibling construction of $Wo19PrivateWrapper" }
  }
  if ([regex]::Matches($Wo19CompileFailure.Output, 'error\[E0603\]: tuple struct constructor `VerifiedMinimalAdd(?:FullType|Effect|Ownership|Resource|Profile)` is private').Count -ne 5) { throw 'Work Order 19 combined proof must contain exactly five wrapper-constructor privacy failures' }
  if ([regex]::IsMatch($Wo19CompileFailure.Output, 'error\[E0382\]|error\[E(?:0412|0422|0433)\]|unexpected `cfg`|cannot find (?:type|struct|module)|expected item, found')) { throw 'Work Order 19 combined proof failed for an unrelated move, symbol, cfg, import, or syntax reason' }
  if (-not [string]::Equals($env:RUSTFLAGS, $Wo19PriorRustFlags, [System.StringComparison]::Ordinal)) { throw 'Work Order 19 combined proof did not restore RUSTFLAGS' }
  Invoke-Native 'Work Order 19 normal compiler check after combined proof' $Cargo @('check', '--all-targets')

  Write-Host '==> Work Order 22 source-bound VerifiedBackendInput authority proof'
  Invoke-Native 'Work Order 22 normal compiler check before authority proof' $Cargo @('check', '--all-targets')
  $Wo22PriorRustFlags = $env:RUSTFLAGS
  try {
    $env:RUSTFLAGS = ''
    $Wo22ConstructionFailure = Read-NativeOutputWithExit 'Work Order 22 forbidden capability/request construction proof' $Cargo @('rustc', '--profile', 'check', '--bin', 'hum', '--', '--cfg', 'hum_compile_fail_verified_backend_input_construction')
  } finally {
    if ($null -eq $Wo22PriorRustFlags) { Remove-Item Env:RUSTFLAGS -ErrorAction SilentlyContinue } else { $env:RUSTFLAGS = $Wo22PriorRustFlags }
  }
  if ($Wo22ConstructionFailure.ExitCode -ne 101 -or [regex]::Matches($Wo22ConstructionFailure.Output, 'error\[E0451\]').Count -ne 2) { throw 'Work Order 22 private capability/request construction proof must produce exactly two E0451 failures' }
  foreach ($Wo22PrivateFields in @(
    'fields `projection` and `_artifact` of struct `VerifiedBackendInput` are private',
    'fields `expected`, `observed` and `program_identity` of struct `LiveIdentityRequest` are private'
  )) {
    if (-not $Wo22ConstructionFailure.Output.Contains($Wo22PrivateFields)) { throw "Work Order 22 construction proof lost: $Wo22PrivateFields" }
  }
  if ([regex]::IsMatch($Wo22ConstructionFailure.Output, 'unexpected `cfg`|unresolved import|cannot find (?:type|struct|module|function)|expected item, found')) { throw 'Work Order 22 construction proof failed for an unrelated cfg, import, symbol, or syntax reason' }
  $Wo22PriorRustFlags = $env:RUSTFLAGS
  try {
    $env:RUSTFLAGS = ''
    $Wo22AuthorityFailure = Read-NativeOutputWithExit 'Work Order 22 forbidden production authority substitutions' $Cargo @('rustc', '--profile', 'check', '--bin', 'hum', '--', '--cfg', 'hum_compile_fail_verified_backend_input_authority')
  } finally {
    if ($null -eq $Wo22PriorRustFlags) { Remove-Item Env:RUSTFLAGS -ErrorAction SilentlyContinue } else { $env:RUSTFLAGS = $Wo22PriorRustFlags }
  }
  if ($Wo22AuthorityFailure.ExitCode -ne 101) { throw "Work Order 22 authority proof must exit 101, found $($Wo22AuthorityFailure.ExitCode)" }
  foreach ($Wo22AuthorityEvidence in @(
    'struct `CanonicalMinimalAddBackendFacts` is private',
    'field `projection` of struct `VerifiedBackendInput` is private',
    'the trait bound `VerifiedBackendInput<''_>: From<&[u8]>` is not satisfied',
    'found `CanonicalBackendInputArtifact`',
    'found `IrVerifyReport`',
    'found `&[u8]`',
    'expected `&mut LiveIdentityRequest<''_>`, found `&mut ()`',
    'borrowed data escapes outside of closure'
  )) {
    if (-not $Wo22AuthorityFailure.Output.Contains($Wo22AuthorityEvidence)) { throw "Work Order 22 source-bound authority proof lost: $Wo22AuthorityEvidence" }
  }
  if ([regex]::Matches($Wo22AuthorityFailure.Output, 'error\[E0308\]').Count -ne 4 -or -not $Wo22AuthorityFailure.Output.Contains('error[E0521]')) { throw 'Work Order 22 substitution/lifetime compiler evidence count drifted' }
  if ([regex]::IsMatch($Wo22AuthorityFailure.Output, 'unexpected `cfg`|unresolved import|cannot find (?:type|struct|module|function)|expected item, found')) { throw 'Work Order 22 authority proof failed for an unrelated cfg, import, symbol, or syntax reason' }
  if (-not [string]::Equals($env:RUSTFLAGS, $Wo22PriorRustFlags, [System.StringComparison]::Ordinal)) { throw 'Work Order 22 authority proof did not restore RUSTFLAGS' }
  Invoke-Native 'Work Order 22 normal compiler check after authority proof' $Cargo @('check', '--all-targets')

  Write-Host '==> Work Order 22 Unit B verified-only adapter compile proofs'
  $Wo22UnitBPriorRustFlags = $env:RUSTFLAGS
  try {
    $env:RUSTFLAGS = ''
    $Wo22UnitBRawFailure = Read-NativeOutputWithExit 'Work Order 22 Unit B raw-input rejection proof' $Cargo @('rustc', '--profile', 'check', '--bin', 'hum', '--', '--cfg', 'hum_compile_fail_backend_adapter_raw_inputs')
  } finally {
    if ($null -eq $Wo22UnitBPriorRustFlags) { Remove-Item Env:RUSTFLAGS -ErrorAction SilentlyContinue } else { $env:RUSTFLAGS = $Wo22UnitBPriorRustFlags }
  }
  if ($Wo22UnitBRawFailure.ExitCode -ne 101 -or [regex]::Matches($Wo22UnitBRawFailure.Output, 'error\[E0308\]').Count -ne 3) { throw 'Work Order 22 Unit B raw inputs must produce exactly three type mismatches' }
  foreach ($Wo22UnitBRawType in @('found reference `&Vec<u8>`', 'found reference `&Program`', 'found reference `&(i64, i64)`')) {
    if (-not $Wo22UnitBRawFailure.Output.Contains($Wo22UnitBRawType)) { throw "Work Order 22 Unit B verified-only proof lost: $Wo22UnitBRawType" }
  }
  if (-not [string]::Equals($env:RUSTFLAGS, $Wo22UnitBPriorRustFlags, [System.StringComparison]::Ordinal)) { throw 'Work Order 22 Unit B raw-input proof did not restore RUSTFLAGS' }
  try {
    $env:RUSTFLAGS = ''
    $Wo22UnitBFaultFailure = Read-NativeOutputWithExit 'Work Order 22 Unit B production fault-seam absence proof' $Cargo @('rustc', '--profile', 'check', '--bin', 'hum', '--', '--cfg', 'hum_compile_fail_backend_fault_seam_in_production')
  } finally {
    if ($null -eq $Wo22UnitBPriorRustFlags) { Remove-Item Env:RUSTFLAGS -ErrorAction SilentlyContinue } else { $env:RUSTFLAGS = $Wo22UnitBPriorRustFlags }
  }
  if ($Wo22UnitBFaultFailure.ExitCode -ne 101 -or [regex]::Matches($Wo22UnitBFaultFailure.Output, 'error\[E0433\]').Count -ne 1 -or -not $Wo22UnitBFaultFailure.Output.Contains('could not find `BackendProbeFault` in `super`')) { throw 'Work Order 22 Unit B test fault seam must be absent in production' }
  if (-not [string]::Equals($env:RUSTFLAGS, $Wo22UnitBPriorRustFlags, [System.StringComparison]::Ordinal)) { throw 'Work Order 22 Unit B fault-seam proof did not restore RUSTFLAGS' }
  Invoke-Native 'Work Order 22 Unit B normal compiler check after compile proofs' $Cargo @('check', '--all-targets')

  Write-Host '==> Work Order 23 VerifiedIntegerSignBackendInput compiler-owned authority proof'
  $Wo23PriorRustFlags = $env:RUSTFLAGS
  try {
    $env:RUSTFLAGS = ''
    $Wo23ConstructionFailure = Read-NativeOutputWithExit 'Work Order 23 forbidden integer-sign capability construction proof' $Cargo @('rustc', '--profile', 'check', '--bin', 'hum', '--', '--cfg', 'hum_compile_fail_verified_integer_sign_backend_input_construction')
    $Wo23LifetimeFailure = Read-NativeOutputWithExit 'Work Order 23 forbidden integer-sign capability lifetime escape proof' $Cargo @('rustc', '--profile', 'check', '--bin', 'hum', '--', '--cfg', 'hum_compile_fail_verified_integer_sign_backend_input_lifetime')
    $Wo23SubstitutionFailure = Read-NativeOutputWithExit 'Work Order 23 forbidden integer-sign capability substitution proof' $Cargo @('rustc', '--profile', 'check', '--bin', 'hum', '--', '--cfg', 'hum_compile_fail_verified_integer_sign_backend_input_substitution')
  } finally {
    if ($null -eq $Wo23PriorRustFlags) { Remove-Item Env:RUSTFLAGS -ErrorAction SilentlyContinue } else { $env:RUSTFLAGS = $Wo23PriorRustFlags }
  }
  if ($Wo23ConstructionFailure.ExitCode -ne 101 -or
      [regex]::Matches($Wo23ConstructionFailure.Output, 'error\[E0451\]').Count -ne 1 -or
      -not $Wo23ConstructionFailure.Output.Contains('fields `projection` and `_artifact` of struct `VerifiedIntegerSignBackendInput` are private') -or
      -not $Wo23ConstructionFailure.Output.Contains('projection: None.unwrap()')) { throw 'Work Order 23 integer-sign construction proof lost its field-privacy diagnostic or primary span' }
  if ($Wo23LifetimeFailure.ExitCode -ne 101 -or
      -not [regex]::IsMatch($Wo23LifetimeFailure.Output, 'lifetime may not live long enough|borrowed data escapes outside of closure|error\[E0521\]') -or
      -not $Wo23LifetimeFailure.Output.Contains('|capability| capability') -or
      -not $Wo23LifetimeFailure.Output.Contains('return type of closure is VerifiedIntegerSignBackendInput')) { throw 'Work Order 23 integer-sign lifetime proof lost its callback-owned escape diagnostic or primary span' }
  if ($Wo23SubstitutionFailure.ExitCode -ne 101 -or
      [regex]::Matches($Wo23SubstitutionFailure.Output, 'error\[E0308\]').Count -ne 2 -or
      -not $Wo23SubstitutionFailure.Output.Contains('found reference `&[u8]`') -or
      -not $Wo23SubstitutionFailure.Output.Contains('found reference `&VerifiedBackendInput') -or
      [regex]::Matches($Wo23SubstitutionFailure.Output, 'execute_integer_sign').Count -lt 4) { throw 'Work Order 23 integer-sign substitution proof lost its two backend-consumer type diagnostics or primary spans' }
  foreach ($Wo23AuthorityFailure in @($Wo23ConstructionFailure, $Wo23LifetimeFailure, $Wo23SubstitutionFailure)) {
    if ([regex]::IsMatch($Wo23AuthorityFailure.Output, 'error\[E(?:0412|0422|0432|0433|0603)\]|unexpected `cfg`|unresolved import|cannot find (?:type|struct|module|function)|expected item, found')) { throw 'Work Order 23 integer-sign authority proof failed for an unrelated symbol, cfg, import, or syntax reason' }
  }
  if (-not [string]::Equals($env:RUSTFLAGS, $Wo23PriorRustFlags, [System.StringComparison]::Ordinal)) { throw 'Work Order 23 integer-sign authority proof did not restore RUSTFLAGS' }
  Invoke-Native 'Work Order 23 normal compiler check after authority proof' $Cargo @('check', '--all-targets')

  Write-Host '==> Work Order 24 VerifiedConstantTextBackendInput compiler-owned authority proof'
  $Wo24PriorRustFlags = $env:RUSTFLAGS
  try {
    $env:RUSTFLAGS = ''
    $Wo24ConstructionFailure = Read-NativeOutputWithExit 'Work Order 24 forbidden constant-Text capability construction proof' $Cargo @('rustc', '--profile', 'check', '--bin', 'hum', '--', '--cfg', 'hum_compile_fail_verified_constant_text_backend_input_construction')
    $Wo24LifetimeFailure = Read-NativeOutputWithExit 'Work Order 24 forbidden constant-Text capability lifetime escape proof' $Cargo @('rustc', '--profile', 'check', '--bin', 'hum', '--', '--cfg', 'hum_compile_fail_verified_constant_text_backend_input_lifetime')
    $Wo24SubstitutionFailure = Read-NativeOutputWithExit 'Work Order 24 forbidden verified-capability cross-substitution proof' $Cargo @('rustc', '--profile', 'check', '--bin', 'hum', '--', '--cfg', 'hum_compile_fail_verified_backend_input_cross_substitution')
  } finally {
    if ($null -eq $Wo24PriorRustFlags) { Remove-Item Env:RUSTFLAGS -ErrorAction SilentlyContinue } else { $env:RUSTFLAGS = $Wo24PriorRustFlags }
  }
  if ($Wo24ConstructionFailure.ExitCode -ne 101 -or
      [regex]::Matches($Wo24ConstructionFailure.Output, 'error\[E0451\]').Count -ne 1 -or
      -not $Wo24ConstructionFailure.Output.Contains('fields `projection` and `_artifact` of struct `VerifiedConstantTextBackendInput` are private') -or
      -not $Wo24ConstructionFailure.Output.Contains('type `VerifiedConstantTextProjection` is private') -or
      -not $Wo24ConstructionFailure.Output.Contains('projection: None.unwrap()')) { throw 'Work Order 24 constant-Text construction proof lost its private authority state or primary span' }
  if ($Wo24LifetimeFailure.ExitCode -ne 101 -or
      -not $Wo24LifetimeFailure.Output.Contains('lifetime may not live long enough') -or
      -not $Wo24LifetimeFailure.Output.Contains('|capability| capability') -or
      -not $Wo24LifetimeFailure.Output.Contains('return type of closure is VerifiedConstantTextBackendInput')) { throw 'Work Order 24 constant-Text lifetime proof lost its callback-owned escape diagnostic or primary span' }
  if ($Wo24SubstitutionFailure.ExitCode -ne 101 -or
      [regex]::Matches($Wo24SubstitutionFailure.Output, 'error\[E0308\]').Count -ne 2 -or
      -not $Wo24SubstitutionFailure.Output.Contains('expected reference `&VerifiedConstantTextBackendInput') -or
      -not $Wo24SubstitutionFailure.Output.Contains('found reference `&VerifiedIntegerSignBackendInput') -or
      -not $Wo24SubstitutionFailure.Output.Contains('expected reference `&VerifiedIntegerSignBackendInput') -or
      -not $Wo24SubstitutionFailure.Output.Contains('found reference `&VerifiedConstantTextBackendInput') -or
      [regex]::Matches($Wo24SubstitutionFailure.Output, 'execute_(?:constant_text|integer_sign)').Count -lt 4) { throw 'Work Order 24 capability substitution proof lost its two E0308 owner diagnostics or primary spans' }
  foreach ($Wo24AuthorityFailure in @($Wo24ConstructionFailure, $Wo24LifetimeFailure, $Wo24SubstitutionFailure)) {
    if ([regex]::IsMatch($Wo24AuthorityFailure.Output, 'unexpected `cfg`|unresolved import|cannot find (?:type|struct|module|function)|expected item, found')) { throw 'Work Order 24 constant-Text authority proof failed for an unrelated cfg, import, symbol, or syntax reason' }
  }
  if (-not [string]::Equals($env:RUSTFLAGS, $Wo24PriorRustFlags, [System.StringComparison]::Ordinal)) { throw 'Work Order 24 constant-Text authority proof did not restore RUSTFLAGS' }
  Invoke-Native 'Work Order 24 normal compiler check after authority proof' $Cargo @('check', '--all-targets')

  Write-Host '==> Work Order 17 sole minimal-add outcome producer proof'
  $Wo17OutcomePriorRustFlags = $env:RUSTFLAGS
  try {
    $env:RUSTFLAGS = ''
    $Wo17OutcomeFailure = Read-NativeOutputWithExit 'Work Order 17 foreign outcome issuance compiler proof' $Cargo @('rustc', '--profile', 'check', '--bin', 'hum', '--', '--cfg', 'hum_compile_fail_canonical_minimal_add_type_outcome_foreign_issue')
  } finally {
    if ($null -eq $Wo17OutcomePriorRustFlags) { Remove-Item Env:RUSTFLAGS -ErrorAction SilentlyContinue } else { $env:RUSTFLAGS = $Wo17OutcomePriorRustFlags }
  }
  if ($Wo17OutcomeFailure.ExitCode -ne 101) { throw "Work Order 17 foreign outcome issuance proof must exit 101, found $($Wo17OutcomeFailure.ExitCode)" }
  if (-not $Wo17OutcomeFailure.Output.Contains('canonical_minimal_add_type_outcome_foreign_issue_must_not_compile') -or -not $Wo17OutcomeFailure.Output.Contains('error[E0624]') -or -not $Wo17OutcomeFailure.Output.Contains('associated function `non_target` is private')) { throw 'Work Order 17 foreign outcome issuance proof did not fail at the private sole-producer constructor' }
  if ([regex]::IsMatch($Wo17OutcomeFailure.Output, 'error\[E(?:0412|0422|0432|0433|0603)\]|unexpected `cfg`|unresolved import|cannot find (?:type|struct|module)|expected item, found')) { throw 'Work Order 17 foreign outcome issuance proof failed for an unrelated symbol, cfg, import, privacy-type, or syntax reason' }
  if (-not [string]::Equals($env:RUSTFLAGS, $Wo17OutcomePriorRustFlags, [System.StringComparison]::Ordinal)) { throw 'Work Order 17 foreign outcome issuance proof did not restore RUSTFLAGS' }
  Invoke-Native 'Work Order 17 normal compiler check after sole-producer proof' $Cargo @('check', '--all-targets')
}

function Invoke-HumUseAfterMoveRuntimeCheck {
  param([string] $Hum)
  $RunSessionJUseAfterMove = Read-NativeOutputWithExit 'run Session J use-after-move misuse fixture' $Hum @('run', 'fixtures/ownership_check/session_j_use_after_move_fail.hum', '--entry', 'use_after_move')
  if ($RunSessionJUseAfterMove.ExitCode -ne 2) { throw "Session J use-after-move run expected exit 2, got $($RunSessionJUseAfterMove.ExitCode)" }
  if (-not $RunSessionJUseAfterMove.Output.Contains('H0801')) { throw "Session J use-after-move run expected H0801, got $($RunSessionJUseAfterMove.Output)" }
  $RunSessionJUseAfterMoveExpected = @(
    'fixtures/ownership_check/session_j_use_after_move_fail.hum:18:5: error[H0801]: value `value` was used after it was moved',
    '  help: Fix task `use_after_move`: `value` moved at fixtures/ownership_check/session_j_use_after_move_fail.hum:17:5; use it before that move or create a fresh owned value.',
    'runtime trap: H0801 use after move'
  ) -join "`n"
  if ($RunSessionJUseAfterMove.Output.Replace(([string][char]13 + [string][char]10), [string][char]10).TrimEnd() -ne $RunSessionJUseAfterMoveExpected) { throw 'Session J H0801 runtime bytes changed' }
  if (-not $RunSessionJUseAfterMove.Output.Contains('help:')) { throw "Session J use-after-move run expected blame help, got $($RunSessionJUseAfterMove.Output)" }

}

function Invoke-HumUseAfterMoveProjectionCheck {
  param([string] $Hum)
  $OwnershipUseAfterMoveJson = Read-NativeOutputWithExit 'ownership check Session J use-after-move JSON' $Hum @('ownership-check', '--format', 'json', 'fixtures/ownership_check/session_j_use_after_move_fail.hum')
  if ($OwnershipUseAfterMoveJson.ExitCode -ne 1) { throw "ownership check use-after-move expected exit 1, got $($OwnershipUseAfterMoveJson.ExitCode)" }
  Assert-Json 'ownership check Session J use-after-move JSON' $OwnershipUseAfterMoveJson.Output
  if (-not $OwnershipUseAfterMoveJson.Output.Contains('"status": "ownership_errors_v0"')) { throw "ownership check use-after-move expected ownership_errors_v0, got $($OwnershipUseAfterMoveJson.Output)" }
  if (-not $OwnershipUseAfterMoveJson.Output.Contains('"diagnostic_code": "H0801"')) { throw "ownership check use-after-move expected H0801, got $($OwnershipUseAfterMoveJson.Output)" }
  if (-not $OwnershipUseAfterMoveJson.Output.Contains('"help"')) { throw "ownership check use-after-move expected blame help, got $($OwnershipUseAfterMoveJson.Output)" }

}

function Get-HumWindowsFullPart {
  # hum-dev forwards RUNNER_TEMP and the run identity. The hosting job owns
  # one ticket in its private runner temp directory for this run and attempt.
  if (-not $IsWindows -or $env:GITHUB_ACTIONS -cne 'true' -or
      $env:GITHUB_EVENT_NAME -cne 'pull_request' -or $env:RUNNER_OS -cne 'Windows' -or
      [string]::IsNullOrEmpty($env:RUNNER_TEMP) -or -not [IO.Path]::IsPathFullyQualified($env:RUNNER_TEMP) -or
      $env:GITHUB_RUN_ID -cnotmatch '\A[1-9][0-9]*\z' -or
      $env:GITHUB_RUN_ATTEMPT -cnotmatch '\A[1-9][0-9]*\z') { return '' }
  $Ticket = Join-Path $env:RUNNER_TEMP "hum-windows-full-part-$env:GITHUB_RUN_ID-$env:GITHUB_RUN_ATTEMPT"
  if (-not (Test-Path -LiteralPath $Ticket)) { return '' }
  $Item = Get-Item -LiteralPath $Ticket -Force
  if ($Item.PSIsContainer -or ($Item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0 -or $Item.Length -gt 160) {
    throw 'Windows Full part ticket is not an ordinary bounded file'
  }
  if ($env:GITHUB_SHA -cnotmatch '\A[0-9a-f]{40}\z') { throw 'Windows Full part identity is malformed' }
  $TicketText = [Text.UTF8Encoding]::new($false, $true).GetString([IO.File]::ReadAllBytes($Item.FullName))
  foreach ($Part in @('main','mutations','corpus')) {
    if ($TicketText -ceq "$Part|$env:GITHUB_SHA|$env:GITHUB_RUN_ID|$env:GITHUB_RUN_ATTEMPT") { return $Part }
  }
  throw 'Windows Full part ticket has foreign provenance'
}

function Get-HumUbuntuFullPart {
  # The legacy launcher forwards RUNNER_TEMP and the GitHub run identity.
  if ($env:RUNNER_OS -cne 'Linux' -or -not $IsLinux -or $env:GITHUB_ACTIONS -cne 'true' -or
      $env:GITHUB_EVENT_NAME -cne 'pull_request' -or [string]::IsNullOrEmpty($env:RUNNER_TEMP) -or
      -not [IO.Path]::IsPathFullyQualified($env:RUNNER_TEMP) -or
      $env:GITHUB_RUN_ID -cnotmatch '\A[1-9][0-9]*\z' -or
      $env:GITHUB_RUN_ATTEMPT -cnotmatch '\A[1-9][0-9]*\z') { return '' }
  $Ticket = Join-Path $env:RUNNER_TEMP "hum-ubuntu-full-part-$env:GITHUB_RUN_ID-$env:GITHUB_RUN_ATTEMPT"
  if (-not (Test-Path -LiteralPath $Ticket)) { return '' }
  Assert-HumCorpusDirectory $env:RUNNER_TEMP
  $Item = Get-Item -LiteralPath $Ticket -Force
  if ($Item.PSIsContainer -or ($Item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0 -or $Item.Length -gt 160) {
    throw 'Ubuntu Full part ticket is not an ordinary bounded file'
  }
  if ($env:GITHUB_SHA -cnotmatch '\A[0-9a-f]{40}\z') { throw 'Ubuntu Full part identity is malformed' }
  $TicketText = [Text.UTF8Encoding]::new($false, $true).GetString([IO.File]::ReadAllBytes($Item.FullName))
  foreach ($Part in @('main','corpus')) {
    if ($TicketText -ceq "$Part|$env:GITHUB_SHA|$env:GITHUB_RUN_ID|$env:GITHUB_RUN_ATTEMPT") { return $Part }
  }
  throw 'Ubuntu Full part ticket has foreign provenance'
}

function Invoke-HumWo22Wo23MutationCampaigns {
  param([string] $Cargo)
  Write-HumPhaseMarker 'compiler-front-wo22-mutation' 'start'
  try {
  Invoke-Wo22BackendPredicateMutationEvidence $Cargo (Join-Path $RepoRoot 'src/backend_cranelift.rs')
    Write-HumPhaseMarker 'compiler-front-wo22-mutation' 'end' 'completed'
  } catch {
    Write-HumPhaseMarker 'compiler-front-wo22-mutation' 'end' 'failed'
    throw
  }
  Write-HumPhaseMarker 'compiler-front-wo23-mutation' 'start'
  try {
    Invoke-Wo23UnitAProductionMutationEvidence $Cargo
    Write-HumPhaseMarker 'compiler-front-wo23-mutation' 'end' 'completed'
  } catch {
    Write-HumPhaseMarker 'compiler-front-wo23-mutation' 'end' 'failed'
    throw
  }
}

function Invoke-HumCompilerFrontChecks {
  param([string] $Cargo, [string] $Hum)
  $MainSource = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'src/main.rs'))
  if (-not $MainSource.StartsWith('#![deny(unsafe_code)]')) { throw 'main crate must deny unsafe code outside reviewed local boundaries' }
  Invoke-Wo22UnsafeBoundaryCompilerEvidence $Cargo (Join-Path $RepoRoot 'src/backend_cranelift.rs')
  $LocalitySource = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'crates/windows-drive-locality/src/lib.rs'))
  # The audit covers the shipped adapter surface: the cfg(test) module is
  # scaffolding (probe files, fake topologies) that never ships, so the
  # inventory is taken over the production text only.
  $LocalityTestModuleAt = $LocalitySource.IndexOf('mod tests {')
  $LocalityProduction = if ($LocalityTestModuleAt -ge 0) { $LocalitySource.Substring(0, $LocalityTestModuleAt) } else { $LocalitySource }
  if (-not $LocalityProduction.Contains('#![deny(unsafe_op_in_unsafe_fn)]')) { throw 'Session AC locality adapter must deny unsafe_op_in_unsafe_fn' }
  # Foreign-symbol inventory: every symbol declared in the crate's
  # `unsafe extern "system"` blocks, pinned to its exact textual occurrence
  # count (declaration + call sites). The declared set is reconciled
  # against the table so an unlisted symbol cannot drift in silently.
  $LocalityForeignSymbols = [ordered]@{
    'GetDriveTypeW' = 2                   # decl + query_preliminary
    'QueryDosDeviceW' = 2                 # decl + query_preliminary
    'CreateFileW' = 3                     # decl + open_device + walked_file_identity
    'DeviceIoControl' = 2                 # decl + device_io_control
    'GetStorageDependencyInformation' = 2 # decl + query_dependencies
    'CloseHandle' = 3                     # decl + close_raw_handle + walked_file_identity
    'GetFileInformationByHandleEx' = 2    # decl + opened_file_identity (FileIdInfo)
    'GetFinalPathNameByHandleW' = 3       # decl + volume_guid_path_by_handle (two-call pattern)
  }
  $LocalityDeclaredForeign = @(
    [regex]::Matches($LocalityProduction, 'unsafe\s+extern\s+"system"\s*\{(.*?)\}', 'Singleline') |
      ForEach-Object { [regex]::Matches($_.Groups[1].Value, 'fn\s+([A-Za-z0-9_]+)\s*\(') } |
      ForEach-Object { $_.Groups[1].Value } |
      Sort-Object -Unique
  )
  $LocalityAllowlistedForeign = @($LocalityForeignSymbols.Keys | Sort-Object -Unique)
  if (($LocalityDeclaredForeign -join ',') -ne ($LocalityAllowlistedForeign -join ',')) {
    throw "Session AC locality adapter foreign-symbol set drifted: declared [$($LocalityDeclaredForeign -join ',')] vs allowlisted [$($LocalityAllowlistedForeign -join ',')]"
  }
  foreach ($Symbol in $LocalityForeignSymbols.Keys) {
    $LocalityExpected = $LocalityForeignSymbols[$Symbol]
    $LocalityFound = [regex]::Matches($LocalityProduction, "\b$Symbol\s*\(").Count
    if ($LocalityFound -ne $LocalityExpected) {
      throw "Session AC locality adapter foreign-symbol allowlist drifted for $Symbol (expected $LocalityExpected, found $LocalityFound)"
    }
  }
  $Ioctls = @([regex]::Matches($LocalityProduction, '\bIOCTL_[A-Z0-9_]+\b') | ForEach-Object { $_.Value } | Sort-Object -Unique)
  if ($Ioctls.Count -ne 2 -or $Ioctls[0] -ne 'IOCTL_STORAGE_QUERY_PROPERTY' -or $Ioctls[1] -ne 'IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS') { throw 'Session AC locality adapter IOCTL allowlist drifted' }
  if ([regex]::Matches($LocalityProduction, '\bunsafe\s*\{').Count -ne 12 -or [regex]::Matches($LocalityProduction, 'unsafe\s+extern').Count -ne 2) { throw 'Session AC locality adapter unsafe-block inventory drifted' }
  foreach ($Forbidden in @('std::fs', 'File::open', 'OpenOptions', 'canonicalize(', 'metadata(', 'read_to_', 'std::process', 'std::env', 'Command::', 'RegOpenKey', 'WMI', 'CoCreateInstance', 'SetupDi', 'LoadLibrary', 'GetProcAddress', 'WinHttp', 'WinSock', 'VendorIdOffset', 'ProductIdOffset')) {
    if ($LocalityProduction.Contains($Forbidden)) { throw "Session AC locality adapter contains forbidden host surface: $Forbidden" }
  }

  $HumName = if ($env:OS -eq 'Windows_NT') { 'hum.exe' } else { 'hum' }
  $Hum = Join-Path (Join-Path (Join-Path $RepoRoot 'target') 'debug') $HumName

  Write-Host '==> Work Order 22 Unit B backend-probe CLI contract'
  $BackendProbePath = 'examples/core/minimal_add.hum'
  $BackendProbeHuman = Read-NativeChannelsWithExit 'Work Order 22 Unit B human GO probe' $Hum @('backend-probe', '--format', 'human', $BackendProbePath)
  if ($BackendProbeHuman.ExitCode -ne 0 -or $BackendProbeHuman.Stderr.Length -ne 0 -or
      -not $BackendProbeHuman.Stdout.StartsWith("schema=hum.backend_probe.v0`ndecision=GO`nir_ready=1`nbackend_ready=1`n") -or
      [regex]::Matches($BackendProbeHuman.Stdout, '(?m)^row=B[0-9]{2} decision=GO ').Count -ne 15 -or
      [regex]::Matches($BackendProbeHuman.Stdout, '(?m)^probe left=').Count -ne 6 -or
      [regex]::Matches($BackendProbeHuman.Stdout, '(?m)^row=B01 ').Count -ne 1 -or
      [regex]::Matches($BackendProbeHuman.Stdout, '(?m)^row=B15 ').Count -ne 1) {
    throw 'Work Order 22 Unit B human GO report or channel contract drifted'
  }
  $BackendProbeRows = @([regex]::Matches($BackendProbeHuman.Stdout, '(?m)^row=(B[0-9]{2}) ') | ForEach-Object { $_.Groups[1].Value })
  $ExpectedBackendProbeRows = 1..15 | ForEach-Object { 'B{0:D2}' -f $_ }
  if (($BackendProbeRows -join ',') -cne ($ExpectedBackendProbeRows -join ',')) { throw 'Work Order 22 Unit B runtime rows are missing, duplicate, or reordered' }
  $BackendProbeJson = Read-NativeChannelsWithExit 'Work Order 22 Unit B JSON GO probe' $Hum @('backend-probe', '--format=json', $BackendProbePath)
  if ($BackendProbeJson.ExitCode -ne 0 -or $BackendProbeJson.Stderr.Length -ne 0) { throw 'Work Order 22 Unit B JSON GO channel contract drifted' }
  Assert-Json 'Work Order 22 Unit B backend-probe JSON' $BackendProbeJson.Stdout
  $BackendProbeObject = $BackendProbeJson.Stdout | ConvertFrom-Json
  if ($BackendProbeObject.schema -cne 'hum.backend_probe.v0' -or $BackendProbeObject.decision -cne 'GO' -or
      $BackendProbeObject.ir_ready -ne 1 -or $BackendProbeObject.backend_ready -ne 1 -or
      @($BackendProbeObject.rows).Count -ne 15 -or @($BackendProbeObject.probes).Count -ne 6 -or
      @($BackendProbeObject.rows | Where-Object { $_.decision -ceq 'GO' }).Count -ne 15) {
    throw 'Work Order 22 Unit B JSON semantic report drifted'
  }
  foreach ($BackendProbeMisuseArguments in @(
    @('backend-probe'),
    @('backend-probe', 'README.md'),
    @('backend-probe', '--format=textmate', $BackendProbePath),
    @('backend-probe', $BackendProbePath, $BackendProbePath)
  )) {
    $BackendProbeMisuse = Read-NativeChannelsWithExit 'Work Order 22 Unit B invocation misuse' $Hum $BackendProbeMisuseArguments
    if ($BackendProbeMisuse.ExitCode -ne 2 -or $BackendProbeMisuse.Stdout.Length -ne 0 -or $BackendProbeMisuse.Stderr.Length -eq 0) { throw 'Work Order 22 Unit B invocation misuse contract drifted' }
  }

  Write-Host '==> Increment 10A canonical syntax and string-aware scope matrix'
  foreach ($EvidenceTest in @(
    'parser::tests::string_braces_and_escaped_quotes_do_not_close_items',
    'parser::tests::quote_escape_and_brace_direction_sabotage_changes_scope_facts',
    'parser::tests::retained_block_relationship_corruption_fails_closed',
    'parser::tests::genuine_unclosed_item_still_owns_h0004',
    'parser::tests::canonical_expression_tree_is_left_associative_and_precedence_aware',
    'parser::tests::canonical_expression_corruption_fails_closed',
    'parser::tests::non_ascii_unsupported_expression_is_utf8_safe',
    'parser::tests::signed_int_is_one_structural_literal_node',
    'core_body::tests::retained_parser_facts_survive_section_text_sabotage',
    'core_body::tests::retained_parser_fact_mutation_is_observable',
    'core_body::tests::parser_owned_core_kinds_preserve_established_preview_pairs'
  )) {
    Invoke-ExactRustTest "Increment 10A evidence $EvidenceTest" $Cargo $EvidenceTest
  }
  Invoke-ExactRustTest 'Increment 10B.1a.1.1 source/owner matrix: 7 fields, 21 pairs, named sabotage' $Cargo 'parser::tests::source_owner_authority_kernel_is_complete_and_load_bearing'
  Invoke-ExactRustTest 'canonical-seal seeded pair-tier sampler: deterministic, nonzero, and every field covered' $Cargo 'parser::tests::canonical_seal_pair_tiers_are_deterministic_nonzero_and_field_covering'
  Invoke-ExactRustTest 'Replacement F1 fast matrix: 36 fields, 216 singles, 256 seeded pairs of 630, all named sabotage' $Cargo 'parser::tests::occurrence_authority_and_common_node_topology_are_complete_and_load_bearing'
  Invoke-ExactRustTest 'Replacement F2 fast matrix: 64 fields, 384 singles, 256 seeded cumulative pairs of 4950, all named sabotage' $Cargo 'parser::tests::successful_canonical_expression_payloads_are_complete_and_load_bearing'
  Invoke-ExactRustTest 'Replacement F3 fast matrix: 32 fields, 192 singles, 256 seeded cumulative pairs of 8646, all named sabotage' $Cargo 'parser::tests::parser_completion_and_statement_relationships_are_complete_and_load_bearing'
  Invoke-ExactRustTest 'Replacement F4 private Core boundary: 132 fields, 8646 pairs, retained authority, substitution and transport corruption' $Cargo 'parser::tests::complete_canonical_seal_reaches_private_core_and_rejects_transport_corruption'
  Invoke-ExactRustTest 'Replacement F4 real load_program and private Core inventory path' $Cargo 'tests::replacement_f4_complete_inventory_uses_real_load_and_private_core'
  Invoke-ExactRustTest `
    'Replacement F4 compiler-sealed validated body grammar construction' `
    $Cargo `
    'core_body::tests::validated_body_grammar_construction_is_compiler_sealed'
  Invoke-ExactRustTest 'Work Order 17 exact operation-bound checked type producer' $Cargo 'type_check::tests::canonical_minimal_add_type_authority_is_operation_bound'
  Invoke-ExactRustTest 'Work Order 17 exact Core operation type ownership' $Cargo 'core_lower::tests::canonical_minimal_add_type_authority_is_owned_by_exact_operation'
  Invoke-ExactRustTest 'Work Order 17 verified access is withheld after corruption' $Cargo 'core_verify::tests::canonical_minimal_add_type_verification_withholds_invalid_access'
  Invoke-ExactRustTest 'Work Order 17 full type consumes only verified canonical type' $Cargo 'full_type_check::tests::minimal_add_consumes_only_verified_canonical_type'
  Invoke-ExactRustTest 'Work Order 19 exact full-type backend handoff' $Cargo 'full_type_check::tests::minimal_add_backend_fact_handoff_is_exact_and_borrowed'
  Invoke-ExactRustTest 'Work Order 19 exact effect and ownership authority' $Cargo 'ownership_check::tests::minimal_add_effect_and_ownership_authority_stays_operation_owned'
  Invoke-ExactRustTest 'Work Order 19 checked-empty resource and profile authority' $Cargo 'profile_check::tests::minimal_add_resource_and_profile_authority_is_checked_empty'
  Invoke-ExactRustTest 'Work Order 22 Unit A live verified readiness transition' $Cargo 'ir_readiness::tests::canonical_minimal_add_is_ir_ready_only_after_live_verification'
  Invoke-ExactRustTest 'Work Order 20 Unit A private SHA-256 boundary matrix' $Cargo 'sha256::tests::sha256_known_answer_and_boundary_matrix_is_exact'
  Invoke-ExactRustTest 'Work Order 20 Unit A canonical backend-input bytes' $Cargo 'backend_input::tests::minimal_add_backend_input_bytes_are_canonical_and_deterministic'
  Invoke-ExactRustTest 'Work Order 22 Unit A corruption matrix' $Cargo 'ir_verify::tests::canonical_minimal_add_artifact_corruption_matrix_is_complete'
  Invoke-ExactRustTest 'Work Order 22 Unit A sealed capability boundary' $Cargo 'ir_verify::tests::verified_backend_input_is_sealed_typed_and_lifetime_bound'
  Invoke-ExactRustTest 'Work Order 22 Unit B verified checked-add CLIF' $Cargo 'backend_cranelift::tests::verified_minimal_add_emits_checked_cranelift_ir'
  Invoke-ExactRustTest 'Work Order 22 Unit B exact JIT probe matrix' $Cargo 'backend_cranelift::tests::minimal_add_jit_probe_matrix_is_exact'
  Invoke-ExactRustTest 'Work Order 22 Unit B complete load-bearing row matrix' $Cargo 'backend_cranelift::tests::backend_go_no_go_rows_are_complete_and_load_bearing'
  Invoke-ExactRustTest 'Work Order 22 Unit B explicit unsupported targets' $Cargo 'backend_cranelift::tests::unsupported_targets_are_explicit_no_go'
  if ($script:HumWindowsFullPart -cne 'main') { Invoke-HumWo22Wo23MutationCampaigns $Cargo }
  Write-HumPhaseMarker 'compiler-front-wo24-mutation' 'start'
  try {
  Invoke-Wo24UnitAProductionMutationEvidence $Cargo
    Write-HumPhaseMarker 'compiler-front-wo24-mutation' 'end' 'completed'
  } catch {
    Write-HumPhaseMarker 'compiler-front-wo24-mutation' 'end' 'failed'
    throw
  }
  . Invoke-HumRuntimeProgramChecks $Cargo $Hum
  Invoke-ExactRustTest 'Increment 10B.1b recursive H0010 sealed-consumer matrix and controls' $Cargo 'parser::tests::recursive_h0010_consumer_is_complete_and_load_bearing'
  Invoke-ExactRustTest 'Increment 10B.1b canonical-tree and retained-authority corruption matrix' $Cargo 'parser::tests::h0010_sealed_corruption_and_authority_substitution_fail_closed'
  Invoke-ExactRustTest 'Increment 10B.2 supporting resolver/callable production source and dataflow audit' $Cargo 'callable::tests::ten_b2_source_audit_rejects_semantic_reconstruction_and_span_selection'
  Invoke-ExactRustTest 'Increment 10B.2 independent literal-oracle real parser/resolver/callable behavior' $Cargo 'callable::tests::ten_b2_real_parser_path_uses_exact_canonical_call_children_and_resolver_identity'
  Invoke-ExactRustTest 'Increment 10B.2 resolver production-boundary physical corruption and load-bearing sabotage' $Cargo 'resolve::tests::ten_b2_resolver_consumer_boundary_corruption_is_load_bearing'
  Invoke-ExactRustTest 'Increment 10B.2 callable production-boundary physical corruption sensitivity' $Cargo 'callable::tests::ten_b2_canonical_corruption_and_resolver_substitution_fail_closed'
  Invoke-ExactRustTest 'Increment 10B.2 same-shaped foreign resolver authority substitution' $Cargo 'callable::tests::ten_b2_same_shaped_foreign_authority_substitution_fails_closed'
  $F4Fixture = 'fixtures/foundation/pre_ar_canonical_seal_inventory_pass.hum'
  $F4First = Read-NativeChannelsWithExit 'Replacement F4 complete inventory CLI proof' $Hum @('check', $F4Fixture)
  $F4Second = Read-NativeChannelsWithExit 'Replacement F4 complete inventory CLI repeatability proof' $Hum @('check', $F4Fixture)
  # Decision 0030 Option B: `hum check` now runs the complete static pipeline
  # including type-check. This fixture is a parser/seal stress-test with
  # intentional type mismatches (it inventories parser shapes, not type
  # correctness), so exit 0 is not expected. What F4 verifies:
  # - the public check path reports the EXPECTED diagnostic owner (H0601 for
  #   the undefined `values` name), not just any deterministic failure;
  # - the path is deterministic (identical exit/output across runs);
  # - no private seal transport leaks.
  # An unrelated deterministic failure (different code, crash, etc.) cannot
  # satisfy the H0601 assertion below.
  if ($F4First.ExitCode -ne 1) { throw "Replacement F4 expected exit 1 for the canonical-inventory fixture (H0601 undefined name), found $($F4First.ExitCode)" }
  $F4Combined = $F4First.Stdout + $F4First.Stderr
  if (-not ($F4Combined -match 'error\[H0601\]')) { throw 'Replacement F4 expected H0601 (undefined `values` name) in the canonical-inventory fixture output' }
  if (-not ($F4Combined -match 'name `values` is not visible')) { throw 'Replacement F4 expected the H0601 diagnostic to name the undefined `values` identifier' }
  # Enforce the exact error set: exactly one error total, and it must be the
  # expected H0601. An unrelated second error (different code) cannot hide
  # behind the H0601 presence check.
  $F4ErrorCount = ([regex]::Matches($F4Combined, 'error\[')).Count
  if ($F4ErrorCount -ne 1) {
    throw "Replacement F4 expected exactly 1 error (the H0601) in the canonical-inventory fixture output, found ${F4ErrorCount}: stdout=$($F4First.Stdout) stderr=$($F4First.Stderr)"
  }
  $F4H0601Count = ([regex]::Matches($F4Combined, 'error\[H0601\]')).Count
  if ($F4H0601Count -ne 1) {
    throw "Replacement F4 expected exactly 1 H0601 in the canonical-inventory fixture output, found ${F4H0601Count}"
  }
  if ($F4First.ExitCode -ne $F4Second.ExitCode -or $F4First.Stdout -cne $F4Second.Stdout -or $F4First.Stderr -cne $F4Second.Stderr) { throw 'Replacement F4 complete inventory public check path is not deterministic' }
  if (($F4First.Stdout + $F4First.Stderr).Contains('canonical_core_')) { throw 'Replacement F4 private seal transport leaked into public complete-inventory output' }
  foreach ($F4Surface in @(
    @{ Name = 'core-preview'; Schema = 'hum.core_preview.v0' },
    @{ Name = 'core-lower'; Schema = 'hum.core_lower.v0' },
    @{ Name = 'core-verify'; Schema = 'hum.core_verify.v0' }
  )) {
    $FirstSurface = Read-NativeChannelsWithExit "Replacement F4 $($F4Surface.Name) complete inventory proof" $Hum @($F4Surface.Name, '--format=json', $F4Fixture)
    $SecondSurface = Read-NativeChannelsWithExit "Replacement F4 $($F4Surface.Name) repeatability proof" $Hum @($F4Surface.Name, '--format=json', $F4Fixture)
    if ($FirstSurface.ExitCode -ne 0 -or $FirstSurface.ExitCode -ne $SecondSurface.ExitCode -or $FirstSurface.Stdout -cne $SecondSurface.Stdout -or $FirstSurface.Stderr -cne $SecondSurface.Stderr) { throw "Replacement F4 $($F4Surface.Name) complete inventory path is not successful and deterministic" }
    Assert-Json "Replacement F4 $($F4Surface.Name) complete inventory JSON" $FirstSurface.Stdout
    $ParsedSurface = $FirstSurface.Stdout | ConvertFrom-Json
    if ($ParsedSurface.schema -cne $F4Surface.Schema) { throw "Replacement F4 $($F4Surface.Name) schema drifted: $($ParsedSurface.schema)" }
    if (($FirstSurface.Stdout + $FirstSurface.Stderr).Contains('canonical_core_')) { throw "Replacement F4 private seal transport leaked through $($F4Surface.Name)" }
  }

  Write-Host '==> Increment 10B.1b recursive H0010 real-path and entry-discrimination matrix'
  $H0010Message = 'comparison chaining is not supported'
  $H0010Help = 'Repeat the middle operand and join the independent comparisons, for example `1 < 2 and 2 < 3`.'
  $H0010Related = 'comparison already being chained'
  $H0010Fixtures = @(
    @{
      Path = 'fixtures/foundation/pre_ar_condition_chained_comparison_fail.hum'
      Hash = 'c49bc27b53c2fbbfa8012525c25e756eb8da4871fe83ea2b6caec94466bc9d41'
      Entry = 'chained_condition'
      Line = 13
      Primary = 14
      Related = 10
    },
    @{
      Path = 'fixtures/foundation/pre_ar_nested_chained_comparison_fail.hum'
      Hash = '15e0caed7466978b95c1867d9492b83844197b3dc59754cd7805949f8b5a5b50'
      Entry = 'nested_chained_return'
      Line = 13
      Primary = 19
      Related = 15
    },
    @{
      Path = 'fixtures/foundation/pre_ar_predicate_chained_comparison_fail.hum'
      Hash = '7376de1f01f018943174876886ea37da02e5a4458b032d24214f5ff4116e8d30'
      Entry = 'chained_predicate'
      Line = 8
      Primary = 11
      Related = 7
    },
    @{
      Path = 'fixtures/foundation/pre_ar_return_chained_comparison_fail.hum'
      Hash = '6096390130a62ddc5a2128b936b188d05a0a63aa9036cad4ffd84c7b16207fb8'
      Entry = 'chained_return'
      Line = 13
      Primary = 18
      Related = 14
    }
  )
  $H0010CleanPath = 'fixtures/foundation/pre_ar_comparison_conjunction_pass.hum'
  $H0010CleanHash = '3081b3ba84045cb64bb8c049fde683cbfc64c91dae956e9a71d012b193951433'
  if ((Get-FileHash -Algorithm SHA256 -LiteralPath $H0010CleanPath).Hash.ToLowerInvariant() -cne $H0010CleanHash) {
    throw 'Increment 10B.1b comparison-conjunction fixture bytes drifted'
  }
  foreach ($Case in $H0010Fixtures) {
    if ((Get-FileHash -Algorithm SHA256 -LiteralPath $Case.Path).Hash.ToLowerInvariant() -cne $Case.Hash) {
      throw "Increment 10B.1b fixture bytes drifted: $($Case.Path)"
    }
  }

  $H0010CleanCheck = Read-NativeChannelsWithExit 'Increment 10B.1b clean comparison-conjunction check' $Hum @('check', $H0010CleanPath)
  if ($H0010CleanCheck.ExitCode -ne 0 -or $H0010CleanCheck.Stderr -cne '' -or $H0010CleanCheck.Stdout -cne "checked 1 file(s): 0 error(s), 0 warning(s)`n") {
    throw 'Increment 10B.1b independent-comparison and comparison-looking-Text control must remain exactly accepted'
  }
  $H0010IndependentRun = Read-NativeChannelsWithExit 'Increment 10B.1b independent comparison runtime control' $Hum @('run', $H0010CleanPath, '--entry', 'independent_comparisons')
  if ($H0010IndependentRun.ExitCode -ne 0 -or $H0010IndependentRun.Stdout -cne "true`n" -or $H0010IndependentRun.Stderr -cne '') {
    throw 'Increment 10B.1b independent comparisons must remain runnable'
  }
  $H0010TextRun = Read-NativeChannelsWithExit 'Increment 10B.1b comparison-looking Text runtime control' $Hum @('run', $H0010CleanPath, '--entry', 'comparison_looking_text')
  if ($H0010TextRun.ExitCode -ne 0 -or $H0010TextRun.Stdout -cne "1 < 2 < 3`n" -or $H0010TextRun.Stderr -cne '') {
    throw 'Increment 10B.1b comparison-looking Text must remain ordinary Text'
  }

  $ExpectedMissingEntry = "runtime trap: entry task ``missing_h0010_entry`` was not found`n"
  $H0010MissingEntry = Read-NativeChannelsWithExit 'Increment 10B.1b exact missing-entry control' $Hum @('run', $H0010CleanPath, '--entry', 'missing_h0010_entry')
  $H0010MissingEntryRepeat = Read-NativeChannelsWithExit 'Increment 10B.1b exact missing-entry repeatability control' $Hum @('run', $H0010CleanPath, '--entry', 'missing_h0010_entry')
  if (
    $H0010MissingEntry.ExitCode -ne 2 -or
    $H0010MissingEntry.Stdout -cne '' -or
    $H0010MissingEntry.Stderr -cne $ExpectedMissingEntry -or
    $H0010MissingEntry.ExitCode -ne $H0010MissingEntryRepeat.ExitCode -or
    $H0010MissingEntry.Stdout -cne $H0010MissingEntryRepeat.Stdout -or
    $H0010MissingEntry.Stderr -cne $H0010MissingEntryRepeat.Stderr -or
    $H0010MissingEntry.Stderr.Contains('H0010')
  ) {
    throw 'Increment 10B.1b missing-entry control must remain an exact exit-2 runtime trap with no H0010 projection'
  }

  $FirstH0010Run = $null
  foreach ($Case in $H0010Fixtures) {
    $ExpectedHuman = (
      "$($Case.Path):$($Case.Line):$($Case.Primary): error[H0010]: $H0010Message`n" +
      "  help: $H0010Help`n" +
      "  related: $H0010Related at $($Case.Path):$($Case.Line):$($Case.Related)`n"
    )
    $Human = Read-NativeChannelsWithExit "Increment 10B.1b H0010 human $($Case.Entry)" $Hum @('check', $Case.Path)
    if ($Human.ExitCode -ne 1 -or $Human.Stdout -cne "checked 1 file(s): 1 error(s), 0 warning(s)`n" -or $Human.Stderr -cne $ExpectedHuman) {
      throw "Increment 10B.1b human H0010 projection drifted for $($Case.Entry)"
    }

    $JsonFirst = Read-NativeChannelsWithExit "Increment 10B.1b H0010 JSON $($Case.Entry)" $Hum @('check', '--format=json', $Case.Path)
    $JsonSecond = Read-NativeChannelsWithExit "Increment 10B.1b H0010 JSON repeat $($Case.Entry)" $Hum @('check', '--format=json', $Case.Path)
    if ($JsonFirst.ExitCode -ne 1 -or $JsonFirst.Stderr -cne '' -or $JsonFirst.Stdout -cne $JsonSecond.Stdout -or $JsonFirst.ExitCode -ne $JsonSecond.ExitCode) {
      throw "Increment 10B.1b JSON H0010 projection is not exact and deterministic for $($Case.Entry)"
    }
    Assert-Json "Increment 10B.1b H0010 JSON $($Case.Entry)" $JsonFirst.Stdout
    $Projection = $JsonFirst.Stdout | ConvertFrom-Json
    $Rows = @($Projection.diagnostics)
    if (
      $Projection.schema -cne 'hum.check.v0' -or
      $Projection.summary.errors -ne 1 -or
      $Projection.summary.warnings -ne 0 -or
      $Rows.Count -ne 1 -or
      $Rows[0].code -cne 'H0010' -or
      $Rows[0].title -cne $H0010Message -or
      $Rows[0].severity -cne 'error' -or
      $Rows[0].message -cne $H0010Message -or
      $Rows[0].help -cne $H0010Help -or
      $Rows[0].span.file -cne $Case.Path -or
      $Rows[0].span.line -ne $Case.Line -or
      $Rows[0].span.column -ne $Case.Primary -or
      @($Rows[0].related_spans).Count -ne 1 -or
      $Rows[0].related_spans[0].label -cne $H0010Related -or
      $Rows[0].related_spans[0].span.file -cne $Case.Path -or
      $Rows[0].related_spans[0].span.line -ne $Case.Line -or
      $Rows[0].related_spans[0].span.column -ne $Case.Related
    ) {
      throw "Increment 10B.1b sealed H0010 JSON identity drifted for $($Case.Entry)"
    }

    $Runtime = Read-NativeChannelsWithExit "Increment 10B.1b H0010 runtime $($Case.Entry)" $Hum @('run', $Case.Path, '--entry', $Case.Entry)
    if (
      $Runtime.ExitCode -ne 1 -or
      $Runtime.Stdout -cne '' -or
      $Runtime.Stderr -cne $ExpectedHuman -or
      $Runtime.Stderr.Contains('runtime trap:') -or
      $Runtime.Stderr.Contains('entry task `missing_h0010_entry` was not found')
    ) {
      throw "Increment 10B.1b parser-first runtime rejection drifted for $($Case.Entry)"
    }
    if ($null -eq $FirstH0010Run) {
      $FirstH0010Run = $Runtime
    }
  }

  if ($H0010MissingEntry.ExitCode -eq $FirstH0010Run.ExitCode -or $H0010MissingEntry.Stderr -ceq $FirstH0010Run.Stderr) {
    throw 'Increment 10B.1b complete-result substitution sabotage must distinguish missing entry from H0010'
  }
  if ($H0010IndependentRun.ExitCode -eq $H0010MissingEntry.ExitCode -or $H0010IndependentRun.Stderr -ceq $H0010MissingEntry.Stderr) {
    throw 'Increment 10B.1b ignored-entry sabotage must differ from the exact missing-entry result'
  }
  if ($H0010CleanCheck.ExitCode -ne 0 -or $FirstH0010Run.ExitCode -ne 1) {
    throw 'Increment 10B.1b invalid-file substitution sabotage must turn the clean fixture red'
  }
  if (
    -not $H0010MissingEntry.Stderr.Contains('runtime trap:') -or
    $H0010MissingEntry.Stderr.Contains('error[H0010]') -or
    $FirstH0010Run.Stderr.Contains('runtime trap:') -or
    -not $FirstH0010Run.Stderr.Contains('error[H0010]')
  ) {
    throw 'Increment 10B.1b failure-channel substitution sabotage must preserve distinct runtime and parser ownership'
  }

  Invoke-ExactRustTest 'Replacement F2 UTF-8 Text escape boundary regression' $Cargo 'parser::tests::f2_utf8_text_escape_payload_is_boundary_safe'
  Invoke-ExactRustTest 'Replacement F2 malformed try fail-closed regression' $Cargo 'parser::tests::f2_malformed_try_is_unsupported_without_authority_mismatch'
  Invoke-ExactRustTest 'Replacement F2 grammar-exact topology channel regression' $Cargo 'parser::tests::f2_topology_channels_ignore_nested_and_quoted_tokens'
  $F2Utf8 = Join-Path ([System.IO.Path]::GetTempPath()) "hum-f2-utf8-$([guid]::NewGuid().ToString('N')).hum"
  $F2MalformedTry = Join-Path ([System.IO.Path]::GetTempPath()) "hum-f2-malformed-try-$([guid]::NewGuid().ToString('N')).hum"
  try {
    $F2Utf8Source = @'
task utf8_escape() -> Text {
  does:
    return "\é"
    return "🙂\éß"
}
'@
    $F2MalformedTrySource = @'
task malformed() -> UInt {
  does:
    return try source() or fail payloadError.context
}
'@
    $Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($F2Utf8, $F2Utf8Source, $Utf8NoBom)
    [System.IO.File]::WriteAllText($F2MalformedTry, $F2MalformedTrySource, $Utf8NoBom)
    $F2Utf8Run = Read-NativeChannelsWithExit 'Replacement F2 UTF-8 Text escape CLI regression' $Hum @('check', $F2Utf8)
    # The fixture contains two invalid `\é` escapes (H0638). The valid UTF-8
    # emoji (🙂) is preserved; the errors are specifically for the invalid
    # escape sequences, not the emoji. This pins the escape validation without
    # weakening it: the parser still rejects invalid escapes, and the valid
    # UTF-8 content is still accepted.
    $F2Utf8Combined = $F2Utf8Run.Stdout + $F2Utf8Run.Stderr
    if ($F2Utf8Run.ExitCode -ne 1) {
      throw "Replacement F2 UTF-8 Text escape expected exit 1 for two H0638 invalid escapes: stdout=$($F2Utf8Run.Stdout) stderr=$($F2Utf8Run.Stderr) exit=$($F2Utf8Run.ExitCode)"
    }
    $F2H0638Count = ([regex]::Matches($F2Utf8Combined, 'H0638')).Count
    if ($F2H0638Count -ne 2) {
      throw "Replacement F2 UTF-8 Text escape expected exactly 2 H0638 errors for the invalid \é escapes, found ${F2H0638Count}: stdout=$($F2Utf8Run.Stdout) stderr=$($F2Utf8Run.Stderr)"
    }
    if (-not ($F2Utf8Combined -match 'Replace.*é.*accepted escapes')) {
      throw "Replacement F2 UTF-8 Text escape H0638 must name the offending escape and accepted alternatives: stdout=$($F2Utf8Run.Stdout) stderr=$($F2Utf8Run.Stderr)"
    }
    $F2Utf8Expected = 'checked 1 file(s): 0 error(s), 0 warning(s)'
    $F2MalformedTryRun = Read-NativeChannelsWithExit 'Replacement F2 malformed try CLI fail-closed regression' $Hum @('check', $F2MalformedTry)
    $F2MalformedTryCombined = $F2MalformedTryRun.Stdout + $F2MalformedTryRun.Stderr
    # The malformed try is fail-closed: H0906 rejects the unsupported `try` shape
    # with a registered diagnostic (exit 1). The regression intent is preserved:
    # no internal authority mismatch, no panic, no runtime trap.
    if ($F2MalformedTryRun.ExitCode -ne 1) {
      throw "Replacement F2 malformed try expected exit 1 for H0906 fail-closed rejection: stdout=$($F2MalformedTryRun.Stdout) stderr=$($F2MalformedTryRun.Stderr) exit=$($F2MalformedTryRun.ExitCode)"
    }
    if (-not ($F2MalformedTryCombined -match 'error\[H0906\]')) {
      throw "Replacement F2 malformed try expected H0906 (unsupported try shape) diagnostic: stdout=$($F2MalformedTryRun.Stdout) stderr=$($F2MalformedTryRun.Stderr)"
    }
    if ($F2MalformedTryCombined.Contains('canonical_payload_authority_mismatch_v0') -or $F2MalformedTryCombined.Contains('panicked') -or $F2MalformedTryCombined.Contains('runtime trap')) {
      throw "Replacement F2 malformed try reached an internal mismatch before F3 diagnostic ownership: stdout=$($F2MalformedTryRun.Stdout) stderr=$($F2MalformedTryRun.Stderr) exit=$($F2MalformedTryRun.ExitCode)"
    }
  } finally {
    Remove-Item -LiteralPath $F2Utf8 -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $F2MalformedTry -ErrorAction SilentlyContinue
  }
  $FoundationNonAscii = Join-Path ([System.IO.Path]::GetTempPath()) "hum-10a-nonascii-$([guid]::NewGuid().ToString('N')).hum"
  try {
    $FoundationNonAsciiSource = "module temp.nonascii`n`ntask non_ascii() -> Text {`n  does:`n    return caf$([char]0x00E9)`n}`n"
    [System.IO.File]::WriteAllText($FoundationNonAscii, $FoundationNonAsciiSource, (New-Object System.Text.UTF8Encoding($false)))
    foreach ($Format in @('human', 'json')) {
      $Args = @('check')
      if ($Format -eq 'json') { $Args += '--format=json' }
      $Args += $FoundationNonAscii
      $Result = Read-NativeChannelsWithExit "Increment 10A UTF-8 unsupported expression $Format" $Hum $Args
      $Combined = $Result.Stdout + $Result.Stderr
      if ($Result.ExitCode -ne 1) { throw "Increment 10A non-ASCII unsupported expression $Format exited $($Result.ExitCode), expected 1" }
      if ([regex]::Matches($Combined, 'H0009').Count -ne 1) { throw "Increment 10A non-ASCII unsupported expression $Format did not produce exactly one H0009: $Combined" }
      if ($Combined.Contains('panicked') -or $Combined.Contains('runtime trap')) { throw "Increment 10A non-ASCII unsupported expression reached a panic or runtime trap in $Format" }
      if ($Format -eq 'json') { Assert-Json 'Increment 10A UTF-8 unsupported expression JSON' $Result.Stdout }
    }
    $NonAsciiRun = Read-NativeChannelsWithExit 'Increment 10A UTF-8 unsupported expression runtime preflight' $Hum @('run', $FoundationNonAscii, '--entry', 'non_ascii')
    $NonAsciiCombined = $NonAsciiRun.Stdout + $NonAsciiRun.Stderr
    if ($NonAsciiRun.ExitCode -ne 1 -or [regex]::Matches($NonAsciiCombined, 'H0009').Count -ne 1 -or $NonAsciiRun.Stdout -ne '' -or $NonAsciiCombined.Contains('panicked') -or $NonAsciiCombined.Contains('runtime trap')) { throw 'Increment 10A non-ASCII unsupported expression reached runtime instead of source preflight' }
  } finally {
    Remove-Item -LiteralPath $FoundationNonAscii -ErrorAction SilentlyContinue
  }
  $FoundationTextBraces = 'fixtures/foundation/pre_ar_text_braces_pass.hum'
  $FoundationStages = @(
    @{ Name = 'check'; Args = @('check') },
    @{ Name = 'resolve'; Args = @('resolve') },
    @{ Name = 'type-env'; Args = @('type-env') },
    @{ Name = 'type-check'; Args = @('type-check') },
    @{ Name = 'full-type-check'; Args = @('full-type-check') },
    @{ Name = 'effect-check'; Args = @('effect-check') },
    @{ Name = 'ownership-check'; Args = @('ownership-check') },
    @{ Name = 'resource-check'; Args = @('resource-check') },
    @{ Name = 'profile-check'; Args = @('profile-check') },
    @{ Name = 'core-preview'; Args = @('core-preview') },
    @{ Name = 'core-lower'; Args = @('core-lower') },
    @{ Name = 'core-verify'; Args = @('core-verify') },
    @{ Name = 'ir-readiness'; Args = @('ir-readiness') }
  )
  foreach ($Stage in $FoundationStages) {
    foreach ($Format in @('human', 'json')) {
      $Args = @($Stage.Args)
      if ($Format -eq 'json') { $Args += '--format=json' }
      $Args += $FoundationTextBraces
      $Result = Read-NativeChannelsWithExit "Increment 10A $($Stage.Name) $Format" $Hum $Args
      if ($Result.ExitCode -notin @(0, 1)) { throw "Increment 10A $($Stage.Name) $Format exited unexpectedly" }
      $Combined = $Result.Stdout + $Result.Stderr
      if ($Combined.Contains('H0001') -or $Combined.Contains('H0003') -or $Combined.Contains('H0004')) { throw "Increment 10A Text braces changed parser diagnostic ownership in $($Stage.Name) $Format" }
      if ($Format -eq 'json') { Assert-Json "Increment 10A $($Stage.Name) JSON" $Result.Stdout }
    }
  }
  $FoundationGraph = Read-NativeChannelsWithExit 'Increment 10A graph JSON first fresh run' $Hum @('graph', $FoundationTextBraces)
  $FoundationGraphRepeat = Read-NativeChannelsWithExit 'Increment 10A graph JSON second fresh run' $Hum @('graph', $FoundationTextBraces)
  foreach ($Observed in @($FoundationGraph, $FoundationGraphRepeat)) {
    if ($Observed.ExitCode -ne 0 -or $Observed.Stderr -ne '' -or ($Observed.Stdout + $Observed.Stderr).Contains('H0001') -or ($Observed.Stdout + $Observed.Stderr).Contains('H0003') -or ($Observed.Stdout + $Observed.Stderr).Contains('H0004')) { throw 'Increment 10A Text braces changed parser diagnostic ownership in graph JSON' }
    Assert-Json 'Increment 10A graph JSON' $Observed.Stdout
  }
  if ($FoundationGraph.Stdout -cne $FoundationGraphRepeat.Stdout -or $FoundationGraph.Stderr -cne $FoundationGraphRepeat.Stderr -or $FoundationGraph.ExitCode -ne $FoundationGraphRepeat.ExitCode) { throw 'Increment 10A graph observations are not byte-identical across fresh runs' }
  $FoundationGraphReport = $FoundationGraph.Stdout | ConvertFrom-Json
  $ExpectedFileId = 'file:fixtures/foundation/pre_ar_text_braces_pass.hum'
  $ExpectedTaskId = 'item:fixtures/foundation/pre_ar_text_braces_pass.hum:3:1:task-text_braces'
  $ExpectedDoesId = 'section:fixtures/foundation/pre_ar_text_braces_pass.hum:15:3:does'
  $ExpectedExpressionId = 'line:fixtures/foundation/pre_ar_text_braces_pass.hum:16:5'
  $GraphFile = @($FoundationGraphReport.files)
  if ($GraphFile.Count -ne 1 -or $GraphFile[0].id -ne $ExpectedFileId -or $GraphFile[0].path -ne $FoundationTextBraces) { throw 'Increment 10A graph file identity is not the exact stable source identity' }
  $GraphTask = @($GraphFile[0].items | Where-Object { $_.kind -eq 'task' -and $_.name -eq 'text_braces' })
  if ($GraphTask.Count -ne 1 -or $GraphTask[0].id -ne $ExpectedTaskId -or $GraphTask[0].span.line -ne 3 -or $GraphTask[0].span.column -ne 1) { throw 'Increment 10A graph task identity or source endpoint drifted' }
  $GraphSymbol = @($GraphFile[0].symbols | Where-Object { $_.id -eq $ExpectedTaskId })
  if ($GraphSymbol.Count -ne 1 -or $GraphSymbol[0].kind -ne 'task' -or $GraphSymbol[0].name -ne 'text_braces') { throw 'Increment 10A graph symbol does not join the exact task identity' }
  $DoesFold = @($GraphFile[0].folding_ranges | Where-Object { $_.id -eq $ExpectedDoesId })
  if ($DoesFold.Count -ne 1 -or $DoesFold[0].kind -ne 'section' -or $DoesFold[0].name -ne 'does' -or $DoesFold[0].owner.id -ne $ExpectedTaskId -or $DoesFold[0].owner.kind -ne 'task' -or $DoesFold[0].start_line -ne 15 -or $DoesFold[0].end_line -ne 16) { throw 'Increment 10A graph block relationship does not join the exact does section to its task' }
  $DoesSection = @($GraphTask[0].sections | Where-Object { $_.id -eq $ExpectedDoesId })
  if ($DoesSection.Count -ne 1 -or $DoesSection[0].name -ne 'does' -or $DoesSection[0].lines -ne 1) { throw 'Increment 10A graph does block projection is incomplete' }
  $ReturnExpression = @($DoesSection[0].line_items)
  if ($ReturnExpression.Count -ne 1 -or $ReturnExpression[0].id -ne $ExpectedExpressionId -or $ReturnExpression[0].text -ne 'return "}{"' -or $ReturnExpression[0].span.file -ne $FoundationTextBraces -or $ReturnExpression[0].span.line -ne 16 -or $ReturnExpression[0].span.column -ne 5 -or -not $ReturnExpression[0].meaningful) { throw 'Increment 10A graph expression identity, range, or block endpoint drifted' }
  $GraphObligation = @($GraphTask[0].test_obligations | Where-Object { $_.source_section -eq 'ensures' })
  $GraphPlace = @($FoundationGraphReport.predicate_place_facts | Where-Object { $_.task -eq 'text_braces' -and $_.section -eq 'ensures' })
  if ($GraphObligation.Count -ne 1 -or $GraphObligation[0].predicate_recognition_status -ne 'recognized_typed_executable_predicate_v2' -or $GraphPlace.Count -ne 1 -or $GraphPlace[0].text -ne 'result' -or $GraphPlace[0].definition_id -ne 'predicate-result:fixtures/foundation/pre_ar_text_braces_pass.hum:3:1:text_braces') { throw 'Increment 10A graph expression relationship does not retain the exact task, predicate, and result endpoints' }
  $FoundationRuntime = Read-NativeChannelsWithExit 'Increment 10A exact Text runtime first fresh run' $Hum @('run', $FoundationTextBraces)
  $FoundationRuntimeRepeat = Read-NativeChannelsWithExit 'Increment 10A exact Text runtime second fresh run' $Hum @('run', $FoundationTextBraces)
  if ($FoundationRuntime.Stdout -cne $FoundationRuntimeRepeat.Stdout -or $FoundationRuntime.Stderr -cne $FoundationRuntimeRepeat.Stderr -or $FoundationRuntime.ExitCode -ne $FoundationRuntimeRepeat.ExitCode) { throw 'Increment 10A runtime observations are not byte-identical across fresh runs' }
  $FoundationRuntimeStdout = $FoundationRuntime.Stdout.Replace([Environment]::NewLine, [string][char]10)
  $FoundationRuntimeExpected = '}{' + [char]10
  if ($FoundationRuntime.ExitCode -ne 0 -or $FoundationRuntime.Stderr -ne '' -or $FoundationRuntimeStdout -cne $FoundationRuntimeExpected -or $FoundationRuntimeRepeat.ExitCode -ne 0 -or $FoundationRuntimeRepeat.Stderr -ne '') { throw 'Increment 10A runtime did not observe exact Text brace bytes' }
  $FoundationUnclosed = 'fixtures/foundation/pre_ar_real_unclosed_block_fail.hum'
  foreach ($Format in @('human', 'json')) {
    $Args = @('check')
    if ($Format -eq 'json') { $Args += '--format=json' }
    $Args += $FoundationUnclosed
    $Result = Read-NativeChannelsWithExit "Increment 10A genuine H0004 $Format" $Hum $Args
    $Combined = $Result.Stdout + $Result.Stderr
    if ($Result.ExitCode -ne 1 -or [regex]::Matches($Combined, 'H0004').Count -ne 1 -or $Combined.Contains('H0001') -or $Combined.Contains('H0003')) { throw "Increment 10A genuine unclosed item must produce exactly H0004 in $Format" }
    if ($Format -eq 'json') { Assert-Json 'Increment 10A genuine H0004 JSON' $Result.Stdout }
  }
  $CoreBodySource = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'src/core_body.rs'))
  foreach ($ForbiddenRecognizer in @('trim_end_matches(''{'')', 'strip_suffix(''{'')', 'has_binary_operator', 'fn classify_line')) {
    if ($CoreBodySource.Contains($ForbiddenRecognizer)) { throw "Increment 10A core_body retained a competing source recognizer: $ForbiddenRecognizer" }
  }

  $VersionJson = Read-NativeOutput 'version JSON' $Hum @('version', '--format', 'json')
  Assert-Json 'version JSON' $VersionJson
  if (-not $VersionJson.Contains('"core_lower": "hum.core_lower.v0"')) { throw 'version JSON is missing hum.core_lower.v0 schema' }
  if (-not $VersionJson.Contains('"core_verify": "hum.core_verify.v0"')) { throw 'version JSON is missing hum.core_verify.v0 schema' }
  if (-not $VersionJson.Contains('"full_type_check": "hum.full_type_check.v0"')) { throw 'version JSON is missing hum.full_type_check.v0 schema' }
  if (-not $VersionJson.Contains('"effect_check": "hum.effect_check.v0"')) { throw 'version JSON is missing hum.effect_check.v0 schema' }
  if (-not $VersionJson.Contains('"ownership_check": "hum.ownership_check.v0"')) { throw 'version JSON is missing hum.ownership_check.v0 schema' }
  if (-not $VersionJson.Contains('"resource_check": "hum.resource_check.v0"')) { throw 'version JSON is missing hum.resource_check.v0 schema' }
  if (-not $VersionJson.Contains('"profile_check": "hum.profile_check.v0"')) { throw 'version JSON is missing hum.profile_check.v0 schema' }

  $ExplainJson = Read-NativeOutput 'diagnostic explain JSON' $Hum @('explain', 'H0201', '--format', 'json')
  Assert-Json 'diagnostic explain JSON' $ExplainJson

  $DiagnosticsJson = Read-NativeOutput 'diagnostic catalog JSON' $Hum @('diagnostics', '--format', 'json')
  Assert-Json 'diagnostic catalog JSON' $DiagnosticsJson
  $DiagnosticsCatalog = $DiagnosticsJson | ConvertFrom-Json
  $DiagnosticCodes = @($DiagnosticsCatalog.diagnostics | ForEach-Object { $_.code })
  $CatalogTotal = $DiagnosticsCatalog.count
  $CodeTotal = $DiagnosticCodes.Count
  $UniqueTotal = @($DiagnosticCodes | Sort-Object -Unique).Count
  if ($CatalogTotal -ne 106 -or $CodeTotal -ne 106 -or $UniqueTotal -ne 106) { throw "canonical diagnostic catalog must expose exactly 106 unique codes (found catalog=$CatalogTotal codes=$CodeTotal unique=$UniqueTotal). If a diagnostic code was added or removed, update the pinned count in Invoke-HumCompilerFrontChecks in tools/check_all.ps1." }
  $H0634CatalogRows = @($DiagnosticsCatalog.diagnostics | Where-Object { $_.code -ceq 'H0634' -and $_.title -ceq 'canonical native program layout' })
  if ($H0634CatalogRows.Count -ne 1) { throw 'Work Order 23 H0634 catalog projection drifted' }
  $H0635CatalogRows = @($DiagnosticsCatalog.diagnostics | Where-Object { $_.code -ceq 'H0635' -and $_.title -ceq 'unsupported native program feature' })
  if ($H0635CatalogRows.Count -ne 1) { throw 'Work Order 24 H0635 catalog projection drifted' }
  $H0010CatalogRows = @($DiagnosticsCatalog.diagnostics | Where-Object { $_.code -eq 'H0010' })
  if (
    $H0010CatalogRows.Count -ne 1 -or
    $H0010CatalogRows[0].title -cne 'comparison chaining is not supported' -or
    $H0010CatalogRows[0].default_severity -cne 'error'
  ) {
    throw 'Increment 10B.1b catalog must expose exactly one stable H0010 row'
  }
  $H0010ExplainJson = Read-NativeOutput 'Increment 10B.1b diagnostic explain JSON' $Hum @('explain', 'H0010', '--format', 'json')
  Assert-Json 'Increment 10B.1b diagnostic explain JSON' $H0010ExplainJson
  $H0010Explain = $H0010ExplainJson | ConvertFrom-Json
  if (
    $H0010Explain.code -cne 'H0010' -or
    $H0010Explain.title -cne 'comparison chaining is not supported' -or
    $H0010Explain.default_severity -cne 'error' -or
    $H0010Explain.explanation -cne 'One comparison uses the result of another comparison as an operand. Hum requires each comparison to be written independently.' -or
    $H0010Explain.repair -cne 'Repeat the middle operand and join the independent comparisons, for example `1 < 2 and 2 < 3`.'
  ) {
    throw 'Increment 10B.1b H0010 explanation projection drifted'
  }
  $DiagnosticCatalogSource = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'src/diagnostic_catalog.rs'))
  foreach ($RegistryEvidence in @('family_interval_failures_are_independent', 'exact_code_identity_and_ownership_failures_are_independent', 'retired_allocations_are_append_only_and_semantically_frozen', 'public_catalog_projection_rejects_every_semantic_field_mismatch', 'catalog_detail_coverage_rejects_missing_duplicate_and_unknown_rows', 'checked_documents_reject_unknown_contradictory_and_missing_projections')) {
    if (-not $DiagnosticCatalogSource.Contains($RegistryEvidence)) { throw "canonical diagnostic registry evidence was removed: $RegistryEvidence" }
  }

  Write-Host '==> Session AO registered cause identity and prior-blocker matrix'
  foreach ($EvidenceTest in @(
    'diagnostic_catalog::tests::cause_registry_rejects_every_identity_and_owner_mutation',
    'diagnostic::tests::occurrence_identity_rejects_every_registered_field_mutation',
    'diagnostic::tests::canonical_identity_rejects_valid_prefix_and_route_substitutions',
    'diagnostic::tests::collector_rejects_duplicate_emission_and_exact_prior_substitution',
    'typed_failure::tests::program_analysis_preserves_distinct_same_cause_occurrences_repeatably',
    'typed_failure::tests::missing_failure_declaration_has_one_effect_owned_occurrence',
    'full_type_check::tests::ao_full_type_consumes_exact_typed_failure_occurrences_and_defers_h0907',
    'effect_check::tests::ao_effect_owns_h0907_once_and_consumes_full_type_prior_exactly',
    'callable::tests::ao_callable_occurrences_keep_relationship_identity_and_precedence',
    'callable::tests::ao_independent_same_line_causes_keep_distinct_occurrences'
  )) {
    Invoke-ExactRustTest "Session AO evidence $EvidenceTest" $Cargo $EvidenceTest
  }

  $AoTypedPath = 'fixtures/diagnostics/session_ao_typed_failure_prior_blocker_fail.hum'
  $AoTypedHuman = Read-NativeOutputWithExit 'Session AO H0901 full type human' $Hum @('full-type-check', $AoTypedPath)
  $AoTypedJson = Read-NativeOutputWithExit 'Session AO H0901 full type JSON' $Hum @('full-type-check', '--format', 'json', $AoTypedPath)
  Assert-Json 'Session AO H0901 full type JSON' $AoTypedJson.Output
  if ($AoTypedHuman.ExitCode -ne 1 -or [regex]::Matches($AoTypedHuman.Output, 'diagnostic=H0901').Count -ne 1) { throw 'Session AO H0901 must have one full-type owner' }
  $AoTypedReport = $AoTypedJson.Output | ConvertFrom-Json
  $AoTypedRows = @($AoTypedReport.typed_items | ForEach-Object { $_.statements } | Where-Object { $_.diagnostic_code -eq 'H0901' })
  if ($AoTypedJson.ExitCode -ne 1 -or $AoTypedRows.Count -ne 1) { throw 'Session AO H0901 JSON must project one canonical occurrence' }
  $AoTypedJsonRepeat = Read-NativeOutputWithExit 'Session AO H0901 repeat JSON' $Hum @('full-type-check', '--format', 'json', $AoTypedPath)
  if ($AoTypedJson.Output -ne $AoTypedJsonRepeat.Output -or $AoTypedJson.ExitCode -ne $AoTypedJsonRepeat.ExitCode) { throw 'Session AO H0901 public bytes must be repeat-identical' }
  $AoTypedRun = Read-NativeChannelsWithExit 'Session AO H0901 runtime preflight' $Hum @('run', $AoTypedPath, '--entry', 'caller')
  if ($AoTypedRun.ExitCode -ne 2 -or $AoTypedRun.Stdout -ne '' -or [regex]::Matches($AoTypedRun.Stderr, 'error\[H0901\]').Count -ne 1 -or $AoTypedRun.Stderr.Contains('runtime trap')) { throw 'Session AO H0901 runtime must consume one canonical occurrence without executing' }

  $AoH0907Path = 'fixtures/effect_check/session_w_missing_fails_when_fail.hum'
  $AoH0907Full = Read-NativeOutputWithExit 'Session AO H0907 full-type deferral' $Hum @('full-type-check', '--format', 'json', $AoH0907Path)
  if ($AoH0907Full.ExitCode -ne 0 -or $AoH0907Full.Output.Contains('"diagnostic_code": "H0907"') -or -not $AoH0907Full.Output.Contains('accepted_typed_failure_deferred_to_effect_v0')) { throw 'Session AO H0907 must defer exactly through full type' }
  $AoH0907Effect = Read-NativeOutputWithExit 'Session AO H0907 effect owner' $Hum @('effect-check', '--format', 'json', $AoH0907Path)
  Assert-Json 'Session AO H0907 effect owner JSON' $AoH0907Effect.Output
  $AoH0907Report = $AoH0907Effect.Output | ConvertFrom-Json
  $AoH0907Rows = @($AoH0907Report.effect_items | ForEach-Object { $_.statements } | Where-Object { $_.diagnostic_code -eq 'H0907' })
  if ($AoH0907Effect.ExitCode -ne 1 -or $AoH0907Rows.Count -ne 1) { throw 'Session AO H0907 must be owned once by effect checking' }
  $AoH0907Run = Read-NativeChannelsWithExit 'Session AO H0907 runtime preflight' $Hum @('run', $AoH0907Path, '--entry', 'caller')
  if ($AoH0907Run.ExitCode -ne 2 -or $AoH0907Run.Stdout -ne '' -or [regex]::Matches($AoH0907Run.Stderr, 'error\[H0907\]').Count -ne 1 -or $AoH0907Run.Stderr.Contains('runtime trap')) { throw 'Session AO H0907 runtime must consume the effect-owned occurrence without executing' }

  $AoCallablePrior = Read-NativeOutputWithExit 'Session AO typed-failure precedence over callable' $Hum @('full-type-check', '--format', 'json', 'fixtures/diagnostics/session_ao_callable_prior_blocker_fail.hum')
  if ($AoCallablePrior.ExitCode -ne 1 -or [regex]::Matches($AoCallablePrior.Output, '"diagnostic_code": "H0901"').Count -ne 1 -or $AoCallablePrior.Output.Contains('H1401') -or $AoCallablePrior.Output.Contains('H1402')) { throw 'Session AO registered H090 precedence must suppress only the related callable cause' }

  $AoAdjacent = Read-NativeOutputWithExit 'Session AO adjacent distinct callable causes' $Hum @('full-type-check', '--format', 'json', 'fixtures/diagnostics/session_ao_adjacent_distinct_causes_fail.hum')
  Assert-Json 'Session AO adjacent distinct callable causes JSON' $AoAdjacent.Output
  $AoAdjacentFacts = @(($AoAdjacent.Output | ConvertFrom-Json).callable_facts.diagnostic_facts)
  if ($AoAdjacent.ExitCode -ne 1 -or $AoAdjacentFacts.Count -ne 3 -or @($AoAdjacentFacts | Where-Object { $_.code -eq 'H1401' }).Count -ne 2 -or @($AoAdjacentFacts | Where-Object { $_.code -eq 'H1402' }).Count -ne 1 -or @($AoAdjacentFacts.id | Sort-Object -Unique).Count -ne 3) { throw 'Session AO independent same-line causes must remain three distinct canonical occurrences' }

  $AoSameCode = Read-NativeOutputWithExit 'Session AO same-code distinct H0901 occurrences' $Hum @('full-type-check', '--format', 'json', 'fixtures/diagnostics/session_ao_same_code_distinct_occurrences_fail.hum')
  Assert-Json 'Session AO same-code distinct H0901 occurrences JSON' $AoSameCode.Output
  $AoSameRows = @(($AoSameCode.Output | ConvertFrom-Json).typed_items | ForEach-Object { $_.statements } | Where-Object { $_.diagnostic_code -eq 'H0901' })
  if ($AoSameCode.ExitCode -ne 1 -or $AoSameRows.Count -ne 2 -or $AoSameRows[0].call_span.line -eq $AoSameRows[1].call_span.line) { throw 'Session AO same code and cause must preserve two source occurrences' }

  foreach ($PublicOutput in @($AoTypedHuman.Output, $AoTypedJson.Output, $AoH0907Full.Output, $AoH0907Effect.Output, $AoCallablePrior.Output, $AoAdjacent.Output, $AoSameCode.Output)) {
    foreach ($PrivateField in @('occurrence_id', 'cause_key', 'semantic_owner', 'owning_stage', 'semantic_origin', 'relationship_route')) {
      if ($PublicOutput.Contains($PrivateField)) { throw "Session AO internal field leaked publicly: $PrivateField" }
    }
  }

  Write-Host '==> Session AQ runtime and top-level occurrence composition matrix'
  foreach ($EvidenceTest in @(
    'diagnostic::tests::session_aq_collector_order_duplicate_owner_and_replacement_matrix',
    'diagnostic_catalog::tests::session_aq_every_code_cause_owner_stage_and_precedence_has_validation',
    'tests::post_aq_real_command_app_reanalysis_composes_exactly',
    'tests::post_aq_runtime_uses_main_composed_occurrence_authority',
    'tests::session_aq_real_load_app_old_to_new_and_old_to_absence',
    'tests::session_aq_real_load_app_removal_mutation_matrix',
    'tests::session_aq_real_app_positions_prior_and_insertion_order_fail_closed',
    'tests::session_aq_capability_is_insert_only_and_exact',
    'run::tests::session_aq_static_runtime_causes_are_consumed_once_before_adapters',
    'run::tests::session_aq_execution_time_use_after_move_survivor_is_internal_invariant',
    'run::tests::session_aq_reachable_second_ownership_occurrence_is_consumed_exactly',
    'run::tests::session_aq_behavioral_legacy_classifier_witness_fails_wrong_occurrence',
    'run::tests::session_aq_runtime_producer_substitutions_fail_closed',
    'ownership_check::tests::runtime_h0801_blocker_carries_structured_producer_facts',
    'run::tests::session_aq_same_code_and_app_scope_occurrences_remain_exact',
    'run::tests::callable_preflight_rejects_before_output_adapter',
    'run::tests::reachable_predicate_preflight_precedes_output_adapter',
    'run::tests::divide_zero_fails_needs_with_caller_blame',
    'run::tests::wrong_add_fixture_fails_ensures_with_task_blame'
  )) {
    Invoke-ExactRustTest "Session AQ evidence $EvidenceTest" $Cargo $EvidenceTest
  }

  $AqTypedPath = 'fixtures/diagnostics/session_aq_static_runtime_shared_cause_fail.hum'
  $AqTypedRun = Read-NativeChannelsWithExit 'Session AQ shared typed-failure runtime' $Hum @('run', '--entry', 'typed_failure_probe', $AqTypedPath)
  if ($AqTypedRun.ExitCode -ne 2 -or $AqTypedRun.Stdout -ne '' -or [regex]::Matches($AqTypedRun.Stderr, 'error\[H0901\]').Count -ne 1 -or $AqTypedRun.Stderr.Contains('runtime trap')) { throw 'Session AQ typed-failure runtime must consume one static occurrence before adapters' }
  $AqTypedRepeat = Read-NativeChannelsWithExit 'Session AQ shared typed-failure runtime repeat' $Hum @('run', '--entry', 'typed_failure_probe', $AqTypedPath)
  if ($AqTypedRun.ExitCode -ne $AqTypedRepeat.ExitCode -or $AqTypedRun.Stdout -ne $AqTypedRepeat.Stdout -or $AqTypedRun.Stderr -ne $AqTypedRepeat.Stderr) { throw 'Session AQ typed-failure runtime bytes must be identical across fresh executions' }

  $AqOwnershipPath = 'fixtures/diagnostics/session_aq_static_runtime_shared_ownership_fail.hum'
  $AqOwnershipRun = Read-NativeChannelsWithExit 'Session AQ shared ownership runtime' $Hum @('run', '--entry', 'ownership_probe', $AqOwnershipPath)
  if ($AqOwnershipRun.ExitCode -ne 2 -or $AqOwnershipRun.Stdout -ne '' -or [regex]::Matches($AqOwnershipRun.Stderr, 'error\[H0801\]').Count -ne 1 -or [regex]::Matches($AqOwnershipRun.Stderr, 'runtime trap: H0801').Count -ne 1) { throw 'Session AQ ownership runtime must preserve one shared occurrence and its existing runtime channel' }
  $AqOwnershipExpected = @(
    "$AqOwnershipPath`:12:5: error[H0801]: value ``value`` was used after it was moved",
    "  help: Fix task ``ownership_probe``: ``value`` moved at $AqOwnershipPath`:11:5; use it before that move or create a fresh owned value.",
    'runtime trap: H0801 use after move'
  ) -join "`n"
  if ($AqOwnershipRun.Stderr.Replace(([string][char]13 + [string][char]10), [string][char]10).TrimEnd() -ne $AqOwnershipExpected) { throw 'Session AQ H0801 sealed runtime projection changed' }
  $AqOwnershipRepeat = Read-NativeChannelsWithExit 'Session AQ shared ownership runtime repeat' $Hum @('run', '--entry', 'ownership_probe', $AqOwnershipPath)
  if ($AqOwnershipRun.ExitCode -ne $AqOwnershipRepeat.ExitCode -or $AqOwnershipRun.Stdout -ne $AqOwnershipRepeat.Stdout -or $AqOwnershipRun.Stderr -ne $AqOwnershipRepeat.Stderr) { throw 'Session AQ ownership runtime bytes must be identical across fresh executions' }

  $AqSecondOwnershipPath = 'fixtures/diagnostics/session_aq_reachable_second_ownership_occurrence_fail.hum'
  $AqSecondOwnershipRun = Read-NativeChannelsWithExit 'Session AQ exact reachable second ownership occurrence' $Hum @('run', '--allow', 'stdout.write', $AqSecondOwnershipPath)
  if ($AqSecondOwnershipRun.ExitCode -ne 2 -or $AqSecondOwnershipRun.Stdout -ne '' -or [regex]::Matches($AqSecondOwnershipRun.Stderr, 'error\[H0801\]').Count -ne 1 -or [regex]::Matches($AqSecondOwnershipRun.Stderr, 'runtime trap: H0801').Count -ne 1 -or -not $AqSecondOwnershipRun.Stderr.Contains("$AqSecondOwnershipPath`:40:7")) { throw 'Session AQ runtime must consume only the exact reachable second ownership occurrence before output' }
  $AqSecondOwnershipExpected = @(
    "$AqSecondOwnershipPath`:40:7: error[H0801]: value ``second`` was used after it was moved",
    "  help: Fix task ``reachable_second``: ``second`` moved at $AqSecondOwnershipPath`:38:7; use it before that move or create a fresh owned value.",
    'runtime trap: H0801 use after move'
  ) -join "`n"
  if ($AqSecondOwnershipRun.Stderr.Replace(([string][char]13 + [string][char]10), [string][char]10).TrimEnd() -ne $AqSecondOwnershipExpected) { throw 'Session AQ reachable H0801 projection or runtime channel changed' }
  $AqSecondOwnershipRepeat = Read-NativeChannelsWithExit 'Session AQ exact reachable second ownership occurrence repeat' $Hum @('run', '--allow', 'stdout.write', $AqSecondOwnershipPath)
  if ($AqSecondOwnershipRun.ExitCode -ne $AqSecondOwnershipRepeat.ExitCode -or $AqSecondOwnershipRun.Stdout -ne $AqSecondOwnershipRepeat.Stdout -or $AqSecondOwnershipRun.Stderr -ne $AqSecondOwnershipRepeat.Stderr) { throw 'Session AQ reachable second ownership bytes must be identical across fresh executions' }

  $AqSameCodePath = 'fixtures/diagnostics/session_aq_same_code_distinct_occurrences_fail.hum'
  $AqSameCode = Read-NativeOutputWithExit 'Session AQ same-code occurrence JSON' $Hum @('full-type-check', '--format', 'json', $AqSameCodePath)
  Assert-Json 'Session AQ same-code occurrence JSON' $AqSameCode.Output
  $AqSameRows = @(($AqSameCode.Output | ConvertFrom-Json).typed_items | ForEach-Object { $_.statements } | Where-Object { $_.diagnostic_code -eq 'H0901' })
  if ($AqSameCode.ExitCode -ne 1 -or $AqSameRows.Count -ne 2 -or $AqSameRows[0].call_span.line -ge $AqSameRows[1].call_span.line) { throw 'Session AQ same-code occurrences must remain distinct in semantic source order' }
  $AqSameCodeRepeat = Read-NativeOutputWithExit 'Session AQ same-code occurrence JSON repeat' $Hum @('full-type-check', '--format', 'json', $AqSameCodePath)
  if ($AqSameCode.ExitCode -ne $AqSameCodeRepeat.ExitCode -or $AqSameCode.Output -ne $AqSameCodeRepeat.Output) { throw 'Session AQ same-code JSON must be byte-identical across fresh executions' }

  $AqAppPath = 'fixtures/diagnostics/session_aq_app_scope_reanalysis_fail.hum'
  $AqApp = Read-NativeChannelsWithExit 'Session AQ app capability scope' $Hum @('run', $AqAppPath)
  if ($AqApp.ExitCode -ne 1 -or $AqApp.Stdout -ne '' -or [regex]::Matches($AqApp.Stderr, 'error\[H0621\]').Count -ne 1) { throw 'Session AQ app scope must preserve one canonical capability diagnostic' }
  $AqAppRepeat = Read-NativeChannelsWithExit 'Session AQ app capability scope repeat' $Hum @('run', $AqAppPath)
  if ($AqApp.ExitCode -ne $AqAppRepeat.ExitCode -or $AqApp.Stdout -ne $AqAppRepeat.Stdout -or $AqApp.Stderr -ne $AqAppRepeat.Stderr) { throw 'Session AQ app scope output must be byte-identical across fresh executions' }

  $AqFixturePaths = @(
    'fixtures/diagnostics/session_aq_app_scope_reanalysis_fail.hum',
    'fixtures/diagnostics/session_aq_reachable_second_ownership_occurrence_fail.hum',
    'fixtures/diagnostics/session_aq_same_code_distinct_occurrences_fail.hum',
    'fixtures/diagnostics/session_aq_static_runtime_shared_cause_fail.hum',
    'fixtures/diagnostics/session_aq_static_runtime_shared_ownership_fail.hum'
  )
  $AqSurfaceMatrix = @(
    @{ Name = 'check human'; Args = @('check'); Json = $false },
    @{ Name = 'check JSON'; Args = @('check', '--format=json'); Json = $true },
    @{ Name = 'resolve human'; Args = @('resolve'); Json = $false },
    @{ Name = 'resolve JSON'; Args = @('resolve', '--format=json'); Json = $true },
    @{ Name = 'type-env human'; Args = @('type-env'); Json = $false },
    @{ Name = 'type-env JSON'; Args = @('type-env', '--format=json'); Json = $true },
    @{ Name = 'type-check human'; Args = @('type-check'); Json = $false },
    @{ Name = 'type-check JSON'; Args = @('type-check', '--format=json'); Json = $true },
    @{ Name = 'full-type-check human'; Args = @('full-type-check'); Json = $false },
    @{ Name = 'full-type-check JSON'; Args = @('full-type-check', '--format=json'); Json = $true },
    @{ Name = 'effect-check human'; Args = @('effect-check'); Json = $false },
    @{ Name = 'effect-check JSON'; Args = @('effect-check', '--format=json'); Json = $true },
    @{ Name = 'ownership-check human'; Args = @('ownership-check'); Json = $false },
    @{ Name = 'ownership-check JSON'; Args = @('ownership-check', '--format=json'); Json = $true },
    @{ Name = 'resource-check human'; Args = @('resource-check'); Json = $false },
    @{ Name = 'resource-check JSON'; Args = @('resource-check', '--format=json'); Json = $true },
    @{ Name = 'profile-check human'; Args = @('profile-check'); Json = $false },
    @{ Name = 'profile-check JSON'; Args = @('profile-check', '--format=json'); Json = $true },
    @{ Name = 'core-preview human'; Args = @('core-preview'); Json = $false },
    @{ Name = 'core-preview JSON'; Args = @('core-preview', '--format=json'); Json = $true },
    @{ Name = 'core-lower human'; Args = @('core-lower'); Json = $false },
    @{ Name = 'core-lower JSON'; Args = @('core-lower', '--format=json'); Json = $true },
    @{ Name = 'core-verify human'; Args = @('core-verify'); Json = $false },
    @{ Name = 'core-verify JSON'; Args = @('core-verify', '--format=json'); Json = $true },
    @{ Name = 'graph'; Args = @('graph'); Json = $true },
    @{ Name = 'ir-readiness human'; Args = @('ir-readiness'); Json = $false },
    @{ Name = 'ir-readiness JSON'; Args = @('ir-readiness', '--format=json'); Json = $true }
  )
  foreach ($AqFixture in $AqFixturePaths) {
    foreach ($AqSurface in $AqSurfaceMatrix) {
      $AqArgs = @($AqSurface.Args) + @($AqFixture)
      $AqFirst = Read-NativeChannelsWithExit "Session AQ $($AqSurface.Name) $AqFixture" $Hum $AqArgs
      $AqSecond = Read-NativeChannelsWithExit "Session AQ repeat $($AqSurface.Name) $AqFixture" $Hum $AqArgs
      if ($AqFirst.ExitCode -notin @(0, 1) -or $AqFirst.ExitCode -ne $AqSecond.ExitCode -or $AqFirst.Stdout -cne $AqSecond.Stdout -or $AqFirst.Stderr -cne $AqSecond.Stderr) { throw "Session AQ cross-surface output changed or failed: $($AqSurface.Name) $AqFixture" }
      if ($AqSurface.Json) { Assert-Json "Session AQ $($AqSurface.Name) $AqFixture" $AqFirst.Stdout }
      $AqCombinedOutput = $AqFirst.Stdout + $AqFirst.Stderr
      foreach ($PrivateField in @('occurrence_id', 'cause_key', 'owning_stage', 'relationship_route')) {
        if ($AqCombinedOutput.Contains($PrivateField)) { throw "Session AQ cross-surface internal field leaked: $PrivateField in $($AqSurface.Name) $AqFixture" }
      }
    }
  }

  foreach ($PublicOutput in @($AqTypedRun.Stderr, $AqOwnershipRun.Stderr, $AqSameCode.Output, $AqApp.Stderr)) {
    foreach ($PrivateField in @('occurrence_id', 'cause_key', 'semantic_owner', 'owning_stage', 'semantic_origin', 'relationship_route')) {
      if ($PublicOutput.Contains($PrivateField)) { throw "Session AQ internal field leaked publicly: $PrivateField" }
    }
  }

  function Assert-AqRustProductionSourceContract {
    $Probe = Join-Path ([System.IO.Path]::GetTempPath()) ("hum-aq-production-source-{0}.rs" -f [guid]::NewGuid().ToString('N'))
    try {
      $SingleBackslash = [string][char]92
      $FormerBackslash = '\\'
      if ($SingleBackslash.Length -ne 1 -or [int][char]$SingleBackslash -ne 92 -or $FormerBackslash.Length -ne 2) { throw 'Session AQ exact single-backslash control drifted' }
      foreach ($Case in @(
        @{ Name = 'private LF'; NewLine = "`n"; Header = 'mod tests {' },
        @{ Name = 'public(crate) LF'; NewLine = "`n"; Header = 'pub(crate) mod tests {' },
        @{ Name = 'private CRLF'; NewLine = ([string][char]13 + [char]10); Header = 'mod tests {' },
        @{ Name = 'public(crate) CRLF'; NewLine = ([string][char]13 + [char]10); Header = 'pub(crate) mod tests {' }
      )) {
        $Prefix = 'fn production_anchor() {}' + $Case.NewLine
        $ProbeSource = $Prefix + '#[cfg(test)]' + $Case.NewLine + $Case.Header + $Case.NewLine + '    fn nested() {' + $Case.NewLine + '        if true { }' + $Case.NewLine + '    }' + $Case.NewLine + '    const STRING_BRACES: &str = "{ inert }";' + $Case.NewLine + "    const CHARACTER_BRACE: char = '}';" + $Case.NewLine + '    const RAW_BRACES: &str = r#"{ inert raw }"#;' + $Case.NewLine + '    /* { inert comment } */' + $Case.NewLine + '    const TEST_ONLY_SENTINEL: &str = "excluded";' + $Case.NewLine + '}' + $Case.NewLine + '   ' + $Case.NewLine + '// trailing line comment' + $Case.NewLine + '/* trailing /* nested */ block comment */' + $Case.NewLine
        [System.IO.File]::WriteAllText($Probe, $ProbeSource)
        $Production = Get-AqRustProductionSource $Probe
        if (-not [string]::Equals($Production, $Prefix, [System.StringComparison]::Ordinal) -or $Production.Contains('TEST_ONLY_SENTINEL')) { throw "Session AQ $($Case.Name) terminal test extraction drifted" }
      }
      [System.IO.File]::WriteAllText($Probe, '')
      if ((Get-AqRustProductionSource $Probe).Length -ne 0) { throw 'Session AQ zero-length source must remain byte-equivalent' }
      $NoModuleSource = "#[cfg(test)]`nfn item_level_test_probe() {}`nfn production_anchor() {}`n"
      [System.IO.File]::WriteAllText($Probe, $NoModuleSource)
      if (-not [string]::Equals((Get-AqRustProductionSource $Probe), $NoModuleSource, [System.StringComparison]::Ordinal)) { throw 'Session AQ source without a terminal test module must remain byte-equivalent' }
      $AttributedPrefix = (@(
        '#[cfg(test)]', 'const ITEM_PROBE: i32 = 1;', 'struct Holder {', '    #[cfg(test)]', '    field_probe: i32,', '}',
        'impl Holder {', '    #[cfg(test)]', '    fn method_probe() {}', '}', '#[cfg(test)]', 'fn function_probe() {}', 'fn production_anchor() {}', ''
      )) -join "`n"
      [System.IO.File]::WriteAllText($Probe, $AttributedPrefix + "#[cfg(test)]`npub(crate) mod tests {`n    const TEST_ONLY_SENTINEL: i32 = 1;`n}`n")
      if (-not [string]::Equals((Get-AqRustProductionSource $Probe), $AttributedPrefix, [System.StringComparison]::Ordinal)) { throw 'Session AQ field, function, method, and item cfg(test) attributes before terminal tests must survive byte-exactly' }
      $DecoySource = (@(
        'fn nested_scope() {', '#[cfg(test)]', 'mod tests {', '}', '}',
        '    #[cfg(test)]', '    mod tests {', '    }',
        '/*', '#[cfg(test)]', 'mod tests {', '}', '*/',
        'const STRING_DECOY: &str = "', '#[cfg(test)]', 'mod tests {', '}', '";',
        'const RAW_DECOY: &str = r#"', '#[cfg(test)]', 'pub(crate) mod tests {', '}', '"#;',
        '#[cfg(test)]', 'pub mod tests {}', '#[cfg(test)]', 'pub(super) mod tests {}',
        '#[cfg(test)]', 'pub(in crate) mod tests {}', '#[cfg(test)]', 'mod renamed {}',
        '#[cfg(any(test))]', 'mod tests {}', 'fn production_anchor() {}', ''
      )) -join "`n"
      [System.IO.File]::WriteAllText($Probe, $DecoySource)
      if (-not [string]::Equals((Get-AqRustProductionSource $Probe), $DecoySource, [System.StringComparison]::Ordinal)) { throw 'Session AQ nested, indented, comment, string, raw-string, visibility, name, or attribute decoy truncated production source' }
      foreach ($Case in @(
        @{ Name = 'private escaped-string LF'; NewLine = "`n"; Header = 'mod tests {' },
        @{ Name = 'public(crate) escaped-string LF'; NewLine = "`n"; Header = 'pub(crate) mod tests {' },
        @{ Name = 'private escaped-string CRLF'; NewLine = ([string][char]13 + [char]10); Header = 'mod tests {' },
        @{ Name = 'public(crate) escaped-string CRLF'; NewLine = ([string][char]13 + [char]10); Header = 'pub(crate) mod tests {' }
      )) {
        $EscapedPrefix = 'const ESCAPED_DECOY: &str = "quote \' + '"' + $Case.NewLine + '#[cfg(test)]' + $Case.NewLine + $Case.Header + $Case.NewLine + '}' + $Case.NewLine + 'tail";' + $Case.NewLine + 'const ESCAPED_BACKSLASHES: &str = "slashes \\\\";' + $Case.NewLine + "const ESCAPED_QUOTE: char = '\'';" + $Case.NewLine + "const ESCAPED_BACKSLASH: char = '\\';" + $Case.NewLine + 'fn escaped_production_anchor() {}' + $Case.NewLine
        $EscapedDecoySource = $EscapedPrefix + '#[cfg(test)]' + $Case.NewLine + 'pub(crate) mod tests {' + $Case.NewLine + '    const TEST_ONLY_SENTINEL: i32 = 1;' + $Case.NewLine + '}' + $Case.NewLine
        [System.IO.File]::WriteAllText($Probe, $EscapedDecoySource)
        if (-not [string]::Equals((Get-AqRustProductionSource $Probe), $EscapedPrefix, [System.StringComparison]::Ordinal)) { throw "Session AQ $($Case.Name) decoy escaped the ordinary-string mask" }
      }
      $EscapedQuoteIndex = $EscapedDecoySource.IndexOf($SingleBackslash + '"', [System.StringComparison]::Ordinal)
      if ($EscapedQuoteIndex -lt 0 -or $EscapedDecoySource[$EscapedQuoteIndex] -eq $FormerBackslash -or -not [regex]::IsMatch($EscapedDecoySource.Substring($EscapedQuoteIndex + 2), '(?m)^#\[cfg\(test\)\]\r?\npub\(crate\) mod tests[ \t]*\{')) { throw 'Session AQ former two-character backslash corruption control was not initialized' }
      $NonTerminalFunctionSource = "#[cfg(test)]`nmod tests {}`nfn production_after_tests() {}`n"
      foreach ($Case in @(
        @{ Name = 'function'; Source = $NonTerminalFunctionSource },
        @{ Name = 'const'; Source = "#[cfg(test)]`npub(crate) mod tests {}`nconst PRODUCTION_AFTER_TESTS: i32 = 1;`n" },
        @{ Name = 'attribute and item'; Source = "#[cfg(test)]`nmod tests {}`n#[inline]`nfn attributed_production_after_tests() {}`n" },
        @{ Name = 'macro'; Source = "#[cfg(test)]`npub(crate) mod tests {}`nproduction_after_tests!();`n" },
        @{ Name = 'second nonterminal module'; Source = "#[cfg(test)]`nmod tests {}`n#[cfg(test)]`npub(crate) mod tests {}`nfn production_after_both() {}`n" }
      )) {
        [System.IO.File]::WriteAllText($Probe, $Case.Source)
        if (-not [string]::Equals((Get-AqRustProductionSource $Probe), $Case.Source, [System.StringComparison]::Ordinal)) { throw "Session AQ test module followed by $($Case.Name) must retain the complete source" }
      }
      $FormerTerminalityMatch = [regex]::Match($NonTerminalFunctionSource, '(?m)^#\[cfg\(test\)\]\r?\nmod tests[ \t]*\{')
      $FormerTerminalityProduction = if ($FormerTerminalityMatch.Success) { $NonTerminalFunctionSource.Substring(0, $FormerTerminalityMatch.Index) } else { $NonTerminalFunctionSource }
      if (-not $FormerTerminalityMatch.Success -or $FormerTerminalityProduction.Contains('production_after_tests')) { throw 'Session AQ removed-terminality corruption control was not initialized' }
      $UnclosedSource = "#[cfg(test)]`npub(crate) mod tests {`n    fn nested() {}`n"
      [System.IO.File]::WriteAllText($Probe, $UnclosedSource)
      if (-not [string]::Equals((Get-AqRustProductionSource $Probe), $UnclosedSource, [System.StringComparison]::Ordinal)) { throw 'Session AQ unclosed recognized test module must retain the complete source' }
      $CrLf = [string][char]13 + [char]10
      $MacroCases = @(
        @{ Name = 'parenthesized'; Source = "macro_call!(`n#[cfg(test)]`nmod tests {`n    const MACRO_SENTINEL: i32 = 1;`n}`n);`nfn production_after_macro() {}`n" },
        @{ Name = 'parenthesized CRLF'; Source = 'macro_call!(' + $CrLf + '#[cfg(test)]' + $CrLf + 'mod tests {' + $CrLf + '    const MACRO_SENTINEL: i32 = 1;' + $CrLf + '}' + $CrLf + ');' + $CrLf + 'fn production_after_macro() {}' + $CrLf },
        @{ Name = 'bracketed'; Source = "macro_call![`n#[cfg(test)]`npub(crate) mod tests {`n    const MACRO_SENTINEL: i32 = 1;`n}`n];`nfn production_after_macro() {}`n" },
        @{ Name = 'bracketed CRLF'; Source = 'macro_call![' + $CrLf + '#[cfg(test)]' + $CrLf + 'pub(crate) mod tests {' + $CrLf + '    const MACRO_SENTINEL: i32 = 1;' + $CrLf + '}' + $CrLf + '];' + $CrLf + 'fn production_after_macro() {}' + $CrLf },
        @{ Name = 'braced'; Source = "macro_call! {`n#[cfg(test)]`nmod tests {`n    const MACRO_SENTINEL: i32 = 1;`n}`n}`nfn production_after_macro() {}`n" }
      )
      foreach ($Case in $MacroCases) {
        [System.IO.File]::WriteAllText($Probe, $Case.Source)
        if (-not [string]::Equals((Get-AqRustProductionSource $Probe), $Case.Source, [System.StringComparison]::Ordinal)) { throw "Session AQ $($Case.Name) macro-contained header must retain the complete source" }
      }
      $MacroOnlySource = "macro_call!(`n#[cfg(test)]`nmod tests {`n    const MACRO_ONLY_SENTINEL: i32 = 1;`n}`n);`n"
      [System.IO.File]::WriteAllText($Probe, $MacroOnlySource)
      if (-not [string]::Equals((Get-AqRustProductionSource $Probe), $MacroOnlySource, [System.StringComparison]::Ordinal)) { throw 'Session AQ macro-only source must remain byte-equivalent' }
      $MacroThenTerminalPrefix = "macro_call![`n#[cfg(test)]`nmod tests {`n    const MACRO_SENTINEL: i32 = 1;`n}`n];`nfn production_after_macro() {}`n"
      $MacroThenTerminalSource = $MacroThenTerminalPrefix + "#[cfg(test)]`npub(crate) mod tests {`n    const REAL_TEST_SENTINEL: i32 = 1;`n}`n"
      [System.IO.File]::WriteAllText($Probe, $MacroThenTerminalSource)
      if (-not [string]::Equals((Get-AqRustProductionSource $Probe), $MacroThenTerminalPrefix, [System.StringComparison]::Ordinal)) { throw 'Session AQ macro decoy before a real terminal module must strip only the real terminal module' }
      $DuplicateTerminalPrefix = "#[cfg(test)]`nmod tests {}`nfn production_between_tests() {}`n"
      $DuplicateTerminalSource = $DuplicateTerminalPrefix + "#[cfg(test)]`npub(crate) mod tests {`n    const FINAL_TEST_SENTINEL: i32 = 1;`n}`n"
      [System.IO.File]::WriteAllText($Probe, $DuplicateTerminalSource)
      if (-not [string]::Equals((Get-AqRustProductionSource $Probe), $DuplicateTerminalPrefix, [System.StringComparison]::Ordinal)) { throw 'Session AQ an earlier nonterminal candidate must not discard following production before the proven terminal module' }
      $FormerTopLevelMatches = @([regex]::Matches($MacroThenTerminalSource, '(?m)^#\[cfg\(test\)\]\r?\n(?:mod tests|pub\(crate\) mod tests)[ \t]*\{'))
      $FormerTopLevelCount = 0
      foreach ($FormerTopLevelMatch in $FormerTopLevelMatches) {
        $FormerPrefix = $MacroThenTerminalSource.Substring(0, $FormerTopLevelMatch.Index)
        $FormerBraceDepth = ([regex]::Matches($FormerPrefix, '\{').Count - [regex]::Matches($FormerPrefix, '\}').Count)
        if ($FormerBraceDepth -eq 0) { $FormerTopLevelCount++ }
      }
      if ($FormerTopLevelCount -ne 2) { throw 'Session AQ removed global top-level-brace selection corruption control was not initialized' }
      $RunSource = [System.IO.File]::ReadAllText((Resolve-Path 'src/run.rs'))
      $RunProduction = Get-AqRustProductionSource 'src/run.rs'
      $Survivor = 'session_aq_execution_time_use_after_move_survivor_is_internal_invariant'
      if (-not $RunProduction.Contains('run_program_with_occurrences_and_file_adapters') -or -not $RunProduction.Contains('fn location(span: &Span)') -or $RunProduction.Contains($Survivor)) { throw 'Session AQ current run.rs extraction lost a production anchor or retained the test-only survivor' }
      $PrivateOnlyMatches = @([regex]::Matches($RunSource, '(?m)^#\[cfg\(test\)\]\r?\nmod tests[ \t]*\{'))
      $PrivateOnlyProduction = if ($PrivateOnlyMatches.Count -eq 0) { $RunSource } else { $RunSource.Substring(0, $PrivateOnlyMatches[0].Index) }
      if (-not $PrivateOnlyProduction.Contains($Survivor)) { throw 'Session AQ private-only corruption control was not initialized against current pub(crate) run.rs tests' }
    } finally {
      if (Test-Path -LiteralPath $Probe) { Remove-Item -LiteralPath $Probe -Force }
    }
  }
  Assert-AqRustProductionSourceContract
  . Assert-HumF4CoreSourceAudit

  Invoke-HumCompilerPrivacyChecks $Cargo

  Write-Host '==> Increment 10B.1b audit_h0010_production_dataflow (bounded defense-in-depth source audit)'
  if (
    [regex]::Matches($F4ParserProduction, 'DiagnosticCode::CHAINED_COMPARISON_NOT_SUPPORTED').Count -ne 1 -or
    [regex]::Matches($F4ParserProduction, 'DiagnosticCauseKey::producer_owned\(179\)').Count -ne 1
  ) {
    throw 'Increment 10B.1b H0010 code and cause must be constructed exactly once in the parser producer'
  }
  foreach ($Entry in $F4ProductionSources.GetEnumerator()) {
    if ($Entry.Key -in @('src/parser.rs', 'src/diagnostic_catalog.rs')) {
      continue
    }
    if (
      $Entry.Value.Contains('DiagnosticCode::CHAINED_COMPARISON_NOT_SUPPORTED') -or
      $Entry.Value.Contains('chained_comparison_not_supported_v0') -or
      $Entry.Value.Contains('DiagnosticCauseKey::producer_owned(179)')
    ) {
      throw "Increment 10B.1b direct H0010 construction escaped the parser visitor: $($Entry.Key)"
    }
  }
  $H0010VisitorStart = $F4ParserProduction.IndexOf('struct ValidatedCanonicalOccurrence')
  $H0010VisitorEnd = $F4ParserProduction.IndexOf('fn validate_occurrence_seal_inner', $H0010VisitorStart)
  if ($H0010VisitorStart -lt 0 -or $H0010VisitorEnd -le $H0010VisitorStart) {
    throw 'Increment 10B.1b typed canonical visitor slice could not be located'
  }
  $H0010VisitorSlice = $F4ParserProduction.Substring($H0010VisitorStart, $H0010VisitorEnd - $H0010VisitorStart)
  if (
    -not [regex]::IsMatch($H0010VisitorSlice, 'fn chained_comparison_sites\s*\(\s*seal:\s*&CanonicalOccurrenceSeal') -or
    -not $H0010VisitorSlice.Contains('validate_occurrence_seal(seal)?;') -or
    -not $H0010VisitorSlice.Contains('retained_authority: &seal.authority') -or
    -not $H0010VisitorSlice.Contains('retained_payload_authority: &seal.payload_authority')
  ) {
    throw 'Increment 10B.1b visitor lost its validated sealed-occurrence and separate retained-authority boundary'
  }
  foreach ($ForbiddenHelper in @(
    'parse_source(',
    'parse_canonical_expression(',
    'canonical_expression_build(',
    'render_expression(',
    'render_canonical',
    '.split(',
    '.split_once(',
    '.lines(',
    '.trim('
  )) {
    if ($H0010VisitorSlice.Contains($ForbiddenHelper)) {
      throw "Increment 10B.1b typed visitor must not scan, render, split, or reparse source text: $ForbiddenHelper"
    }
  }
  if ([regex]::Matches($F4ParserProduction, 'self\.retain_validated_occurrence\(seal\);').Count -ne 2) {
    throw 'Increment 10B.1b every body and Predicate occurrence must use the one validated H0010 visitor'
  }
  foreach ($RequiredEvidence in @(
    'recursive_h0010_consumer_is_complete_and_load_bearing',
    'h0010_sealed_corruption_and_authority_substitution_fail_closed',
    '("nested-left", "(1 < 2 < 3) and true")',
    '("nested-right", "true and (1 < 2 < 3)")',
    '("call", "choose(1 < 2 < 3)")',
    '("list", "[1 < 2 < 3]")',
    '("record", "Pair { value: 1 < 2 < 3 }")',
    '("permission", "borrow 1 < 2 < 3")',
    '("try", "try choose(1 < 2 < 3)")',
    '("independent", "1 < 2 and 2 < 3")',
    '("comparison-text", "\"1 < 2 < 3\"")',
    'nested comparison node',
    'operator token',
    'child role',
    'delimiter depth',
    'occurrence identity',
    'retained authority route'
  )) {
    if (-not $F4ParserTestSource.Contains($RequiredEvidence)) {
      throw "Increment 10B.1b load-bearing canonical-tree evidence was removed: $RequiredEvidence"
    }
  }
  $AqMainProduction = Get-AqRustProductionSource 'src/main.rs'
  $AqRunProduction = Get-AqRustProductionSource 'src/run.rs'
  $AqAppProduction = Get-AqRustProductionSource 'src/app_entry.rs'
  $AqCapabilityProduction = Get-AqRustProductionSource 'src/capability_root.rs'
  $AqDiagnosticProduction = Get-AqRustProductionSource 'src/diagnostic.rs'
  $AqOwnershipProduction = Get-AqRustProductionSource 'src/ownership_check.rs'
  if (-not $AqRunProduction.Contains('run_program_with_occurrences_and_file_adapters') -or -not $AqRunProduction.Contains('fn location(span: &Span)') -or $AqRunProduction.Contains('session_aq_execution_time_use_after_move_survivor_is_internal_invariant')) { throw 'Session AQ production-source extraction truncated at a field- or method-level cfg(test) attribute or retained the terminal test module' }
  foreach ($ForbiddenRuntimeH0801 in @(
    '\bDiagnosticCode\s*::\s*USE_AFTER_MOVE\b',
    '\bUSE_AFTER_MOVE\b',
    'DiagnosticCauseKey\s*::\s*producer_owned\s*\(\s*110\s*\)',
    'value_used_after_move_v0',
    '"H0801"'
  )) {
    if ([regex]::IsMatch($AqRunProduction, $ForbiddenRuntimeH0801)) { throw "Session AQ runtime production directly reconstructs or selects H0801: $ForbiddenRuntimeH0801" }
  }
  foreach ($ForbiddenClassifier in @('is_app_entry_diagnostic', 'is_app_entry_code', 'is_capability_diagnostic', 'is_capability_code', 'diagnostics.retain(|diagnostic|', 'message.starts_with("H', 'consume_first_owned_origin', 'consume_first_owned_origin_prefix', 'consume_matching_projection', 'consume_matching_projection_any_owner', 'consume_first_owned_stage')) {
    if ($AqMainProduction.Contains($ForbiddenClassifier) -or $AqRunProduction.Contains($ForbiddenClassifier) -or $AqAppProduction.Contains($ForbiddenClassifier) -or $AqCapabilityProduction.Contains($ForbiddenClassifier) -or $AqDiagnosticProduction.Contains($ForbiddenClassifier) -or $AqOwnershipProduction.Contains($ForbiddenClassifier)) { throw "Session AQ superseded production classifier remains: $ForbiddenClassifier" }
  }
  foreach ($RequiredTransport in @('remove_reanalyzed_projection', 'remove_loaded_app_projections', 'insert_capability_projections', 'ReanalysisProducer', 'runtime_diagnostic_occurrences', 'run_program_with_occurrences_and_adapters', 'consume_exact', 'emit_exact_occurrences', 'runtime_use_after_move_blockers', 'OwnershipRuntimeBlocker')) {
    if (-not ($AqMainProduction + $AqRunProduction + $AqDiagnosticProduction + $AqOwnershipProduction).Contains($RequiredTransport)) { throw "Session AQ canonical transport evidence is missing: $RequiredTransport" }
  }
  $AqCapabilityInsertionSignature = [regex]::Match($AqMainProduction, '(?s)fn insert_capability_projections\((.*?)\)\s*->')
  if (-not $AqCapabilityInsertionSignature.Success -or $AqCapabilityInsertionSignature.Groups[1].Value.Contains('ReanalyzableProjection') -or $AqCapabilityInsertionSignature.Groups[1].Value.Contains('BTreeMap')) { throw 'Session AQ capability insertion must remain structurally unable to create an authoritative-old ledger entry' }
  if ([regex]::Matches($AqMainProduction, 'producer:\s*ReanalysisProducer::AppEntry').Count -ne 1 -or [regex]::Matches($AqMainProduction, 'producer:\s*ReanalysisProducer::CapabilityRoot').Count -ne 0) { throw 'Session AQ production ledger must classify only real per-file app authorities as removable old projections' }
  $AqRawProduction = @()
  foreach ($SourceFile in Get-HumRepoRustSources) {
    if ($SourceFile.RepoRelativePath -eq 'src/diagnostic_catalog.rs') { continue }
    $Production = Get-AqRustProductionSource $SourceFile.FullName
    if ([regex]::IsMatch($Production, '"H\d{4}"')) { $AqRawProduction += $SourceFile.RepoRelativePath }
  }
  $AqAllowedPresentation = @('src/callable.rs', 'src/explain.rs', 'src/full_type_check.rs')
  foreach ($RawFile in $AqRawProduction) {
    if ($AqAllowedPresentation -notcontains $RawFile) { throw "Session AQ found a raw production H-code outside the registry/presentation allowlist: $RawFile" }
  }
  if (-not $AqRunProduction.Contains('DiagnosticOccurrenceCollector::from_authority') -or $AqRunProduction.Contains('DiagnosticOccurrence::registered') -or $AqRunProduction.Contains('DiagnosticOccurrence::producer_diagnostic')) { throw 'Session AQ runtime must consume authority and must not mint static/shared occurrences' }

  Write-Host '==> Session AP static cause registry and prior-blocker propagation matrix'
  foreach ($EvidenceTest in @(
    'diagnostic_catalog::tests::session_ap_static_emitters_have_one_registered_default_owner',
    'diagnostic::tests::exact_precedence_rejects_every_relationship_and_occurrence_substitution',
    'diagnostic::tests::code_only_and_public_identical_alternative_causes_fail_closed',
    'diagnostic::tests::registered_ap_rules_dispatch_only_to_their_named_consumers',
    'diagnostic::tests::occurrence_set_rejects_every_prior_blocker_projection_corruption',
    'diagnostic::tests::every_static_stage_projection_rejects_independent_corruption',
    'diagnostic::tests::static_prior_blocker_chain_preserves_exact_type_occurrence',
    'diagnostic::tests::same_line_type_causes_keep_distinct_semantic_origins',
    'diagnostic::tests::parser_and_resolver_causes_remain_distinct_through_type_environment',
    'diagnostic::tests::path_and_authority_precedence_preserve_only_fundamental_static_causes',
    'diagnostic::tests::effect_and_ownership_blockers_keep_one_owner_through_later_gates',
    'diagnostic::tests::ownership_precedence_requires_exact_resolver_call_occurrences',
    'app_entry::tests::app_occurrence_identity_is_structural_and_display_name_independent',
    'parser::tests::parser_occurrence_identity_uses_only_producer_owned_file_and_event_facts',
    'check::tests::check_occurrence_identity_does_not_depend_on_display_path',
    'predicate::tests::typed_predicate_owner_is_independent_of_rendered_reason',
    'writable_field_alias::tests::typed_alias_cause_is_sealed_and_rendering_independent',
    'typed_failure::tests::statement_analysis_cannot_mint_occurrence_before_resolver_binding',
    'typed_failure::tests::typed_failure_cause_enum_is_closed_and_registry_exact',
    'typed_failure::tests::exact_call_spans_and_identifier_ownership_fail_closed',
    'typed_failure::tests::resolver_call_binding_rejects_missing_duplicate_ambiguous_and_wrong_identity',
    'parser::tests::parser_body_syntax_owns_repeated_sibling_and_nested_calls',
    'resolve::tests::parser_precedence_is_consumed_for_a_genuine_shared_item_node',
    'resolve::tests::resolver_mints_distinct_repeated_sibling_and_nested_call_occurrences',
    'resolve::tests::resolver_rejects_retained_section_text_corruption_before_summary',
    'resolve::tests::resolver_rejects_earlier_statement_text_corruption_before_later_summary',
    'type_check::tests::resolver_precedence_is_consumed_for_a_genuine_blocked_type_relationship',
    'capability_root::tests::capability_occurrence_identity_uses_structural_items_not_display_names',
    'capability_root::tests::call_occurrence_policy_ids_are_unique_and_repeatable',
    'ownership_check::tests::nested_use_after_move_binds_the_innermost_resolver_call',
    'core_verify::tests::core_transport_rejects_projection_regenerated_or_corrupted_downstream',
    'graph::tests::graph_rejects_corrupt_occurrence_projection_before_serialization'
  )) {
    Invoke-ExactRustTest "Session AP evidence $EvidenceTest" $Cargo $EvidenceTest
  }
  Invoke-ExactRustTest 'Work Order 23 Unit A canonical native layout' $Cargo 'app_entry::tests::canonical_native_program_layout_is_ordered_and_load_bearing'
  Invoke-ExactRustTest 'Work Order 23 Unit A canonical backend input' $Cargo 'backend_input::tests::canonical_integer_sign_backend_input_is_exact_and_nonforgeable'
  Invoke-ExactRustTest 'Work Order 23 Unit A artifact rejection matrix' $Cargo 'ir_verify::tests::integer_sign_artifact_rejection_matrix_is_complete'
  Invoke-ExactRustTest 'Work Order 23 Unit A source-driven Cranelift lowering' $Cargo 'backend_cranelift::tests::integer_sign_lowering_is_source_driven_and_load_bearing'
  Invoke-ExactRustTest 'Work Order 23 Unit A native CLI and authority' $Cargo 'main::tests::native_integer_sign_run_is_authority_bound_and_platform_exact'
  Invoke-ExactRustTest 'Work Order 24 typed native feature discriminator' $Cargo 'native_program::tests::native_feature_discrimination_is_typed_and_load_bearing'
  Invoke-ExactRustTest 'Work Order 24 canonical constant-Text backend input' $Cargo 'backend_input::tests::canonical_hello_world_backend_input_is_exact_and_nonforgeable'
  Invoke-ExactRustTest 'Work Order 24 v2 artifact rejection matrix' $Cargo 'ir_verify::tests::hello_world_artifact_rejection_matrix_is_complete'
  Invoke-ExactRustTest 'Work Order 24 source-driven constant-Text lowering' $Cargo 'backend_cranelift::tests::hello_world_lowering_is_source_driven_and_load_bearing'
  Invoke-ExactRustTest 'Work Order 24 H0635 catalog projection' $Cargo 'diagnostic_catalog::tests::unsupported_native_feature_catalog_projection_is_exact'
  Invoke-ExactRustTest 'Work Order 24 native CLI and authority' $Cargo 'main::tests::native_hello_world_run_is_authority_bound_and_platform_exact'
}

function Invoke-HumCompilerCorpusChecks {
  param([string] $Cargo, [string] $Hum)
  $ApForbiddenFallbacks = @((Get-HumRepoRustSources) | Where-Object { $_.RepoRelativePath -ne 'src/diagnostic_catalog.rs' } | Select-Object -ExpandProperty FullName | Select-String -Pattern 'default_emitter_cause|registered_default|from_diagnostics|validate_owned_diagnostics')
  if ($ApForbiddenFallbacks.Count -ne 0) { throw 'Session AP production source must not reconstruct occurrences from codes or public diagnostics' }
  $ApCatalogSource = Get-Content -Raw 'src/diagnostic_catalog.rs'
  if (-not [regex]::IsMatch($ApCatalogSource, '#\[cfg\(test\)\]\s+pub\(crate\) fn default_emitter_cause')) { throw 'Session AP emitter-default lookup must remain test-only registry-baseline evidence' }
  $ApTypedFailureSource = Get-Content -Raw 'src/typed_failure.rs'
  if ([regex]::IsMatch($ApTypedFailureSource, 'diagnostic_cause_for_reason|diagnostic_cause\s*\(|registered_reason|default_emitter_cause')) { throw 'Session AP typed-failure producer must carry an opaque cause key rather than select from codes, reasons, or defaults' }
  if (-not $ApTypedFailureSource.Contains('fact.cause') -or -not $ApTypedFailureSource.Contains('cause.key()') -or -not $ApTypedFailureSource.Contains('diagnostic_cause_for_key(cause_key)')) { throw 'Session AP typed-failure producer-owned cause transport evidence is missing' }
  $ApResolverProductionSource = [regex]::Replace((Get-Content -Raw 'src/resolve.rs'), '(?s)#\[cfg\(test\)\]\s*mod tests\s*\{.*$', '')
  $ApParserProductionSource = [regex]::Replace((Get-Content -Raw 'src/parser.rs'), '(?s)#\[cfg\(test\)\]\s*mod tests\s*\{.*$', '')
  $ApCapabilityProductionSource = [regex]::Replace((Get-Content -Raw 'src/capability_root.rs'), '(?s)#\[cfg\(test\)\].*$', '')
  $ApOwnershipProductionSource = [regex]::Replace((Get-Content -Raw 'src/ownership_check.rs'), '(?s)#\[cfg\(test\)\]\s*mod tests\s*\{.*$', '')
  $ApTypedProductionSource = [regex]::Replace($ApTypedFailureSource, '(?s)#\[cfg\(test\)\].*$', '')
  if ($ApResolverProductionSource.Contains('calls_in_expression') -or $ApCapabilityProductionSource.Contains('calls_in_expression')) { throw 'Session AP resolver/capability producers must not rescan source text to mint executable call identity' }
  if ($ApParserProductionSource.Contains('scan_raw_executable_calls') -or $ApParserProductionSource.Contains('scan_identifier_tokens') -or $ApParserProductionSource.Contains('executable_calls_in_statement')) { throw 'Session AP must remove the late retained-text executable-call scanner rather than rename its resolver entry point' }
  $ApResolverUsesLegacyExecutableCallProjection = {
    param([string] $Source)
    return (
      -not $Source.Contains('canonical_call_nodes(statements)') -or
      [regex]::IsMatch($Source, 'executable_call_nodes\s*\(')
    )
  }
  if (& $ApResolverUsesLegacyExecutableCallProjection $ApResolverProductionSource) { throw 'Session AP resolver call occurrences must come only from parser-produced canonical body syntax, never the legacy executable-call projection' }
  $ApResolverLegacyProjectionSabotage = $ApResolverProductionSource + "`nfn production_regression() { executable_call_nodes(); }"
  if (-not (& $ApResolverUsesLegacyExecutableCallProjection $ApResolverLegacyProjectionSabotage)) { throw 'Session AP resolver source audit must fail closed when legacy executable-call projection spelling enters production' }
  if ($ApResolverProductionSource.Contains('semantic_internal_reference_identity') -or -not $ApResolverProductionSource.Contains('resolver_call_reference_identity(') -or -not $ApResolverProductionSource.Contains('unresolved_call_target_identity(')) { throw 'Session AP private resolver-call identity must derive from owner, target status, and parser-owned call position rather than the global public reference serial' }
  $ApCallReferenceIdentity = [regex]::Match($ApResolverProductionSource, '(?s)fn resolver_call_reference_identity\(.*?\n\}')
  if (-not $ApCallReferenceIdentity.Success -or $ApCallReferenceIdentity.Value.Contains('reference_serial') -or $ApCallReferenceIdentity.Value.Contains('ResolveReference')) { throw 'Session AP private call-reference identity helper must not consume ordinary resolver reference allocation state' }
  $ApCallTraversal = [regex]::Match($ApParserProductionSource, '(?s)pub\(crate\) fn executable_call_nodes\(.*?\n\}\r?\n\r?\nfn collect_executable_calls')
  if (-not $ApCallTraversal.Success -or $ApCallTraversal.Value.Contains('SectionLine') -or $ApCallTraversal.Value.Contains('.text')) { throw 'Session AP executable-call traversal must consume structured ParsedBodyStatement nodes without retained SectionLine text' }
  if ([regex]::Matches($ApParserProductionSource, 'parser_owned_top_level_call_ranges\(').Count -ne 2) { throw 'Session AP parser-owned call recognition must run only during initial expression production' }
  if ($ApOwnershipProductionSource.Contains('call_span_for_identifier_use') -or $ApOwnershipProductionSource.Contains('strip_prefix("resolver_call_occurrence=")')) { throw 'Session AP ownership precedence must carry and compare opaque resolver call identities directly' }
  if ($ApTypedProductionSource.Contains('exact_call_span == fact.call_span') -or $ApCapabilityProductionSource.Contains('exact_call_span == route.primary_span')) { throw 'Session AP semantic producers must not select resolver calls by public display spans' }
  if (-not $ApTypedProductionSource.Contains('fact.resolver_call.as_ref()') -or -not $ApOwnershipProductionSource.Contains('dominant.resolver_call_occurrence()')) { throw 'Session AP exact resolver-call transport evidence is missing' }
  $ApPredicateProductionSource = [regex]::Replace((Get-Content -Raw 'src/predicate.rs'), '(?s)#\[cfg\(test\)\].*$', '')
  if ($ApPredicateProductionSource.Contains('diagnostic_cause_for_reason') -or [regex]::IsMatch($ApPredicateProductionSource, '(?:self\.reason|issue\.reason|\breason)\s*==\s*"')) { throw 'Session AP predicate ownership must come from its closed typed cause, not rendered reason text' }
  if (-not $ApPredicateProductionSource.Contains('PredicateDiagnosticOwner::Predicate(cause)') -or -not $ApPredicateProductionSource.Contains('PredicateDiagnosticOwner::PathBoundary')) { throw 'Session AP predicate typed-owner transport evidence is missing' }
  Assert-HumSessionAqMainSource
  $ApCoreValidationNeedle = '.validate_against("core_lower", &preview_authority)'
  $ApIrValidationNeedle = '.validate_against("ir_readiness", diagnostic_occurrences)'
  function Assert-ApCoreIrProductionValidation([string]$CoreSource, [string]$IrSource) {
    if (-not $CoreSource.Contains($ApCoreValidationNeedle) -or -not $IrSource.Contains($ApIrValidationNeedle)) { throw 'Session AP Core/IR occurrence validation must remain inside its authorized stage modules' }
  }
  $ApCoreVerifyProductionSource = Get-AqRustProductionSource 'src/core_verify.rs'
  $ApIrProductionSource = Get-AqRustProductionSource 'src/ir_readiness.rs'
  $ApBackendInputProductionSource = Get-AqRustProductionSource 'src/backend_input.rs'
  Assert-ApCoreIrProductionValidation $ApCoreVerifyProductionSource $ApIrProductionSource
  $ApSnapshotMatch = [regex]::Match($ApBackendInputProductionSource, '(?m)#\[cfg\(test\)\]\r?\n    fn snapshot')
  $ApSnapshotIndex = if ($ApSnapshotMatch.Success) { $ApSnapshotMatch.Index } else { -1 }
  $ApIrValidationIndex = $ApIrProductionSource.IndexOf($ApIrValidationNeedle)
  if ($ApSnapshotIndex -lt 0 -or $ApIrValidationIndex -lt 0) { throw 'Session AP production extraction must retain the moved backend-facts snapshot method and the IR validation' }
  $ApDeletedValidationRejected = $false
  try { Assert-ApCoreIrProductionValidation $ApCoreVerifyProductionSource ($ApIrProductionSource.Replace($ApIrValidationNeedle, '')) } catch { $ApDeletedValidationRejected = $true }
  if (-not $ApDeletedValidationRejected) { throw 'Session AP must reject deletion of the real IR production validation' }
  $ApParser = 'fixtures/diagnostics/session_ap_parser_resolver_precedence_fail.hum'
  $ApParserResolve = Read-NativeOutputWithExit 'Session AP parser/resolver owner' $Hum @('resolve', $ApParser)
  if ($ApParserResolve.ExitCode -ne 1 -or [regex]::Matches($ApParserResolve.Output, 'H0001').Count -ne 1 -or [regex]::Matches($ApParserResolve.Output, 'H0601').Count -ne 1) { throw 'Session AP parser/resolver fixture must retain its two independently owned source facts at resolve' }
  foreach ($Stage in @('type-check', 'full-type-check', 'effect-check', 'ownership-check', 'resource-check', 'profile-check')) {
    foreach ($Format in @('human', 'json')) {
      $Args = @($Stage, $ApParser)
      if ($Format -eq 'json') { $Args = @($Stage, '--format', 'json', $ApParser) }
      $Projection = Read-NativeOutputWithExit "Session AP parser blocker $Stage $Format" $Hum $Args
      if ($Projection.ExitCode -ne 1 -or $Projection.Output.Contains('H0601')) { throw "Session AP parser cause must own the downstream public blocker at $Stage $Format" }
      if ($Format -eq 'json') {
        Assert-Json "Session AP parser blocker $Stage JSON" $Projection.Output
        if (-not $Projection.Output.Contains('blocked_by_')) { throw "Session AP parser JSON must preserve downstream blocker status at $Stage" }
      } elseif (-not $Projection.Output.Contains('H0001')) {
        throw "Session AP parser human output must retain H0001 at $Stage"
      }
    }
  }

  $ApSameLine = 'fixtures/diagnostics/session_ap_same_line_independent_causes_fail.hum'
  foreach ($Format in @('human', 'json')) {
    $Args = @('type-check', $ApSameLine)
    if ($Format -eq 'json') { $Args = @('type-check', '--format', 'json', $ApSameLine) }
    $Projection = Read-NativeOutputWithExit "Session AP same-line H0605 $Format" $Hum $Args
    if ($Projection.ExitCode -ne 1 -or [regex]::Matches($Projection.Output, 'H0605').Count -ne 2 -or -not $Projection.Output.Contains('MissingLeft') -or -not $Projection.Output.Contains('MissingRight')) { throw "Session AP same-line H0605 causes must remain distinct in $Format" }
    if ($Format -eq 'json') {
      Assert-Json 'Session AP same-line H0605 JSON' $Projection.Output
      if (($Projection.Output | ConvertFrom-Json).summary.type_errors -ne 2) { throw 'Session AP same-line JSON must retain two type errors' }
    }
  }

  foreach ($Boundary in @(
    @{ Name = 'Path/predicate'; File = 'fixtures/diagnostics/session_ap_path_predicate_precedence_fail.hum'; Owner = 'H0630'; Suppressed = 'H0704' },
    @{ Name = 'authority/ownership'; File = 'fixtures/diagnostics/session_ap_authority_ownership_precedence_fail.hum'; Owner = 'H0618'; Suppressed = 'H0801' }
  )) {
    foreach ($Stage in @('resolve', 'type-check', 'full-type-check', 'effect-check', 'ownership-check', 'resource-check', 'profile-check', 'ir-readiness')) {
      foreach ($Format in @('human', 'json')) {
        $Args = @($Stage, $Boundary.File)
        if ($Format -eq 'json') { $Args = @($Stage, '--format', 'json', $Boundary.File) }
        $Projection = Read-NativeOutputWithExit "Session AP $($Boundary.Name) $Stage $Format" $Hum $Args
        if ($Projection.ExitCode -ne 1 -or $Projection.Output.Contains($Boundary.Suppressed)) { throw "Session AP $($Boundary.Name) precedence disagrees at $Stage $Format" }
        if ($Format -eq 'json') {
          Assert-Json "Session AP $($Boundary.Name) $Stage JSON" $Projection.Output
        } elseif (-not $Projection.Output.Contains($Boundary.Owner)) {
          throw "Session AP $($Boundary.Name) human output lost $($Boundary.Owner) at $Stage"
        }
      }
    }
  }

  $ApTypeChain = 'fixtures/diagnostics/session_ap_prior_blocker_chain_fail.hum'
  foreach ($Stage in @('type-check', 'full-type-check', 'effect-check', 'ownership-check', 'resource-check', 'profile-check')) {
    foreach ($Format in @('human', 'json')) {
      $Args = @($Stage, $ApTypeChain)
      if ($Format -eq 'json') { $Args = @($Stage, '--format', 'json', $ApTypeChain) }
      $Projection = Read-NativeOutputWithExit "Session AP H0605 blocker chain $Stage $Format" $Hum $Args
      if ($Projection.ExitCode -ne 1) { throw "Session AP H0605 prior blocker must keep $Stage blocked in $Format" }
      if ($Format -eq 'json') { Assert-Json "Session AP H0605 blocker chain $Stage JSON" $Projection.Output }
      foreach ($PrivateField in @('occurrence_id', 'cause_key', 'semantic_owner', 'owning_stage', 'semantic_origin', 'relationship_route')) {
        if ($Projection.Output.Contains($PrivateField)) { throw "Session AP internal field leaked publicly: $PrivateField" }
      }
    }
  }

  $ApEffectOwnershipFixture = 'fixtures/diagnostics/session_ap_effect_ownership_precedence_fail.hum'
  $ApEffectOwnership = Read-NativeOutputWithExit 'Session AP effect/ownership owner' $Hum @('effect-check', $ApEffectOwnershipFixture)
  if ($ApEffectOwnership.ExitCode -ne 1 -or [regex]::Matches($ApEffectOwnership.Output, 'H0907').Count -ne 1 -or $ApEffectOwnership.Output.Contains('H0801')) { throw 'Session AP H0907 must own the effect/ownership combined cause' }
  $ApOwnership = 'fixtures/diagnostics/session_ap_ownership_resource_profile_chain_fail.hum'
  $ApOwnershipOwner = Read-NativeOutputWithExit 'Session AP ownership owner' $Hum @('ownership-check', $ApOwnership)
  if ($ApOwnershipOwner.ExitCode -ne 1 -or [regex]::Matches($ApOwnershipOwner.Output, 'H0801').Count -ne 1) { throw 'Session AP ownership cause must be owned once' }
  foreach ($Stage in @('resource-check', 'profile-check')) {
    $Projection = Read-NativeOutputWithExit "Session AP ownership prior blocker $Stage" $Hum @($Stage, $ApOwnership)
    if ($Projection.ExitCode -ne 1 -or -not $Projection.Output.Contains('blocked_by_')) { throw "Session AP ownership blocker must propagate through $Stage" }
  }

  foreach ($GraphFixture in @($ApParser, $ApSameLine, $ApTypeChain, $ApEffectOwnershipFixture, $ApOwnership)) {
    $Projection = Read-NativeOutputWithExit "Session AP authoritative graph projection $GraphFixture" $Hum @('graph', $GraphFixture)
    Assert-Json "Session AP authoritative graph projection $GraphFixture" $Projection.Output
    if ($Projection.Output.Contains('occurrence_id') -or $Projection.Output.Contains('cause_key')) { throw 'Session AP graph projection leaked private diagnostic identity' }
  }

  foreach ($Format in @('human', 'json')) {
    $Args = @('ir-readiness', $ApEffectOwnershipFixture)
    if ($Format -eq 'json') { $Args = @('ir-readiness', '--format', 'json', $ApEffectOwnershipFixture) }
    $Projection = Read-NativeOutputWithExit "Session AP authoritative IR projection $Format" $Hum $Args
    if ($Projection.ExitCode -ne 0 -or $Projection.Output.Contains('diagnostic invariant failure') -or -not $Projection.Output.Contains('effect_errors_v0') -or -not $Projection.Output.Contains('blocked_by_effect_check_errors')) { throw "Session AP authoritative IR projection disagrees for the effect/ownership fixture in $Format" }
    if ($Format -eq 'json') { Assert-Json 'Session AP authoritative IR projection JSON' $Projection.Output }
    foreach ($PrivateField in @('occurrence_id', 'cause_key', 'semantic_owner', 'owning_stage', 'semantic_origin', 'relationship_route')) {
      if ($Projection.Output.Contains($PrivateField)) { throw "Session AP authoritative IR projection leaked private diagnostic identity: $PrivateField" }
    }
  }

  $CapabilitiesJson = Read-NativeOutput 'capabilities JSON' $Hum @('capabilities', '--format', 'json')
  Assert-Json 'capabilities JSON' $CapabilitiesJson
  if (-not $CapabilitiesJson.Contains('"schema": "hum.capabilities.v0"')) { throw 'capabilities JSON is missing hum.capabilities.v0 schema' }
  if (-not $CapabilitiesJson.Contains('"editor_capabilities"')) { throw 'capabilities JSON is missing editor_capabilities' }
  if (-not $CapabilitiesJson.Contains('"document_symbols"')) { throw 'capabilities JSON is missing document_symbols capability' }
  if (-not $CapabilitiesJson.Contains('"semantic_token_legend"')) { throw 'capabilities JSON is missing semantic_token_legend capability' }
  if (-not $CapabilitiesJson.Contains('"lsp_capabilities"')) { throw 'capabilities JSON is missing lsp_capabilities schema' }
  if (-not $CapabilitiesJson.Contains('"evidence_report"')) { throw 'capabilities JSON is missing evidence_report schema' }
  if (-not $CapabilitiesJson.Contains('"math_obligations_report"')) { throw 'capabilities JSON is missing math_obligations_report schema' }
  if (-not $CapabilitiesJson.Contains('"math_obligation"')) { throw 'capabilities JSON is missing math_obligation schema' }
  if (-not $CapabilitiesJson.Contains('"resource_report"')) { throw 'capabilities JSON is missing resource_report schema' }
  if (-not $CapabilitiesJson.Contains('"core_preview"')) { throw 'capabilities JSON is missing core_preview schema' }
  if (-not $CapabilitiesJson.Contains('"core_lower"')) { throw 'capabilities JSON is missing core_lower schema' }
  if (-not $CapabilitiesJson.Contains('"core_lower_json"')) { throw 'capabilities JSON is missing core_lower_json command' }
  if (-not $CapabilitiesJson.Contains('"core_verify"')) { throw 'capabilities JSON is missing core_verify schema' }
  if (-not $CapabilitiesJson.Contains('"core_verify_json"')) { throw 'capabilities JSON is missing core_verify_json command' }
  if (-not $CapabilitiesJson.Contains('"resolve_report"')) { throw 'capabilities JSON is missing resolve_report schema' }
  if (-not $CapabilitiesJson.Contains('"resolve_json"')) { throw 'capabilities JSON is missing resolve_json command' }
  if (-not $CapabilitiesJson.Contains('"type_env"')) { throw 'capabilities JSON is missing type_env schema' }
  if (-not $CapabilitiesJson.Contains('"type_env_json"')) { throw 'capabilities JSON is missing type_env_json command' }
  if (-not $CapabilitiesJson.Contains('"type_check"')) { throw 'capabilities JSON is missing type_check schema' }
  if (-not $CapabilitiesJson.Contains('"type_check_json"')) { throw 'capabilities JSON is missing type_check_json command' }
  if (-not $CapabilitiesJson.Contains('"full_type_check"')) { throw 'capabilities JSON is missing full_type_check schema' }
  if (-not $CapabilitiesJson.Contains('"full_type_check_json"')) { throw 'capabilities JSON is missing full_type_check_json command' }
  if (-not $CapabilitiesJson.Contains('"effect_check"')) { throw 'capabilities JSON is missing effect_check schema' }
  if (-not $CapabilitiesJson.Contains('"effect_check_json"')) { throw 'capabilities JSON is missing effect_check_json command' }
  if (-not $CapabilitiesJson.Contains('"ownership_check"')) { throw 'capabilities JSON is missing ownership_check schema' }
  if (-not $CapabilitiesJson.Contains('"ownership_check_json"')) { throw 'capabilities JSON is missing ownership_check_json command' }
  if (-not $CapabilitiesJson.Contains('"resource_check"')) { throw 'capabilities JSON is missing resource_check schema' }
  if (-not $CapabilitiesJson.Contains('"resource_check_json"')) { throw 'capabilities JSON is missing resource_check_json command' }
  if (-not $CapabilitiesJson.Contains('"profile_check"')) { throw 'capabilities JSON is missing profile_check schema' }
  if (-not $CapabilitiesJson.Contains('"profile_check_json"')) { throw 'capabilities JSON is missing profile_check_json command' }
  if (-not $CapabilitiesJson.Contains('"ir_readiness"')) { throw 'capabilities JSON is missing ir_readiness schema' }
  if (-not $CapabilitiesJson.Contains('"core_contract"')) { throw 'capabilities JSON is missing core_contract schema' }
  if (-not $CapabilitiesJson.Contains('"ir_contract"')) { throw 'capabilities JSON is missing ir_contract schema' }
  if (-not $CapabilitiesJson.Contains('"backend_contract"')) { throw 'capabilities JSON is missing backend_contract schema' }
  if (-not $CapabilitiesJson.Contains('"runtime_profiles"')) { throw 'capabilities JSON is missing runtime_profiles schema' }
  if (-not $CapabilitiesJson.Contains('"runtime_profile"')) { throw 'capabilities JSON is missing runtime_profile schema' }
  if (-not $CapabilitiesJson.Contains('"runtime_profiles_json"')) { throw 'capabilities JSON is missing runtime_profiles_json command' }
  if (-not $CapabilitiesJson.Contains('"state_model"')) { throw 'capabilities JSON is missing state_model schema' }
  if (-not $CapabilitiesJson.Contains('"state_permission"')) { throw 'capabilities JSON is missing state_permission schema' }
  if (-not $CapabilitiesJson.Contains('"state_model_json"')) { throw 'capabilities JSON is missing state_model_json command' }
  if (-not $CapabilitiesJson.Contains('"doctor"')) { throw 'capabilities JSON is missing doctor schema' }
  if (-not $CapabilitiesJson.Contains('"target_facts"')) { throw 'capabilities JSON is missing target_facts schema' }
  if (-not $CapabilitiesJson.Contains('"target_fact_record"')) { throw 'capabilities JSON is missing target_fact_record schema' }

  $CoreContractJson = Read-NativeOutput 'Core contract JSON' $Hum @('core-contract', '--format', 'json')
  Assert-Json 'Core contract JSON' $CoreContractJson
  if (-not $CoreContractJson.Contains('"schema": "hum.core_contract.v0"')) { throw 'Core contract JSON is missing hum.core_contract.v0 schema' }
  if (-not $CoreContractJson.Contains('"lowers_from_schema": "hum.semantic_graph.v0"')) { throw 'Core contract JSON is missing semantic graph source schema' }
  if (-not $CoreContractJson.Contains('"lowers_to_schema": "hum.ir_contract.v0"')) { throw 'Core contract JSON is missing Hum IR target schema' }
  if (-not $CoreContractJson.Contains('"name": "statements"')) { throw 'Core contract JSON is missing statements catalog' }
  if (-not $CoreContractJson.Contains('"output"')) { throw 'Core contract JSON is missing Session Z output effect' }
  if (-not $CoreContractJson.Contains('"set_place"')) { throw 'Core contract JSON is missing set_place statement' }
  if (-not $CoreContractJson.Contains('"id": "body_grammar"')) { throw 'Core contract JSON is missing body_grammar gate' }
  if (-not $CoreContractJson.Contains('"status": "partial_v0"')) { throw 'Core contract JSON is missing partial_v0 body grammar status' }
  if (-not $CoreContractJson.Contains('"id": "core_preview"')) { throw 'Core contract JSON is missing core_preview gate' }
  if (-not $CoreContractJson.Contains('"status": "preview_v0"')) { throw 'Core contract JSON is missing preview_v0 status' }
  if (-not $CoreContractJson.Contains('"id": "core_lowering"')) { throw 'Core contract JSON is missing core_lowering gate' }
  if (-not $CoreContractJson.Contains('"status": "unverified_core_artifact_v0"')) { throw 'Core contract JSON is missing unverified core artifact gate status' }
  if (-not $CoreContractJson.Contains('"id": "type_check"')) { throw 'Core contract JSON is missing type_check gate' }
  if (-not $CoreContractJson.Contains('"status": "declaration_and_trivial_return_check_available"')) { throw 'Core contract JSON is missing narrow type-check gate status' }
  if (-not $CoreContractJson.Contains('"id": "full_type_check"')) { throw 'Core contract JSON is missing full_type_check gate' }
  if (-not $CoreContractJson.Contains('"status": "recognized_core_body_type_gate_available_v0"')) { throw 'Core contract JSON is missing full type-check gate status' }
  if (-not $CoreContractJson.Contains('"id": "effect_check"')) { throw 'Core contract JSON is missing effect_check gate' }
  if (-not $CoreContractJson.Contains('"status": "recognized_core_effect_gate_available_v0"')) { throw 'Core contract JSON is missing effect-check gate status' }
  if (-not $CoreContractJson.Contains('"id": "ownership_check"')) { throw 'Core contract JSON is missing ownership_check gate' }
  if (-not $CoreContractJson.Contains('"status": "recognized_core_ownership_gate_available_v0"')) { throw 'Core contract JSON is missing ownership-check gate status' }
  if (-not $CoreContractJson.Contains('"id": "allocation_resource_check"')) { throw 'Core contract JSON is missing allocation_resource_check gate' }
  if (-not $CoreContractJson.Contains('"status": "recognized_core_resource_gate_available_v0"')) { throw 'Core contract JSON is missing resource-check gate status' }
  if (-not $CoreContractJson.Contains('"id": "profile_check"')) { throw 'Core contract JSON is missing profile_check gate' }
  if (-not $CoreContractJson.Contains('"status": "recognized_core_profile_gate_available_v0"')) { throw 'Core contract JSON is missing profile-check gate status' }
  if (-not $CoreContractJson.Contains('"id": "core_verify"')) { throw 'Core contract JSON is missing core_verify gate' }
  if (-not $CoreContractJson.Contains('"status": "verified_non_executing_core_artifact_v0"')) { throw 'Core contract JSON is missing core verify gate status' }
  if (-not $CoreContractJson.Contains('"no executable semantics"')) { throw 'Core contract JSON must keep V0 non-execution claim' }

  $IrContractJson = Read-NativeOutput 'IR contract JSON' $Hum @('ir-contract', '--format', 'json')
  Assert-Json 'IR contract JSON' $IrContractJson
  if (-not $IrContractJson.Contains('"schema": "hum.ir_contract.v0"')) { throw 'IR contract JSON is missing hum.ir_contract.v0 schema' }
  if (-not $IrContractJson.Contains('"semantic_owner": "hum_ir"')) { throw 'IR contract JSON is missing semantic owner' }
  if (-not $IrContractJson.Contains('"core_contract_schema": "hum.core_contract.v0"')) { throw 'IR contract JSON is missing Core Hum contract schema' }
  if (-not $IrContractJson.Contains('"id": "core_hum"')) { throw 'IR contract JSON is missing core_hum layer' }
  if (-not $IrContractJson.Contains('"id": "hum_ir"')) { throw 'IR contract JSON is missing hum_ir layer' }
  if (-not $IrContractJson.Contains('"typed_failure_edges"')) { throw 'IR contract JSON is missing typed failure facts' }
  if (-not $IrContractJson.Contains('"core_verify"')) { throw 'IR contract JSON is missing core_verify pass' }
  if (-not $IrContractJson.Contains('"full_type_check"')) { throw 'IR contract JSON is missing full_type_check pass' }
  if (-not $IrContractJson.Contains('"effect_check"')) { throw 'IR contract JSON is missing effect_check pass' }
  if (-not $IrContractJson.Contains('"ir_verify"')) { throw 'IR contract JSON is missing ir_verify pass' }
  $IrContract = $IrContractJson | ConvertFrom-Json
  $HumIrLayers = @($IrContract.ir_layers | Where-Object { $_.id -ceq 'hum_ir' })
  if ($HumIrLayers.Count -ne 1) { throw 'IR contract JSON must contain exactly one hum_ir layer' }
  if ($HumIrLayers[0].status -cne 'verified-input-ready') { throw 'IR contract JSON hum_ir layer must expose verified input readiness' }
  if ($HumIrLayers[0].role -cne 'verified target-independent backend input behind a sealed compiler capability') { throw 'IR contract JSON hum_ir layer role drifted' }
  if ($IrContractJson.Contains('"no IR emission for source files"')) { throw 'IR contract JSON must remove the obsolete V0 non-emission claim' }
  if (-not $IrContractJson.Contains('"no durable verified-input authority"')) { throw 'IR contract JSON must keep the durable-authority non-claim' }
  if (@($IrContract.non_goals_v0 | Where-Object { $_ -ceq 'no general backend lowering beyond canonical minimal_add, integer_sign, and constant Text output' }).Count -ne 1 -or @($IrContract.non_goals_v0 | Where-Object { $_ -ceq 'no backend lowering' }).Count -ne 0 -or @($IrContract.non_goals_v0 | Where-Object { $_ -ceq 'no durable backend adapter input authority' }).Count -ne 1 -or @($IrContract.non_goals_v0 | Where-Object { $_ -ceq 'no backend adapter input authority' }).Count -ne 0) { throw 'IR contract JSON must keep the two narrow backend non-claims and retire both absolute non-claims' }

  $BackendContractJson = Read-NativeOutput 'backend contract JSON' $Hum @('backend-contract', '--format', 'json')
  Assert-Json 'backend contract JSON' $BackendContractJson
  if (-not $BackendContractJson.Contains('"schema": "hum.backend_contract.v0"')) { throw 'backend contract JSON is missing hum.backend_contract.v0 schema' }
  if (-not $BackendContractJson.Contains('"semantic_owner": "hum_ir"')) { throw 'backend contract JSON is missing semantic owner' }
  if (-not $BackendContractJson.Contains('"semantic_owner_schema": "hum.ir_contract.v0"')) { throw 'backend contract JSON is missing Hum IR owner schema' }
  if (-not $BackendContractJson.Contains('"id": "interpreter"')) { throw 'backend contract JSON is missing interpreter stage' }
  if (-not $BackendContractJson.Contains('"id": "cranelift"')) { throw 'backend contract JSON is missing cranelift stage' }
  if (-not $BackendContractJson.Contains('"id": "llvm"')) { throw 'backend contract JSON is missing llvm stage' }
  if (-not $BackendContractJson.Contains('"no arbitrary-program native execution"')) { throw 'backend contract JSON must keep the bounded native-execution non-claim' }

  $RuntimeProfilesJson = Read-NativeOutput 'runtime profiles JSON' $Hum @('profiles', '--format', 'json')
  Assert-Json 'runtime profiles JSON' $RuntimeProfilesJson
  if (-not $RuntimeProfilesJson.Contains('"schema": "hum.runtime_profiles.v0"')) { throw 'runtime profiles JSON is missing hum.runtime_profiles.v0 schema' }
  if (-not $RuntimeProfilesJson.Contains('"profile_schema": "hum.runtime_profile.v0"')) { throw 'runtime profiles JSON is missing hum.runtime_profile.v0 schema link' }
  if (-not $RuntimeProfilesJson.Contains('"mode": "contract_only_no_profile_enforcement"')) { throw 'runtime profiles JSON must stay contract-only in V0' }
  if (-not $RuntimeProfilesJson.Contains('"id": "agent_tool_sandbox"')) { throw 'runtime profiles JSON is missing agent_tool_sandbox profile' }
  if (-not $RuntimeProfilesJson.Contains('"id": "footprint_constrained"')) { throw 'runtime profiles JSON is missing footprint_constrained profile' }
  if (-not $RuntimeProfilesJson.Contains('"id": "hard_realtime"')) { throw 'runtime profiles JSON is missing hard_realtime profile' }
  if (-not $RuntimeProfilesJson.Contains('"id": "windows_service"')) { throw 'runtime profiles JSON is missing windows_service profile' }
  if (-not $RuntimeProfilesJson.Contains('"id": "driver_candidate"')) { throw 'runtime profiles JSON is missing driver_candidate profile' }
  if (-not $RuntimeProfilesJson.Contains('"id": "engine_hot_path"')) { throw 'runtime profiles JSON is missing engine_hot_path profile' }
  if (-not $RuntimeProfilesJson.Contains('"id": "medical_class_c"')) { throw 'runtime profiles JSON is missing medical_class_c profile' }
  if (-not $RuntimeProfilesJson.Contains('"id": "automotive_asil_d"')) { throw 'runtime profiles JSON is missing automotive_asil_d profile' }
  if (-not $RuntimeProfilesJson.Contains('"denied_capability_families"')) { throw 'runtime profiles JSON is missing denied capability policy' }
  if (-not $RuntimeProfilesJson.Contains('"os.network"')) { throw 'runtime profiles JSON is missing network capability policy' }
  if (-not $RuntimeProfilesJson.Contains('"no profile syntax enforcement"')) { throw 'runtime profiles JSON must keep V0 enforcement non-claim' }
  if (-not $RuntimeProfilesJson.Contains('"no certification claim"')) { throw 'runtime profiles JSON must not claim certification' }

  $StateModelJson = Read-NativeOutput 'state model JSON' $Hum @('state-model', '--format', 'json')
  Assert-Json 'state model JSON' $StateModelJson
  if (-not $StateModelJson.Contains('"schema": "hum.state_model.v0"')) { throw 'state model JSON is missing hum.state_model.v0 schema' }
  if (-not $StateModelJson.Contains('"permission_schema": "hum.state_permission.v0"')) { throw 'state model JSON is missing hum.state_permission.v0 schema link' }
  if (-not $StateModelJson.Contains('"mode": "contract_only_partial_declared_mutation_check"')) { throw 'state model JSON must keep V0 contract-only mode' }
  if (-not $StateModelJson.Contains('"id": "immutable_value"')) { throw 'state model JSON is missing immutable_value kind' }
  if (-not $StateModelJson.Contains('"id": "mutable_local"')) { throw 'state model JSON is missing mutable_local kind' }
  if (-not $StateModelJson.Contains('"id": "linear_resource"')) { throw 'state model JSON is missing linear_resource kind' }
  if (-not $StateModelJson.Contains('"id": "borrow_check"')) { throw 'state model JSON is missing borrow_check gate' }
  if (-not $StateModelJson.Contains('"no borrow checker implementation"')) { throw 'state model JSON must not claim borrow checking' }
  if (-not $StateModelJson.Contains('"no concurrency or memory-order model"')) { throw 'state model JSON must not claim concurrency checking' }

  $LspCapabilitiesJson = Read-NativeOutput 'LSP capabilities JSON' $Hum @('lsp', '--capabilities', '--format', 'json')
  Assert-Json 'LSP capabilities JSON' $LspCapabilitiesJson
  if (-not $LspCapabilitiesJson.Contains('"schema": "hum.lsp_capabilities.v0"')) { throw 'LSP capabilities JSON is missing hum.lsp_capabilities.v0 schema' }
  if (-not $LspCapabilitiesJson.Contains('"json_rpc_server": false')) { throw 'LSP capabilities JSON should say server mode is not implemented' }
  if (-not $LspCapabilitiesJson.Contains('"textDocument/publishDiagnostics"')) { throw 'LSP capabilities JSON is missing diagnostics method' }
  if (-not $LspCapabilitiesJson.Contains('"textDocument/documentSymbol"')) { throw 'LSP capabilities JSON is missing documentSymbol method' }

  $DoctorJson = Read-NativeOutput 'doctor JSON' $Hum @('doctor', '--format', 'json')
  Assert-Json 'doctor JSON' $DoctorJson
  if (-not $DoctorJson.Contains('"schema": "hum.doctor.v0"')) { throw 'doctor JSON is missing hum.doctor.v0 schema' }
  if (-not $DoctorJson.Contains('"summary"')) { throw 'doctor JSON is missing summary' }
  if (-not $DoctorJson.Contains('"status": "pass"')) { throw 'doctor JSON should pass from the repo root' }
  if (-not $DoctorJson.Contains('"text_hygiene_policy"')) { throw 'doctor JSON is missing text_hygiene_policy check' }
  if (-not $DoctorJson.Contains('"public_readiness_policy"')) { throw 'doctor JSON is missing public_readiness_policy check' }
  if (-not $DoctorJson.Contains('"clean_checkout_smoke"')) { throw 'doctor JSON is missing clean_checkout_smoke check' }
  if (-not $DoctorJson.Contains('"tag_readiness"')) { throw 'doctor JSON is missing tag_readiness check' }

  $TargetFactsJson = Read-NativeOutput 'target facts JSON' $Hum @('target-facts', '--format', 'json')
  Assert-Json 'target facts JSON' $TargetFactsJson
  if (-not $TargetFactsJson.Contains('"schema": "hum.target_facts.v0"')) { throw 'target facts JSON is missing hum.target_facts.v0 schema' }
  if (-not $TargetFactsJson.Contains('"record_schema": "hum.target_fact_record.v0"')) { throw 'target facts JSON is missing target fact record schema' }
  if (-not $TargetFactsJson.Contains('"mode": "contract_only_no_host_probe"')) { throw 'target facts JSON must stay non-probing in V0' }
  if (-not $TargetFactsJson.Contains('"default_policy": "unknown_fails_closed"')) { throw 'target facts JSON is missing fail-closed policy' }
  if (-not $TargetFactsJson.Contains('"field_catalog"')) { throw 'target facts JSON is missing field catalog' }
  if (-not $TargetFactsJson.Contains('"capability_families"')) { throw 'target facts JSON is missing capability families' }
  if (-not $TargetFactsJson.Contains('"family": "os.clock"')) { throw 'target facts JSON is missing clock capability family' }
  if (-not $TargetFactsJson.Contains('"family": "os.stdio"')) { throw 'target facts JSON is missing reserved stdio capability family' }
  if ([regex]::Matches($TargetFactsJson, '"family": "os\.stdio"').Count -ne 5 -or [regex]::Matches($TargetFactsJson, '"availability": "reserved_mapping_only"').Count -ne 4) { throw 'target facts JSON must reserve os.stdio in the catalog and all four fixtures without availability claims' }
  if (-not $TargetFactsJson.Contains('"availability": "host_import_profile_gated"')) { throw 'target facts JSON is missing WASI clock/random availability' }
  if (-not $TargetFactsJson.Contains('"id": "windows-x86_64-msvc"')) { throw 'target facts JSON is missing Windows fixture' }
  if (-not $TargetFactsJson.Contains('"id": "wasm32-wasi-preview1"')) { throw 'target facts JSON is missing WASI fixture' }
  if (-not $TargetFactsJson.Contains('"no host capability probing"')) { throw 'target facts JSON must reject host probing claims' }

  $TargetFactFixtureDir = Join-Path (Join-Path $RepoRoot 'fixtures') 'target_facts'
  $TargetFactFixtures = @(Get-ChildItem -LiteralPath $TargetFactFixtureDir -Filter '*.json' -File)
  if ($TargetFactFixtures.Count -lt 4) { throw 'target fact fixture directory must contain at least four JSON fixtures' }
  foreach ($Fixture in $TargetFactFixtures) {
    $FixtureText = [System.IO.File]::ReadAllText($Fixture.FullName)
    $FixtureJson = $FixtureText | ConvertFrom-Json
    if ($FixtureJson.schema -ne 'hum.target_fact_record.v0') { throw "target fact fixture $($Fixture.Name) has wrong schema" }
    if ($FixtureJson.status -ne 'fixture') { throw "target fact fixture $($Fixture.Name) must have fixture status" }
    if ($FixtureJson.absence_policy -ne 'unknown_or_absent_capabilities_fail_closed') { throw "target fact fixture $($Fixture.Name) must fail closed" }
    if ($null -eq $FixtureJson.facts.triple) { throw "target fact fixture $($Fixture.Name) is missing facts.triple" }
    if ($null -eq $FixtureJson.capabilities -or @($FixtureJson.capabilities).Count -eq 0) { throw "target fact fixture $($Fixture.Name) is missing capabilities" }
    $Stdio = @($FixtureJson.capabilities | Where-Object { $_.family -eq 'os.stdio' })
    if ($Stdio.Count -ne 1 -or $Stdio[0].availability -ne 'reserved_mapping_only') { throw "target fact fixture $($Fixture.Name) must reserve os.stdio without claiming availability" }
    if ($null -eq $FixtureJson.non_claims -or @($FixtureJson.non_claims).Count -eq 0) { throw "target fact fixture $($Fixture.Name) is missing non_claims" }
  }

  Invoke-HumLanguageProgramChecks $Hum

  $RunAdd = Read-NativeOutput 'run core add' $Hum @('run', 'examples/core/add.hum', '--entry', 'add', '--args', '2', '3')
  if ($RunAdd.Trim() -ne '5') { throw "hum run add expected 5, got `$RunAdd" }

  $RunDivideZero = Read-NativeOutputWithExit 'run core divide needs violation' $Hum @('run', 'examples/core/divide.hum', '--entry', 'divide', '--args', '10', '0')
  if ($RunDivideZero.ExitCode -ne 1) { throw "hum run divide zero expected exit 1, got $($RunDivideZero.ExitCode)" }
  if (-not $RunDivideZero.Output.Contains('caller did not satisfy needs: b != 0')) { throw "hum run divide zero expected caller needs blame, got $($RunDivideZero.Output)" }
  if (-not $RunDivideZero.Output.Contains('examples/core/divide.hum:12:')) { throw "hum run divide zero expected source span for needs predicate, got $($RunDivideZero.Output)" }

  $RunCountCompleted = Read-NativeOutput 'run core count_completed' $Hum @('run', 'examples/core/count_completed.hum', '--entry', 'count_completed', '--args', '[{done:true},{done:false},{done:true}]')
  if ($RunCountCompleted.Trim() -ne '2') { throw "hum run count_completed expected 2, got `$RunCountCompleted" }

  $RunWrongAdd = Read-NativeOutputWithExit 'run wrong add contract violation' $Hum @('run', 'fixtures/run/wrong_add_contract.hum', '--entry', 'add', '--args', '2', '3')
  if ($RunWrongAdd.ExitCode -ne 1) { throw "hum run wrong add expected exit 1, got $($RunWrongAdd.ExitCode)" }
  if (-not $RunWrongAdd.Output.Contains('task `add` did not satisfy ensures: result == a + b')) { throw "hum run wrong add expected task ensures blame, got $($RunWrongAdd.Output)" }

  $RunWordCount = Read-NativeOutput 'run probe word_count' $Hum @('run', 'examples/probes/word_count.hum', '--entry', 'count_hum_literal')
  if ($RunWordCount.Trim() -ne '2') { throw "hum run word_count expected 2, got `$RunWordCount" }

  $RunTaskListFlow = Read-NativeOutput 'run probe task_list_flow' $Hum @('run', 'examples/probes/task_list_flow.hum', '--entry', 'task_list_demo')
  if ($RunTaskListFlow.Trim() -ne '1') { throw "hum run task_list_flow expected 1, got `$RunTaskListFlow" }

  $RunTransactionOnce = Read-NativeOutput 'run probe transaction_once' $Hum @('run', 'examples/probes/transaction_once.hum', '--entry', 'transfer', '--args', '10')
  if ($RunTransactionOnce.Trim() -ne 'ok') { throw "hum run transaction_once expected ok, got `$RunTransactionOnce" }

  $RunSessionJBorrow = Read-NativeOutput 'run Session J borrow fixture' $Hum @('run', 'fixtures/ownership_check/session_j_borrow_pass.hum', '--entry', 'echo', '--args', '7')
  if ($RunSessionJBorrow.Trim() -ne '7') { throw "Session J borrow run expected 7, got `$RunSessionJBorrow" }

  $RunSessionJChange = Read-NativeOutput 'run Session J change fixture' $Hum @('run', 'fixtures/ownership_check/session_j_change_pass.hum', '--entry', 'increment', '--args', '7')
  if ($RunSessionJChange.Trim() -ne '8') { throw "Session J change run expected 8, got `$RunSessionJChange" }

  $RunSessionJConsume = Read-NativeOutput 'run Session J consume fixture' $Hum @('run', 'fixtures/ownership_check/session_j_consume_pass.hum', '--entry', 'consume_demo')
  if ($RunSessionJConsume.Trim() -ne '7') { throw "Session J consume run expected 7, got `$RunSessionJConsume" }

  . Invoke-HumUseAfterMoveRuntimeCheck $Hum

  $RunSessionJBorrowWrite = Read-NativeOutputWithExit 'run Session J borrowed-write misuse fixture' $Hum @('run', 'fixtures/ownership_check/session_j_borrow_write_fail.hum', '--entry', 'write_borrow', '--args', '7')
  if ($RunSessionJBorrowWrite.ExitCode -ne 2) { throw "Session J borrowed-write run expected exit 2, got $($RunSessionJBorrowWrite.ExitCode)" }
  if (-not $RunSessionJBorrowWrite.Output.Contains('H0802')) { throw "Session J borrowed-write run expected H0802, got $($RunSessionJBorrowWrite.Output)" }
  if (-not $RunSessionJBorrowWrite.Output.Contains('help:')) { throw "Session J borrowed-write run expected blame help, got $($RunSessionJBorrowWrite.Output)" }

  $RunSessionJDoubleConsume = Read-NativeOutputWithExit 'run Session J double-consume misuse fixture' $Hum @('run', 'fixtures/ownership_check/session_j_double_consume_fail.hum', '--entry', 'double_consume')
  if ($RunSessionJDoubleConsume.ExitCode -ne 2) { throw "Session J double-consume run expected exit 2, got $($RunSessionJDoubleConsume.ExitCode)" }
  if (-not $RunSessionJDoubleConsume.Output.Contains('H0801')) { throw "Session J double-consume run expected H0801, got $($RunSessionJDoubleConsume.Output)" }
  if (-not $RunSessionJDoubleConsume.Output.Contains('help:')) { throw "Session J double-consume run expected blame help, got $($RunSessionJDoubleConsume.Output)" }

  $RunSessionKMissingConsume = Read-NativeOutputWithExit 'run Session K missing-consume misuse fixture' $Hum @('run', 'fixtures/ownership_check/session_k_missing_consume_fail.hum', '--entry', 'transfer_missing', '--args', '0')
  if ($RunSessionKMissingConsume.ExitCode -ne 2) { throw "Session K missing-consume run expected exit 2, got $($RunSessionKMissingConsume.ExitCode)" }
  if (-not $RunSessionKMissingConsume.Output.Contains('H0803')) { throw "Session K missing-consume run expected H0803, got $($RunSessionKMissingConsume.Output)" }
  if (-not $RunSessionKMissingConsume.Output.Contains('help:')) { throw "Session K missing-consume run expected blame help, got $($RunSessionKMissingConsume.Output)" }

  $RunSessionKDoubleConsume = Read-NativeOutputWithExit 'run Session K double-consume misuse fixture' $Hum @('run', 'fixtures/ownership_check/session_k_double_consume_fail.hum', '--entry', 'transfer_double_consume')
  if ($RunSessionKDoubleConsume.ExitCode -ne 2) { throw "Session K double-consume run expected exit 2, got $($RunSessionKDoubleConsume.ExitCode)" }
  if (-not $RunSessionKDoubleConsume.Output.Contains('H0804')) { throw "Session K double-consume run expected H0804, got $($RunSessionKDoubleConsume.Output)" }
  if (-not $RunSessionKDoubleConsume.Output.Contains('commit')) { throw "Session K double-consume run expected prior commit blame, got $($RunSessionKDoubleConsume.Output)" }

  $RunSessionKBranchConsume = Read-NativeOutputWithExit 'run Session K branch-consume misuse fixture' $Hum @('run', 'fixtures/ownership_check/session_k_branch_consume_fail.hum', '--entry', 'branch_consume', '--args', '1')
  if ($RunSessionKBranchConsume.ExitCode -ne 2) { throw "Session K branch-consume run expected exit 2, got $($RunSessionKBranchConsume.ExitCode)" }
  if (-not $RunSessionKBranchConsume.Output.Contains('H0803')) { throw "Session K branch-consume run expected H0803, got $($RunSessionKBranchConsume.Output)" }
  if (-not $RunSessionKBranchConsume.Output.Contains('help:')) { throw "Session K branch-consume run expected blame help, got $($RunSessionKBranchConsume.Output)" }

  $RunSessionLParameterView = Read-NativeOutput 'run Session L parameter returned-view fixture' $Hum @('run', 'fixtures/ownership_check/session_l_return_parameter_view_pass.hum', '--entry', 'echo_view', '--args', 'hello hum')
  if ($RunSessionLParameterView.Trim() -ne 'hello hum') { throw "Session L parameter returned-view run expected hello hum, got `$RunSessionLParameterView" }

  $RunSessionLLocalView = Read-NativeOutputWithExit 'run Session L local returned-view misuse fixture' $Hum @('run', 'fixtures/ownership_check/session_l_return_view_local_fail.hum', '--entry', 'local_view')
  if ($RunSessionLLocalView.ExitCode -ne 2) { throw "Session L local returned-view run expected exit 2, got $($RunSessionLLocalView.ExitCode)" }
  if (-not $RunSessionLLocalView.Output.Contains('H0805')) { throw "Session L local returned-view run expected H0805, got $($RunSessionLLocalView.Output)" }
  if (-not $RunSessionLLocalView.Output.Contains('help:')) { throw "Session L local returned-view run expected blame help, got $($RunSessionLLocalView.Output)" }

  $RunSessionNFirstWord = Read-NativeOutput 'run Session N first_word derived returned-view fixture' $Hum @('run', 'examples/probes/first_word.hum', '--entry', 'first_word', '--args', 'hum language')
  if ($RunSessionNFirstWord.Trim() -ne 'hum') { throw "Session N first_word run expected hum, got `$RunSessionNFirstWord" }

  $RunSessionNLocalSlice = Read-NativeOutputWithExit 'run Session N local sub-view misuse fixture' $Hum @('run', 'fixtures/ownership_check/session_n_return_view_local_slice_fail.hum', '--entry', 'local_first_word')
  if ($RunSessionNLocalSlice.ExitCode -ne 2) { throw "Session N local sub-view run expected exit 2, got $($RunSessionNLocalSlice.ExitCode)" }
  if (-not $RunSessionNLocalSlice.Output.Contains('H0805')) { throw "Session N local sub-view run expected H0805, got $($RunSessionNLocalSlice.Output)" }
  if (-not $RunSessionNLocalSlice.Output.Contains('help:')) { throw "Session N local sub-view run expected blame help, got $($RunSessionNLocalSlice.Output)" }

  $RunSessionNLostProvenance = Read-NativeOutputWithExit 'run Session N lost-provenance misuse fixture' $Hum @('run', 'fixtures/ownership_check/session_n_return_view_lost_provenance_fail.hum', '--entry', 'lost_first_word', '--args', 'hum language')
  if ($RunSessionNLostProvenance.ExitCode -ne 2) { throw "Session N lost-provenance run expected exit 2, got $($RunSessionNLostProvenance.ExitCode)" }
  if (-not $RunSessionNLostProvenance.Output.Contains('H0805')) { throw "Session N lost-provenance run expected H0805, got $($RunSessionNLostProvenance.Output)" }
  if (-not $RunSessionNLostProvenance.Output.Contains('non-closed derivation chains remain rejected')) { throw "Session N lost-provenance run expected non-closed help, got $($RunSessionNLostProvenance.Output)" }
  $RunSessionOSwap = Read-NativeOutput 'run Session O swap_xy field-place fixture' $Hum @('run', 'examples/probes/field_places.hum', '--entry', 'swap_xy', '--args', '{x:1,y:2}')
  if ($RunSessionOSwap.Trim() -ne '{x: 2, y: 1}') { throw "Session O swap_xy run expected {x: 2, y: 1}, got `$RunSessionOSwap" }

  $RunSessionOComplete = Read-NativeOutput 'run Session O complete_item field-place fixture' $Hum @('run', 'fixtures/run/session_o_complete_item_field_place.hum', '--entry', 'complete_item_demo')
  if ($RunSessionOComplete.Trim() -ne '{done: true, title: hum}') { throw "Session O complete_item run expected done true with preserved title, got $($RunSessionOComplete)" }

  $RunSessionOBorrowField = Read-NativeOutputWithExit 'run Session O borrowed field-write misuse fixture' $Hum @('run', 'fixtures/ownership_check/session_o_field_write_borrow_fail.hum', '--entry', 'write_borrowed_field', '--args', '{x:1,y:2}')
  if ($RunSessionOBorrowField.ExitCode -ne 2) { throw "Session O borrowed field-write run expected exit 2, got $($RunSessionOBorrowField.ExitCode)" }
  if (-not $RunSessionOBorrowField.Output.Contains('H0802')) { throw "Session O borrowed field-write run expected H0802, got $($RunSessionOBorrowField.Output)" }
  if (-not $RunSessionOBorrowField.Output.Contains('point.x')) { throw "Session O borrowed field-write run expected point.x blame, got $($RunSessionOBorrowField.Output)" }
  if (-not $RunSessionOBorrowField.Output.Contains('help:')) { throw "Session O borrowed field-write run expected blame help, got $($RunSessionOBorrowField.Output)" }

  $RunSessionPBuilder = Read-NativeOutput 'run Session P builder fixture' $Hum @('run', 'examples/probes/list_builder.hum', '--entry', 'builder_demo')
  if ($RunSessionPBuilder.Trim() -ne '[parse, check, run]') { throw "Session P builder run expected [parse, check, run], got `$RunSessionPBuilder" }

  $RunSessionPBuilderContract = Read-NativeOutput 'run Session P builder contract fixture' $Hum @('run', 'examples/probes/list_builder.hum', '--entry', 'builder_contract_demo')
  if ($RunSessionPBuilderContract.Trim() -ne '3') { throw "Session P builder contract run expected 3, got `$RunSessionPBuilderContract" }

  $RunSessionPIterConflict = Read-NativeOutputWithExit 'run Session P iteration-conflict misuse fixture' $Hum @('run', 'fixtures/ownership_check/session_p_append_during_iteration_fail.hum', '--entry', 'append_during_iteration')
  if ($RunSessionPIterConflict.ExitCode -ne 2) { throw "Session P iteration-conflict run expected exit 2, got $($RunSessionPIterConflict.ExitCode)" }
  if (-not $RunSessionPIterConflict.Output.Contains('H0806')) { throw "Session P iteration-conflict run expected H0806, got $($RunSessionPIterConflict.Output)" }
  if (-not $RunSessionPIterConflict.Output.Contains('list_append')) { throw "Session P iteration-conflict run expected list_append blame, got $($RunSessionPIterConflict.Output)" }
  if (-not $RunSessionPIterConflict.Output.Contains('for each')) { throw "Session P iteration-conflict run expected loop blame, got $($RunSessionPIterConflict.Output)" }
  if (-not $RunSessionPIterConflict.Output.Contains('help:')) { throw "Session P iteration-conflict run expected help, got $($RunSessionPIterConflict.Output)" }

  $RunSessionPAddAfterFinish = Read-NativeOutputWithExit 'run Session P add-after-finish misuse fixture' $Hum @('run', 'fixtures/ownership_check/session_p_add_after_finish_fail.hum', '--entry', 'add_after_finish')
  if ($RunSessionPAddAfterFinish.ExitCode -ne 2) { throw "Session P add-after-finish run expected exit 2, got $($RunSessionPAddAfterFinish.ExitCode)" }
  if (-not $RunSessionPAddAfterFinish.Output.Contains('H0801')) { throw "Session P add-after-finish run expected H0801, got $($RunSessionPAddAfterFinish.Output)" }
  if (-not $RunSessionPAddAfterFinish.Output.Contains('help:')) { throw "Session P add-after-finish run expected help, got $($RunSessionPAddAfterFinish.Output)" }

  $RunSessionRDistinctFieldView = Read-NativeOutput 'run Session R distinct-field view fixture' $Hum @('run', 'examples/probes/field_views.hum', '--entry', 'distinct_field_view_survives', '--args', '{left:false,right:false}')
  if ($RunSessionRDistinctFieldView.Trim() -ne 'false') { throw "Session R distinct-field view run expected false, got $RunSessionRDistinctFieldView" }

  $RunSessionRCopyVsView = Read-NativeOutput 'run Session R copy-vs-view fixture' $Hum @('run', 'examples/probes/field_views.hum', '--entry', 'copy_survives_field_write', '--args', '{left:false,right:false}')
  if ($RunSessionRCopyVsView.Trim() -ne 'false') { throw "Session R copy-vs-view run expected false, got $RunSessionRCopyVsView" }

  $RunSessionRStalePoint = Read-NativeOutputWithExit 'run Session R stale point field-view misuse fixture' $Hum @('run', 'fixtures/ownership_check/session_r_stale_point_field_view_fail.hum', '--entry', 'stale_point_field_view', '--args', '{x:1,y:2}')
  if ($RunSessionRStalePoint.ExitCode -ne 2) { throw "Session R stale point field-view run expected exit 2, got $($RunSessionRStalePoint.ExitCode)" }
  if (-not $RunSessionRStalePoint.Output.Contains('H0807')) { throw "Session R stale point field-view run expected H0807, got $($RunSessionRStalePoint.Output)" }
  if (-not $RunSessionRStalePoint.Output.Contains('x_view')) { throw "Session R stale point field-view run expected x_view blame, got $($RunSessionRStalePoint.Output)" }
  if (-not $RunSessionRStalePoint.Output.Contains('point.x')) { throw "Session R stale point field-view run expected point.x write blame, got $($RunSessionRStalePoint.Output)" }
  if (-not $RunSessionRStalePoint.Output.Contains('re-borrow after the write')) { throw "Session R stale point field-view run expected repair help, got $($RunSessionRStalePoint.Output)" }

  $RunSessionRStaleItem = Read-NativeOutputWithExit 'run Session R stale item field-view misuse fixture' $Hum @('run', 'fixtures/ownership_check/session_r_stale_item_field_view_fail.hum', '--entry', 'stale_item_done_view', '--args', '{done:false,pinned:false}')
  if ($RunSessionRStaleItem.ExitCode -ne 2) { throw "Session R stale item field-view run expected exit 2, got $($RunSessionRStaleItem.ExitCode)" }
  if (-not $RunSessionRStaleItem.Output.Contains('H0807')) { throw "Session R stale item field-view run expected H0807, got $($RunSessionRStaleItem.Output)" }
  if (-not $RunSessionRStaleItem.Output.Contains('done_view')) { throw "Session R stale item field-view run expected done_view blame, got $($RunSessionRStaleItem.Output)" }
  if (-not $RunSessionRStaleItem.Output.Contains('item.done')) { throw "Session R stale item field-view run expected item.done write blame, got $($RunSessionRStaleItem.Output)" }

  $RunSessionSElementView = Read-NativeOutput 'run Session S element-view fixture' $Hum @('run', 'examples/probes/element_views.hum', '--entry', 'element_view_before_growth')
  if ($RunSessionSElementView.Trim() -ne 'parse') { throw "Session S element-view run expected parse, got $RunSessionSElementView" }

  $RunSessionSCopyVsView = Read-NativeOutput 'run Session S element copy-vs-view fixture' $Hum @('run', 'examples/probes/element_views.hum', '--entry', 'copied_element_survives_growth')
  if ($RunSessionSCopyVsView.Trim() -ne 'parse') { throw "Session S copied element run expected parse, got $RunSessionSCopyVsView" }

  $RunSessionSStaleElement = Read-NativeOutputWithExit 'run Session S stale element-view misuse fixture' $Hum @('run', 'fixtures/ownership_check/session_s_stale_element_view_fail.hum', '--entry', 'stale_element_view_after_append')
  if ($RunSessionSStaleElement.ExitCode -ne 2) { throw "Session S stale element-view run expected exit 2, got $($RunSessionSStaleElement.ExitCode)" }
  if (-not $RunSessionSStaleElement.Output.Contains('H0807')) { throw "Session S stale element-view run expected H0807, got $($RunSessionSStaleElement.Output)" }
  if (-not $RunSessionSStaleElement.Output.Contains('first_view')) { throw "Session S stale element-view run expected first_view blame, got $($RunSessionSStaleElement.Output)" }
  if (-not $RunSessionSStaleElement.Output.Contains('items[0]')) { throw "Session S stale element-view run expected items[0] source, got $($RunSessionSStaleElement.Output)" }
  if (-not $RunSessionSStaleElement.Output.Contains('list_append grew items')) { throw "Session S stale element-view run expected append site, got $($RunSessionSStaleElement.Output)" }
  if (-not $RunSessionSStaleElement.Output.Contains('re-borrow after the append')) { throw "Session S stale element-view run expected repair help, got $($RunSessionSStaleElement.Output)" }

  $RunSessionSOverlap = Read-NativeOutputWithExit 'run Session S H0806/H0807 overlap fixture' $Hum @('run', 'fixtures/ownership_check/session_s_append_iteration_view_overlap_fail.hum', '--entry', 'append_during_iteration_with_element_view')
  if ($RunSessionSOverlap.ExitCode -ne 2) { throw "Session S overlap run expected exit 2, got $($RunSessionSOverlap.ExitCode)" }
  if (-not $RunSessionSOverlap.Output.Contains('H0806')) { throw "Session S overlap run expected H0806, got $($RunSessionSOverlap.Output)" }
  if ($RunSessionSOverlap.Output.Contains('H0807')) { throw "Session S overlap run must not also report H0807, got $($RunSessionSOverlap.Output)" }
  if (-not $RunSessionSOverlap.Output.Contains('list_append')) { throw "Session S overlap run expected list_append blame, got $($RunSessionSOverlap.Output)" }
  if (-not $RunSessionSOverlap.Output.Contains('for each')) { throw "Session S overlap run expected loop blame, got $($RunSessionSOverlap.Output)" }

  $RunSessionTWrongSwap = Read-NativeOutputWithExit 'run Session T wrong-swap old() sabotage fixture' $Hum @('run', 'fixtures/run/session_t_wrong_swap_contract.hum', '--entry', 'wrong_swap_demo')
  if ($RunSessionTWrongSwap.ExitCode -ne 1) { throw "Session T wrong-swap run expected exit 1, got $($RunSessionTWrongSwap.ExitCode)" }
  if (-not $RunSessionTWrongSwap.Output.Contains('H0703')) { throw "Session T wrong-swap run expected H0703, got $($RunSessionTWrongSwap.Output)" }
  if (-not $RunSessionTWrongSwap.Output.Contains('result.x == old(point.y)')) { throw "Session T wrong-swap run expected old() contract text, got $($RunSessionTWrongSwap.Output)" }

  $RunSessionTOldInNeeds = Read-NativeOutputWithExit 'run Session AF old-in-needs semantic boundary fixture' $Hum @('run', 'fixtures/run/session_t_old_in_needs_prose.hum', '--entry', 'old_in_needs_demo')
  if ($RunSessionTOldInNeeds.ExitCode -ne 2) { throw "Session AF old-in-needs run expected exit 2, got $($RunSessionTOldInNeeds.ExitCode)" }
  if (-not $RunSessionTOldInNeeds.Output.Contains('H0704')) { throw "Session AF old-in-needs run expected H0704, got $($RunSessionTOldInNeeds.Output)" }

  $RunSessionTBuilderLen = Read-NativeOutputWithExit 'run Session T builder list_len contract fixture' $Hum @('run', 'examples/probes/list_builder.hum', '--entry', 'builder_demo')
  if ($RunSessionTBuilderLen.ExitCode -ne 0) { throw "Session T builder list_len run expected exit 0, got $($RunSessionTBuilderLen.ExitCode)" }
  if ($RunSessionTBuilderLen.Output.Contains('list_len(result) == 3') -and $RunSessionTBuilderLen.Output.Contains('H0701')) {
    if ($RunSessionTBuilderLen.Output -match 'H0701[^\r\n]*list_len') { throw "Session T list_len contract must be checked, not prose: $($RunSessionTBuilderLen.Output)" }
  }

  foreach ($Positive in @(
    @{ File = 'examples/probes/word_count.hum'; Entry = 'count_hum_literal'; Expected = '2' },
    @{ File = 'examples/probes/list_builder.hum'; Entry = 'builder_demo'; Expected = '[parse, check, run]' },
    @{ File = 'examples/probes/element_views.hum'; Entry = 'element_view_before_growth'; Expected = 'parse' }
  )) {
    $RunPredicateV2 = Read-NativeOutputWithExit "run Session AF positive $($Positive.Entry)" $Hum @('run', $Positive.File, '--entry', $Positive.Entry)
    if ($RunPredicateV2.ExitCode -ne 0 -or $RunPredicateV2.Output.Trim() -ne $Positive.Expected) { throw "Session AF positive $($Positive.Entry) expected $($Positive.Expected), got $($RunPredicateV2.Output)" }
    if ($RunPredicateV2.Output.Contains('H0701') -or $RunPredicateV2.Output.Contains('H0704')) { throw "Session AF positive $($Positive.Entry) must be executable without H0701/H0704" }
  }

  foreach ($Wrong in @(
    @{ File = 'fixtures/run/session_af_predicate_v2_wrong_count_fail.hum'; Entry = 'wrong_count' },
    @{ File = 'fixtures/run/session_af_predicate_v2_wrong_content_fail.hum'; Entry = 'wrong_content' },
    @{ File = 'fixtures/run/session_af_predicate_v2_wrong_text_fail.hum'; Entry = 'wrong_text' },
    @{ File = 'fixtures/run/session_af_predicate_v2_valid_neighbor_fail.hum'; Entry = 'valid_neighbor' }
  )) {
    $RunPredicateV2Wrong = Read-NativeOutputWithExit "run Session AF wrong implementation $($Wrong.Entry)" $Hum @('run', $Wrong.File, '--entry', $Wrong.Entry)
    if ($RunPredicateV2Wrong.ExitCode -ne 1 -or -not $RunPredicateV2Wrong.Output.Contains('H0703') -or $RunPredicateV2Wrong.Output.Contains('H0704')) { throw "Session AF wrong implementation must be exactly H0703: $($RunPredicateV2Wrong.Output)" }
  }

  $PredicateV2Human = Read-NativeOutputWithExit 'full type Session AF typed rejection' $Hum @('full-type-check', 'fixtures/full_type_check/session_af_predicate_v2_text_uint_fail.hum')
  $PredicateV2Json = Read-NativeOutputWithExit 'full type JSON Session AF typed rejection' $Hum @('full-type-check', '--format', 'json', 'fixtures/full_type_check/session_af_predicate_v2_text_uint_fail.hum')
  foreach ($Evidence in @($PredicateV2Human.Output, $PredicateV2Json.Output)) {
    foreach ($Expected in @('H0704', 'rejected_executable_predicate_semantics_v2', 'cross_type_comparison_v2', 'Text', 'integer literal', 'intent_span', 'offending_span')) {
      if (-not $Evidence.Contains($Expected)) { throw "Session AF H0704 evidence missing ${Expected}: $Evidence" }
    }
  }
  $PredicateV2Run = Read-NativeOutputWithExit 'run Session AF typed rejection preflight' $Hum @('run', 'fixtures/full_type_check/session_af_predicate_v2_text_uint_fail.hum', '--entry', 'wrong_type', '--args', 'text')
  if ($PredicateV2Run.ExitCode -ne 2 -or -not $PredicateV2Run.Output.Contains('H0704') -or $PredicateV2Run.Output.Contains('H0701') -or $PredicateV2Run.Output.Contains('runtime trap')) { throw "Session AF typed rejection must be H0704 preflight without prose/trap: $($PredicateV2Run.Output)" }

  foreach ($Prose in @('fixtures/run/session_af_predicate_v2_prose_warning.hum','fixtures/run/session_af_predicate_v2_quoted_prose_warning.hum')) {
    $PredicateV2Prose = Read-NativeOutputWithExit 'run Session AF honest prose' $Hum @('run', $Prose)
    if ($PredicateV2Prose.ExitCode -ne 0 -or -not $PredicateV2Prose.Output.Contains('H0701') -or $PredicateV2Prose.Output.Contains('H0704')) { throw "Session AF prose boundary must remain H0701: $($PredicateV2Prose.Output)" }
  }

  foreach ($Malformed in @(
    @{ File = 'fixtures/run/session_af_predicate_v2_malformed_neighbor_fail.hum'; Entry = 'malformed_neighbor' },
    @{ File = 'fixtures/run/session_af_predicate_v2_lone_bang_fail.hum'; Entry = 'lone_bang' }
  )) {
    $PredicateV2Malformed = Read-NativeOutputWithExit 'run Session AF malformed boundary' $Hum @('run', $Malformed.File, '--entry', $Malformed.Entry)
    if ($PredicateV2Malformed.ExitCode -ne 2 -or -not $PredicateV2Malformed.Output.Contains('H0704') -or $PredicateV2Malformed.Output.Contains('H0701') -or $PredicateV2Malformed.Output.Contains('runtime trap')) { throw "Session AF malformed boundary must be exact H0704: $($PredicateV2Malformed.Output)" }
  }

  foreach ($PositiveInequality in @(
    @{ Entry = 'text_inequality'; Expected = 'parse' },
    @{ Entry = 'list_inequality'; Expected = '[parse, check]' }
  )) {
    $Run = Read-NativeOutputWithExit "run Session AF positive inequality $($PositiveInequality.Entry)" $Hum @('run', 'fixtures/run/session_af_predicate_v2_inequality_pass.hum', '--entry', $PositiveInequality.Entry)
    if ($Run.ExitCode -ne 0 -or $Run.Output.Trim() -ne $PositiveInequality.Expected) { throw "Session AF positive inequality failed: $($Run.Output)" }
  }
  foreach ($FalseInequality in @('false_text_inequality', 'false_list_inequality')) {
    $Run = Read-NativeOutputWithExit "run Session AF false inequality $FalseInequality" $Hum @('run', 'fixtures/run/session_af_predicate_v2_inequality_fail.hum', '--entry', $FalseInequality)
    if ($Run.ExitCode -ne 1 -or [regex]::Matches($Run.Output, 'error\[H0703\]').Count -ne 1 -or $Run.Output.Contains('H0704')) { throw "Session AF false inequality must be exactly H0703: $($Run.Output)" }
  }

  $PredicateV2Places = 'fixtures/full_type_check/session_af_predicate_v2_places_fail.hum'
  foreach ($SurfaceName in @('resolve', 'type-env', 'type-check', 'core-preview', 'core-lower', 'core-verify')) {
    $Surface = Read-NativeOutputWithExit "Session AF structured place facts $SurfaceName" $Hum @($SurfaceName, '--format', 'json', $PredicateV2Places)
    if ($Surface.ExitCode -ne 0) { throw "Session AF place fixture unexpectedly blocked $SurfaceName" }
    Assert-Json "Session AF structured place facts $SurfaceName" $Surface.Output
    foreach ($Expected in @('predicate_place_facts', 'scope_id', 'root_definition_id', 'definition_id', 'resolution', 'eligibility', 'missing_value', 'helper_task', 'text_value', 'result')) {
      if (-not $Surface.Output.Contains($Expected)) { throw "Session AF $SurfaceName place facts missing $Expected" }
    }
  }
  $PlaceFullType = Read-NativeOutputWithExit 'Session AF structured place facts full type' $Hum @('full-type-check', '--format', 'json', $PredicateV2Places)
  if ($PlaceFullType.ExitCode -ne 1) { throw 'Session AF place fixture must block full type' }
  Assert-Json 'Session AF structured place facts full type' $PlaceFullType.Output
  foreach ($Expected in @('"places"', 'scope_id', 'root_definition_id', 'definition_id', 'resolution', 'eligibility', 'predicate_place_unresolved_v2', 'predicate_place_ineligible_v2', 'cross_type_comparison_v2')) {
    if (-not $PlaceFullType.Output.Contains($Expected)) { throw "Session AF full type place facts missing $Expected" }
  }
  $CrossType = @((($PlaceFullType.Output | ConvertFrom-Json).predicate_facts) | Where-Object { $_.reason -eq 'cross_type_comparison_v2' })
  if ($CrossType.Count -ne 1 -or $CrossType[0].offending_span.column -le $CrossType[0].places[0].span.column) { throw 'Session AF cross-type H0704 must blame the mismatched right operand, not its left place or operator' }
  $PlaceGraph = Read-NativeOutputWithExit 'Session AF structured place facts graph' $Hum @('graph', $PredicateV2Places)
  if ($PlaceGraph.ExitCode -ne 0) { throw 'Session AF place fixture graph must remain available' }
  Assert-Json 'Session AF structured place facts graph' $PlaceGraph.Output
  if (-not $PlaceGraph.Output.Contains('predicate_place_facts') -or -not $PlaceGraph.Output.Contains('missing_value')) { throw 'Session AF graph must expose structured predicate place facts' }
  foreach ($MalformedPlace in @('item..done == true', '.item == true', 'item. == true')) {
    if (-not $PlaceFullType.Output.Contains($MalformedPlace)) { throw "Session AF malformed place matrix missing $MalformedPlace" }
  }

  $Aggregate = Read-NativeOutputWithExit 'run Session AF aggregate malformed candidates' $Hum @('run', 'fixtures/full_type_check/session_af_predicate_v2_boundary_fail.hum', '--entry', 'malformed_boundaries')
  if ($Aggregate.ExitCode -ne 2 -or [regex]::Matches($Aggregate.Output, 'error\[H0704\]').Count -ne 19 -or $Aggregate.Output.Contains('runtime trap')) { throw "Session AF runtime must aggregate all 19 independent H0704 rows exactly once: $($Aggregate.Output)" }

  $Reachable = Read-NativeChannelsWithExit 'run Session AF reachable malformed callee before output' $Hum @('run', 'fixtures/run/session_af_predicate_v2_reachable_callee_fail.hum', '--allow', 'stdout.write')
  if ($Reachable.ExitCode -ne 2 -or $Reachable.Stdout -ne '' -or [regex]::Matches($Reachable.Stderr, 'error\[H0704\]').Count -ne 1 -or $Reachable.Stderr.Contains('runtime trap')) { throw 'Session AF reachable malformed callee must reject with exactly one H0704 and exit 2 before output or any generic trap' }
  $MixedPredicateTypeJson = Read-NativeOutputWithExit 'full type Session AF mixed predicate and body type failure' $Hum @('full-type-check', '--format', 'json', 'fixtures/run/session_af_predicate_v2_mixed_full_type_fail.hum')
  if ($MixedPredicateTypeJson.ExitCode -ne 1) { throw 'Session AF mixed fixture must block full type' }
  Assert-Json 'full type Session AF mixed predicate and body type failure' $MixedPredicateTypeJson.Output
  $MixedPredicateTypeParsed = $MixedPredicateTypeJson.Output | ConvertFrom-Json
  $MixedH0704 = @($MixedPredicateTypeParsed.predicate_facts | Where-Object { $_.diagnostic_code -eq 'H0704' })
  if ($MixedPredicateTypeParsed.summary.rejected_statements -ne 1 -or $MixedPredicateTypeParsed.summary.unchecked_statements -ne 0 -or $MixedPredicateTypeParsed.summary.unsupported_statements -ne 0 -or $MixedH0704.Count -ne 1 -or $MixedPredicateTypeParsed.summary.blocking_issues -ne 2) { throw 'Session AF mixed fixture must contain exactly one rejected body statement and one H0704 with no third blocker' }
  $MixedPredicateType = Read-NativeChannelsWithExit 'run Session AF mixed predicate and full-type failure' $Hum @('run', 'fixtures/run/session_af_predicate_v2_mixed_full_type_fail.hum')
  if ($MixedPredicateType.ExitCode -ne 1 -or $MixedPredicateType.Stdout -ne '' -or -not $MixedPredicateType.Stderr.Contains('rejected_statement_type_mismatch_v0') -or -not $MixedPredicateType.Stderr.Contains('H0704') -or $MixedPredicateType.Stderr.Contains('runtime trap')) { throw 'Session AF mixed full-type failures must remain exit 1 and preserve exactly the predicate and independent type evidence without a trap' }

  $CallablePositive = 'examples/probes/passed_pure_callable.hum'
  $CallablePositiveSource = Get-Content -Raw -LiteralPath $CallablePositive
  if ($CallablePositiveSource.Contains('allocates:')) { throw 'Session AL pinned positive source must not add an allocation declaration' }
  $CallableFirst = Read-NativeChannelsWithExit 'run Session AL passed pure callable first fresh run' $Hum @('run', $CallablePositive, '--entry', 'run_passed_callable')
  $CallableSecond = Read-NativeChannelsWithExit 'run Session AL passed pure callable second fresh run' $Hum @('run', $CallablePositive, '--entry', 'run_passed_callable')
  foreach ($Run in @($CallableFirst, $CallableSecond)) {
    if ($Run.ExitCode -ne 0 -or $Run.Stdout -ne "42`n" -or $Run.Stderr -ne '') { throw "Session AL positive must produce exact bytes 34 32 0A with empty stderr: stdout=$($Run.Stdout) stderr=$($Run.Stderr)" }
  }
  if ($CallableFirst.Stdout -ne $CallableSecond.Stdout -or $CallableFirst.Stderr -ne $CallableSecond.Stderr -or $CallableFirst.ExitCode -ne $CallableSecond.ExitCode) { throw 'Session AL fresh runs must be byte-identical' }

  foreach ($Surface in @('resolve','type-env','type-check','full-type-check','effect-check','ownership-check','resource-check','core-preview','core-lower','core-verify')) {
    $CallableSurface = Read-NativeOutputWithExit "Session AL positive $Surface JSON" $Hum @($Surface, '--format', 'json', $CallablePositive)
    if ($CallableSurface.ExitCode -ne 0) { throw "Session AL positive blocked $Surface" }
    Assert-Json "Session AL positive $Surface JSON" $CallableSurface.Output
    foreach ($Expected in @('canonical_callable_semantic_spine_am_v0','accepted_al_v0','closed_empty_v0','failure_root','none','application_facts')) {
      if (-not $CallableSurface.Output.Contains($Expected)) { throw "Session AL $Surface missing $Expected" }
    }
    if ($CallableSurface.Output.Contains('H1401') -or $CallableSurface.Output.Contains('H1402')) { throw "Session AL positive unexpectedly contains callable diagnostics in $Surface" }
    if ($Surface.StartsWith('core-') -and -not $CallableSurface.Output.Contains('core_nodes')) { throw "Session AL $Surface must expose callable Core nodes" }
  }
  $CallableGraph = Read-NativeOutputWithExit 'Session AL positive graph' $Hum @('graph', $CallablePositive)
  if ($CallableGraph.ExitCode -ne 0) { throw 'Session AL graph positive blocked' }
  Assert-Json 'Session AL positive graph' $CallableGraph.Output
  foreach ($Expected in @('definition','value_use','passed_as_argument','parameter_bind','application')) {
    if (-not $CallableGraph.Output.Contains($Expected)) { throw "Session AL graph missing $Expected edge" }
  }

  $CallableLexical = Read-NativeOutputWithExit 'run Session AL lexical identity fixture' $Hum @('run', 'fixtures/callable/session_al_lexical_identity_pass.hum', '--entry', 'run_tool')
  if ($CallableLexical.ExitCode -ne 0 -or $CallableLexical.Output.Trim() -ne '42') { throw "Session AL lexical identity must select the nested resolved task: $($CallableLexical.Output)" }
  $CallableShadowedInvalid = Read-NativeChannelsWithExit 'run Session AL shadowed invalid receiver identity' $Hum @('run', 'fixtures/callable/session_al_shadowed_invalid_receiver_pass.hum', '--entry', 'run_tool')
  if ($CallableShadowedInvalid.ExitCode -ne 0 -or $CallableShadowedInvalid.Stdout.Trim() -ne '42' -or $CallableShadowedInvalid.Stderr.Contains('H0605') -or $CallableShadowedInvalid.Stderr.Contains('H1401') -or $CallableShadowedInvalid.Stderr.Contains('H1402') -or $CallableShadowedInvalid.Stderr.Contains('runtime trap')) { throw 'Session AL runtime reachability must follow the resolver-owned app-local receiver identity' }
  $CallableSelectedInvalidReceiver = Read-NativeChannelsWithExit 'run Session AL selected invalid receiver H0605' $Hum @('run', 'fixtures/callable/session_al_selected_invalid_receiver_fail.hum', '--entry', 'run_tool', '--args', '1')
  if ($CallableSelectedInvalidReceiver.ExitCode -ne 2 -or $CallableSelectedInvalidReceiver.Stdout -ne '' -or [regex]::Matches($CallableSelectedInvalidReceiver.Stderr, 'error\[H0605\]').Count -ne 1 -or $CallableSelectedInvalidReceiver.Stderr.Contains('H1401') -or $CallableSelectedInvalidReceiver.Stderr.Contains('H1402') -or $CallableSelectedInvalidReceiver.Stderr.Contains('runtime trap')) { throw 'Session AL genuinely selected invalid receiver must retain H0605 ownership' }

  foreach ($Misuse in @(
    @{ File = 'fixtures/callable/session_al_wrong_input_fail.hum'; Entry = 'run'; Code = 'H1402' },
    @{ File = 'fixtures/callable/session_al_wrong_result_fail.hum'; Entry = 'run'; Code = 'H1402' },
    @{ File = 'fixtures/callable/session_al_fallible_task_fail.hum'; Entry = 'run'; Code = 'H1402' },
    @{ File = 'fixtures/callable/session_al_unproven_row_fail.hum'; Entry = 'run'; Code = 'H1402' },
    @{ File = 'fixtures/callable/session_al_unresolved_value_fail.hum'; Entry = 'run'; Code = 'H0601' },
    @{ File = 'fixtures/callable/session_al_non_task_value_fail.hum'; Entry = 'run'; Code = 'H1401' },
    @{ File = 'fixtures/callable/session_al_stored_callable_fail.hum'; Entry = 'apply_once'; Code = 'H1401' },
    @{ File = 'fixtures/callable/session_al_set_transport_fail.hum'; Entry = 'apply_once'; Code = 'H1401' },
    @{ File = 'fixtures/callable/session_al_compound_transport_fail.hum'; Entry = 'apply_once'; Code = 'H1401' },
    @{ File = 'fixtures/callable/session_al_save_transport_fail.hum'; Entry = 'apply_once'; Code = 'H1401' },
    @{ File = 'fixtures/callable/session_al_zero_application_fail.hum'; Entry = 'apply_once'; Code = 'H1401' },
    @{ File = 'fixtures/callable/session_al_multiple_application_fail.hum'; Entry = 'apply_once'; Code = 'H1401' },
    @{ File = 'fixtures/callable/session_al_permission_type_fail.hum'; Entry = 'apply_once'; Code = 'H1401' },
    @{ File = 'fixtures/callable/session_al_permission_argument_fail.hum'; Entry = 'apply_once'; Code = 'H1401' },
    @{ File = 'fixtures/callable/session_al_parameter_hws_fail.hum'; Entry = 'apply_once'; Code = 'H1401' },
    @{ File = 'fixtures/callable/session_al_argument_hws_fail.hum'; Entry = 'run'; Code = 'H1401' },
    @{ File = 'fixtures/callable/session_al_missing_indirect_close_fail.hum'; Entry = 'apply_once'; Code = 'H1401' },
    @{ File = 'fixtures/callable/session_al_mismatched_delimiter_fail.hum'; Entry = 'apply_once'; Code = 'H1401' },
    @{ File = 'fixtures/callable/session_al_zero_indirect_arguments_fail.hum'; Entry = 'apply_once'; Code = 'H1402' },
    @{ File = 'fixtures/callable/session_al_two_indirect_arguments_fail.hum'; Entry = 'apply_once'; Code = 'H1402' },
    @{ File = 'fixtures/callable/session_al_extra_indirect_close_fail.hum'; Entry = 'apply_once'; Code = 'H1401' },
    @{ File = 'fixtures/callable/session_al_trailing_indirect_prose_fail.hum'; Entry = 'apply_once'; Code = 'H1401' },
    @{ File = 'fixtures/callable/session_al_chained_application_fail.hum'; Entry = 'apply_once'; Code = 'H1401' },
    @{ File = 'fixtures/callable/session_al_nested_application_fail.hum'; Entry = 'apply_once'; Code = 'H1401' },
    @{ File = 'fixtures/callable/session_al_returned_callable_fail.hum'; Entry = 'apply_once'; Code = 'H1401' },
    @{ File = 'fixtures/callable/session_al_anonymous_callable_fail.hum'; Entry = 'run'; Code = 'H1401' },
    @{ File = 'fixtures/callable/session_al_nested_callable_escape_fail.hum'; Entry = 'apply_once'; Code = 'H1401' },
    @{ File = 'fixtures/callable/session_al_recursive_relationship_fail.hum'; Entry = 'run'; Code = 'H1401' },
    @{ File = 'fixtures/callable/session_al_zero_target_params_fail.hum'; Entry = 'run'; Code = 'H1402' },
    @{ File = 'fixtures/callable/session_al_multiple_target_params_fail.hum'; Entry = 'run'; Code = 'H1402' }
  )) {
    $CallableStages = if ($Misuse.Code -eq 'H1402') {
      foreach ($EarlySurface in @('resolve','type-env')) {
        $CallableEarlySurface = Read-NativeOutputWithExit "Session AL H1402 deferred through $EarlySurface $($Misuse.File)" $Hum @($EarlySurface, '--format', 'json', $Misuse.File)
        if ($CallableEarlySurface.ExitCode -ne 0 -or $CallableEarlySurface.Output.Contains('H1402')) { throw "Session AL H1402 must wait for ordinary typing at ${EarlySurface}: $($Misuse.File)" }
      }
      @('type-check','full-type-check','effect-check','ownership-check','resource-check','core-preview','core-lower','core-verify')
    } else {
      @('resolve','type-env','type-check','full-type-check','effect-check','ownership-check','resource-check','core-preview','core-lower','core-verify')
    }
    foreach ($Surface in $CallableStages) {
      foreach ($Format in @('human','json')) {
        $CallableMisuseSurface = Read-NativeOutputWithExit "Session AL misuse $Surface $Format $($Misuse.File)" $Hum @($Surface, '--format', $Format, $Misuse.File)
        if ($CallableMisuseSurface.ExitCode -ne 1) { throw "Session AL misuse must block $Surface ${Format}: $($Misuse.File)" }
        if ($Format -eq 'json') { Assert-Json "Session AL misuse $Surface JSON $($Misuse.File)" $CallableMisuseSurface.Output }
        $CallableExpectedEvidence = if ($Misuse.Code.StartsWith('H140')) { @($Misuse.Code, 'detail_reason', 'primary_span', 'help', 'related') } else { @($Misuse.Code) }
        foreach ($Expected in $CallableExpectedEvidence) {
          if (-not $CallableMisuseSurface.Output.Contains($Expected)) { throw "Session AL misuse $Surface $Format lacks ${Expected}: $($Misuse.File)" }
        }
      }
    }
    $CallableMisuseRun = Read-NativeChannelsWithExit "Session AL misuse runtime $($Misuse.File)" $Hum @('run', $Misuse.File, '--entry', $Misuse.Entry)
    if ($CallableMisuseRun.ExitCode -ne 2 -or $CallableMisuseRun.Stdout -ne '' -or -not $CallableMisuseRun.Stderr.Contains($Misuse.Code) -or $CallableMisuseRun.Stderr.Contains('runtime trap')) { throw "Session AL misuse must preflight before output without a trap: $($Misuse.File)" }
  }

  foreach ($Surface in @('resolve','type-env','type-check','full-type-check','effect-check','ownership-check','resource-check','core-preview','core-lower','core-verify')) {
    foreach ($Format in @('human','json')) {
      $CallableCrossFile = Read-NativeOutputWithExit "Session AL cross-file H1401 $Surface $Format" $Hum @($Surface, '--format', $Format, 'fixtures/callable/session_al_cross_file_fail')
      if ($CallableCrossFile.ExitCode -ne 1 -or -not $CallableCrossFile.Output.Contains('H1401') -or -not $CallableCrossFile.Output.Contains('cross_file_callable_value_unsupported_v0') -or -not $CallableCrossFile.Output.Contains('related')) { throw "Session AL cross-file callable boundary must be owned by H1401 with relationship spans in $Surface $Format" }
      if ($Format -eq 'json') { Assert-Json "Session AL cross-file H1401 $Surface JSON" $CallableCrossFile.Output }
    }
  }
  $CallableUnknownResolve = Read-NativeOutputWithExit 'Session AL unknown ordinary type resolver precedence' $Hum @('resolve', '--format', 'json', 'fixtures/callable/session_al_unknown_ordinary_type_fail.hum')
  if ($CallableUnknownResolve.ExitCode -ne 0 -or $CallableUnknownResolve.Output.Contains('H1402')) { throw 'Session AL unknown ordinary type must not be claimed by H1402 during resolution' }
  $CallableUnknownType = Read-NativeOutputWithExit 'Session AL unknown ordinary type H0605 precedence' $Hum @('type-check', '--format', 'json', 'fixtures/callable/session_al_unknown_ordinary_type_fail.hum')
  if ($CallableUnknownType.ExitCode -ne 1 -or -not $CallableUnknownType.Output.Contains('H0605') -or $CallableUnknownType.Output.Contains('H1402')) { throw 'Session AL unknown ordinary type must be owned only by H0605' }
  foreach ($Surface in @('full-type-check','effect-check','ownership-check','resource-check','core-preview','core-lower','core-verify')) {
    foreach ($Format in @('human','json')) {
      $CallableUnknownLater = Read-NativeOutputWithExit "Session AL unknown ordinary type $Surface $Format" $Hum @($Surface, '--format', $Format, 'fixtures/callable/session_al_unknown_ordinary_type_fail.hum')
      if ($CallableUnknownLater.ExitCode -ne 1 -or [regex]::Matches($CallableUnknownLater.Output, 'H0605').Count -lt 1 -or $CallableUnknownLater.Output.Contains('H1402') -or $CallableUnknownLater.Output.Contains('runtime trap')) { throw "Session AL unknown ordinary type must preserve H0605 through $Surface $Format" }
      if ($Format -eq 'json') { Assert-Json "Session AL unknown ordinary type $Surface JSON" $CallableUnknownLater.Output }
    }
  }
  $CallableUnknownRun = Read-NativeChannelsWithExit 'Session AL unknown ordinary type runtime preflight' $Hum @('run', 'fixtures/callable/session_al_unknown_ordinary_type_fail.hum', '--entry', 'unknown', '--args', '1')
  if ($CallableUnknownRun.ExitCode -ne 2 -or $CallableUnknownRun.Stdout -ne '' -or [regex]::Matches($CallableUnknownRun.Stderr, 'error\[H0605\]').Count -ne 1 -or $CallableUnknownRun.Stderr.Contains('H1402') -or $CallableUnknownRun.Stderr.Contains('runtime trap')) { throw 'Session AL unknown ordinary type must preflight as exactly H0605 before runtime' }
  $CallableUnknownRoute = Read-NativeChannelsWithExit 'Session AL reachable callable target H0605 preflight' $Hum @('run', 'fixtures/callable/session_al_unknown_ordinary_type_fail.hum', '--entry', 'run', '--args', '1')
  if ($CallableUnknownRoute.ExitCode -ne 2 -or $CallableUnknownRoute.Stdout -ne '' -or [regex]::Matches($CallableUnknownRoute.Stderr, 'error\[H0605\]').Count -ne 1 -or $CallableUnknownRoute.Stderr.Contains('H1402') -or $CallableUnknownRoute.Stderr.Contains('runtime trap')) { throw 'Session AL H0605 must follow the selected callable route before runtime' }
  $CallableHealthyUnrelated = Read-NativeChannelsWithExit 'Session AL unrelated unknown type does not block healthy entry' $Hum @('run', 'fixtures/callable/session_al_unrelated_unknown_type_pass.hum', '--entry', 'healthy')
  if ($CallableHealthyUnrelated.ExitCode -ne 0 -or $CallableHealthyUnrelated.Stdout.Trim() -ne '7' -or $CallableHealthyUnrelated.Stderr.Contains('H0605') -or $CallableHealthyUnrelated.Stderr.Contains('runtime trap')) { throw 'Session AL H0605 runtime preflight must be scoped to the selected reachable route' }
  $CallableResourceNonparticipant = Read-NativeOutputWithExit 'Session AL unrelated resource task remains checked' $Hum @('resource-check', '--format', 'json', 'fixtures/callable/session_al_resource_nonparticipant_fail.hum')
  if ($CallableResourceNonparticipant.ExitCode -ne 1 -or -not $CallableResourceNonparticipant.Output.Contains('hum_resource_item_unrelated') -or -not $CallableResourceNonparticipant.Output.Contains('rejected_missing_allocation_declaration_v0')) { throw 'Session AL resource exemption must apply only to exact callable participants' }
  $CallableOuterClose = Read-NativeOutputWithExit 'Session AL malformed outer task header' $Hum @('check', 'fixtures/callable/session_al_missing_outer_close_fail.hum')
  if ($CallableOuterClose.ExitCode -ne 1 -or -not $CallableOuterClose.Output.Contains('H0007') -or $CallableOuterClose.Output.Contains('H1401')) { throw 'Session AL malformed outer task header must remain owned by H0007' }
  $CallableMixed = Read-NativeOutputWithExit 'Session AL mixed callable and body type errors' $Hum @('full-type-check', '--format', 'json', 'fixtures/callable/session_al_mixed_body_type_fail.hum')
  if ($CallableMixed.ExitCode -ne 1) { throw 'Session AL mixed fixture must block full type' }
  Assert-Json 'Session AL mixed callable and body type errors' $CallableMixed.Output
  $CallableMixedJson = $CallableMixed.Output | ConvertFrom-Json
  if ($CallableMixedJson.summary.rejected_statements -ne 1 -or $CallableMixedJson.summary.accepted_statements -ne 1 -or $CallableMixedJson.summary.unchecked_statements -ne 1 -or $CallableMixedJson.callable_facts.diagnostics -ne 1 -or -not $CallableMixed.Output.Contains('rejected_statement_type_mismatch_v0') -or -not $CallableMixed.Output.Contains('H1401')) { throw 'Session AL mixed fixture must preserve one independent body mismatch, one accepted bare return, and only the malformed callable statement as unchecked beside one callable blocker' }

  foreach ($Code in @('H1401','H1402')) {
    $CallableExplain = Read-NativeOutputWithExit "Session AL explain $Code" $Hum @('explain', $Code)
    if ($CallableExplain.ExitCode -ne 0 -or -not $CallableExplain.Output.Contains($Code)) { throw "Session AL diagnostic catalog missing $Code" }
  }

  $CallableRowPositive = 'examples/probes/passed_callable_row.hum'
  $CallableRowFirst = Read-NativeChannelsWithExit 'run Session AM callable row first fresh run' $Hum @('run', $CallableRowPositive, '--entry', 'run_passed_callable_row')
  $CallableRowSecond = Read-NativeChannelsWithExit 'run Session AM callable row second fresh run' $Hum @('run', $CallableRowPositive, '--entry', 'run_passed_callable_row')
  foreach ($Run in @($CallableRowFirst, $CallableRowSecond)) {
    if ($Run.ExitCode -ne 0 -or $Run.Stdout -ne "42`n" -or $Run.Stderr -ne '') { throw 'Session AM nonempty-row positive must produce exact 42 newline with empty stderr' }
  }
  if ($CallableRowFirst.Stdout -ne $CallableRowSecond.Stdout -or $CallableRowFirst.Stderr -ne $CallableRowSecond.Stderr -or $CallableRowFirst.ExitCode -ne $CallableRowSecond.ExitCode) { throw 'Session AM fresh runtime runs must be byte-identical' }
  foreach ($Surface in @('resolve','type-env','type-check','full-type-check','effect-check','ownership-check','resource-check','core-preview','core-lower','core-verify')) {
    foreach ($Format in @('human','json')) {
      $CallableRowArgs = if ($Format -eq 'json') { @($Surface, '--format', 'json', $CallableRowPositive) } else { @($Surface, $CallableRowPositive) }
      $CallableRowSurface = Read-NativeOutputWithExit "Session AM nonempty row $Surface $Format" $Hum $CallableRowArgs
      if ($CallableRowSurface.ExitCode -ne 0) { throw "Session AM nonempty-row positive blocked $Surface $Format" }
      if ($Format -eq 'json') { Assert-Json "Session AM nonempty row $Surface JSON" $CallableRowSurface.Output }
      foreach ($Expected in @('canonical_callable_semantic_spine_am_v0','accepted_am_v0','open_single_tail_v0','complete_latent_row_propagated_v0','normalized_labels','normalized_tail')) {
        if (-not $CallableRowSurface.Output.Contains($Expected)) { throw "Session AM $Surface $Format missing $Expected" }
      }
      if ($Format -eq 'json') {
        foreach ($Expected in @('effect_label_occurrence_facts','row_substitution_facts','resolver_reference_id','target_definition_id')) {
          if (-not $CallableRowSurface.Output.Contains($Expected)) { throw "Session AM $Surface JSON missing $Expected" }
        }
      }
    }
  }

  function Assert-SessionAmGraphFacts($Label, $GraphReport, $ExpectRowRelationships) {
    $Edges = @($GraphReport.callable_facts.graph_edges)
    if ($Edges.Count -eq 0) { throw "$Label has no callable graph edges" }
    foreach ($Edge in $Edges) {
      if ([string]::IsNullOrWhiteSpace($Edge.id) -or [string]::IsNullOrWhiteSpace($Edge.kind) -or [string]::IsNullOrWhiteSpace($Edge.from) -or [string]::IsNullOrWhiteSpace($Edge.to) -or [string]::IsNullOrWhiteSpace($Edge.owner_definition_id) -or [string]::IsNullOrWhiteSpace($Edge.application_id) -or [string]::IsNullOrWhiteSpace($Edge.span)) { throw "$Label has an incomplete callable graph edge" }
    }
    $Applications = @($GraphReport.callable_facts.application_facts)
    if ($Applications.Count -ne 1) { throw "$Label must expose exactly one accepted application" }
    $Application = $Applications[0]
    foreach ($Edge in $Edges) {
      if ($Edge.application_id -ne $Application.id -or $Edge.owner_definition_id -ne $Application.receiver_definition_id) { throw "$Label graph edge is not joined to the exact receiver and application" }
    }
    $RowKinds = @('effect_label_occurrence','effect_alias','row_variable','row_substitution','row_argument','row_propagation')
    if ($ExpectRowRelationships) {
      foreach ($Kind in $RowKinds) {
        if (@($Edges | Where-Object kind -eq $Kind).Count -lt 1) { throw "$Label missing exact $Kind graph relationship" }
      }
      $Substitutions = @($GraphReport.callable_facts.row_substitution_facts)
      if ($Substitutions.Count -ne 1) { throw "$Label must expose exactly one row substitution" }
      $Substitution = $Substitutions[0]
      $RowVariable = @($Edges | Where-Object kind -eq 'row_variable')
      if ($RowVariable.Count -ne 1 -or $RowVariable[0].from -ne $Substitution.input_row_id -or $RowVariable[0].to -ne $Substitution.tail_id -or $RowVariable[0].span -ne $Application.direct_call_span) { throw "$Label row variable must retain exact row, tail, and application span" }
      $Occurrences = @($GraphReport.callable_facts.effect_label_occurrence_facts)
      foreach ($Occurrence in $Occurrences) {
        $OccurrenceEdge = @($Edges | Where-Object { $_.kind -eq 'effect_label_occurrence' -and $_.from -eq $Occurrence.owner_definition_id -and $_.to -eq $Occurrence.id -and $_.span -eq $Occurrence.source_span })
        $AliasEdge = @($Edges | Where-Object { $_.kind -eq 'effect_alias' -and $_.from -eq $Occurrence.alias_id -and $_.to -eq $Occurrence.id -and $_.span -eq $Occurrence.source_span })
        if ($OccurrenceEdge.Count -ne 1 -or $AliasEdge.Count -ne 1) { throw "$Label occurrence and alias edges must preserve exact identities and spans" }
      }
    } elseif (@($Edges | Where-Object { $RowKinds -contains $_.kind }).Count -ne 0) {
      throw "$Label must not expose row relationships for the retained closed-empty application"
    }
  }

  $CallableRowGraph = Read-NativeOutputWithExit 'Session AM nonempty row graph' $Hum @('graph', $CallableRowPositive)
  if ($CallableRowGraph.ExitCode -ne 0) { throw 'Session AM graph positive blocked' }
  Assert-Json 'Session AM nonempty row graph' $CallableRowGraph.Output
  $CallableRowGraphReport = $CallableRowGraph.Output | ConvertFrom-Json
  Assert-SessionAmGraphFacts 'Session AM positive' $CallableRowGraphReport $true

  $CallableAmBoundaries = @(
    @{ File = 'fixtures/callable/session_am_multiple_direct_applications_fail.hum'; Entry = 'run_second'; Mixed = $false },
    @{ File = 'fixtures/callable/session_am_mixed_pure_effectful_applications_fail.hum'; Entry = 'run_effectful'; Mixed = $true }
  )
  foreach ($Boundary in $CallableAmBoundaries) {
    foreach ($Surface in @('resolve','type-env','type-check','full-type-check','effect-check','ownership-check','resource-check','core-preview','core-lower','core-verify')) {
      foreach ($Format in @('human','json')) {
        $BoundaryArgs = if ($Format -eq 'json') { @($Surface, '--format', 'json', $Boundary.File) } else { @($Surface, $Boundary.File) }
        $BoundarySurface = Read-NativeOutputWithExit "Session AM single-relationship boundary $Surface $Format $($Boundary.File)" $Hum $BoundaryArgs
        if ($BoundarySurface.ExitCode -ne 1) { throw "Session AM single-relationship boundary must block $Surface $Format for $($Boundary.File)" }
        if ($Format -eq 'json') {
          Assert-Json "Session AM single-relationship boundary $Surface JSON $($Boundary.File)" $BoundarySurface.Output
          $BoundaryReport = $BoundarySurface.Output | ConvertFrom-Json
          if ($BoundaryReport.callable_facts.diagnostics -ne 1) { throw "Session AM boundary must own one JSON diagnostic in $Surface for $($Boundary.File)" }
        } elseif ([regex]::Matches($BoundarySurface.Output, 'code=H1401').Count -ne 1) {
          throw "Session AM boundary must own one human H1401 in $Surface for $($Boundary.File)"
        }
        if (-not $BoundarySurface.Output.Contains('H1401') -or -not $BoundarySurface.Output.Contains('multiple_direct_callable_applications_unsupported_v0') -or $BoundarySurface.Output.Contains('H1402') -or $BoundarySurface.Output.Contains('runtime trap')) { throw "Session AM single-relationship boundary ownership disagrees in $Surface $Format for $($Boundary.File)" }
      }
    }
    $BoundaryGraph = Read-NativeOutputWithExit "Session AM single-relationship graph $($Boundary.File)" $Hum @('graph', $Boundary.File)
    if ($BoundaryGraph.ExitCode -ne 1) { throw "Session AM graph boundary must block for $($Boundary.File)" }
    Assert-Json "Session AM single-relationship graph $($Boundary.File)" $BoundaryGraph.Output
    $BoundaryGraphReport = $BoundaryGraph.Output | ConvertFrom-Json
    if ($BoundaryGraphReport.callable_facts.diagnostics -ne 1) { throw "Session AM graph boundary must retain exactly one callable diagnostic for $($Boundary.File)" }
    Assert-SessionAmGraphFacts "Session AM boundary $($Boundary.File)" $BoundaryGraphReport (-not $Boundary.Mixed)
    $BoundaryRun = Read-NativeChannelsWithExit "Session AM single-relationship runtime $($Boundary.File)" $Hum @('run', $Boundary.File, '--entry', $Boundary.Entry)
    if ($BoundaryRun.ExitCode -ne 2 -or $BoundaryRun.Stdout -ne '' -or [regex]::Matches($BoundaryRun.Stderr, 'error\[H1401\]').Count -ne 1 -or $BoundaryRun.Stderr.Contains('H1402') -or $BoundaryRun.Stderr.Contains('runtime trap')) { throw "Session AM runtime boundary must reject once before execution for $($Boundary.File)" }
    if ($Boundary.Mixed) {
      $MixedJson = Read-NativeOutputWithExit 'Session AM mixed pure/effectful retained row' $Hum @('full-type-check', '--format', 'json', $Boundary.File)
      $MixedReport = $MixedJson.Output | ConvertFrom-Json
      if ($MixedReport.callable_facts.applications -ne 1 -or $MixedReport.callable_facts.substitutions -ne 0 -or -not $MixedJson.Output.Contains('closed_empty_v0') -or $MixedJson.Output.Contains('open_single_tail_v0')) { throw 'Session AM rejected second effectful application must not rewrite the accepted pure receiver row' }
    }
  }

  $CallableAmOutsideRow = Read-NativeOutputWithExit 'Session AM bounded-row H1402 reason' $Hum @('full-type-check', '--format', 'json', 'fixtures/callable/session_al_unproven_row_fail.hum')
  if ($CallableAmOutsideRow.ExitCode -ne 1 -or -not $CallableAmOutsideRow.Output.Contains('callable_latent_row_outside_bounded_am_slice_v0') -or $CallableAmOutsideRow.Output.Contains('callable_latent_row_not_closed_empty_v0')) { throw 'Session AM H1402 must describe the bounded empty/change row slice' }

  $RunSessionVWriteThrough = Read-NativeOutput 'run Session V writable alias write-through fixture' $Hum @('run', 'examples/probes/writable_field_aliases.hum', '--entry', 'write_x_through_alias', '--args', '{x:1,y:2}')
  if ($RunSessionVWriteThrough.Trim() -ne '{x: 9, y: 2}') { throw "Session V write-through expected {x: 9, y: 2}, got $RunSessionVWriteThrough" }

  $RunSessionVSwap = Read-NativeOutput 'run Session V alias swap fixture' $Hum @('run', 'examples/probes/writable_field_aliases.hum', '--entry', 'swap_xy_with_aliases', '--args', '{x:1,y:2}')
  if ($RunSessionVSwap.Trim() -ne '{x: 2, y: 1}') { throw "Session V alias swap expected {x: 2, y: 1}, got $RunSessionVSwap" }

  $RunSessionVDistinct = Read-NativeOutput 'run Session V distinct-field fixture' $Hum @('run', 'examples/probes/writable_field_aliases.hum', '--entry', 'distinct_field_access', '--args', '{x:1,y:2}')
  if ($RunSessionVDistinct.Trim() -ne '{x: 2, y: 7}') { throw "Session V distinct-field access expected {x: 2, y: 7}, got $RunSessionVDistinct" }

  $RunSessionVSequential = Read-NativeOutput 'run Session V sequential alias fixture' $Hum @('run', 'examples/probes/writable_field_aliases.hum', '--entry', 'sequential_x_aliases', '--args', '{x:1,y:2}')
  if ($RunSessionVSequential.Trim() -ne '{x: 7, y: 2}') { throw "Session V sequential aliases expected {x: 7, y: 2}, got $RunSessionVSequential" }

  $RunSessionVWriteOverlap = Read-NativeOutputWithExit 'run Session V pinned overlapping-write misuse' $Hum @('run', 'fixtures/ownership_check/session_v_program8_overlap_write_fail.hum', '--entry', 'overlapping_write', '--args', '{x:1,y:2}')
  if ($RunSessionVWriteOverlap.ExitCode -ne 2) { throw "Session V overlapping write expected exit 2, got $($RunSessionVWriteOverlap.ExitCode)" }
  foreach ($Expected in @('H0808', 'alias_to_x', 'point.x', ':13:5', ':14:5', ':15:5', 'not known independent', 'definitely distinct direct field', 'last use')) {
    if (-not $RunSessionVWriteOverlap.Output.Contains($Expected)) { throw "Session V overlapping write missing $Expected, got $($RunSessionVWriteOverlap.Output)" }
  }

  $RunSessionVReadOverlap = Read-NativeOutputWithExit 'run Session V overlapping-read misuse' $Hum @('run', 'fixtures/ownership_check/session_v_overlap_read_fail.hum', '--entry', 'overlapping_read', '--args', '{x:1,y:2}')
  if ($RunSessionVReadOverlap.ExitCode -ne 2) { throw "Session V overlapping read expected exit 2, got $($RunSessionVReadOverlap.ExitCode)" }
  if (-not $RunSessionVReadOverlap.Output.Contains('H0808')) { throw "Session V overlapping read expected H0808, got $($RunSessionVReadOverlap.Output)" }

  $RunSessionVSecondAlias = Read-NativeOutputWithExit 'run Session V second-alias misuse' $Hum @('run', 'fixtures/ownership_check/session_v_second_alias_fail.hum', '--entry', 'second_overlapping_alias', '--args', '{x:1,y:2}')
  if ($RunSessionVSecondAlias.ExitCode -ne 2) { throw "Session V second alias expected exit 2, got $($RunSessionVSecondAlias.ExitCode)" }
  if (-not $RunSessionVSecondAlias.Output.Contains('H0808')) { throw "Session V second alias expected H0808, got $($RunSessionVSecondAlias.Output)" }

  $RunSessionVEscape = Read-NativeOutputWithExit 'run Session V writable-alias escape misuse' $Hum @('run', 'fixtures/ownership_check/session_v_alias_escape_fail.hum', '--entry', 'escaped_alias', '--args', '{x:1,y:2}')
  if ($RunSessionVEscape.ExitCode -ne 2) { throw "Session V alias escape expected exit 2, got $($RunSessionVEscape.ExitCode)" }
  if (-not $RunSessionVEscape.Output.Contains('H0809')) { throw "Session V alias escape expected H0809, got $($RunSessionVEscape.Output)" }
  if (-not $RunSessionVEscape.Output.Contains('non-escaping slice')) { throw "Session V alias escape expected scope help, got $($RunSessionVEscape.Output)" }

  $RunSessionVAliasToAlias = Read-NativeOutputWithExit 'run Session V alias-to-alias misuse' $Hum @('run', 'fixtures/ownership_check/session_v_alias_to_alias_fail.hum', '--entry', 'alias_to_alias', '--args', '{x:1,y:2}')
  if ($RunSessionVAliasToAlias.ExitCode -ne 2) { throw "Session V alias-to-alias expected exit 2, got $($RunSessionVAliasToAlias.ExitCode)" }
  foreach ($Expected in @('H0809', 'writable_alias_to_alias_binding_v0', 'writable alias `first`')) {
    if (-not $RunSessionVAliasToAlias.Output.Contains($Expected)) { throw "Session V alias-to-alias runtime is missing $Expected, got $($RunSessionVAliasToAlias.Output)" }
  }

  $RunSessionVNestedAliasPlace = Read-NativeOutputWithExit 'run Session V nested alias-place misuse' $Hum @('run', 'fixtures/ownership_check/session_v_nested_alias_place_fail.hum', '--entry', 'nested_alias_place', '--args', '{x:1,y:2}')
  if ($RunSessionVNestedAliasPlace.ExitCode -ne 2) { throw "Session V nested alias place expected exit 2, got $($RunSessionVNestedAliasPlace.ExitCode)" }
  foreach ($Expected in @('H0809', 'writable_alias_shape_outside_direct_field_slice_v0', 'point.x.deep')) {
    if (-not $RunSessionVNestedAliasPlace.Output.Contains($Expected)) { throw "Session V nested alias-place runtime is missing $Expected, got $($RunSessionVNestedAliasPlace.Output)" }
  }

  $RunSessionVControl = Read-NativeOutputWithExit 'run Session V control-flow misuse' $Hum @('run', 'fixtures/ownership_check/session_v_alias_control_flow_fail.hum', '--entry', 'alias_across_branch', '--args', '{x:1,y:2}', 'true')
  if ($RunSessionVControl.ExitCode -ne 2) { throw "Session V alias control-flow misuse expected exit 2, got $($RunSessionVControl.ExitCode)" }
  if (-not $RunSessionVControl.Output.Contains('H0809')) { throw "Session V alias control-flow misuse expected H0809, got $($RunSessionVControl.Output)" }

  $RunSessionVBorrow = Read-NativeOutputWithExit 'run Session V borrowed-owner alias misuse' $Hum @('run', 'fixtures/ownership_check/session_v_borrowed_owner_alias_fail.hum', '--entry', 'borrowed_owner_alias', '--args', '{x:1,y:2}')
  if ($RunSessionVBorrow.ExitCode -ne 2) { throw "Session V borrowed owner alias expected exit 2, got $($RunSessionVBorrow.ExitCode)" }
  if (-not $RunSessionVBorrow.Output.Contains('H0802')) { throw "Session V borrowed owner alias expected H0802, got $($RunSessionVBorrow.Output)" }

  $RunSessionVPermissionWrapper = Read-NativeOutputWithExit 'run Session V alias permission-wrapper misuse' $Hum @('run', 'fixtures/ownership_check/session_v_alias_permission_wrapper_fail.hum', '--entry', 'permission_wrapped_alias', '--args', '{x:1,y:2}')
  if ($RunSessionVPermissionWrapper.ExitCode -ne 2) { throw "Session V alias permission wrapper expected exit 2, got $($RunSessionVPermissionWrapper.ExitCode)" }
  if (-not $RunSessionVPermissionWrapper.Output.Contains('H0809')) { throw "Session V alias permission wrapper expected H0809, got $($RunSessionVPermissionWrapper.Output)" }
  if (-not $RunSessionVPermissionWrapper.Output.Contains('writable_alias_permission_wrapper_v0')) { throw "Session V alias permission wrapper expected its stable reason, got $($RunSessionVPermissionWrapper.Output)" }

  $RunSessionVRebindOwner = Read-NativeOutputWithExit 'run Session V alias-owner rebinding misuse' $Hum @('run', 'fixtures/ownership_check/session_v_alias_rebind_owner_fail.hum', '--entry', 'alias_rebinds_owner', '--args', '{x:1,y:2}')
  if ($RunSessionVRebindOwner.ExitCode -ne 2) { throw "Session V alias-owner rebinding expected exit 2, got $($RunSessionVRebindOwner.ExitCode)" }
  if (-not $RunSessionVRebindOwner.Output.Contains('H0809')) { throw "Session V alias-owner rebinding expected H0809, got $($RunSessionVRebindOwner.Output)" }
  if (-not $RunSessionVRebindOwner.Output.Contains('writable_alias_rebinds_its_owner_v0')) { throw "Session V alias-owner rebinding expected its stable reason, got $($RunSessionVRebindOwner.Output)" }

  $RunSessionVNameCollision = Read-NativeOutputWithExit 'run Session V alias-name collision misuse' $Hum @('run', 'fixtures/ownership_check/session_v_alias_name_collision_fail.hum', '--entry', 'alias_name_collision', '--args', '{x:1,y:2}', '7')
  if ($RunSessionVNameCollision.ExitCode -ne 2) { throw "Session V alias-name collision expected exit 2, got $($RunSessionVNameCollision.ExitCode)" }
  if (-not $RunSessionVNameCollision.Output.Contains('H0809')) { throw "Session V alias-name collision expected H0809, got $($RunSessionVNameCollision.Output)" }
  if (-not $RunSessionVNameCollision.Output.Contains('writable_alias_binding_rebinding_v0')) { throw "Session V alias-name collision expected its stable reason, got $($RunSessionVNameCollision.Output)" }

  $RunSessionVDeclaredNameCollision = Read-NativeOutputWithExit 'run Session V alias-declared-name collision misuse' $Hum @('run', 'fixtures/ownership_check/session_v_alias_declared_name_collision_fail.hum', '--entry', 'alias_declared_name_collision', '--args', '{x:1,y:2}')
  if ($RunSessionVDeclaredNameCollision.ExitCode -ne 2) { throw "Session V alias-declared-name collision expected exit 2, got $($RunSessionVDeclaredNameCollision.ExitCode)" }
  if (-not $RunSessionVDeclaredNameCollision.Output.Contains('H0809')) { throw "Session V alias-declared-name collision expected H0809, got $($RunSessionVDeclaredNameCollision.Output)" }
  if (-not $RunSessionVDeclaredNameCollision.Output.Contains('writable_alias_binding_rebinding_v0')) { throw "Session V alias-declared-name collision expected its stable reason, got $($RunSessionVDeclaredNameCollision.Output)" }

  $RunSessionVBorrowOverlap = Read-NativeOutputWithExit 'run Session V borrowed-owner overlap precedence' $Hum @('run', 'fixtures/ownership_check/session_v_borrowed_owner_overlap_fail.hum', '--entry', 'borrowed_owner_overlap', '--args', '{x:1,y:2}')
  if ($RunSessionVBorrowOverlap.ExitCode -ne 2) { throw "Session V borrowed-owner overlap expected exit 2, got $($RunSessionVBorrowOverlap.ExitCode)" }
  if (-not $RunSessionVBorrowOverlap.Output.Contains('H0802')) { throw "Session V borrowed-owner overlap expected H0802, got $($RunSessionVBorrowOverlap.Output)" }
  if ($RunSessionVBorrowOverlap.Output.Contains('H0808')) { throw "Session V borrowed-owner overlap must keep authority precedence, got $($RunSessionVBorrowOverlap.Output)" }

  $RunSessionWSameRoot = Read-NativeOutputWithExit 'run Session W same-root success' $Hum @('run', 'examples/probes/causal_failures.hum', '--entry', 'same_root', '--args', 'false')
  if ($RunSessionWSameRoot.ExitCode -ne 0 -or $RunSessionWSameRoot.Output.Trim() -ne '7') { throw "Session W same-root success expected 7, got $($RunSessionWSameRoot.Output)" }

  $RunSessionWWrapSuccess = Read-NativeOutputWithExit 'run Session W wrapping success' $Hum @('run', 'examples/probes/causal_failures.hum', '--entry', 'outer_value', '--args', 'false')
  if ($RunSessionWWrapSuccess.ExitCode -ne 0 -or $RunSessionWWrapSuccess.Output.Trim() -ne '7') { throw "Session W wrapping success expected 7, got $($RunSessionWWrapSuccess.Output)" }

  $RunSessionWCause = Read-NativeOutputWithExit 'run Session W causal chain' $Hum @('run', 'examples/probes/causal_failures.hum', '--entry', 'outer_value', '--args', 'true')
  if ($RunSessionWCause.ExitCode -ne 1) { throw "Session W causal chain expected exit 1, got $($RunSessionWCause.ExitCode)" }
  foreach ($Expected in @('failure: OuterError.context', 'caused by: MiddleError.context', 'caused by: RootError.origin', ':74:5', ':59:5', ':27:7')) {
    if (-not $RunSessionWCause.Output.Contains($Expected)) { throw "Session W causal chain is missing $Expected" }
  }
  if ($RunSessionWCause.Output.Contains('runtime trap')) { throw 'Session W typed failure must not be labeled a runtime trap' }

  $RunSessionWRootCause = Read-NativeOutputWithExit 'run Session W direct root cause' $Hum @('run', 'examples/probes/causal_failures.hum', '--entry', 'root_value', '--args', 'true')
  if ($RunSessionWRootCause.ExitCode -ne 1) { throw "Session W direct root cause expected exit 1, got $($RunSessionWRootCause.ExitCode)" }
  foreach ($Expected in @('failure: RootError.origin', 'originated at examples/probes/causal_failures.hum:27:7')) {
    if (-not $RunSessionWRootCause.Output.Contains($Expected)) { throw "Session W direct root cause is missing $Expected" }
  }

  $RunSessionWSameRootCause = Read-NativeOutputWithExit 'run Session W same-root cause' $Hum @('run', 'examples/probes/causal_failures.hum', '--entry', 'same_root', '--args', 'true')
  if ($RunSessionWSameRootCause.ExitCode -ne 1) { throw "Session W same-root cause expected exit 1, got $($RunSessionWSameRootCause.ExitCode)" }
  foreach ($Expected in @('failure: RootError.origin', 'propagated at examples/probes/causal_failures.hum:44:5', 'originated at examples/probes/causal_failures.hum:27:7')) {
    if (-not $RunSessionWSameRootCause.Output.Contains($Expected)) { throw "Session W same-root cause is missing $Expected" }
  }

  $SessionWMisuses = @(
    @{ Path = 'fixtures/full_type_check/session_w_implicit_fallible_call_fail.hum'; Code = 'H0901' },
    @{ Path = 'fixtures/full_type_check/session_w_incompatible_unwrapped_fail.hum'; Code = 'H0902' },
    @{ Path = 'fixtures/full_type_check/session_w_wrong_wrapper_root_fail.hum'; Code = 'H0903' },
    @{ Path = 'fixtures/full_type_check/session_w_try_infallible_fail.hum'; Code = 'H0904' },
    @{ Path = 'fixtures/full_type_check/session_w_direct_wrong_root_fail.hum'; Code = 'H0905' },
    @{ Path = 'fixtures/full_type_check/session_w_unsupported_try_shape_fail.hum'; Code = 'H0906' }
  )
  foreach ($Misuse in $SessionWMisuses) {
    $Human = Read-NativeOutputWithExit "full type Session W $($Misuse.Code) human" $Hum @('full-type-check', $Misuse.Path)
    if ($Human.ExitCode -ne 1 -or -not $Human.Output.Contains($Misuse.Code) -or -not $Human.Output.Contains('help=')) { throw "Session W human evidence is incomplete for $($Misuse.Code)" }
    $Json = Read-NativeOutputWithExit "full type Session W $($Misuse.Code) JSON" $Hum @('full-type-check', '--format', 'json', $Misuse.Path)
    if ($Json.ExitCode -ne 1) { throw "Session W JSON expected exit 1 for $($Misuse.Code)" }
    Assert-Json "full type Session W $($Misuse.Code) JSON" $Json.Output
    foreach ($Expected in @("`"diagnostic_code`": `"$($Misuse.Code)`"", '"call_span":', '"caller_span":', '"help":')) {
      if (-not $Json.Output.Contains($Expected)) { throw "Session W JSON is missing $Expected for $($Misuse.Code)" }
    }
    $Runtime = Read-NativeOutputWithExit "run Session W $($Misuse.Code) misuse" $Hum @('run', $Misuse.Path, '--entry', 'caller')
    if ($Runtime.ExitCode -ne 2) { throw "Session W runtime expected rejection exit 2 for $($Misuse.Code), got $($Runtime.ExitCode)" }
    foreach ($Expected in @($Misuse.Code, 'call site', 'caller', 'help:')) {
      if (-not $Runtime.Output.Contains($Expected)) { throw "Session W runtime is missing $Expected for $($Misuse.Code)" }
    }
  }

  $NestedImplicitHuman = Read-NativeOutputWithExit 'full type Session W nested implicit calls human' $Hum @('full-type-check', 'fixtures/full_type_check/session_w_nested_implicit_calls_fail.hum')
  if ($NestedImplicitHuman.ExitCode -ne 1 -or [regex]::Matches($NestedImplicitHuman.Output, 'diagnostic=H0901').Count -ne 3) { throw 'Session W nested implicit calls must produce exactly three human H0901 rows' }
  $NestedImplicit = Read-NativeOutputWithExit 'full type Session W nested implicit calls JSON' $Hum @('full-type-check', '--format', 'json', 'fixtures/full_type_check/session_w_nested_implicit_calls_fail.hum')
  if ($NestedImplicit.ExitCode -ne 1) { throw 'Session W nested implicit calls expected full-type exit 1' }
  Assert-Json 'full type Session W nested implicit calls JSON' $NestedImplicit.Output
  if ([regex]::Matches($NestedImplicit.Output, '"diagnostic_code": "H0901"').Count -ne 3) { throw 'Session W nested implicit calls must produce exactly three H0901 rows' }
  foreach ($Expected in @('"callee": "source"', '"callee": "source_list"', '"statement_kind": "for_each_header"')) {
    if (-not $NestedImplicit.Output.Contains($Expected)) { throw "Session W nested implicit call evidence is missing $Expected" }
  }
  if ($NestedImplicit.Output.Contains('H0906')) { throw 'Session W nested implicit calls must not be misclassified as unsupported try forms' }
  foreach ($Entry in @('operator_caller', 'argument_caller', 'loop_caller')) {
    $Runtime = Read-NativeOutputWithExit "run Session W nested implicit $Entry" $Hum @('run', 'fixtures/full_type_check/session_w_nested_implicit_calls_fail.hum', '--entry', $Entry)
    if ($Runtime.ExitCode -ne 2 -or -not $Runtime.Output.Contains('H0901')) { throw "Session W nested implicit $Entry expected runtime H0901 exit 2" }
  }

  $TryingFullType = Read-NativeOutput 'full type Session W trying-prefix pass JSON' $Hum @('full-type-check', '--format', 'json', 'fixtures/full_type_check/session_w_trying_infallible_pass.hum')
  Assert-Json 'full type Session W trying-prefix pass JSON' $TryingFullType
  if (-not $TryingFullType.Contains('"blocking_issues": 0') -or $TryingFullType.Contains('H0906')) { throw 'Session W ordinary trying() call must pass without H0906' }
  $TryingRuntime = Read-NativeOutputWithExit 'run Session W trying-prefix pass' $Hum @('run', 'fixtures/full_type_check/session_w_trying_infallible_pass.hum', '--entry', 'caller')
  if ($TryingRuntime.ExitCode -ne 0 -or $TryingRuntime.Output.Trim() -ne '7') { throw "Session W ordinary trying() call expected 7, got $($TryingRuntime.Output)" }

  $TryPrefix = Read-NativeOutputWithExit 'full type Session W try-prefix fallible call JSON' $Hum @('full-type-check', '--format', 'json', 'fixtures/full_type_check/session_w_try_prefix_fallible_fail.hum')
  if ($TryPrefix.ExitCode -ne 1) { throw 'Session W try_value() implicit fallible call expected full-type exit 1' }
  Assert-Json 'full type Session W try-prefix fallible call JSON' $TryPrefix.Output
  if (-not $TryPrefix.Output.Contains('"diagnostic_code": "H0901"') -or $TryPrefix.Output.Contains('H0906')) { throw 'Session W try_value() must produce H0901 rather than H0906' }
  $TryPrefixRuntime = Read-NativeOutputWithExit 'run Session W try-prefix fallible call' $Hum @('run', 'fixtures/full_type_check/session_w_try_prefix_fallible_fail.hum', '--entry', 'caller')
  if ($TryPrefixRuntime.ExitCode -ne 2 -or -not $TryPrefixRuntime.Output.Contains('H0901') -or $TryPrefixRuntime.Output.Contains('H0906')) { throw 'Session W try_value() runtime must produce H0901 rather than H0906' }

  $UnsupportedTry = Read-NativeOutputWithExit 'full type Session W unsupported try Core corpus JSON' $Hum @('full-type-check', '--format', 'json', 'fixtures/full_type_check/session_w_unsupported_try_core_fail.hum')
  if ($UnsupportedTry.ExitCode -ne 1) { throw 'Session W unsupported try Core corpus expected full-type exit 1' }
  Assert-Json 'full type Session W unsupported try Core corpus JSON' $UnsupportedTry.Output
  if ([regex]::Matches($UnsupportedTry.Output, '"diagnostic_code": "H0906"').Count -ne 9) { throw 'Session W unsupported try Core corpus must produce exactly nine H0906 rows' }

  $UnsupportedPreview = Read-NativeOutput 'core preview Session W unsupported try JSON' $Hum @('core-preview', '--format', 'json', 'fixtures/full_type_check/session_w_unsupported_try_core_fail.hum')
  Assert-Json 'core preview Session W unsupported try JSON' $UnsupportedPreview
  if (-not $UnsupportedPreview.Contains('"blocked_statements": 9') -or [regex]::Matches($UnsupportedPreview, '"core_operation": "unsupported_try_expression"').Count -lt 9) { throw 'Session W Core preview must block all nine unsupported try forms' }

  $UnsupportedLower = Read-NativeOutput 'core lower Session W unsupported try JSON' $Hum @('core-lower', '--format', 'json', 'fixtures/full_type_check/session_w_unsupported_try_core_fail.hum')
  Assert-Json 'core lower Session W unsupported try JSON' $UnsupportedLower
  if (-not $UnsupportedLower.Contains('"blocked_operations": 9') -or [regex]::Matches($UnsupportedLower, '"core_operation": "blocked_unsupported_try_expression"').Count -ne 9) { throw 'Session W Core lower must preserve all nine unsupported try blockers' }

  $UnsupportedVerify = Read-NativeOutput 'core verify Session W unsupported try JSON' $Hum @('core-verify', '--format', 'json', 'fixtures/full_type_check/session_w_unsupported_try_core_fail.hum')
  Assert-Json 'core verify Session W unsupported try JSON' $UnsupportedVerify
  foreach ($Expected in @('"lower_blocked_operations": 9', '"failed_checks": 0')) {
    if (-not $UnsupportedVerify.Contains($Expected)) { throw "Session W Core verify unsupported try evidence is missing $Expected" }
  }
  $UnsupportedRuntime = Read-NativeOutputWithExit 'run Session W unsupported nested try' $Hum @('run', 'fixtures/full_type_check/session_w_unsupported_try_core_fail.hum', '--entry', 'nested_try', '--args', '1')
  if ($UnsupportedRuntime.ExitCode -ne 2 -or -not $UnsupportedRuntime.Output.Contains('H0906')) { throw 'Session W unsupported nested try expected runtime H0906 exit 2' }

  $SessionWPrecedence = Read-NativeOutputWithExit 'full type Session W precedence JSON' $Hum @('full-type-check', '--format', 'json', 'fixtures/full_type_check/session_w_precedence_fail.hum')
  if ($SessionWPrecedence.ExitCode -ne 1) { throw 'Session W precedence fixture expected full-type exit 1' }
  Assert-Json 'full type Session W precedence JSON' $SessionWPrecedence.Output
  foreach ($Code in @('H0901', 'H0902', 'H0906')) {
    if ([regex]::Matches($SessionWPrecedence.Output, "`"diagnostic_code`": `"$Code`"").Count -ne 1) { throw "Session W precedence fixture expected exactly one $Code" }
  }
  if ($SessionWPrecedence.Output.Contains('H0907')) { throw 'Session W relationship diagnostics must take precedence over H0907' }

  $AvoidsFailure = Read-NativeOutputWithExit 'effect Session W avoids failure JSON' $Hum @('effect-check', '--format', 'json', 'fixtures/effect_check/session_w_avoids_failure_fail.hum')
  if ($AvoidsFailure.ExitCode -ne 1) { throw 'Session W avoids failure fixture expected effect exit 1' }
  Assert-Json 'effect Session W avoids failure JSON' $AvoidsFailure.Output
  foreach ($Expected in @('"effect_kind": "typed_failure_propagation"', '"effect_kind": "typed_failure_wrap"', '"rejected_boundary_checks": 2')) {
    if (-not $AvoidsFailure.Output.Contains($Expected)) { throw "Session W avoids failure evidence is missing $Expected" }
  }

  $FullTypeWJson = Read-NativeOutput 'full type Session W positive JSON' $Hum @('full-type-check', '--format', 'json', 'examples/probes/causal_failures.hum')
  Assert-Json 'full type Session W positive JSON' $FullTypeWJson
  foreach ($Expected in @('accepted_same_root_failure_propagation_v0', 'accepted_causal_failure_wrap_v0', '"blocking_issues": 0', '"callee_result_root": "RootError"', '"caller_result_root": "OuterError"')) {
    if (-not $FullTypeWJson.Contains($Expected)) { throw "Session W full type positive JSON is missing $Expected" }
  }

  $EffectWJson = Read-NativeOutput 'effect Session W positive JSON' $Hum @('effect-check', '--format', 'json', 'examples/probes/causal_failures.hum')
  Assert-Json 'effect Session W positive JSON' $EffectWJson
  foreach ($Expected in @('accepted_declared_failure_propagation_v0', 'accepted_declared_failure_wrap_v0', '"blocking_issues": 0')) {
    if (-not $EffectWJson.Contains($Expected)) { throw "Session W effect positive JSON is missing $Expected" }
  }

  $EffectWMissing = Read-NativeOutputWithExit 'effect Session W missing fails when JSON' $Hum @('effect-check', '--format', 'json', 'fixtures/effect_check/session_w_missing_fails_when_fail.hum')
  if ($EffectWMissing.ExitCode -ne 1) { throw 'Session W missing fails-when effect fixture expected exit 1' }
  Assert-Json 'effect Session W missing fails when JSON' $EffectWMissing.Output
  foreach ($Expected in @('"diagnostic_code": "H0907"', 'rejected_missing_fails_when_declaration_v0', '"caller_span":', '"help":')) {
    if (-not $EffectWMissing.Output.Contains($Expected)) { throw "Session W missing fails-when JSON is missing $Expected" }
  }

  $SessionWPlaceholderFailures = @(
    @{ Name = 'propagation'; Path = 'fixtures/effect_check/session_w_placeholder_fails_when_propagation_fail.hum'; Form = 'failure_propagation'; Args = @('true') },
    @{ Name = 'direct failure'; Path = 'fixtures/effect_check/session_w_placeholder_fails_when_direct_fail.hum'; Form = 'direct_failure'; Args = @() },
    @{ Name = 'wrapping'; Path = 'fixtures/effect_check/session_w_placeholder_fails_when_wrap_fail.hum'; Form = 'failure_wrap'; Args = @('true') }
  )
  foreach ($Fixture in $SessionWPlaceholderFailures) {
    $Human = Read-NativeOutputWithExit "effect Session W placeholder $($Fixture.Name) human" $Hum @('effect-check', $Fixture.Path)
    if ($Human.ExitCode -ne 1 -or [regex]::Matches($Human.Output, 'code=H0907').Count -ne 1) { throw "Session W placeholder $($Fixture.Name) must produce exactly one human H0907 row" }
    foreach ($Expected in @('rejected_missing_fails_when_declaration_v0', "failure_form=$($Fixture.Form)")) {
      if (-not $Human.Output.Contains($Expected)) { throw "Session W placeholder $($Fixture.Name) human evidence is missing $Expected" }
    }

    $Json = Read-NativeOutputWithExit "effect Session W placeholder $($Fixture.Name) JSON" $Hum @('effect-check', '--format', 'json', $Fixture.Path)
    if ($Json.ExitCode -ne 1) { throw "Session W placeholder $($Fixture.Name) expected effect JSON exit 1" }
    Assert-Json "effect Session W placeholder $($Fixture.Name) JSON" $Json.Output
    if ([regex]::Matches($Json.Output, '"diagnostic_code": "H0907"').Count -ne 1) { throw "Session W placeholder $($Fixture.Name) must produce exactly one JSON H0907 row" }
    foreach ($Expected in @('rejected_missing_fails_when_declaration_v0', "`"failure_form`": `"$($Fixture.Form)`"", 'typed_failure_requires_fails_when_v0')) {
      if (-not $Json.Output.Contains($Expected)) { throw "Session W placeholder $($Fixture.Name) JSON evidence is missing $Expected" }
    }

    $RunArgs = @('run', $Fixture.Path, '--entry', 'caller')
    if ($Fixture.Args.Count -gt 0) { $RunArgs += @('--args') + $Fixture.Args }
    $Runtime = Read-NativeOutputWithExit "run Session W placeholder $($Fixture.Name)" $Hum $RunArgs
    if ($Runtime.ExitCode -ne 2 -or -not $Runtime.Output.Contains('H0907')) { throw "Session W placeholder $($Fixture.Name) must reject before execution with runtime H0907 exit 2" }
    if ($Runtime.Output.Contains('failure: RootError.origin')) { throw "Session W placeholder $($Fixture.Name) executed instead of failing preflight" }
  }

  foreach ($Command in @('resolve', 'core-preview', 'core-lower', 'core-verify', 'ownership-check', 'resource-check')) {
    $Surface = Read-NativeOutput "Session W $Command positive" $Hum @($Command, '--format', 'json', 'examples/probes/causal_failures.hum')
    Assert-Json "Session W $Command positive" $Surface
  }

  $RunSessionXPure = Read-NativeOutputWithExit 'run Session X pure app' $Hum @('run', 'examples/probes/pure_app_entry.hum', '--args', 'hello')
  if ($RunSessionXPure.ExitCode -ne 0 -or $RunSessionXPure.Output -ne '') { throw "Session X pure app must exit 0 with no automatic Unit output, got '$($RunSessionXPure.Output)'" }

  $RunSessionXFallibleSuccess = Read-NativeOutputWithExit 'run Session X fallible app success' $Hum @('run', 'examples/probes/fallible_app_entry.hum', '--args', 'false')
  if ($RunSessionXFallibleSuccess.ExitCode -ne 0 -or $RunSessionXFallibleSuccess.Output -ne '') { throw "Session X fallible app success must exit 0 with no automatic Unit output, got '$($RunSessionXFallibleSuccess.Output)'" }

  $RunSessionXShadowing = Read-NativeOutputWithExit 'run Session X direct-child shadowing' $Hum @('run', 'fixtures/app_entry/session_x_direct_child_shadows_external_pass.hum')
  if ($RunSessionXShadowing.ExitCode -ne 0 -or $RunSessionXShadowing.Output -ne '') { throw 'Session X app mode must select the direct child instead of the same-named failing external task' }

  $RunSessionXScopedCall = Read-NativeOutputWithExit 'run Session X app-local helper lookup' $Hum @('run', 'fixtures/app_entry/session_x_nested_call_shadows_external_pass.hum')
  if ($RunSessionXScopedCall.ExitCode -ne 0 -or $RunSessionXScopedCall.Output -ne '') { throw 'Session X app-mode helper calls must remain inside the selected app subtree' }

  $RunSessionXExternalSentinel = Read-NativeOutputWithExit 'run Session X external helper sentinel' $Hum @('run', 'fixtures/app_entry/session_x_nested_call_shadows_external_pass.hum', '--entry', 'choose')
  if ($RunSessionXExternalSentinel.ExitCode -ne 1 -or -not $RunSessionXExternalSentinel.Output.Contains('failure: OutsideError.wrong_scope')) { throw 'Session X direct --entry choose must reach the failing external sentinel' }
  if ($RunSessionXExternalSentinel.Output.Contains('runtime trap')) { throw 'Session X external helper sentinel must remain a typed failure' }

  $RunSessionXFailure = Read-NativeOutputWithExit 'run Session X typed app failure' $Hum @('run', 'examples/probes/fallible_app_entry.hum', '--args', 'true')
  if ($RunSessionXFailure.ExitCode -ne 1) { throw "Session X typed app failure expected exit 1, got $($RunSessionXFailure.ExitCode)" }
  foreach ($Expected in @('failure: LaunchError.requested', 'originated at examples/probes/fallible_app_entry.hum:23:9')) {
    if (-not $RunSessionXFailure.Output.Contains($Expected)) { throw "Session X typed app failure is missing $Expected" }
  }
  if ($RunSessionXFailure.Output.Contains('runtime trap')) { throw 'Session X typed app failure must not be labeled a runtime trap' }

  $SessionXPureChannels = Read-NativeChannelsWithExit 'run Session X pure app channel agreement' $Hum @('run', 'examples/probes/pure_app_entry.hum', '--args', 'hello')
  if ($SessionXPureChannels.ExitCode -ne 0 -or $SessionXPureChannels.Stdout -ne '' -or $SessionXPureChannels.Stderr -ne '') { throw 'Session X pure app must leave stdout and stderr empty' }
  $SessionXFailureChannels = Read-NativeChannelsWithExit 'run Session X typed app failure channel agreement' $Hum @('run', 'examples/probes/fallible_app_entry.hum', '--args', 'true')
  if ($SessionXFailureChannels.ExitCode -ne 1 -or $SessionXFailureChannels.Stdout -ne '' -or -not $SessionXFailureChannels.Stderr.Contains('failure: LaunchError.requested')) { throw 'Session X typed app failure must render only on stderr with exit 1' }

  $SessionXMisuses = @(
    @{ Path = 'fixtures/app_entry/session_x_missing_start_fail.hum'; Code = 'H0610' },
    @{ Path = 'fixtures/app_entry/session_x_empty_start_fail.hum'; Code = 'H0611' },
    @{ Path = 'fixtures/app_entry/session_x_duplicate_start_fail.hum'; Code = 'H0612' },
    @{ Path = 'fixtures/app_entry/session_x_multiple_start_lines_fail.hum'; Code = 'H0612' },
    @{ Path = 'fixtures/app_entry/session_x_invalid_start_name_fail.hum'; Code = 'H0613' },
    @{ Path = 'fixtures/app_entry/session_x_unknown_start_fail.hum'; Code = 'H0614' },
    @{ Path = 'fixtures/app_entry/session_x_external_same_name_fail.hum'; Code = 'H0614' },
    @{ Path = 'fixtures/app_entry/session_x_nested_non_child_fail.hum'; Code = 'H0614' },
    @{ Path = 'fixtures/app_entry/session_x_multiple_apps_fail.hum'; Code = 'H0615' },
    @{ Path = 'fixtures/app_entry/session_x_invalid_result_fail.hum'; Code = 'H0616' }
  )
  foreach ($Misuse in $SessionXMisuses) {
    $Human = Read-NativeOutputWithExit "check Session X $($Misuse.Code) human" $Hum @('check', $Misuse.Path)
    if ($Human.ExitCode -ne 1 -or [regex]::Matches($Human.Output, "error\[$($Misuse.Code)\]").Count -ne 1) { throw "Session X human evidence must contain exactly one $($Misuse.Code) for $($Misuse.Path)" }
    if (-not $Human.Output.Contains('help:')) { throw "Session X human evidence is missing repair help for $($Misuse.Path)" }

    $Json = Read-NativeOutputWithExit "check Session X $($Misuse.Code) JSON" $Hum @('check', '--format', 'json', $Misuse.Path)
    if ($Json.ExitCode -ne 1) { throw "Session X JSON expected exit 1 for $($Misuse.Path)" }
    Assert-Json "check Session X $($Misuse.Code) JSON" $Json.Output
    $Parsed = $Json.Output | ConvertFrom-Json
    if (@($Parsed.diagnostics).Count -ne 1 -or $Parsed.diagnostics[0].code -ne $Misuse.Code) { throw "Session X JSON must contain exactly one $($Misuse.Code) for $($Misuse.Path)" }
    foreach ($Expected in @('span', 'help')) {
      if ($null -eq $Parsed.diagnostics[0].$Expected) { throw "Session X JSON is missing $Expected for $($Misuse.Path)" }
    }
    if (-not $Human.Output.Contains($Parsed.diagnostics[0].message) -or -not $Human.Output.Contains($Parsed.diagnostics[0].help)) { throw "Session X human/JSON diagnostic text disagrees for $($Misuse.Path)" }

    $Runtime = Read-NativeOutputWithExit "run Session X $($Misuse.Code) misuse" $Hum @('run', $Misuse.Path)
    if ($Runtime.ExitCode -ne 1 -or [regex]::Matches($Runtime.Output, "error\[$($Misuse.Code)\]").Count -ne 1) { throw "Session X run preflight must contain exactly one $($Misuse.Code) and exit 1 for $($Misuse.Path)" }
    if ($Runtime.Output.Contains('runtime trap')) { throw "Session X source misuse must reject before runtime for $($Misuse.Path)" }
  }

  $SessionXExternalJson = Read-NativeOutputWithExit 'check Session X external same-name relationship JSON' $Hum @('check', '--format', 'json', 'fixtures/app_entry/session_x_external_same_name_fail.hum')
  $SessionXExternalParsed = $SessionXExternalJson.Output | ConvertFrom-Json
  $RelatedLabels = @($SessionXExternalParsed.diagnostics[0].related_spans | ForEach-Object { $_.label }) -join "`n"
  foreach ($Expected in @('app `lexical_tool`', 'non-child task `run_tool` is not selectable')) {
    if (-not $RelatedLabels.Contains($Expected)) { throw "Session X external same-name relationship is missing $Expected" }
  }

  $SessionXNestedJson = Read-NativeOutputWithExit 'check Session X nested non-child relationship JSON' $Hum @('check', '--format', 'json', 'fixtures/app_entry/session_x_nested_non_child_fail.hum')
  if ($SessionXNestedJson.ExitCode -ne 1) { throw 'Session X nested non-child fixture expected check exit 1' }
  $SessionXNestedParsed = $SessionXNestedJson.Output | ConvertFrom-Json
  if ($SessionXNestedParsed.diagnostics[0].code -ne 'H0614' -or @($SessionXNestedParsed.diagnostics[0].related_spans).Count -ne 2) { throw 'Session X nested non-child fixture must expose app and candidate-task relationships under H0614' }
  $SessionXNestedLabels = @($SessionXNestedParsed.diagnostics[0].related_spans | ForEach-Object { $_.label }) -join "`n"
  foreach ($Expected in @('app `outer_tool`', 'non-child task `run_tool` is not selectable')) {
    if (-not $SessionXNestedLabels.Contains($Expected)) { throw "Session X nested non-child relationship is missing $Expected" }
  }

  $SessionXScopedResolve = Read-NativeOutput 'resolve Session X app-local helper JSON' $Hum @('resolve', '--format', 'json', 'fixtures/app_entry/session_x_nested_call_shadows_external_pass.hum')
  Assert-Json 'resolve Session X app-local helper JSON' $SessionXScopedResolve
  $SessionXScopedResolveParsed = $SessionXScopedResolve | ConvertFrom-Json
  $SessionXScopeIds = @($SessionXScopedResolveParsed.scopes | ForEach-Object { $_.id })
  if (@($SessionXScopeIds | Sort-Object -Unique).Count -ne $SessionXScopeIds.Count) { throw 'Session X resolver scope IDs must be unique by lexical/source identity' }
  if ($SessionXScopedResolveParsed.summary.resolver_errors -ne 0 -or $SessionXScopedResolve.Contains('H0602')) { throw 'Session X same-named external/app-local helpers and locals must not produce resolver errors or false H0602' }
  $SessionXSharedDefinitions = @($SessionXScopedResolveParsed.definitions | Where-Object { $_.name -eq 'shared' })
  $SessionXSharedReferences = @($SessionXScopedResolveParsed.references | Where-Object { $_.reference_kind -eq 'name_ref' -and $_.name -eq 'shared' })
  if ($SessionXSharedDefinitions.Count -ne 2 -or $SessionXSharedReferences.Count -ne 2) { throw 'Session X lexical identity fixture must expose both same-named local definitions and reads' }
  foreach ($Reference in $SessionXSharedReferences) {
    $Definition = @($SessionXSharedDefinitions | Where-Object { $_.id -eq $Reference.resolved_definition_id })[0]
    if ($null -eq $Definition -or $Reference.resolution_status -ne 'resolved_v0' -or $Definition.scope_id -ne $Reference.scope_id) { throw 'Session X each same-named local read must resolve within its own callable scope' }
  }
  $SessionXAppScope = @($SessionXScopedResolveParsed.scopes | Where-Object { $_.scope_kind -eq 'app' -and $_.owner_name -eq 'scoped_calls' })[0]
  $SessionXChooseReference = @($SessionXScopedResolveParsed.references | Where-Object { $_.reference_kind -eq 'callee_ref' -and $_.name -eq 'choose' })[0]
  $SessionXChooseDefinition = @($SessionXScopedResolveParsed.definitions | Where-Object { $_.id -eq $SessionXChooseReference.resolved_definition_id -and $_.scope_id -eq $SessionXAppScope.id })[0]
  if ($SessionXChooseReference.resolution_status -ne 'resolved_v0' -or $null -eq $SessionXChooseDefinition) { throw 'Session X resolver must bind choose() to the helper defined directly inside the app scope' }
  foreach ($Command in @('full-type-check', 'effect-check', 'ownership-check', 'resource-check', 'core-preview', 'core-lower', 'core-verify')) {
    $Surface = Read-NativeOutput "Session X $Command app-local helper" $Hum @($Command, '--format', 'json', 'fixtures/app_entry/session_x_nested_call_shadows_external_pass.hum')
    Assert-Json "Session X $Command app-local helper" $Surface
    if ($Surface.Contains('H0901') -or $Surface.Contains('blocked_by_full_type_check_errors')) { throw "Session X $Command disagrees with app-local helper identity" }
  }
  $SessionXScopedGraph = Read-NativeOutput 'graph Session X app-local helper' $Hum @('graph', 'fixtures/app_entry/session_x_nested_call_shadows_external_pass.hum')
  Assert-Json 'graph Session X app-local helper' $SessionXScopedGraph
  if ($SessionXScopedGraph.Contains('H0901')) { throw 'Session X graph must not contain H0901 for the app-local helper' }

  $SessionXStaticBlockers = @(
    @{ Name = 'external-only helper'; Path = 'fixtures/app_entry/session_x_external_helper_fail.hum'; Command = 'resolve'; Code = 'H0601' },
    @{ Name = 'duplicate direct child'; Path = 'fixtures/app_entry/session_x_duplicate_direct_child_fail.hum'; Command = 'resolve'; Code = 'H0602' },
    @{ Name = 'undeclared start result root'; Path = 'fixtures/app_entry/session_x_undeclared_result_root_fail.hum'; Command = 'type-check'; Code = 'H0605' },
    @{ Name = 'Unit return mismatch'; Path = 'fixtures/app_entry/session_x_unit_return_mismatch_fail.hum'; Command = 'type-check'; Code = 'H0606' }
  )
  foreach ($Blocker in $SessionXStaticBlockers) {
    $Static = Read-NativeOutputWithExit "Session X $($Blocker.Name) static gate" $Hum @($Blocker.Command, '--format', 'json', $Blocker.Path)
    if ($Static.ExitCode -ne 1 -or [regex]::Matches($Static.Output, "`"code`": `"$($Blocker.Code)`"").Count -ne 1) { throw "Session X $($Blocker.Name) must produce exactly one $($Blocker.Code) static diagnostic" }
    Assert-Json "Session X $($Blocker.Name) static gate" $Static.Output
    $Run = Read-NativeOutputWithExit "run Session X $($Blocker.Name) blocker" $Hum @('run', $Blocker.Path)
    if ($Run.ExitCode -ne 1 -or -not $Run.Output.Contains($Blocker.Code)) { throw "Session X app execution must stop on $($Blocker.Code) for $($Blocker.Name)" }
    if ($Blocker.Name -eq 'external-only helper') {
      $StaticParsed = $Static.Output | ConvertFrom-Json
      $BoundaryHelp = $StaticParsed.diagnostics[0].help
      if (-not $BoundaryHelp.Contains('inside the current app') -or $BoundaryHelp.Contains('uses:')) { throw 'Session X app-boundary H0601 must recommend an app-local helper and must not recommend uses:' }
      if (-not $Run.Output.Contains($BoundaryHelp)) { throw 'Session X app-boundary H0601 human and JSON help must agree' }
    }
  }

  $SessionXFullTypeBlocker = Read-NativeOutputWithExit 'full type Session X binding mismatch' $Hum @('full-type-check', '--format', 'json', 'fixtures/app_entry/session_x_full_type_binding_mismatch_fail.hum')
  if ($SessionXFullTypeBlocker.ExitCode -ne 1) { throw 'Session X binding mismatch expected full-type exit 1' }
  Assert-Json 'full type Session X binding mismatch' $SessionXFullTypeBlocker.Output
  foreach ($Expected in @('rejected_statement_type_mismatch_v0', 'statement_expression_type_mismatch')) {
    if (-not $SessionXFullTypeBlocker.Output.Contains($Expected)) { throw "Session X full-type blocker is missing $Expected" }
  }
  $SessionXFullTypeRun = Read-NativeOutputWithExit 'run Session X binding mismatch blocker' $Hum @('run', 'fixtures/app_entry/session_x_full_type_binding_mismatch_fail.hum')
  if ($SessionXFullTypeRun.ExitCode -ne 1 -or -not $SessionXFullTypeRun.Output.Contains('rejected_statement_type_mismatch_v0')) { throw 'Session X app execution must stop on the full-type binding mismatch' }

  $SessionXSourceChannels = Read-NativeChannelsWithExit 'run Session X source diagnostic channel agreement' $Hum @('run', 'fixtures/app_entry/session_x_external_same_name_fail.hum')
  if ($SessionXSourceChannels.ExitCode -ne 1 -or $SessionXSourceChannels.Stdout -ne '' -or -not $SessionXSourceChannels.Stderr.Contains('error[H0614]')) { throw 'Session X source diagnostics must render only on stderr before execution' }

  $RunSessionXDirectProbe = Read-NativeOutputWithExit 'run Session X direct --entry compatibility' $Hum @('run', 'fixtures/app_entry/session_x_external_same_name_fail.hum', '--entry', 'run_tool')
  if ($RunSessionXDirectProbe.ExitCode -ne 0 -or $RunSessionXDirectProbe.Output.Trim() -ne '()') { throw "Session X direct --entry probe expected legacy (), got $($RunSessionXDirectProbe.Output)" }

  $SessionYPositive = 'examples/probes/capability_root.hum'
  $RunSessionYPositive = Read-NativeOutputWithExit 'run Session Y capability root' $Hum @('run', $SessionYPositive)
  if ($RunSessionYPositive.ExitCode -ne 0 -or $RunSessionYPositive.Output -ne '') { throw 'Session Y capability-root app must run without output or host effects' }
  foreach ($Command in @('resolve', 'full-type-check', 'ownership-check', 'resource-check', 'core-preview', 'core-lower', 'core-verify')) {
    $Surface = Read-NativeOutput "Session Y $Command positive" $Hum @($Command, '--format', 'json', $SessionYPositive)
    Assert-Json "Session Y $Command positive" $Surface
  }
  $SessionYGraph = Read-NativeOutput 'graph Session Y capability root' $Hum @('graph', $SessionYPositive)
  Assert-Json 'graph Session Y capability root' $SessionYGraph
  foreach ($Capability in @('stdout.write', 'clock.replay', 'files.read')) {
    if (-not $SessionYGraph.Contains($Capability)) { throw "Session Y graph is missing exact source capability $Capability" }
  }

  $SessionYEffect = Read-NativeOutput 'effect check Session Y capability root' $Hum @('effect-check', '--format', 'json', $SessionYPositive)
  Assert-Json 'effect check Session Y capability root' $SessionYEffect
  $SessionYEffectParsed = $SessionYEffect | ConvertFrom-Json
  $SessionYRoutes = @($SessionYEffectParsed.effect_items | ForEach-Object { $_.boundary_checks } | Where-Object { $null -ne $_.capability_id })
  if ($SessionYRoutes.Count -ne 15) { throw "Session Y positive expected 15 source-policy rows, got $($SessionYRoutes.Count)" }
  $SessionYPolicy = @{
    'stdout.write' = @{ Core = 'output'; Target = 'bounded_bootstrap_stdout_adapter_reserved_os.stdio'; Kind = 'output_stream'; Scope = 'app_stdout'; Strength = 'write'; Mapping = 'implemented_bounded_output_v0_reserved_os.stdio_mapping' }
    'clock.replay' = @{ Core = 'time'; Target = 'ordered_runner_replay_input_no_host_clock'; Kind = 'replay_input'; Scope = 'runner_tick_sequence'; Strength = 'read_ordered'; Mapping = 'implemented_runner_replay_input_v0_no_os.clock' }
    'files.read' = @{ Core = 'file'; Target = 'one_exact_native_path_via_os.filesystem_adapter'; Kind = 'file'; Scope = 'exact_native_path'; Strength = 'read'; Mapping = 'implemented_hardened_exact_file_read_v0_reserved_os.filesystem' }
  }
  foreach ($Capability in @('stdout.write', 'clock.replay', 'files.read')) {
    $CapabilityRows = @($SessionYRoutes | Where-Object { $_.capability_id -eq $Capability })
    foreach ($Status in @('accepted_source_capability_budget_v0', 'accepted_app_capability_maximum_v0', 'accepted_caller_capability_closure_v0', 'accepted_app_capability_closure_v0')) {
      if (@($CapabilityRows | Where-Object { $_.status -eq $Status }).Count -eq 0) { throw "Session Y $Capability is missing $Status" }
    }
    foreach ($Row in $CapabilityRows) {
      foreach ($Field in @('id', 'core_effect', 'runtime_target_meaning', 'grant_kind', 'grant_scope', 'grant_strength', 'grant_lifetime', 'severity_tier', 'mapping_status', 'app_span', 'caller_span', 'declaration_span')) {
        if ($null -eq $Row.$Field) { throw "Session Y $Capability policy row is missing $Field" }
      }
      if ($Row.grant_lifetime -ne 'one_run' -or $Row.severity_tier -ne 'ordinary_external_authority') { throw "Session Y $Capability must remain an exact ordinary one-run source budget" }
      $Policy = $SessionYPolicy[$Capability]
      if ($Row.core_effect -ne $Policy.Core -or $Row.runtime_target_meaning -ne $Policy.Target -or $Row.grant_kind -ne $Policy.Kind -or $Row.grant_scope -ne $Policy.Scope -or $Row.grant_strength -ne $Policy.Strength -or $Row.mapping_status -ne $Policy.Mapping) { throw "Session Y $Capability typed policy dimensions drifted" }
    }
    $CallerRoute = @($CapabilityRows | Where-Object { $_.status -eq 'accepted_caller_capability_closure_v0' })[0]
    if ((@($CallerRoute.route_tasks) -join '->') -ne 'run_tool->authority_helper' -or @($CallerRoute.route_spans).Count -ne 1 -or $null -eq $CallerRoute.callee_span) { throw "Session Y $Capability caller route lacks forensic call/callee facts" }
  }
  $SessionYEffectRepeat = Read-NativeOutput 'effect check Session Y stable policy identifiers' $Hum @('effect-check', '--format', 'json', $SessionYPositive)
  Assert-Json 'effect check Session Y stable policy identifiers' $SessionYEffectRepeat
  $SessionYRepeatParsed = $SessionYEffectRepeat | ConvertFrom-Json
  $SessionYRepeatIds = @($SessionYRepeatParsed.effect_items | ForEach-Object { $_.boundary_checks } | Where-Object { $null -ne $_.capability_id } | ForEach-Object { $_.id } | Sort-Object)
  $SessionYRouteIds = @($SessionYRoutes | ForEach-Object { $_.id } | Sort-Object)
  if ((ConvertTo-Json -Compress $SessionYRouteIds) -ne (ConvertTo-Json -Compress $SessionYRepeatIds)) { throw 'Session Y source-policy identifiers must be stable for forensic joins' }

  $SessionYOccurrencePath = 'fixtures/app_entry/session_y_policy_id_occurrences_pass.hum'
  $RunSessionYOccurrences = Read-NativeOutputWithExit 'run Session Y policy-ID occurrences' $Hum @('run', $SessionYOccurrencePath)
  if ($RunSessionYOccurrences.ExitCode -ne 0 -or $RunSessionYOccurrences.Output -ne '') { throw 'Session Y policy-ID occurrence fixture must execute without output' }
  $SessionYOccurrences = Read-NativeOutput 'effect check Session Y policy-ID occurrences' $Hum @('effect-check', '--format', 'json', $SessionYOccurrencePath)
  Assert-Json 'effect check Session Y policy-ID occurrences' $SessionYOccurrences
  $SessionYOccurrencesParsed = $SessionYOccurrences | ConvertFrom-Json
  $SessionYOccurrenceRows = @($SessionYOccurrencesParsed.effect_items | ForEach-Object { $_.boundary_checks } | Where-Object { $_.status -eq 'accepted_caller_capability_closure_v0' -and $_.caller -eq 'run_tool' -and $_.capability_id -eq 'stdout.write' })
  if ($SessionYOccurrenceRows.Count -ne 3 -or @($SessionYOccurrenceRows.id | Sort-Object -Unique).Count -ne 3 -or @($SessionYOccurrenceRows.source_span.column | Sort-Object -Unique).Count -ne 3) { throw 'Session Y must give every same-statement call occurrence a unique lexical policy identity' }
  if ((@($SessionYOccurrenceRows.callee) -join ',') -ne 'left_helper,right_helper,left_helper') { throw 'Session Y policy-ID fixture must preserve different and repeated same-callee occurrence order' }
  $SessionYOccurrencesRepeat = Read-NativeOutput 'effect check Session Y policy-ID repeat stability' $Hum @('effect-check', '--format', 'json', $SessionYOccurrencePath)
  Assert-Json 'effect check Session Y policy-ID repeat stability' $SessionYOccurrencesRepeat
  $SessionYOccurrencesRepeatParsed = $SessionYOccurrencesRepeat | ConvertFrom-Json
  $SessionYOccurrenceRepeatIds = @($SessionYOccurrencesRepeatParsed.effect_items | ForEach-Object { $_.boundary_checks } | Where-Object { $_.status -eq 'accepted_caller_capability_closure_v0' -and $_.caller -eq 'run_tool' -and $_.capability_id -eq 'stdout.write' } | ForEach-Object { $_.id })
  if ((@($SessionYOccurrenceRows.id) -join ',') -ne ($SessionYOccurrenceRepeatIds -join ',')) { throw 'Session Y lexical policy identities must repeat deterministically' }
  foreach ($Expected in @('effect report does not prove operator grants, consent prompts, persistence, or wildcard authority', 'effect report performs no host capability operation or runtime audit exercise')) {
    if (-not $SessionYEffect.Contains($Expected)) { throw "Session Y effect honesty lock is missing $Expected" }
  }

  $SessionYMisuses = @(
    @{ Name = 'unknown capability'; Path = 'fixtures/app_entry/session_y_unknown_capability_fail.hum'; Code = 'H0617'; Status = 'rejected_unknown_source_capability_v0'; Related = 1 },
    @{ Name = 'missing caller closure'; Path = 'fixtures/app_entry/session_y_missing_caller_capability_fail.hum'; Code = 'H0618'; Status = 'rejected_missing_caller_capability_v0'; Related = 3 },
    @{ Name = 'app maximum mismatch'; Path = 'fixtures/app_entry/session_y_app_capability_mismatch_fail.hum'; Code = 'H0619'; Status = 'rejected_app_capability_mismatch_v0'; Related = 3 }
  )
  foreach ($Misuse in $SessionYMisuses) {
    $Human = Read-NativeOutputWithExit "check Session Y $($Misuse.Name) human" $Hum @('check', $Misuse.Path)
    if ($Human.ExitCode -ne 1 -or [regex]::Matches($Human.Output, "error\[$($Misuse.Code)\]").Count -ne 1) { throw "Session Y $($Misuse.Name) must emit exactly one error[$($Misuse.Code)]" }
    $Json = Read-NativeOutputWithExit "check Session Y $($Misuse.Name) JSON" $Hum @('check', '--format', 'json', $Misuse.Path)
    if ($Json.ExitCode -ne 1) { throw "Session Y $($Misuse.Name) JSON expected exit 1" }
    Assert-Json "check Session Y $($Misuse.Name) JSON" $Json.Output
    $Parsed = $Json.Output | ConvertFrom-Json
    $Diagnostic = @($Parsed.diagnostics | Where-Object { $_.code -eq $Misuse.Code })[0]
    if ($null -eq $Diagnostic -or @($Diagnostic.related_spans).Count -ne $Misuse.Related -or -not $Human.Output.Contains($Diagnostic.message) -or -not $Human.Output.Contains($Diagnostic.help)) { throw "Session Y $($Misuse.Name) human/JSON blame disagrees" }
    $Effect = Read-NativeOutputWithExit "effect check Session Y $($Misuse.Name)" $Hum @('effect-check', '--format', 'json', $Misuse.Path)
    if ($Effect.ExitCode -ne 1) { throw "Session Y $($Misuse.Name) effect check expected exit 1" }
    Assert-Json "effect check Session Y $($Misuse.Name)" $Effect.Output
    $EffectParsed = $Effect.Output | ConvertFrom-Json
    $EffectRow = @($EffectParsed.effect_items | ForEach-Object { $_.boundary_checks } | Where-Object { $_.status -eq $Misuse.Status })[0]
    if ($null -eq $EffectRow -or $EffectRow.diagnostic_code -ne $Misuse.Code -or $null -eq $EffectRow.declaration_span) { throw "Session Y $($Misuse.Name) effect policy row disagrees" }
    $Run = Read-NativeOutputWithExit "run Session Y $($Misuse.Name)" $Hum @('run', $Misuse.Path)
    if ($Run.ExitCode -ne 1 -or [regex]::Matches($Run.Output, "error\[$($Misuse.Code)\]").Count -ne 1 -or $Run.Output.Contains('runtime trap')) { throw "Session Y $($Misuse.Name) must block before runtime" }
  }
  $SessionYUnknownEffect = Read-NativeOutputWithExit 'effect check Session Y sandbox bypass tier' $Hum @('effect-check', '--format', 'json', 'fixtures/app_entry/session_y_unknown_capability_fail.hum')
  $SessionYUnknownParsed = $SessionYUnknownEffect.Output | ConvertFrom-Json
  $SessionYUnknownRow = @($SessionYUnknownParsed.effect_items | ForEach-Object { $_.boundary_checks } | Where-Object { $_.status -eq 'rejected_unknown_source_capability_v0' })[0]
  if ($SessionYUnknownRow.capability_id -ne 'process.run' -or $SessionYUnknownRow.severity_tier -ne 'sandbox_bypass_authority' -or $SessionYUnknownRow.mapping_status -ne 'forbidden_in_work_order_6_v0') { throw 'Session Y sandbox-bypass authority must remain a separate forbidden severity tier' }

  $SessionYEntryPath = 'fixtures/app_entry/session_y_entry_capability_bypass_fail.hum'
  $RunSessionYEntry = Read-NativeOutputWithExit 'run Session Y authority-bearing direct entry' $Hum @('run', $SessionYEntryPath, '--entry', 'run_tool')
  if ($RunSessionYEntry.ExitCode -ne 1 -or [regex]::Matches($RunSessionYEntry.Output, 'error\[H0620\]').Count -ne 1 -or -not $RunSessionYEntry.Output.Contains('clock.replay')) { throw 'Session Y authority-bearing --entry must emit exactly one H0620' }
  $RunSessionYEntryApp = Read-NativeOutputWithExit 'run Session Y entry fixture in app mode' $Hum @('run', $SessionYEntryPath)
  if ($RunSessionYEntryApp.ExitCode -ne 0 -or $RunSessionYEntryApp.Output -ne '') { throw 'Session Y entry-bypass fixture must remain valid through structural app mode' }
  foreach ($EntryUnknown in @(
    @{ Name = 'transitive sandbox bypass'; Path = 'fixtures/app_entry/session_y_entry_transitive_process_fail.hum'; Capability = 'process.run' },
    @{ Name = 'transitive wildcard'; Path = 'fixtures/app_entry/session_y_entry_transitive_wildcard_fail.hum'; Capability = 'stdout.*' }
  )) {
    $RunEntryUnknown = Read-NativeOutputWithExit "run Session Y $($EntryUnknown.Name) direct entry" $Hum @('run', $EntryUnknown.Path, '--entry', 'run_tool')
    if ($RunEntryUnknown.ExitCode -ne 1 -or [regex]::Matches($RunEntryUnknown.Output, 'error\[H0617\]').Count -ne 1 -or -not $RunEntryUnknown.Output.Contains($EntryUnknown.Capability) -or -not $RunEntryUnknown.Output.Contains('direct-entry authority route call 1') -or $RunEntryUnknown.Output -match '(?m)^\(\)$' -or $RunEntryUnknown.Output.Contains('runtime trap')) { throw "Session Y $($EntryUnknown.Name) must reject transitively with routed H0617 before runtime" }
  }
  $RunSessionYPureEntry = Read-NativeOutputWithExit 'run Session Y pure direct entry compatibility' $Hum @('run', 'examples/probes/pure_app_entry.hum', '--entry', 'run_tool', '--args', 'hello')
  if ($RunSessionYPureEntry.ExitCode -ne 0 -or $RunSessionYPureEntry.Output.Trim() -ne '()') { throw 'Session Y must preserve pure direct --entry behavior' }

  $SessionZPositive = 'examples/probes/bounded_stdout.hum'
  foreach ($Command in @('resolve', 'full-type-check', 'effect-check', 'ownership-check', 'resource-check', 'core-preview', 'core-lower', 'core-verify')) {
    $Surface = Read-NativeOutput "Session Z $Command positive" $Hum @($Command, '--format', 'json', $SessionZPositive)
    Assert-Json "Session Z $Command positive" $Surface
  }
  $SessionZGraph = Read-NativeOutput 'Session Z graph positive' $Hum @('graph', $SessionZPositive)
  Assert-Json 'Session Z graph positive' $SessionZGraph
  $SessionZAllow = Read-NativeChannelsWithExit 'run Session Z exact allow' $Hum @('run', $SessionZPositive, '--allow', 'stdout.write', '--args', 'hello')
  if ($SessionZAllow.ExitCode -ne 0 -or $SessionZAllow.Stdout -ne 'hello' -or $SessionZAllow.Stderr -ne '') { throw 'Session Z exact allow must write only exact bytes with no newline or diagnostic channel output' }
  if ($IsWindows) {
    $SessionZWindowsPath = 'examples\probes\bounded_stdout.hum'
    $SessionZWindowsAllow = Read-NativeChannelsWithExit 'run Session Z Windows separator identity' $Hum @('run', $SessionZWindowsPath, '--allow', 'stdout.write', '--args', 'hello')
    if ($SessionZWindowsAllow.ExitCode -ne $SessionZAllow.ExitCode -or $SessionZWindowsAllow.Stdout -ne $SessionZAllow.Stdout -or $SessionZWindowsAllow.Stderr -ne $SessionZAllow.Stderr) { throw 'Session Z forward-slash and backslash source paths must select the same output policy and channels' }
  }
  $SessionZDuplicateAllow = Read-NativeChannelsWithExit 'run Session Z duplicate allow' $Hum @('run', $SessionZPositive, '--allow', 'stdout.write', '--allow=stdout.write', '--args', 'hello')
  if ($SessionZDuplicateAllow.ExitCode -ne 0 -or $SessionZDuplicateAllow.Stdout -ne 'hello' -or $SessionZDuplicateAllow.Stderr -ne '') { throw 'Session Z duplicate exact allows must be idempotent' }
  foreach ($Denied in @(
    @{ Name = 'default deny'; Args = @('run', $SessionZPositive, '--args', 'blocked') },
    @{ Name = 'explicit deny'; Args = @('run', $SessionZPositive, '--deny', 'stdout.write', '--args', 'blocked') },
    @{ Name = 'deny overrides allow'; Args = @('run', $SessionZPositive, '--allow', 'stdout.write', '--deny', 'stdout.write', '--args', 'blocked') }
  )) {
    $DeniedRun = Read-NativeChannelsWithExit "run Session Z $($Denied.Name)" $Hum $Denied.Args
    if ($DeniedRun.ExitCode -ne 1 -or $DeniedRun.Stdout -ne '' -or -not $DeniedRun.Stderr.Contains('failure: AppError.output') -or -not $DeniedRun.Stderr.Contains('caused by: OutputError.denied') -or -not $DeniedRun.Stderr.Contains('while calling `stdout_write`') -or $DeniedRun.Stderr.Contains('runtime trap')) { throw "Session Z $($Denied.Name) must be a typed causal denial with zero program output" }
  }
  $SessionZEntry = Read-NativeChannelsWithExit 'run Session Z allowed direct entry rejection' $Hum @('run', $SessionZPositive, '--allow', 'stdout.write', '--entry', 'run_tool', '--args', 'blocked')
  if ($SessionZEntry.ExitCode -ne 1 -or $SessionZEntry.Stdout -ne '' -or [regex]::Matches($SessionZEntry.Stderr, 'error\[H0620\]').Count -ne 1) { throw 'Session Z --entry must not bypass the app even with an allow' }

  foreach ($Usage in @(
    @{ Name = 'incomplete file allow'; Args = @('run', $SessionZPositive, '--allow', 'files.read'); Text = 'incomplete grant' },
    @{ Name = 'payload allow'; Args = @('run', $SessionZPositive, '--allow=stdout.write:console'); Text = 'forbidden payload' },
    @{ Name = 'missing allow value'; Args = @('run', $SessionZPositive, '--allow'); Text = 'requires an exact grant' }
  )) {
    $UsageRun = Read-NativeChannelsWithExit "run Session Z $($Usage.Name)" $Hum $Usage.Args
    if ($UsageRun.ExitCode -ne 2 -or $UsageRun.Stdout -ne '' -or -not $UsageRun.Stderr.Contains($Usage.Text)) { throw "Session Z $($Usage.Name) must be a stable CLI usage error" }
  }

  $SessionZMissing = 'fixtures/app_entry/session_z_missing_stdout_source_fail.hum'
  $SessionZMissingHuman = Read-NativeOutputWithExit 'check Session Z missing source human' $Hum @('check', $SessionZMissing)
  $SessionZMissingJson = Read-NativeOutputWithExit 'check Session Z missing source JSON' $Hum @('check', '--format', 'json', $SessionZMissing)
  if ($SessionZMissingHuman.ExitCode -ne 1 -or [regex]::Matches($SessionZMissingHuman.Output, 'error\[H0621\]').Count -ne 1 -or $SessionZMissingJson.ExitCode -ne 1) { throw 'Session Z missing source authority must emit exactly one H0621' }
  Assert-Json 'check Session Z missing source JSON' $SessionZMissingJson.Output
  $SessionZMissingParsed = $SessionZMissingJson.Output | ConvertFrom-Json
  $SessionZMissingDiagnostic = @($SessionZMissingParsed.diagnostics | Where-Object { $_.code -eq 'H0621' })[0]
  if ($null -eq $SessionZMissingDiagnostic -or @($SessionZMissingDiagnostic.related_spans).Count -ne 2 -or -not $SessionZMissingHuman.Output.Contains($SessionZMissingDiagnostic.message) -or -not $SessionZMissingHuman.Output.Contains($SessionZMissingDiagnostic.help)) { throw 'Session Z H0621 human/JSON call-task-app blame disagrees' }
  $SessionZMissingEffect = Read-NativeOutputWithExit 'effect check Session Z missing source' $Hum @('effect-check', '--format', 'json', $SessionZMissing)
  if ($SessionZMissingEffect.ExitCode -ne 1) { throw 'Session Z missing source effect check must block' }
  Assert-Json 'effect check Session Z missing source' $SessionZMissingEffect.Output
  $SessionZMissingEffectParsed = $SessionZMissingEffect.Output | ConvertFrom-Json
  $SessionZMissingRow = @($SessionZMissingEffectParsed.effect_items | ForEach-Object { $_.boundary_checks } | Where-Object { $_.status -eq 'rejected_missing_output_source_authority_v0' })[0]
  if ($null -eq $SessionZMissingRow -or $SessionZMissingRow.diagnostic_code -ne 'H0621' -or $null -eq $SessionZMissingRow.app_span -or $null -eq $SessionZMissingRow.caller_span -or @($SessionZMissingRow.route_spans).Count -ne 1) { throw 'Session Z effect row must preserve H0621 call-task-app policy facts' }
  $SessionZMissingRun = Read-NativeChannelsWithExit 'run Session Z missing source' $Hum @('run', $SessionZMissing, '--allow', 'stdout.write')
  if ($SessionZMissingRun.ExitCode -ne 1 -or $SessionZMissingRun.Stdout -ne '' -or [regex]::Matches($SessionZMissingRun.Stderr, 'error\[H0621\]').Count -ne 1 -or $SessionZMissingRun.Stderr.Contains('runtime trap')) { throw 'Session Z H0621 must block before adapter execution' }
  $SessionZLegacyOutput = Read-NativeChannelsWithExit 'run Session Z legacy output without app' $Hum @('run', 'fixtures/app_entry/session_z_legacy_output_without_app_fail.hum', '--allow', 'stdout.write')
  if ($SessionZLegacyOutput.ExitCode -ne 1 -or $SessionZLegacyOutput.Stdout -ne '' -or [regex]::Matches($SessionZLegacyOutput.Stderr, 'error\[H0621\]').Count -ne 1 -or -not $SessionZLegacyOutput.Stderr.Contains('app declaration') -or $SessionZLegacyOutput.Stderr.Contains('runtime trap')) { throw 'Session Z output without a structural app must fail statically under H0621' }
  $SessionZMissingCaller = Read-NativeChannelsWithExit 'run Session Z output authority laundering' $Hum @('run', 'fixtures/app_entry/session_z_missing_output_caller_fail.hum', '--allow', 'stdout.write')
  if ($SessionZMissingCaller.ExitCode -ne 1 -or $SessionZMissingCaller.Stdout -ne '' -or [regex]::Matches($SessionZMissingCaller.Stderr, 'error\[H0618\]').Count -ne 1 -or -not $SessionZMissingCaller.Stderr.Contains('run_tool') -or -not $SessionZMissingCaller.Stderr.Contains('emit') -or $SessionZMissingCaller.Stderr.Contains('error[H0621]') -or $SessionZMissingCaller.Stderr.Contains('runtime trap')) { throw 'Session Z helper routing must reject authority laundering under H0618 before runtime' }

  $SessionZReservedName = 'fixtures/app_entry/session_z_reserved_stdout_name_fail.hum'
  $SessionZReservedNameHuman = Read-NativeOutputWithExit 'check Session Z reserved stdout name human' $Hum @('check', $SessionZReservedName)
  $SessionZReservedNameJson = Read-NativeOutputWithExit 'check Session Z reserved stdout name JSON' $Hum @('check', '--format', 'json', $SessionZReservedName)
  if ($SessionZReservedNameHuman.ExitCode -ne 1 -or [regex]::Matches($SessionZReservedNameHuman.Output, 'error\[H0623\]').Count -ne 1 -or $SessionZReservedNameJson.ExitCode -ne 1) { throw 'Session Z reserved stdout name must produce exactly one H0623' }
  Assert-Json 'check Session Z reserved stdout name JSON' $SessionZReservedNameJson.Output
  $SessionZReservedNameParsed = $SessionZReservedNameJson.Output | ConvertFrom-Json
  if (@($SessionZReservedNameParsed.diagnostics | Where-Object { $_.code -eq 'H0623' }).Count -ne 1) { throw 'Session Z H0623 human/JSON identity disagrees' }
  foreach ($Command in @('resolve', 'full-type-check', 'effect-check', 'ownership-check', 'resource-check', 'core-preview', 'core-lower', 'core-verify')) {
    $Surface = Read-NativeOutputWithExit "Session Z reserved stdout name $Command" $Hum @($Command, '--format', 'json', $SessionZReservedName)
    if ($Surface.ExitCode -ne 1) { throw "Session Z reserved stdout name must block $Command" }
    Assert-Json "Session Z reserved stdout name $Command" $Surface.Output
  }
  $SessionZReservedNameRun = Read-NativeChannelsWithExit 'run Session Z reserved stdout name' $Hum @('run', $SessionZReservedName, '--allow', 'stdout.write')
  if ($SessionZReservedNameRun.ExitCode -ne 1 -or $SessionZReservedNameRun.Stdout -ne '' -or [regex]::Matches($SessionZReservedNameRun.Stderr, 'error\[H0623\]').Count -ne 1 -or $SessionZReservedNameRun.Stderr.Contains('ShadowError.sentinel')) { throw 'Session Z H0623 must prevent runtime from substituting either callable body' }

  $SessionZOutputRecursion = 'fixtures/app_entry/session_z_output_recursion_fail.hum'
  $SessionZOutputRecursionHuman = Read-NativeOutputWithExit 'check Session Z output recursion human' $Hum @('check', $SessionZOutputRecursion)
  $SessionZOutputRecursionJson = Read-NativeOutputWithExit 'check Session Z output recursion JSON' $Hum @('check', '--format', 'json', $SessionZOutputRecursion)
  if ($SessionZOutputRecursionHuman.ExitCode -ne 1 -or [regex]::Matches($SessionZOutputRecursionHuman.Output, 'error\[H0624\]').Count -ne 1 -or $SessionZOutputRecursionJson.ExitCode -ne 1) { throw 'Session Z output-reachable recursion must produce exactly one H0624' }
  Assert-Json 'check Session Z output recursion JSON' $SessionZOutputRecursionJson.Output
  $SessionZOutputRecursionParsed = $SessionZOutputRecursionJson.Output | ConvertFrom-Json
  $SessionZOutputRecursionDiagnostic = @($SessionZOutputRecursionParsed.diagnostics | Where-Object { $_.code -eq 'H0624' })[0]
  if ($null -eq $SessionZOutputRecursionDiagnostic -or @($SessionZOutputRecursionDiagnostic.related_spans).Count -lt 5 -or -not $SessionZOutputRecursionDiagnostic.message.Contains('emit_again')) { throw 'Session Z H0624 must preserve the recursive task and complete finite route-to-cycle blame' }
  foreach ($Command in @('resolve', 'full-type-check', 'effect-check', 'ownership-check', 'resource-check', 'core-preview', 'core-lower', 'core-verify')) {
    $Surface = Read-NativeOutputWithExit "Session Z output recursion $Command" $Hum @($Command, '--format', 'json', $SessionZOutputRecursion)
    if ($Surface.ExitCode -ne 1) { throw "Session Z output recursion must block $Command" }
    Assert-Json "Session Z output recursion $Command" $Surface.Output
  }
  $SessionZOutputRecursionGraph = Read-NativeOutputWithExit 'graph Session Z output recursion' $Hum @('graph', $SessionZOutputRecursion)
  if ($SessionZOutputRecursionGraph.ExitCode -ne 1) { throw 'Session Z output recursion must block graph' }
  Assert-Json 'graph Session Z output recursion' $SessionZOutputRecursionGraph.Output
  $SessionZOutputRecursionRun = Read-NativeChannelsWithExit 'run Session Z output recursion' $Hum @('run', $SessionZOutputRecursion, '--allow', 'stdout.write')
  if ($SessionZOutputRecursionRun.ExitCode -ne 1 -or $SessionZOutputRecursionRun.Stdout -ne '' -or [regex]::Matches($SessionZOutputRecursionRun.Stderr, 'error\[H0624\]').Count -ne 1 -or $SessionZOutputRecursionRun.Stderr.Contains('runtime trap')) { throw 'Session Z H0624 must reject before output or a generic runtime trap' }

  foreach ($Precedence in @(
    @{ Name = 'recursion plus missing source authority'; Path = 'fixtures/app_entry/session_z_recursion_missing_source_precedence_fail.hum'; Code = 'H0621'; Status = 'rejected_missing_output_source_authority_v0' },
    @{ Name = 'recursion plus missing caller authority'; Path = 'fixtures/app_entry/session_z_recursion_missing_caller_precedence_fail.hum'; Code = 'H0618'; Status = 'rejected_missing_caller_capability_v0' }
  )) {
    $PrecedenceHuman = Read-NativeOutputWithExit "check Session Z $($Precedence.Name) human" $Hum @('check', $Precedence.Path)
    $PrecedenceJson = Read-NativeOutputWithExit "check Session Z $($Precedence.Name) JSON" $Hum @('check', '--format', 'json', $Precedence.Path)
    if ($PrecedenceHuman.ExitCode -ne 1 -or [regex]::Matches($PrecedenceHuman.Output, "error\[$($Precedence.Code)\]").Count -ne 1 -or $PrecedenceHuman.Output.Contains('H0624') -or $PrecedenceJson.ExitCode -ne 1) { throw "Session Z $($Precedence.Name) must have exactly one fundamental $($Precedence.Code) diagnostic" }
    Assert-Json "check Session Z $($Precedence.Name) JSON" $PrecedenceJson.Output
    $PrecedenceJsonParsed = $PrecedenceJson.Output | ConvertFrom-Json
    $PrecedenceErrors = @($PrecedenceJsonParsed.diagnostics | Where-Object { $_.severity -eq 'error' })
    if ($PrecedenceErrors.Count -ne 1 -or $PrecedenceErrors[0].code -ne $Precedence.Code) { throw "Session Z $($Precedence.Name) JSON ownership disagrees" }

    $PrecedenceEffect = Read-NativeOutputWithExit "effect Session Z $($Precedence.Name)" $Hum @('effect-check', '--format', 'json', $Precedence.Path)
    if ($PrecedenceEffect.ExitCode -ne 1) { throw "Session Z $($Precedence.Name) must block effect checking" }
    Assert-Json "effect Session Z $($Precedence.Name)" $PrecedenceEffect.Output
    $PrecedenceEffectParsed = $PrecedenceEffect.Output | ConvertFrom-Json
    $PrecedenceRejectedRows = @($PrecedenceEffectParsed.effect_items | ForEach-Object { $_.boundary_checks } | Where-Object { $null -ne $_.diagnostic_code })
    if ($PrecedenceRejectedRows.Count -ne 1 -or $PrecedenceRejectedRows[0].diagnostic_code -ne $Precedence.Code -or $PrecedenceRejectedRows[0].status -ne $Precedence.Status) { throw "Session Z $($Precedence.Name) effect ownership disagrees" }

    $PrecedenceGraph = Read-NativeOutputWithExit "graph Session Z $($Precedence.Name)" $Hum @('graph', $Precedence.Path)
    if ($PrecedenceGraph.ExitCode -ne 1) { throw "Session Z $($Precedence.Name) must block graph" }
    Assert-Json "graph Session Z $($Precedence.Name)" $PrecedenceGraph.Output
    $PrecedenceGraphParsed = $PrecedenceGraph.Output | ConvertFrom-Json
    $PrecedenceGraphErrors = @($PrecedenceGraphParsed.diagnostics | Where-Object { $_.severity -eq 'error' })
    if ($PrecedenceGraphErrors.Count -ne 1 -or $PrecedenceGraphErrors[0].code -ne $Precedence.Code) { throw "Session Z $($Precedence.Name) graph ownership disagrees" }

    $PrecedenceRun = Read-NativeChannelsWithExit "run Session Z $($Precedence.Name)" $Hum @('run', $Precedence.Path, '--allow', 'stdout.write')
    if ($PrecedenceRun.ExitCode -ne 1 -or $PrecedenceRun.Stdout -ne '' -or [regex]::Matches($PrecedenceRun.Stderr, "error\[$($Precedence.Code)\]").Count -ne 1 -or $PrecedenceRun.Stderr.Contains('H0624') -or $PrecedenceRun.Stderr.Contains('runtime trap')) { throw "Session Z $($Precedence.Name) runtime-preflight ownership disagrees" }
  }

  $SessionZReservedTarget = 'fixtures/target_facts/session_z_reserved_stdio_requirement_fail.hum'
  $SessionZReservedTargetHuman = Read-NativeOutputWithExit 'check Session Z reserved stdio target human' $Hum @('check', $SessionZReservedTarget)
  $SessionZReservedTargetJson = Read-NativeOutputWithExit 'check Session Z reserved stdio target JSON' $Hum @('check', '--format', 'json', $SessionZReservedTarget)
  if ($SessionZReservedTargetHuman.ExitCode -ne 1 -or [regex]::Matches($SessionZReservedTargetHuman.Output, 'error\[H1204\]').Count -ne 1 -or -not $SessionZReservedTargetHuman.Output.Contains('reserved_mapping_only') -or $SessionZReservedTargetJson.ExitCode -ne 1) { throw 'Session Z reserved os.stdio mapping must fail closed under H1204' }
  Assert-Json 'check Session Z reserved stdio target JSON' $SessionZReservedTargetJson.Output
  $SessionZReservedTargetParsed = $SessionZReservedTargetJson.Output | ConvertFrom-Json
  $SessionZReservedTargetDiagnostic = @($SessionZReservedTargetParsed.diagnostics | Where-Object { $_.code -eq 'H1204' })[0]
  if ($null -eq $SessionZReservedTargetDiagnostic -or -not $SessionZReservedTargetDiagnostic.message.Contains('os.stdio') -or -not $SessionZReservedTargetDiagnostic.message.Contains('reserved_mapping_only')) { throw 'Session Z reserved target H1204 JSON lacks exact non-availability facts' }
  $SessionZReservedTargetGraph = Read-NativeOutputWithExit 'graph Session Z reserved stdio target' $Hum @('graph', $SessionZReservedTarget)
  if ($SessionZReservedTargetGraph.ExitCode -ne 1) { throw 'Session Z reserved stdio target graph must retain the blocker' }
  Assert-Json 'graph Session Z reserved stdio target' $SessionZReservedTargetGraph.Output
  $SessionZReservedTargetGraphParsed = $SessionZReservedTargetGraph.Output | ConvertFrom-Json
  if (@($SessionZReservedTargetGraphParsed.portability.unavailable_capability_families) -notcontains 'os.stdio') { throw 'Session Z graph must classify reserved os.stdio as non-satisfying' }

  $SessionZWrongType = Read-NativeOutputWithExit 'full type Session Z wrong output argument' $Hum @('full-type-check', '--format', 'json', 'fixtures/full_type_check/session_z_stdout_wrong_type_fail.hum')
  if ($SessionZWrongType.ExitCode -ne 1) { throw 'Session Z wrong output argument must block full type' }
  Assert-Json 'full type Session Z wrong output argument' $SessionZWrongType.Output
  $SessionZWrongTypeParsed = $SessionZWrongType.Output | ConvertFrom-Json
  $SessionZWrongTypeRow = @($SessionZWrongTypeParsed.typed_items | ForEach-Object { $_.statements } | Where-Object { $_.diagnostic_code -eq 'H0641' })[0]
  if ($null -eq $SessionZWrongTypeRow -or $SessionZWrongTypeRow.expected_type -ne 'Text' -or $SessionZWrongTypeRow.actual_type -ne 'integer_literal') { throw 'Session Z H0641 must pin the exact Text argument signature' }

  $SessionZImplicit = 'fixtures/full_type_check/session_z_implicit_stdout_fail.hum'
  $SessionZImplicitType = Read-NativeOutputWithExit 'full type Session Z implicit output failure' $Hum @('full-type-check', '--format', 'json', $SessionZImplicit)
  if ($SessionZImplicitType.ExitCode -ne 1) { throw 'Session Z implicit output call must block full type' }
  Assert-Json 'full type Session Z implicit output failure' $SessionZImplicitType.Output
  $SessionZImplicitTypeParsed = $SessionZImplicitType.Output | ConvertFrom-Json
  $SessionZImplicitRows = @($SessionZImplicitTypeParsed.typed_items | ForEach-Object { $_.statements } | Where-Object { $_.diagnostic_code -eq 'H0901' })
  if ($SessionZImplicitRows.Count -ne 1 -or $SessionZImplicitRows[0].callee -ne 'stdout_write' -or $SessionZImplicitRows[0].callee_result_root -ne 'OutputError') { throw 'Session Z implicit output call must preserve the Session W H0901 doctrine' }
  $SessionZImplicitRun = Read-NativeChannelsWithExit 'run Session Z implicit output failure' $Hum @('run', $SessionZImplicit, '--allow', 'stdout.write')
  if ($SessionZImplicitRun.ExitCode -ne 1 -or $SessionZImplicitRun.Stdout -ne '' -or [regex]::Matches($SessionZImplicitRun.Stderr, 'diagnostic=H0901').Count -ne 1 -or $SessionZImplicitRun.Stderr.Contains('runtime trap')) { throw 'Session Z implicit output call must fail before the output adapter' }

  $SessionZEffect = Read-NativeOutput 'effect check Session Z output policy' $Hum @('effect-check', '--format', 'json', $SessionZPositive)
  Assert-Json 'effect check Session Z output policy' $SessionZEffect
  $SessionZEffectParsed = $SessionZEffect | ConvertFrom-Json
  $SessionZOutputRow = @($SessionZEffectParsed.effect_items | ForEach-Object { $_.boundary_checks } | Where-Object { $_.status -eq 'accepted_declared_output_operation_v0' })[0]
  if ($null -eq $SessionZOutputRow -or $SessionZOutputRow.capability_id -ne 'stdout.write' -or $SessionZOutputRow.core_effect -ne 'output' -or $SessionZOutputRow.grant_lifetime -ne 'one_run' -or $SessionZOutputRow.mapping_status -ne 'implemented_bounded_output_v0_reserved_os.stdio_mapping' -or @($SessionZOutputRow.route_tasks).Count -ne 3 -or $SessionZOutputRow.route_tasks[0] -ne 'bounded_stdout_probe' -or $SessionZOutputRow.route_tasks[1] -ne 'run_tool' -or $SessionZOutputRow.route_tasks[2] -ne 'emit' -or @($SessionZOutputRow.route_spans).Count -ne 2) { throw 'Session Z output policy row is missing the complete source and forensic route' }

  $SessionZHelp = Read-NativeOutput 'Session Z help text' $Hum @('--help')
  if (-not $SessionZHelp.Contains('--allow stdout.write') -or -not $SessionZHelp.Contains('--deny stdout.write')) { throw 'Session Z help must document exact output grant and deny flags' }

  # Session AB: text_split (WO27 Part 1a, decision 0021). Exact production-path
  # evidence for the builtin: checker acceptance, app-path split, boundary
  # pieces, the literal-only try exemption, and both misuse fixtures.
  # Runtime TextSplitError.SepEmpty is covered by Rust tests (an empty CLI
  # argument would not survive the channel runner's whitespace join).
  $SessionABApp = 'examples/probes/text_split.hum'
  $SessionABArgs = 'examples/probes/text_split_args.hum'
  $SessionABCheck = Read-NativeOutputWithExit 'check Session AB text_split app probe' $Hum @('check', $SessionABApp)
  if ($SessionABCheck.ExitCode -ne 0 -or -not $SessionABCheck.Output.Contains('0 error(s)')) { throw 'Session AB text_split app probe must check with zero errors' }
  $SessionABArgsCheck = Read-NativeOutputWithExit 'check Session AB text_split args probe' $Hum @('check', $SessionABArgs)
  if ($SessionABArgsCheck.ExitCode -ne 0 -or -not $SessionABArgsCheck.Output.Contains('0 error(s)')) { throw 'Session AB text_split args probe must check with zero errors' }
  $SessionABRun = Read-NativeChannelsWithExit 'run Session AB text_split app positive' $Hum @('run', $SessionABApp, '--allow', 'stdout.write', '--args', 'a,b,c', ',')
  if ($SessionABRun.ExitCode -ne 0 -or $SessionABRun.Stdout.Trim() -ne 'split-ok' -or $SessionABRun.Stderr -ne '') { throw 'Session AB app-path split must succeed and write the marker' }
  $SessionABBoundary = Read-NativeChannelsWithExit 'run Session AB text_split boundary pieces' $Hum @('run', $SessionABArgs, '--entry', 'split_args', '--args', 'a,,b', ',')
  if ($SessionABBoundary.ExitCode -ne 0 -or $SessionABBoundary.Stdout.Trim() -ne '[a, , b]') { throw 'Session AB must preserve the empty middle piece on the production path' }
  $SessionABEdge = Read-NativeChannelsWithExit 'run Session AB text_split aaa/aa edge' $Hum @('run', $SessionABArgs, '--entry', 'split_args', '--args', 'aaa', 'aa')
  if ($SessionABEdge.ExitCode -ne 0 -or $SessionABEdge.Stdout.Trim() -ne '[, a]') { throw 'Session AB must split aaa on aa into ["", "a"] without overlap' }
  $SessionABLiteral = Read-NativeChannelsWithExit 'run Session AB text_split literal exemption' $Hum @('run', $SessionABApp, '--entry', 'split_literal_pure')
  if ($SessionABLiteral.ExitCode -ne 0 -or $SessionABLiteral.Stdout.Trim() -ne '[a, b, c]') { throw 'Session AB direct-literal separator must split without try' }
  $SessionABH0636 = Read-NativeOutputWithExit 'full-type-check Session AB literal empty separator' $Hum @('full-type-check', 'fixtures/diagnostics/text_split_literal_empty_separator_fail.hum')
  if ($SessionABH0636.ExitCode -ne 1 -or [regex]::Matches($SessionABH0636.Output, 'diagnostic=H0636').Count -ne 1) { throw 'Session AB literal empty separator must fail with exactly one H0636' }
  $SessionABH0901 = Read-NativeOutputWithExit 'full-type-check Session AB variable separator JSON' $Hum @('full-type-check', '--format', 'json', 'fixtures/diagnostics/text_split_variable_separator_needs_try_fail.hum')
  if ($SessionABH0901.ExitCode -ne 1 -or [regex]::Matches($SessionABH0901.Output, '"diagnostic_code": "H0901"').Count -ne 1) { throw 'Session AB variable separator without try must fail with exactly one H0901' }
  Assert-Json 'full-type-check Session AB variable separator JSON' $SessionABH0901.Output

  # Session AB Part 1b: decision 0022 text-literal escapes (WO27 Part 1b).
  # Unknown escapes and trailing backslashes are checker errors (H0638);
  # stray empty text_split arguments are checker errors (H0636).
  $SessionABH0638 = Read-NativeOutputWithExit 'full-type-check Session AB unknown escape' $Hum @('full-type-check', 'fixtures/diagnostics/text_invalid_escape_fail.hum')
  if ($SessionABH0638.ExitCode -ne 1 -or [regex]::Matches($SessionABH0638.Output, 'diagnostic=H0638').Count -ne 1) { throw 'Session AB unknown escape must fail with exactly one H0638' }
  $SessionABH0638Trail = Read-NativeOutputWithExit 'full-type-check Session AB trailing backslash' $Hum @('full-type-check', 'fixtures/diagnostics/text_trailing_backslash_fail.hum')
  if ($SessionABH0638Trail.ExitCode -ne 1 -or [regex]::Matches($SessionABH0638Trail.Output, 'diagnostic=H0638').Count -ne 1) { throw 'Session AB trailing backslash must fail with exactly one H0638' }
  # WO28 #4: contract text literals decode through the production decoder
  # (decision 0022); an unknown escape in `ensures:` is H0638, not H0704.
  $SessionABH0638Contract = Read-NativeOutputWithExit 'full-type-check Session AB contract unknown escape' $Hum @('full-type-check', 'fixtures/diagnostics/contract_text_invalid_escape_fail.hum')
  if ($SessionABH0638Contract.ExitCode -ne 1 -or [regex]::Matches($SessionABH0638Contract.Output, 'diagnostic=H0638').Count -ne 1) { throw 'Session AB contract unknown escape must fail with exactly one H0638' }
  $SessionABH0636Stray = Read-NativeOutputWithExit 'full-type-check Session AB stray empty argument' $Hum @('full-type-check', 'fixtures/diagnostics/text_split_stray_empty_argument_fail.hum')
  if ($SessionABH0636Stray.ExitCode -ne 1 -or [regex]::Matches($SessionABH0636Stray.Output, 'diagnostic=H0636').Count -ne 1) { throw 'Session AB stray empty argument must fail with exactly one H0636' }
  # WO28 #15: contract-only builtins (e.g. `list_count`) are Predicate v2
  # vocabulary with no executable meaning. The checker rejects any of them
  # in task bodies at both scopes with H0639; the runner stays fail-closed
  # through the shared contract-only builtin set.
  # `hum check` is the production path: both misuse fixtures must fail here.
  $SessionABH0639Check = Read-NativeOutputWithExit 'check Session AB contract-only builtin body' $Hum @('check', 'fixtures/diagnostics/contract_only_builtin_body_fail.hum')
  if ($SessionABH0639Check.ExitCode -ne 1 -or [regex]::Matches($SessionABH0639Check.Output, '\[H0639\]').Count -ne 1) { throw 'Session AB contract-only builtin in body must fail hum check with exactly one H0639' }
  $SessionABH0639CheckApp = Read-NativeOutputWithExit 'check Session AB contract-only builtin app body' $Hum @('check', 'fixtures/diagnostics/contract_only_builtin_app_body_fail.hum')
  if ($SessionABH0639CheckApp.ExitCode -ne 1 -or [regex]::Matches($SessionABH0639CheckApp.Output, '\[H0639\]').Count -ne 1) { throw 'Session AB contract-only builtin in app body must fail hum check with exactly one H0639' }
  # `hum full-type-check` inherits the check-stage H0639 (no duplicate).
  $SessionABH0639 = Read-NativeOutputWithExit 'full-type-check Session AB contract-only builtin body' $Hum @('full-type-check', 'fixtures/diagnostics/contract_only_builtin_body_fail.hum')
  if ($SessionABH0639.ExitCode -ne 1 -or [regex]::Matches($SessionABH0639.Output, '\[H0639\]').Count -ne 1) { throw 'Session AB contract-only builtin in body must fail with exactly one H0639' }
  $SessionABH0639App = Read-NativeOutputWithExit 'full-type-check Session AB contract-only builtin app body' $Hum @('full-type-check', 'fixtures/diagnostics/contract_only_builtin_app_body_fail.hum')
  if ($SessionABH0639App.ExitCode -ne 1 -or [regex]::Matches($SessionABH0639App.Output, '\[H0639\]').Count -ne 1) { throw 'Session AB contract-only builtin in app body must fail with exactly one H0639' }
  # `hum run` fails at preflight with H0639, not the runtime trap.
  $SessionABH0639Run = Read-NativeOutputWithExit 'run Session AB contract-only builtin preflight' $Hum @('run', 'fixtures/diagnostics/contract_only_builtin_body_fail.hum')
  if ($SessionABH0639Run.ExitCode -ne 1 -or [regex]::Matches($SessionABH0639Run.Output, '\[H0639\]').Count -ne 1) { throw "Session AB contract-only builtin run must fail at preflight with exactly one H0639, got exit $($SessionABH0639Run.ExitCode): $($SessionABH0639Run.Output)" }
  if ($SessionABH0639Run.Output.Contains('list_count is contract-only')) { throw 'Session AB contract-only builtin run must not reach the runtime trap; preflight H0639 must fire first' }
  # Positive: `list_count` in `ensures:` is accepted with zero diagnostics.
  $SessionABH0639Positive = Read-NativeOutputWithExit 'check Session AB contract-only builtin ensures positive' $Hum @('check', 'fixtures/diagnostics/contract_only_builtin_ensures_ok.hum')
  if ($SessionABH0639Positive.ExitCode -ne 0 -or -not $SessionABH0639Positive.Output.Contains('0 error(s), 0 warning(s)')) { throw "Session AB contract-only builtin in ensures must check clean, got: $($SessionABH0639Positive.Output)" }
  # WO28 #16: block scoping must match the resolver. A `let` inside an
  # if-block or for-each body that shadows an outer binding must not leak
  # its type fact; the outer fact is restored after the block closes.
  # `hum full-type-check` rejects the probe-3 shadow (type_errors=1, exit 1).
  $SessionABBlockIf = Read-NativeOutputWithExit 'full-type-check Session AB if-block shadow' $Hum @('full-type-check', 'fixtures/diagnostics/block_scope_if_shadow_fail.hum')
  if ($SessionABBlockIf.ExitCode -ne 1 -or -not $SessionABBlockIf.Output.Contains('type_errors=1')) { throw "Session AB if-block shadow must fail full-type-check with type_errors=1, got exit $($SessionABBlockIf.ExitCode): $($SessionABBlockIf.Output)" }
  $SessionABBlockForEach = Read-NativeOutputWithExit 'full-type-check Session AB for-each body shadow' $Hum @('full-type-check', 'fixtures/diagnostics/block_scope_foreach_shadow_fail.hum')
  if ($SessionABBlockForEach.ExitCode -ne 1 -or -not $SessionABBlockForEach.Output.Contains('type_errors=1')) { throw "Session AB for-each body shadow must fail full-type-check with type_errors=1, got exit $($SessionABBlockForEach.ExitCode): $($SessionABBlockForEach.Output)" }
  # Positive: shadowing with matching types is accepted.
  $SessionABBlockOk = Read-NativeOutputWithExit 'full-type-check Session AB block scope positive' $Hum @('full-type-check', 'fixtures/diagnostics/block_scope_ok.hum')
  if ($SessionABBlockOk.ExitCode -ne 0 -or -not $SessionABBlockOk.Output.Contains('type_errors=0')) { throw "Session AB block scope positive must pass with type_errors=0, got: $($SessionABBlockOk.Output)" }
  # WO28 #16: distinct-type shadow is accepted; the return fact shows the
  # outer type (integer_literal), proving the inner Text did not leak.
  # Before the fix the leaked Text would have made this a rejection.
  $SessionABBlockDistinctOk = Read-NativeOutputWithExit 'full-type-check Session AB if-block distinct-type shadow' $Hum @('full-type-check', 'fixtures/diagnostics/block_scope_if_shadow_distinct_ok.hum')
  if ($SessionABBlockDistinctOk.ExitCode -ne 0 -or -not $SessionABBlockDistinctOk.Output.Contains('type_errors=0')) { throw "Session AB if-block distinct-type shadow must pass with type_errors=0, got exit $($SessionABBlockDistinctOk.ExitCode): $($SessionABBlockDistinctOk.Output)" }
  if (-not $SessionABBlockDistinctOk.Output.Contains('return `x` expected=UInt actual=integer_literal')) { throw "Session AB if-block distinct-type shadow return fact must show outer integer_literal, got: $($SessionABBlockDistinctOk.Output)" }
  # Runtime: if-block `let` must not leak the inner value; the outer x=3
  # is returned even when the block executes.
  $SessionABBlockRt = Read-NativeOutputWithExit 'run Session AB if-block scope' $Hum @('run', 'fixtures/diagnostics/block_scope_if_runtime.hum', '--entry', 'if_scope_rt', '--args', 'true')
  if ($SessionABBlockRt.ExitCode -ne 0 -or $SessionABBlockRt.Output.Trim() -ne '3') { throw "Session AB if-block runtime must return outer x=3, got exit $($SessionABBlockRt.ExitCode): $($SessionABBlockRt.Output)" }
  # Rejection regression: the binder shadow probe is rejected with
  # type_errors=1. This fixture does not test the binder leak (see below).
  $SessionABBlockBinder = Read-NativeOutputWithExit 'full-type-check Session AB for-each binder shadow' $Hum @('full-type-check', 'fixtures/diagnostics/block_scope_foreach_binder_shadow_fail.hum')
  if ($SessionABBlockBinder.ExitCode -ne 1 -or -not $SessionABBlockBinder.Output.Contains('type_errors=1')) { throw "Session AB for-each binder shadow must fail full-type-check with type_errors=1, got exit $($SessionABBlockBinder.ExitCode): $($SessionABBlockBinder.Output)" }
  # Rejection regression only: this fixture does not test the binder leak.
  # type_check.rs has no for-each binder handling, so the return checker
  # never sees the binder; type_errors=1 happens with or without #16.
  if (-not $SessionABBlockBinder.Output.Contains('not_checked_blocked_by_prior_errors_v0')) { throw "Session AB for-each binder shadow statements must show blocked (stage precedence), got: $($SessionABBlockBinder.Output)" }
  # WO28 #16: the binder leak is proven by the distinct-ok fixture instead.
  # The for-each binder must not leak into the outer statement env: on main
  # this was rejected with actual=Text (leaked binder); fixed it is accepted
  # with the outer actual=integer_literal.
  $SessionABBlockBinderOk = Read-NativeOutputWithExit 'full-type-check Session AB for-each binder distinct-type' $Hum @('full-type-check', 'fixtures/diagnostics/block_scope_foreach_binder_distinct_ok.hum')
  if ($SessionABBlockBinderOk.ExitCode -ne 0 -or -not $SessionABBlockBinderOk.Output.Contains('type_errors=0')) { throw "Session AB for-each binder distinct-type must pass with type_errors=0, got exit $($SessionABBlockBinderOk.ExitCode): $($SessionABBlockBinderOk.Output)" }
  if (-not $SessionABBlockBinderOk.Output.Contains('return `word` expected=UInt actual=integer_literal')) { throw "Session AB for-each binder distinct-type return fact must show outer integer_literal, got: $($SessionABBlockBinderOk.Output)" }
  # Runtime: for-each body `let` must not leak; outer total=0 is returned.
  $SessionABBlockForEachRt = Read-NativeOutputWithExit 'run Session AB for-each body scope' $Hum @('run', 'fixtures/diagnostics/block_scope_foreach_runtime.hum', '--entry', 'foreach_body_runtime', '--args', '[1,2,3]')
  if ($SessionABBlockForEachRt.ExitCode -ne 0 -or $SessionABBlockForEachRt.Output.Trim() -ne '0') { throw "Session AB for-each runtime must return outer total=0, got exit $($SessionABBlockForEachRt.ExitCode): $($SessionABBlockForEachRt.Output)" }
  # Source-spelling coverage: the graph JSON emitter carries the source
  # spelling `a\nb` (backslash-n), not the decoded value. The decoded
  # TextDecodedValue lives in the canonical seal path (Rust-tested); no
  # public JSON command surfaces it.
  $SessionABGraphEscapes = Read-NativeOutput 'graph Session AB text escapes decode' $Hum @('graph', 'fixtures/text_escapes_decode.hum')
  Assert-Json 'graph Session AB text escapes decode' $SessionABGraphEscapes
  if (-not $SessionABGraphEscapes.Contains('a\\nb')) { throw 'Session AB graph output must contain the escaped newline literal' }
  # Byte-exact decoded newline: the tree-walking runner must decode the
  # source "\n" to U+000A (decision 0022). The probe returns the decoded
  # Text; stdout must be exactly two 0x0A bytes (the value plus the CLI
  # println terminator), proving a real newline reaches the byte stream.
  # Byte-exact stdout goes through the shared concurrent-drain helper:
  # the inline sequential stdout-then-stderr read it replaced deadlocks
  # when the child fills the stderr pipe buffer (run 35906343427).
  $SessionABProbe = Read-NativeBytesWithExit 'run Session AB decoded-newline probe' $Hum @('run', 'examples/probes/decoded_newline_probe.hum', '--entry', 'decoded_newline_probe')
  $SessionABProbeBytes = $SessionABProbe.Bytes
  # Failure messages carry the child's stderr/stdout: a bare exit code
  # hid the Windows Session AG failure behind an empty log (run
  # 35914248940). Never discard captured diagnostics again.
  if ($SessionABProbe.ExitCode -ne 0) { throw "Session AB decoded-newline probe expected exit 0, got $($SessionABProbe.ExitCode); stderr: $($SessionABProbe.Stderr); stdout: $([BitConverter]::ToString($SessionABProbeBytes))" }
  if ($SessionABProbe.Stderr -ne '') { throw "Session AB decoded-newline probe must not write to stderr; stderr: $($SessionABProbe.Stderr)" }
  if ($SessionABProbeBytes.Count -ne 2 -or $SessionABProbeBytes[0] -ne 0x0A -or $SessionABProbeBytes[1] -ne 0x0A) { throw "Session AB decoded-newline probe stdout must be exactly two 0x0A bytes, got $([BitConverter]::ToString($SessionABProbeBytes)); stderr: $($SessionABProbe.Stderr)" }

  # Session AG: wordfreq (WO27 Part 2, decisions 0021/0022). The first real
  # program on text_split + text escapes: checker acceptance, pure-helper
  # positive/boundary runs, misuse fail-closed, and evidence linkage.
  $SessionAGProgram = 'examples/tools/wordfreq.hum'
  $SessionAGCheck = Read-NativeOutputWithExit 'check Session AG wordfreq' $Hum @('check', $SessionAGProgram)
  if ($SessionAGCheck.ExitCode -ne 0 -or -not $SessionAGCheck.Output.Contains('0 error(s)')) { throw 'Session AG wordfreq must check with zero errors' }
  $SessionAGGraph = Read-NativeOutput 'graph Session AG wordfreq' $Hum @('graph', $SessionAGProgram)
  Assert-Json 'graph Session AG wordfreq' $SessionAGGraph
  $SessionAGEvidence = Read-NativeOutput 'evidence Session AG wordfreq' $Hum @('evidence', '--format', 'json', $SessionAGProgram)
  Assert-Json 'evidence Session AG wordfreq' $SessionAGEvidence
  # Pure helpers: positive and boundary through hum run. The ArgumentList
  # helper accepts whitespace-bearing text arguments (the channel helper
  # rejects them by design).
  $SessionAGCount = Read-NativeArgumentListWithExit 'run Session AG wordfreq_count positive' $Hum @('run', $SessionAGProgram, '--entry', 'wordfreq_count', '--args', 'hum lang hum')
  if ($SessionAGCount.ExitCode -ne 0 -or $SessionAGCount.Stdout.Trim() -ne '3' -or $SessionAGCount.Stderr -ne '') { throw 'Session AG wordfreq_count must return 3 for "hum lang hum"' }
  $SessionAGWords = Read-NativeArgumentListWithExit 'run Session AG wordfreq_words positive' $Hum @('run', $SessionAGProgram, '--entry', 'wordfreq_words', '--args', 'hum lang hum')
  if ($SessionAGWords.ExitCode -ne 0 -or $SessionAGWords.Stdout.Trim() -ne '[hum, lang, hum]' -or $SessionAGWords.Stderr -ne '') { throw 'Session AG wordfreq_words must return [hum, lang, hum]' }
  $SessionAGEmpty = Read-NativeArgumentListWithExit 'run Session AG wordfreq_count empty boundary' $Hum @('run', $SessionAGProgram, '--entry', 'wordfreq_count', '--args', '')
  if ($SessionAGEmpty.ExitCode -ne 0 -or $SessionAGEmpty.Stdout.Trim() -ne '0' -or $SessionAGEmpty.Stderr -ne '') { throw 'Session AG wordfreq_count must return 0 for empty input' }
  $SessionAGNewline = Read-NativeArgumentListWithExit 'run Session AG wordfreq_words newline boundary' $Hum @('run', $SessionAGProgram, '--entry', 'wordfreq_words', '--args', "hum`nlang`nhum")
  if ($SessionAGNewline.ExitCode -ne 0 -or $SessionAGNewline.Stdout.Trim() -ne '[hum, lang, hum]' -or $SessionAGNewline.Stderr -ne '') { throw 'Session AG wordfreq_words must split on real newlines' }
  # Misuse: a missing --args fails closed with a typed arity error on
  # stderr (exit 2), never a panic or stack trace.
  $SessionAGNoArgs = Read-NativeArgumentListWithExit 'run Session AG wordfreq_count missing args misuse' $Hum @('run', $SessionAGProgram, '--entry', 'wordfreq_count')
  if ($SessionAGNoArgs.ExitCode -ne 2 -or -not $SessionAGNoArgs.Stderr.Contains('expects 1 argument(s), got 0') -or $SessionAGNoArgs.Stderr.Contains('panicked')) { throw 'Session AG missing args must fail closed with the arity error' }
  if ($IsWindows) {
    # Windows: the wordfreq APP entry executes end-to-end through the type
    # gate (WO28 #13: for-each loop variables are typed, so the full
    # type-check gate opens). This is the honest #13 proof: before #13 the
    # run was refused at the gate (blocked_by_unchecked_body_types_v0,
    # exit 2); now the app executes and reaches the file read.
    # WO29 grant-first amendment (decision 0029, PR #58): the refusal is
    # hardware-independent, not a hosted-runner limitation. No classifier
    # in this WO version emits proved, so the no-grant read refuses
    # fail-closed on every platform: the Windows ATA/SATA/NVMe admission
    # branches are demoted to observed-fact extraction with Unproven
    # verdicts, and the pre-demotion gate reason
    # (fixed_local_v0_not_proven_before_candidate_access_v0) is superseded.
    # The pin asserts the demoted refusal shape: exit 1, empty stdout, the
    # typed WordfreqError.read caused-by FileReadError.unavailable chain on
    # stderr, and the JSON envelope's file exercise event carrying the
    # demoted gate reason verbatim (the exact
    # windows_locality_unproven_grant_first_v0 literal; the superseded
    # pre-demotion reason must never reappear) with no admission. The trust
    # run then preserves the classifier's Unproven reason verbatim from this
    # run's refusal evidence (run-to-run comparison, never hardcoded). The
    # mixed-separator fixture-path hypothesis (run 35914248940) was
    # DISPROVEN by run 35918468834: the enriched stderr showed the gate
    # refusal, never a path error. Per-segment joins stay (canonical on
    # both platforms) but they were never the cause.
    # Stdout/stderr drain concurrently inside the helper: the previous
    # inline sequential read deadlocked when hum.exe wrote a long stderr
    # (validation run 35906343427 hung to the 3000 s deadline), hiding the
    # real failure. A hang now fails in minutes with captured stderr.
    # Failure messages carry the child's stderr/stdout: the previous
    # bare "got 1" (run 35914248940) hid the real reason. Never discard
    # captured diagnostics.
    $SessionAGFixture = Join-Path (Join-Path (Join-Path $RepoRoot 'fixtures') 'wordfreq') 'sample.txt'
    $SessionAGFileRead = Read-NativeBytesWithExit 'run Session AG wordfreq app entry locality refusal' $Hum @('run', $SessionAGProgram, '--allow', 'stdout.write', "--allow=files.read=$SessionAGFixture", '--args', $SessionAGFixture)
    $SessionAGStderr = $SessionAGFileRead.Stderr
    if ($SessionAGFileRead.ExitCode -ne 1) { throw "Session AG wordfreq app entry must exit 1 on the grant-first locality refusal, got $($SessionAGFileRead.ExitCode); stderr: $SessionAGStderr" }
    if ($SessionAGFileRead.Bytes.Count -ne 0) { throw "Session AG wordfreq app entry must write no stdout before the refused read; stderr: $SessionAGStderr" }
    if (-not $SessionAGStderr.Contains('WordfreqError.read') -or -not $SessionAGStderr.Contains('FileReadError.unavailable')) { throw "Session AG wordfreq app entry must fail closed with typed WordfreqError.read caused by FileReadError.unavailable (grant-first: attestation missing, no classifier emits proved), got exit $($SessionAGFileRead.ExitCode); stderr: $SessionAGStderr" }
    if ($SessionAGStderr.Contains('panicked')) { throw "Session AG wordfreq app entry must fail closed without panicking; stderr: $SessionAGStderr" }
    # Demoted refusal shape in the evidence bundle: the JSON envelope's file
    # exercise event preserves the classifier's recorded gate reason
    # verbatim in `result`, admits nothing (locality_classification null),
    # and never carries the superseded pre-demotion reason. This pin covers
    # the B3 no-grant case: refusal at admission, zero file opens and zero
    # payload reads (adapter_called false, byte_count 0). It does NOT claim
    # the opened-device comparison (the file is never opened here) and does
    # NOT require the contradiction diagnostic (the distinct B2 case).
    $SessionAGFileReadJson = Read-NativeBytesWithExit 'run Session AG wordfreq app entry locality refusal JSON envelope' $Hum @('run', $SessionAGProgram, '--format', 'json', '--allow', 'stdout.write', "--allow=files.read=$SessionAGFixture", '--args', $SessionAGFixture)
    if ($SessionAGFileReadJson.ExitCode -ne 1) { throw "Session AG wordfreq app entry JSON refusal run must exit 1, got $($SessionAGFileReadJson.ExitCode); stderr: $($SessionAGFileReadJson.Stderr)" }
    $SessionAGRefusalEnvelope = [Text.Encoding]::UTF8.GetString($SessionAGFileReadJson.Bytes) | ConvertFrom-Json
    $SessionAGRefusalEvents = @($SessionAGRefusalEnvelope.authority_events | Where-Object { $_.capability_id -eq 'files.read' -and $_.event_kind -eq 'operation_exercise' })
    if ($SessionAGRefusalEvents.Count -ne 1) { throw "Session AG refusal envelope must carry exactly one files.read exercise event, got $($SessionAGRefusalEvents.Count)" }
    $SessionAGRefusalResult = $SessionAGRefusalEvents[0].result
    # The demoted Windows grant-first gate reason, produced by
    # NativePath::locality_gate_reason under cfg(not(unix)). Pinned by exact
    # literal (platform-scoped, not universal): the pre-demotion
    # fixed_local_v0_not_proven_before_candidate_access_v0 reason is retired
    # in Slice A and must never reappear.
    if ($SessionAGRefusalResult -cne 'windows_locality_unproven_grant_first_v0') { throw "Session AG refusal envelope must carry the demoted Windows grant-first gate reason verbatim, got '$SessionAGRefusalResult'" }
    $SessionAGRefusalClassifierReason = $SessionAGRefusalEvents[0].classifier_reason
    if ([string]::IsNullOrEmpty($SessionAGRefusalClassifierReason)) { throw 'Session AG refusal envelope must record the classifier Unproven reason verbatim in classifier_reason' }
    if ($null -ne $SessionAGRefusalEvents[0].locality_classification) { throw "Session AG refusal must admit nothing: locality_classification must be null, got '$($SessionAGRefusalEvents[0].locality_classification)'" }
    if ($SessionAGRefusalEvents[0].adapter_called -ne $false) { throw 'Session AG refusal must open no file: adapter_called must be false' }
    if ($SessionAGRefusalEvents[0].byte_count -ne 0) { throw "Session AG refusal must read no payload: byte_count must be 0, got $($SessionAGRefusalEvents[0].byte_count)" }
    # Windows misuse: without the files.read grant the APP entry fails
    # closed with the typed denial (WordfreqError.read caused by
    # FileReadError.denied), never a panic or generic trap.
    $SessionAGDenied = Read-NativeArgumentListWithExit 'run Session AG wordfreq ungranted app entry denial' $Hum @('run', $SessionAGProgram, '--allow', 'stdout.write', '--args', $SessionAGFixture)
    if ($SessionAGDenied.ExitCode -ne 1 -or -not $SessionAGDenied.Stderr.Contains('WordfreqError.read') -or -not $SessionAGDenied.Stderr.Contains('FileReadError.denied') -or $SessionAGDenied.Stderr.Contains('panicked')) { throw "Session AG ungranted app entry must fail closed with typed WordfreqError.read caused by FileReadError.denied, got exit $($SessionAGDenied.ExitCode); stderr: $($SessionAGDenied.Stderr)" }
    # Windows trust-flag run (WO29 Item 6, grant-first): consent + exact
    # trust attestation admits on unprovable storage with the external-trust
    # label. This branch cannot execute on the Linux CI host: every
    # assertion below is written from the code contract (run.rs evidence
    # shapes, FileObjectIdentity::render in src/file_read.rs), not from an
    # observed Windows run. The byte-exact stdout is the same 28-byte
    # expected string the unix trust-flag run uses.
    $SessionAGExpectedStdout = [Text.Encoding]::UTF8.GetBytes("hum`nlang`nhum`nhum: 2`nlang: 1`n")
    $SessionAGTrust = Read-NativeBytesWithExit 'run Session AG wordfreq app entry trust-flag admission' $Hum @('run', $SessionAGProgram, '--allow', 'stdout.write', "--allow=files.read=$SessionAGFixture", '--trust-locality', "files.read=$SessionAGFixture", '--args', $SessionAGFixture)
    if ($SessionAGTrust.ExitCode -ne 0) { throw "Session AG Windows trust-flag run must exit 0, got $($SessionAGTrust.ExitCode); stderr: $($SessionAGTrust.Stderr)" }
    if ($SessionAGTrust.Bytes.Count -ne $SessionAGExpectedStdout.Count) { throw "Session AG Windows trust-flag stdout must be exactly $($SessionAGExpectedStdout.Count) bytes, got $($SessionAGTrust.Bytes.Count)" }
    for ($SessionAGByteIndex = 0; $SessionAGByteIndex -lt $SessionAGExpectedStdout.Count; $SessionAGByteIndex++) {
      if ($SessionAGTrust.Bytes[$SessionAGByteIndex] -ne $SessionAGExpectedStdout[$SessionAGByteIndex]) { throw "Session AG Windows trust-flag stdout byte $SessionAGByteIndex must be $($SessionAGExpectedStdout[$SessionAGByteIndex]), got $($SessionAGTrust.Bytes[$SessionAGByteIndex])" }
    }
    if (-not $SessionAGTrust.Stderr.Contains('trusted-not-proven')) { throw "Session AG Windows trust-flag run must carry the trusted-not-proven evidence label on stderr; stderr: $($SessionAGTrust.Stderr)" }
    if ($SessionAGTrust.Stderr.Contains('panicked')) { throw "Session AG Windows trust-flag run must not panic; stderr: $($SessionAGTrust.Stderr)" }
    $SessionAGTrustJson = Read-NativeBytesWithExit 'run Session AG wordfreq app entry trust-flag JSON envelope' $Hum @('run', $SessionAGProgram, '--format', 'json', '--allow', 'stdout.write', "--allow=files.read=$SessionAGFixture", '--trust-locality', "files.read=$SessionAGFixture", '--args', $SessionAGFixture)
    if ($SessionAGTrustJson.ExitCode -ne 0) { throw "Session AG Windows trust-flag JSON run must exit 0, got $($SessionAGTrustJson.ExitCode); stderr: $($SessionAGTrustJson.Stderr)" }
    $SessionAGTrustEnvelopeText = [Text.Encoding]::UTF8.GetString($SessionAGTrustJson.Bytes)
    if (-not $SessionAGTrustEnvelopeText.TrimStart().StartsWith('{')) { throw "Session AG Windows trust-flag JSON stdout must carry only the envelope, got: $SessionAGTrustEnvelopeText" }
    $SessionAGTrustEnvelope = $SessionAGTrustEnvelopeText | ConvertFrom-Json
    $SessionAGTrustClassified = @($SessionAGTrustEnvelope.authority_events | Where-Object { $null -ne $_.locality_classification })
    if ($SessionAGTrustClassified.Count -ne 1) { throw "Session AG Windows trust-flag envelope must carry exactly one classified authority event, got $($SessionAGTrustClassified.Count)" }
    if ($SessionAGTrustClassified[0].locality_classification -ne 'external-trust') { throw "Session AG Windows trust-flag envelope locality_classification must be 'external-trust', got '$($SessionAGTrustClassified[0].locality_classification)'" }
    if ($SessionAGTrustClassified[0].trust_locality_present -ne $true) { throw 'Session AG Windows trust-flag envelope must record trust_locality_present=true' }
    $SessionAGTrustEvidence = @($SessionAGTrustClassified[0].locality_evidence)
    if (@($SessionAGTrustEvidence | Where-Object { $_ -match '^attestation: operator attested files\.read=' }).Count -ne 1) { throw "Session AG Windows trust-flag evidence must carry the attestation fact; evidence: $($SessionAGTrustEvidence -join ' | ')" }
    if (@($SessionAGTrustEvidence | Where-Object { $_ -match '^allow: matching files\.read=' }).Count -ne 1) { throw "Session AG Windows trust-flag evidence must carry the matching-grant fact; evidence: $($SessionAGTrustEvidence -join ' | ')" }
    if (@($SessionAGTrustEvidence | Where-Object { $_ -match '^classifier: .* \(proof unavailable\)$' }).Count -ne 1) { throw "Session AG Windows trust-flag evidence must honestly record the classifier's Unproven reason; evidence: $($SessionAGTrustEvidence -join ' | ')" }
    # P1-P4 are observation/enforcement outcomes on the trust path, never
    # proof claims: P1 the classifier's unproven verdict, P2 the bind
    # verdict, P3/P4 the walk and ordinary-file enforcement outcomes.
    if (@($SessionAGTrustEvidence | Where-Object { $_ -match '^P1: observed classifier verdict: unproven \(.*\); proof unavailable$' }).Count -ne 1) { throw "Session AG Windows external-trust evidence must carry exactly one P1 observation outcome; evidence: $($SessionAGTrustEvidence -join ' | ')" }
    if (@($SessionAGTrustEvidence | Where-Object { $_ -match '^P2: ' }).Count -ne 1) { throw "Session AG Windows external-trust evidence must carry exactly one P2 bind outcome; evidence: $($SessionAGTrustEvidence -join ' | ')" }
    if (@($SessionAGTrustEvidence | Where-Object { $_ -match '^P3: ' }).Count -ne 1) { throw "Session AG Windows external-trust evidence must carry exactly one P3 walk outcome; evidence: $($SessionAGTrustEvidence -join ' | ')" }
    if (@($SessionAGTrustEvidence | Where-Object { $_ -match '^P4: ' }).Count -ne 1) { throw "Session AG Windows external-trust evidence must carry exactly one P4 ordinary-file outcome; evidence: $($SessionAGTrustEvidence -join ' | ')" }
    if (@($SessionAGTrustEvidence | Where-Object { $_ -match 'proved' }).Count -ne 0) { throw "Session AG Windows external-trust evidence must carry no proof claims; evidence: $($SessionAGTrustEvidence -join ' | ')" }
    # Run-to-run preservation: the trust path must carry the classifier's
    # exact Unproven reason from THIS run's refusal evidence, verbatim -- no
    # normalization, no substitution, never hardcoded (the Azure runner's
    # virtual/SCSI disk reason is host-specific).
    if ($SessionAGTrustClassified[0].classifier_reason -cne $SessionAGRefusalClassifierReason) { throw "Session AG Windows trust-flag envelope must preserve the classifier reason verbatim from the refusal run ('$SessionAGRefusalClassifierReason'), got '$($SessionAGTrustClassified[0].classifier_reason)'" }
    # Bound file identity: platform-correct Windows volume/file identity per
    # FileObjectIdentity::render (src/file_read.rs): the 64-bit volume
    # serial plus the 128-bit FILE_ID_INFO file ID as 32 lowercase hex
    # digits. Values are host-dependent: assert the shape, never the values.
    $SessionAGBoundIdentity = $SessionAGTrustClassified[0].bound_file_identity
    if ($SessionAGBoundIdentity -notmatch '^volume_serial=\d+ file_id=[0-9a-f]{32}$') { throw "Session AG Windows bound_file_identity must match '^volume_serial=<n> file_id=<32 hex>', got '$SessionAGBoundIdentity'" }
    $SessionAGTrustOutputNumbers = @($SessionAGTrustEnvelope.program_output_bytes)
    if ($SessionAGTrustOutputNumbers.Count -ne $SessionAGExpectedStdout.Count) { throw "Session AG Windows trust-flag envelope program_output_bytes must have exactly $($SessionAGExpectedStdout.Count) entries, got $($SessionAGTrustOutputNumbers.Count)" }
    for ($SessionAGNumberIndex = 0; $SessionAGNumberIndex -lt $SessionAGExpectedStdout.Count; $SessionAGNumberIndex++) {
      if ($SessionAGTrustOutputNumbers[$SessionAGNumberIndex] -ne $SessionAGExpectedStdout[$SessionAGNumberIndex]) { throw "Session AG Windows trust-flag envelope program_output_bytes entry $SessionAGNumberIndex must be $($SessionAGExpectedStdout[$SessionAGNumberIndex]), got $($SessionAGTrustOutputNumbers[$SessionAGNumberIndex])" }
    }
    $global:LASTEXITCODE = 0
  } else {
    # Non-Windows (unix): WO29 Slice A grant-first (decision 0029, PR #58).
    # No classifier in this WO version emits proved, so the
    # consent-without-attestation probe ALWAYS refuses fail-closed, on every
    # storage: exit 1, empty stdout, the typed WordfreqError.read caused-by
    # FileReadError.unavailable chain, no panic, no proved mention. The
    # --trust-locality flag then admits with the external-trust label
    # (operator attestation: per-invocation, per-path, CLI-only).
    function Assert-SessionAGStdoutBytes {
      param([byte[]] $Bytes, [byte[]] $Expected, [string] $Label)
      if ($Bytes.Count -ne $Expected.Count) { throw "$Label must be exactly $($Expected.Count) bytes, got $($Bytes.Count)" }
      for ($SessionAGByteIndex = 0; $SessionAGByteIndex -lt $Expected.Count; $SessionAGByteIndex++) {
        if ($Bytes[$SessionAGByteIndex] -ne $Expected[$SessionAGByteIndex]) { throw "$Label byte $SessionAGByteIndex must be $($Expected[$SessionAGByteIndex]), got $($Bytes[$SessionAGByteIndex])" }
      }
    }
    function Assert-SessionAGEnvelope {
      param([byte[]] $Bytes, [string] $Label)
      $SessionAGEnvelopeText = [Text.Encoding]::UTF8.GetString($Bytes)
      if (-not $SessionAGEnvelopeText.TrimStart().StartsWith('{')) { throw "$Label stdout must carry only the JSON envelope, got: $SessionAGEnvelopeText" }
      $SessionAGEnvelopeText | ConvertFrom-Json
    }
    function Get-SessionAGClassifiedEvents {
      param([object] $Envelope)
      @($Envelope.authority_events | Where-Object { $null -ne $_.locality_classification })
    }
    function Assert-SessionAGProgramOutputBytes {
      param([object] $Numbers, [byte[]] $Expected, [string] $Label)
      $SessionAGActualNumbers = @($Numbers)
      if ($SessionAGActualNumbers.Count -ne $Expected.Count) { throw "$Label must have exactly $($Expected.Count) entries, got $($SessionAGActualNumbers.Count)" }
      for ($SessionAGNumberIndex = 0; $SessionAGNumberIndex -lt $Expected.Count; $SessionAGNumberIndex++) {
        if ($SessionAGActualNumbers[$SessionAGNumberIndex] -ne $Expected[$SessionAGNumberIndex]) { throw "$Label entry $SessionAGNumberIndex must be $($Expected[$SessionAGNumberIndex]), got $($SessionAGActualNumbers[$SessionAGNumberIndex])" }
      }
    }
    $SessionAGFixture = Join-Path (Join-Path (Join-Path $RepoRoot 'fixtures') 'wordfreq') 'sample.txt'
    # Byte-exact expected app-entry stdout for fixtures/wordfreq/sample.txt:
    # the three word lines, then the word: count summary lines ("hum: 2",
    # "lang: 1") -- 28 bytes. The app entry completes with AppSuccess, so
    # the CLI prints nothing beyond the program's own writes.
    $SessionAGExpectedStdout = [Text.Encoding]::UTF8.GetBytes("hum`nlang`nhum`nhum: 2`nlang: 1`n")
    $SessionAGFileRead = Read-NativeBytesWithExit 'run Session AG wordfreq app entry consent-without-attestation probe' $Hum @('run', $SessionAGProgram, '--allow', 'stdout.write', "--allow=files.read=$SessionAGFixture", '--args', $SessionAGFixture)
    $SessionAGStderr = $SessionAGFileRead.Stderr
    # Grant-first: the probe ALWAYS refuses. No proved branch exists.
    if ($SessionAGFileRead.ExitCode -ne 1) { throw "Session AG wordfreq app entry consent-without-attestation probe must exit 1 (grant-first refusal), got $($SessionAGFileRead.ExitCode); stderr: $SessionAGStderr" }
    if ($SessionAGFileRead.Bytes.Count -ne 0) { throw "Session AG wordfreq app entry must write no stdout before the refused read; stderr: $SessionAGStderr" }
    if (-not $SessionAGStderr.Contains('WordfreqError.read') -or -not $SessionAGStderr.Contains('FileReadError.unavailable')) { throw "Session AG wordfreq app entry must fail closed with typed WordfreqError.read caused by FileReadError.unavailable (locality unproven: attestation missing), got exit $($SessionAGFileRead.ExitCode); stderr: $SessionAGStderr" }
    if ($SessionAGStderr.Contains('panicked')) { throw "Session AG wordfreq app entry must fail closed without panicking; stderr: $SessionAGStderr" }
    if ($SessionAGStderr.Contains('proved')) { throw "Session AG consent-without-attestation refusal must never mention proved (no classifier emits proved); stderr: $SessionAGStderr" }
    # Reason pin (BDFL A2/A5/E1): the JSON envelope's file exercise event
    # preserves the classifier's recorded gate reason verbatim. On unix this
    # is the platform-selected constant from NativePath::locality_gate_reason
    # (storage-independent; the storage-specific classifier reason varies by
    # host and is not pinned by literal here). This pin also covers the B3
    # no-grant case: refusal at admission, zero file opens and zero payload
    # reads (adapter_called false, byte_count 0). It does NOT claim the
    # opened-device comparison (the file is never opened here) and does NOT
    # require the contradiction diagnostic (the distinct B2 case).
    $SessionAGFileReadJson = Read-NativeBytesWithExit 'run Session AG wordfreq app entry consent-without-attestation JSON envelope' $Hum @('run', $SessionAGProgram, '--format', 'json', '--allow', 'stdout.write', "--allow=files.read=$SessionAGFixture", '--args', $SessionAGFixture)
    if ($SessionAGFileReadJson.ExitCode -ne 1) { throw "Session AG wordfreq app entry JSON refusal run must exit 1, got $($SessionAGFileReadJson.ExitCode); stderr: $($SessionAGFileReadJson.Stderr)" }
    $SessionAGRefusalEnvelope = Assert-SessionAGEnvelope $SessionAGFileReadJson.Bytes 'Session AG wordfreq app entry refusal envelope'
    $SessionAGRefusalEvents = @($SessionAGRefusalEnvelope.authority_events | Where-Object { $_.capability_id -eq 'files.read' -and $_.event_kind -eq 'operation_exercise' })
    if ($SessionAGRefusalEvents.Count -ne 1) { throw "Session AG refusal envelope must carry exactly one files.read exercise event, got $($SessionAGRefusalEvents.Count)" }
    if ($SessionAGRefusalEvents[0].result -cne 'p1_locality_unproven_on_this_platform_v0') { throw "Session AG refusal envelope must preserve the unix gate reason verbatim, got '$($SessionAGRefusalEvents[0].result)'" }
    # The classifier's exact Unproven reason, captured from THIS run's
    # evidence for the run-to-run preservation check on the trust path
    # below. Storage-specific (overlayfs, loop, tmpfs emit different
    # reasons), so it is compared verbatim between the two runs, never
    # hardcoded.
    $SessionAGRefusalClassifierReason = $SessionAGRefusalEvents[0].classifier_reason
    if ([string]::IsNullOrEmpty($SessionAGRefusalClassifierReason)) { throw 'Session AG refusal envelope must record the classifier Unproven reason verbatim in classifier_reason' }
    if ($null -ne $SessionAGRefusalEvents[0].locality_classification) { throw "Session AG refusal must admit nothing: locality_classification must be null, got '$($SessionAGRefusalEvents[0].locality_classification)'" }
    if ($SessionAGRefusalEvents[0].adapter_called -ne $false) { throw 'Session AG refusal must open no file: adapter_called must be false' }
    if ($SessionAGRefusalEvents[0].byte_count -ne 0) { throw "Session AG refusal must read no payload: byte_count must be 0, got $($SessionAGRefusalEvents[0].byte_count)" }
    # The trust-flag run: the probe invocation plus --trust-locality
    # files.read=<fixture> placed BEFORE --args (after --args it would be a
    # program arg). Attestation always admits with the external-trust label
    # (operator attestation: per-invocation, per-path, CLI-only).
    $SessionAGTrust = Read-NativeBytesWithExit 'run Session AG wordfreq app entry trust-flag admission' $Hum @('run', $SessionAGProgram, '--allow', 'stdout.write', "--allow=files.read=$SessionAGFixture", '--trust-locality', "files.read=$SessionAGFixture", '--args', $SessionAGFixture)
    # The trust path admits on coherent backing; on contradictory backing
    # (mountinfo/stat device mismatch, e.g. container overlayfs reporting
    # a synthetic st_dev) it fails closed with the typed contradiction
    # rejection. Both are honest, verified outcomes: admission carries the
    # external-trust evidence, rejection carries the contradiction reason
    # with empty stdout and zero payload reads.
    $SessionAGTrustContradiction = $SessionAGTrust.ExitCode -ne 0 -and $SessionAGTrust.Stderr.Contains('p1_mountinfo_stat_contradiction_v0')
    if ($SessionAGTrustContradiction) {
      if ($SessionAGTrust.Bytes.Count -ne 0) { throw "Session AG trust-flag contradiction rejection must leave stdout empty, got $($SessionAGTrust.Bytes.Count) bytes" }
      if (-not $SessionAGTrust.Stderr.Contains('FileReadError.contradictory_backing_evidence')) { throw "Session AG trust-flag contradiction rejection must carry the typed FileReadError.contradictory_backing_evidence; stderr: $($SessionAGTrust.Stderr)" }
      if ($SessionAGTrust.Stderr.Contains('panicked')) { throw "Session AG trust-flag contradiction rejection must not panic; stderr: $($SessionAGTrust.Stderr)" }
    } else {
    if ($SessionAGTrust.ExitCode -ne 0) { throw "Session AG trust-flag run must exit 0, got $($SessionAGTrust.ExitCode); stderr: $($SessionAGTrust.Stderr)" }
    Assert-SessionAGStdoutBytes $SessionAGTrust.Bytes $SessionAGExpectedStdout 'Session AG wordfreq app entry trust-flag stdout'
    if (-not $SessionAGTrust.Stderr.Contains('trusted-not-proven')) { throw "Session AG trust-flag run must carry the trusted-not-proven evidence label on stderr; stderr: $($SessionAGTrust.Stderr)" }
    if ($SessionAGTrust.Stderr.Contains('panicked')) { throw "Session AG trust-flag run must not panic; stderr: $($SessionAGTrust.Stderr)" }
    $SessionAGTrustJson = Read-NativeBytesWithExit 'run Session AG wordfreq app entry trust-flag JSON envelope' $Hum @('run', $SessionAGProgram, '--format', 'json', '--allow', 'stdout.write', "--allow=files.read=$SessionAGFixture", '--trust-locality', "files.read=$SessionAGFixture", '--args', $SessionAGFixture)
    if ($SessionAGTrustJson.ExitCode -ne 0) { throw "Session AG trust-flag JSON run must exit 0, got $($SessionAGTrustJson.ExitCode); stderr: $($SessionAGTrustJson.Stderr)" }
    $SessionAGTrustEnvelope = Assert-SessionAGEnvelope $SessionAGTrustJson.Bytes 'Session AG wordfreq app entry trust-flag envelope'
    $SessionAGTrustClassified = Get-SessionAGClassifiedEvents $SessionAGTrustEnvelope
    if ($SessionAGTrustClassified.Count -ne 1) { throw "Session AG trust-flag envelope must carry exactly one classified authority event, got $($SessionAGTrustClassified.Count)" }
    if ($SessionAGTrustClassified[0].locality_classification -ne 'external-trust') { throw "Session AG trust-flag envelope locality_classification must be 'external-trust', got '$($SessionAGTrustClassified[0].locality_classification)'" }
    # Run-to-run preservation: the trust path must carry the classifier's
    # exact Unproven reason from THIS harness's refusal run, verbatim -- no
    # normalization, no substitution, never hardcoded.
    if ($SessionAGTrustClassified[0].classifier_reason -cne $SessionAGRefusalClassifierReason) { throw "Session AG trust-flag envelope must preserve the classifier reason verbatim from the refusal run ('$SessionAGRefusalClassifierReason'), got '$($SessionAGTrustClassified[0].classifier_reason)'" }
    Assert-SessionAGProgramOutputBytes $SessionAGTrustEnvelope.program_output_bytes $SessionAGExpectedStdout 'Session AG trust-flag envelope program_output_bytes'
    $SessionAGTrustEvidence = @($SessionAGTrustClassified[0].locality_evidence)
    # P1-P4 are observation/enforcement outcomes on the trust path, never
    # proof claims: P1 the classifier's unproven verdict, P2 the bind
    # verdict, P3/P4 the walk and ordinary-file enforcement outcomes.
    if (@($SessionAGTrustEvidence | Where-Object { $_ -match '^P1: observed classifier verdict: unproven \(.*\); proof unavailable$' }).Count -ne 1) { throw "Session AG external-trust evidence must carry exactly one P1 observation outcome; evidence: $($SessionAGTrustEvidence -join ' | ')" }
    if (@($SessionAGTrustEvidence | Where-Object { $_ -match '^P2: ' }).Count -ne 1) { throw "Session AG external-trust evidence must carry exactly one P2 bind outcome; evidence: $($SessionAGTrustEvidence -join ' | ')" }
    if (@($SessionAGTrustEvidence | Where-Object { $_ -match '^P3: ' }).Count -ne 1) { throw "Session AG external-trust evidence must carry exactly one P3 walk outcome; evidence: $($SessionAGTrustEvidence -join ' | ')" }
    if (@($SessionAGTrustEvidence | Where-Object { $_ -match '^P4: ' }).Count -ne 1) { throw "Session AG external-trust evidence must carry exactly one P4 ordinary-file outcome; evidence: $($SessionAGTrustEvidence -join ' | ')" }
    if (@($SessionAGTrustEvidence | Where-Object { $_ -match 'proved' }).Count -ne 0) { throw "Session AG external-trust evidence must carry no proof claims; evidence: $($SessionAGTrustEvidence -join ' | ')" }
    if (@($SessionAGTrustEvidence | Where-Object { $_ -match '^attestation: operator attested files\.read=' }).Count -ne 1) { throw "Session AG trust-flag evidence must carry the attestation fact; evidence: $($SessionAGTrustEvidence -join ' | ')" }
    if (@($SessionAGTrustEvidence | Where-Object { $_ -match '^classifier: .* \(proof unavailable\)$' }).Count -ne 1) { throw "Session AG trust-flag evidence must honestly record the classifier's Unproven reason; evidence: $($SessionAGTrustEvidence -join ' | ')" }
    # Bound file identity: the opened file's (dev, ino) per
    # FileObjectIdentity::render, verified against stat of the fixture.
    $SessionAGStatRaw = (& stat -c '%d %i' $SessionAGFixture) -join ''
    $SessionAGStatParts = $SessionAGStatRaw.Trim() -split '\s+'
    if ($SessionAGStatParts.Count -ne 2) { throw "stat -c '%d %i' must report device and inode for $SessionAGFixture, got '$SessionAGStatRaw'" }
    $SessionAGExpectedIdentity = "dev=$($SessionAGStatParts[0]) ino=$($SessionAGStatParts[1])"
    if ($SessionAGTrustClassified[0].bound_file_identity -ne $SessionAGExpectedIdentity) { throw "Session AG trust-flag bound_file_identity must be '$SessionAGExpectedIdentity', got '$($SessionAGTrustClassified[0].bound_file_identity)'" }
    }
    # Non-Windows misuse: without the files.read grant the APP entry fails
    # closed with the typed denial (WordfreqError.read caused by
    # FileReadError.denied), never a panic or generic trap.
    $SessionAGDenied = Read-NativeArgumentListWithExit 'run Session AG wordfreq ungranted app entry denial' $Hum @('run', $SessionAGProgram, '--allow', 'stdout.write', '--args', $SessionAGFixture)
    if ($SessionAGDenied.ExitCode -ne 1 -or -not $SessionAGDenied.Stderr.Contains('WordfreqError.read') -or -not $SessionAGDenied.Stderr.Contains('FileReadError.denied') -or $SessionAGDenied.Stderr.Contains('panicked')) { throw "Session AG ungranted app entry must fail closed with typed WordfreqError.read caused by FileReadError.denied, got exit $($SessionAGDenied.ExitCode); stderr: $($SessionAGDenied.Stderr)" }
    $global:LASTEXITCODE = 0
  }

  $SessionAAPositive = 'examples/probes/runner_replay_clock.hum'
  foreach ($Command in @('resolve', 'full-type-check', 'effect-check', 'ownership-check', 'resource-check', 'core-preview', 'core-lower', 'core-verify')) {
    $Surface = Read-NativeOutput "Session AA $Command positive" $Hum @($Command, '--format', 'json', $SessionAAPositive)
    Assert-Json "Session AA $Command positive" $Surface
  }
  $SessionAAGraph = Read-NativeOutput 'Session AA graph positive' $Hum @('graph', $SessionAAPositive)
  Assert-Json 'Session AA graph positive' $SessionAAGraph

  $SessionAAFirst = Read-NativeChannelsWithExit 'run Session AA ordered replay first' $Hum @('run', $SessionAAPositive, '--allow', 'clock.replay', '--allow', 'stdout.write', '--replay-tick', '1', '--replay-tick', '7')
  $SessionAARepeat = Read-NativeChannelsWithExit 'run Session AA ordered replay repeat' $Hum @('run', $SessionAAPositive, '--allow', 'clock.replay', '--allow', 'stdout.write', '--replay-tick=1', '--replay-tick=7')
  if ($SessionAAFirst.ExitCode -ne 0 -or $SessionAAFirst.Stdout -ne 'seven' -or $SessionAAFirst.Stderr -ne '' -or $SessionAARepeat.ExitCode -ne $SessionAAFirst.ExitCode -or $SessionAARepeat.Stdout -ne $SessionAAFirst.Stdout -or $SessionAARepeat.Stderr -ne $SessionAAFirst.Stderr) { throw 'Session AA identical complete replay inputs must reproduce exact process channels' }
  $SessionAAChanged = Read-NativeChannelsWithExit 'run Session AA changed replay tick' $Hum @('run', $SessionAAPositive, '--allow', 'clock.replay', '--allow', 'stdout.write', '--replay-tick', '1', '--replay-tick', '8')
  if ($SessionAAChanged.ExitCode -ne 0 -or $SessionAAChanged.Stdout -ne 'other' -or $SessionAAChanged.Stderr -ne '') { throw 'Session AA changed second tick must select the other fixed literal' }

  foreach ($Denied in @(
    @{ Name = 'default deny despite supplied values'; Args = @('run', $SessionAAPositive, '--allow', 'stdout.write', '--replay-tick', '1', '--replay-tick', '7') },
    @{ Name = 'explicit deny overrides allow'; Args = @('run', $SessionAAPositive, '--allow', 'clock.replay', '--deny', 'clock.replay', '--allow', 'stdout.write', '--replay-tick', '1', '--replay-tick', '7') }
  )) {
    $DeniedRun = Read-NativeChannelsWithExit "run Session AA $($Denied.Name)" $Hum $Denied.Args
    if ($DeniedRun.ExitCode -ne 1 -or $DeniedRun.Stdout -ne '' -or -not $DeniedRun.Stderr.Contains('failure: ReplayAppError.replay') -or -not $DeniedRun.Stderr.Contains('caused by: ReplayClockError.denied') -or $DeniedRun.Stderr.Contains('ReplayClockError.exhausted') -or $DeniedRun.Stderr.Contains('runtime trap')) { throw "Session AA $($Denied.Name) must be typed denial before replay or output adapter access" }
  }

  $SessionAAExhausted = Read-NativeChannelsWithExit 'run Session AA exhausted replay sequence' $Hum @('run', $SessionAAPositive, '--allow', 'clock.replay', '--allow', 'stdout.write', '--replay-tick', '1')
  if ($SessionAAExhausted.ExitCode -ne 1 -or $SessionAAExhausted.Stdout -ne '' -or -not $SessionAAExhausted.Stderr.Contains('failure: ReplayAppError.replay') -or -not $SessionAAExhausted.Stderr.Contains('caused by: ReplayClockError.exhausted') -or -not $SessionAAExhausted.Stderr.Contains('while calling `read_tick`') -or -not $SessionAAExhausted.Stderr.Contains('originated at examples/probes/runner_replay_clock.hum:30:22') -or $SessionAAExhausted.Stderr.Contains('runtime trap')) { throw 'Session AA exhaustion must preserve the W-style outer-to-root causal chain' }

  $SessionAAMissing = 'fixtures/app_entry/session_aa_missing_replay_source_fail.hum'
  $SessionAAMissingHuman = Read-NativeOutputWithExit 'check Session AA missing replay source human' $Hum @('check', $SessionAAMissing)
  $SessionAAMissingJson = Read-NativeOutputWithExit 'check Session AA missing replay source JSON' $Hum @('check', '--format', 'json', $SessionAAMissing)
  if ($SessionAAMissingHuman.ExitCode -ne 1 -or [regex]::Matches($SessionAAMissingHuman.Output, 'error\[H0625\]').Count -ne 1 -or $SessionAAMissingJson.ExitCode -ne 1) { throw 'Session AA missing source authority must emit exactly one H0625' }
  Assert-Json 'check Session AA missing replay source JSON' $SessionAAMissingJson.Output
  $SessionAAMissingParsed = $SessionAAMissingJson.Output | ConvertFrom-Json
  $SessionAAMissingDiagnostic = @($SessionAAMissingParsed.diagnostics | Where-Object { $_.code -eq 'H0625' })[0]
  if ($null -eq $SessionAAMissingDiagnostic -or @($SessionAAMissingDiagnostic.related_spans).Count -ne 2 -or -not $SessionAAMissingHuman.Output.Contains($SessionAAMissingDiagnostic.message) -or -not $SessionAAMissingHuman.Output.Contains($SessionAAMissingDiagnostic.help)) { throw 'Session AA H0625 human/JSON call-task-app blame disagrees' }
  $SessionAAMissingEffect = Read-NativeOutputWithExit 'effect Session AA missing replay source' $Hum @('effect-check', '--format', 'json', $SessionAAMissing)
  Assert-Json 'effect Session AA missing replay source' $SessionAAMissingEffect.Output
  $SessionAAMissingEffectParsed = $SessionAAMissingEffect.Output | ConvertFrom-Json
  $SessionAAMissingRow = @($SessionAAMissingEffectParsed.effect_items | ForEach-Object { $_.boundary_checks } | Where-Object { $_.diagnostic_code -eq 'H0625' })[0]
  if ($null -eq $SessionAAMissingRow -or $SessionAAMissingRow.status -ne 'rejected_missing_replay_source_authority_v0' -or $SessionAAMissingRow.core_effect -ne 'time' -or $null -eq $SessionAAMissingRow.app_span -or $null -eq $SessionAAMissingRow.caller_span -or @($SessionAAMissingRow.route_spans).Count -ne 1) { throw 'Session AA H0625 effect row must preserve the exact replay route and Core time fact' }
  $SessionAAMissingRun = Read-NativeChannelsWithExit 'run Session AA missing replay source' $Hum @('run', $SessionAAMissing, '--allow', 'clock.replay', '--replay-tick', '1')
  if ($SessionAAMissingRun.ExitCode -ne 1 -or $SessionAAMissingRun.Stdout -ne '' -or [regex]::Matches($SessionAAMissingRun.Stderr, 'error\[H0625\]').Count -ne 1 -or $SessionAAMissingRun.Stderr.Contains('runtime trap')) { throw 'Session AA H0625 must block before replay adapter execution' }

  $SessionAAMissingCaller = Read-NativeChannelsWithExit 'run Session AA replay authority laundering' $Hum @('run', 'fixtures/app_entry/session_aa_missing_replay_caller_fail.hum', '--allow', 'clock.replay', '--replay-tick', '1')
  if ($SessionAAMissingCaller.ExitCode -ne 1 -or $SessionAAMissingCaller.Stdout -ne '' -or [regex]::Matches($SessionAAMissingCaller.Stderr, 'error\[H0618\]').Count -ne 1 -or $SessionAAMissingCaller.Stderr.Contains('H0625') -or $SessionAAMissingCaller.Stderr.Contains('runtime trap')) { throw 'Session AA caller closure must prevent replay authority laundering under H0618' }

  $SessionAAInvalid = 'fixtures/full_type_check/session_aa_invalid_replay_call_fail.hum'
  $SessionAAInvalidHuman = Read-NativeOutputWithExit 'full type Session AA invalid replay call human' $Hum @('full-type-check', $SessionAAInvalid)
  $SessionAAInvalidType = Read-NativeOutputWithExit 'full type Session AA invalid replay call' $Hum @('full-type-check', '--format', 'json', $SessionAAInvalid)
  if ($SessionAAInvalidHuman.ExitCode -ne 1 -or $SessionAAInvalidType.ExitCode -ne 1) { throw 'Session AA invalid replay call must block full type human and JSON' }
  Assert-Json 'full type Session AA invalid replay call' $SessionAAInvalidType.Output
  $SessionAAInvalidParsed = $SessionAAInvalidType.Output | ConvertFrom-Json
  $SessionAAInvalidRow = @($SessionAAInvalidParsed.typed_items | ForEach-Object { $_.statements } | Where-Object { $_.diagnostic_code -eq 'H0640' })[0]
  if ($null -eq $SessionAAInvalidRow -or $SessionAAInvalidRow.reason -ne 'call_argument_count_mismatch_v0' -or $null -ne $SessionAAInvalidRow.expected_type -or $SessionAAInvalidType.Output.Contains('H0907') -or -not $SessionAAInvalidHuman.Output.Contains('diagnostic=H0640') -or -not $SessionAAInvalidHuman.Output.Contains($SessionAAInvalidRow.help)) { throw 'Session AA H0640 must agree in human/JSON, pin the arity mismatch with a null statement-expected type, and precede missing fails-when blame' }
  $SessionAAInvalidRun = Read-NativeChannelsWithExit 'run Session AA invalid replay call' $Hum @('run', $SessionAAInvalid, '--allow', 'clock.replay', '--replay-tick', '1')
  if ($SessionAAInvalidRun.ExitCode -ne 1 -or $SessionAAInvalidRun.Stdout -ne '' -or -not $SessionAAInvalidRun.Stderr.Contains('diagnostic=H0640') -or $SessionAAInvalidRun.Stderr.Contains('H0907') -or $SessionAAInvalidRun.Stderr.Contains('runtime trap')) { throw 'Session AA H0640 must block before replay adapter execution and missing fails-when blame' }

  $SessionAAImplicit = 'fixtures/full_type_check/session_aa_implicit_replay_fail.hum'
  $SessionAAImplicitType = Read-NativeOutputWithExit 'full type Session AA implicit replay failure' $Hum @('full-type-check', '--format', 'json', $SessionAAImplicit)
  if ($SessionAAImplicitType.ExitCode -ne 1) { throw 'Session AA implicit replay call must block full type' }
  Assert-Json 'full type Session AA implicit replay failure' $SessionAAImplicitType.Output
  $SessionAAImplicitParsed = $SessionAAImplicitType.Output | ConvertFrom-Json
  $SessionAAImplicitRows = @($SessionAAImplicitParsed.typed_items | ForEach-Object { $_.statements } | Where-Object { $_.diagnostic_code -eq 'H0901' })
  if ($SessionAAImplicitRows.Count -ne 1 -or $SessionAAImplicitRows[0].callee -ne 'clock_replay_tick' -or $SessionAAImplicitRows[0].callee_result_root -ne 'ReplayClockError') { throw 'Session AA implicit replay call must preserve the Session W H0901 doctrine' }
  $SessionAAImplicitRun = Read-NativeChannelsWithExit 'run Session AA implicit replay failure' $Hum @('run', $SessionAAImplicit, '--allow', 'clock.replay', '--replay-tick', '1')
  if ($SessionAAImplicitRun.ExitCode -ne 1 -or $SessionAAImplicitRun.Stdout -ne '' -or [regex]::Matches($SessionAAImplicitRun.Stderr, 'diagnostic=H0901').Count -ne 1 -or $SessionAAImplicitRun.Stderr.Contains('runtime trap')) { throw 'Session AA implicit replay call must fail before the replay adapter' }

  $SessionAAReserved = 'fixtures/app_entry/session_aa_reserved_replay_name_fail.hum'
  $SessionAAReservedHuman = Read-NativeOutputWithExit 'check Session AA reserved replay name' $Hum @('check', $SessionAAReserved)
  $SessionAAReservedJson = Read-NativeOutputWithExit 'check Session AA reserved replay name JSON' $Hum @('check', '--format', 'json', $SessionAAReserved)
  if ($SessionAAReservedHuman.ExitCode -ne 1 -or [regex]::Matches($SessionAAReservedHuman.Output, 'error\[H0627\]').Count -ne 1 -or $SessionAAReservedJson.ExitCode -ne 1) { throw 'Session AA reserved replay name must emit exactly one H0627' }
  Assert-Json 'check Session AA reserved replay name JSON' $SessionAAReservedJson.Output
  $SessionAAReservedParsed = $SessionAAReservedJson.Output | ConvertFrom-Json
  $SessionAAReservedDiagnostic = @($SessionAAReservedParsed.diagnostics | Where-Object { $_.code -eq 'H0627' })[0]
  if ($null -eq $SessionAAReservedDiagnostic -or -not $SessionAAReservedHuman.Output.Contains($SessionAAReservedDiagnostic.message) -or -not $SessionAAReservedHuman.Output.Contains($SessionAAReservedDiagnostic.help)) { throw 'Session AA H0627 human/JSON identity disagrees' }
  foreach ($Command in @('resolve', 'full-type-check', 'effect-check', 'ownership-check', 'resource-check', 'core-preview', 'core-lower', 'core-verify')) {
    $Surface = Read-NativeOutputWithExit "Session AA reserved replay name $Command" $Hum @($Command, '--format', 'json', $SessionAAReserved)
    if ($Surface.ExitCode -ne 1) { throw "Session AA reserved replay name must block $Command" }
    Assert-Json "Session AA reserved replay name $Command" $Surface.Output
  }
  $SessionAAReservedRun = Read-NativeChannelsWithExit 'run Session AA reserved replay name' $Hum @('run', $SessionAAReserved, '--allow', 'clock.replay', '--replay-tick', '1')
  if ($SessionAAReservedRun.ExitCode -ne 1 -or $SessionAAReservedRun.Stdout -ne '' -or [regex]::Matches($SessionAAReservedRun.Stderr, 'error\[H0627\]').Count -ne 1) { throw 'Session AA H0627 must prevent runtime callable substitution' }

  $SessionAARecursion = 'fixtures/app_entry/session_aa_replay_recursion_fail.hum'
  $SessionAARecursionHuman = Read-NativeOutputWithExit 'check Session AA replay recursion human' $Hum @('check', $SessionAARecursion)
  $SessionAARecursionJson = Read-NativeOutputWithExit 'check Session AA replay recursion JSON' $Hum @('check', '--format', 'json', $SessionAARecursion)
  if ($SessionAARecursionHuman.ExitCode -ne 1 -or [regex]::Matches($SessionAARecursionHuman.Output, 'error\[H0628\]').Count -ne 1 -or $SessionAARecursionJson.ExitCode -ne 1) { throw 'Session AA replay-reachable recursion must produce exactly one H0628' }
  Assert-Json 'check Session AA replay recursion JSON' $SessionAARecursionJson.Output
  $SessionAARecursionParsed = $SessionAARecursionJson.Output | ConvertFrom-Json
  $SessionAARecursionDiagnostic = @($SessionAARecursionParsed.diagnostics | Where-Object { $_.code -eq 'H0628' })[0]
  if ($null -eq $SessionAARecursionDiagnostic -or @($SessionAARecursionDiagnostic.related_spans).Count -lt 5) { throw 'Session AA H0628 must preserve the complete finite route-to-cycle blame' }
  $SessionAARecursionRun = Read-NativeChannelsWithExit 'run Session AA replay recursion' $Hum @('run', $SessionAARecursion, '--allow', 'clock.replay', '--replay-tick', '1')
  if ($SessionAARecursionRun.ExitCode -ne 1 -or $SessionAARecursionRun.Stdout -ne '' -or [regex]::Matches($SessionAARecursionRun.Stderr, 'error\[H0628\]').Count -ne 1 -or $SessionAARecursionRun.Stderr.Contains('runtime trap')) { throw 'Session AA H0628 must reject before replay or a generic runtime trap' }

  foreach ($Precedence in @(
    @{ Name = 'recursion plus missing source authority'; Path = 'fixtures/app_entry/session_aa_recursion_missing_source_precedence_fail.hum'; Code = 'H0625'; Status = 'rejected_missing_replay_source_authority_v0' },
    @{ Name = 'recursion plus missing caller authority'; Path = 'fixtures/app_entry/session_aa_recursion_missing_caller_precedence_fail.hum'; Code = 'H0618'; Status = 'rejected_missing_caller_capability_v0' }
  )) {
    $PrecedenceHuman = Read-NativeOutputWithExit "check Session AA $($Precedence.Name) human" $Hum @('check', $Precedence.Path)
    $PrecedenceJson = Read-NativeOutputWithExit "check Session AA $($Precedence.Name) JSON" $Hum @('check', '--format', 'json', $Precedence.Path)
    if ($PrecedenceHuman.ExitCode -ne 1 -or [regex]::Matches($PrecedenceHuman.Output, "error\[$($Precedence.Code)\]").Count -ne 1 -or $PrecedenceHuman.Output.Contains('H0628') -or $PrecedenceJson.ExitCode -ne 1) { throw "Session AA $($Precedence.Name) must have exactly one fundamental $($Precedence.Code) diagnostic" }
    Assert-Json "check Session AA $($Precedence.Name) JSON" $PrecedenceJson.Output
    $PrecedenceParsed = $PrecedenceJson.Output | ConvertFrom-Json
    $PrecedenceErrors = @($PrecedenceParsed.diagnostics | Where-Object { $_.severity -eq 'error' })
    if ($PrecedenceErrors.Count -ne 1 -or $PrecedenceErrors[0].code -ne $Precedence.Code) { throw "Session AA $($Precedence.Name) JSON ownership disagrees" }
    $PrecedenceEffect = Read-NativeOutputWithExit "effect Session AA $($Precedence.Name)" $Hum @('effect-check', '--format', 'json', $Precedence.Path)
    Assert-Json "effect Session AA $($Precedence.Name)" $PrecedenceEffect.Output
    $PrecedenceEffectParsed = $PrecedenceEffect.Output | ConvertFrom-Json
    $PrecedenceRejectedRows = @($PrecedenceEffectParsed.effect_items | ForEach-Object { $_.boundary_checks } | Where-Object { $null -ne $_.diagnostic_code })
    if ($PrecedenceRejectedRows.Count -ne 1 -or $PrecedenceRejectedRows[0].diagnostic_code -ne $Precedence.Code -or $PrecedenceRejectedRows[0].status -ne $Precedence.Status) { throw "Session AA $($Precedence.Name) effect ownership disagrees" }
    $PrecedenceRun = Read-NativeChannelsWithExit "run Session AA $($Precedence.Name)" $Hum @('run', $Precedence.Path, '--allow', 'clock.replay', '--replay-tick', '1')
    if ($PrecedenceRun.ExitCode -ne 1 -or $PrecedenceRun.Stdout -ne '' -or [regex]::Matches($PrecedenceRun.Stderr, "error\[$($Precedence.Code)\]").Count -ne 1 -or $PrecedenceRun.Stderr.Contains('H0628') -or $PrecedenceRun.Stderr.Contains('runtime trap')) { throw "Session AA $($Precedence.Name) runtime-preflight ownership disagrees" }
  }

  $SessionAAEffect = Read-NativeOutput 'effect Session AA replay policy' $Hum @('effect-check', '--format', 'json', $SessionAAPositive)
  Assert-Json 'effect Session AA replay policy' $SessionAAEffect
  $SessionAAEffectParsed = $SessionAAEffect | ConvertFrom-Json
  $SessionAARows = @($SessionAAEffectParsed.effect_items | ForEach-Object { $_.boundary_checks } | Where-Object { $_.status -eq 'accepted_declared_runner_replay_operation_v0' })
  if ($SessionAARows.Count -ne 2) { throw "Session AA expected two route-specific replay operation rows, got $($SessionAARows.Count)" }
  if (@($SessionAARows | Where-Object { $_.capability_id -ne 'clock.replay' -or $_.core_effect -ne 'time' -or $_.mapping_status -ne 'implemented_runner_replay_input_v0_no_os.clock' -or @($_.route_tasks).Count -ne 3 -or @($_.route_spans).Count -ne 2 }).Count -ne 0) { throw 'Session AA replay policy rows must preserve Core time, no-host-clock mapping, and complete routes' }
  if ($SessionAARows[0].id -eq $SessionAARows[1].id) { throw 'Session AA repeated replay calls must retain distinct stable route policy IDs' }

  $SessionAAEntry = Read-NativeChannelsWithExit 'run Session AA authority-bearing direct entry' $Hum @('run', $SessionAAPositive, '--entry', 'run_tool', '--allow', 'clock.replay', '--allow', 'stdout.write', '--replay-tick', '1', '--replay-tick', '7')
  if ($SessionAAEntry.ExitCode -ne 1 -or $SessionAAEntry.Stdout -ne '' -or [regex]::Matches($SessionAAEntry.Stderr, 'error\[H0620\]').Count -ne 1) { throw 'Session AA --entry must not bypass the structural app authority root' }

  $SessionAAInvalidTick = Read-NativeChannelsWithExit 'run Session AA invalid negative tick' $Hum @('run', $SessionAAPositive, '--replay-tick=-1')
  if ($SessionAAInvalidTick.ExitCode -ne 2 -or $SessionAAInvalidTick.Stdout -ne '' -or -not $SessionAAInvalidTick.Stderr.Contains('must not be negative')) { throw 'Session AA malformed replay input must remain a CLI usage error' }
  $SessionAATooManyArgs = @('run', $SessionAAPositive)
  foreach ($Index in 1..1025) { $SessionAATooManyArgs += '--replay-tick=1' }
  $SessionAATooMany = Read-NativeChannelsWithExit 'run Session AA replay input limit' $Hum $SessionAATooManyArgs
  if ($SessionAATooMany.ExitCode -ne 2 -or $SessionAATooMany.Stdout -ne '' -or -not $SessionAATooMany.Stderr.Contains('at most 1024')) { throw 'Session AA must reject more than 1024 replay ticks as CLI usage' }

  $SessionAAHelp = Read-NativeOutput 'Session AA help text' $Hum @('--help')
  $SessionAAUsage = '  hum run [--timings] [--format human|json] [--trust-locality files.read=<path>] [--allow stdout.write] [--deny stdout.write] [--allow clock.replay] [--deny clock.replay] [--allow files.read=<path>] [--deny files.read] [--replay-tick <UInt>]... <file> [--entry <task>] [--args ...]'
  if (-not $SessionAAHelp.Contains($SessionAAUsage)) { throw 'Session AA canonical Usage line must document exact output/replay consent and repeatable bounded runner input' }

  $SessionABPositive = 'examples/probes/opaque_native_path.hum'
  foreach ($Command in @('resolve', 'type-env', 'type-check', 'full-type-check', 'effect-check', 'ownership-check', 'resource-check', 'core-preview', 'core-lower', 'core-verify')) {
    $Surface = Read-NativeOutput "Session AB $Command positive" $Hum @($Command, '--format', 'json', $SessionABPositive)
    Assert-Json "Session AB $Command positive" $Surface
  }
  $SessionABGraph = Read-NativeOutput 'Session AB graph positive' $Hum @('graph', $SessionABPositive)
  Assert-Json 'Session AB graph positive' $SessionABGraph
  $SessionABTypeEnv = Read-NativeOutput 'Session AB reserved Path type' $Hum @('type-env', '--format', 'json', $SessionABPositive)
  if (-not $SessionABTypeEnv.Contains('"text": "Path"') -or -not $SessionABTypeEnv.Contains('"status": "reserved_type_v0"')) { throw 'Session AB Path must be a reserved opaque type root' }
  $SessionABProse = 'fixtures/full_type_check/session_af_path_trailing_prose_fail.hum'
  $SessionABProseHuman = Read-NativeOutputWithExit 'check Session AB comparison-shaped Path prose human' $Hum @('check', $SessionABProse)
  $SessionABProseJson = Read-NativeOutputWithExit 'check Session AB comparison-shaped Path prose JSON' $Hum @('check', '--format', 'json', $SessionABProse)
  if ($SessionABProseHuman.ExitCode -ne 1 -or [regex]::Matches($SessionABProseHuman.Output, 'error\[H0704\]').Count -ne 1 -or $SessionABProseHuman.Output.Contains('H0630') -or $SessionABProseJson.ExitCode -ne 1) { throw 'Session AB malformed executable predicate must be rejected by hum check with exactly one H0704 and no H0630' }
  Assert-Json 'check Session AB comparison-shaped Path prose JSON' $SessionABProseJson.Output
  $SessionABProseParsed = $SessionABProseJson.Output | ConvertFrom-Json
  $SessionABProseDiagnostics = @($SessionABProseParsed.diagnostics)
  $SessionABProseErrors = @($SessionABProseDiagnostics | Where-Object { $_.severity -eq 'error' })
  if ($SessionABProseDiagnostics.Count -ne 1 -or $SessionABProseErrors.Count -ne 1 -or $SessionABProseErrors[0].code -ne 'H0704' -or $SessionABProseErrors[0].span.line -ne 10 -or $SessionABProseErrors[0].span.column -ne 22) { throw 'Session AB malformed executable predicate must surface exactly one H0704 error at 10:22' }
  if ($SessionABProseJson.Output.Contains('H0630')) { throw 'Session AB malformed executable predicate must not involve H0630 Path restrictions' }
  if (-not ($SessionABProseParsed.stages -contains 'full_type_check')) { throw 'Session AB hum check JSON must report the complete static pipeline through full_type_check (Option B)' }
  if (-not $SessionABProseHuman.Output.Contains($SessionABProseErrors[0].message) -or -not $SessionABProseHuman.Output.Contains($SessionABProseErrors[0].help)) { throw 'Session AB malformed executable predicate human/JSON ownership disagrees' }
  foreach ($Command in @('resolve', 'type-env', 'type-check')) {
    $Surface = Read-NativeOutputWithExit "Session AB comparison-shaped prose $Command" $Hum @($Command, '--format', 'json', $SessionABProse)
    if ($Surface.ExitCode -ne 0 -or $Surface.Output.Contains('H0630')) { throw "Session AB comparison-shaped prose must remain unblocked in $Command" }
    Assert-Json "Session AB comparison-shaped prose $Command" $Surface.Output
  }
  foreach ($Command in @('core-preview', 'core-lower', 'core-verify')) {
    $Surface = Read-NativeOutputWithExit "Session AF comparison-shaped Path malformed Core $Command" $Hum @($Command, '--format', 'json', $SessionABProse)
    if ($Surface.ExitCode -ne 0 -or -not $Surface.Output.Contains('blocked_contract_predicate_v2') -or $Surface.Output.Contains('H0630')) { throw "Session AF comparison-shaped Path malformed contract must preserve a Core blocker in $Command" }
    Assert-Json "Session AF comparison-shaped Path malformed Core $Command" $Surface.Output
  }
  foreach ($Command in @('full-type-check', 'effect-check', 'ownership-check', 'resource-check')) {
    $Surface = Read-NativeOutputWithExit "Session AF comparison-shaped Path malformed $Command" $Hum @($Command, '--format', 'json', $SessionABProse)
    if ($Surface.ExitCode -ne 1 -or $Surface.Output.Contains('H0630')) { throw "Session AF comparison-shaped Path malformed contract must block $Command without H0630" }
    Assert-Json "Session AF comparison-shaped Path malformed $Command" $Surface.Output
  }
  $SessionABSeparator = [string][char]92
  $SessionABMissingPath = 'C' + ':' + $SessionABSeparator + 'hum-session-ab' + $SessionABSeparator + 'missing.bin'

  foreach ($Misuse in @(
    @{ Name = 'multiple Path parameters'; Path = 'fixtures/app_entry/session_ab_multiple_path_parameters_fail.hum'; Code = 'H0629' },
    @{ Name = 'Text literal Path construction'; Path = 'fixtures/full_type_check/session_ab_text_literal_path_fail.hum'; Code = 'H0630' },
    @{ Name = 'Path source storage'; Path = 'fixtures/full_type_check/session_ab_path_storage_fail.hum'; Code = 'H0630' },
    @{ Name = 'Path contract comparison'; Path = 'fixtures/full_type_check/session_ab_path_contract_comparison_fail.hum'; Code = 'H0630' },
    @{ Name = 'test Path construction'; Path = 'fixtures/full_type_check/session_ab_test_path_construction_fail.hum'; Code = 'H0630' }
  )) {
    $Human = Read-NativeOutputWithExit "check Session AB $($Misuse.Name) human" $Hum @('check', $Misuse.Path)
    $Json = Read-NativeOutputWithExit "check Session AB $($Misuse.Name) JSON" $Hum @('check', '--format', 'json', $Misuse.Path)
    if ($Human.ExitCode -ne 1 -or [regex]::Matches($Human.Output, "error\[$($Misuse.Code)\]").Count -ne 1 -or $Json.ExitCode -ne 1) { throw "Session AB $($Misuse.Name) must produce exactly one $($Misuse.Code)" }
    Assert-Json "check Session AB $($Misuse.Name) JSON" $Json.Output
    $Parsed = $Json.Output | ConvertFrom-Json
    $Errors = @($Parsed.diagnostics | Where-Object { $_.severity -eq 'error' })
    if ($Errors.Count -ne 1 -or $Errors[0].code -ne $Misuse.Code -or -not $Human.Output.Contains($Errors[0].message) -or -not $Human.Output.Contains($Errors[0].help)) { throw "Session AB $($Misuse.Name) human/JSON ownership disagrees" }
    if ($Misuse.Code -eq 'H0629') {
      $FirstPath = @($Errors[0].related_spans | Where-Object { $_.label -eq 'first Path parameter' })
      if ($FirstPath.Count -ne 1 -or $FirstPath[0].span.line -ne $Errors[0].span.line -or $FirstPath[0].span.column -eq $Errors[0].span.column) { throw 'Session AB H0629 must blame distinct first and conflicting Path parameter columns' }
    }
    foreach ($Command in @('resolve', 'type-env', 'type-check', 'full-type-check', 'effect-check', 'ownership-check', 'resource-check', 'core-preview', 'core-lower', 'core-verify')) {
      $Blocked = Read-NativeOutputWithExit "Session AB $($Misuse.Name) $Command" $Hum @($Command, '--format', 'json', $Misuse.Path)
      if ($Blocked.ExitCode -ne 1) { throw "Session AB $($Misuse.Name) must block $Command" }
      Assert-Json "Session AB $($Misuse.Name) $Command" $Blocked.Output
    }
    $BlockedRun = Read-NativeChannelsWithExit "run Session AB $($Misuse.Name)" $Hum @('run', $Misuse.Path, '--args', $SessionABMissingPath)
    if ($BlockedRun.ExitCode -ne 1 -or $BlockedRun.Stdout -ne '' -or [regex]::Matches($BlockedRun.Stderr, "error\[$($Misuse.Code)\]").Count -ne 1 -or $BlockedRun.Stderr.Contains('runtime trap')) { throw "Session AB $($Misuse.Name) runtime preflight ownership disagrees" }
  }

  if ($env:OS -eq 'Windows_NT') {
    $SessionABArgument = 'C' + ':' + $SessionABSeparator + 'hum-session-ab' + $SessionABSeparator + 'definitely-missing.bin'
    $SessionABGrantPath = 'C' + ':' + $SessionABSeparator + 'hum-session-ab' + $SessionABSeparator + 'grant-missing.bin'
    $SessionABGrantFlag = '--allow=files.read=' + $SessionABGrantPath
    $SessionABRun = Read-NativeChannelsWithExit 'run Session AB opaque Path positive' $Hum @('run', $SessionABPositive, '--allow', 'stdout.write', '--args', $SessionABArgument)
    if ($SessionABRun.ExitCode -ne 0 -or $SessionABRun.Stdout -ne 'path accepted' -or $SessionABRun.Stderr -ne '') { throw 'Session AB positive must emit only the fixed literal without probing or displaying Path' }

    $SessionABProseRun = Read-NativeChannelsWithExit 'run Session AB comparison-shaped Path prose' $Hum @('run', $SessionABProse, '--args', $SessionABArgument)
    if ($SessionABProseRun.ExitCode -ne 2 -or $SessionABProseRun.Stdout -ne '' -or -not $SessionABProseRun.Stderr.Contains('H0704') -or $SessionABProseRun.Stderr.Contains('H0630') -or $SessionABProseRun.Stderr.Contains('runtime trap')) { throw 'Session AF comparison-shaped Path malformed contract must block as H0704 with exit 2 without inspecting Path' }

    $SessionABGrant = Read-NativeChannelsWithExit 'run Session AB nonexistent exact grant and deny' $Hum @('run', $SessionABPositive, '--allow', 'stdout.write', $SessionABGrantFlag, $SessionABGrantFlag, '--deny', 'files.read', '--args', $SessionABArgument)
    if ($SessionABGrant.ExitCode -ne 0 -or $SessionABGrant.Stdout -ne 'path accepted' -or $SessionABGrant.Stderr -ne '') { throw 'Session AB nonexistent exact grant must parse idempotently and deny without authorizing a host operation' }

    $SessionABFirstPath = 'C' + ':' + $SessionABSeparator + 'one' + $SessionABSeparator + 'missing.bin'
    $SessionABSecondPath = 'D' + ':' + $SessionABSeparator + 'two' + $SessionABSeparator + 'missing.bin'
    $SessionABDistinctGrant = Read-NativeChannelsWithExit 'run Session AB distinct file grants' $Hum @('run', $SessionABPositive, ('--allow=files.read=' + $SessionABFirstPath), ('--allow=files.read=' + $SessionABSecondPath), '--args', $SessionABFirstPath)
    if ($SessionABDistinctGrant.ExitCode -ne 2 -or $SessionABDistinctGrant.Stdout -ne '' -or -not $SessionABDistinctGrant.Stderr.Contains('at most one distinct')) { throw 'Session AB must reject two distinct files.read payloads as CLI usage' }

    foreach ($Rejected in @(
      @{ Name = 'relative'; Value = ('relative' + $SessionABSeparator + 'file'); Reason = 'not_ordinary_drive_letter_rooted_v0' },
      @{ Name = 'drive relative'; Value = 'C:file'; Reason = 'not_ordinary_drive_letter_rooted_v0' },
      @{ Name = 'traversal'; Value = ('C' + ':' + $SessionABSeparator + 'one' + $SessionABSeparator + '..' + $SessionABSeparator + 'file'); Reason = 'dot_or_dot_dot_component_forbidden_v0' },
      @{ Name = 'empty component'; Value = ('C' + ':' + $SessionABSeparator + 'one' + $SessionABSeparator + $SessionABSeparator + 'file'); Reason = 'empty_path_component_forbidden_v0' },
      @{ Name = 'UNC'; Value = ($SessionABSeparator + $SessionABSeparator + 'server' + $SessionABSeparator + 'share' + $SessionABSeparator + 'file'); Reason = 'windows_namespace_prefix_forbidden_v0' },
      @{ Name = 'verbatim'; Value = ($SessionABSeparator + $SessionABSeparator + '?' + $SessionABSeparator + 'C' + ':' + $SessionABSeparator + 'file'); Reason = 'windows_namespace_prefix_forbidden_v0' },
      @{ Name = 'device'; Value = ($SessionABSeparator + $SessionABSeparator + '.' + $SessionABSeparator + 'C' + ':' + $SessionABSeparator + 'file'); Reason = 'windows_namespace_prefix_forbidden_v0' },
      @{ Name = 'ADS'; Value = ('C' + ':' + $SessionABSeparator + 'one' + $SessionABSeparator + 'file:stream'); Reason = 'alternate_data_stream_or_extra_colon_forbidden_v0' },
      @{ Name = 'trailing dot'; Value = ('C' + ':' + $SessionABSeparator + 'one' + $SessionABSeparator + 'name.'); Reason = 'component_trailing_dot_or_space_forbidden_v0' },
      @{ Name = 'DOS device'; Value = ('C' + ':' + $SessionABSeparator + 'one' + $SessionABSeparator + 'CON.txt'); Reason = 'win32_dos_device_alias_forbidden_v0' }
    )) {
      $RejectedRun = Read-NativeChannelsWithExit "run Session AB rejected $($Rejected.Name) Path" $Hum @('run', $SessionABPositive, '--args', $Rejected.Value)
      if ($RejectedRun.ExitCode -ne 2 -or $RejectedRun.Stdout -ne '' -or -not $RejectedRun.Stderr.Contains($Rejected.Reason) -or -not $RejectedRun.Stderr.Contains('no host access was attempted')) { throw "Session AB rejected $($Rejected.Name) Path must fail before host access" }
    }

    $SessionABMultipleArgs = Read-NativeChannelsWithExit 'run Session AB multiple Path arguments' $Hum @('run', $SessionABPositive, '--args', $SessionABFirstPath, $SessionABSecondPath)
    if ($SessionABMultipleArgs.ExitCode -ne 2 -or $SessionABMultipleArgs.Stdout -ne '' -or -not $SessionABMultipleArgs.Stderr.Contains('expects 1 argument(s), got 2')) { throw 'Session AB must reject more than one runtime Path argument' }

    $SessionABDirect = Read-NativeChannelsWithExit 'run Session AB direct entry Path' $Hum @('run', 'fixtures/app_entry/session_ab_direct_entry_path_fail.hum', '--entry', 'run_tool', '--args', $SessionABMissingPath)
    if ($SessionABDirect.ExitCode -ne 2 -or $SessionABDirect.Stdout -ne '' -or -not $SessionABDirect.Stderr.Contains('constructed only by structural app entry')) { throw 'Session AB direct entry must not construct opaque Path' }
  }

  if (-not $SessionAAHelp.Contains('--allow files.read=<path>') -or -not $SessionAAHelp.Contains('--deny files.read')) { throw 'Session AB help must document the one exact native file grant and deny' }

  $SessionADPositive = 'examples/probes/exact_file_read.hum'
  foreach ($Command in @('resolve', 'type-env', 'type-check', 'full-type-check', 'effect-check', 'ownership-check', 'resource-check', 'core-preview', 'core-lower', 'core-verify')) {
    $Surface = Read-NativeOutput "Session AD $Command positive" $Hum @($Command, '--format', 'json', $SessionADPositive)
    Assert-Json "Session AD $Command positive" $Surface
  }
  $SessionADGraph = Read-NativeOutput 'Session AD graph positive' $Hum @('graph', $SessionADPositive)
  Assert-Json 'Session AD graph positive' $SessionADGraph

  $SessionADEffect = Read-NativeOutput 'Session AD file policy effect row' $Hum @('effect-check', '--format', 'json', $SessionADPositive)
  Assert-Json 'Session AD file policy effect row' $SessionADEffect
  $SessionADEffectParsed = $SessionADEffect | ConvertFrom-Json
  $SessionADFileRows = @($SessionADEffectParsed.effect_items | ForEach-Object { $_.boundary_checks } | Where-Object { $_.status -eq 'accepted_declared_exact_file_read_operation_v0' })
  if ($SessionADFileRows.Count -ne 1 -or $SessionADFileRows[0].capability_id -ne 'files.read' -or $SessionADFileRows[0].core_effect -ne 'file' -or $SessionADFileRows[0].mapping_status -ne 'implemented_hardened_exact_file_read_v0_reserved_os.filesystem' -or @($SessionADFileRows[0].route_tasks).Count -ne 2 -or @($SessionADFileRows[0].route_spans).Count -ne 1) { throw 'Session AD file row must preserve Core file, exact mapping status, and complete route identity' }

  foreach ($Misuse in @(
    @{ Name = 'missing file source'; Path = 'fixtures/app_entry/session_ad_missing_file_source_fail.hum'; Surface = 'check'; Code = 'H0631' },
    @{ Name = 'wrong file argument type'; Path = 'fixtures/full_type_check/session_ad_file_read_wrong_type_fail.hum'; Surface = 'full-type-check'; Code = 'H0641' },
    @{ Name = 'unknown file argument type'; Path = 'fixtures/full_type_check/session_ad_file_read_unknown_type_fail.hum'; Surface = 'full-type-check'; Code = 'H0641' },
    @{ Name = 'negative uint literal (module)'; Path = 'fixtures/full_type_check/uint_negative_literal_module_fail.hum'; Surface = 'full-type-check'; Code = 'H0642' },
    @{ Name = 'negative uint literal (app)'; Path = 'fixtures/full_type_check/uint_negative_literal_app_fail.hum'; Surface = 'full-type-check'; Code = 'H0642' },
    @{ Name = 'negative uint literal set target (module)'; Path = 'fixtures/full_type_check/uint_negative_literal_set_module_fail.hum'; Surface = 'full-type-check'; Code = 'H0642' },
    @{ Name = 'negative uint literal set target (app)'; Path = 'fixtures/full_type_check/uint_negative_literal_set_app_fail.hum'; Surface = 'full-type-check'; Code = 'H0642' },
    @{ Name = 'reserved file builtin'; Path = 'fixtures/app_entry/session_ad_reserved_file_read_name_fail.hum'; Surface = 'check'; Code = 'H0633' }
  )) {
    $Human = Read-NativeOutputWithExit "Session AD $($Misuse.Name) human" $Hum @($Misuse.Surface, $Misuse.Path)
    $Json = Read-NativeOutputWithExit "Session AD $($Misuse.Name) JSON" $Hum @($Misuse.Surface, '--format', 'json', $Misuse.Path)
    if ($Human.ExitCode -ne 1 -or -not $Human.Output.Contains($Misuse.Code) -or $Json.ExitCode -ne 1 -or -not $Json.Output.Contains(('"diagnostic_code": "' + $Misuse.Code + '"')) -and -not $Json.Output.Contains(('"code": "' + $Misuse.Code + '"'))) { throw "Session AD $($Misuse.Name) must agree on $($Misuse.Code) in human and JSON" }
    Assert-Json "Session AD $($Misuse.Name) JSON" $Json.Output
  }

  $SessionADImplicit = Read-NativeOutputWithExit 'Session AD implicit file failure JSON' $Hum @('full-type-check', '--format', 'json', 'fixtures/full_type_check/session_ad_implicit_file_read_fail.hum')
  if ($SessionADImplicit.ExitCode -ne 1 -or -not $SessionADImplicit.Output.Contains('"diagnostic_code": "H0901"') -or -not $SessionADImplicit.Output.Contains('"callee": "files_read_text"') -or $SessionADImplicit.Output.Contains('H0630')) { throw 'Session AD implicit file call must preserve H0901 without Path-boundary masking' }
  Assert-Json 'Session AD implicit file failure JSON' $SessionADImplicit.Output

  # WO30 Item 2 (Claude review): files_read_text keeps the retired H0632
  # fail-closed strictness — an unknown-typed argument is exactly one H0641
  # with actual=unknown, not a silent pass.
  $SessionADUnknown = Read-NativeOutputWithExit 'Session AD unknown file argument JSON' $Hum @('full-type-check', '--format', 'json', 'fixtures/full_type_check/session_ad_file_read_unknown_type_fail.hum')
  $SessionADUnknownParsed = $SessionADUnknown.Output | ConvertFrom-Json
  $SessionADUnknownRows = @($SessionADUnknownParsed.typed_items | ForEach-Object { $_.statements } | Where-Object { $_.diagnostic_code -eq 'H0641' })
  if ($SessionADUnknown.ExitCode -ne 1 -or $SessionADUnknownRows.Count -ne 1 -or $SessionADUnknownRows[0].expected_type -ne 'Path' -or $SessionADUnknownRows[0].actual_type -ne 'unknown' -or $SessionADUnknownRows[0].reason -ne 'call_argument_type_mismatch_v0') { throw 'Session AD unknown file argument must produce exactly one H0641 with expected=Path and actual=unknown' }
  Assert-Json 'Session AD unknown file argument JSON' $SessionADUnknown.Output

  # WO30 Item 3: a negative integer literal in a UInt position is exactly
  # H0642 (module scope and app scope), never H0641.
  foreach ($H0642 in @(
    @{ Name = 'module'; Path = 'fixtures/full_type_check/uint_negative_literal_module_fail.hum'; Expected = 3 },
    @{ Name = 'app'; Path = 'fixtures/full_type_check/uint_negative_literal_app_fail.hum'; Expected = 2 },
    @{ Name = 'set-target module'; Path = 'fixtures/full_type_check/uint_negative_literal_set_module_fail.hum'; Expected = 4 },
    @{ Name = 'set-target app'; Path = 'fixtures/full_type_check/uint_negative_literal_set_app_fail.hum'; Expected = 2 }
  )) {
    $H0642Json = Read-NativeOutputWithExit "Session H0642 $($H0642.Name) JSON" $Hum @('full-type-check', '--format', 'json', $H0642.Path)
    $H0642Parsed = $H0642Json.Output | ConvertFrom-Json
    $H0642Rows = @($H0642Parsed.typed_items | ForEach-Object { $_.statements } | Where-Object { $_.diagnostic_code -eq 'H0642' })
    $H0642H0641 = @($H0642Parsed.typed_items | ForEach-Object { $_.statements } | Where-Object { $_.diagnostic_code -eq 'H0641' })
    $H0642BadReason = @($H0642Rows | Where-Object { $_.reason -ne 'negative_integer_literal_in_uint_position_v0' })
    if ($H0642Json.ExitCode -ne 1 -or $H0642Rows.Count -ne $H0642.Expected -or $H0642H0641.Count -ne 0 -or $H0642BadReason.Count -ne 0) { throw "Session H0642 $($H0642.Name) must produce exactly $($H0642.Expected) H0642 diagnostics with reason negative_integer_literal_in_uint_position_v0 and zero H0641" }
    Assert-Json "Session H0642 $($H0642.Name) JSON" $H0642Json.Output
  }

  # WO30 set-target follow-up (BDFL-authorized 2026-09-27): the set-target
  # H0642 must never duplicate as H0643 and must carry the set-target help
  # text (not the binding help text).
  foreach ($H0642Set in @(
    @{ Name = 'set-target module'; Path = 'fixtures/full_type_check/uint_negative_literal_set_module_fail.hum'; Expected = 4 },
    @{ Name = 'set-target app'; Path = 'fixtures/full_type_check/uint_negative_literal_set_app_fail.hum'; Expected = 2 }
  )) {
    $H0642SetJson = Read-NativeOutputWithExit "Session H0642 $($H0642Set.Name) no-H0643 JSON" $Hum @('full-type-check', '--format', 'json', $H0642Set.Path)
    $H0642SetParsed = $H0642SetJson.Output | ConvertFrom-Json
    $H0642SetH0643 = @($H0642SetParsed.typed_items | ForEach-Object { $_.statements } | Where-Object { $_.diagnostic_code -eq 'H0643' })
    $H0642SetRows = @($H0642SetParsed.typed_items | ForEach-Object { $_.statements } | Where-Object { $_.diagnostic_code -eq 'H0642' })
    $H0642SetBadHelp = @($H0642SetRows | Where-Object { $_.help -notlike '*``UInt`` place*' })
    if ($H0642SetH0643.Count -ne 0 -or $H0642SetRows.Count -ne $H0642Set.Expected -or $H0642SetBadHelp.Count -ne 0) { throw "Session H0642 $($H0642Set.Name) must produce zero H0643 and set-target help text on all $($H0642Set.Expected) H0642 diagnostics" }
    Assert-Json "Session H0642 $($H0642Set.Name) no-H0643 JSON" $H0642SetJson.Output
  }

  if ($env:OS -eq 'Windows_NT') {
    $SessionADPath = (Resolve-Path 'fixtures/file_read/session_ad_utf8.txt').Path
    $SessionADGrant = '--allow=files.read=' + $SessionADPath
    foreach ($Denied in @(
      @{ Name = 'default deny'; Args = @('run', $SessionADPositive, '--allow', 'stdout.write', '--args', $SessionADPath) },
      @{ Name = 'exact deny'; Args = @('run', $SessionADPositive, '--allow', 'stdout.write', $SessionADGrant, '--deny', 'files.read', '--args', $SessionADPath) }
    )) {
      $Run = Read-NativeChannelsWithExit "Session AD $($Denied.Name)" $Hum $Denied.Args
      if ($Run.ExitCode -ne 1 -or $Run.Stdout -ne '' -or -not $Run.Stderr.Contains('failure: FileAppError.file') -or -not $Run.Stderr.Contains('caused by: FileReadError.denied') -or -not $Run.Stderr.Contains('while calling `files_read_text`') -or $Run.Stderr.Contains('runtime trap')) { throw "Session AD $($Denied.Name) must be causal typed denial before candidate access" }
    }

    $SessionADOtherPath = [System.IO.Path]::Combine([System.IO.Path]::GetDirectoryName($SessionADPath), 'different.txt')
    $SessionADOutside = Read-NativeChannelsWithExit 'Session AD outside exact grant' $Hum @('run', $SessionADPositive, '--allow', 'stdout.write', ('--allow=files.read=' + $SessionADOtherPath), '--args', $SessionADPath)
    if ($SessionADOutside.ExitCode -ne 1 -or $SessionADOutside.Stdout -ne '' -or -not $SessionADOutside.Stderr.Contains('caused by: FileReadError.outside_grant') -or $SessionADOutside.Stderr.Contains('runtime trap')) { throw 'Session AD a different exact native grant must fail outside authority before candidate access' }

    $SessionADHosted = Read-NativeChannelsWithExit 'Session AD hosted exact file' $Hum @('run', $SessionADPositive, '--allow', 'stdout.write', $SessionADGrant, '--args', $SessionADPath)
    if ($SessionADHosted.ExitCode -eq 0) {
      if (-not $SessionADHosted.Stdout.Contains('Hum reads exact UTF-8: lambda=') -or $SessionADHosted.Stderr -ne '') { throw 'Session AD fixed-local hosted success must emit only the checked fixture bytes' }
    } elseif ($SessionADHosted.ExitCode -ne 1 -or $SessionADHosted.Stdout -ne '' -or -not $SessionADHosted.Stderr.Contains('caused by: FileReadError.unavailable') -or $SessionADHosted.Stderr.Contains('runtime trap')) {
      throw 'Session AD hosted drive may only succeed under fixed_local_v0 or fail closed as typed unavailable'
    }
  }

  $SessionAEPositive = 'examples/probes/integrated_local_app.hum'
  foreach ($Command in @('resolve', 'type-env', 'type-check', 'full-type-check', 'effect-check', 'ownership-check', 'resource-check', 'core-preview', 'core-lower', 'core-verify')) {
    $Surface = Read-NativeOutput "Session AE $Command integrated app" $Hum @($Command, '--format', 'json', $SessionAEPositive)
    Assert-Json "Session AE $Command integrated app" $Surface
  }
  $SessionAEGraph = Read-NativeOutput 'Session AE graph integrated app' $Hum @('graph', $SessionAEPositive)
  Assert-Json 'Session AE graph integrated app' $SessionAEGraph

  $SessionAEEffect = Read-NativeOutput 'Session AE composed capability rows' $Hum @('effect-check', '--format', 'json', $SessionAEPositive)
  Assert-Json 'Session AE composed capability rows' $SessionAEEffect
  $SessionAEEffectParsed = $SessionAEEffect | ConvertFrom-Json
  $SessionAEOperations = @($SessionAEEffectParsed.effect_items | ForEach-Object { $_.boundary_checks } | Where-Object { $_.check -in @('source_capability_output_operation', 'source_capability_replay_operation', 'source_capability_file_operation') })
  foreach ($Capability in @('files.read', 'clock.replay')) {
    $Rows = @($SessionAEOperations | Where-Object { $_.capability_id -eq $Capability })
    if ($Rows.Count -ne 1 -or @($Rows[0].route_tasks).Count -ne 2 -or $Rows[0].route_tasks[0] -ne 'integrated_local_app' -or $Rows[0].route_tasks[1] -ne 'run_tool') { throw "Session AE $Capability must preserve one complete integrated source-policy route" }
  }
  $SessionAEOutputRows = @($SessionAEOperations | Where-Object { $_.capability_id -eq 'stdout.write' })
  if ($SessionAEOutputRows.Count -ne 3 -or @($SessionAEOutputRows | Select-Object -ExpandProperty id -Unique).Count -ne 3) { throw 'Session AE must preserve three distinct bounded-output call occurrences' }

  $SessionVProgram8 = Read-NativeOutputWithExit 'Session AE Program 8 pinned overlap honesty lock' $Hum @('ownership-check', '--format', 'json', 'fixtures/ownership_check/session_v_program8_overlap_write_fail.hum')
  if ($SessionVProgram8.ExitCode -ne 1 -or -not $SessionVProgram8.Output.Contains('"diagnostic_code": "H0808"')) { throw 'Session AE may count Program 8 only while the exact Session V H0808 misuse remains green' }
  Assert-Json 'Session AE Program 8 pinned overlap honesty lock' $SessionVProgram8.Output

  $CheckJson = Read-NativeOutput 'check JSON' $Hum @('check', '--format', 'json', 'examples/reference_surface.hum')
  Assert-Json 'check JSON' $CheckJson
  if (-not $CheckJson.Contains('"schema": "hum.check.v0"')) { throw 'check JSON is missing hum.check.v0 schema' }

  $EvidenceJson = Read-NativeOutput 'evidence report JSON' $Hum @('evidence', '--format', 'json', 'examples/reference_surface.hum')
  Assert-Json 'evidence report JSON' $EvidenceJson
  if (-not $EvidenceJson.Contains('"schema": "hum.evidence.v0"')) { throw 'evidence report JSON is missing hum.evidence.v0 schema' }
  if (-not $EvidenceJson.Contains('"linked_evidence"')) { throw 'evidence report JSON is missing linked_evidence' }
  if (-not $EvidenceJson.Contains('"verification_status": "linked"')) { throw 'evidence report JSON is missing linked evidence status' }

  $MathObligationsJson = Read-NativeOutput 'math obligations JSON' $Hum @('math-obligations', '--format', 'json', 'examples/control_flow.hum')
  Assert-Json 'math obligations JSON' $MathObligationsJson
  if (-not $MathObligationsJson.Contains('"schema": "hum.math_obligations.v0"')) { throw 'math obligations JSON is missing hum.math_obligations.v0 schema' }
  if (-not $MathObligationsJson.Contains('"schema_version": "hum.math_obligation.v0"')) { throw 'math obligations JSON is missing hum.math_obligation.v0 entries' }
  if (-not $MathObligationsJson.Contains('"obligation_kind": "allocation_freedom"')) { throw 'math obligations JSON is missing allocation_freedom obligation' }
  if (-not $MathObligationsJson.Contains('"confidence_requested": "evidence_only"')) { throw 'math obligations JSON must keep V0 exports evidence_only' }

  $ResourceReportJson = Read-NativeOutput 'resource report JSON' $Hum @('resource-report', '--format', 'json', 'examples/control_flow.hum')
  Assert-Json 'resource report JSON' $ResourceReportJson
  if (-not $ResourceReportJson.Contains('"schema": "hum.resource_report.v0"')) { throw 'resource report JSON is missing hum.resource_report.v0 schema' }
  if (-not $ResourceReportJson.Contains('"claim_kind": "time_complexity"')) { throw 'resource report JSON is missing time_complexity claims' }
  if (-not $ResourceReportJson.Contains('"verification_status": "declared"')) { throw 'resource report JSON must keep V0 claims declared' }
  if (-not $ResourceReportJson.Contains('"proof_status": "not_proven"')) { throw 'resource report JSON must not pretend proofs exist' }
  if (-not $ResourceReportJson.Contains('"benchmark_status": "not_measured"')) { throw 'resource report JSON must not pretend benchmarks exist' }

  $CorePreviewJson = Read-NativeOutput 'Core preview JSON' $Hum @('core-preview', '--format', 'json', 'examples/reference_surface.hum')
  Assert-Json 'Core preview JSON' $CorePreviewJson
  if (-not $CorePreviewJson.Contains('"schema": "hum.core_preview.v0"')) { throw 'Core preview JSON is missing hum.core_preview.v0 schema' }
  if (-not $CorePreviewJson.Contains('"core_contract_schema": "hum.core_contract.v0"')) { throw 'Core preview JSON is missing Core Hum contract schema' }
  if (-not $CorePreviewJson.Contains('"type_check_schema": "hum.type_check.v0"')) { throw 'Core preview JSON is missing type check schema provenance' }
  if (-not $CorePreviewJson.Contains('"execution_ready": 0')) { throw 'Core preview JSON must not claim execution readiness' }
  if (-not $CorePreviewJson.Contains('"core_operation": "return"')) { throw 'Core preview JSON is missing return operation preview' }
  if (-not $CorePreviewJson.Contains('"core_operation": "store_write_deferred"')) { throw 'Core preview JSON is missing deferred store write blocker' }
  if (-not $CorePreviewJson.Contains('"expression_previews"')) { throw 'Core preview JSON is missing expression preview counts' }
  if (-not $CorePreviewJson.Contains('"name_status": "name_preview_v0"')) { throw 'Core preview JSON is missing name preview status' }
  if (-not $CorePreviewJson.Contains('"name_preview"')) { throw 'Core preview JSON is missing name_preview facts' }
  if (-not $CorePreviewJson.Contains('"scope_model": "lexical_block_scope_preview_v0"')) { throw 'Core preview JSON is missing lexical block scope model' }
  if (-not $CorePreviewJson.Contains('"checked_resolver_status": "not_run_v0"')) { throw 'Core preview JSON must keep checked resolver status separate from preview facts' }
  if (-not $CorePreviewJson.Contains('"resolver_diagnostic_status": "preview_facts_only_v0"')) { throw 'Core preview JSON must mark name facts as non-diagnostic preview facts' }
  if (-not $CorePreviewJson.Contains('"resolver_diagnostic_count": 0')) { throw 'Core preview JSON must not emit checked resolver diagnostics yet' }
  if (-not $CorePreviewJson.Contains('"scope_count"')) { throw 'Core preview JSON is missing name scope counts' }
  if (-not $CorePreviewJson.Contains('"scopes"')) { throw 'Core preview JSON is missing name scope list' }
  if (-not $CorePreviewJson.Contains('"scope_kind": "root"')) { throw 'Core preview JSON is missing root name scope' }
  if (-not $CorePreviewJson.Contains('"scope_kind": "if_statement"')) { throw 'Core preview JSON is missing if statement name scope' }
  if (-not $CorePreviewJson.Contains('"parent_scope_id"')) { throw 'Core preview JSON is missing parent scope links' }
  if (-not $CorePreviewJson.Contains('"definition_kind": "parameter"')) { throw 'Core preview JSON is missing parameter definition preview' }
  if (-not $CorePreviewJson.Contains('"definition_kind": "let_binding"')) { throw 'Core preview JSON is missing let binding definition preview' }
  if (-not $CorePreviewJson.Contains('"reference_kind": "name_ref"')) { throw 'Core preview JSON is missing name reference preview' }
  if (-not $CorePreviewJson.Contains('"resolution_status": "resolved_preview_v0"')) { throw 'Core preview JSON is missing resolved name reference preview' }
  if (-not $CorePreviewJson.Contains('"resolution_status": "external_reference_preview_v0"')) { throw 'Core preview JSON is missing external name reference preview' }
  if (-not $CorePreviewJson.Contains('"unresolved_name_references": 0')) { throw 'Core preview JSON should report zero unresolved name references for reference fixture' }
  if (-not $CorePreviewJson.Contains('global_or_type_name_resolution_not_implemented')) { throw 'Core preview JSON is missing external name resolution honesty reason' }
  if (-not $CorePreviewJson.Contains('"block_status": "block_preview_v0"')) { throw 'Core preview JSON is missing block preview status' }
  if (-not $CorePreviewJson.Contains('"block_preview"')) { throw 'Core preview JSON is missing block_preview tree' }
  if (-not $CorePreviewJson.Contains('"block_count"')) { throw 'Core preview JSON is missing block_count' }
  if (-not $CorePreviewJson.Contains('"max_block_depth"')) { throw 'Core preview JSON is missing max_block_depth summary' }
  if (-not $CorePreviewJson.Contains('"unmatched_block_closes": 0')) { throw 'Core preview JSON should report zero unmatched block closes for reference fixture' }
  if (-not $CorePreviewJson.Contains('"unclosed_blocks": 0')) { throw 'Core preview JSON should report zero unclosed blocks for reference fixture' }
  if (-not $CorePreviewJson.Contains('"node_kind": "block"')) { throw 'Core preview JSON is missing block nodes' }
  if (-not $CorePreviewJson.Contains('"node_kind": "statement_ref"')) { throw 'Core preview JSON is missing statement refs in block tree' }
  if (-not $CorePreviewJson.Contains('"block_kind": "record_construction"')) { throw 'Core preview JSON is missing record construction block preview' }
  if (-not $CorePreviewJson.Contains('"header_statement_index"')) { throw 'Core preview JSON is missing block header statement index' }
  if (-not $CorePreviewJson.Contains('"closing_statement_index"')) { throw 'Core preview JSON is missing block closing statement index' }
  if (-not $CorePreviewJson.Contains('"expression_preview"')) { throw 'Core preview JSON is missing statement expression previews' }
  if (-not $CorePreviewJson.Contains('"expression_ast_nodes"')) { throw 'Core preview JSON is missing expression AST node counts' }
  if (-not $CorePreviewJson.Contains('"atoms"')) { throw 'Core preview JSON is missing expression atoms' }
  if (-not $CorePreviewJson.Contains('"operators"')) { throw 'Core preview JSON is missing expression operators' }
  if (-not $CorePreviewJson.Contains('"ast"')) { throw 'Core preview JSON is missing expression AST previews' }
  if (-not $CorePreviewJson.Contains('"node_count"')) { throw 'Core preview JSON is missing expression AST node_count' }
  if (-not $CorePreviewJson.Contains('"form": "binary_operation_candidate"')) { throw 'Core preview JSON is missing binary operation AST form' }
  if (-not $CorePreviewJson.Contains('"typed_expression_previews"')) { throw 'Core preview JSON is missing typed expression preview counts' }
  if (-not $CorePreviewJson.Contains('"type_status": "not_type_checked_v0"')) { throw 'Core preview JSON must keep unchecked expression AST type slots where no checked return fact exists' }
  if (-not $CorePreviewJson.Contains('"type_status": "checked_trivial_return_type_v0"')) { throw 'Core preview JSON is missing checked return expression type status' }
  if (-not $CorePreviewJson.Contains('"type_text": "WorkItem"')) { throw 'Core preview JSON is missing checked return expression type text' }
  if (-not $CorePreviewJson.Contains('"type_source": "record_literal_constructor_v0"')) { throw 'Core preview JSON is missing checked return expression type source' }
  if (-not $CorePreviewJson.Contains('"effect_status": "not_effect_checked_v0"')) { throw 'Core preview JSON must keep expression AST effect status unchecked' }
  if (-not $CorePreviewJson.Contains('"status": "compound_preview_v0"')) { throw 'Core preview JSON is missing compound expression preview status' }
  if (-not $CorePreviewJson.Contains('"kind": "path_or_field_read"')) { throw 'Core preview JSON is missing path or field read expression kind' }
  if (-not $CorePreviewJson.Contains('surface_save_requires_store_lowering')) { throw 'Core preview JSON is missing store save lowering blocker' }
  if (-not $CorePreviewJson.Contains('no executable semantics')) { throw 'Core preview JSON must keep V0 non-execution claim' }
  if (-not $CorePreviewJson.Contains('no independent type checking')) { throw 'Core preview JSON must keep type-check provenance honesty claim' }
  if (-not $CorePreviewJson.Contains('no broad expression type checking')) { throw 'Core preview JSON must keep broad expression type-checking non-goal' }
  if (-not $CorePreviewJson.Contains('no module or global name resolution')) { throw 'Core preview JSON must keep V0 name-resolution non-goal' }
  if (-not $CorePreviewJson.Contains('no checked name resolution')) { throw 'Core preview JSON must keep V0 checked name-resolution non-goal' }

  $CoreLowerJson = Read-NativeOutput 'Core lower JSON' $Hum @('core-lower', '--format', 'json', 'examples/reference_surface.hum')
  Assert-Json 'Core lower JSON' $CoreLowerJson
  if (-not $CoreLowerJson.Contains('"schema": "hum.core_lower.v0"')) { throw 'Core lower JSON is missing hum.core_lower.v0 schema' }
  if (-not $CoreLowerJson.Contains('"core_contract_schema": "hum.core_contract.v0"')) { throw 'Core lower JSON is missing Core Hum contract schema' }
  if (-not $CoreLowerJson.Contains('"core_preview_schema": "hum.core_preview.v0"')) { throw 'Core lower JSON is missing Core preview schema provenance' }
  if (-not $CoreLowerJson.Contains('"resolve_schema": "hum.resolve.v0"')) { throw 'Core lower JSON is missing resolver schema provenance' }
  if (-not $CoreLowerJson.Contains('"type_check_schema": "hum.type_check.v0"')) { throw 'Core lower JSON is missing type check schema provenance' }
  if (-not $CoreLowerJson.Contains('"lowering_status": "unverified_core_artifact_v0"')) { throw 'Core lower JSON is missing unverified artifact status' }
  if (-not $CoreLowerJson.Contains('"verification_status": "unverified_v0"')) { throw 'Core lower JSON must mark artifacts unverified' }
  if (-not $CoreLowerJson.Contains('"execution_ready": 0')) { throw 'Core lower JSON must not claim execution readiness' }
  if (-not $CoreLowerJson.Contains('"ir_ready": 0')) { throw 'Core lower JSON must not claim IR readiness' }
  if (-not $CoreLowerJson.Contains('"core_operation": "return"')) { throw 'Core lower JSON is missing return operation' }
  if (-not $CoreLowerJson.Contains('surface_save_requires_store_lowering')) { throw 'Core lower JSON is missing store save lowering blocker' }
  if (-not $CoreLowerJson.Contains('no executable semantics')) { throw 'Core lower JSON must keep V0 non-execution claim' }
  if (-not $CoreLowerJson.Contains('no Hum IR emission')) { throw 'Core lower JSON must keep V0 non-IR-emission claim' }

  $CoreVerifyJson = Read-NativeOutput 'Core verify JSON' $Hum @('core-verify', '--format', 'json', 'examples/reference_surface.hum')
  Assert-Json 'Core verify JSON' $CoreVerifyJson
  if (-not $CoreVerifyJson.Contains('"schema": "hum.core_verify.v0"')) { throw 'Core verify JSON is missing hum.core_verify.v0 schema' }
  if (-not $CoreVerifyJson.Contains('"core_lower_schema": "hum.core_lower.v0"')) { throw 'Core verify JSON is missing core lower schema link' }
  if (-not $CoreVerifyJson.Contains('"verification_status": "verified_non_executing_core_artifact_v0"')) { throw 'Core verify JSON is missing verified non-executing status' }
  if (-not $CoreVerifyJson.Contains('"mode": "non_executing_artifact_invariant_check_v0"')) { throw 'Core verify JSON is missing invariant-check mode' }
  if (-not $CoreVerifyJson.Contains('"rule": "source_span_sane"')) { throw 'Core verify JSON is missing source span checks' }
  if (-not $CoreVerifyJson.Contains('"rule": "operation_family_status_consistent"')) { throw 'Core verify JSON is missing operation consistency checks' }
  if (-not $CoreVerifyJson.Contains('"failed_checks": 0')) { throw 'Core verify JSON should pass for reference fixture' }
  if (-not $CoreVerifyJson.Contains('"execution_ready": 0')) { throw 'Core verify JSON must not claim execution readiness' }
  if (-not $CoreVerifyJson.Contains('"ir_ready": 0')) { throw 'Core verify JSON must not claim IR readiness' }
  if (-not $CoreVerifyJson.Contains('no memory-safety proof')) { throw 'Core verify JSON must keep memory-safety non-claim' }

  $ResolveJson = Read-NativeOutput 'resolve JSON' $Hum @('resolve', '--format', 'json', 'examples/reference_surface.hum')
  Assert-Json 'resolve JSON' $ResolveJson
  if (-not $ResolveJson.Contains('"schema": "hum.resolve.v0"')) { throw 'resolve JSON is missing hum.resolve.v0 schema' }
  if (-not $ResolveJson.Contains('"mode": "source_analysis_only_no_type_or_borrow_check"')) { throw 'resolve JSON is missing source-analysis mode' }
  if (-not $ResolveJson.Contains('"status": "checked_resolver_v0"')) { throw 'resolve JSON should pass for reference fixture' }
  if (-not $ResolveJson.Contains('"resolver_errors": 0')) { throw 'resolve JSON should have zero resolver errors for reference fixture' }
  if (-not $ResolveJson.Contains('"scopes"')) { throw 'resolve JSON is missing scopes' }
  if (-not $ResolveJson.Contains('"definitions"')) { throw 'resolve JSON is missing definitions' }
  if (-not $ResolveJson.Contains('"references"')) { throw 'resolve JSON is missing references' }
  if (-not $ResolveJson.Contains('"definition_kind": "store"')) { throw 'resolve JSON is missing store definition' }
  if (-not $ResolveJson.Contains('"definition_kind": "declared_change_permission"')) { throw 'resolve JSON is missing declared change permission' }
  if (-not $ResolveJson.Contains('"reference_kind": "declared_change"')) { throw 'resolve JSON is missing declared change reference' }
  if (-not $ResolveJson.Contains('"reference_kind": "store_write_target"')) { throw 'resolve JSON is missing store write target reference' }
  if (-not $ResolveJson.Contains('"resolution_status": "resolved_v0"')) { throw 'resolve JSON is missing resolved references' }
  if (-not $ResolveJson.Contains('"duplicate_definitions": 0')) { throw 'resolve JSON should have zero duplicate definitions for reference fixture' }
  if (-not $ResolveJson.Contains('"no type checking"')) { throw 'resolve JSON must not claim type checking' }
  if (-not $ResolveJson.Contains('"no borrow checking"')) { throw 'resolve JSON must not claim borrow checking' }
  if (-not $ResolveJson.Contains('"no executable semantics"')) { throw 'resolve JSON must not claim execution' }

  $TypeEnvJson = Read-NativeOutput 'type environment JSON' $Hum @('type-env', '--format', 'json', 'examples/reference_surface.hum')
  Assert-Json 'type environment JSON' $TypeEnvJson
  if (-not $TypeEnvJson.Contains('"schema": "hum.type_env.v0"')) { throw 'type environment JSON is missing hum.type_env.v0 schema' }
  if (-not $TypeEnvJson.Contains('"mode": "declaration_inventory_no_type_check"')) { throw 'type environment JSON is missing declaration-inventory mode' }
  if (-not $TypeEnvJson.Contains('"resolver"')) { throw 'type environment JSON is missing resolver summary' }
  if (-not $TypeEnvJson.Contains('"schema": "hum.resolve.v0"')) { throw 'type environment JSON is missing resolver schema link' }
  if (-not $TypeEnvJson.Contains('"type_names"')) { throw 'type environment JSON is missing type_names' }
  if (-not $TypeEnvJson.Contains('"declarations"')) { throw 'type environment JSON is missing declarations' }
  if (-not $TypeEnvJson.Contains('"resolver_definition_id"')) { throw 'type environment JSON is missing resolver definition links' }
  if (-not $TypeEnvJson.Contains('"status": "type_environment_v0"')) { throw 'type environment JSON should pass for reference fixture' }
  if (-not $TypeEnvJson.Contains('"unknown_type_references": 0')) { throw 'type environment JSON should have zero unknown type references for reference fixture' }
  if (-not $TypeEnvJson.Contains('"no full type checking"')) { throw 'type environment JSON must not claim full type checking' }
  if (-not $TypeEnvJson.Contains('"no executable semantics"')) { throw 'type environment JSON must not claim execution' }

  $TypeCheckJson = Read-NativeOutput 'type check JSON' $Hum @('type-check', '--format', 'json', 'examples/reference_surface.hum')
  Assert-Json 'type check JSON' $TypeCheckJson
  if (-not $TypeCheckJson.Contains('"schema": "hum.type_check.v0"')) { throw 'type check JSON is missing hum.type_check.v0 schema' }
  if (-not $TypeCheckJson.Contains('"mode": "declaration_annotation_and_trivial_return_check_v0"')) { throw 'type check JSON is missing declaration-and-return mode' }
  if (-not $TypeCheckJson.Contains('"schema": "hum.type_env.v0"')) { throw 'type check JSON is missing type-env schema link' }
  if (-not $TypeCheckJson.Contains('"status": "declaration_annotations_and_trivial_returns_checked_v0"')) { throw 'type check JSON should pass for reference fixture' }
  if (-not $TypeCheckJson.Contains('"type_errors": 0')) { throw 'type check JSON should have zero type errors for reference fixture' }
  if (-not $TypeCheckJson.Contains('"checked_returns"')) { throw 'type check JSON is missing checked return rows' }
  if (-not $TypeCheckJson.Contains('"accepted_return_expression_v0"')) { throw 'type check JSON is missing accepted return check status' }
  if (-not $TypeCheckJson.Contains('"expected_value_type": "WorkItem"')) { throw 'type check JSON is missing Result success value type' }
  if (-not $TypeCheckJson.Contains('"accepted_type_reference_v0"')) { throw 'type check JSON is missing accepted type references' }
  if (-not $TypeCheckJson.Contains('"no full expression type inference"')) { throw 'type check JSON must not claim full expression inference' }
  if (-not $TypeCheckJson.Contains('"no executable semantics"')) { throw 'type check JSON must not claim execution' }

  $FullTypeCheckJson = Read-NativeOutput 'full type check JSON' $Hum @('full-type-check', '--format', 'json', 'fixtures/full_type_check/simple_pass.hum')
  Assert-Json 'full type check JSON' $FullTypeCheckJson
  if (-not $FullTypeCheckJson.Contains('"schema": "hum.full_type_check.v0"')) { throw 'full type check JSON is missing hum.full_type_check.v0 schema' }
  if (-not $FullTypeCheckJson.Contains('"status": "recognized_core_body_types_checked_v0"')) { throw 'full type check JSON should pass for simple fixture' }
  if (-not $FullTypeCheckJson.Contains('"mode": "recognized_core_body_type_gate_v0"')) { throw 'full type check JSON is missing recognized body type gate mode' }
  if (-not $FullTypeCheckJson.Contains('"blocking_issues": 0')) { throw 'full type check JSON should have zero blocking issues for simple fixture' }
  if (-not $FullTypeCheckJson.Contains('"accepted_statement_type_v0"')) { throw 'full type check JSON is missing accepted statement type facts' }
  if (-not $FullTypeCheckJson.Contains('"accepted_inferred_binding_type_v0"')) { throw 'full type check JSON is missing inferred binding type facts' }
  if (-not $FullTypeCheckJson.Contains('"execution_ready": 0')) { throw 'full type check JSON must not claim execution readiness' }
  if (-not $FullTypeCheckJson.Contains('"ir_ready": 0')) { throw 'full type check JSON must not claim IR readiness' }
  if (-not $FullTypeCheckJson.Contains('no memory-safety proof')) { throw 'full type check JSON must keep memory-safety non-claim' }
  $EffectCheckJson = Read-NativeOutput 'effect check JSON' $Hum @('effect-check', '--format', 'json', 'fixtures/effect_check/simple_pass.hum')
  Assert-Json 'effect check JSON' $EffectCheckJson
  if (-not $EffectCheckJson.Contains('"schema": "hum.effect_check.v0"')) { throw 'effect check JSON is missing hum.effect_check.v0 schema' }
  if (-not $EffectCheckJson.Contains('"status": "recognized_core_effects_checked_v0"')) { throw 'effect check JSON should pass for simple fixture' }
  if (-not $EffectCheckJson.Contains('"mode": "recognized_core_effect_gate_v0"')) { throw 'effect check JSON is missing recognized effect gate mode' }
  if (-not $EffectCheckJson.Contains('"blocking_issues": 0')) { throw 'effect check JSON should have zero blocking issues for simple fixture' }
  if (-not $EffectCheckJson.Contains('"accepted_declared_failure_v0"')) { throw 'effect check JSON is missing declared failure facts' }
  if (-not $EffectCheckJson.Contains('"accepted_local_mutation_v0"')) { throw 'effect check JSON is missing local mutation facts' }
  if (-not $EffectCheckJson.Contains('"execution_ready": 0')) { throw 'effect check JSON must not claim execution readiness' }
  if (-not $EffectCheckJson.Contains('"ir_ready": 0')) { throw 'effect check JSON must not claim IR readiness' }
  if (-not $EffectCheckJson.Contains('no memory-safety proof')) { throw 'effect check JSON must keep memory-safety non-claim' }

  $OwnershipCheckJson = Read-NativeOutput 'ownership check JSON' $Hum @('ownership-check', '--format', 'json', 'fixtures/ownership_check/session_j_consume_pass.hum')
  Assert-Json 'ownership check JSON' $OwnershipCheckJson
  if (-not $OwnershipCheckJson.Contains('"schema": "hum.ownership_check.v0"')) { throw 'ownership check JSON is missing hum.ownership_check.v0 schema' }
  if (-not $OwnershipCheckJson.Contains('"status": "recognized_core_ownership_facts_checked_v0"')) { throw 'ownership check JSON should pass for Session J consume fixture' }
  if (-not $OwnershipCheckJson.Contains('"accepted_consume_argument_move_v0"')) { throw 'ownership check JSON is missing accepted consume move fact' }
  if (-not $OwnershipCheckJson.Contains('"accepted_return_move_v0"')) { throw 'ownership check JSON is missing accepted return move fact' }
  if (-not $OwnershipCheckJson.Contains('"execution_ready": 0')) { throw 'ownership check JSON must not claim execution readiness' }
  if (-not $OwnershipCheckJson.Contains('"ir_ready": 0')) { throw 'ownership check JSON must not claim IR readiness' }
  if (-not $OwnershipCheckJson.Contains('no memory-safety proof')) { throw 'ownership check JSON must keep memory-safety non-claim' }

  $OwnershipCheckChangeJson = Read-NativeOutput 'ownership check Session J change JSON' $Hum @('ownership-check', '--format', 'json', 'fixtures/ownership_check/session_j_change_pass.hum')
  Assert-Json 'ownership check Session J change JSON' $OwnershipCheckChangeJson
  if (-not $OwnershipCheckChangeJson.Contains('"accepted_parameter_mutation_v0"')) { throw 'ownership check JSON is missing accepted parameter mutation fact' }

  . Invoke-HumUseAfterMoveProjectionCheck $Hum

  $OwnershipBorrowWriteJson = Read-NativeOutputWithExit 'ownership check Session J borrowed-write JSON' $Hum @('ownership-check', '--format', 'json', 'fixtures/ownership_check/session_j_borrow_write_fail.hum')
  if ($OwnershipBorrowWriteJson.ExitCode -ne 1) { throw "ownership check borrowed-write expected exit 1, got $($OwnershipBorrowWriteJson.ExitCode)" }
  Assert-Json 'ownership check Session J borrowed-write JSON' $OwnershipBorrowWriteJson.Output
  if (-not $OwnershipBorrowWriteJson.Output.Contains('"diagnostic_code": "H0802"')) { throw "ownership check borrowed-write expected H0802, got $($OwnershipBorrowWriteJson.Output)" }
  if (-not $OwnershipBorrowWriteJson.Output.Contains('"help"')) { throw "ownership check borrowed-write expected blame help, got $($OwnershipBorrowWriteJson.Output)" }

  $OwnershipDoubleConsumeJson = Read-NativeOutputWithExit 'ownership check Session J double-consume JSON' $Hum @('ownership-check', '--format', 'json', 'fixtures/ownership_check/session_j_double_consume_fail.hum')
  if ($OwnershipDoubleConsumeJson.ExitCode -ne 1) { throw "ownership check double-consume expected exit 1, got $($OwnershipDoubleConsumeJson.ExitCode)" }
  Assert-Json 'ownership check Session J double-consume JSON' $OwnershipDoubleConsumeJson.Output
  if (-not $OwnershipDoubleConsumeJson.Output.Contains('"diagnostic_code": "H0801"')) { throw "ownership check double-consume expected H0801, got $($OwnershipDoubleConsumeJson.Output)" }

  $OwnershipTransactionOnceJson = Read-NativeOutput 'ownership check Session K transaction JSON' $Hum @('ownership-check', '--format', 'json', 'examples/probes/transaction_once.hum')
  Assert-Json 'ownership check Session K transaction JSON' $OwnershipTransactionOnceJson
  if (-not $OwnershipTransactionOnceJson.Contains('"status": "recognized_core_ownership_facts_checked_v0"')) { throw "ownership check transaction expected pass, got $OwnershipTransactionOnceJson" }
  if (-not $OwnershipTransactionOnceJson.Contains('"blocking_issues": 0')) { throw "ownership check transaction expected zero blockers, got $OwnershipTransactionOnceJson" }

  $OwnershipKMissingConsumeJson = Read-NativeOutputWithExit 'ownership check Session K missing-consume JSON' $Hum @('ownership-check', '--format', 'json', 'fixtures/ownership_check/session_k_missing_consume_fail.hum')
  if ($OwnershipKMissingConsumeJson.ExitCode -ne 1) { throw "ownership check missing-consume expected exit 1, got $($OwnershipKMissingConsumeJson.ExitCode)" }
  Assert-Json 'ownership check Session K missing-consume JSON' $OwnershipKMissingConsumeJson.Output
  if (-not $OwnershipKMissingConsumeJson.Output.Contains('"diagnostic_code": "H0803"')) { throw "ownership check missing-consume expected H0803, got $($OwnershipKMissingConsumeJson.Output)" }
  if (-not $OwnershipKMissingConsumeJson.Output.Contains('if line 31 true')) { throw "ownership check missing-consume expected true path name, got $($OwnershipKMissingConsumeJson.Output)" }

  $OwnershipKDoubleConsumeJson = Read-NativeOutputWithExit 'ownership check Session K double-consume JSON' $Hum @('ownership-check', '--format', 'json', 'fixtures/ownership_check/session_k_double_consume_fail.hum')
  if ($OwnershipKDoubleConsumeJson.ExitCode -ne 1) { throw "ownership check double-consume expected exit 1, got $($OwnershipKDoubleConsumeJson.ExitCode)" }
  Assert-Json 'ownership check Session K double-consume JSON' $OwnershipKDoubleConsumeJson.Output
  if (-not $OwnershipKDoubleConsumeJson.Output.Contains('"diagnostic_code": "H0804"')) { throw "ownership check double-consume expected H0804, got $($OwnershipKDoubleConsumeJson.Output)" }
  if (-not $OwnershipKDoubleConsumeJson.Output.Contains('already consumed by commit')) { throw "ownership check double-consume expected previous commit in help, got $($OwnershipKDoubleConsumeJson.Output)" }

  $OwnershipKBranchConsumeJson = Read-NativeOutputWithExit 'ownership check Session K branch-consume JSON' $Hum @('ownership-check', '--format', 'json', 'fixtures/ownership_check/session_k_branch_consume_fail.hum')
  if ($OwnershipKBranchConsumeJson.ExitCode -ne 1) { throw "ownership check branch-consume expected exit 1, got $($OwnershipKBranchConsumeJson.ExitCode)" }
  Assert-Json 'ownership check Session K branch-consume JSON' $OwnershipKBranchConsumeJson.Output
  if (-not $OwnershipKBranchConsumeJson.Output.Contains('"diagnostic_code": "H0803"')) { throw "ownership check branch-consume expected H0803, got $($OwnershipKBranchConsumeJson.Output)" }
  if (-not $OwnershipKBranchConsumeJson.Output.Contains('if line 24 false')) { throw "ownership check branch-consume expected false path name, got $($OwnershipKBranchConsumeJson.Output)" }

  $OwnershipLParameterViewJson = Read-NativeOutput 'ownership check Session L parameter returned-view JSON' $Hum @('ownership-check', '--format', 'json', 'fixtures/ownership_check/session_l_return_parameter_view_pass.hum')
  Assert-Json 'ownership check Session L parameter returned-view JSON' $OwnershipLParameterViewJson
  if (-not $OwnershipLParameterViewJson.Contains('"status": "recognized_core_ownership_facts_checked_v0"')) { throw "ownership check returned-view expected pass, got $OwnershipLParameterViewJson" }
  if (-not $OwnershipLParameterViewJson.Contains('"return_dependencies"')) { throw "ownership check returned-view is missing return_dependencies, got $OwnershipLParameterViewJson" }
  if (-not $OwnershipLParameterViewJson.Contains('"source": "text"')) { throw "ownership check returned-view expected source text, got $OwnershipLParameterViewJson" }
  if (-not $OwnershipLParameterViewJson.Contains('"status": "accepted_return_dependency_parameter_v0"')) { throw "ownership check returned-view expected accepted dependency, got $OwnershipLParameterViewJson" }

  $OwnershipLLocalViewJson = Read-NativeOutputWithExit 'ownership check Session L local returned-view JSON' $Hum @('ownership-check', '--format', 'json', 'fixtures/ownership_check/session_l_return_view_local_fail.hum')
  if ($OwnershipLLocalViewJson.ExitCode -ne 1) { throw "ownership check local returned-view expected exit 1, got $($OwnershipLLocalViewJson.ExitCode)" }
  Assert-Json 'ownership check Session L local returned-view JSON' $OwnershipLLocalViewJson.Output
  if (-not $OwnershipLLocalViewJson.Output.Contains('"diagnostic_code": "H0805"')) { throw "ownership check local returned-view expected H0805, got $($OwnershipLLocalViewJson.Output)" }
  if (-not $OwnershipLLocalViewJson.Output.Contains('"status": "rejected_return_dependency_local_v0"')) { throw "ownership check local returned-view expected local rejection, got $($OwnershipLLocalViewJson.Output)" }

  $OwnershipLInternalViewJson = Read-NativeOutputWithExit 'ownership check Session L internal-reference returned-view JSON' $Hum @('ownership-check', '--format', 'json', 'fixtures/ownership_check/session_l_return_view_internal_fail.hum')
  if ($OwnershipLInternalViewJson.ExitCode -ne 1) { throw "ownership check internal-reference returned-view expected exit 1, got $($OwnershipLInternalViewJson.ExitCode)" }
  Assert-Json 'ownership check Session L internal-reference returned-view JSON' $OwnershipLInternalViewJson.Output
  if (-not $OwnershipLInternalViewJson.Output.Contains('"diagnostic_code": "H0805"')) { throw "ownership check internal-reference returned-view expected H0805, got $($OwnershipLInternalViewJson.Output)" }
  if (-not $OwnershipLInternalViewJson.Output.Contains('"status": "rejected_return_dependency_internal_reference_v0"')) { throw "ownership check internal-reference returned-view expected internal-reference rejection, got $($OwnershipLInternalViewJson.Output)" }

  $OwnershipNFirstWordJson = Read-NativeOutput 'ownership check Session N first_word JSON' $Hum @('ownership-check', '--format', 'json', 'examples/probes/first_word.hum')
  Assert-Json 'ownership check Session N first_word JSON' $OwnershipNFirstWordJson
  if (-not $OwnershipNFirstWordJson.Contains('"status": "recognized_core_ownership_facts_checked_v0"')) { throw "ownership check first_word expected pass, got $OwnershipNFirstWordJson" }
  if (-not $OwnershipNFirstWordJson.Contains('"source": "text"')) { throw "ownership check first_word expected source text, got $OwnershipNFirstWordJson" }
  if (-not $OwnershipNFirstWordJson.Contains('"status": "accepted_return_dependency_closed_view_derivation_v0"')) { throw "ownership check first_word expected closed derivation acceptance, got $OwnershipNFirstWordJson" }

  $OwnershipNLocalSliceJson = Read-NativeOutputWithExit 'ownership check Session N local sub-view JSON' $Hum @('ownership-check', '--format', 'json', 'fixtures/ownership_check/session_n_return_view_local_slice_fail.hum')
  if ($OwnershipNLocalSliceJson.ExitCode -ne 1) { throw "ownership check local sub-view expected exit 1, got $($OwnershipNLocalSliceJson.ExitCode)" }
  Assert-Json 'ownership check Session N local sub-view JSON' $OwnershipNLocalSliceJson.Output
  if (-not $OwnershipNLocalSliceJson.Output.Contains('"diagnostic_code": "H0805"')) { throw "ownership check local sub-view expected H0805, got $($OwnershipNLocalSliceJson.Output)" }
  if (-not $OwnershipNLocalSliceJson.Output.Contains('"status": "rejected_return_dependency_local_v0"')) { throw "ownership check local sub-view expected local rejection, got $($OwnershipNLocalSliceJson.Output)" }

  $OwnershipNLostProvenanceJson = Read-NativeOutputWithExit 'ownership check Session N lost-provenance JSON' $Hum @('ownership-check', '--format', 'json', 'fixtures/ownership_check/session_n_return_view_lost_provenance_fail.hum')
  if ($OwnershipNLostProvenanceJson.ExitCode -ne 1) { throw "ownership check lost-provenance expected exit 1, got $($OwnershipNLostProvenanceJson.ExitCode)" }
  Assert-Json 'ownership check Session N lost-provenance JSON' $OwnershipNLostProvenanceJson.Output
  if (-not $OwnershipNLostProvenanceJson.Output.Contains('"diagnostic_code": "H0805"')) { throw "ownership check lost-provenance expected H0805, got $($OwnershipNLostProvenanceJson.Output)" }
  if (-not $OwnershipNLostProvenanceJson.Output.Contains('"reason": "returned_view_expression_not_closed_view_derivation_v0"')) { throw "ownership check lost-provenance expected non-closed reason, got $($OwnershipNLostProvenanceJson.Output)" }
  $OwnershipOFieldPlacesJson = Read-NativeOutput 'ownership check Session O field places JSON' $Hum @('ownership-check', '--format', 'json', 'examples/probes/field_places.hum')
  Assert-Json 'ownership check Session O field places JSON' $OwnershipOFieldPlacesJson
  if (-not $OwnershipOFieldPlacesJson.Contains('"status": "recognized_core_ownership_facts_checked_v0"')) { throw "ownership check field places expected pass, got $OwnershipOFieldPlacesJson" }
  if (-not $OwnershipOFieldPlacesJson.Contains('"status": "accepted_disjoint_field_mutation_v0"')) { throw "ownership check field places expected disjoint field mutation acceptance, got $OwnershipOFieldPlacesJson" }
  if (-not $OwnershipOFieldPlacesJson.Contains('"target": "point.x"')) { throw "ownership check field places expected point.x target, got $OwnershipOFieldPlacesJson" }
  if (-not $OwnershipOFieldPlacesJson.Contains('"target": "point.y"')) { throw "ownership check field places expected point.y target, got $OwnershipOFieldPlacesJson" }
  if (-not $OwnershipOFieldPlacesJson.Contains('"target": "item.done"')) { throw "ownership check field places expected item.done target, got $OwnershipOFieldPlacesJson" }

  $OwnershipOBorrowFieldJson = Read-NativeOutputWithExit 'ownership check Session O borrowed field-write JSON' $Hum @('ownership-check', '--format', 'json', 'fixtures/ownership_check/session_o_field_write_borrow_fail.hum')
  if ($OwnershipOBorrowFieldJson.ExitCode -ne 1) { throw "ownership check borrowed field-write expected exit 1, got $($OwnershipOBorrowFieldJson.ExitCode)" }
  Assert-Json 'ownership check Session O borrowed field-write JSON' $OwnershipOBorrowFieldJson.Output
  if (-not $OwnershipOBorrowFieldJson.Output.Contains('"diagnostic_code": "H0802"')) { throw "ownership check borrowed field-write expected H0802, got $($OwnershipOBorrowFieldJson.Output)" }
  if (-not $OwnershipOBorrowFieldJson.Output.Contains('"target": "point.x"')) { throw "ownership check borrowed field-write expected point.x target, got $($OwnershipOBorrowFieldJson.Output)" }
  if (-not $OwnershipOBorrowFieldJson.Output.Contains('writes through borrowed parameter')) { throw "ownership check borrowed field-write expected field blame help, got $($OwnershipOBorrowFieldJson.Output)" }

  $OwnershipRFieldViewsJson = Read-NativeOutput 'ownership check Session R field views JSON' $Hum @('ownership-check', '--format', 'json', 'examples/probes/field_views.hum')
  Assert-Json 'ownership check Session R field views JSON' $OwnershipRFieldViewsJson
  if (-not $OwnershipRFieldViewsJson.Contains('"status": "recognized_core_ownership_facts_checked_v0"')) { throw "ownership check Session R field views expected pass, got $OwnershipRFieldViewsJson" }
  if (-not $OwnershipRFieldViewsJson.Contains('"status": "accepted_field_view_borrow_v0"')) { throw "ownership check Session R field views expected field-view borrow acceptance, got $OwnershipRFieldViewsJson" }
  if (-not $OwnershipRFieldViewsJson.Contains('"declaration": "borrow flags.right"')) { throw "ownership check Session R field views expected flags.right declaration, got $OwnershipRFieldViewsJson" }
  if (-not $OwnershipRFieldViewsJson.Contains('"status": "accepted_disjoint_field_mutation_v0"')) { throw "ownership check Session R field views expected disjoint field mutation, got $OwnershipRFieldViewsJson" }

  $OwnershipRStalePointJson = Read-NativeOutputWithExit 'ownership check Session R stale point field-view JSON' $Hum @('ownership-check', '--format', 'json', 'fixtures/ownership_check/session_r_stale_point_field_view_fail.hum')
  if ($OwnershipRStalePointJson.ExitCode -ne 1) { throw "ownership check Session R stale point field-view expected exit 1, got $($OwnershipRStalePointJson.ExitCode)" }
  Assert-Json 'ownership check Session R stale point field-view JSON' $OwnershipRStalePointJson.Output
  if (-not $OwnershipRStalePointJson.Output.Contains('"diagnostic_code": "H0807"')) { throw "ownership check Session R stale point expected H0807, got $($OwnershipRStalePointJson.Output)" }
  if (-not $OwnershipRStalePointJson.Output.Contains('"status": "rejected_stale_field_view_use_v0"')) { throw "ownership check Session R stale point expected stale view rejection, got $($OwnershipRStalePointJson.Output)" }
  if (-not $OwnershipRStalePointJson.Output.Contains('x_view borrowed point.x')) { throw "ownership check Session R stale point expected binding and source in help, got $($OwnershipRStalePointJson.Output)" }
  if (-not $OwnershipRStalePointJson.Output.Contains('point.x was written')) { throw "ownership check Session R stale point expected invalidating write in help, got $($OwnershipRStalePointJson.Output)" }

  $OwnershipRStaleItemJson = Read-NativeOutputWithExit 'ownership check Session R stale item field-view JSON' $Hum @('ownership-check', '--format', 'json', 'fixtures/ownership_check/session_r_stale_item_field_view_fail.hum')
  if ($OwnershipRStaleItemJson.ExitCode -ne 1) { throw "ownership check Session R stale item field-view expected exit 1, got $($OwnershipRStaleItemJson.ExitCode)" }
  Assert-Json 'ownership check Session R stale item field-view JSON' $OwnershipRStaleItemJson.Output
  if (-not $OwnershipRStaleItemJson.Output.Contains('"diagnostic_code": "H0807"')) { throw "ownership check Session R stale item expected H0807, got $($OwnershipRStaleItemJson.Output)" }
  if (-not $OwnershipRStaleItemJson.Output.Contains('done_view borrowed item.done')) { throw "ownership check Session R stale item expected binding and source in help, got $($OwnershipRStaleItemJson.Output)" }
  if (-not $OwnershipRStaleItemJson.Output.Contains('item.done was written')) { throw "ownership check Session R stale item expected invalidating write in help, got $($OwnershipRStaleItemJson.Output)" }

  $OwnershipSElementViewsJson = Read-NativeOutput 'ownership check Session S element views JSON' $Hum @('ownership-check', '--format', 'json', 'examples/probes/element_views.hum')
  Assert-Json 'ownership check Session S element views JSON' $OwnershipSElementViewsJson
  if (-not $OwnershipSElementViewsJson.Contains('"status": "recognized_core_ownership_facts_checked_v0"')) { throw "ownership check Session S element views expected pass, got $OwnershipSElementViewsJson" }
  if (-not $OwnershipSElementViewsJson.Contains('"status": "accepted_element_view_borrow_v0"')) { throw "ownership check Session S element views expected element-view borrow acceptance, got $OwnershipSElementViewsJson" }
  if (-not $OwnershipSElementViewsJson.Contains('"declaration": "borrow items[0]"')) { throw "ownership check Session S element views expected items[0] declaration, got $OwnershipSElementViewsJson" }

  $OwnershipSStaleElementJson = Read-NativeOutputWithExit 'ownership check Session S stale element-view JSON' $Hum @('ownership-check', '--format', 'json', 'fixtures/ownership_check/session_s_stale_element_view_fail.hum')
  if ($OwnershipSStaleElementJson.ExitCode -ne 1) { throw "ownership check Session S stale element-view expected exit 1, got $($OwnershipSStaleElementJson.ExitCode)" }
  Assert-Json 'ownership check Session S stale element-view JSON' $OwnershipSStaleElementJson.Output
  if (-not $OwnershipSStaleElementJson.Output.Contains('"diagnostic_code": "H0807"')) { throw "ownership check Session S stale element expected H0807, got $($OwnershipSStaleElementJson.Output)" }
  if (-not $OwnershipSStaleElementJson.Output.Contains('"status": "rejected_stale_element_view_use_v0"')) { throw "ownership check Session S stale element expected stale element rejection, got $($OwnershipSStaleElementJson.Output)" }
  if (-not $OwnershipSStaleElementJson.Output.Contains('first_view borrowed items[0]')) { throw "ownership check Session S stale element expected binding and source in help, got $($OwnershipSStaleElementJson.Output)" }
  if (-not $OwnershipSStaleElementJson.Output.Contains('list_append grew items')) { throw "ownership check Session S stale element expected append site in help, got $($OwnershipSStaleElementJson.Output)" }

  $ResolveVJson = Read-NativeOutput 'resolve Session V writable aliases JSON' $Hum @('resolve', '--format', 'json', 'examples/probes/writable_field_aliases.hum')
  Assert-Json 'resolve Session V writable aliases JSON' $ResolveVJson
  if (-not $ResolveVJson.Contains('"definition_kind": "writable_field_alias"')) { throw 'Session V resolver output is missing writable_field_alias definition kind' }
  if (-not $ResolveVJson.Contains('"state_kind": "writable_field_alias"')) { throw 'Session V resolver output is missing writable_field_alias state kind' }
  if (-not $ResolveVJson.Contains('"mutable_place_errors": 0')) { throw 'Session V resolver output must accept set through the alias' }

  $FullTypeVJson = Read-NativeOutput 'full type check Session V writable aliases JSON' $Hum @('full-type-check', '--format', 'json', 'examples/probes/writable_field_aliases.hum')
  Assert-Json 'full type check Session V writable aliases JSON' $FullTypeVJson
  if (-not $FullTypeVJson.Contains('"expression_text": "change point.x"')) { throw 'Session V full type output is missing change point.x' }
  if (-not $FullTypeVJson.Contains('"actual_type": "UInt"')) { throw 'Session V full type output is missing alias field type' }
  if (-not $FullTypeVJson.Contains('"blocking_issues": 0')) { throw 'Session V full type output must pass' }

  $EffectVJson = Read-NativeOutput 'effect check Session V writable aliases JSON' $Hum @('effect-check', '--format', 'json', 'examples/probes/writable_field_aliases.hum')
  Assert-Json 'effect check Session V writable aliases JSON' $EffectVJson
  if (-not $EffectVJson.Contains('"effect_kind": "writable_field_alias"')) { throw 'Session V effect output is missing writable alias binding' }
  if (-not $EffectVJson.Contains('"effect_kind": "writable_field_alias_write_through"')) { throw 'Session V effect output is missing write-through change' }
  if (-not $EffectVJson.Contains('"target": "point.x"')) { throw 'Session V effect output must resolve alias writes to point.x' }

  $OwnershipVJson = Read-NativeOutput 'ownership check Session V writable aliases JSON' $Hum @('ownership-check', '--format', 'json', 'examples/probes/writable_field_aliases.hum')
  Assert-Json 'ownership check Session V writable aliases JSON' $OwnershipVJson
  foreach ($Expected in @('"accepted_writable_field_alias_v0"', '"accepted_writable_field_alias_write_through_v0"', '"accepted_disjoint_field_mutation_v0"', '"alias": "alias_to_x"', '"place": "point.x"', '"binding_span": {', '"last_use_span": {')) {
    if (-not $OwnershipVJson.Contains($Expected)) { throw "Session V ownership pass output is missing $Expected" }
  }

  $OwnershipVWriteText = Read-NativeOutputWithExit 'ownership check Session V pinned overlap human' $Hum @('ownership-check', 'fixtures/ownership_check/session_v_program8_overlap_write_fail.hum')
  if ($OwnershipVWriteText.ExitCode -ne 1) { throw "Session V pinned overlap ownership human expected exit 1, got $($OwnershipVWriteText.ExitCode)" }
  foreach ($Expected in @('H0808', 'alias_to_x', 'point.x', 'binding_span=', 'last_use_span=', 'conflict_span=', 'not known independent', 'definitely distinct direct field')) {
    if (-not $OwnershipVWriteText.Output.Contains($Expected)) { throw "Session V pinned overlap ownership human is missing $Expected" }
  }

  $OwnershipVWriteJson = Read-NativeOutputWithExit 'ownership check Session V pinned overlap JSON' $Hum @('ownership-check', '--format', 'json', 'fixtures/ownership_check/session_v_program8_overlap_write_fail.hum')
  if ($OwnershipVWriteJson.ExitCode -ne 1) { throw "Session V pinned overlap ownership JSON expected exit 1, got $($OwnershipVWriteJson.ExitCode)" }
  Assert-Json 'ownership check Session V pinned overlap JSON' $OwnershipVWriteJson.Output
  foreach ($Expected in @('"diagnostic_code": "H0808"', '"status": "rejected_writable_field_alias_overlap_v0"', '"conflict_place": "point.x"', '"conflict_span": {', '"line": 13', '"line": 14', '"line": 15')) {
    if (-not $OwnershipVWriteJson.Output.Contains($Expected)) { throw "Session V pinned overlap ownership JSON is missing $Expected" }
  }

  $OwnershipVReadJson = Read-NativeOutputWithExit 'ownership check Session V overlapping read JSON' $Hum @('ownership-check', '--format', 'json', 'fixtures/ownership_check/session_v_overlap_read_fail.hum')
  if ($OwnershipVReadJson.ExitCode -ne 1) { throw "Session V overlapping read ownership JSON expected exit 1, got $($OwnershipVReadJson.ExitCode)" }
  if (-not $OwnershipVReadJson.Output.Contains('"reason": "direct_read_overlaps_live_writable_alias_v0"')) { throw 'Session V overlapping read ownership JSON is missing direct-read reason' }

  $OwnershipVSecondJson = Read-NativeOutputWithExit 'ownership check Session V second alias JSON' $Hum @('ownership-check', '--format', 'json', 'fixtures/ownership_check/session_v_second_alias_fail.hum')
  if ($OwnershipVSecondJson.ExitCode -ne 1) { throw "Session V second alias ownership JSON expected exit 1, got $($OwnershipVSecondJson.ExitCode)" }
  if (-not $OwnershipVSecondJson.Output.Contains('"reason": "second_writable_alias_overlaps_live_alias_v0"')) { throw 'Session V second alias ownership JSON is missing overlap reason' }

  $OwnershipVEscapeJson = Read-NativeOutputWithExit 'ownership check Session V alias escape JSON' $Hum @('ownership-check', '--format', 'json', 'fixtures/ownership_check/session_v_alias_escape_fail.hum')
  if ($OwnershipVEscapeJson.ExitCode -ne 1) { throw "Session V alias escape ownership JSON expected exit 1, got $($OwnershipVEscapeJson.ExitCode)" }
  if (-not $OwnershipVEscapeJson.Output.Contains('"diagnostic_code": "H0809"')) { throw 'Session V alias escape ownership JSON is missing H0809' }
  if (-not $OwnershipVEscapeJson.Output.Contains('"reason": "writable_alias_escape_v0"')) { throw 'Session V alias escape ownership JSON is missing escape reason' }

  $FullTypeVAliasToAliasJson = Read-NativeOutput 'full type check Session V alias-to-alias JSON' $Hum @('full-type-check', '--format', 'json', 'fixtures/ownership_check/session_v_alias_to_alias_fail.hum')
  Assert-Json 'full type check Session V alias-to-alias JSON' $FullTypeVAliasToAliasJson
  foreach ($Expected in @('"status": "accepted_writable_field_alias_candidate_deferred_to_ownership_v0"', '"reason": "writable_field_alias_shape_deferred_to_ownership_v0"', '"unchecked_statements": 0', '"blocking_issues": 0')) {
    if (-not $FullTypeVAliasToAliasJson.Contains($Expected)) { throw "Session V alias-to-alias full type JSON is missing $Expected" }
  }
  if ($FullTypeVAliasToAliasJson.Contains('blocked_by_unchecked_body_types_v0')) { throw 'Session V alias-to-alias must not be masked by full type checking' }

  $EffectVAliasToAliasJson = Read-NativeOutput 'effect check Session V alias-to-alias JSON' $Hum @('effect-check', '--format', 'json', 'fixtures/ownership_check/session_v_alias_to_alias_fail.hum')
  Assert-Json 'effect check Session V alias-to-alias JSON' $EffectVAliasToAliasJson
  if (-not $EffectVAliasToAliasJson.Contains('"status": "recognized_core_effects_checked_v0"')) { throw 'Session V alias-to-alias must reach ownership through effect checking' }
  if ($EffectVAliasToAliasJson.Contains('blocked_by_full_type_check_errors')) { throw 'Session V alias-to-alias must not be masked by effect checking' }

  $OwnershipVAliasToAliasText = Read-NativeOutputWithExit 'ownership check Session V alias-to-alias human' $Hum @('ownership-check', 'fixtures/ownership_check/session_v_alias_to_alias_fail.hum')
  if ($OwnershipVAliasToAliasText.ExitCode -ne 1) { throw "Session V alias-to-alias ownership human expected exit 1, got $($OwnershipVAliasToAliasText.ExitCode)" }
  foreach ($Expected in @('H0809', 'writable_alias_to_alias_binding_v0', 'writable alias `first`')) {
    if (-not $OwnershipVAliasToAliasText.Output.Contains($Expected)) { throw "Session V alias-to-alias ownership human is missing $Expected" }
  }

  $OwnershipVAliasToAliasJson = Read-NativeOutputWithExit 'ownership check Session V alias-to-alias JSON' $Hum @('ownership-check', '--format', 'json', 'fixtures/ownership_check/session_v_alias_to_alias_fail.hum')
  if ($OwnershipVAliasToAliasJson.ExitCode -ne 1) { throw "Session V alias-to-alias ownership JSON expected exit 1, got $($OwnershipVAliasToAliasJson.ExitCode)" }
  Assert-Json 'ownership check Session V alias-to-alias JSON' $OwnershipVAliasToAliasJson.Output
  foreach ($Expected in @('"diagnostic_code": "H0809"', '"reason": "writable_alias_to_alias_binding_v0"', '"conflict_place": "first"')) {
    if (-not $OwnershipVAliasToAliasJson.Output.Contains($Expected)) { throw "Session V alias-to-alias ownership JSON is missing $Expected" }
  }

  $FullTypeVNestedAliasJson = Read-NativeOutput 'full type check Session V nested alias-place JSON' $Hum @('full-type-check', '--format', 'json', 'fixtures/ownership_check/session_v_nested_alias_place_fail.hum')
  Assert-Json 'full type check Session V nested alias-place JSON' $FullTypeVNestedAliasJson
  foreach ($Expected in @('"status": "accepted_writable_field_alias_candidate_deferred_to_ownership_v0"', '"reason": "writable_field_alias_shape_deferred_to_ownership_v0"', '"unchecked_statements": 0', '"blocking_issues": 0')) {
    if (-not $FullTypeVNestedAliasJson.Contains($Expected)) { throw "Session V nested alias-place full type JSON is missing $Expected" }
  }
  if ($FullTypeVNestedAliasJson.Contains('blocked_by_unchecked_body_types_v0')) { throw 'Session V nested alias place must not be masked by full type checking' }

  $EffectVNestedAliasJson = Read-NativeOutput 'effect check Session V nested alias-place JSON' $Hum @('effect-check', '--format', 'json', 'fixtures/ownership_check/session_v_nested_alias_place_fail.hum')
  Assert-Json 'effect check Session V nested alias-place JSON' $EffectVNestedAliasJson
  if (-not $EffectVNestedAliasJson.Contains('"status": "recognized_core_effects_checked_v0"')) { throw 'Session V nested alias place must reach ownership through effect checking' }
  if ($EffectVNestedAliasJson.Contains('blocked_by_full_type_check_errors')) { throw 'Session V nested alias place must not be masked by effect checking' }

  $OwnershipVNestedAliasText = Read-NativeOutputWithExit 'ownership check Session V nested alias-place human' $Hum @('ownership-check', 'fixtures/ownership_check/session_v_nested_alias_place_fail.hum')
  if ($OwnershipVNestedAliasText.ExitCode -ne 1) { throw "Session V nested alias-place ownership human expected exit 1, got $($OwnershipVNestedAliasText.ExitCode)" }
  foreach ($Expected in @('H0809', 'writable_alias_shape_outside_direct_field_slice_v0', 'point.x.deep')) {
    if (-not $OwnershipVNestedAliasText.Output.Contains($Expected)) { throw "Session V nested alias-place ownership human is missing $Expected" }
  }

  $OwnershipVNestedAliasJson = Read-NativeOutputWithExit 'ownership check Session V nested alias-place JSON' $Hum @('ownership-check', '--format', 'json', 'fixtures/ownership_check/session_v_nested_alias_place_fail.hum')
  if ($OwnershipVNestedAliasJson.ExitCode -ne 1) { throw "Session V nested alias-place ownership JSON expected exit 1, got $($OwnershipVNestedAliasJson.ExitCode)" }
  Assert-Json 'ownership check Session V nested alias-place JSON' $OwnershipVNestedAliasJson.Output
  foreach ($Expected in @('"diagnostic_code": "H0809"', '"reason": "writable_alias_shape_outside_direct_field_slice_v0"', '"place": "point.x.deep"')) {
    if (-not $OwnershipVNestedAliasJson.Output.Contains($Expected)) { throw "Session V nested alias-place ownership JSON is missing $Expected" }
  }

  $OwnershipVBorrowJson = Read-NativeOutputWithExit 'ownership check Session V borrowed owner JSON' $Hum @('ownership-check', '--format', 'json', 'fixtures/ownership_check/session_v_borrowed_owner_alias_fail.hum')
  if ($OwnershipVBorrowJson.ExitCode -ne 1) { throw "Session V borrowed owner ownership JSON expected exit 1, got $($OwnershipVBorrowJson.ExitCode)" }
  if (-not $OwnershipVBorrowJson.Output.Contains('"diagnostic_code": "H0802"')) { throw 'Session V borrowed owner ownership JSON is missing H0802' }

  $ResolveVRebindJson = Read-NativeOutput 'resolve Session V alias-owner rebinding JSON' $Hum @('resolve', '--format', 'json', 'fixtures/ownership_check/session_v_alias_rebind_owner_fail.hum')
  Assert-Json 'resolve Session V alias-owner rebinding JSON' $ResolveVRebindJson
  if (-not $ResolveVRebindJson.Contains('"status": "duplicate_definition_deferred_to_ownership_v0"')) { throw 'Session V resolver rebinding output must defer duplicate blame to ownership' }
  if (-not $ResolveVRebindJson.Contains('"resolver_errors": 0')) { throw 'Session V resolver rebinding output must not mask H0809' }

  $OwnershipVPermissionJson = Read-NativeOutputWithExit 'ownership check Session V permission-wrapper JSON' $Hum @('ownership-check', '--format', 'json', 'fixtures/ownership_check/session_v_alias_permission_wrapper_fail.hum')
  if ($OwnershipVPermissionJson.ExitCode -ne 1) { throw "Session V permission-wrapper ownership JSON expected exit 1, got $($OwnershipVPermissionJson.ExitCode)" }
  if (-not $OwnershipVPermissionJson.Output.Contains('"diagnostic_code": "H0809"')) { throw 'Session V permission-wrapper ownership JSON is missing H0809' }
  if (-not $OwnershipVPermissionJson.Output.Contains('writable_alias_permission_wrapper_v0')) { throw 'Session V permission-wrapper ownership JSON is missing its stable reason' }

  $OwnershipVRebindJson = Read-NativeOutputWithExit 'ownership check Session V alias-owner rebinding JSON' $Hum @('ownership-check', '--format', 'json', 'fixtures/ownership_check/session_v_alias_rebind_owner_fail.hum')
  if ($OwnershipVRebindJson.ExitCode -ne 1) { throw "Session V alias-owner rebinding ownership JSON expected exit 1, got $($OwnershipVRebindJson.ExitCode)" }
  if (-not $OwnershipVRebindJson.Output.Contains('"diagnostic_code": "H0809"')) { throw 'Session V alias-owner rebinding ownership JSON is missing H0809' }
  if (-not $OwnershipVRebindJson.Output.Contains('writable_alias_rebinds_its_owner_v0')) { throw 'Session V alias-owner rebinding ownership JSON is missing its stable reason' }

  $ResolveVNameCollisionJson = Read-NativeOutput 'resolve Session V alias-name collision JSON' $Hum @('resolve', '--format', 'json', 'fixtures/ownership_check/session_v_alias_name_collision_fail.hum')
  Assert-Json 'resolve Session V alias-name collision JSON' $ResolveVNameCollisionJson
  if (-not $ResolveVNameCollisionJson.Contains('"status": "duplicate_definition_deferred_to_ownership_v0"')) { throw 'Session V resolver name-collision output must defer duplicate blame to ownership' }
  if (-not $ResolveVNameCollisionJson.Contains('"resolver_errors": 0')) { throw 'Session V resolver name-collision output must not mask H0809' }

  $OwnershipVNameCollisionJson = Read-NativeOutputWithExit 'ownership check Session V alias-name collision JSON' $Hum @('ownership-check', '--format', 'json', 'fixtures/ownership_check/session_v_alias_name_collision_fail.hum')
  if ($OwnershipVNameCollisionJson.ExitCode -ne 1) { throw "Session V alias-name collision ownership JSON expected exit 1, got $($OwnershipVNameCollisionJson.ExitCode)" }
  if (-not $OwnershipVNameCollisionJson.Output.Contains('"diagnostic_code": "H0809"')) { throw 'Session V alias-name collision ownership JSON is missing H0809' }
  if (-not $OwnershipVNameCollisionJson.Output.Contains('writable_alias_binding_rebinding_v0')) { throw 'Session V alias-name collision ownership JSON is missing its stable reason' }

  $ResolveVDeclaredNameCollisionJson = Read-NativeOutput 'resolve Session V alias-declared-name collision JSON' $Hum @('resolve', '--format', 'json', 'fixtures/ownership_check/session_v_alias_declared_name_collision_fail.hum')
  Assert-Json 'resolve Session V alias-declared-name collision JSON' $ResolveVDeclaredNameCollisionJson
  if (-not $ResolveVDeclaredNameCollisionJson.Contains('"status": "duplicate_definition_deferred_to_ownership_v0"')) { throw 'Session V resolver declared-name collision output must defer duplicate blame to ownership' }
  if (-not $ResolveVDeclaredNameCollisionJson.Contains('"resolver_errors": 0')) { throw 'Session V resolver declared-name collision output must not mask H0809' }

  $OwnershipVDeclaredNameCollisionJson = Read-NativeOutputWithExit 'ownership check Session V alias-declared-name collision JSON' $Hum @('ownership-check', '--format', 'json', 'fixtures/ownership_check/session_v_alias_declared_name_collision_fail.hum')
  if ($OwnershipVDeclaredNameCollisionJson.ExitCode -ne 1) { throw "Session V alias-declared-name collision ownership JSON expected exit 1, got $($OwnershipVDeclaredNameCollisionJson.ExitCode)" }
  if (-not $OwnershipVDeclaredNameCollisionJson.Output.Contains('"diagnostic_code": "H0809"')) { throw 'Session V alias-declared-name collision ownership JSON is missing H0809' }
  if (-not $OwnershipVDeclaredNameCollisionJson.Output.Contains('writable_alias_binding_rebinding_v0')) { throw 'Session V alias-declared-name collision ownership JSON is missing its stable reason' }

  $OwnershipVBorrowOverlapJson = Read-NativeOutputWithExit 'ownership check Session V borrowed-owner overlap precedence JSON' $Hum @('ownership-check', '--format', 'json', 'fixtures/ownership_check/session_v_borrowed_owner_overlap_fail.hum')
  if ($OwnershipVBorrowOverlapJson.ExitCode -ne 1) { throw "Session V borrowed-owner overlap ownership JSON expected exit 1, got $($OwnershipVBorrowOverlapJson.ExitCode)" }
  if (-not $OwnershipVBorrowOverlapJson.Output.Contains('"diagnostic_code": "H0802"')) { throw 'Session V borrowed-owner overlap ownership JSON is missing H0802' }
  if ($OwnershipVBorrowOverlapJson.Output.Contains('"diagnostic_code": "H0808"')) { throw 'Session V borrowed-owner overlap ownership JSON must not report H0808' }

  $ResourceVJson = Read-NativeOutput 'resource check Session V writable aliases JSON' $Hum @('resource-check', '--format', 'json', 'examples/probes/writable_field_aliases.hum')
  Assert-Json 'resource check Session V writable aliases JSON' $ResourceVJson
  if (-not $ResourceVJson.Contains('"status": "recognized_core_resources_checked_v0"')) { throw 'Session V resource output must pass' }
  if (-not $ResourceVJson.Contains('"blocking_issues": 0')) { throw 'Session V resource output must have zero blockers' }

  $CorePreviewVJson = Read-NativeOutput 'core preview Session V writable aliases JSON' $Hum @('core-preview', '--format', 'json', 'examples/probes/writable_field_aliases.hum')
  Assert-Json 'core preview Session V writable aliases JSON' $CorePreviewVJson
  if (-not $CorePreviewVJson.Contains('let alias_to_x = change point.x')) { throw 'Session V Core preview must preserve the alias surface' }
  if (-not $CorePreviewVJson.Contains('"blocked_statements": 0')) { throw 'Session V Core preview must have zero blocked statements' }

  $CoreLowerVJson = Read-NativeOutput 'core lower Session V writable aliases JSON' $Hum @('core-lower', '--format', 'json', 'examples/probes/writable_field_aliases.hum')
  Assert-Json 'core lower Session V writable aliases JSON' $CoreLowerVJson
  if (-not $CoreLowerVJson.Contains('"blocked_operations": 0')) { throw 'Session V Core lower must have zero blocked operations' }
  if (-not $CoreLowerVJson.Contains('"surface_text": "let alias_to_x = change point.x"')) { throw 'Session V Core lower must preserve the alias surface text' }

  $CoreVerifyVJson = Read-NativeOutput 'core verify Session V writable aliases JSON' $Hum @('core-verify', '--format', 'json', 'examples/probes/writable_field_aliases.hum')
  Assert-Json 'core verify Session V writable aliases JSON' $CoreVerifyVJson
  if (-not $CoreVerifyVJson.Contains('"failed_checks": 0')) { throw 'Session V Core verify must pass every check' }

  $GraphVJson = Read-NativeOutput 'graph Session V writable aliases JSON' $Hum @('graph', 'examples/probes/writable_field_aliases.hum')
  Assert-Json 'graph Session V writable aliases JSON' $GraphVJson
  if (-not $GraphVJson.Contains('"errors": 0')) { throw 'Session V graph must have zero errors' }
  if (-not $GraphVJson.Contains('"warnings": 0')) { throw 'Session V graph must have zero warnings' }

  $ResourceCheckJson = Read-NativeOutput 'resource check JSON' $Hum @('resource-check', '--format', 'json', 'fixtures/resource_check/simple_pass.hum')
  Assert-Json 'resource check JSON' $ResourceCheckJson
  if (-not $ResourceCheckJson.Contains('"schema": "hum.resource_check.v0"')) { throw 'resource check JSON is missing hum.resource_check.v0 schema' }
  if (-not $ResourceCheckJson.Contains('"status": "recognized_core_resources_checked_v0"')) { throw 'resource check JSON should pass for simple fixture' }
  if (-not $ResourceCheckJson.Contains('"mode": "recognized_core_resource_gate_v0"')) { throw 'resource check JSON is missing resource gate mode' }
  if (-not $ResourceCheckJson.Contains('"ownership_check_schema": "hum.ownership_check.v0"')) { throw 'resource check JSON is missing ownership-check dependency schema' }
  if (-not $ResourceCheckJson.Contains('"resource_report_schema": "hum.resource_report.v0"')) { throw 'resource check JSON is missing resource-report dependency schema' }
  if (-not $ResourceCheckJson.Contains('"blocking_issues": 0')) { throw 'resource check JSON should have zero blocking issues for simple fixture' }
  if (-not $ResourceCheckJson.Contains('"accepted_conservative_allocation_free_claim_v0"')) { throw 'resource check JSON is missing accepted allocation-free fact' }
  if (-not $ResourceCheckJson.Contains('"proof_ready": 0')) { throw 'resource check JSON must not claim proof readiness' }
  if (-not $ResourceCheckJson.Contains('"execution_ready": 0')) { throw 'resource check JSON must not claim execution readiness' }
  if (-not $ResourceCheckJson.Contains('"ir_ready": 0')) { throw 'resource check JSON must not claim IR readiness' }
  if (-not $ResourceCheckJson.Contains('no allocation-freedom proof')) { throw 'resource check JSON must keep allocation-proof non-claim' }
  if (-not $ResourceCheckJson.Contains('no memory-safety proof')) { throw 'resource check JSON must keep memory-safety non-claim' }

  $ProfileCheckJson = Read-NativeOutput 'profile check JSON' $Hum @('profile-check', '--format', 'json', 'fixtures/profile_check/simple_pass.hum')
  Assert-Json 'profile check JSON' $ProfileCheckJson
  if (-not $ProfileCheckJson.Contains('"schema": "hum.profile_check.v0"')) { throw 'profile check JSON is missing hum.profile_check.v0 schema' }
  if (-not $ProfileCheckJson.Contains('"status": "recognized_profile_policy_checked_v0"')) { throw 'profile check JSON should pass for simple fixture' }
  if (-not $ProfileCheckJson.Contains('"mode": "recognized_profile_policy_gate_v0"')) { throw 'profile check JSON is missing profile policy gate mode' }
  if (-not $ProfileCheckJson.Contains('"resource_check_schema": "hum.resource_check.v0"')) { throw 'profile check JSON is missing resource-check dependency schema' }
  if (-not $ProfileCheckJson.Contains('"runtime_profiles_schema": "hum.runtime_profiles.v0"')) { throw 'profile check JSON is missing runtime profiles dependency schema' }
  if (-not $ProfileCheckJson.Contains('"runtime_profile_mode": "contract_only_no_profile_enforcement"')) { throw 'profile check JSON must keep runtime profile catalog mode' }
  if (-not $ProfileCheckJson.Contains('"profile_id": "normal"')) { throw 'profile check JSON is missing accepted normal profile id' }
  if (-not $ProfileCheckJson.Contains('"accepted_normal_profile_policy_v0"')) { throw 'profile check JSON is missing accepted normal profile check' }
  if (-not $ProfileCheckJson.Contains('"blocking_issues": 0')) { throw 'profile check JSON should have zero blocking issues for simple fixture' }
  if (-not $ProfileCheckJson.Contains('"proof_ready": 0')) { throw 'profile check JSON must not claim proof readiness' }
  if (-not $ProfileCheckJson.Contains('"execution_ready": 0')) { throw 'profile check JSON must not claim execution readiness' }
  if (-not $ProfileCheckJson.Contains('"ir_ready": 0')) { throw 'profile check JSON must not claim IR readiness' }
  if (-not $ProfileCheckJson.Contains('no profile enforcement')) { throw 'profile check JSON must keep profile-enforcement non-claim' }
  if (-not $ProfileCheckJson.Contains('no certification claim')) { throw 'profile check JSON must keep certification non-claim' }

  $IrReadinessJson = Read-NativeOutput 'IR readiness JSON' $Hum @('ir-readiness', '--format', 'json', 'examples/reference_surface.hum')
  Assert-Json 'IR readiness JSON' $IrReadinessJson
  if (-not $IrReadinessJson.Contains('"schema": "hum.ir_readiness.v0"')) { throw 'IR readiness JSON is missing hum.ir_readiness.v0 schema' }
  if (-not $IrReadinessJson.Contains('"core_contract_schema": "hum.core_contract.v0"')) { throw 'IR readiness JSON is missing Core Hum contract schema' }
  if (-not $IrReadinessJson.Contains('"ir_contract_schema": "hum.ir_contract.v0"')) { throw 'IR readiness JSON is missing Hum IR contract schema' }
  if (-not $IrReadinessJson.Contains('"resolver"')) { throw 'IR readiness JSON is missing resolver summary' }
  if (-not $IrReadinessJson.Contains('"schema": "hum.resolve.v0"')) { throw 'IR readiness JSON is missing hum.resolve.v0 resolver schema' }
  if (-not $IrReadinessJson.Contains('"status": "checked_resolver_v0"')) { throw 'IR readiness JSON should include checked resolver status for reference fixture' }
  if (-not $IrReadinessJson.Contains('"mode": "source_analysis_only_no_type_or_borrow_check"')) { throw 'IR readiness JSON is missing resolver source-analysis mode' }
  if (-not $IrReadinessJson.Contains('"resolver_errors": 0')) { throw 'IR readiness JSON should have zero resolver errors for reference fixture' }
  if (-not $IrReadinessJson.Contains('"type_check"')) { throw 'IR readiness JSON is missing type_check summary' }
  if (-not $IrReadinessJson.Contains('"schema": "hum.type_check.v0"')) { throw 'IR readiness JSON is missing hum.type_check.v0 schema link' }
  if (-not $IrReadinessJson.Contains('"core_preview"')) { throw 'IR readiness JSON is missing core_preview summary' }
  if (-not $IrReadinessJson.Contains('"schema": "hum.core_preview.v0"')) { throw 'IR readiness JSON is missing hum.core_preview.v0 schema link' }
  if (-not $IrReadinessJson.Contains('"core_lower"')) { throw 'IR readiness JSON is missing core_lower summary' }
  if (-not $IrReadinessJson.Contains('"schema": "hum.core_lower.v0"')) { throw 'IR readiness JSON is missing hum.core_lower.v0 schema link' }
  if (-not $IrReadinessJson.Contains('"core_verify"')) { throw 'IR readiness JSON is missing core_verify summary' }
  if (-not $IrReadinessJson.Contains('"schema": "hum.core_verify.v0"')) { throw 'IR readiness JSON is missing hum.core_verify.v0 schema link' }
  if (-not $IrReadinessJson.Contains('"full_type_check"')) { throw 'IR readiness JSON is missing full_type_check summary' }
  if (-not $IrReadinessJson.Contains('"schema": "hum.full_type_check.v0"')) { throw 'IR readiness JSON is missing hum.full_type_check.v0 schema link' }
  if (-not $IrReadinessJson.Contains('"effect_check"')) { throw 'IR readiness JSON is missing effect_check summary' }
  if (-not $IrReadinessJson.Contains('"schema": "hum.effect_check.v0"')) { throw 'IR readiness JSON is missing hum.effect_check.v0 schema link' }
  if (-not $IrReadinessJson.Contains('"ownership_check"')) { throw 'IR readiness JSON is missing ownership_check summary' }
  if (-not $IrReadinessJson.Contains('"schema": "hum.ownership_check.v0"')) { throw 'IR readiness JSON is missing hum.ownership_check.v0 schema link' }
  if (-not $IrReadinessJson.Contains('"resource_check"')) { throw 'IR readiness JSON is missing resource_check summary' }
  if (-not $IrReadinessJson.Contains('"schema": "hum.resource_check.v0"')) { throw 'IR readiness JSON is missing hum.resource_check.v0 schema link' }
  if (-not $IrReadinessJson.Contains('"mode": "recognized_core_resource_gate_v0"')) { throw 'IR readiness JSON is missing resource-check gate mode' }
  if (-not $IrReadinessJson.Contains('"profile_check"')) { throw 'IR readiness JSON is missing profile_check summary' }
  if (-not $IrReadinessJson.Contains('"schema": "hum.profile_check.v0"')) { throw 'IR readiness JSON is missing hum.profile_check.v0 schema link' }
  if (-not $IrReadinessJson.Contains('"mode": "recognized_profile_policy_gate_v0"')) { throw 'IR readiness JSON is missing profile-check gate mode' }
  if (-not $IrReadinessJson.Contains('"mode": "non_executing_artifact_invariant_check_v0"')) { throw 'IR readiness JSON is missing core verify mode' }
  if (-not $IrReadinessJson.Contains('"status": "unverified_core_artifact_v0"')) { throw 'IR readiness JSON is missing unverified core lower status' }
  if (-not $IrReadinessJson.Contains('"typed_expression_previews": 2')) { throw 'IR readiness JSON is missing core preview typed expression count' }
  if (-not $IrReadinessJson.Contains('"status": "declaration_annotations_and_trivial_returns_checked_v0"')) { throw 'IR readiness JSON should include clean type-check status for reference fixture' }
  if (-not $IrReadinessJson.Contains('"type_errors": 0')) { throw 'IR readiness JSON should have zero type errors for reference fixture' }
  if (-not $IrReadinessJson.Contains('"unknown_type_references": 0')) { throw 'IR readiness JSON should have zero unknown type refs for reference fixture' }
  if (-not $IrReadinessJson.Contains('"checked_returns"')) { throw 'IR readiness JSON is missing type-check return counters' }
  if (-not $IrReadinessJson.Contains('"trivial_return_checks_v0"')) { throw 'IR readiness JSON is missing trivial return fact' }
  if (-not $IrReadinessJson.Contains('"type_check_summary_v0"')) { throw 'IR readiness JSON is missing type check summary fact' }
  if (-not $IrReadinessJson.Contains('"core_preview_summary_v0"')) { throw 'IR readiness JSON is missing core preview summary fact' }
  if (-not $IrReadinessJson.Contains('"core_lower_summary_v0"')) { throw 'IR readiness JSON is missing core lower summary fact' }
  if (-not $IrReadinessJson.Contains('"core_verify_summary_v0"')) { throw 'IR readiness JSON is missing core verify summary fact' }
  if (-not $IrReadinessJson.Contains('"full_type_check_summary_v0"')) { throw 'IR readiness JSON is missing full type check summary fact' }
  if (-not $IrReadinessJson.Contains('"effect_check_summary_v0"')) { throw 'IR readiness JSON is missing effect check summary fact' }
  if (-not $IrReadinessJson.Contains('"ownership_check_summary_v0"')) { throw 'IR readiness JSON is missing ownership check summary fact' }
  if (-not $IrReadinessJson.Contains('"resource_check_summary_v0"')) { throw 'IR readiness JSON is missing resource check summary fact' }
  if (-not $IrReadinessJson.Contains('"profile_check_summary_v0"')) { throw 'IR readiness JSON is missing profile check summary fact' }
  if (-not $IrReadinessJson.Contains('"unverified_core_artifact_rows_v0"')) { throw 'IR readiness JSON is missing unverified core artifact row fact' }
  if (-not $IrReadinessJson.Contains('"verified_core_artifact_rows_v0"')) { throw 'IR readiness JSON is missing verified core artifact row fact' }
  if (-not $IrReadinessJson.Contains('"checked_return_expression_type_slots_v0"')) { throw 'IR readiness JSON is missing checked return expression slot fact' }
  if (-not $IrReadinessJson.Contains('"name": "resolve"')) { throw 'IR readiness JSON is missing resolve pass status' }
  if (-not $IrReadinessJson.Contains('"checked_report_available"')) { throw 'IR readiness JSON is missing checked resolver pass availability' }
  if (-not $IrReadinessJson.Contains('"resolver_summary_v0"')) { throw 'IR readiness JSON is missing resolver summary fact' }
  if (-not $IrReadinessJson.Contains('"ready_for_ir": 0')) { throw 'IR readiness JSON must not claim IR readiness yet' }
  if (-not $IrReadinessJson.Contains('"body_grammar"')) { throw 'IR readiness JSON is missing body_grammar facts' }
  if (-not $IrReadinessJson.Contains('"name": "core_preview"')) { throw 'IR readiness JSON is missing core_preview pass status' }
  if (-not $IrReadinessJson.Contains('"body_grammar_partial_v0"')) { throw 'IR readiness JSON is missing partial body grammar fact' }
  if (-not $IrReadinessJson.Contains('"body_grammar_unsupported_lines"')) { throw 'IR readiness JSON is missing body grammar unsupported count' }
  if (-not $IrReadinessJson.Contains('"surface_save_requires_store_lowering"')) { throw 'IR readiness JSON is missing store save lowering blocker' }
  if (-not $IrReadinessJson.Contains('"core_lowering"')) { throw 'IR readiness JSON is missing core_lowering pass status' }
  if (-not $IrReadinessJson.Contains('"core_verify"')) { throw 'IR readiness JSON is missing core_verify pass status' }
  if (-not $IrReadinessJson.Contains('"blocked_by_full_type_check_errors"')) { throw 'IR readiness JSON is missing full type check blocker status' }
  if (-not $IrReadinessJson.Contains('"declaration_and_trivial_return_check_available"')) { throw 'IR readiness JSON is missing type-check pass availability' }
  if (-not $IrReadinessJson.Contains('"full_type_check"')) { throw 'IR readiness JSON is missing full_type_check blocker' }
  if (-not $IrReadinessJson.Contains('"full_type_check_errors"')) { throw 'IR readiness JSON is missing full type-check blocker reason' }
  if (-not $IrReadinessJson.Contains('"recognized_core_effect_gate_available_v0"')) { throw 'IR readiness JSON is missing effect-check pass availability' }
  if (-not $IrReadinessJson.Contains('"recognized_core_ownership_gate_available_v0"')) { throw 'IR readiness JSON is missing ownership-check pass availability' }
  if (-not $IrReadinessJson.Contains('"recognized_core_resource_gate_available_v0"')) { throw 'IR readiness JSON is missing resource-check pass availability' }
  if (-not $IrReadinessJson.Contains('"recognized_core_profile_gate_available_v0"')) { throw 'IR readiness JSON is missing profile-check pass availability' }
  if ($IrReadinessJson.Contains('"allocation_resource_check_not_implemented"')) { throw 'IR readiness JSON should not report resource check as not implemented' }
  if ($IrReadinessJson.Contains('"profile_check_not_implemented"')) { throw 'IR readiness JSON should not report profile check as not implemented' }
  if (-not $IrReadinessJson.Contains('"implemented_canonical_minimal_add_backend_input_v0"')) { throw 'IR readiness JSON is missing implemented IR verifier status' }
  if (-not $IrReadinessJson.Contains('"no IR emission"')) { throw 'IR readiness JSON must keep V0 non-emission claim' }
  $Wo22ReadinessJson = Read-NativeOutput 'Work Order 22 canonical verified readiness' $Hum @('ir-readiness', '--format', 'json', 'examples/core/minimal_add.hum')
  $Wo22Readiness = $Wo22ReadinessJson | ConvertFrom-Json
  if ($Wo22Readiness.summary.ir_ready -ne 1 -or $Wo22Readiness.summary.ready_for_ir -ne 1 -or $Wo22Readiness.summary.backend_ready -ne 0) { throw 'Work Order 22 readiness summary must be exactly 1/1/0' }
  $Wo22Candidate = @($Wo22Readiness.lowering_candidates)
  if ($Wo22Candidate.Count -ne 1 -or $Wo22Candidate[0].status -cne 'ready_for_ir_with_verified_backend_input_v0' -or @($Wo22Candidate[0].backend_blocking_reasons).Count -ne 1 -or $Wo22Candidate[0].backend_blocking_reasons[0] -cne 'explicit_backend_probe_required' -or @($Wo22Candidate[0].backend_blocking_reasons | Where-Object { $_ -ceq 'backend_adapter_not_implemented' }).Count -ne 0) { throw 'Work Order 22 verified candidate boundary drifted' }

  $MathOutDir = Join-Path (Join-Path $RepoRoot 'target') ('hum-math-obligations-smoke-' + [System.Guid]::NewGuid().ToString('N'))
  Invoke-Native 'math obligations out-dir' $Hum @('math-obligations', '--out-dir', $MathOutDir, 'examples/control_flow.hum')
  $MathFiles = @(Get-ChildItem -LiteralPath $MathOutDir -Filter '*.json' -File)
  if ($MathFiles.Count -lt 1) { throw 'math obligations out-dir wrote no JSON files' }

  Invoke-Native 'reference fixture coverage smoke' $Hum @('test-skeletons', 'examples/reference_surface.hum')

  $GraphJson = Read-NativeOutput 'reference fixture graph JSON' $Hum @('graph', 'examples/reference_surface.hum')
  Assert-Json 'reference fixture graph JSON' $GraphJson
  $Graph = $GraphJson | ConvertFrom-Json
  if (-not $GraphJson.Contains('"folding_ranges"')) { throw 'reference fixture graph JSON is missing folding_ranges' }
  if (-not $GraphJson.Contains('"symbols"')) { throw 'reference fixture graph JSON is missing symbols' }
  if (-not $GraphJson.Contains('"portability"')) { throw 'reference fixture graph JSON is missing portability reservation' }
  if (-not $GraphJson.Contains('"status": "reserved_v0"')) { throw 'reference fixture graph JSON is missing reserved portability status' }
  if (-not $GraphJson.Contains('"mode": "source_analysis_only_no_target_selection"')) { throw 'reference fixture graph JSON must not select a target in V0' }
  if (-not $GraphJson.Contains('"target_facts_schema": "hum.target_facts.v0"')) { throw 'reference fixture graph JSON is missing target facts schema link' }
  if (-not $GraphJson.Contains('"target_fact_record_schema": "hum.target_fact_record.v0"')) { throw 'reference fixture graph JSON is missing target fact record schema link' }
  if (-not $GraphJson.Contains('"target_fact_records": ["wasm32-wasi-preview1"]')) { throw 'reference fixture graph JSON is missing source-declared target fact record' }
  if (-not $GraphJson.Contains('"required_capability_families": ["os.clock", "os.filesystem"]')) { throw 'reference fixture graph JSON is missing source-declared required capability families' }
  if (-not $GraphJson.Contains('"denied_capability_families": ["os.network"]')) { throw 'reference fixture graph JSON is missing source-declared denied capability family' }
  if (-not $GraphJson.Contains('"unavailable_capability_families": []')) { throw 'reference fixture graph JSON should have no unavailable capability families' }
  if (-not $GraphJson.Contains('"source_target_declarations"')) { throw 'reference fixture graph JSON is missing source target declarations' }
  if (-not $GraphJson.Contains('"status": "declared_not_enforced_v0"')) { throw 'reference fixture graph JSON must mark source target declarations unenforced' }
  if (-not $GraphJson.Contains('"source_section": "targets"')) { throw 'reference fixture graph JSON is missing targets source section links' }
  if (-not $GraphJson.Contains('"no target selected"')) { throw 'reference fixture graph JSON must keep portability non-claim' }
  Assert-ReferenceEvidenceCoverage $Graph

  $GraphParameterViewJson = Read-NativeOutput 'Session L parameter returned-view graph JSON' $Hum @('graph', 'fixtures/ownership_check/session_l_return_parameter_view_pass.hum')
  Assert-Json 'Session L parameter returned-view graph JSON' $GraphParameterViewJson
  if (-not $GraphParameterViewJson.Contains('"return_dependencies"')) { throw 'Session L graph JSON is missing return_dependencies' }
  if (-not $GraphParameterViewJson.Contains('"source": "text"')) { throw 'Session L graph JSON is missing returned-view source text' }
  if (-not $GraphParameterViewJson.Contains('"status": "declared_return_dependency_parameter_v0"')) { throw 'Session L graph JSON is missing returned-view parameter status' }

  $GraphFirstWordJson = Read-NativeOutput 'Session N first_word graph JSON' $Hum @('graph', 'examples/probes/first_word.hum')
  Assert-Json 'Session N first_word graph JSON' $GraphFirstWordJson
  if (-not $GraphFirstWordJson.Contains('"return_dependencies"')) { throw 'Session N graph JSON is missing return_dependencies' }
  if (-not $GraphFirstWordJson.Contains('"source": "text"')) { throw 'Session N graph JSON is missing returned-view source text' }
  if (-not $GraphFirstWordJson.Contains('"status": "declared_return_dependency_parameter_v0"')) { throw 'Session N graph JSON is missing returned-view parameter status' }
  if (-not $GraphFirstWordJson.Contains('slice_until(text, \" \"')) { throw 'Session N graph JSON is missing slice_until body evidence' }
  Invoke-RepoScript 'editor fixture recovery' 'check_editor_fixtures.ps1' @($Hum)

  $SyntaxJson = Read-NativeOutput 'syntax surface JSON' $Hum @('syntax')
  Assert-Json 'syntax surface JSON' $SyntaxJson
  if (-not $SyntaxJson.Contains('"section_catalog"')) { throw 'syntax surface JSON is missing section_catalog' }
  if (-not $SyntaxJson.Contains('"targets"')) { throw 'syntax surface JSON is missing targets section' }
  if (-not $SyntaxJson.Contains('"hover"')) { throw 'syntax surface JSON is missing hover metadata' }
  if (-not $SyntaxJson.Contains('"semantic_tokens"')) { throw 'syntax surface JSON is missing semantic_tokens' }
  if (-not $SyntaxJson.Contains('"token_types"')) { throw 'syntax surface JSON is missing semantic token types' }
  if (-not $SyntaxJson.Contains('"parameter_permission_modes": ["borrow", "change", "consume"]')) { throw 'syntax surface JSON is missing parameter permission modes' }
  if (-not $SyntaxJson.Contains('"writable_field_alias_form": "let <alias> = change <owner>.<field>"')) { throw 'syntax surface JSON is missing writable field alias form' }
  if (-not $SyntaxJson.Contains('"source": "writable_field_alias_permission"')) { throw 'syntax surface JSON is missing writable field alias semantic token role' }

  $TextMateJson = Read-NativeOutput 'TextMate grammar JSON' $Hum @('syntax', '--format', 'textmate')
  Assert-Json 'TextMate grammar JSON' $TextMateJson
  if (-not $TextMateJson.Contains('storage.modifier.writable-field-alias.hum')) { throw 'TextMate grammar JSON is missing writable field alias rule' }
  Assert-TextMateSnapshot $TextMateJson
  Assert-ReadmeHumExamplesMatch
  Assert-SessionASurfaceRules

  Invoke-Native 'git diff --check' $Git @('-c', "safe.directory=$GitRepoRoot", '-C', $GitRepoRoot, 'diff', '--check')
  Invoke-Native 'git diff --cached --check' $Git @('-c', "safe.directory=$GitRepoRoot", '-C', $GitRepoRoot, 'diff', '--cached', '--check')

  $DecisionIndex = [System.IO.File]::ReadAllText((Join-Path (Join-Path $RepoRoot 'docs') 'decisions\README.md'))
  if (-not $DecisionIndex.Contains('0009-adopt-formal-readability-not-english-mimicry.md')) { throw 'decision index is missing formal readability ADR' }
  if (-not $DecisionIndex.Contains('0010-adopt-explicit-state-model.md')) { throw 'decision index is missing explicit state model ADR' }
  if (-not $DecisionIndex.Contains('0011-add-checked-resolver-before-execution.md')) { throw 'decision index is missing checked resolver ADR' }
  $ArchitectureText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'docs\ARCHITECTURE.md'))
  if (-not $ArchitectureText.Contains('Formal-readability doctrine')) { throw 'architecture is missing formal-readability doctrine' }
  if (-not $ArchitectureText.Contains('Debuggability doctrine')) { throw 'architecture is missing debuggability doctrine' }
  if (-not $ArchitectureText.Contains('State-management doctrine')) { throw 'architecture is missing state-management doctrine' }
  if (-not $ArchitectureText.Contains('Resolution doctrine')) { throw 'architecture is missing resolution doctrine' }
  if (-not $ArchitectureText.Contains('STATE_MODEL.md')) { throw 'architecture is missing state model link' }
  if (-not $ArchitectureText.Contains('HUM_RESOLVE_SCHEMA.md')) { throw 'architecture is missing resolve schema link' }
  if (-not $ArchitectureText.Contains('HUM_CORE_LOWER_SCHEMA.md')) { throw 'architecture is missing core lower schema link' }
  if (-not $ArchitectureText.Contains('HUM_CORE_VERIFY_SCHEMA.md')) { throw 'architecture is missing core verify schema link' }
  if (-not $ArchitectureText.Contains('HUM_RESOURCE_CHECK_SCHEMA.md')) { throw 'architecture is missing resource check schema link' }
  if (-not $ArchitectureText.Contains('HUM_PROFILE_CHECK_SCHEMA.md')) { throw 'architecture is missing profile check schema link' }
  if (-not $ArchitectureText.Contains('recognized_core_resource_gate_available_v0')) { throw 'architecture is missing current resource-check gate' }
  if (-not $ArchitectureText.Contains('recognized_core_profile_gate_available_v0')) { throw 'architecture is missing current profile-check gate' }
  if (-not $ArchitectureText.Contains('PORTABILITY_BOUNDARY_MODEL.md')) { throw 'architecture is missing portability boundary model link' }
  $LanguageReferenceText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'docs\LANGUAGE_REFERENCE.md'))
  if (-not $LanguageReferenceText.Contains('traditional language reference spine')) { throw 'language reference is missing reference spine marker' }
  if (-not $LanguageReferenceText.Contains('PORTABILITY_BOUNDARY_MODEL.md')) { throw 'language reference is missing portability boundary link' }
  if (-not $LanguageReferenceText.Contains('STATE_MODEL.md')) { throw 'language reference is missing state model link' }
  if (-not $LanguageReferenceText.Contains('HUM_RESOLVE_SCHEMA.md')) { throw 'language reference is missing resolve schema link' }
  if (-not $LanguageReferenceText.Contains('HUM_RESOURCE_CHECK_SCHEMA.md')) { throw 'language reference is missing resource check schema link' }
  if (-not $LanguageReferenceText.Contains('HUM_PROFILE_CHECK_SCHEMA.md')) { throw 'language reference is missing profile check schema link' }
  if (-not $LanguageReferenceText.Contains('hum resource-check --format json')) { throw 'language reference is missing resource-check command' }
  if (-not $LanguageReferenceText.Contains('hum profile-check --format json')) { throw 'language reference is missing profile-check command' }
  if (-not $LanguageReferenceText.Contains('hum state-model --format json')) { throw 'language reference is missing state-model command' }
  if (-not $LanguageReferenceText.Contains('hum resolve --format json')) { throw 'language reference is missing resolve command' }
  if (-not $LanguageReferenceText.Contains('H1205')) { throw 'language reference is missing target declaration diagnostics' }
  $PortabilityBoundaryText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'docs\PORTABILITY_BOUNDARY_MODEL.md'))
  if (-not $PortabilityBoundaryText.Contains('Hum Portability Boundary Model')) { throw 'portability boundary model is missing title' }
  if (-not $PortabilityBoundaryText.Contains('Absence Is A First-Class Case')) { throw 'portability boundary model is missing absence rule' }
  if (-not $PortabilityBoundaryText.Contains('Artifact Evidence')) { throw 'portability boundary model is missing artifact evidence rule' }
  if (-not $PortabilityBoundaryText.Contains('TARGET_FACTS_SCHEMA.md')) { throw 'portability boundary model is missing target facts schema link' }
  $SemanticGraphSchemaText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'docs\SEMANTIC_GRAPH_SCHEMA.md'))
  if (-not $SemanticGraphSchemaText.Contains('"portability": {}')) { throw 'semantic graph schema doc is missing portability top-level shape' }
  if (-not $SemanticGraphSchemaText.Contains('source_analysis_only_no_target_selection')) { throw 'semantic graph schema doc is missing source-analysis portability mode' }
  if (-not $SemanticGraphSchemaText.Contains('target_facts_schema')) { throw 'semantic graph schema doc is missing target_facts_schema field' }
  if (-not $SemanticGraphSchemaText.Contains('target_fact_record_schema')) { throw 'semantic graph schema doc is missing target_fact_record_schema field' }
  if (-not $SemanticGraphSchemaText.Contains('reserved_v0')) { throw 'semantic graph schema doc is missing reserved portability status' }
  if (-not $SemanticGraphSchemaText.Contains('declared_not_enforced_v0')) { throw 'semantic graph schema doc is missing source target declaration status' }
  if (-not $SemanticGraphSchemaText.Contains('unavailable_capability_families')) { throw 'semantic graph schema doc is missing unavailable capability families' }
  $TargetFactsSchemaText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'docs\TARGET_FACTS_SCHEMA.md'))
  if (-not $TargetFactsSchemaText.Contains('hum.target_facts.v0')) { throw 'target facts schema doc is missing hum.target_facts.v0' }
  if (-not $TargetFactsSchemaText.Contains('hum.target_fact_record.v0')) { throw 'target facts schema doc is missing hum.target_fact_record.v0' }
  if (-not $TargetFactsSchemaText.Contains('contract_only_no_host_probe')) { throw 'target facts schema doc is missing no-probe mode' }
  if (-not $TargetFactsSchemaText.Contains('unknown_fails_closed')) { throw 'target facts schema doc is missing fail-closed policy' }
  if (-not $TargetFactsSchemaText.Contains('../fixtures/target_facts')) { throw 'target facts schema doc is missing fixture link' }
  if (-not $TargetFactsSchemaText.Contains('Semantic Graph Link')) { throw 'target facts schema doc is missing semantic graph link section' }
  if (-not $TargetFactsSchemaText.Contains('targets:')) { throw 'target facts schema doc is missing targets section link' }
  if (-not $TargetFactsSchemaText.Contains('H1205')) { throw 'target facts schema doc is missing target declaration diagnostics' }
  $DebugDoctrineText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'docs\DEBUGGABILITY_DOCTRINE.md'))
  if (-not $DebugDoctrineText.Contains('hum.debug_info.v0')) { throw 'debuggability doctrine is missing debug info schema direction' }
  if (-not $DebugDoctrineText.Contains('faster and clearer than adding `printf`')) { throw 'debuggability doctrine is missing debugger speed rule' }
  if (-not $DebugDoctrineText.Contains('type-attached visualizers')) { throw 'debuggability doctrine is missing type-attached visualizer rule' }
  if (-not $DebugDoctrineText.Contains('debug probe sites')) { throw 'debuggability doctrine is missing debug probe site rule' }
  if (-not $DebugDoctrineText.Contains('DEBUG_INFO_AND_VISUALIZER_MODEL.md')) { throw 'debuggability doctrine is missing debug info model link' }
  $DebugInfoModelText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'docs\DEBUG_INFO_AND_VISUALIZER_MODEL.md'))
  if (-not $DebugInfoModelText.Contains('Target schema: `hum.debug_info.v0`')) { throw 'debug info model is missing target schema' }
  if (-not $DebugInfoModelText.Contains('many-to-many provenance')) { throw 'debug info model is missing source-map provenance rule' }
  if (-not $DebugInfoModelText.Contains('Probe sites unify')) { throw 'debug info model is missing probe-site model' }
  if (-not $DebugInfoModelText.Contains('Visualizers must be reversible')) { throw 'debug info model is missing reversible visualizer rule' }
  if (-not $DebugInfoModelText.Contains('Native DWARF and PDB are compatibility targets')) { throw 'debug info model is missing native debug bridge rule' }
  $ResearchMapText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'docs\RESEARCH_MAP_2026.md'))
  if (-not $ResearchMapText.Contains('2026-07-07-rad-debugger-lessons.md')) { throw 'research map is missing RAD Debugger lessons' }
  if (-not $ResearchMapText.Contains('DEBUG_INFO_AND_VISUALIZER_MODEL.md')) { throw 'research map is missing debug info model gate' }
  if (-not $ResearchMapText.Contains('2026-07-07-bellard-systems-lessons.md')) { throw 'research map is missing Bellard systems lessons' }
  $BellardResearchText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'docs\research\2026-07-07-bellard-systems-lessons.md'))
  if (-not $BellardResearchText.Contains('Bellard Test For Hum')) { throw 'Bellard research note is missing Bellard Test' }
  if (-not $BellardResearchText.Contains('footprint')) { throw 'Bellard research note is missing footprint pressure' }
  if (-not $BellardResearchText.Contains('deterministic artifacts')) { throw 'Bellard research note is missing deterministic artifact rule' }
  $RuntimeProfilesText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'docs\RUNTIME_PROFILES.md'))
  if (-not $RuntimeProfilesText.Contains('footprint constrained')) { throw 'runtime profiles are missing footprint constrained profile' }
  if (-not $RuntimeProfilesText.Contains('hum.runtime_profiles.v0')) { throw 'runtime profiles doc is missing runtime profiles schema' }
  if (-not $RuntimeProfilesText.Contains('contract_only_no_profile_enforcement')) { throw 'runtime profiles doc is missing contract-only mode' }
  if (-not $RuntimeProfilesText.Contains('HUM_RUNTIME_PROFILES_SCHEMA.md')) { throw 'runtime profiles doc is missing schema link' }
  $RuntimeProfilesSchemaText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'docs\HUM_RUNTIME_PROFILES_SCHEMA.md'))
  if (-not $RuntimeProfilesSchemaText.Contains('hum.runtime_profiles.v0')) { throw 'runtime profile schema doc is missing catalog schema' }
  if (-not $RuntimeProfilesSchemaText.Contains('hum.runtime_profile.v0')) { throw 'runtime profile schema doc is missing entry schema' }
  if (-not $RuntimeProfilesSchemaText.Contains('contract_only_no_profile_enforcement')) { throw 'runtime profile schema doc is missing contract-only mode' }
  if (-not $RuntimeProfilesSchemaText.Contains('HUM_PROFILE_CHECK_SCHEMA.md')) { throw 'runtime profile schema doc is missing profile check schema link' }
  $StateModelText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'docs\STATE_MODEL.md'))
  if (-not $StateModelText.Contains('Hum State Model')) { throw 'state model doc is missing title' }
  if (-not $StateModelText.Contains('hum.state_model.v0')) { throw 'state model doc is missing state model schema' }
  if (-not $StateModelText.Contains('contract_only_partial_declared_mutation_check')) { throw 'state model doc is missing contract-only mode' }
  if (-not $StateModelText.Contains('No new Hum feature is allowed to hide state')) { throw 'state model doc is missing brutal state rule' }
  if (-not $StateModelText.Contains('hum resolve --format json')) { throw 'state model doc is missing resolver link' }
  $ResolveSchemaText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'docs\HUM_RESOLVE_SCHEMA.md'))
  if (-not $ResolveSchemaText.Contains('hum.resolve.v0')) { throw 'resolve schema doc is missing hum.resolve.v0' }
  if (-not $ResolveSchemaText.Contains('source_analysis_only_no_type_or_borrow_check')) { throw 'resolve schema doc is missing source-analysis mode' }
  if (-not $ResolveSchemaText.Contains('H0604')) { throw 'resolve schema doc is missing resolver diagnostics' }
  if (-not $ResolveSchemaText.Contains('blocked_by_resolver_errors')) { throw 'resolve schema doc is missing IR readiness link' }
  $TypeEnvSchemaText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'docs\HUM_TYPE_ENV_SCHEMA.md'))
  if (-not $TypeEnvSchemaText.Contains('hum.type_env.v0')) { throw 'type environment schema doc is missing hum.type_env.v0' }
  if (-not $TypeEnvSchemaText.Contains('declaration_inventory_no_type_check')) { throw 'type environment schema doc is missing no-type-check mode' }
  if (-not $TypeEnvSchemaText.Contains('unknown_type_name_v0')) { throw 'type environment schema doc is missing unknown type status' }
  $TypeCheckSchemaText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'docs\HUM_TYPE_CHECK_SCHEMA.md'))
  if (-not $TypeCheckSchemaText.Contains('hum.type_check.v0')) { throw 'type check schema doc is missing hum.type_check.v0' }
  if (-not $TypeCheckSchemaText.Contains('declaration_annotation_and_trivial_return_check_v0')) { throw 'type check schema doc is missing declaration-and-return mode' }
  if (-not $TypeCheckSchemaText.Contains('H0605')) { throw 'type check schema doc is missing H0605' }
  if (-not $TypeCheckSchemaText.Contains('H0606')) { throw 'type check schema doc is missing H0606' }
  if (-not $TypeCheckSchemaText.Contains('checked_returns')) { throw 'type check schema doc is missing checked_returns' }
  $IrReadinessSchemaText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'docs\HUM_IR_READINESS_SCHEMA.md'))
  if (-not $IrReadinessSchemaText.Contains('hum.resolve.v0')) { throw 'IR readiness schema doc is missing resolver schema link' }
  if (-not $IrReadinessSchemaText.Contains('checked_resolver_errors')) { throw 'IR readiness schema doc is missing resolver blocker' }
  if (-not $IrReadinessSchemaText.Contains('hum.type_check.v0')) { throw 'IR readiness schema doc is missing type-check schema link' }
  if (-not $IrReadinessSchemaText.Contains('hum.core_preview.v0')) { throw 'IR readiness schema doc is missing core-preview schema link' }
  if (-not $IrReadinessSchemaText.Contains('hum.core_lower.v0')) { throw 'IR readiness schema doc is missing core-lower schema link' }
  if (-not $IrReadinessSchemaText.Contains('hum.core_verify.v0')) { throw 'IR readiness schema doc is missing core-verify schema link' }
  if (-not $IrReadinessSchemaText.Contains('hum.full_type_check.v0')) { throw 'IR readiness schema doc is missing full type-check schema link' }
  if (-not $IrReadinessSchemaText.Contains('hum.effect_check.v0')) { throw 'IR readiness schema doc is missing effect-check schema link' }
  if (-not $IrReadinessSchemaText.Contains('hum.ownership_check.v0')) { throw 'IR readiness schema doc is missing ownership-check schema link' }
  if (-not $IrReadinessSchemaText.Contains('hum.resource_check.v0')) { throw 'IR readiness schema doc is missing resource-check schema link' }
  if (-not $IrReadinessSchemaText.Contains('hum.profile_check.v0')) { throw 'IR readiness schema doc is missing profile-check schema link' }
  if (-not $IrReadinessSchemaText.Contains('blocked_by_full_type_check_errors')) { throw 'IR readiness schema doc is missing full type-check blocker' }
  if (-not $IrReadinessSchemaText.Contains('blocked_by_effect_check_errors')) { throw 'IR readiness schema doc is missing effect-check blocker' }
  if (-not $IrReadinessSchemaText.Contains('blocked_by_ownership_check_errors')) { throw 'IR readiness schema doc is missing ownership-check blocker' }
  if (-not $IrReadinessSchemaText.Contains('blocked_by_resource_check_errors')) { throw 'IR readiness schema doc is missing resource-check blocker' }
  if (-not $IrReadinessSchemaText.Contains('blocked_by_profile_check_errors')) { throw 'IR readiness schema doc is missing profile-check blocker' }
  if (-not $IrReadinessSchemaText.Contains('blocked_before_ir_verify')) { throw 'IR readiness schema doc is missing before-IR-verifier blocker' }
  if (-not $IrReadinessSchemaText.Contains('resource_check_summary_v0')) { throw 'IR readiness schema doc is missing resource check summary fact' }
  if (-not $IrReadinessSchemaText.Contains('profile_check_summary_v0')) { throw 'IR readiness schema doc is missing profile check summary fact' }
  if (-not $IrReadinessSchemaText.Contains('recognized_core_resource_gate_available_v0')) { throw 'IR readiness schema doc is missing resource-check pass status' }
  if (-not $IrReadinessSchemaText.Contains('recognized_core_profile_gate_available_v0')) { throw 'IR readiness schema doc is missing profile-check pass status' }
  if ($IrReadinessSchemaText.Contains('allocation_resource_check_not_implemented')) { throw 'IR readiness schema doc should not call resource check not implemented' }
  if ($IrReadinessSchemaText.Contains('profile_check_not_implemented')) { throw 'IR readiness schema doc should not call profile check not implemented' }
  if (-not $IrReadinessSchemaText.Contains('unverified_core_artifact_rows_v0')) { throw 'IR readiness schema doc is missing unverified core artifact row fact' }
  if (-not $IrReadinessSchemaText.Contains('core_verify')) { throw 'IR readiness schema doc is missing core_verify pass' }
  if (-not $IrReadinessSchemaText.Contains('verified_core_artifact_rows_v0')) { throw 'IR readiness schema doc is missing verified core artifact row fact' }
  if (-not $IrReadinessSchemaText.Contains('checked_return_expression_type_slots_v0')) { throw 'IR readiness schema doc is missing checked return expression slot fact' }
  if (-not $IrReadinessSchemaText.Contains('blocked_by_type_errors')) { throw 'IR readiness schema doc is missing type-error blocker' }
  if (-not $IrReadinessSchemaText.Contains('declaration_and_trivial_return_check_available')) { throw 'IR readiness schema doc is missing type-check pass status' }
  $ArchitectureText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'docs\ARCHITECTURE.md'))
  if (-not $ArchitectureText.Contains('Current Compiler Spine')) { throw 'architecture doc is missing current compiler spine' }
  if (-not $ArchitectureText.Contains('recognized_core_body_type_gate_available_v0')) { throw 'architecture doc is missing current full type-check gate' }
  Assert-Wo22ActivePolicySection 'README.md' '## Bootstrap Compiler' @('\bRust bootstrap denies unsafe code by default\b', '\bWO22 Unit B permits exactly one reviewed\b(?=[^.]*\bunsafe JIT invocation boundary\b)', '\bfive exactly pinned Cranelift dependencies\b', '\bgrants no broader unsafe-code or dependency allowance\b')
  Assert-Wo22ActivePolicySection 'docs/ARCHITECTURE.md' '#### Current Compiler Spine' @('\bmain crate denies unsafe code by default\b', '\bWO22 Unit B\b', '\bsingle reviewed JIT invocation boundary\b')
  Assert-Wo22ActivePolicySection 'docs/BOOTSTRAP_COMPILER.md' '## Bootstrap Rules' @('\bzero-third-party rule intentionally kept the immature compiler trust root small\b', '\bWO22 graduates it only for native code generation\b', '\bexactly five pinned direct Cranelift\b', '\bcranelift-codegen\b', '\bcranelift-frontend\b', '\bcranelift-jit\b', '\bcranelift-module\b', '\bcranelift-native\b', '\blocked transitive dependency graph\b', '\bHum retains\b(?=[^.]*\blanguage semantics\b)(?=[^.]*\bverification\b)(?=[^.]*\bcapability authority\b)(?=[^.]*\bbackend admission\b)', '\bCranelift is bounded and replaceable\b', '\bno removal or undecided LLVM migration is promised\b', '#!\[deny\(unsafe_code\)\]', '\bWO22 Unit B allows exactly one reviewed, local exception\b(?=[^.]*\bJIT code\b)', '\bNo broader\b(?=[^.]*\bdependency\b)(?=[^.]*\bunsafe\b)(?=[^.]*\bFFI\b)(?=[^.]*\bbackend\b)(?=[^.]*\bbuild-script\b)(?=[^.]*\bproc-macro\b)(?=[^.]*\bhidden-generation\b)(?=[^.]*\bsource-language unsafe\b)[^.]*\bpermission follows\b')
  Assert-Wo22ActivePolicySection 'docs/UNSAFE_POLICY.md' '## First Implementation Slice' @('#!\[deny\(unsafe_code\)\]', '\bWO22 Unit B permits exactly one reviewed, locally allowed JIT invocation boundary\b', '\bdoes not change Hum''s source-language unsafe policy\b', '\bgrants no broader\b(?=[^.]*\bunsafe\b)(?=[^.]*\bdependency\b)(?=[^.]*\bFFI\b)(?=[^.]*\bbackend\b)(?=[^.]*\bbuild-script\b)(?=[^.]*\bproc-macro\b)(?=[^.]*\bhidden-generation\b)(?=[^.]*\bsource-language authority\b)')
  Assert-Wo22ActivePolicySection 'docs/decisions/0002-use-rust-bootstrap-until-self-hosting.md' '### WO22 Unit B Amendment' @('\bWO22 preserves that small-trust-root rule as history and narrowly graduates\b(?=[^.]*\bnative code generation\b)', '\bExactly five pinned direct Cranelift\b', '\bcranelift-codegen\b', '\bcranelift-frontend\b', '\bcranelift-jit\b', '\bcranelift-module\b', '\bcranelift-native\b', '\blocked transitive graph\b', '\bHum retains\b(?=[^.]*\blanguage semantics\b)(?=[^.]*\bverification\b)(?=[^.]*\bcapability authority\b)(?=[^.]*\bbackend admission\b)', '\bCranelift is bounded and replaceable\b', '\bpromises neither its removal nor an undecided LLVM migration\b', '#!\[deny\(unsafe_code\)\]', '\bremains the compiler-wide default with exactly one reviewed, locally allowed JIT invocation boundary\b', '\bgrants no general\b(?=[^.]*\bdependency\b)(?=[^.]*\bunsafe\b)(?=[^.]*\bFFI\b)(?=[^.]*\bbackend\b)(?=[^.]*\bbuild-script\b)(?=[^.]*\bproc-macro\b)(?=[^.]*\bhidden-generation\b)[^.]*\bpermission\b')
  Assert-Wo22ActivePolicySection 'docs/decisions/0017-adopt-structural-app-authority-boundary.md' '### Path Boundary' @('\bmain crate keeps\b(?=[^.]*#!\[deny\(unsafe_code\)\])(?=[^.]*\bas its default\b)', '\bWO22 Unit B permits exactly one reviewed, locally allowed JIT invocation boundary\b', '\bexception grants no broader\b(?=[^.]*\bunsafe\b)(?=[^.]*\bFFI\b)(?=[^.]*\bdependency\b)(?=[^.]*\bbackend\b)(?=[^.]*\bbuild-script\b)(?=[^.]*\bproc-macro\b)(?=[^.]*\bhidden-generation\b)(?=[^.]*\bsource-language\b)(?=[^.]*\boperator-consent\b)(?=[^.]*\bstructural\b)(?=[^.]*\bpath\b)(?=[^.]*\blocality\b)(?=[^.]*\bthreat-model authority\b)')
  $CoreContractSchemaText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'docs\HUM_CORE_CONTRACT_SCHEMA.md'))
  if (-not $CoreContractSchemaText.Contains('hum core-lower')) { throw 'Core contract schema doc is missing core-lower command link' }
  if (-not $CoreContractSchemaText.Contains('unverified_core_artifact_v0')) { throw 'Core contract schema doc is missing unverified core artifact gate' }
  if (-not $CoreContractSchemaText.Contains('declaration_and_trivial_return_check_available')) { throw 'Core contract schema doc is missing narrow type-check gate' }
  if (-not $CoreContractSchemaText.Contains('full_type_check')) { throw 'Core contract schema doc is missing full type-check gate' }
  if (-not $CoreContractSchemaText.Contains('recognized_core_body_type_gate_available_v0')) { throw 'Core contract schema doc is missing full type-check gate status' }
  if (-not $CoreContractSchemaText.Contains('recognized_core_effect_gate_available_v0')) { throw 'Core contract schema doc is missing effect-check gate status' }
  if (-not $CoreContractSchemaText.Contains('recognized_core_ownership_gate_available_v0')) { throw 'Core contract schema doc is missing ownership-check gate status' }
  if (-not $CoreContractSchemaText.Contains('recognized_core_resource_gate_available_v0')) { throw 'Core contract schema doc is missing resource-check gate status' }
  if (-not $CoreContractSchemaText.Contains('recognized_core_profile_gate_available_v0')) { throw 'Core contract schema doc is missing profile-check gate status' }
  if (-not $CoreContractSchemaText.Contains('hum resource-check')) { throw 'Core contract schema doc is missing resource-check command link' }
  if (-not $CoreContractSchemaText.Contains('hum profile-check')) { throw 'Core contract schema doc is missing profile-check command link' }
  $FullTypeCheckSchemaText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'docs\HUM_FULL_TYPE_CHECK_SCHEMA.md'))
  if (-not $FullTypeCheckSchemaText.Contains('hum.full_type_check.v0')) { throw 'full type check schema doc is missing hum.full_type_check.v0' }
  if (-not $FullTypeCheckSchemaText.Contains('recognized_core_body_type_gate_v0')) { throw 'full type check schema doc is missing gate mode' }
  if (-not $FullTypeCheckSchemaText.Contains('hum full-type-check')) { throw 'full type check schema doc is missing command' }
  if (-not $FullTypeCheckSchemaText.Contains('no executable semantics')) { throw 'full type check schema doc must keep non-execution claim' }
  $EffectCheckSchemaText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'docs\HUM_EFFECT_CHECK_SCHEMA.md'))
  if (-not $EffectCheckSchemaText.Contains('hum.effect_check.v0')) { throw 'effect check schema doc is missing hum.effect_check.v0' }
  if (-not $EffectCheckSchemaText.Contains('recognized_core_effect_gate_v0')) { throw 'effect check schema doc is missing gate mode' }
  if (-not $EffectCheckSchemaText.Contains('hum effect-check')) { throw 'effect check schema doc is missing command' }
  if (-not $EffectCheckSchemaText.Contains('no executable semantics')) { throw 'effect check schema doc must keep non-execution claim' }
  $OwnershipCheckSchemaText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'docs\HUM_OWNERSHIP_CHECK_SCHEMA.md'))
  if (-not $OwnershipCheckSchemaText.Contains('hum.ownership_check.v0')) { throw 'ownership check schema doc is missing hum.ownership_check.v0' }
  if (-not $OwnershipCheckSchemaText.Contains('recognized_core_ownership_gate_v0')) { throw 'ownership check schema doc is missing gate mode' }
  if (-not $OwnershipCheckSchemaText.Contains('hum ownership-check')) { throw 'ownership check schema doc is missing command' }
  if (-not $OwnershipCheckSchemaText.Contains('no executable semantics')) { throw 'ownership check schema doc must keep non-execution claim' }
  $ResourceCheckSchemaText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'docs\HUM_RESOURCE_CHECK_SCHEMA.md'))
  if (-not $ResourceCheckSchemaText.Contains('hum.resource_check.v0')) { throw 'resource check schema doc is missing hum.resource_check.v0' }
  if (-not $ResourceCheckSchemaText.Contains('recognized_core_resource_gate_v0')) { throw 'resource check schema doc is missing gate mode' }
  if (-not $ResourceCheckSchemaText.Contains('hum resource-check')) { throw 'resource check schema doc is missing command' }
  if (-not $ResourceCheckSchemaText.Contains('no executable semantics')) { throw 'resource check schema doc must keep non-execution claim' }
  if (-not $ResourceCheckSchemaText.Contains('no allocation-freedom proof')) { throw 'resource check schema doc must keep allocation-proof non-claim' }
  $ProfileCheckSchemaText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'docs\HUM_PROFILE_CHECK_SCHEMA.md'))
  if (-not $ProfileCheckSchemaText.Contains('hum.profile_check.v0')) { throw 'profile check schema doc is missing hum.profile_check.v0' }
  if (-not $ProfileCheckSchemaText.Contains('recognized_profile_policy_gate_v0')) { throw 'profile check schema doc is missing gate mode' }
  if (-not $ProfileCheckSchemaText.Contains('hum profile-check')) { throw 'profile check schema doc is missing command' }
  if (-not $ProfileCheckSchemaText.Contains('blocked_by_unchecked_profile_policy_v0')) { throw 'profile check schema doc is missing strict profile blocker' }
  if (-not $ProfileCheckSchemaText.Contains('no profile enforcement')) { throw 'profile check schema doc must keep profile-enforcement non-claim' }
  if (-not $ProfileCheckSchemaText.Contains('no certification claim')) { throw 'profile check schema doc must keep certification non-claim' }
  $CoreLowerSchemaText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'docs\HUM_CORE_LOWER_SCHEMA.md'))
  if (-not $CoreLowerSchemaText.Contains('hum.core_lower.v0')) { throw 'Core lower schema doc is missing hum.core_lower.v0' }
  if (-not $CoreLowerSchemaText.Contains('unverified_core_artifact_v0')) { throw 'Core lower schema doc is missing unverified artifact status' }
  if (-not $CoreLowerSchemaText.Contains('hum.core_verify.v0')) { throw 'Core lower schema doc is missing core verify sync link' }
  if (-not $CoreLowerSchemaText.Contains('no Hum IR emission')) { throw 'Core lower schema doc must keep non-IR-emission claim' }
  $CoreVerifySchemaText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'docs\HUM_CORE_VERIFY_SCHEMA.md'))
  if (-not $CoreVerifySchemaText.Contains('hum.core_verify.v0')) { throw 'Core verify schema doc is missing hum.core_verify.v0' }
  if (-not $CoreVerifySchemaText.Contains('non_executing_artifact_invariant_check_v0')) { throw 'Core verify schema doc is missing invariant-check mode' }
  if (-not $CoreVerifySchemaText.Contains('verified_non_executing_core_artifact_v0')) { throw 'Core verify schema doc is missing verification status' }
  if (-not $CoreVerifySchemaText.Contains('source_span_sane')) { throw 'Core verify schema doc is missing source span rule' }
  if (-not $CoreVerifySchemaText.Contains('no memory-safety proof')) { throw 'Core verify schema doc must keep memory-safety non-claim' }
  $ResolveDecisionText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'docs\decisions\0011-add-checked-resolver-before-execution.md'))
  if (-not $ResolveDecisionText.Contains('checked resolver')) { throw 'checked resolver ADR is missing decision language' }
  $StateModelSchemaText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'docs\HUM_STATE_MODEL_SCHEMA.md'))
  if (-not $StateModelSchemaText.Contains('hum.state_model.v0')) { throw 'state model schema doc is missing catalog schema' }
  if (-not $StateModelSchemaText.Contains('hum.state_permission.v0')) { throw 'state model schema doc is missing permission schema' }
  if (-not $StateModelSchemaText.Contains('contract_only_partial_declared_mutation_check')) { throw 'state model schema doc is missing contract-only mode' }
  $StateModelDecisionText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'docs\decisions\0010-adopt-explicit-state-model.md'))
  if (-not $StateModelDecisionText.Contains('Hum adopts a source-visible state model')) { throw 'state model ADR is missing decision statement' }
  $OptimizationText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'docs\OPTIMIZATION_AND_DSA_STRATEGY.md'))
  if (-not $OptimizationText.Contains('Bellard Constraint Rule')) { throw 'optimization strategy is missing Bellard constraint rule' }
  if (-not $ResearchMapText.Contains('2026-07-07-systems-legends-lessons.md')) { throw 'research map is missing systems legends lessons' }
  $LegendsResearchText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'docs\research\2026-07-07-systems-legends-lessons.md'))
  if (-not $LegendsResearchText.Contains('Combined Legends Test For Hum')) { throw 'Systems legends research note is missing combined test' }
  if (-not $LegendsResearchText.Contains('traditional language reference')) { throw 'Systems legends research note is missing language reference consequence' }
  if (-not $LegendsResearchText.Contains('portability-boundary')) { throw 'Systems legends research note is missing portability boundary consequence' }
  if (-not $ResearchMapText.Contains('Systems Legends And Durable Taste')) { throw 'research map is missing systems legends cluster' }

}

function Invoke-HumCompilerCorpusPhase {
  # Dot-sourced by both Full paths to preserve the existing corpus scope.
  Write-HumPhaseMarker 'compiler-corpus' 'start'
  try {
    . Invoke-HumCompilerCorpusChecks $Cargo $Hum
    Write-HumPhaseMarker 'compiler-corpus' 'end' 'completed'
  } catch {
    Write-HumPhaseMarker 'compiler-corpus' 'end' 'failed'
    throw
  }
}

function Assert-HumCorpusDirectory([string] $Path) {
  $Directory = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
  if (-not $Directory.PSIsContainer) { throw 'Full corpus build path is not a directory' }
  while ($null -ne $Directory) {
    if (($Directory.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
      throw 'Full corpus build directory has reparse ancestry'
    }
    $Directory = $Directory.Parent
  }
}

function Get-HumCorpusCompiler([string] $Target, [string] $Name) {
  if ($Name -notin @('hum.exe','hum')) { throw 'Full corpus compiler name is unsupported' }
  $Debug = Join-Path $Target 'debug'
  Assert-HumCorpusDirectory $Debug
  $Hum = Join-Path $Debug $Name
  $Item = Get-Item -LiteralPath $Hum -Force -ErrorAction Stop
  if ($Item.PSIsContainer -or ($Item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0 -or $Item.Length -eq 0) {
    throw 'Full corpus compiler is not an ordinary nonempty file'
  }
  [pscustomobject]@{Path=$Hum; Sha256=(Get-FileHash -LiteralPath $Hum -Algorithm SHA256).Hash.ToLowerInvariant()}
}

function Invoke-HumFullCorpusPart {
  param([string] $Cargo, [string] $Platform)
  if ($Platform -notin @('Windows','Ubuntu')) { throw 'Full corpus platform is unsupported' }
  $Name = if ($Platform -ceq 'Windows') { 'hum.exe' } else { 'hum' }
  $Before = @(& $Git status --porcelain=v1 --untracked-files=all)
  if ($LASTEXITCODE -ne 0 -or $Before.Count -ne 0 -or $env:HUM_EVIDENCE_RECEIPT) {
    throw "$Platform Full corpus requires a clean checkout and no Full receipt"
  }

  # WO22/23 may have built the shared compiler. Give only this Cargo build
  # a new target in runner temp, leaving the shared target and environment alone.
  $RunnerTemp = [IO.Path]::GetFullPath($env:RUNNER_TEMP)
  Assert-HumCorpusDirectory $RunnerTemp
  $Target = Join-Path $RunnerTemp ('hum-corpus-target-' + [Guid]::NewGuid().ToString('N'))
  $null = New-Item -ItemType Directory -Path $Target -ErrorAction Stop
  Assert-HumCorpusDirectory $Target
  if (@(Get-ChildItem -LiteralPath $Target -Force -ErrorAction Stop).Count -ne 0) {
    throw "$Platform Full corpus target is not empty before build"
  }
  Invoke-HumPhase 'build' { Invoke-Native 'cargo build' $Cargo @('build','--target-dir',$Target) }
  $Compiler = Get-HumCorpusCompiler $Target $Name
  $Hum = $Compiler.Path
  . Invoke-HumCompilerCorpusPhase
  if ((Get-HumCorpusCompiler $Target $Name).Sha256 -cne $Compiler.Sha256) { throw "$Platform Full corpus compiler changed during checks" }
  $After = @(& $Git status --porcelain=v1 --untracked-files=all)
  if ($LASTEXITCODE -ne 0 -or $After.Count -ne 0) { throw "$Platform Full corpus did not preserve its checkout" }
  Write-Host "$Platform Full corpus compiler sha256=$($Compiler.Sha256)"
  Write-Host "$Platform Full part completed: corpus"
}

Push-Location $RepoRoot
try {
  if ($EvidenceTier -eq 'Wo25UnitA') { Invoke-Wo25UnitAFocusedEvidence -Cargo $Cargo; return }
  if ($EvidenceTier -eq 'Wo25UnitB') { Invoke-Wo25UnitBFocusedEvidence -Cargo $Cargo; return }
  if ($EvidenceTier -eq 'Wo25UnitC') { Reset-ExactRustSelectorCredits; Invoke-Wo25UnitCFocusedEvidence -Cargo $Cargo; return }
  if ($EvidenceTier -eq 'Wo25UnitCMutation') { Initialize-Wo25WindowsToolchain; Reset-ExactRustSelectorCredits; Invoke-Wo25UnitCMutationEvidence -Cargo $Cargo; return }
  if ($EvidenceTier -cin @('Language', 'Runtime', 'Compiler')) { Invoke-HumFixedProfile $EvidenceTier $Cargo; return }
  $script:HumWindowsFullPart = Get-HumWindowsFullPart
  $script:HumUbuntuFullPart = Get-HumUbuntuFullPart
  if ($script:HumWindowsFullPart -ceq 'mutations') {
    $Before = @(& $Git status --porcelain=v1 --untracked-files=all)
    if ($LASTEXITCODE -ne 0 -or $Before.Count -ne 0) { throw 'Windows Full mutations require a clean checkout' }
    Invoke-HumWo22Wo23MutationCampaigns $Cargo
    $After = @(& $Git status --porcelain=v1 --untracked-files=all)
    if ($LASTEXITCODE -ne 0 -or $After.Count -ne 0 -or @(Get-ExactRustSelectorCredits).Count -ne 0) {
      throw 'Windows Full mutations did not restore their checkout or selector credits'
    }
    Write-Host 'Windows Full part completed: mutations'
    return
  }
  if ($script:HumWindowsFullPart -ceq 'corpus') {
    Invoke-HumFullCorpusPart $Cargo 'Windows'
    return
  }
  if ($script:HumUbuntuFullPart -ceq 'corpus') {
    Invoke-HumFullCorpusPart $Cargo 'Ubuntu'
    return
  }
  # Decision 0025: the status-boundary classifier runs in the hygiene group
  # (every profile), not as a standalone Fast-tier invocation.
  $CaptureTest = Join-Path $PSScriptRoot 'test_fast_evidence_capture.ps1'
  $PwshApplications = @(Get-Command pwsh -CommandType Application -All -ErrorAction Stop)
  $Pwsh = Select-FirstApplicationSource $PwshApplications 'outer pwsh selection'
  $UbuntuPwshResolutionCommand = '$a=@(Get-Command pwsh -CommandType Application -All -ErrorAction Stop);if($a.Count -eq 0){exit 86};$s=[string]($a[0].Source);if([string]::IsNullOrEmpty($s)-or $s.IndexOfAny([char[]]@(13,10,0)) -ge 0){exit 87};[Console]::Out.Write($s)'
  $UbuntuPwshResolutionEncoded = ConvertTo-UbuntuPwshResolutionEncodedCommand $UbuntuPwshResolutionCommand
  $UbuntuPwshResolutionArguments = @('-NoLogo', '-NoProfile', '-NonInteractive', '-EncodedCommand', $UbuntuPwshResolutionEncoded)
  Assert-UbuntuPwshResolutionArguments $UbuntuPwshResolutionArguments $UbuntuPwshResolutionEncoded
  Invoke-UbuntuPwshResolutionSelfTests $UbuntuPwshResolutionCommand $UbuntuPwshResolutionEncoded
  if ($env:GITHUB_ACTIONS -eq 'true' -and $env:RUNNER_OS -eq 'Linux') {
    $Workspace = (Resolve-Path -LiteralPath $env:GITHUB_WORKSPACE -ErrorAction Stop).Path
    $CurrentRoot = (Resolve-Path -LiteralPath $RepoRoot -ErrorAction Stop).Path
    if (-not [string]::Equals($Workspace, $CurrentRoot, [System.StringComparison]::Ordinal)) {
      throw "Ubuntu capture workspace differs from repository root: $Workspace != $CurrentRoot"
    }
    $ChildPwsh = Read-NativeChannelsWithExit 'Ubuntu fresh-child pwsh resolution' $Pwsh $UbuntuPwshResolutionArguments
    $null = Assert-UbuntuPwshResolutionCapture $ChildPwsh $Pwsh
    $UbuntuScratch = Join-Path $env:RUNNER_TEMP "hum-fast-capture-$env:GITHUB_RUN_ID-$env:GITHUB_RUN_ATTEMPT-ubuntu"
    Invoke-Native 'Fast evidence capture tests (Ubuntu pwsh checkpoint)' $Pwsh @('-NoLogo', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', './tools/test_fast_evidence_capture.ps1', '-ShellContract', 'pwsh', '-ScratchRoot', $UbuntuScratch)
  } else {
    $CaptureScratchBase = Join-Path ([System.IO.Path]::GetTempPath()) ("hum-fast-capture-" + [Guid]::NewGuid().ToString('N'))
    Invoke-Native 'Fast evidence capture tests (pwsh)' $Pwsh @('-NoLogo', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $CaptureTest, '-ShellContract', 'pwsh', '-ScratchRoot', "$CaptureScratchBase-pwsh")
  }
  $CheckAllSource = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot 'check_all.ps1'))
  foreach ($UbuntuCaptureArm in @(
    ('(Resolve-Path -LiteralPath $env:' + 'GITHUB_WORKSPACE -ErrorAction Stop).Path'),
    ('$Pwsh $UbuntuPwshResolution' + 'Arguments'),
    "hum-fast-capture-`$env:GITHUB_RUN_ID-`$env:GITHUB_RUN_ATTEMPT-ubuntu",
    "'-File', './tools/test_fast_evidence_capture.ps1', '-ShellContract', 'pwsh', '-ScratchRoot', `$UbuntuScratch"
  )) {
    if ([regex]::Matches($CheckAllSource, [regex]::Escape($UbuntuCaptureArm)).Count -ne 1) { throw "Ubuntu capture checkpoint drifted: $UbuntuCaptureArm" }
  }
  if ($CheckAllSource.Contains('$UbuntuScratch-' + 'pwsh')) { throw 'Ubuntu capture checkpoint must not append -pwsh' }
  $CheckAllTokens = $null
  $CheckAllParseErrors = $null
  $CheckAllAst = [System.Management.Automation.Language.Parser]::ParseInput($CheckAllSource, [ref] $CheckAllTokens, [ref] $CheckAllParseErrors)
  Assert-Wo25UnitBMutationSelectorContract -Source $CheckAllSource
  $MutationFunctions = @($CheckAllAst.FindAll({ param($Node) $Node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $Node.Name -ceq 'Invoke-Wo22BackendPredicateMutationEvidence' }, $true))
  if ($CheckAllParseErrors.Count -ne 0 -or $MutationFunctions.Count -ne 1) { throw 'Work Order 22 mutation runner syntax or identity drifted' }
  $MutationCommands = @($MutationFunctions[0].Body.FindAll({ param($Node) $Node -is [System.Management.Automation.Language.CommandAst] }, $true))
  $GuardedMutationCalls = @($MutationCommands | Where-Object { $_.GetCommandName() -ceq 'Invoke-ExactRustTest' })
  $BypassMutationCalls = @($MutationCommands | Where-Object { $_.GetCommandName() -ceq 'Invoke-ExactRustNativeCapture' })
  if ($GuardedMutationCalls.Count -ne 1 -or $GuardedMutationCalls[0].Extent.Text -cne 'Invoke-ExactRustTest $MutationExecutionLabel $Cargo $Mutation.Selector -Wo22Admission $Wo22Admission -Wo22MutationBytes ($Utf8.GetBytes($Mutated))' -or $BypassMutationCalls.Count -ne 0) { throw 'Work Order 22 mutation selector must use the one guarded exact-selector route' }
  $Wo24MutationFunctions = @($CheckAllAst.FindAll({ param($Node) $Node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $Node.Name -ceq 'Invoke-Wo24UnitAProductionMutationEvidence' }, $true))
  if ($Wo24MutationFunctions.Count -ne 1) { throw 'Work Order 24 mutation runner identity drifted' }
  $Wo24MutationCommands = @($Wo24MutationFunctions[0].Body.FindAll({ param($Node) $Node -is [System.Management.Automation.Language.CommandAst] }, $true))
  $Wo24GuardedMutationCalls = @($Wo24MutationCommands | Where-Object { $_.GetCommandName() -ceq 'Invoke-ExactRustTest' })
  $Wo24BypassMutationCalls = @($Wo24MutationCommands | Where-Object { $_.GetCommandName() -ceq 'Invoke-ExactRustNativeCapture' })
  $Wo24ExpectedGuardedCalls = @(
    'Invoke-ExactRustTest $HonestBeforeLabel $Cargo $Mutation.Selector -Generation $Wo24Generation',
    'Invoke-ExactRustTest $MutationExecutionLabel $Cargo $Mutation.Selector -Generation $Wo24Generation -MutationPath $Mutation.Path -MutationBytes ($Utf8.GetBytes($Mutated))',
    'Invoke-ExactRustTest $HonestAfterLabel $Cargo $Mutation.Selector -Generation $Wo24Generation'
  )
  if ($Wo24GuardedMutationCalls.Count -ne 3 -or $Wo24BypassMutationCalls.Count -ne 0) { throw 'Work Order 24 mutation evidence must use exactly three guarded selector routes and zero native-capture bypasses' }
  foreach ($ExpectedGuardedCall in $Wo24ExpectedGuardedCalls) {
    if (@($Wo24GuardedMutationCalls | Where-Object { $_.Extent.Text -ceq $ExpectedGuardedCall }).Count -ne 1) { throw "Work Order 24 guarded selector route drifted: $ExpectedGuardedCall" }
  }
  $ExactFlag = '--' + 'exact'
  if ($CheckAllSource.Contains($ExactFlag)) { throw 'exact Rust tests must use the guarded selector helper' }
  $CiSource = [System.IO.File]::ReadAllText((Join-Path $RepoRoot '.github/workflows/ci.yml'))
  Assert-Wo25UnitBFullPreflightWorkflowRoute -Workflow $CiSource
  if ($CheckAllSource.IndexOf('Fast evidence capture tests (Ubuntu pwsh checkpoint)', [System.StringComparison]::Ordinal) -ge $CheckAllSource.IndexOf('Invoke-ExactRustSelectorSelfTests', [System.StringComparison]::Ordinal)) {
    throw 'Ubuntu capture checkpoint must precede compiler selectors'
  }
  $CiBudgetSource = $CiSource.Replace([string][char]13+[string][char]10,[string][char]10)
  if ([regex]::Matches($CiBudgetSource,'(?m)^jobs:(?:[ \t]|$)').Count -ne 1 -or [regex]::Matches($CiBudgetSource,'(?m)^  preflight:(?:[ \t]|$)').Count -ne 1 -or [regex]::Matches($CiBudgetSource,[regex]::Escape(('jobs:'+[char]10+'  preflight:'+[char]10+'    name: preflight (${{ matrix.os }})'+[char]10+'    runs-on: ${{ matrix.os }}'+[char]10+'    timeout-minutes: ${{ matrix.os == ''windows-latest'' && 90 || 60 }}'+[char]10))).Count -ne 1) {
    throw 'canonical-seal CI timeout headroom drifted'
  }
  function Test-Wo25ExhaustiveWorkflowRouteCorruptions { param([string]$CiSource,[string]$RepoRoot);$Cr=[char]13;$Lf=[char]10;$Normalized=$CiSource.Replace([string]$Cr+[string]$Lf,[string]$Lf).Replace([string]$Cr,[string]$Lf);$ExhaustiveStep=[regex]::Match($Normalized,'(?ms)^      - name: Run exhaustive canonical-seal evidence'+$Lf+'.*?(?=^      - name: |\z)').Value;$ExhaustiveCases=@([pscustomobject]@{Name='honest';Source=$CiSource;Failure=$null},[pscustomobject]@{Name='removal';Source=$CiSource.Replace($ExhaustiveStep,'');Failure='step_count'},[pscustomobject]@{Name='duplication';Source=$CiSource+$Lf+$ExhaustiveStep;Failure='step_count'},[pscustomobject]@{Name='profile substitution';Source=$CiSource.Replace('evidence exhaustive --pwsh $Pwsh','evidence full --pwsh $Pwsh');Failure='route_launch_count'},[pscustomobject]@{Name='missing pwsh';Source=$CiSource.Replace(' --pwsh $Pwsh','');Failure='route_launch_count'},[pscustomobject]@{Name='substituted pwsh';Source=$CiSource.Replace('--pwsh $Pwsh','--pwsh pwsh');Failure='route_launch_count'},[pscustomobject]@{Name='isolation bypass';Source=$CiSource.Replace('$Isolated = New-HumIsolatedExecutable $Executable $env:RUNNER_TEMP ''target''','$Isolated = $Executable');Failure='route_isolation_count'},[pscustomobject]@{Name='cleanup removal';Source=$CiSource.Replace('finally { Remove-HumIsolatedExecutable $Isolated }','finally { }');Failure='route_cleanup_count'},[pscustomobject]@{Name='cleanup reordering';Source=$CiSource.Replace('try { & $Isolated.Executable evidence exhaustive --pwsh $Pwsh; $ExitCode = $LASTEXITCODE }'+$Lf+'          finally { Remove-HumIsolatedExecutable $Isolated }','finally { Remove-HumIsolatedExecutable $Isolated }'+$Lf+'          try { & $Isolated.Executable evidence exhaustive --pwsh $Pwsh; $ExitCode = $LASTEXITCODE }');Failure='route_cleanup_order'},[pscustomobject]@{Name='malformed routing';Source=$CiSource.Replace('evidence exhaustive --pwsh $Pwsh; $ExitCode = $LASTEXITCODE','evidence exhaustive --pwsh $Pwsh');Failure='route_launch_count'},[pscustomobject]@{Name='retired direct route';Source=$CiSource+$Lf+'        run: ./tools/check_all.ps1 -EvidenceTier Exhaustive';Failure='retired_direct_route'})
    foreach($Case in $ExhaustiveCases){if($Case.Name-cne'honest'-and$Case.Source-ceq$CiSource){throw "canonical-seal exhaustive corruption was not initialized: $($Case.Name)"};$Failure=Get-Wo25ExhaustiveWorkflowRouteFailure $Case.Source;if($Failure-cne$Case.Failure){throw "canonical-seal exhaustive $($Case.Name) expected $($Case.Failure), got $Failure"};Write-Host "ok - canonical-seal exhaustive $($Case.Name): $Failure"}
    if($CiSource-cne[IO.File]::ReadAllText((Join-Path $RepoRoot '.github/workflows/ci.yml'))){throw 'canonical-seal exhaustive workflow corruptions did not restore exact source bytes'}};Test-Wo25ExhaustiveWorkflowRouteCorruptions $CiSource $RepoRoot
  foreach ($ExhaustiveDispatchArm in @(
    'if ($EvidenceTier -eq ''Exhaustive'') {',
    '$env:HUM_CANONICAL_SEAL_EVIDENCE_TIER = ''exhaustive''',
    'if ($EvidenceTier -notin @(''Language'', ''Runtime'', ''Compiler'', ''Fast'', ''Wo25UnitA'', ''Wo25UnitB'', ''Wo25UnitC'', ''Wo25UnitCMutation'')) {',
    'throw "unsupported evidence-tier fallthrough: $EvidenceTier"',
    '$env:HUM_CANONICAL_SEAL_EVIDENCE_TIER = ''fast'''
  )) {
    $ExhaustiveDispatchPattern = '(?m)^\s*' + [regex]::Escape($ExhaustiveDispatchArm) + '\s*$'
    if ([regex]::Matches($CheckAllSource, $ExhaustiveDispatchPattern).Count -ne 1) {
      throw "canonical-seal evidence-tier dispatch drifted: $ExhaustiveDispatchArm"
    }
  }
  $ParserSource = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'src/parser.rs'))
  foreach ($ExhaustiveHarnessArm in @(
    'fn exhaustive_canonical_seal_pair_matrix_is_complete_and_nonzero()',
    'assert_eq!(f1.pair_rejections, 630);',
    'assert_eq!(f2.cumulative_pair_rejections, 4_950);',
    'assert_eq!(f3.cumulative_pair_rejections, 8_646);',
    'assert_eq!(630 + 4_950 + 8_646, 14_226);'
  )) {
    if ([regex]::Matches($ParserSource, [regex]::Escape($ExhaustiveHarnessArm)).Count -ne 1) {
      throw "canonical-seal exhaustive selector/count pin drifted: $ExhaustiveHarnessArm"
    }
  }
  Invoke-ExactRustSelectorSelfTests $Cargo
  Reset-ExactRustSelectorCredits
  Invoke-HumPhase 'format' { Invoke-HumCoreCheck 'format' $Cargo }
  Invoke-HumPhase 'check' { Invoke-HumCoreCheck 'check' $Cargo }
  Invoke-HumPhase 'tests' { Invoke-HumCoreCheck 'tests' $Cargo }
  Invoke-Native 'hum-dev crate tests' $Cargo @('test','-p','hum-dev','--all-targets')
  Invoke-HumPhase 'canonical-diagnostic-registry' { Invoke-ExactRustTest 'canonical diagnostic registry/projection test' $Cargo 'diagnostic_catalog::tests::canonical_registry_and_checked_projections_are_valid' }
  Invoke-HumPhase 'windows-drive-locality-tests' { Invoke-Native 'Windows drive locality adapter tests' $Cargo @('test', '-p', 'windows-drive-locality') }
  Invoke-HumPhase 'effect-bakeoff-tests' { Invoke-Native 'effect bake-off corpus harness tests' $Cargo @('test', '--manifest-path', 'experiments/effect-bakeoff/Cargo.toml', '--target-dir', 'target/effect-bakeoff') }
  Invoke-HumPhase 'clippy' { Invoke-HumCoreCheck 'clippy' $Cargo }
  Invoke-HumPhase 'windows-drive-locality-clippy' { Invoke-Native 'Windows drive locality adapter clippy' $Cargo @('clippy', '-p', 'windows-drive-locality', '--all-targets', '--', '-D', 'warnings') }
  Invoke-HumPhase 'build' { Invoke-HumCoreCheck 'build' $Cargo }

  # R1 scope fix: dot-source at main scope to preserve HumName/Hum for
  # later corpus consumer. Markers written manually around the call.
  Write-HumPhaseMarker 'compiler-front-checks' 'start'
  try {
    . Invoke-HumCompilerFrontChecks $Cargo $Hum
    Write-HumPhaseMarker 'compiler-front-checks' 'end' 'completed'
  } catch {
    Write-HumPhaseMarker 'compiler-front-checks' 'end' 'failed'
    throw
  }

  Invoke-HumPhase 'wo25-unit-a' { Invoke-Wo25UnitAFocusedEvidence -Cargo $Cargo }
  Invoke-HumPhase 'wo25-unit-b' { Invoke-Wo25UnitBFocusedEvidence -Cargo $Cargo }
  Invoke-HumPhase 'wo25-unit-c' { Invoke-Wo25UnitCFocusedEvidence -Cargo $Cargo }
  Invoke-HumPhase 'wo25-unit-c-mutation' { Invoke-Wo25UnitCMutationEvidence -Cargo $Cargo }
  $ExactRustSelectorCredits = @(Get-ExactRustSelectorCredits)
  $OlderExactRustSelectorObligations = @(
    'typed_failure::tests::exact_call_spans_and_identifier_ownership_fail_closed',
    'core_body::tests::validated_body_grammar_construction_is_compiler_sealed'
  )
  $WorkOrder17ExactRustSelectors = @(
    'type_check::tests::canonical_minimal_add_type_authority_is_operation_bound',
    'core_lower::tests::canonical_minimal_add_type_authority_is_owned_by_exact_operation',
    'core_verify::tests::canonical_minimal_add_type_verification_withholds_invalid_access',
    'full_type_check::tests::minimal_add_consumes_only_verified_canonical_type'
  )
  $WorkOrder19ExactRustSelectors = @(
    'full_type_check::tests::minimal_add_backend_fact_handoff_is_exact_and_borrowed',
    'ownership_check::tests::minimal_add_effect_and_ownership_authority_stays_operation_owned',
    'profile_check::tests::minimal_add_resource_and_profile_authority_is_checked_empty',
    'ir_readiness::tests::canonical_minimal_add_is_ir_ready_only_after_live_verification'
  )
  $WorkOrder20UnitAExactRustSelectors = @(
    'sha256::tests::sha256_known_answer_and_boundary_matrix_is_exact',
    'backend_input::tests::minimal_add_backend_input_bytes_are_canonical_and_deterministic'
  )
  $WorkOrder22UnitBExactRustSelectors = @(
    'backend_cranelift::tests::verified_minimal_add_emits_checked_cranelift_ir',
    'backend_cranelift::tests::minimal_add_jit_probe_matrix_is_exact',
    'backend_cranelift::tests::backend_go_no_go_rows_are_complete_and_load_bearing',
    'backend_cranelift::tests::unsupported_targets_are_explicit_no_go'
  )
  $WorkOrder23UnitAExactRustSelectors = @(
    'app_entry::tests::canonical_native_program_layout_is_ordered_and_load_bearing',
    'backend_input::tests::canonical_integer_sign_backend_input_is_exact_and_nonforgeable',
    'ir_verify::tests::integer_sign_artifact_rejection_matrix_is_complete',
    'backend_cranelift::tests::integer_sign_lowering_is_source_driven_and_load_bearing',
    'main::tests::native_integer_sign_run_is_authority_bound_and_platform_exact'
  )
  $WorkOrder24UnitAExactRustSelectors = @(
    'native_program::tests::native_feature_discrimination_is_typed_and_load_bearing',
    'backend_input::tests::canonical_hello_world_backend_input_is_exact_and_nonforgeable',
    'ir_verify::tests::hello_world_artifact_rejection_matrix_is_complete',
    'backend_cranelift::tests::hello_world_lowering_is_source_driven_and_load_bearing',
    'diagnostic_catalog::tests::unsupported_native_feature_catalog_projection_is_exact',
    'main::tests::native_hello_world_run_is_authority_bound_and_platform_exact'
  )
  $WorkOrder25UnitAExactRustSelectors = @('commit_message::tests::canonical_rule_is_portable_and_exact', 'identity::tests::candidate_identity_binds_commit_tree_index_and_paths', 'summary::tests::evidence_summary_v1_is_canonical_and_hash_bound', 'cleanup::tests::owned_resources_close_on_every_controlled_terminal_path', 'command::tests::evidence_profiles_are_typed_and_fail_closed', 'cli::legacy_equivalence_preserves_exit_stages_and_stream_hashes')
  $WorkOrder25UnitBExactRustSelectors = @('status::tests::job_summary_binds_run_attempt_job_sha_tree_and_platform', 'status::tests::status_review_consumes_summaries_without_full_logs', 'workorder::tests::status_facts_touch_only_authenticated_mutable_regions', 'summary::tests::cross_platform_status_agreement_is_exact')
  $WorkOrder25UnitCExactRustSelectors = @('shell::tests::pwsh7_adapter_is_thin_declarative_and_environment_bound','commit_message::tests::legacy_hook_corpus_matches_portable_rule','cli::preflight_repairs_stop_before_state_changing_launch')
  $PreservedNamedExactRustSelectors = @($OlderExactRustSelectorObligations) + @($WorkOrder17ExactRustSelectors) + @($WorkOrder19ExactRustSelectors) + @($WorkOrder20UnitAExactRustSelectors) + @($WorkOrder22UnitBExactRustSelectors) + @($WorkOrder23UnitAExactRustSelectors) + @($WorkOrder24UnitAExactRustSelectors) + @($WorkOrder25UnitAExactRustSelectors) + @($WorkOrder25UnitBExactRustSelectors) + @($WorkOrder25UnitCExactRustSelectors)
  Invoke-ExactRustSelectorLedgerMutationTests -Credits $ExactRustSelectorCredits -PreservedNamedSelectors $PreservedNamedExactRustSelectors
  foreach ($OlderSelector in $OlderExactRustSelectorObligations) {
    if (@($ExactRustSelectorCredits | Where-Object { $_ -ceq $OlderSelector }).Count -ne 1) { throw "exact Rust selector inventory lost older required selector $OlderSelector" }
  }
  foreach ($WorkOrder17Selector in $WorkOrder17ExactRustSelectors) {
    if (@($ExactRustSelectorCredits | Where-Object { $_ -ceq $WorkOrder17Selector }).Count -ne 1) { throw "exact Rust selector inventory lost Work Order 17 selector $WorkOrder17Selector" }
  }
  foreach ($WorkOrder19Selector in $WorkOrder19ExactRustSelectors) {
    if (@($ExactRustSelectorCredits | Where-Object { $_ -ceq $WorkOrder19Selector }).Count -ne 1) { throw "exact Rust selector inventory lost Work Order 19 selector $WorkOrder19Selector" }
  }
  foreach ($WorkOrder20UnitASelector in $WorkOrder20UnitAExactRustSelectors) {
    if (@($ExactRustSelectorCredits | Where-Object { $_ -ceq $WorkOrder20UnitASelector }).Count -ne 1) { throw "exact Rust selector inventory lost Work Order 20 Unit A selector $WorkOrder20UnitASelector" }
  }
  foreach ($WorkOrder22UnitBSelector in $WorkOrder22UnitBExactRustSelectors) {
    if (@($ExactRustSelectorCredits | Where-Object { $_ -ceq $WorkOrder22UnitBSelector }).Count -ne 1) { throw "exact Rust selector inventory lost Work Order 22 Unit B selector $WorkOrder22UnitBSelector" }
  }
  foreach ($WorkOrder23UnitASelector in $WorkOrder23UnitAExactRustSelectors) {
    if (@($ExactRustSelectorCredits | Where-Object { $_ -ceq $WorkOrder23UnitASelector }).Count -ne 1) { throw "exact Rust selector inventory lost Work Order 23 Unit A selector $WorkOrder23UnitASelector" }
  }
  foreach ($WorkOrder24UnitASelector in $WorkOrder24UnitAExactRustSelectors) {
    if (@($ExactRustSelectorCredits | Where-Object { $_ -ceq $WorkOrder24UnitASelector }).Count -ne 1) { throw "exact Rust selector inventory lost Work Order 24 Unit A selector $WorkOrder24UnitASelector" }
  }
  foreach ($WorkOrder25UnitASelector in $WorkOrder25UnitAExactRustSelectors) {
    if (@($ExactRustSelectorCredits | Where-Object { $_ -ceq $WorkOrder25UnitASelector }).Count -ne 1) { throw "exact Rust selector inventory lost Work Order 25 Unit A selector $WorkOrder25UnitASelector" }
  }
  foreach ($WorkOrder25UnitBSelector in $WorkOrder25UnitBExactRustSelectors) { if (@($ExactRustSelectorCredits | Where-Object { $_ -ceq $WorkOrder25UnitBSelector }).Count -ne 1) { throw "exact Rust selector inventory lost Work Order 25 Unit B selector $WorkOrder25UnitBSelector" } }
  foreach ($WorkOrder25UnitCSelector in $WorkOrder25UnitCExactRustSelectors) { if (@($ExactRustSelectorCredits | Where-Object { $_ -ceq $WorkOrder25UnitCSelector }).Count -ne 1) { throw "exact Rust selector inventory lost Work Order 25 Unit C selector $WorkOrder25UnitCSelector" } }

  if ($script:HumWindowsFullPart -ceq 'main' -or $script:HumUbuntuFullPart -ceq 'main') {
    # The sidecar cannot check the main runner's working tree or index.
    Invoke-Native 'git diff --check' $Git @('-c', "safe.directory=$GitRepoRoot", '-C', $GitRepoRoot, 'diff', '--check')
    Invoke-Native 'git diff --cached --check' $Git @('-c', "safe.directory=$GitRepoRoot", '-C', $GitRepoRoot, 'diff', '--cached', '--check')
  } else {
    . Invoke-HumCompilerCorpusPhase
  }

  Invoke-HumPhase 'hygiene' { Invoke-HumCoreCheck 'hygiene' $Cargo }

  if ($script:HumWindowsFullPart -ceq '' -and
      ($script:HumUbuntuFullPart -ceq 'main' -or -not [string]::IsNullOrEmpty($env:HUM_EVIDENCE_RECEIPT))) {
    $Receipt = [IO.Path]::GetFullPath($env:HUM_EVIDENCE_RECEIPT); $RunnerTemp = [IO.Path]::GetFullPath($env:RUNNER_TEMP)
    if (-not $Receipt.StartsWith($RunnerTemp + [IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase) -or [string]::IsNullOrEmpty($script:ExactRustSelectorLedgerSha256)) { throw 'full evidence receipt ownership or selector identity is invalid' }
    Assert-Wo25MutationReceiptRecords @($script:Wo25MutationRecords)
    # A split main must validate the live ledger without claiming whole Full.
    if ($script:HumUbuntuFullPart -ceq '') {
      $MutationBytes=(New-Object Text.UTF8Encoding($false,$true)).GetBytes(([string]::Join("`n",$script:Wo25MutationRecords)+"`n"));$MutationSha=Get-Wo25Sha256 $MutationBytes
      $ReceiptText = "selector_ledger_sha256=$($script:ExactRustSelectorLedgerSha256)`nselector_count=131`nmutation_ledger_sha256=$MutationSha`nmutation_count=8`nsuite_count=131`nreadiness=ir_ready=1;backend_ready=1`nhygiene_file_count=591`nclaims=passed`nrelease_version=0.0.1`n"
      [IO.File]::WriteAllText($Receipt,$ReceiptText,(New-Object Text.UTF8Encoding($false,$true)))
    }
  }

  if ($script:HumWindowsFullPart -ceq 'main') {
    Write-Host 'Windows Full part completed: main'
  } elseif ($script:HumUbuntuFullPart -ceq 'main') {
    Write-Host 'Ubuntu Full part completed: main'
  } else {
    Write-Host 'All Hum preflight checks passed.'
  }
} finally {
  Pop-Location
}
