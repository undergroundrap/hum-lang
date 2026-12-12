param([switch]$CompilerConsumerOnly, [string]$HumPath = '')
$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent
. (Join-Path $PSScriptRoot 'check_ci_policy.ps1')
$Count = 0
function Assert-Policy([bool] $Value, [string] $Label) {
  if (-not $Value) { throw "ci_policy_test: $Label" }
  $script:Count++
}
function Assert-PolicyRejects([scriptblock] $Action, [string] $Label) {
  $Caught = $false
  try { & $Action | Out-Null } catch { $Caught = $true }
  Assert-Policy $Caught $Label
}
function Import-PolicyTestFunction([string] $Source, [string] $Name) {
  $Tokens = $null; $Errors = $null
  $Ast = [Management.Automation.Language.Parser]::ParseInput($Source,[ref]$Tokens,[ref]$Errors)
  if ($Errors.Count -ne 0) { throw 'ci_policy_test: source parse failed' }
  $Definitions = @($Ast.FindAll({ param($Node) $Node -is [Management.Automation.Language.FunctionDefinitionAst] -and $Node.Name -ceq $Name }, $true))
  if ($Definitions.Count -ne 1) { throw "ci_policy_test: function ownership $Name" }
  [scriptblock]::Create($Definitions[0].Extent.Text)
}
# Decision 0025: fixtures that exercise the real workflow health gates for
# cheap profiles install this isolated gh mock. The mock answers the two
# metadata calls the gates make (workflow runs, then --paginate jobs) with a
# successful scheduled main result, so a cheap-profile fixture exercises the
# health check honestly instead of routing Full to avoid it. Any pre-existing
# gh command and the prior health-conclusion variable are preserved and
# restored exactly; the variable is uniquely named to avoid collisions.
function Install-HumCiTestGhMock {
  $State = [pscustomobject]@{ HadCommand = $false; PriorFunction = $null; HadHealthVar = $false; PriorHealth = $null }
  $Prior = Get-Command gh -ErrorAction SilentlyContinue
  if ($null -ne $Prior) {
    $State.HadCommand = $true
    if ($Prior.CommandType -ceq 'Function') { $State.PriorFunction = $Prior.ScriptBlock }
  }
  if (Test-Path Variable:global:HumCiTestHealthConclusion) {
    $State.HadHealthVar = $true
    $State.PriorHealth = $global:HumCiTestHealthConclusion
  }
  $global:HumCiTestHealthConclusion = 'success'
  # Global scope: the workflow code runs through nested child scopes
  # (scriptblock dot-source inside & blocks), where a script-local function
  # is not reliably visible.
  function global:gh {
    $global:LASTEXITCODE = 0
    if ($args -contains '--paginate') {
      $Jobs = foreach ($Platform in @('windows','ubuntu')) {
        $Names = @('Checkout','Verify integration identity','Run Hum preflight','Close full evidence transport','Confirm selected work completion')
        if ($Platform -ceq 'ubuntu') { $Names += 'Run exhaustive canonical-seal evidence' }
        @{name="evaluate / preflight ($Platform-latest)";run_id=42;head_sha=('a'*40);status='completed';conclusion='success';steps=@($Names|ForEach-Object{@{name=$_;status='completed';conclusion='success'}})}
      }
      ConvertTo-Json -InputObject @(@{jobs=@($Jobs)}) -Depth 8 -Compress
    } else {
      @{workflow_runs=@(@{event='schedule';path='.github/workflows/validation.yml';repository=@{full_name='owner/repo'};head_branch='main';head_sha=('a'*40);status='completed';conclusion=$global:HumCiTestHealthConclusion;id=42;run_attempt=1;created_at=[datetimeoffset]::UtcNow.ToString('o')})}|ConvertTo-Json -Depth 8 -Compress
    }
  }
  Assert-Policy ((Get-Command gh -ErrorAction Stop).CommandType -ceq 'Function') 'gh resolves to the isolated mock inside the fixture'
  Assert-Policy ((Get-Command gh).Definition -match 'HumCiTestHealthConclusion') 'gh resolves to this mock, not a pre-existing function'
  $State
}
function Remove-HumCiTestGhMock([pscustomobject] $State) {
  # 'Function:\gh' resolves through the scope chain to the global mock. The
  # 'Function:global:gh' path form silently removes nothing (verified
  # 2026-09-23); the old code used it and leaked the mock, which the
  # assertion below now catches fail-closed.
  Remove-Item -Path 'Function:\gh' -ErrorAction SilentlyContinue
  if ($State.HadCommand -and $null -ne $State.PriorFunction) {
    Set-Item -Path 'function:global:gh' -Value $State.PriorFunction -Force
  }
  if ($State.HadHealthVar) { $global:HumCiTestHealthConclusion = $State.PriorHealth }
  else { Remove-Variable -Name HumCiTestHealthConclusion -Scope Global -ErrorAction SilentlyContinue }
  $After = Get-Command gh -ErrorAction SilentlyContinue
  $MockStillResolves = ($null -ne $After) -and ($After.CommandType -ceq 'Function') -and ($After.Definition -match 'HumCiTestHealthConclusion')
  Assert-Policy (-not $MockStillResolves) 'gh no longer resolves to the isolated mock after the fixture'
  $global:LASTEXITCODE = 0
}

if ($CompilerConsumerOnly) {
  if (-not [IO.Path]::IsPathRooted($HumPath)) { throw 'ci_policy_test: explicit compiler required' }
  if ($PSVersionTable.PSVersion.Major -eq 5) {
    # A fresh PS5.1 control may inherit a PS7-only module search path. Load
    # the installed host module directly; do not alter the environment.
    Import-Module (Join-Path $PSHOME 'Modules/Microsoft.PowerShell.Utility/Microsoft.PowerShell.Utility.psd1') -ErrorAction Stop
  }
  . (Join-Path $PSScriptRoot 'run_fast_evidence.ps1')
  # This is the canonical Cargo compiler, as used by Full, not an isolated
  # hum-dev copy. Cargo may hard-link it to its deps output.
  $Before = Get-HumExecutableIdentity $HumPath -AllowHardLinks
  $Text = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'check_all.ps1'))
  foreach($Name in @('Read-NativeOutputWithExit','Assert-Json','Invoke-HumUseAfterMoveRuntimeCheck','Invoke-HumUseAfterMoveProjectionCheck')) {
    . (Import-PolicyTestFunction $Text $Name)
  }
  Push-Location $Root
  try {
    Invoke-HumUseAfterMoveRuntimeCheck $HumPath
    Invoke-HumUseAfterMoveProjectionCheck $HumPath
    $After = Get-HumExecutableIdentity $HumPath -AllowHardLinks
    Assert-Policy (($Before | ConvertTo-Json -Depth 5 -Compress) -ceq ($After | ConvertTo-Json -Depth 5 -Compress)) 'compiler identity unchanged'
  } finally { Pop-Location }
  Write-Output 'Actual shared use-after-move runtime and ownership projection consumers passed; not complete-profile evidence.'
  return
}

foreach ($Case in @(
  @('language', @('examples/probes/word_count.hum')),
  @('runtime', @('examples/probes/word_count.hum','src/run.rs','docs/LANGUAGE_REFERENCE.md')),
  @('compiler', @('src/parser.rs')), @('compiler', @('src/type_check.rs')),
  @('language', @('README.md','docs/LANGUAGE_REFERENCE.md')),
  @('full', @('.github/workflows/validation.yml')),
  @('full', @('unknown.file')),
  @('full', @('src/new_unmapped.rs')), @('full', @('examples/new_unmapped.hum')),
  @('full', @('fixtures/new_unmapped.json')), @('full', @('fixtures/new_unmapped.hum')),
  @('language', @('docs/HUM_CORE_VERIFY_SCHEMA.md')),
  @('language', @('docs/bakeoff/EFFECT_POLYMORPHISM_CORPUS.md')),
  @('language', @('docs/TEXT_HYGIENE_WORKFLOW.md')),
  @('full', @('CONTRIBUTING.md')),
  # Decision 0025: owned prefixes (docs/, workorders/) classify at language
  # rank by path; unknown prefixes still classify Full. tools/ has NO prefix
  # entry: only hygiene-group scripts are pinned at language rank as literals;
  # everything else under tools/ (including check_all.ps1, the Full preflight)
  # defaults to Full.
  @('full', @('tools/run_fast_evidence.ps1')),
  @('full', @('tools/check_all.ps1')),
  @('full', @('tools/test_fast_evidence_capture.ps1')),
  @('full', @('tools/test_exact_rust_selector.ps1')),
  @('full', @('tools/check_editor_fixtures.ps1')),
  @('full', @('tools/new_unlisted_tool.ps1')),
  @('language', @('tools/check_text_hygiene.ps1')),
  @('language', @('tools/test_ci_policy.ps1')),
  @('language', @('docs/TESTING_STRATEGY.md')),
  @('language', @('docs/new_policy.md')),
  @('language', @('workorders/completed/2026-09-22-fix-validation-bootstrap-probe.md')),
  # Decision 0025 exceptions: the docs compiled into the binary via include_str!
  # in src/diagnostic_catalog.rs keep compiler rank. tools/check_ci_policy.ps1
  # is the highest-sensitivity tooling path; it keeps a code-level profile
  # whose hygiene group runs the classification's own real gates.
  @('compiler', @('docs/DIAGNOSTICS.md')),
  @('compiler', @('docs/DIAGNOSTICS_SCHEMA_0_1.md')),
  @('compiler', @('docs/EFFECT_REPORT_SCHEMA_0_1.md')),
  @('compiler', @('docs/SECURITY_MODEL.md')),
  @('compiler', @('docs/UNSAFE_POLICY.md')),
  @('compiler', @('docs/RUNTIME_PROFILES.md')),
  @('compiler', @('docs/LANGUAGE_SUBSET_0_1.md')),
  @('compiler', @('docs/PORTABILITY_BOUNDARY_MODEL.md')),
  @('language', @('tools/check_ci_policy.ps1')),
  @('runtime', @('src/run.rs','tools/check_ci_policy.ps1')),
  @('compiler', @('fixtures/ownership_check/session_j_use_after_move_fail.hum')),
  @('full', @())
)) { Assert-Policy ((Get-HumCiProfile $Case[1]) -ceq $Case[0]) "routing $($Case[1] -join ',')" }
foreach ($Paths in @(@('src/run.rs','SRC/run.rs'), @('../src/run.rs'), @('src//run.rs'), @("src/run.rs`nother"), @(('C'+':/src/run.rs')), @('src\run.rs'), @(''))) {
  Assert-PolicyRejects { Get-HumCiProfile $Paths } 'malformed inventory cannot select cheaper work'
}

# Exercise both selectors and the real raw diff parser. Model only Git's
# transport here so the refusal matrix does not create more fixture repositories.
& {
  $FixturePath = 'fixtures/ownership_check/session_j_use_after_move_fail.hum'
  $Base = 'a' * 40
  $Head = 'b' * 40
  $Integration = 'c' * 40
  $Tree = 'd' * 40
  $OldBlob = 'e' * 40
  $NewBlob = 'f' * 40
  $Absent = '0' * 40
  $Nul = [char]0
  $Modified = ":100644 100644 $OldBlob $NewBlob M$Nul$FixturePath$Nul"
  $Added = ":000000 100644 $Absent $NewBlob A$Nul$FixturePath$Nul"
  $Deleted = ":100644 000000 $OldBlob $Absent D$Nul$FixturePath$Nul"
  $Mixed = $Modified + ":100644 100644 $OldBlob $NewBlob M$Nul" + "README.md$Nul"
  $Renamed = $Deleted + ":000000 100644 $Absent $OldBlob A$Nul$FixturePath.renamed$Nul"
  $ModeChanged = ":100644 100755 $OldBlob $NewBlob M$Nul$FixturePath$Nul"
  $CaseChanged = $Modified.Replace($FixturePath, $FixturePath.ToUpperInvariant())
  $GitReplies = @{
    'rev-parse HEAD' = $Integration
    "rev-list --parents -n 1 $Integration" = "$Integration $Base $Head"
    "rev-parse $Integration^{tree}" = $Tree
    'rev-parse --is-shallow-repository' = 'false'
  }
  $PrDiff = "diff --no-ext-diff --no-textconv --no-renames --raw --no-abbrev -z $Base $Integration --"
  $DiffRequests = [System.Collections.Generic.List[string]]::new()
  function Read-HumCiGit([string] $Root, [string[]] $Arguments) {
    $Command = $Arguments -join ' '
    if ($Root -cne 'owned-routing-model' -or -not $GitReplies.ContainsKey($Command)) { throw 'unexpected routing-model Git request' }
    if ($Arguments[0] -ceq 'diff') { $DiffRequests.Add($Command) }
    $GitReplies[$Command]
  }
  foreach ($Case in @(
    @('single fixture edit', 'runtime', 'classified_changes', $Modified),
    @('mixed change', 'compiler', 'classified_changes', $Mixed),
    @('addition', 'compiler', 'classified_changes', $Added),
    @('deletion', 'compiler', 'classified_changes', $Deleted),
    @('rename', 'full', 'classified_changes', $Renamed),
    @('mode change', 'full', 'classified_changes', $ModeChanged),
    @('case variant', 'full', 'classified_changes', $CaseChanged),
    @('empty inventory', 'full', 'classified_changes', ''),
    @('incomplete record', 'full', 'ambiguous_inventory', $Modified.TrimEnd($Nul)),
    @('duplicate record', 'full', 'ambiguous_inventory', ($Modified + $Modified))
  )) {
    $GitReplies[$PrDiff] = $Case[3]
    $DiffRequests.Clear()
    $Selection = Get-HumCiSelection 'owned-routing-model' $Base $Head $Integration
    Assert-Policy ($DiffRequests.Count -eq 1 -and $DiffRequests[0] -ceq $PrDiff -and
      $Selection.Profile -ceq $Case[1] -and $Selection.Reason -ceq $Case[2] -and
      $Selection.Tree -ceq $Tree) "PR fixture routing: $($Case[0])"
    if ($Case[0] -ceq 'single fixture edit') {
      Assert-Policy ($Selection.Paths.Count -eq 1 -and $Selection.Paths[0] -ceq $FixturePath) 'Runtime retains the exact fixture path'
    }
  }
  $GitReplies['rev-parse HEAD'] = $Head
  $GitReplies["rev-parse $Head^{tree}"] = $Tree
  $GitReplies["merge-base --is-ancestor $Base $Head"] = ''
  $GitReplies["rev-list --reverse --max-count=513 $Base..$Head"] = $Head
  $GitReplies["rev-list --parents -n 1 $Head"] = "$Head $Base"
  $PushDiff = "diff --no-ext-diff --no-textconv --no-renames --raw --no-abbrev -z $Base $Head --"
  $GitReplies[$PushDiff] = $Modified
  $DiffRequests.Clear()
  $Selection = Get-HumCiPushSelection 'owned-routing-model' $Base $Head
  Assert-Policy ($DiffRequests.Count -eq 1 -and $DiffRequests[0] -ceq $PushDiff -and
    $Selection.Profile -ceq 'compiler' -and $Selection.Reason -ceq 'complete_push_range' -and
    $Selection.Paths.Count -eq 1 -and $Selection.Paths[0] -ceq $FixturePath) 'the same fixture edit still selects Compiler on push'
}

# Decision 0025: workorders/ routes at language rank only because the hygiene
# group executes its consumer, the status-boundary classifier. Pin the real
# wiring in check_all.ps1, not a re-implementation.
$CheckAllText = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'check_all.ps1'))
$HygieneMatch = [regex]::Match($CheckAllText, "(?ms)^    'hygiene' \{(?<body>.*?)^    \}")
Assert-Policy $HygieneMatch.Success 'hygiene group owner exists in check_all.ps1'
Assert-Policy ($HygieneMatch.Groups['body'].Value -cmatch "test_workorder_status_boundary\.ps1") 'hygiene group executes the work-order status-boundary consumer'
# Decision 0025 amendment (2026-09-23, boolean transport): in the fixed
# profiles the boundary tests run only when the plan/push classify step
# computed boundary_required=true from the ACCEPTED BASE policy. check_all
# reads only the boolean env var; it never sees the path inventory, never
# calls the trigger function, and never dot-sources the PR's policy. Only an
# explicit 'false' skips; missing, empty, or malformed values run (fail safe).
# Each entry is @(expected, paths) for the BASE trigger function matrix.
Assert-Policy ($HygieneMatch.Groups['body'].Value -cmatch 'HUM_CI_BOUNDARY_REQUIRED') 'hygiene boundary gate reads the precomputed boolean'
Assert-Policy ($HygieneMatch.Groups['body'].Value -cnotmatch 'HUM_CI_CHANGE_PATHS') 'hygiene boundary gate carries no path inventory'
Assert-Policy ($HygieneMatch.Groups['body'].Value -cnotmatch 'Test-HumCiWorkOrderBoundaryTrigger') 'hygiene boundary gate does not call the trigger function'
foreach ($Case in @(
  @($true,  $null),
  @($true,  @()),
  @($false, @('src/main.rs')),
  @($false, @('src/main.rs', 'docs/LANGUAGE_REFERENCE.md')),
  @($true,  @('workorders/active/2026-09-23-wordfreq-text-primitives.md')),
  @($true,  @('workorders/completed/2026-09-22-fix-validation-bootstrap-probe.md')),
  @($true,  @('tools/check_workorder_status_boundary.ps1')),
  @($true,  @('tools/test_workorder_status_boundary.ps1')),
  @($true,  @('tools/Find-ActiveWorkorder.ps1')),
  @($true,  @('.github/workflows/ci.yml')),
  @($true,  @('src/main.rs', 'tools/Find-ActiveWorkorder.ps1')),
  @($false, @('docs/LANGUAGE_REFERENCE.md')),
  @($false, @('tools/check_text_hygiene.ps1')),
  @($false, @('src/main.rs', 'tools/check_text_hygiene.ps1', 'docs/DIAGNOSTICS.md'))
)) {
  $Expected, $Paths = $Case
  $Label = if ($null -eq $Paths) { '<null>' } else { ($Paths -join ', ') }
  Assert-Policy ((Test-HumCiWorkOrderBoundaryTrigger -Paths $Paths) -eq $Expected) "boundary trigger for [$Label] must be $Expected"
}
# Fail safe: blank-only inventories run the tests; non-consumer paths with
# line endings do not trigger.
Assert-Policy (Test-HumCiWorkOrderBoundaryTrigger -Paths @('', '   ')) 'blank-only inventory fails safe to true'
Assert-Policy (-not (Test-HumCiWorkOrderBoundaryTrigger -Paths @(('src/main.rs' + [char]13 + [char]10), 'docs/LANGUAGE_REFERENCE.md'))) 'non-consumer paths with line endings must not trigger'
# Boolean transport (2026-09-23): check_all must not dot-source the policy
# script — the PR's own trigger function must never decide the skip. The
# boolean is computed by the plan/push classify step from the ACCEPTED BASE
# policy before check_all runs.
$CheckAllTop = (Get-Content -Raw (Join-Path $Root 'tools/check_all.ps1'))
Assert-Policy ($CheckAllTop -cnotmatch "(?m)^\s*\.\s*\(.*check_ci_policy") 'check_all does not dot-source check_ci_policy.ps1'
# Fail-safe boolean reading: only an explicit 'false' skips. Extract the
# assignment from the hygiene gate and evaluate it against each input.
$BoundaryAssign = [regex]::Match($HygieneMatch.Groups['body'].Value, '\$BoundaryRequired\s*=\s*\$env:HUM_CI_BOUNDARY_REQUIRED\s*-cne\s*''false''').Value
Assert-Policy ($BoundaryAssign.Length -gt 0) 'hygiene gate uses explicit-false-only skip'
foreach ($Case in @(
  @($true,  $null),
  @($true,  ''),
  @($true,  '   '),
  @($true,  'true'),
  @($true,  'TRUE'),
  @($true,  'yes'),
  @($true,  '0'),
  @($false, 'false')
)) {
  $Expected, $Raw = $Case
  $Label = if ($null -eq $Raw) { '<null>' } else { "'$Raw'" }
  Assert-Policy ((($Raw -cne 'false') -eq $Expected)) "boundary boolean for [$Label] must be $Expected"
}
Assert-Policy ((('FALSE' -cne 'false') -eq $true)) "boundary boolean is case-sensitive: 'FALSE' runs (fail safe)"

# Decision 0025: every include_str!/include_bytes! target under docs/ must have
# a code-level pin in check_ci_policy.ps1, so a newly compiled-in doc can't
# silently route cheap via the docs/ prefix (language rank). Scans every
# repository .rs file — the hum binary (src/), the workspace crates (crates/),
# and the experiments (experiments/) that CI still compiles and tests — not
# just the src/ tree, and never a fixture. tools/ targets need no pin: with no
# tools/ prefix entry, unlisted tools default to Full (the safe direction).
$PolicyText = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'check_ci_policy.ps1'))
$RsFiles = @()
foreach ($Top in @('src', 'crates', 'experiments')) {
  $Dir = Join-Path $Root $Top
  if ([IO.Directory]::Exists($Dir)) { $RsFiles += [IO.Directory]::GetFiles($Dir, '*.rs', [IO.SearchOption]::AllDirectories) }
}
$Unpinned = @()
foreach ($RsFile in $RsFiles) {
  $RsText = [IO.File]::ReadAllText($RsFile)
  foreach ($M in [regex]::Matches($RsText, 'include_(?:str|bytes)!\("([^"]+)"\)')) {
    $Target = $M.Groups[1].Value
    # Resolve relative to src/ (targets look like "../docs/X.md").
    $Resolved = [IO.Path]::GetFullPath((Join-Path (Split-Path $RsFile) $Target))
    $RepoRel = [IO.Path]::GetRelativePath($Root, $Resolved).Replace([IO.Path]::DirectorySeparatorChar, '/')
    if ($RepoRel.StartsWith('docs/')) {
      # Must appear as a literal pin: $Owners.Add('<path>', <rank>)
      $Escaped = [regex]::Escape($RepoRel)
      if ($PolicyText -notmatch "\`$Owners\.Add\('$Escaped',") {
        $Unpinned += "$RepoRel (from $(([IO.Path]::GetRelativePath($Root, $RsFile)).Replace([IO.Path]::DirectorySeparatorChar, '/')))"
      }
    }
  }
}
Assert-Policy ($Unpinned.Count -eq 0) ("compiled-in docs without code-level pin: " + ($Unpinned -join '; '))

$Workflow = [IO.File]::ReadAllText((Join-Path $Root '.github/workflows/validation.yml')).Replace(([string][char]13+[char]10),[string][char]10)
$Ci = [IO.File]::ReadAllText((Join-Path $Root '.github/workflows/ci.yml')).Replace(([string][char]13+[char]10),[string][char]10)
# Real read-only Git selection against owned synthetic commit objects; no
# source checkout, publication, policy stub or manually seeded path authority.
$Fixture=[IO.Path]::GetFullPath((Join-Path ([IO.Path]::GetTempPath()) ('hum-ci-policy-'+[Guid]::NewGuid().ToString('N'))))
if(Test-Path -LiteralPath $Fixture){throw 'ci_policy_test: fixture collision'}
[IO.Directory]::CreateDirectory($Fixture)|Out-Null
try {
  $null=Read-HumCiGit $Fixture @('init','-q')
  [IO.Directory]::CreateDirectory((Join-Path $Fixture 'src'))|Out-Null
  [IO.File]::WriteAllText((Join-Path $Fixture 'src/run.rs'),"base`n")
  $null=Read-HumCiGit $Fixture @('add','--','src/run.rs')
  $TreeA=(Read-HumCiGit $Fixture @('write-tree')).Trim()
  $Identity=@('-c','user.name=HumPolicyFixture','-c','user.email=fixture@example.invalid')
  $Base=(Read-HumCiGit $Fixture ($Identity+@('commit-tree',$TreeA,'-m','base'))).Trim()
  [IO.File]::WriteAllText((Join-Path $Fixture 'src/run.rs'),"changed`n")
  $null=Read-HumCiGit $Fixture @('add','--','src/run.rs')
  $TreeB=(Read-HumCiGit $Fixture @('write-tree')).Trim()
  $Head=(Read-HumCiGit $Fixture ($Identity+@('commit-tree',$TreeB,'-p',$Base,'-m','head'))).Trim()
  $Merge=(Read-HumCiGit $Fixture ($Identity+@('commit-tree',$TreeB,'-p',$Base,'-p',$Head,'-m','integration'))).Trim()
  $null=Read-HumCiGit $Fixture @('update-ref','HEAD',$Merge)
  $Selection=Get-HumCiSelection $Fixture $Base $Head $Merge
  Assert-Policy ($Selection.Profile -ceq 'runtime' -and $Selection.Tree -ceq $TreeB -and $Selection.Paths.Count -eq 1 -and $Selection.Paths[0] -ceq 'src/run.rs') 'actual Git inventory and integration tree select Runtime'
  Assert-PolicyRejects {Get-HumCiSelection $Fixture $Head $Base $Merge} 'substituted integration parents'
  Assert-PolicyRejects {Get-HumCiSelection $Fixture $Base $Head $Head} 'stale checkout identity'
  # Actual raw Git objects, not filesystem symlinks or a live submodule.
  $Blob=(Read-HumCiGit $Fixture @('rev-parse',"${Head}:src/run.rs")).Trim()
  foreach($Mode in @('100755','120000','160000')) {
    $Object=if($Mode -ceq '160000'){$Head}else{$Blob}
    $null=Read-HumCiGit $Fixture @('read-tree',$TreeA)
    $null=Read-HumCiGit $Fixture @('update-index','--cacheinfo',"$Mode,$Object,src/run.rs")
    $KindTree=(Read-HumCiGit $Fixture @('write-tree')).Trim()
    $KindHead=(Read-HumCiGit $Fixture ($Identity+@('commit-tree',$KindTree,'-p',$Base,'-m','kind'))).Trim()
    $KindMerge=(Read-HumCiGit $Fixture ($Identity+@('commit-tree',$KindTree,'-p',$Base,'-p',$KindHead,'-m','merge'))).Trim()
    $null=Read-HumCiGit $Fixture @('update-ref','HEAD',$KindMerge)
    Assert-Policy ((Get-HumCiSelection $Fixture $Base $KindHead $KindMerge).Profile -ceq 'full') "actual mode $Mode selects Full"
  }
  foreach($Path in @('src/new_unmapped.rs','examples/new_unmapped.hum','fixtures/new_unmapped.hum')) {
    $null=Read-HumCiGit $Fixture @('read-tree',$TreeA)
    $null=Read-HumCiGit $Fixture @('update-index','--add','--cacheinfo',"100644,$Blob,$Path")
    $NewTree=(Read-HumCiGit $Fixture @('write-tree')).Trim()
    $NewHead=(Read-HumCiGit $Fixture ($Identity+@('commit-tree',$NewTree,'-p',$Base,'-m','addition'))).Trim()
    $null=Read-HumCiGit $Fixture @('update-ref','HEAD',$NewHead)
    Assert-Policy ((Get-HumCiPushSelection $Fixture $Base $NewHead).Profile -ceq 'full') 'unregistered prefix addition cannot admit itself'
  }
  # Decision 0025: additions under owned prefixes classify by path.
  $null=Read-HumCiGit $Fixture @('read-tree',$TreeA)
  $null=Read-HumCiGit $Fixture @('update-index','--add','--cacheinfo',"100644,$Blob,docs/new_policy.md")
  $DocsAddTree=(Read-HumCiGit $Fixture @('write-tree')).Trim()
  $DocsAddHead=(Read-HumCiGit $Fixture ($Identity+@('commit-tree',$DocsAddTree,'-p',$Base,'-m','docs-addition'))).Trim()
  $null=Read-HumCiGit $Fixture @('update-ref','HEAD',$DocsAddHead)
  Assert-Policy ((Get-HumCiPushSelection $Fixture $Base $DocsAddHead).Profile -ceq 'language') 'owned-prefix addition classifies by path'
  $null=Read-HumCiGit $Fixture @('read-tree',$TreeA)
  $null=Read-HumCiGit $Fixture @('update-index','--force-remove','--','src/run.rs')
  $DeletedTree=(Read-HumCiGit $Fixture @('write-tree')).Trim()
  $Deleted=(Read-HumCiGit $Fixture ($Identity+@('commit-tree',$DeletedTree,'-p',$Base,'-m','deletion'))).Trim()
  $null=Read-HumCiGit $Fixture @('update-ref','HEAD',$Deleted)
  Assert-Policy ((Get-HumCiPushSelection $Fixture $Base $Deleted).Profile -ceq 'runtime') 'registered deletion classifies by path'
  $null=Read-HumCiGit $Fixture @('update-index','--add','--cacheinfo',"100644,$Blob,src/parser.rs")
  $RenameTree=(Read-HumCiGit $Fixture @('write-tree')).Trim()
  $Renamed=(Read-HumCiGit $Fixture ($Identity+@('commit-tree',$RenameTree,'-p',$Base,'-m','rename'))).Trim()
  $null=Read-HumCiGit $Fixture @('update-ref','HEAD',$Renamed)
  $RenameSelection=Get-HumCiPushSelection $Fixture $Base $Renamed
  Assert-Policy ($RenameSelection.Profile -ceq 'compiler' -and $RenameSelection.Paths -ccontains 'src/run.rs' -and $RenameSelection.Paths -ccontains 'src/parser.rs') 'both rename sides participate and the max rank wins'
  # Decision 0025: mode/type changes stay Full even under owned prefixes.
  foreach($ModeCase in @(@('100755','executable bit'),@('120000','symlink'),@('160000','gitlink'))) {
    $Mode=$ModeCase[0]
    $null=Read-HumCiGit $Fixture @('read-tree',$TreeA)
    $ModeObject=if($Mode -ceq '160000'){$Base}else{$Blob}
    $null=Read-HumCiGit $Fixture @('update-index','--add','--cacheinfo',"$Mode,$ModeObject,docs/tool_link")
    $ModeTree=(Read-HumCiGit $Fixture @('write-tree')).Trim()
    $ModeHead=(Read-HumCiGit $Fixture ($Identity+@('commit-tree',$ModeTree,'-p',$Base,'-m','mode-add'))).Trim()
    $null=Read-HumCiGit $Fixture @('update-ref','HEAD',$ModeHead)
    Assert-Policy ((Get-HumCiPushSelection $Fixture $Base $ModeHead).Profile -ceq 'full') "owned-prefix $($ModeCase[1]) addition selects Full"
  }
  # Decision 0025: deletions under owned prefixes classify by path.
  $null=Read-HumCiGit $Fixture @('read-tree',$TreeB)
  $null=Read-HumCiGit $Fixture @('update-index','--add','--cacheinfo',"100644,$Blob,docs/removable.md")
  $DocsBase=(Read-HumCiGit $Fixture ($Identity+@('commit-tree',(Read-HumCiGit $Fixture @('write-tree')).Trim(),'-p',$Base,'-m','docs-base'))).Trim()
  $null=Read-HumCiGit $Fixture @('update-index','--force-remove','--','docs/removable.md')
  $DocsDelTree=(Read-HumCiGit $Fixture @('write-tree')).Trim()
  $DocsDel=(Read-HumCiGit $Fixture ($Identity+@('commit-tree',$DocsDelTree,'-p',$DocsBase,'-m','docs-deletion'))).Trim()
  $null=Read-HumCiGit $Fixture @('update-ref','HEAD',$DocsDel)
  Assert-Policy ((Get-HumCiPushSelection $Fixture $DocsBase $DocsDel).Profile -ceq 'language') 'owned-prefix deletion classifies by path'
  # Complete multi-commit range, including a policy edit reverted before head.
  # Decision 0025: the policy script keeps a code-level profile, so the range's
  # max rank comes from the src/run.rs modification, not the policy add/revert.
  $null=Read-HumCiGit $Fixture @('read-tree',$TreeB)
  $null=Read-HumCiGit $Fixture @('update-index','--add','--cacheinfo',"100644,$Blob,tools/check_ci_policy.ps1")
  $PolicyTree=(Read-HumCiGit $Fixture @('write-tree')).Trim()
  $PolicyCommit=(Read-HumCiGit $Fixture ($Identity+@('commit-tree',$PolicyTree,'-p',$Head,'-m','policy'))).Trim()
  $Revert=(Read-HumCiGit $Fixture ($Identity+@('commit-tree',$TreeB,'-p',$PolicyCommit,'-m','revert'))).Trim()
  $null=Read-HumCiGit $Fixture @('update-ref','HEAD',$Revert)
  Assert-Policy ((Get-HumCiPushSelection $Fixture $Base $Revert).Profile -ceq 'runtime') 'reverted policy in earlier push commit classifies by remaining changes'
  $Again=(Read-HumCiGit $Fixture ($Identity+@('commit-tree',$TreeA,'-p',$Head,'-m','ordinary'))).Trim()
  $null=Read-HumCiGit $Fixture @('update-ref','HEAD',$Again)
  Assert-Policy ((Get-HumCiPushSelection $Fixture $Base $Again).Profile -ceq 'runtime') 'multi-commit ordinary push (net empty) executes Runtime'
  Assert-Policy ((Get-HumCiPushSelection $Fixture ('0'*40) $Again).Profile -ceq 'full') 'missing pre-push history selects Full'
  Assert-Policy ((Get-HumCiPushSelection $Fixture ('f'*40) $Again).Profile -ceq 'full') 'unresolved pre-push history selects Full'
  $Raw=Read-HumCiGit $Fixture @('diff','--no-ext-diff','--no-textconv','--no-renames','--raw','--no-abbrev','-z',$Base,$Head,'--')
  $Rows=@(ConvertFrom-HumCiRawChanges $Raw)
  Assert-Policy ($Rows.Count -eq 1 -and (Get-HumCiChangeProfile $Rows) -ceq 'runtime') 'actual raw modification parsed'
  foreach($Bad in @($Raw.TrimEnd([char]0),($Raw+':malformed'+[char]0+'src/parser.rs'+[char]0),($Raw+$Raw),$Raw.Replace('100644','000000'))) {
    $Published=New-Object 'Collections.Generic.List[object]';$Caught=$false
    try {ConvertFrom-HumCiRawChanges $Bad|ForEach-Object{$Published.Add($_)}}catch{$Caught=$true}
    Assert-Policy ($Caught -and $Published.Count -eq 0) "complete raw validation precedes publication: rejected=$Caught;published=$($Published.Count)"
  }
  # Execute the actual main-push admission block with real accepted-policy
  # loading and real Git history. Only remote health metadata is substituted.
  $PushStart=$Ci.IndexOf('          $SelectedProfile = $env:HUM_SELECTED_PROFILE',[StringComparison]::Ordinal)
  $PushEnd=$Ci.IndexOf('          if ($Mode -ceq ''fast'') {',$PushStart,[StringComparison]::Ordinal)
  Assert-Policy ($PushStart -ge 0 -and $PushEnd -gt $PushStart) 'main-push workflow owner'
  $PushCode=($Ci.Substring($PushStart,$PushEnd-$PushStart) -split "`n"|ForEach-Object{if($_.StartsWith('          ')){$_.Substring(10)}else{$_}})-join "`n"
  $PolicyFile=Join-Path $Fixture 'accepted-policy.ps1'
  [IO.File]::WriteAllText($PolicyFile,[IO.File]::ReadAllText((Join-Path $PSScriptRoot 'check_ci_policy.ps1')))
  $PolicyBlob=(Read-HumCiGit $Fixture @('hash-object','-w','--',$PolicyFile)).Trim()
  $null=Read-HumCiGit $Fixture @('read-tree',$TreeA)
  $null=Read-HumCiGit $Fixture @('update-index','--add','--cacheinfo',"100644,$PolicyBlob,tools/check_ci_policy.ps1")
  $AcceptedTree=(Read-HumCiGit $Fixture @('write-tree')).Trim()
  $Accepted=(Read-HumCiGit $Fixture ($Identity+@('commit-tree',$AcceptedTree,'-p',$Base,'-m','accepted-policy'))).Trim()
  $null=Read-HumCiGit $Fixture @('update-index','--cacheinfo',"100644,$Blob,src/run.rs")
  $OrdinaryTree=(Read-HumCiGit $Fixture @('write-tree')).Trim()
  $Ordinary=(Read-HumCiGit $Fixture ($Identity+@('commit-tree',$OrdinaryTree,'-p',$Accepted,'-m','ordinary-push'))).Trim()
  [IO.File]::WriteAllText($PolicyFile,"throw 'candidate policy must never execute'`n")
  $PoisonBlob=(Read-HumCiGit $Fixture @('hash-object','-w','--',$PolicyFile)).Trim()
  $null=Read-HumCiGit $Fixture @('update-index','--cacheinfo',"100644,$PoisonBlob,tools/check_ci_policy.ps1")
  $PoisonTree=(Read-HumCiGit $Fixture @('write-tree')).Trim()
  $Poison=(Read-HumCiGit $Fixture ($Identity+@('commit-tree',$PoisonTree,'-p',$Ordinary,'-m','proposed-policy'))).Trim()
  $SavedPush=@{}
  foreach($Key in @('HUM_SELECTED_PROFILE','HUM_CI_EVENT_NAME','HUM_CI_EVENT_REF','HUM_CI_BASE_SHA','HUM_CI_HEAD_SHA','RUNNER_TEMP','GITHUB_STEP_SUMMARY','GITHUB_OUTPUT','GITHUB_REPOSITORY','GITHUB_RUN_ID','GITHUB_RUN_ATTEMPT')){$SavedPush[$Key]=[Environment]::GetEnvironmentVariable($Key,'Process')}
  Push-Location $Fixture
  try {
    $env:HUM_SELECTED_PROFILE='full';$env:HUM_CI_EVENT_NAME='push';$env:HUM_CI_EVENT_REF='refs/heads/main'
    $env:RUNNER_TEMP=$Fixture;$env:GITHUB_REPOSITORY='owner/repo';$env:GITHUB_RUN_ID='42';$env:GITHUB_RUN_ATTEMPT='1'
    $env:GITHUB_STEP_SUMMARY=Join-Path $Fixture 'summary.txt';$env:GITHUB_OUTPUT=Join-Path $Fixture 'output.txt'
    $GhState = Install-HumCiTestGhMock
    # Decision 0025: the push range Accepted..Poison holds the Ordinary commit
    # (src/run.rs, runtime) plus the poisoned policy modification (language);
    # the max rank wins. The mechanism under test is that the accepted policy
    # is consumed, never the poisoned candidate.
    foreach($Case in @(@($Accepted,$Ordinary,'runtime'),@($Accepted,$Poison,'runtime'),@($Base,$Head,'full'),@(('0'*40),$Ordinary,'full'))){
      $env:HUM_CI_BASE_SHA=$Case[0];$env:HUM_CI_HEAD_SHA=$Case[1];$global:HumCiTestHealthConclusion='success'
      $null=Read-HumCiGit $Fixture @('update-ref','HEAD',$Case[1])
      [IO.File]::WriteAllText($env:GITHUB_OUTPUT,'')
      & { $Mode='full'; . ([scriptblock]::Create($PushCode)) }
      $Lines=[IO.File]::ReadAllLines($env:GITHUB_OUTPUT)
      Assert-Policy ($Lines -ccontains "profile=$($Case[2])") 'actual push caller consumes accepted policy or Full fallback'
      # Decision 0025 amendment (2026-09-23, boolean transport): the push
      # classify step publishes boundary_required (true/false) computed from
      # the ACCEPTED BASE policy's trigger function, never the path inventory.
      # The runtime cases' ranges hold src/run.rs (not a boundary consumer),
      # so the boolean must be false. A PR editing the trigger function cannot
      # change its own decision.
      if ($Case[2] -ceq 'runtime') {
        Assert-Policy ($Lines -ccontains 'boundary_required=false') 'push classify publishes boundary_required=false for non-consumer range'
      }
    }
    $env:HUM_CI_BASE_SHA=$Accepted;$env:HUM_CI_HEAD_SHA=$Ordinary;$global:HumCiTestHealthConclusion='failure'
    $null=Read-HumCiGit $Fixture @('update-ref','HEAD',$Ordinary)
    [IO.File]::WriteAllText($env:GITHUB_OUTPUT,'')
    Assert-PolicyRejects { & { $Mode='full'; . ([scriptblock]::Create($PushCode)) } } 'actual normal push rejects failed health'
    Assert-Policy ([IO.File]::ReadAllText($env:GITHUB_OUTPUT).Length -eq 0) 'failed health publishes no selected mode'
    Assert-Policy (@(Get-ChildItem -LiteralPath $Fixture -Filter 'hum-accepted-push-policy-*').Count -eq 0) 'accepted-policy disposable files removed'
  } finally {
    Remove-HumCiTestGhMock $GhState
    foreach($Key in $SavedPush.Keys){[Environment]::SetEnvironmentVariable($Key,$SavedPush[$Key],'Process')}
    Pop-Location
  }
} finally {
  $Temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar)+[IO.Path]::DirectorySeparatorChar
  if(-not $Fixture.StartsWith($Temp,[StringComparison]::OrdinalIgnoreCase)){throw 'ci_policy_test: cleanup ownership'}
  Remove-Item -LiteralPath $Fixture -Recurse -Force
}
Assert-Policy (-not(Test-Path -LiteralPath $Fixture)) 'owned Git fixture removed'
$Ci = [IO.File]::ReadAllText((Join-Path $Root '.github/workflows/ci.yml')).Replace(([string][char]13+[char]10),[string][char]10)
$Source = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'check_all.ps1')).Replace(([string][char]13+[char]10),[string][char]10)
foreach($Yaml in @($Workflow,$Ci)) {
  $Blocks=@([regex]::Matches($Yaml,'(?m)^        run: \|\n(?<body>(?:          [^\n]*\n|\n)*)'))
  Assert-Policy ($Blocks.Count -gt 0) 'workflow script owners found'
  foreach($Block in $Blocks){
    $Body=($Block.Groups['body'].Value -split "`n"|ForEach-Object{if($_.StartsWith('          ')){$_.Substring(10)}else{$_}})-join "`n"
    # Existing push-only script contains these GitHub template substitutions.
    # This checks shell syntax after representative interpolation, not API access.
    $Body=$Body.Replace('${{ github.repository }}','owner/repo')
    $Body=$Body.Replace('${{ github.workspace }}','/workspace/repo')
    $Tokens=$null;$Errors=$null
    $null=[Management.Automation.Language.Parser]::ParseInput($Body,[ref]$Tokens,[ref]$Errors)
    Assert-Policy ($Errors.Count -eq 0) 'actual workflow PowerShell body parses'
  }
}
# Exercise the actual aggregate's script, not a duplicate acceptance validator.
$AggregateMatch = [regex]::Match($Workflow, '(?ms)^      - name: Require explicit success\n.*?        run: \|\n(?<body>.*)\z')
Assert-Policy $AggregateMatch.Success 'aggregate owner exists'
$AggregateSource = ($AggregateMatch.Groups['body'].Value -split "`n" | ForEach-Object { if ($_.StartsWith('          ')) { $_.Substring(10) } else { $_ } }) -join "`n"
$Aggregate = [scriptblock]::Create($AggregateSource)
$OriginalNeeds = [Environment]::GetEnvironmentVariable('HUM_CI_NEEDS','Process')
$SavedProvenance = @{}
foreach($Key in @('GITHUB_SHA','GITHUB_RUN_ID','GITHUB_RUN_ATTEMPT','GITHUB_EVENT_NAME')) { $SavedProvenance[$Key]=[Environment]::GetEnvironmentVariable($Key,'Process') }
try {
  $env:GITHUB_SHA='a'*40;$env:GITHUB_RUN_ID='42';$env:GITHUB_RUN_ATTEMPT='1';$env:GITHUB_EVENT_NAME='pull_request'
  foreach ($Outcome in @('success','failure','cancelled','skipped','timed_out','')) {
    $Needs = [ordered]@{ plan = @{ result='success'; outputs=@{profile='runtime';integration=('a'*40);tree=('b'*40);base=('c'*40);head=('d'*40);run='42';attempt='1'} }; evaluate = @{result=$Outcome}; windows_mutations = @{result='skipped'}; windows_corpus = @{result='skipped'}; ubuntu_corpus = @{result='skipped'} }
    $env:HUM_CI_NEEDS = $Needs | ConvertTo-Json -Depth 6 -Compress
    if ($Outcome -ceq 'success') { & $Aggregate; Assert-Policy $true 'honest aggregate' }
    else { Assert-PolicyRejects $Aggregate "aggregate $Outcome" }
  }
  foreach ($Mutation in @('missing','extra','plan-failed','tree-missing','profile-missing','head-missing','stale-attempt','stale-integration')) {
    $Needs = @{ plan = @{ result='success'; outputs=@{profile='runtime';integration=('a'*40);tree=('b'*40);base=('c'*40);head=('d'*40);run='42';attempt='1'} }; evaluate = @{result='success'}; windows_mutations = @{result='skipped'}; windows_corpus = @{result='skipped'}; ubuntu_corpus = @{result='skipped'} }
    switch ($Mutation) {
      'missing' { $Needs.Remove('evaluate') }
      'extra' { $Needs.extra = @{ result='success' } }
      'plan-failed' { $Needs.plan.result = 'failure' }
      'tree-missing' { $Needs.plan.outputs.Remove('tree') }
      'profile-missing' { $Needs.plan.outputs.Remove('profile') }
      'head-missing' { $Needs.plan.outputs.Remove('head') }
      'stale-attempt' { $Needs.plan.outputs.attempt='2' }
      'stale-integration' { $Needs.plan.outputs.integration='e'*40 }
    }
    $env:HUM_CI_NEEDS = $Needs | ConvertTo-Json -Depth 6 -Compress
    Assert-PolicyRejects $Aggregate "aggregate $Mutation"
  }
  $Identity = "windows-latest|full|$('a'*40)|$('b'*40)|42|1|$('e'*64)"
  $UbuntuIdentity = "ubuntu-latest|full|$('a'*40)|$('b'*40)|42|1|$('9'*64)"
  $Needs = [ordered]@{
    plan = @{result='success'; outputs=@{profile='full';integration=('a'*40);tree=('b'*40);base=('c'*40);head=('d'*40);run='42';attempt='1'}}
    evaluate = @{result='success'; outputs=@{windows_full_main="main|$Identity|$('1'*64)";ubuntu_full_main="main|$UbuntuIdentity|$('5'*64)|48"}}
    windows_mutations = @{result='success'; outputs=@{proof="mutations|$Identity|$('2'*64)";artifact_id='46'}}
    windows_corpus = @{result='success'; outputs=@{proof="corpus|$Identity|$('3'*64)|$('4'*64)|47";artifact_id='47'}}
    ubuntu_corpus = @{result='success'; outputs=@{proof="corpus|$UbuntuIdentity|$('6'*64)|$('7'*64)|49"}}
  }
  $HonestSplit = $Needs | ConvertTo-Json -Depth 6 -Compress
  $env:HUM_CI_NEEDS = $HonestSplit
  & $Aggregate
  Assert-Policy $true 'honest joined Windows and Ubuntu Full PR'
  foreach ($Route in @(@('pull_request','runtime'),@('schedule','full'),@('workflow_dispatch','full'))) {
    $Needs = $HonestSplit | ConvertFrom-Json -AsHashtable
    $Needs.plan.outputs.profile = $Route[1]
    $Needs.evaluate.outputs.Clear()
    foreach ($Role in @('windows_mutations','windows_corpus','ubuntu_corpus')) {
      $Needs[$Role] = @{result='skipped';outputs=@{}}
    }
    $env:GITHUB_EVENT_NAME = $Route[0]
    try {
      $env:HUM_CI_NEEDS = $Needs | ConvertTo-Json -Depth 6 -Compress
      & $Aggregate
      Assert-Policy $true "honest skipped sidecars for $($Route[0])/$($Route[1])"
    } finally { $env:GITHUB_EVENT_NAME = 'pull_request' }
  }
  foreach ($Defect in @('missing job','missing result','failed','skipped','cancelled','timed out','missing main','missing mutations',
      'same role','same transcript','foreign platform','foreign tree','foreign integration','foreign run',
      'stale attempt','different toolchain','missing corpus','wrong corpus role','foreign corpus tree',
      'stale corpus attempt','foreign corpus toolchain','corpus copies main','corpus copies mutations',
      'missing compiler hash','wrong event','wrong profile',
      'missing corpus job','missing corpus result','failed corpus','skipped corpus','cancelled corpus','timed out corpus',
      'foreign corpus integration','foreign corpus run','foreign corpus platform','foreign corpus output','foreign mutation output',
      'missing corpus artifact','invalid corpus artifact','missing upload output','invalid upload output','mismatched upload output',
      'missing mutation upload','invalid mutation upload','copied mutation upload','copied Ubuntu main upload','copied Ubuntu corpus upload',
      'artifact outside Full route','corpus outside Full route')) {
    $Needs = $HonestSplit | ConvertFrom-Json -AsHashtable
    $MutationJob = $Needs.windows_mutations
    $Proof = $MutationJob.outputs.proof
    $CorpusJob = $Needs.windows_corpus
    $Corpus = $CorpusJob.outputs.proof
    switch ($Defect) {
      'missing job' { [void]$Needs.Remove('windows_mutations') }
      'missing result' { [void]$MutationJob.Remove('result') }
      'failed' { $MutationJob.result = 'failure' }
      'skipped' { $MutationJob.result = 'skipped' }
      'cancelled' { $MutationJob.result = 'cancelled' }
      'timed out' { $MutationJob.result = 'timed_out' }
      'missing main' { [void]$Needs.evaluate.outputs.Remove('windows_full_main') }
      'missing mutations' { [void]$MutationJob.outputs.Remove('proof') }
      'same role' { $MutationJob.outputs.proof = $Proof.Replace('mutations|','main|') }
      'same transcript' { $MutationJob.outputs.proof = $Proof.Replace(('2'*64),('1'*64)) }
      'foreign platform' { $MutationJob.outputs.proof = $Proof.Replace('windows-latest','ubuntu-latest') }
      'foreign tree' { $MutationJob.outputs.proof = $Proof.Replace(('b'*40),('f'*40)) }
      'foreign integration' { $MutationJob.outputs.proof = $Proof.Replace(('a'*40),('f'*40)) }
      'foreign run' { $MutationJob.outputs.proof = $Proof.Replace('|42|','|43|') }
      'stale attempt' { $MutationJob.outputs.proof = $Proof.Replace('|42|1|','|42|2|') }
      'different toolchain' { $MutationJob.outputs.proof = $Proof.Replace(('e'*64),('f'*64)) }
      'missing corpus' { [void]$CorpusJob.outputs.Remove('proof') }
      'wrong corpus role' { $CorpusJob.outputs.proof = $Corpus.Replace('corpus|','mutations|') }
      'foreign corpus tree' { $CorpusJob.outputs.proof = $Corpus.Replace(('b'*40),('f'*40)) }
      'stale corpus attempt' { $CorpusJob.outputs.proof = $Corpus.Replace('|42|1|','|42|2|') }
      'foreign corpus toolchain' { $CorpusJob.outputs.proof = $Corpus.Replace(('e'*64),('f'*64)) }
      'corpus copies main' { $CorpusJob.outputs.proof = $Corpus.Replace(('3'*64),('1'*64)) }
      'corpus copies mutations' { $CorpusJob.outputs.proof = $Corpus.Replace(('3'*64),('2'*64)) }
      'missing compiler hash' { $CorpusJob.outputs.proof = $Corpus.Replace(('|' + '4'*64),'') }
      'wrong event' { $env:GITHUB_EVENT_NAME = 'schedule' }
      'wrong profile' { $Needs.plan.outputs.profile = 'runtime' }
      'missing corpus job' { [void]$Needs.Remove('windows_corpus') }
      'missing corpus result' { [void]$CorpusJob.Remove('result') }
      'failed corpus' { $CorpusJob.result = 'failure' }
      'skipped corpus' { $CorpusJob.result = 'skipped' }
      'cancelled corpus' { $CorpusJob.result = 'cancelled' }
      'timed out corpus' { $CorpusJob.result = 'timed_out' }
      'foreign corpus integration' { $CorpusJob.outputs.proof = $Corpus.Replace(('a'*40),('f'*40)) }
      'foreign corpus run' { $CorpusJob.outputs.proof = $Corpus.Replace('|42|','|43|') }
      'foreign corpus platform' { $CorpusJob.outputs.proof = $Corpus.Replace('windows-latest','ubuntu-latest') }
      'foreign corpus output' { $CorpusJob.outputs.other = $Corpus }
      'foreign mutation output' { $MutationJob.outputs.corpus_proof = $Corpus }
      'missing corpus artifact' { $CorpusJob.outputs.proof = $Corpus.Substring(0,$Corpus.Length-3) }
      'invalid corpus artifact' { $CorpusJob.outputs.proof = $Corpus.Substring(0,$Corpus.Length-2) + '047' }
      'missing upload output' { [void]$CorpusJob.outputs.Remove('artifact_id') }
      'invalid upload output' { $CorpusJob.outputs.artifact_id = 47 }
      'mismatched upload output' { $CorpusJob.outputs.artifact_id = '50' }
      'missing mutation upload' { [void]$MutationJob.outputs.Remove('artifact_id') }
      'invalid mutation upload' { $MutationJob.outputs.artifact_id = '0' }
      'copied mutation upload' {
        $CorpusJob.outputs.artifact_id = '46'
        $CorpusJob.outputs.proof = $Corpus.Substring(0,$Corpus.Length-2) + '46'
      }
      'copied Ubuntu main upload' {
        $CorpusJob.outputs.artifact_id = '48'
        $CorpusJob.outputs.proof = $Corpus.Substring(0,$Corpus.Length-2) + '48'
      }
      'copied Ubuntu corpus upload' {
        $CorpusJob.outputs.artifact_id = '49'
        $CorpusJob.outputs.proof = $Corpus.Substring(0,$Corpus.Length-2) + '49'
      }
      { $_ -cin @('artifact outside Full route','corpus outside Full route') } {
        $Needs.plan.outputs.profile = 'runtime'
        $Needs.evaluate.outputs.Clear()
        foreach ($Role in @('windows_mutations','windows_corpus','ubuntu_corpus')) {
          $Needs[$Role] = @{result='skipped';outputs=@{}}
        }
        if ($Defect -ceq 'artifact outside Full route') { $Needs.windows_corpus.outputs.artifact_id = '47' }
        else { $Needs.windows_corpus.outputs.proof = $Corpus }
      }
    }
    try {
      $env:HUM_CI_NEEDS = $Needs | ConvertTo-Json -Depth 6 -Compress
      Assert-Policy ($env:HUM_CI_NEEDS -cne $HonestSplit -or $Defect -ceq 'wrong event') "initialized Windows Full join defect: $Defect"
      Assert-PolicyRejects $Aggregate "Windows Full join rejects: $Defect"
    } finally { $env:GITHUB_EVENT_NAME = 'pull_request' }
  }
  foreach ($Defect in @('missing job','failed corpus','skipped corpus','cancelled corpus','missing main','missing corpus',
      'wrong main role','foreign platform','foreign tree','foreign integration','foreign run','stale attempt',
      'different toolchain','copied transcript','copied artifact','missing compiler hash','missing main artifact',
      'missing corpus artifact','foreign output','outside route')) {
    $Needs = $HonestSplit | ConvertFrom-Json -AsHashtable
    $CorpusJob = $Needs.ubuntu_corpus
    $Proof = $CorpusJob.outputs.proof
    $Main = $Needs.evaluate.outputs.ubuntu_full_main
    switch ($Defect) {
      'missing job' { [void]$Needs.Remove('ubuntu_corpus') }
      'failed corpus' { $CorpusJob.result = 'failure' }
      'skipped corpus' { $CorpusJob.result = 'skipped' }
      'cancelled corpus' { $CorpusJob.result = 'cancelled' }
      'missing main' { [void]$Needs.evaluate.outputs.Remove('ubuntu_full_main') }
      'missing corpus' { [void]$CorpusJob.outputs.Remove('proof') }
      'wrong main role' { $Needs.evaluate.outputs.ubuntu_full_main = $Main.Replace('main|','corpus|') }
      'foreign platform' { $CorpusJob.outputs.proof = $Proof.Replace('ubuntu-latest','windows-latest') }
      'foreign tree' { $CorpusJob.outputs.proof = $Proof.Replace(('b'*40),('f'*40)) }
      'foreign integration' { $CorpusJob.outputs.proof = $Proof.Replace(('a'*40),('f'*40)) }
      'foreign run' { $CorpusJob.outputs.proof = $Proof.Replace('|42|','|43|') }
      'stale attempt' { $CorpusJob.outputs.proof = $Proof.Replace('|42|1|','|42|2|') }
      'different toolchain' { $CorpusJob.outputs.proof = $Proof.Replace(('9'*64),('f'*64)) }
      'copied transcript' { $CorpusJob.outputs.proof = $Proof.Replace(('6'*64),('5'*64)) }
      'copied artifact' { $CorpusJob.outputs.proof = $Proof.Substring(0,$Proof.Length-2) + '48' }
      'missing compiler hash' { $CorpusJob.outputs.proof = $Proof.Replace(('|' + '7'*64),'') }
      'missing main artifact' { $Needs.evaluate.outputs.ubuntu_full_main = $Main.Substring(0,$Main.Length-3) }
      'missing corpus artifact' { $CorpusJob.outputs.proof = $Proof.Substring(0,$Proof.Length-3) }
      'foreign output' { $CorpusJob.outputs.other = $Proof }
      'outside route' {
        $Needs.plan.outputs.profile = 'runtime'
        $Needs.windows_mutations = @{result='skipped'}
        $Needs.windows_corpus = @{result='skipped'}
        [void]$Needs.evaluate.outputs.Remove('windows_full_main')
      }
    }
    $env:HUM_CI_NEEDS = $Needs | ConvertTo-Json -Depth 6 -Compress
    Assert-Policy ($env:HUM_CI_NEEDS -cne $HonestSplit) "initialized Ubuntu Full join defect: $Defect"
    Assert-PolicyRejects $Aggregate "Ubuntu Full join rejects: $Defect"
  }
  foreach ($Case in @(
      @('"ubuntu_corpus":{','"UBUNTU_CORPUS":null,"ubuntu_corpus":{'),
      @('"ubuntu_full_main":"main|','"UBUNTU_FULL_MAIN":null,"ubuntu_full_main":"main|'),
      @('"proof":"corpus|','"PROOF":null,"proof":"corpus|'),
      @('"windows_mutations":{','"windows_mutations":null,"windows_mutations":{'),
      @('"proof":"mutations|','"PROOF":null,"proof":"mutations|'),
      @('"windows_corpus":{','"WINDOWS_CORPUS":null,"windows_corpus":{'),
      @('"artifact_id":"47"','"ARTIFACT_ID":"46","artifact_id":"47"'))) {
    $env:HUM_CI_NEEDS = $HonestSplit.Replace($Case[0],$Case[1])
    Assert-Policy ($env:HUM_CI_NEEDS -cne $HonestSplit) 'initialized duplicate Full proof'
    Assert-PolicyRejects $Aggregate 'duplicate Full job or proof field rejects'
  }
} finally {
  [Environment]::SetEnvironmentVariable('HUM_CI_NEEDS',$OriginalNeeds,'Process')
  foreach($Key in $SavedProvenance.Keys) { [Environment]::SetEnvironmentVariable($Key,$SavedProvenance[$Key],'Process') }
}

# Exercise each actual completion owner with modeled runner capture metadata.
$MutationMatch = [regex]::Match($Workflow, '(?ms)^      - name: Confirm Windows mutation completion\n.*?        run: \|\n(?<body>.*?)(?=^  windows_corpus:)')
Assert-Policy $MutationMatch.Success 'Windows mutation completion owner exists'
$MutationSource = ($MutationMatch.Groups['body'].Value -split '\n' | ForEach-Object {
  if ($_.StartsWith('          ')) { $_.Substring(10) } else { $_ }
}) -join [char]10
& {
  . (Import-PolicyTestFunction $MutationSource 'Get-WindowsMutationCompletedProof')
  $Proof = "mutations|windows-latest|full|$('a'*40)|$('b'*40)|42|1|$('e'*64)|$('2'*64)"
  $Rows = @{
    mutations = @{outcome='success';conclusion='success';outputs=@{proof=$Proof}}
    retain_mutations = @{outcome='success';conclusion='success';outputs=@{'artifact-id'='46'}}
  }
  $InvokeMutationCompletion = { Get-WindowsMutationCompletedProof ($Rows | ConvertTo-Json -Depth 5 -Compress | ConvertFrom-Json) }
  Assert-Policy ((& $InvokeMutationCompletion) -ceq $Proof) 'Windows mutation publishes completed and retained proof'
  foreach ($Step in @('mutations','retain_mutations')) {
    foreach ($Field in @('outcome','conclusion')) {
      $Rows[$Step][$Field] = 'failure'
      Assert-PolicyRejects $InvokeMutationCompletion "Windows mutations reject failed $Step $Field"
      $Rows[$Step][$Field] = 'success'
    }
  }
  $Rows.retain_mutations.outputs.Clear()
  Assert-PolicyRejects $InvokeMutationCompletion 'Windows mutations reject missing upload identity'
}

$CorpusMatch = [regex]::Match($Workflow, '(?ms)^      - name: Confirm Windows corpus completion\n.*?        run: \|\n(?<body>.*?)(?=^  required:)')
Assert-Policy $CorpusMatch.Success 'Windows corpus completion owner exists'
$CorpusSource = ($CorpusMatch.Groups['body'].Value -split '\n' | ForEach-Object {
  if ($_.StartsWith('          ')) { $_.Substring(10) } else { $_ }
}) -join [char]10
& {
  . (Import-PolicyTestFunction $CorpusSource 'Get-WindowsCorpusCompletedProof')
  function Assert-HumCaptureComplete($Request) {
    if (-not $Captures.ContainsKey($Request.CaptureDirectory)) { throw 'modeled retained capture is absent' }
    $Captures[$Request.CaptureDirectory]
  }
  $Proof = "corpus|windows-latest|full|$('a'*40)|$('b'*40)|42|1|$('e'*64)|$('3'*64)|$('4'*64)"
  $Rows = @{
    corpus = @{outcome='success';conclusion='success';outputs=@{proof=$Proof;capture_dir='corpus';toolchain_dir='toolchain'}}
    retain_corpus = @{outcome='success';conclusion='success';outputs=@{'artifact-id'='47'}}
  }
  $Captures = @{
    corpus = @{CaseName='ci-windows-corpus';ExitCode=0;TimedOut=$false;StdoutSha256=('3'*64)}
    toolchain = @{CaseName='ci-windows-corpus-toolchain';ExitCode=0;TimedOut=$false;StdoutSha256=('e'*64)}
  }
  $InvokeCorpusCompletion = { Get-WindowsCorpusCompletedProof ($Rows | ConvertTo-Json -Depth 5 -Compress | ConvertFrom-Json) }
  Assert-Policy ((& $InvokeCorpusCompletion) -ceq "$Proof|47") 'Windows corpus publishes completed and retained proof'
  foreach ($Step in @('corpus','retain_corpus')) {
    foreach ($Field in @('outcome','conclusion')) {
      $Rows[$Step][$Field] = 'failure'
      Assert-PolicyRejects $InvokeCorpusCompletion "Windows corpus rejects failed $Step $Field"
      $Rows[$Step][$Field] = 'success'
    }
  }
  foreach ($Kind in @('corpus','toolchain')) {
    $SavedCapture = $Captures[$Kind]
    [void]$Captures.Remove($Kind)
    Assert-PolicyRejects $InvokeCorpusCompletion "Windows corpus rejects missing $Kind capture despite upload"
    $Captures[$Kind] = $SavedCapture
    foreach ($Wrong in @(@('StdoutSha256',('f'*64)),@('CaseName','foreign'),@('ExitCode',1),@('TimedOut',$true))) {
      $Field = $Wrong[0]
      $Saved = $SavedCapture[$Field]
      $SavedCapture[$Field] = $Wrong[1]
      Assert-PolicyRejects $InvokeCorpusCompletion "Windows corpus rejects foreign $Kind $Field"
      $SavedCapture[$Field] = $Saved
    }
  }
  foreach ($Id in @($null,'','0','047','47,48',47)) {
    $Rows.retain_corpus.outputs.'artifact-id' = $Id
    Assert-PolicyRejects $InvokeCorpusCompletion 'Windows corpus rejects invalid upload identity'
  }
  $Rows.retain_corpus.outputs.'artifact-id' = '47'
  [void]$Rows.corpus.outputs.Remove('proof')
  Assert-PolicyRejects $InvokeCorpusCompletion 'Windows corpus rejects absent corpus proof'
}

$UbuntuCompletionMatch = [regex]::Match($Workflow, '(?ms)^      - name: Confirm Ubuntu corpus completion\n.*?        run: \|\n(?<body>.*?)(?=^  windows_mutations:)')
Assert-Policy $UbuntuCompletionMatch.Success 'Ubuntu corpus completion owner exists'
$UbuntuCompletionSource = ($UbuntuCompletionMatch.Groups['body'].Value -split '\n' | ForEach-Object {
  if ($_.StartsWith('          ')) { $_.Substring(10) } else { $_ }
}) -join [char]10
& {
  . (Import-PolicyTestFunction $UbuntuCompletionSource 'Get-UbuntuCorpusCompletedProof')
  function Assert-HumCaptureComplete($Request) {
    if (-not $Captures.ContainsKey($Request.CaptureDirectory)) { throw 'modeled retained capture is absent' }
    $Captures[$Request.CaptureDirectory]
  }
  $Proof = "corpus|ubuntu-latest|full|$('a'*40)|$('b'*40)|42|1|$('9'*64)|$('6'*64)|$('7'*64)"
  $Rows = @{
    corpus = @{outcome='success';conclusion='success';outputs=@{proof=$Proof;capture_dir='corpus';toolchain_dir='toolchain'}}
    retain_corpus = @{outcome='success';conclusion='success';outputs=@{'artifact-id'='49'}}
  }
  $Captures = @{
    corpus = @{CaseName='ci-ubuntu-corpus';ExitCode=0;TimedOut=$false;StdoutSha256=('6'*64)}
    toolchain = @{CaseName='ci-ubuntu-corpus-toolchain';ExitCode=0;TimedOut=$false;StdoutSha256=('9'*64)}
  }
  $InvokeCorpusCompletion = { Get-UbuntuCorpusCompletedProof ($Rows | ConvertTo-Json -Depth 5 -Compress | ConvertFrom-Json) }
  Assert-Policy ((& $InvokeCorpusCompletion) -ceq "$Proof|49") 'Ubuntu corpus publishes completed and retained proof'
  foreach ($Step in @('corpus','retain_corpus')) {
    foreach ($Field in @('outcome','conclusion')) {
      $Rows[$Step][$Field] = 'failure'
      Assert-PolicyRejects $InvokeCorpusCompletion "Ubuntu corpus rejects failed $Step $Field"
      $Rows[$Step][$Field] = 'success'
    }
  }
  foreach ($Kind in @('corpus','toolchain')) {
    $SavedCapture = $Captures[$Kind]
    [void]$Captures.Remove($Kind)
    Assert-PolicyRejects $InvokeCorpusCompletion "Ubuntu corpus rejects missing $Kind capture"
    $Captures[$Kind] = $SavedCapture
    $SavedDigest = $SavedCapture.StdoutSha256
    $SavedCapture.StdoutSha256 = 'f'*64
    Assert-PolicyRejects $InvokeCorpusCompletion "Ubuntu corpus rejects changed $Kind digest"
    $SavedCapture.StdoutSha256 = $SavedDigest
  }
  $Rows.retain_corpus.outputs.Clear()
  Assert-PolicyRejects $InvokeCorpusCompletion 'Ubuntu corpus rejects missing artifact ID'
}

# The per-platform completion owner checks actual steps, not just a green job.
$CompletionMatch=[regex]::Match($Ci,'(?ms)^      - name: Confirm selected work completion\n.*?        run: \|\n(?<body>.*)\z')
Assert-Policy $CompletionMatch.Success 'platform completion owner exists'
$Completion=[scriptblock]::Create((($CompletionMatch.Groups['body'].Value -split "`n"|ForEach-Object{if($_.StartsWith('          ')){$_.Substring(10)}else{$_}})-join "`n"))
$SavedCompletion=@{}
$SplitOutput=$null
foreach($Key in @('HUM_COMPLETED_STEPS','HUM_SELECTED_MODE','HUM_SELECTED_PROFILE','HUM_MATRIX_OS','HUM_WINDOWS_FULL_PART','HUM_UBUNTU_FULL_PART','GITHUB_EVENT_NAME','GITHUB_OUTPUT')){$SavedCompletion[$Key]=[Environment]::GetEnvironmentVariable($Key,'Process')}
try {
  $env:HUM_WINDOWS_FULL_PART = ''
  $env:HUM_UBUNTU_FULL_PART = ''
  foreach($Platform in @('windows-latest','ubuntu-latest')) {
    foreach($Profile in @('language','runtime','compiler','full')) {
      $env:HUM_MATRIX_OS=$Platform;$env:HUM_SELECTED_PROFILE=$Profile;$env:GITHUB_EVENT_NAME='pull_request'
      $env:HUM_SELECTED_MODE=if($Profile -ceq 'full'){'full'}else{'normal'}
      $Rows=@{};foreach($Name in @('integration_identity','pwsh_identity','classify','normal_profile','full_preflight','close_full_transport','exhaustive')){$Rows[$Name]=@{outcome='success';conclusion='success'}}
      $env:HUM_COMPLETED_STEPS=$Rows|ConvertTo-Json -Depth 5 -Compress
      & $Completion
      Assert-Policy $true "honest $Platform/$Profile completion"
      $Required=@('integration_identity','pwsh_identity','classify')
      $Required+=if($Profile -ceq 'full'){@('full_preflight','close_full_transport')}else{@('normal_profile')}
      if($Platform -ceq 'ubuntu-latest'){$Required+='exhaustive'}
      foreach($Name in $Required){
        foreach($Outcome in @('failure','skipped','cancelled','')){
          $Rows[$Name].outcome=$Outcome
          $env:HUM_COMPLETED_STEPS=$Rows|ConvertTo-Json -Depth 5 -Compress
          Assert-PolicyRejects $Completion "masked or missing $Platform/$Profile/$Name/$Outcome"
        }
        $Rows[$Name].outcome='success'
      }
      $env:HUM_SELECTED_MODE='unknown'
      Assert-PolicyRejects $Completion 'unknown mode cannot omit execution'
    }
  }
  $env:HUM_MATRIX_OS = 'windows-latest'
  $env:HUM_SELECTED_PROFILE = $env:HUM_SELECTED_MODE = 'full'
  $env:HUM_WINDOWS_FULL_PART = 'main'
  $Rows = @{}
  foreach ($Name in @('integration_identity','pwsh_identity','classify','full_preflight','close_full_transport','windows_full_ticket','windows_full_capture','windows_full_retain')) {
    $Rows[$Name] = @{outcome='success';conclusion='success'}
  }
  $env:HUM_COMPLETED_STEPS = $Rows | ConvertTo-Json -Depth 5 -Compress
  Assert-PolicyRejects $Completion 'green steps cannot substitute for the Windows part proof'
  $Rows.windows_full_capture.outputs = @{windows_full_part='mutations|windows-latest|full|foreign'}
  $env:HUM_COMPLETED_STEPS = $Rows | ConvertTo-Json -Depth 5 -Compress
  Assert-PolicyRejects $Completion 'Windows part completion rejects the other role'
  $Proof = "main|windows-latest|full|$('a'*40)|$('b'*40)|42|1|$('e'*64)|$('1'*64)"
  $Rows.windows_full_capture.outputs.windows_full_part = $Proof
  $SplitOutput = [IO.Path]::GetTempFileName()
  $env:GITHUB_OUTPUT = $SplitOutput
  $env:HUM_COMPLETED_STEPS = $Rows | ConvertTo-Json -Depth 5 -Compress
  & $Completion
  Assert-Policy ([IO.File]::ReadAllLines($SplitOutput) -ccontains "windows_full_part=$Proof") 'Windows Full main publishes its retained proof'
  $Rows.windows_full_retain.outcome = 'failure'
  $env:HUM_COMPLETED_STEPS = $Rows | ConvertTo-Json -Depth 5 -Compress
  Assert-PolicyRejects $Completion 'Windows Full main refuses failed transcript retention'

  $env:HUM_WINDOWS_FULL_PART = ''
  $env:HUM_UBUNTU_FULL_PART = 'main'
  $env:HUM_MATRIX_OS = 'ubuntu-latest'
  $Rows = @{}
  foreach ($Name in @('integration_identity','pwsh_identity','classify','full_preflight','close_full_transport','exhaustive',
      'ubuntu_full_ticket','ubuntu_full_capture','ubuntu_full_retain')) {
    $Rows[$Name] = @{outcome='success';conclusion='success'}
  }
  $Proof = "main|ubuntu-latest|full|$('a'*40)|$('b'*40)|42|1|$('9'*64)|$('5'*64)"
  $Rows.ubuntu_full_capture.outputs = @{ubuntu_full_part=$Proof}
  $env:HUM_COMPLETED_STEPS = $Rows | ConvertTo-Json -Depth 5 -Compress
  Assert-PolicyRejects $Completion 'Ubuntu main refuses a missing artifact ID'
  $Rows.ubuntu_full_retain.outputs = @{'artifact-id'='48'}
  $env:HUM_COMPLETED_STEPS = $Rows | ConvertTo-Json -Depth 5 -Compress
  & $Completion
  Assert-Policy ([IO.File]::ReadAllLines($SplitOutput) -ccontains "ubuntu_full_part=$Proof|48") 'Ubuntu Full main publishes its retained proof'
  foreach ($Name in @('exhaustive','ubuntu_full_ticket','ubuntu_full_capture','ubuntu_full_retain')) {
    foreach ($Field in @('outcome','conclusion')) {
      $Rows[$Name][$Field] = 'skipped'
      $env:HUM_COMPLETED_STEPS = $Rows | ConvertTo-Json -Depth 5 -Compress
      Assert-PolicyRejects $Completion "Ubuntu main rejects incomplete $Name $Field"
      $Rows[$Name][$Field] = 'success'
    }
  }
  $env:HUM_COMPLETED_STEPS = $Rows | ConvertTo-Json -Depth 5 -Compress
  $env:HUM_UBUNTU_FULL_PART = ''
  Assert-PolicyRejects $Completion 'Ubuntu main refuses proof outside its split route'
} finally {
  foreach($Key in $SavedCompletion.Keys){[Environment]::SetEnvironmentVariable($Key,$SavedCompletion[$Key],'Process')}
  if ($SplitOutput) { [IO.File]::Delete($SplitOutput) }
}

# Model the transcript boundary using the actual workflow validators and the
# unchanged ordered source-row labels. This launches no mutation campaign.
foreach ($Owner in @(
    @($Ci,'Verify Windows Full part transcript','Assert-WindowsFullMainOutput'),
    @($Workflow,'Run Windows mutation campaigns','Assert-WindowsFullMutationOutput'),
    @($Workflow,'Run Windows compiler corpus','Get-WindowsFullCorpusCompilerHash'),
    @($Ci,'Verify Ubuntu Full main transcript','Assert-UbuntuFullMainOutput'),
    @($Workflow,'Run Ubuntu compiler corpus','Get-UbuntuFullCorpusCompilerHash'))) {
  $StepPattern = '(?ms)^      - name: ' + [regex]::Escape($Owner[1]) + '\n.*?        run: \|\n(?<body>.*?)(?=^      - name: )'
  $TranscriptBlocks = [regex]::Matches($Owner[0], $StepPattern)
  Assert-Policy ($TranscriptBlocks.Count -eq 1) "Full part transcript owner: $($Owner[1])"
  $TranscriptScript = ($TranscriptBlocks[0].Groups['body'].Value -split '\n' | ForEach-Object {
    if ($_.StartsWith('          ')) { $_.Substring(10) } else { $_ }
  }) -join [char]10
  . (Import-PolicyTestFunction $TranscriptScript $Owner[2])
}
$WindowsMutationRows = @(foreach ($Family in @(
    @('22','Invoke-Wo22BackendPredicateMutationEvidence',16),
    @('23','Invoke-Wo23UnitAProductionMutationEvidence',13))) {
  $Definition = (Import-PolicyTestFunction $Source $Family[1]).ToString()
  $Labels = [regex]::Matches($Definition, "Label = '(?<row>[BM][0-9]{2} [^']+)'")
  Assert-Policy ($Labels.Count -eq $Family[2]) "source inventory for Windows mutation family $($Family[0])"
  foreach ($Label in $Labels) { "ok - Work Order $($Family[0]) $($Label.Groups['row'].Value) production mutation rejected" }
})
$MainFooter = 'Windows Full part completed: main'
$MutationsFooter = 'Windows Full part completed: mutations'
$CorpusFooter = 'Windows Full part completed: corpus'
$CorpusHash = '4'*64
$CorpusRows = @('==> editor fixture recovery',"Windows Full corpus compiler sha256=$CorpusHash",$CorpusFooter)
$Utf8 = [Text.UTF8Encoding]::new($false, $true)
$Crlf = [string][char]13 + [char]10
Assert-WindowsFullMainOutput ($Utf8.GetBytes($MainFooter + $Crlf))
Assert-WindowsFullMutationOutput ($Utf8.GetBytes((($WindowsMutationRows + $MutationsFooter) -join $Crlf) + $Crlf))
$FoundCompiler = Get-WindowsFullCorpusCompilerHash ($Utf8.GetBytes(($CorpusRows -join $Crlf) + $Crlf))
Assert-Policy ($FoundCompiler -ceq $CorpusHash) 'honest Windows corpus transcript yields its compiler identity'
foreach ($Rows in @(
    @($CorpusRows[1],$CorpusFooter),
    @($CorpusRows[0],$CorpusFooter),
    @($CorpusRows[0],$CorpusRows[1],$CorpusRows[1],$CorpusFooter),
    @($CorpusRows[0],$CorpusRows[1],$MutationsFooter),
    @($CorpusRows[0],$CorpusRows[1],$CorpusFooter,'after corpus completion'),
    (@($WindowsMutationRows[0]) + $CorpusRows))) {
  $Bytes = $Utf8.GetBytes($Rows -join [char]10)
  Assert-PolicyRejects { Get-WindowsFullCorpusCompilerHash $Bytes } 'Windows corpus refuses incomplete or foreign transcript evidence'
}
$UbuntuMainFooter = 'Ubuntu Full part completed: main'
$UbuntuCorpusFooter = 'Ubuntu Full part completed: corpus'
$UbuntuCompiler = "Ubuntu Full corpus compiler sha256=$CorpusHash"
$UbuntuCorpusRows = @($CorpusRows[0],$UbuntuCompiler,$UbuntuCorpusFooter)
$Wo24Producer = (Import-PolicyTestFunction $Source 'Invoke-Wo24UnitAProductionMutationEvidence').ToString()
$Wo24Row = [regex]::Match($Wo24Producer, "Label = '(?<label>N01 [^']+)'")
Assert-Policy ($Wo24Row.Success -and $Wo24Producer.Contains('Write-Host "ok - Work Order 24 $($Mutation.Label) rejected and restored"')) 'actual WO24 result grammar and label'
$Wo24Result = "ok - Work Order 24 $($Wo24Row.Groups['label'].Value) rejected and restored"
$Bytes = $Utf8.GetBytes(($UbuntuCorpusRows -join [char]10) + [char]10)
Assert-Policy ((Get-UbuntuFullCorpusCompilerHash $Bytes) -ceq $CorpusHash) 'Ubuntu corpus retains its checked compiler identity'
Assert-UbuntuFullMainOutput ($Utf8.GetBytes((@($WindowsMutationRows[0],$Wo24Result,$UbuntuMainFooter) -join [char]10)))
foreach ($Rows in @(
    @($UbuntuCompiler,$UbuntuCorpusFooter),
    @($CorpusRows[0],$UbuntuCorpusFooter),
    @($CorpusRows[0],$UbuntuCompiler,$UbuntuCompiler,$UbuntuCorpusFooter),
    @($CorpusRows[0],$CorpusRows[1],$UbuntuCorpusFooter),
    @($CorpusRows[0],$UbuntuCompiler,$UbuntuCorpusFooter,$MainFooter),
    (@($WindowsMutationRows[0]) + $UbuntuCorpusRows),
    (@($Wo24Result) + $UbuntuCorpusRows))) {
  $Bytes = $Utf8.GetBytes($Rows -join [char]10)
  Assert-PolicyRejects { Get-UbuntuFullCorpusCompilerHash $Bytes } 'Ubuntu corpus refuses incomplete or foreign transcript evidence'
}
foreach ($Rows in @(
    @($CorpusRows[0],$UbuntuMainFooter),
    @($UbuntuCompiler,$UbuntuMainFooter),
    @($UbuntuCorpusFooter,$UbuntuMainFooter),
    @($UbuntuMainFooter,$UbuntuMainFooter),
    @('All Hum preflight checks passed.',$UbuntuMainFooter),
    @($UbuntuMainFooter,'output after completion'))) {
  $Bytes = $Utf8.GetBytes($Rows -join [char]10)
  Assert-PolicyRejects { Assert-UbuntuFullMainOutput $Bytes } 'Ubuntu main refuses corpus or foreign completion evidence'
}
Assert-Policy $true 'honest Full main and mutation transcripts pass their actual capture consumers'
foreach ($Case in @(
    @('mutations', (@($WindowsMutationRows[1..28]) + $MutationsFooter)),
    @('mutations', (@($WindowsMutationRows[0]) + $WindowsMutationRows[0..27] + $MutationsFooter)),
    @('mutations', (@($WindowsMutationRows[1],$WindowsMutationRows[0]) + $WindowsMutationRows[2..28] + $MutationsFooter)),
    @('mutations', ($WindowsMutationRows + @($MutationsFooter,$MutationsFooter))),
    @('mutations', ($WindowsMutationRows + $MainFooter)),
    @('main', @($WindowsMutationRows[0],$MainFooter)),
    @('main', @($CorpusRows[0],$MainFooter)),
    @('main', @($CorpusRows[1],$MainFooter)),
    @('main', @('All Hum preflight checks passed.',$MainFooter)),
    @('main', @($MainFooter,'unexpected output after completion')))) {
  $Bytes = $Utf8.GetBytes(($Case[1] -join [char]10))
  if ($Case[0] -ceq 'main') {
    Assert-PolicyRejects { Assert-WindowsFullMainOutput $Bytes } 'Windows main capture refuses altered row or footer evidence'
  } else {
    Assert-PolicyRejects { Assert-WindowsFullMutationOutput $Bytes } 'Windows mutation capture refuses altered row or footer evidence'
  }
}

$Now = [datetimeoffset]'2026-09-20T12:00:00Z'
function New-HealthRun {
  [pscustomobject]@{ event='schedule';path='.github/workflows/validation.yml';repository=@{full_name='owner/repo'};head_branch='main';head_sha=('a'*40);status='completed';conclusion='success';id=42;run_attempt=1;created_at='2026-09-20T10:00:00Z' }
}
$Run = New-HealthRun
$null = Assert-HumIntegrationHealth @($Run) $Now 'owner/repo'
Assert-Policy $true 'honest health'
foreach ($Field in @('conclusion','status','head_branch','head_sha','path','event','repository','id','run_attempt','created_at')) {
  $Bad = New-HealthRun
  switch ($Field) {
    'repository' { $Bad.repository = @{full_name='foreign/repo'} }
    'id' { $Bad.id = 0 }
    'run_attempt' { $Bad.run_attempt = 0 }
    'created_at' { $Bad.created_at = '2026-09-18T01:00:00Z' }
    default { $Bad.$Field = 'invalid' }
  }
  Assert-PolicyRejects { Assert-HumIntegrationHealth @($Bad) $Now 'owner/repo' } "health $Field"
}
$Red = New-HealthRun; $Red.created_at='2026-09-20T11:00:00Z';$Red.conclusion='failure'
Assert-PolicyRejects { Assert-HumIntegrationHealth @($Run,$Red) $Now 'owner/repo' } 'latest failure must not fall back to older success'
Assert-PolicyRejects { Assert-HumIntegrationHealth @() $Now 'owner/repo' } 'missing health'
$Future = New-HealthRun; $Future.created_at='2026-09-21T10:00:00Z'
Assert-PolicyRejects { Assert-HumIntegrationHealth @($Future) $Now 'owner/repo' } 'future health'
$Dispatch = New-HealthRun; $Dispatch.event='workflow_dispatch'
$null = Assert-HumIntegrationHealth @($Dispatch) $Now 'owner/repo'
Assert-Policy $true 'dispatch health accepted'
$Older = New-HealthRun; $Older.created_at='2026-09-20T09:00:00Z'
$Newer = New-HealthRun; $Newer.event='workflow_dispatch'; $Newer.created_at='2026-09-20T11:00:00Z'
$Picked = Assert-HumIntegrationHealth @($Older,$Newer) $Now 'owner/repo'
Assert-Policy ($Picked.event -ceq 'workflow_dispatch') 'latest dispatch wins over older schedule'
$Dead = New-HealthRun; $Dead.event='workflow_dispatch'; $Dead.created_at='2026-09-20T11:00:00Z'; $Dead.conclusion='failure'
Assert-PolicyRejects { Assert-HumIntegrationHealth @($Run,$Dead) $Now 'owner/repo' } 'latest dispatch failure must not fall back to older schedule success'
$Push = New-HealthRun; $Push.event='push'
Assert-PolicyRejects { Assert-HumIntegrationHealth @($Push) $Now 'owner/repo' } 'push event never mints health'
function New-HealthJobs {
  foreach ($Platform in @('windows','ubuntu')) {
    $Names=@('Checkout','Verify integration identity','Run Hum preflight','Close full evidence transport','Confirm selected work completion')
    if ($Platform -ceq 'ubuntu') { $Names += 'Run exhaustive canonical-seal evidence' }
    [pscustomobject]@{name="evaluate / preflight ($Platform-latest)";run_id=42;head_sha=('a'*40);status='completed';conclusion='success';steps=@($Names|ForEach-Object{[pscustomobject]@{name=$_;status='completed';conclusion='success'}})}
  }
}
$Jobs=@(New-HealthJobs);Assert-HumIntegrationJobs $Jobs $Run;Assert-Policy $true 'both health platforms'
Assert-PolicyRejects { Assert-HumIntegrationJobs @($Jobs[0]) $Run } 'missing Ubuntu'
Assert-PolicyRejects { Assert-HumIntegrationJobs @($Jobs + $Jobs[0]) $Run } 'duplicate Windows'
foreach ($Platform in 0,1) {
  foreach ($Index in 0..($Jobs[$Platform].steps.Count-1)) {
    $Bad=@(New-HealthJobs);$Bad[$Platform].steps[$Index].conclusion='skipped'
    Assert-PolicyRejects { Assert-HumIntegrationJobs $Bad $Run } 'missing required nightly execution'
  }
}

# Actual dispatcher with substituted expensive groups: routing/failure evidence,
# not compiler, Full, mutation or complete-profile execution credit.
. (Import-PolicyTestFunction $Source 'Invoke-HumFixedProfile')
function Invoke-HumCoreCheck([string]$Group,[string]$Cargo) { $script:Observed.Add($Group); if($script:FailAt -ceq $Group){throw 'owned group failure'} }
function Invoke-HumCaptureSmoke { $script:Observed.Add('capture') }
function Invoke-HumLanguageProgramChecks { $script:Observed.Add('language-programs') }
function Invoke-HumRuntimeProgramChecks { $script:Observed.Add('runtime-programs') }
function Observe-RuntimeFixtureCheck([string] $Check) {
  $script:Observed.Add($Check)
  if ($script:FailAt -ceq $Check) { throw 'owned runtime fixture check failure' }
}
function Invoke-HumUseAfterMoveRuntimeCheck([string] $Hum) {
  Assert-Policy ($Hum -ceq $ExpectedHum) 'Runtime refusal check uses the built compiler'
  Observe-RuntimeFixtureCheck 'use-after-move-runtime'
}
function Invoke-HumUseAfterMoveProjectionCheck([string] $Hum) {
  Assert-Policy ($Hum -ceq $ExpectedHum) 'Runtime projection check uses the built compiler'
  Observe-RuntimeFixtureCheck 'use-after-move-projection'
}
function Assert-SessionASurfaceRules { Observe-RuntimeFixtureCheck 'source-surface' }
function Invoke-HumCompilerPrivacyChecks { $script:Observed.Add('compiler-privacy') }
function Invoke-HumCompilerFrontChecks { $script:Observed.Add('compiler-front') }
function Invoke-HumCompilerCorpusChecks { $script:Observed.Add('compiler-corpus') }
function Invoke-Wo22UnsafeBoundaryCompilerEvidence { $script:Observed.Add('unsafe') }
function Invoke-Wo22BackendPredicateMutationEvidence { $script:Observed.Add('backend-mutations') }
function Invoke-Wo23UnitAProductionMutationEvidence { $script:Observed.Add('integer-mutations') }
function Invoke-Wo24UnitAProductionMutationEvidence { $script:Observed.Add('text-mutations') }
# Regression: the capture group must bind -ProfileSmokeOnly as a literal
# switch on the real script. A [string[]] splat like @('-ProfileSmokeOnly')
# binds positionally into the script's $ShellContract ValidateSet and fails
# on every host; the old Invoke-RepoScript mock hid this by intercepting the
# call before binding ever happened.
$CaptureFn = (Import-PolicyTestFunction $Source 'Invoke-HumCaptureSmoke').ToString()
$CapTokens = $null; $CapErrors = $null
$CapAst = [Management.Automation.Language.Parser]::ParseInput($CaptureFn, [ref]$CapTokens, [ref]$CapErrors)
Assert-Policy ($CapErrors.Count -eq 0) 'capture smoke body parses'
$CapCalls = @($CapAst.FindAll({ param($Node) $Node -is [Management.Automation.Language.CommandAst] -and $Node.CommandElements.Count -gt 0 -and $Node.CommandElements[0].Extent.Text -like '*test_fast_evidence_capture.ps1*' }, $true))
Assert-Policy ($CapCalls.Count -eq 1) 'capture smoke invokes the capture script once'
$CapSwitch = @($CapCalls[0].CommandElements | Where-Object { $_ -is [Management.Automation.Language.CommandParameterAst] -and $_.ParameterName -ceq 'ProfileSmokeOnly' })
Assert-Policy ($CapSwitch.Count -eq 1) 'capture smoke binds literal -ProfileSmokeOnly switch'
$CapSplat = @($CapCalls[0].CommandElements | Where-Object { $_ -is [Management.Automation.Language.VariableExpressionAst] -and $_.Splatted })
Assert-Policy ($CapSplat.Count -eq 0) 'capture smoke has no string-array splat on the call path'
# Real-path regression: execute the actual Invoke-HumCaptureSmoke body against
# the real capture script. The AST checks above only guard the source shape;
# this exercises the exact binding path that failed under the old splat.
. (Import-PolicyTestFunction $Source 'Invoke-HumCaptureSmoke')
$global:LASTEXITCODE = 0
Invoke-HumCaptureSmoke -ToolsDir (Join-Path $Root 'tools')
Assert-Policy ($LASTEXITCODE -eq 0) 'real capture smoke executes with exit 0'
function Invoke-HumCaptureSmoke { $script:Observed.Add('capture') }
$RepoRoot=$Root
$ExpectedHum = Join-Path $Root $(if ($env:OS -ceq 'Windows_NT') { 'target/debug/hum.exe' } else { 'target/debug/hum' })
$OldReceipt=[Environment]::GetEnvironmentVariable('HUM_EVIDENCE_RECEIPT','Process')
try {
  [Environment]::SetEnvironmentVariable('HUM_EVIDENCE_RECEIPT',$null,'Process')
  foreach($Profile in @('Language','Runtime','Compiler')) {
    $script:Observed=New-Object 'System.Collections.Generic.List[string]';$script:FailAt=''
    Invoke-HumFixedProfile $Profile 'owned-cargo'
    $Expected=@('capture','format','check','tests','clippy','build')
    if($Profile -ceq 'Compiler'){$Expected+=@('compiler-front','compiler-corpus')}
    else {
      $Expected += 'language-programs'
      if ($Profile -ceq 'Runtime') {
        $Expected += @('runtime-programs','use-after-move-runtime','use-after-move-projection','source-surface')
        $RuntimeRoute = $Expected + 'hygiene'
      }
    }
    $Expected+='hygiene'
    Assert-Policy (($Observed -join ',') -ceq ($Expected -join ',')) "actual $Profile route closure"
    if($Profile -ceq 'Compiler') {
      $Dispatcher=(Import-PolicyTestFunction $Source 'Invoke-HumFixedProfile').ToString()
      foreach($Removed in @('compiler-front','compiler-corpus')) {
        $Call=if($Removed -ceq 'compiler-front'){'. Invoke-HumCompilerFrontChecks $Cargo $Hum'}else{'. Invoke-HumCompilerCorpusChecks $Cargo $Hum'}
        $Broken=$Dispatcher.Replace($Call,'')
        Assert-Policy ($Broken -cne $Dispatcher) 'initialized shared group omission'
        $script:Observed.Clear()
        & { . ([scriptblock]::Create($Broken)); Invoke-HumFixedProfile 'Compiler' 'owned-cargo' }
        Assert-Policy (($Observed -join ',') -cne ($Expected -join ',')) "omitted $Removed cannot satisfy closure"
      }
    }
  }
  # Execute the actual top-level dispatch body with bounded group substitutes.
  # Removing its normal return must hit the blocked Full entry, not earn credit.
  $Tokens=$null;$Errors=$null
  $Ast=[Management.Automation.Language.Parser]::ParseInput($Source,[ref]$Tokens,[ref]$Errors)
  $Main=@($Ast.EndBlock.Statements|Where-Object{$_ -is [Management.Automation.Language.TryStatementAst]})
  Assert-Policy ($Main.Count -eq 1) 'unique main dispatch owner'
  $MainBody=$Main[0].Body.Extent.Text
  $MainCode=$MainBody.Substring(1,$MainBody.Length-2)
  $Guard="if (`$EvidenceTier -cin @('Language', 'Runtime', 'Compiler')) { Invoke-HumFixedProfile `$EvidenceTier `$Cargo; return }"
  Assert-Policy ($MainCode.Contains($Guard)) 'normal return is owned by actual dispatch'
  function Get-HumWindowsFullPart {
    throw 'ci_policy_test: blocked Full fallback'
  }
  foreach($EvidenceTier in @('Language','Runtime','Compiler')) {
    $script:Observed.Clear();$script:FailAt='';$Cargo='owned-cargo'
    & ([scriptblock]::Create($MainCode))
    Assert-Policy ($Observed.Contains('tests')) 'top-level route reached compiler tests'
    $script:Observed.Clear()
    $Refusal = $null
    try { & ([scriptblock]::Create($MainCode.Replace($Guard,''))) } catch { $Refusal = $_.Exception.Message }
    Assert-Policy ($Refusal -ceq 'ci_policy_test: blocked Full fallback') 'omitted dispatch reaches the blocked Full entry'
    Assert-Policy ($Observed.Count -eq 0) 'omitted route gained no selected-work credit'
  }
  $script:Observed.Clear();$script:FailAt='tests'
  Assert-PolicyRejects { Invoke-HumFixedProfile 'Runtime' 'owned-cargo' } 'group failure propagates'
  Assert-Policy (($Observed -join ',') -ceq 'capture,format,check,tests') 'no work after failure'
  foreach ($Check in @('use-after-move-runtime','use-after-move-projection','source-surface')) {
    $script:Observed.Clear(); $script:FailAt = $Check
    $Refusal = $null
    try { Invoke-HumFixedProfile 'Runtime' 'owned-cargo' } catch { $Refusal = $_.Exception.Message }
    $Last = [Array]::IndexOf($RuntimeRoute, $Check)
    Assert-Policy ($Refusal -ceq 'owned runtime fixture check failure' -and
      ($Observed -join ',') -ceq ($RuntimeRoute[0..$Last] -join ',')) "Runtime stops at failed $Check"
  }
  $env:HUM_EVIDENCE_RECEIPT='rejected-full-receipt'
  $script:Observed.Clear()
  Assert-PolicyRejects { Invoke-HumFixedProfile 'Language' 'owned-cargo' } 'normal cannot write Full receipt'
  Assert-Policy ($Observed.Count -eq 0) 'receipt rejection precedes all work'
} finally { [Environment]::SetEnvironmentVariable('HUM_EVIDENCE_RECEIPT',$OldReceipt,'Process') }

$SharedTokens=$null;$SharedErrors=$null
$SharedAst=[Management.Automation.Language.Parser]::ParseInput($Source,[ref]$SharedTokens,[ref]$SharedErrors)
Assert-Policy ($SharedErrors.Count -eq 0) 'Full shared source syntax'
$SharedDefinitions=@{}
foreach($Name in @('Invoke-HumCoreCheck','Invoke-HumRuntimeProgramChecks','Invoke-HumCompilerPrivacyChecks','Invoke-HumLanguageProgramChecks','Invoke-HumCompilerFrontChecks','Invoke-HumCompilerCorpusChecks','Invoke-HumCompilerCorpusPhase','Invoke-HumFullCorpusPart','Get-HumRepoRustSources','Get-AqRustProductionSource','Assert-HumF4CoreSourceAudit','Assert-HumSessionAqMainSource')) {
  $Definitions=@($SharedAst.FindAll({param($Node)$Node -is [Management.Automation.Language.FunctionDefinitionAst] -and $Node.Name -ceq $Name},$true))
  $Top=@($SharedAst.EndBlock.Statements|Where-Object{$_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -ceq $Name})
  Assert-Policy ($Definitions.Count -eq 1 -and $Top.Count -eq 1 -and [object]::ReferenceEquals($Definitions[0],$Top[0])) "Full shared definition ownership: $Name"
  $SharedDefinitions[$Name]=$Top[0]
}
$SharedMain=@($SharedAst.EndBlock.Statements|Where-Object{$_ -is [Management.Automation.Language.TryStatementAst]})
Assert-Policy ($SharedMain.Count -eq 1) 'Full shared main ownership'
$SharedStatements=@($SharedMain[0].Body.Statements)
$SharedReturns=@(
  'if ($EvidenceTier -eq ''Wo25UnitA'') { Invoke-Wo25UnitAFocusedEvidence -Cargo $Cargo; return }',
  'if ($EvidenceTier -eq ''Wo25UnitB'') { Invoke-Wo25UnitBFocusedEvidence -Cargo $Cargo; return }',
  'if ($EvidenceTier -eq ''Wo25UnitC'') { Reset-ExactRustSelectorCredits; Invoke-Wo25UnitCFocusedEvidence -Cargo $Cargo; return }',
  'if ($EvidenceTier -eq ''Wo25UnitCMutation'') { Initialize-Wo25WindowsToolchain; Reset-ExactRustSelectorCredits; Invoke-Wo25UnitCMutationEvidence -Cargo $Cargo; return }',
  'if ($EvidenceTier -cin @(''Language'', ''Runtime'', ''Compiler'')) { Invoke-HumFixedProfile $EvidenceTier $Cargo; return }'
)
Assert-Policy ($SharedStatements.Count -ge $SharedReturns.Count) 'Full shared main admission'
for($Index=0;$Index -lt $SharedReturns.Count;$Index++) {
  Assert-Policy ($SharedStatements[$Index] -is [Management.Automation.Language.IfStatementAst] -and $SharedStatements[$Index].Extent.Text -ceq $SharedReturns[$Index]) 'Full shared main admission'
}
$SharedCommand={param($Statement,[string]$Expected)
  if($Statement -isnot [Management.Automation.Language.PipelineAst] -or $Statement.PipelineElements.Count -ne 1 -or $Statement.PipelineElements[0] -isnot [Management.Automation.Language.CommandAst]) { return $false }
  $Call=$Statement.PipelineElements[0];$Dot=$Expected.StartsWith('. ')
  if($Dot){$Expected=$Expected.Substring(2)};$Parts=$Expected.Split(' ')
  $Operator=if($Dot){[Management.Automation.Language.TokenKind]::Dot}else{[Management.Automation.Language.TokenKind]::Unknown}
  if($Call.InvocationOperator -ne $Operator -or $Call.GetCommandName() -cne $Parts[0] -or $Call.CommandElements.Count -ne $Parts.Count) { return $false }
  for($Part=1;$Part -lt $Parts.Count;$Part++) {
    $Element=$Call.CommandElements[$Part]
    if($Parts[$Part].StartsWith('$')) {
      if($Element -isnot [Management.Automation.Language.VariableExpressionAst] -or $Element.Splatted -or $Element.VariablePath.UserPath -cne $Parts[$Part].Substring(1)) { return $false }
    } elseif($Element -isnot [Management.Automation.Language.StringConstantExpressionAst] -or $Element.Value -cne $Parts[$Part].Trim([char]39)) { return $false }
  }
  $true
}
$SharedGroups=@('format','check','tests','clippy','build','hygiene')
$SharedCore=@($SharedMain[0].Body.FindAll({param($Node)$Node -is [Management.Automation.Language.CommandAst] -and $Node.GetCommandName() -ceq 'Invoke-HumCoreCheck'},$true))
Assert-Policy ($SharedCore.Count -eq $SharedGroups.Count) 'Full shared core action ownership'
$SharedPhaseIndexes=@()
foreach($Group in $SharedGroups) {
  $Owned=@($SharedStatements|Where-Object{
    if($_ -isnot [Management.Automation.Language.PipelineAst] -or $_.PipelineElements.Count -ne 1 -or $_.PipelineElements[0] -isnot [Management.Automation.Language.CommandAst]) { return $false }
    $Call=$_.PipelineElements[0]
    $Call.GetCommandName() -ceq 'Invoke-HumPhase' -and $Call.InvocationOperator -eq [Management.Automation.Language.TokenKind]::Unknown -and $Call.CommandElements.Count -eq 3 -and $Call.CommandElements[1] -is [Management.Automation.Language.StringConstantExpressionAst] -and $Call.CommandElements[1].Value -ceq $Group -and $Call.CommandElements[2] -is [Management.Automation.Language.ScriptBlockExpressionAst] -and $Call.CommandElements[2].ScriptBlock.EndBlock.Statements.Count -eq 1 -and (& $SharedCommand $Call.CommandElements[2].ScriptBlock.EndBlock.Statements[0] "Invoke-HumCoreCheck '$Group' `$Cargo")
  })
  Assert-Policy ($Owned.Count -eq 1) "Full shared phase ownership: $Group"
  $SharedPhaseIndexes+= [Array]::IndexOf($SharedStatements,$Owned[0])
}
for($Index=1;$Index -lt $SharedPhaseIndexes.Count;$Index++) {
  Assert-Policy ($SharedPhaseIndexes[$Index] -gt $SharedPhaseIndexes[$Index-1]) 'Full shared phase order'
}
# This validates the actual Full source; the corruptions below use this same
# consumer without executing a candidate Cargo request or claiming test coverage.
function Assert-FullHumDevCoverage([string]$CandidateSource,[string[]]$Admissions) {
  $Tokens=$null;$Errors=$null
  $Ast=[Management.Automation.Language.Parser]::ParseInput($CandidateSource,[ref]$Tokens,[ref]$Errors)
  if($Errors.Count -ne 0){throw 'ci_policy_test: Full hum-dev source syntax'}
  $Main=@($Ast.EndBlock.Statements|Where-Object{$_ -is [Management.Automation.Language.TryStatementAst]})
  if($Main.Count -ne 1){throw 'ci_policy_test: Full hum-dev main ownership'}
  $Statements=@($Main[0].Body.Statements)
  if($Statements.Count -lt $Admissions.Count){throw 'ci_policy_test: Full hum-dev profile admission'}
  for($Index=0;$Index -lt $Admissions.Count;$Index++) {
    if($Statements[$Index] -isnot [Management.Automation.Language.IfStatementAst] -or $Statements[$Index].Extent.Text -cne $Admissions[$Index]){throw 'ci_policy_test: Full hum-dev profile admission'}
  }
  $Request='Invoke-Native ''hum-dev crate tests'' $Cargo @(''test'',''-p'',''hum-dev'',''--all-targets'')'
  $Calls=@($Ast.FindAll({param($Node)
    if($Node -isnot [Management.Automation.Language.CommandAst]){return $false}
    $Label=$Node.CommandElements.Count -gt 1 -and $Node.CommandElements[1] -is [Management.Automation.Language.StringConstantExpressionAst] -and $Node.CommandElements[1].Value -ceq 'hum-dev crate tests'
    if($Label){return $true}
    if($Node.GetCommandName() -cne 'Invoke-Native'){return $false}
    $Package=@($Node.FindAll({param($Part)$Part -is [Management.Automation.Language.StringConstantExpressionAst] -and $Part.Value -ceq 'hum-dev'},$true))
    $Test=@($Node.FindAll({param($Part)$Part -is [Management.Automation.Language.StringConstantExpressionAst] -and $Part.Value -ceq 'test'},$true))
    $Package.Count -ne 0 -and $Test.Count -ne 0
  },$true))
  if($Calls.Count -ne 1 -or $Calls[0].Extent.Text -cne $Request){throw 'ci_policy_test: Full hum-dev exact unique request'}
  $Tests=@($Statements|Where-Object{$_.Extent.Text -ceq 'Invoke-HumPhase ''tests'' { Invoke-HumCoreCheck ''tests'' $Cargo }'})
  if($Tests.Count -ne 1){throw 'ci_policy_test: Full hum-dev tests-phase owner'}
  $At=[Array]::IndexOf($Statements,$Tests[0])
  if($At -lt $Admissions.Count -or $At+1 -ge $Statements.Count){throw 'ci_policy_test: Full hum-dev request placement'}
  $Owned=$Statements[$At+1]
  if($Owned -isnot [Management.Automation.Language.PipelineAst] -or $Owned.PipelineElements.Count -ne 1 -or $Owned.PipelineElements[0] -isnot [Management.Automation.Language.CommandAst] -or -not [object]::ReferenceEquals($Owned.PipelineElements[0],$Calls[0]) -or $Calls[0].InvocationOperator -ne [Management.Automation.Language.TokenKind]::Unknown){throw 'ci_policy_test: Full hum-dev unconditional request ownership'}
  $Barriers=@($Statements[0..$At]|Where-Object{$_ -is [Management.Automation.Language.ReturnStatementAst] -or $_ -is [Management.Automation.Language.ThrowStatementAst] -or $_ -is [Management.Automation.Language.ExitStatementAst] -or $_ -is [Management.Automation.Language.BreakStatementAst] -or $_ -is [Management.Automation.Language.ContinueStatementAst]})
  if($Barriers.Count -ne 0){throw 'ci_policy_test: Full hum-dev unreachable request'}
}
Assert-FullHumDevCoverage $Source $SharedReturns
Assert-Policy $true 'actual Full hum-dev exact request follows root tests after profile returns'
$FullHumDevRequest='Invoke-Native ''hum-dev crate tests'' $Cargo @(''test'',''-p'',''hum-dev'',''--all-targets'')'
$FullTestsRequest='Invoke-HumPhase ''tests'' { Invoke-HumCoreCheck ''tests'' $Cargo }'
$HumDevCoverageCases=@(
  [pscustomobject]@{Name='omission';Source=$Source.Replace($FullHumDevRequest,'')},
  [pscustomobject]@{Name='duplicate';Source=$Source.Replace($FullHumDevRequest,($FullHumDevRequest+[char]10+'  '+$FullHumDevRequest))},
  [pscustomobject]@{Name='wrong package';Source=$Source.Replace($FullHumDevRequest,$FullHumDevRequest.Replace('''hum-dev''','''hum'''))},
  [pscustomobject]@{Name='wrong argv';Source=$Source.Replace($FullHumDevRequest,$FullHumDevRequest.Replace('''--all-targets''','''--lib'''))},
  [pscustomobject]@{Name='no-run';Source=$Source.Replace($FullHumDevRequest,$FullHumDevRequest.Replace('''--all-targets''','''--all-targets'',''--no-run'''))},
  [pscustomobject]@{Name='conditional';Source=$Source.Replace($FullHumDevRequest,('if ($false) { '+$FullHumDevRequest+' }'))},
  [pscustomobject]@{Name='uninvoked scriptblock';Source=$Source.Replace($FullHumDevRequest,('{ '+$FullHumDevRequest+' }'))},
  [pscustomobject]@{Name='unreachable after return';Source=$Source.Replace($FullTestsRequest,('return'+[char]10+'  '+$FullTestsRequest))},
  [pscustomobject]@{Name='before profile dispatch';Source=$Source.Replace($FullHumDevRequest,'').Replace($SharedReturns[4],($FullHumDevRequest+[char]10+'  '+$SharedReturns[4]))}
)
foreach($Case in $HumDevCoverageCases) {
  Assert-Policy ($Case.Source -cne $Source) "initialized Full hum-dev corruption: $($Case.Name)"
  Assert-PolicyRejects { Assert-FullHumDevCoverage $Case.Source $SharedReturns } "Full hum-dev corruption rejects: $($Case.Name)"
}
$MarkerCalls=@($SharedMain[0].Body.FindAll({param($Node)
  $Node -is [Management.Automation.Language.CommandAst] -and $Node.GetCommandName() -ceq 'Write-HumPhaseMarker' -and
  $Node.CommandElements.Count -gt 1 -and $Node.CommandElements[1] -is [Management.Automation.Language.StringConstantExpressionAst] -and
  $Node.CommandElements[1].Value -cin @('compiler-front-checks','compiler-corpus')
},$true))
Assert-Policy ($MarkerCalls.Count -eq 3) 'serial Full owns only the three compiler-front marker calls'
$FrontBody=$SharedMain[0].Body
$CorpusBody=$SharedDefinitions['Invoke-HumCompilerCorpusPhase'].Body.EndBlock
foreach($Route in @(@('compiler-front-checks','Invoke-HumCompilerFrontChecks',$FrontBody),@('compiler-corpus','Invoke-HumCompilerCorpusChecks',$CorpusBody))) {
  $Phase=$Route[0];$Name=$Route[1];$Body=$Route[2]
  $Statements=@($Body.Statements)
  $Starts=@($Statements|Where-Object{& $SharedCommand $_ "Write-HumPhaseMarker '$Phase' 'start'"})
  $Calls=@($Body.FindAll({param($Node)$Node -is [Management.Automation.Language.CommandAst] -and $Node.GetCommandName() -ceq $Name},$true))
  Assert-Policy ($Starts.Count -eq 1 -and $Calls.Count -eq 1) "Full shared marker ownership: $Name"
  $At=[Array]::IndexOf($Statements,$Starts[0])
  if ($Phase -ceq 'compiler-front-checks') { $FrontIndex=$At }
  else { Assert-Policy ($At -eq 0 -and $Statements.Count -eq 2) 'corpus phase has only its paired marker and checked owner' }
  Assert-Policy ($At+1 -lt $Statements.Count -and $Statements[$At+1] -is [Management.Automation.Language.TryStatementAst]) "Full shared marker try: $Name"
  $Owner=$Statements[$At+1]
  Assert-Policy ($Owner.Body.Statements.Count -eq 2 -and $Owner.CatchClauses.Count -eq 1 -and $null -eq $Owner.Finally -and $Owner.CatchClauses[0].CatchTypes.Count -eq 0 -and $Owner.CatchClauses[0].Body.Statements.Count -eq 2) "Full shared marker shape: $Name"
  Assert-Policy ((& $SharedCommand $Owner.Body.Statements[0] ". $Name `$Cargo `$Hum") -and (& $SharedCommand $Owner.Body.Statements[1] "Write-HumPhaseMarker '$Phase' 'end' 'completed'") -and (& $SharedCommand $Owner.CatchClauses[0].Body.Statements[0] "Write-HumPhaseMarker '$Phase' 'end' 'failed'") -and $Owner.CatchClauses[0].Body.Statements[1] -is [Management.Automation.Language.ThrowStatementAst] -and $null -eq $Owner.CatchClauses[0].Body.Statements[1].Pipeline) "Full shared marker action: $Name"
}
$CorpusRoutes=@($SharedStatements | Where-Object {
  $_ -is [Management.Automation.Language.IfStatementAst] -and $null -ne $_.ElseClause -and
  @($_.ElseClause.Statements | Where-Object { & $SharedCommand $_ '. Invoke-HumCompilerCorpusPhase' }).Count -eq 1
})
Assert-Policy ($CorpusRoutes.Count -eq 1 -and $CorpusRoutes[0].Clauses.Count -eq 1 -and
  $CorpusRoutes[0].Clauses[0].Item1.Extent.Text -ceq '$script:HumWindowsFullPart -ceq ''main'' -or $script:HumUbuntuFullPart -ceq ''main''' -and
  $CorpusRoutes[0].ElseClause.Statements.Count -eq 1) 'serial Full retains its single corpus phase'
$CorpusIndex=[Array]::IndexOf($SharedStatements,$CorpusRoutes[0])
Assert-Policy ($SharedPhaseIndexes[4] -lt $FrontIndex -and $FrontIndex+1 -lt $CorpusIndex -and
  $CorpusIndex -lt $SharedPhaseIndexes[5]) 'Full shared marker order'
$MainDiffs=@($CorpusRoutes[0].Clauses[0].Item2.Statements)
$WorktreeDiff='Invoke-Native ''git diff --check'' $Git @(''-c'', "safe.directory=$GitRepoRoot", ''-C'', $GitRepoRoot, ''diff'', ''--check'')'
$IndexDiff='Invoke-Native ''git diff --cached --check'' $Git @(''-c'', "safe.directory=$GitRepoRoot", ''-C'', $GitRepoRoot, ''diff'', ''--cached'', ''--check'')'
Assert-Policy ($MainDiffs.Count -eq 2 -and $MainDiffs[0].Extent.Text -ceq $WorktreeDiff -and
  $MainDiffs[1].Extent.Text -ceq $IndexDiff) 'both Full main roles retain both checkout-local Git diff checks'
Assert-Policy ($SharedStatements[$SharedReturns.Count].Extent.Text -ceq '$script:HumWindowsFullPart = Get-HumWindowsFullPart' -and
  $SharedStatements[$SharedReturns.Count+1].Extent.Text -ceq '$script:HumUbuntuFullPart = Get-HumUbuntuFullPart') 'Full role tickets follow every narrower return'
foreach ($Route in @(@('Windows',3),@('Ubuntu',4))) {
  $Platform = $Route[0]
  $Guard = '$script:Hum' + $Platform + 'FullPart -ceq ''corpus'''
  $CorpusDispatch = @($SharedStatements | Where-Object {
    $_ -is [Management.Automation.Language.IfStatementAst] -and $_.Clauses[0].Item1.Extent.Text -ceq $Guard
  })
  Assert-Policy ($CorpusDispatch.Count -eq 1 -and [Array]::IndexOf($SharedStatements,$CorpusDispatch[0]) -eq $SharedReturns.Count+$Route[1] -and
    $CorpusDispatch[0].Clauses.Count -eq 1 -and $null -eq $CorpusDispatch[0].ElseClause) "$Platform corpus follows ticket dispatch"
  $CorpusActions = @($CorpusDispatch[0].Clauses[0].Item2.Statements)
  $ExpectedCall = 'Invoke-HumFullCorpusPart $Cargo ' + "'$Platform'"
  Assert-Policy ($CorpusActions.Count -eq 2 -and (& $SharedCommand $CorpusActions[0] $ExpectedCall) -and
    $CorpusActions[1] -is [Management.Automation.Language.ReturnStatementAst] -and $null -eq $CorpusActions[1].Pipeline) "$Platform corpus returns before serial Full"
}
$LedgerGuard = '$script:HumWindowsFullPart -ceq '''' -and' + [char]10 +
  '      ($script:HumUbuntuFullPart -ceq ''main'' -or -not [string]::IsNullOrEmpty($env:HUM_EVIDENCE_RECEIPT))'
$LedgerRoute = @($SharedStatements | Where-Object {
  $_ -is [Management.Automation.Language.IfStatementAst] -and $_.Clauses[0].Item1.Extent.Text -ceq $LedgerGuard
})
Assert-Policy ($LedgerRoute.Count -eq 1 -and $LedgerRoute[0].Clauses.Count -eq 1 -and
  $null -eq $LedgerRoute[0].ElseClause) 'Ubuntu split main and serial receipt routes own live ledger validation'
$LedgerStatements = $LedgerRoute[0].Clauses[0].Item2.Statements
Assert-Policy ($LedgerStatements.Count -eq 5 -and $LedgerStatements[2].Extent.Text.Contains('full evidence receipt ownership or selector identity is invalid') -and
  $LedgerStatements[3].Extent.Text -ceq 'Assert-Wo25MutationReceiptRecords @($script:Wo25MutationRecords)') 'ownership and actual mutation rows are checked before receipt writing'
$ReceiptWrite = $LedgerStatements[4]
Assert-Policy ($ReceiptWrite -is [Management.Automation.Language.IfStatementAst] -and
  $ReceiptWrite.Clauses.Count -eq 1 -and $null -eq $ReceiptWrite.ElseClause -and
  $ReceiptWrite.Clauses[0].Item1.Extent.Text -ceq '$script:HumUbuntuFullPart -ceq ''''' -and
  $ReceiptWrite.Clauses[0].Item2.Statements[-1].Extent.Text.StartsWith('[IO.File]::WriteAllText($Receipt,$ReceiptText,')) 'whole-Full receipt is written only by serial preflight'

$SidecarBody=@($SharedDefinitions['Invoke-HumFullCorpusPart'].Body.EndBlock.Statements)
$CreateRoute=@(
  '$RunnerTemp = [IO.Path]::GetFullPath($env:RUNNER_TEMP)',
  'Assert-HumCorpusDirectory $RunnerTemp',
  '$Target = Join-Path $RunnerTemp (''hum-corpus-target-'' + [Guid]::NewGuid().ToString(''N''))',
  '$null = New-Item -ItemType Directory -Path $Target -ErrorAction Stop',
  'Assert-HumCorpusDirectory $Target'
)
$BuildRoute=@(
  'Invoke-HumPhase ''build'' { Invoke-Native ''cargo build'' $Cargo @(''build'',''--target-dir'',$Target) }',
  '$Compiler = Get-HumCorpusCompiler $Target $Name',
  '$Hum = $Compiler.Path',
  '. Invoke-HumCompilerCorpusPhase',
  'if ((Get-HumCorpusCompiler $Target $Name).Sha256 -cne $Compiler.Sha256) { throw "$Platform Full corpus compiler changed during checks" }'
)
$Creation=@($SidecarBody | Where-Object { $_.Extent.Text -ceq $CreateRoute[0] })
Assert-Policy ($Creation.Count -eq 1) 'Full corpus has a single private target creation'
$CreateIndex=[Array]::IndexOf($SidecarBody,$Creation[0])
$BuildIndex=$CreateIndex + $CreateRoute.Count + 1
Assert-Policy ($BuildIndex + $BuildRoute.Count -lt $SidecarBody.Count) 'Full corpus owns target creation and build'
for ($Index=0; $Index -lt $CreateRoute.Count; $Index++) {
  Assert-Policy ($SidecarBody[$CreateIndex + $Index].Extent.Text -ceq $CreateRoute[$Index]) 'Full corpus creates a fresh private target'
}
$EmptyGate=$SidecarBody[$BuildIndex - 1]
Assert-Policy ($EmptyGate -is [Management.Automation.Language.IfStatementAst] -and $EmptyGate.Clauses.Count -eq 1 -and
  $null -eq $EmptyGate.ElseClause -and
  $EmptyGate.Clauses[0].Item1.Extent.Text -ceq '@(Get-ChildItem -LiteralPath $Target -Force -ErrorAction Stop).Count -ne 0' -and
  $EmptyGate.Clauses[0].Item2.Statements.Count -eq 1 -and
  $EmptyGate.Clauses[0].Item2.Statements[0] -is [Management.Automation.Language.ThrowStatementAst]) 'Full corpus refuses a populated target before building'
for ($Index=0; $Index -lt $BuildRoute.Count; $Index++) {
  Assert-Policy ($SidecarBody[$BuildIndex + $Index].Extent.Text -ceq $BuildRoute[$Index]) 'Full corpus uses and rechecks only the private compiler'
}
$Phase=@($SidecarBody | Where-Object { & $SharedCommand $_ '. Invoke-HumCompilerCorpusPhase' })
$Footer=@($SidecarBody | Where-Object { $_.Extent.Text -ceq 'Write-Host "$Platform Full part completed: corpus"' })
Assert-Policy ($Phase.Count -eq 1 -and $Footer.Count -eq 1 -and
  [object]::ReferenceEquals($SidecarBody[-1],$Footer[0])) 'Full corpus runs one checked phase and ends with its own footer'
$EditorCalls=@($SharedDefinitions['Invoke-HumCompilerCorpusChecks'].Body.FindAll({
  param($Node)
  $Node -is [Management.Automation.Language.CommandAst] -and $Node.GetCommandName() -ceq 'Invoke-RepoScript' -and
  $Node.CommandElements.Count -gt 1 -and $Node.CommandElements[1].Extent.Text -ceq '''editor fixture recovery'''
},$true))
Assert-Policy ($EditorCalls.Count -eq 1 -and
  $EditorCalls[0].Extent.Text -ceq 'Invoke-RepoScript ''editor fixture recovery'' ''check_editor_fixtures.ps1'' @($Hum)') 'editor fixtures receive the actual corpus compiler path'

$LoadCorpusDirectory=Import-PolicyTestFunction $Source 'Assert-HumCorpusDirectory'
$LoadCorpusCompiler=Import-PolicyTestFunction $Source 'Get-HumCorpusCompiler'
& {
  . $LoadCorpusCompiler
  . (Import-PolicyTestFunction $Source 'Invoke-HumFullCorpusPart')
  $Calls=[Collections.Generic.List[string]]::new()
  function Join-Path {
    [void]$Calls.Add('path')
    throw 'modeled corpus path boundary'
  }
  $Git={ [void]$Calls.Add('git'); throw 'modeled corpus Git boundary' }
  foreach ($BadName in @($null,'','../hum','hum.cmd','hum-dev','hum.exe/..',' hum')) {
    $Failure=$null
    try { Get-HumCorpusCompiler 'unused-target' $BadName } catch { $Failure=$_ }
    Assert-Policy ($null -ne $Failure -and $Failure.Exception.Message -ceq 'Full corpus compiler name is unsupported' -and
      $Calls.Count -eq 0) 'corpus compiler refuses unsupported names before path or file access'
  }
  foreach ($BadPlatform in @($null,'','Linux','MacOS','Windows/../Ubuntu','hum','Windows ')) {
    $Failure=$null
    try { Invoke-HumFullCorpusPart 'unused-cargo' $BadPlatform } catch { $Failure=$_ }
    Assert-Policy ($null -ne $Failure -and $Failure.Exception.Message -ceq 'Full corpus platform is unsupported' -and
      $Calls.Count -eq 0) 'corpus refuses unsupported platforms before Git or Cargo'
  }
  foreach ($Name in @('hum.exe','hum','HUM.EXE','HUM')) {
    $Calls.Clear()
    $Failure=$null
    try { Get-HumCorpusCompiler 'unused-target' $Name } catch { $Failure=$_ }
    Assert-Policy ($null -ne $Failure -and $Failure.Exception.Message -ceq 'modeled corpus path boundary' -and
      $Calls.Count -eq 1 -and $Calls[0] -ceq 'path') 'corpus preserves admitted compiler names at the first path boundary'
  }
  foreach ($Platform in @('Windows','Ubuntu','windows','ubuntu')) {
    $Calls.Clear()
    $Failure=$null
    try { Invoke-HumFullCorpusPart 'unused-cargo' $Platform } catch { $Failure=$_ }
    Assert-Policy ($null -ne $Failure -and $Failure.Exception.Message -ceq 'modeled corpus Git boundary' -and
      $Calls.Count -eq 1 -and $Calls[0] -ceq 'git') 'corpus preserves admitted platforms at the first Git boundary'
  }
}
& {
  . $LoadCorpusDirectory
  . $LoadCorpusCompiler
  # Model the actual resolver on all hosts without writing or executing a binary.
  $PrivateTarget=Join-Path ([IO.Path]::GetTempPath()) 'modeled-corpus-target'
  $Debug=Join-Path $PrivateTarget 'debug'
  $Fresh=Join-Path $Debug 'hum.exe'
  $Shared=Join-Path (Join-Path $Root 'target/debug') 'hum.exe'
  $TargetItem=[pscustomobject]@{PSIsContainer=$true;Attributes=[IO.FileAttributes]::Directory;Parent=$null}
  $DebugItem=[pscustomobject]@{PSIsContainer=$true;Attributes=[IO.FileAttributes]::Directory;Parent=$TargetItem}
  $FileItem=[pscustomobject]@{PSIsContainer=$false;Attributes=[IO.FileAttributes]::Normal;Length=20}
  $Items=@{}
  $Items[$Debug]=$DebugItem
  $Items[$Fresh]=$FileItem
  $Items[$Shared]=[pscustomobject]@{PSIsContainer=$false;Attributes=[IO.FileAttributes]::Normal;Length=20}
  $Hashed=[Collections.Generic.List[string]]::new()
  function Get-Item {
    [CmdletBinding()]
    param([string] $LiteralPath,[switch] $Force)
    if (-not $Force -or -not $Items.ContainsKey($LiteralPath)) { throw 'modeled corpus path absent' }
    $Items[$LiteralPath]
  }
  function Get-FileHash([string] $LiteralPath,[string] $Algorithm) {
    $Hashed.Add($LiteralPath)
    if ($Algorithm -cne 'SHA256') { throw 'wrong corpus hash algorithm' }
    [pscustomobject]@{Hash=('A'*64)}
  }
  $Identity=Get-HumCorpusCompiler $PrivateTarget 'hum.exe'
  Assert-Policy ($Identity.Path -ceq $Fresh -and $Identity.Sha256 -ceq ('a'*64) -and
    $Hashed.Count -eq 1 -and $Hashed[0] -ceq $Fresh) 'Windows corpus resolves and hashes its exact private compiler'
  $Hashed.Clear()
  $UbuntuFresh=Join-Path $Debug 'hum'
  $Items[$UbuntuFresh]=$FileItem
  $UbuntuIdentity=Get-HumCorpusCompiler $PrivateTarget 'hum'
  Assert-Policy ($UbuntuIdentity.Path -ceq $UbuntuFresh -and $UbuntuIdentity.Sha256 -ceq ('a'*64) -and
    $Hashed.Count -eq 1 -and $Hashed[0] -ceq $UbuntuFresh) 'Ubuntu corpus resolves and hashes its exact private compiler'
  $Hashed.Clear()
  [void]$Items.Remove($UbuntuFresh)
  Assert-PolicyRejects { Get-HumCorpusCompiler $PrivateTarget 'hum' } 'Ubuntu corpus refuses an absent private compiler with the other platform file present'
  $Resolve={ Get-HumCorpusCompiler $PrivateTarget 'hum.exe' }
  [void]$Items.Remove($Fresh)
  Assert-PolicyRejects $Resolve 'Windows corpus refuses an absent private compiler even with a shared compiler'
  $Items[$Fresh]=$FileItem
  $FileItem.Attributes=[IO.FileAttributes]::ReparsePoint
  Assert-PolicyRejects $Resolve 'Windows corpus refuses a reparse executable'
  $FileItem.Attributes=[IO.FileAttributes]::Normal
  $TargetItem.Attributes=[IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint
  Assert-PolicyRejects $Resolve 'Windows corpus refuses a reparse target ancestor'
  $TargetItem.Attributes=[IO.FileAttributes]::Directory
  $FileItem.Length=0
  Assert-PolicyRejects $Resolve 'Windows corpus refuses an empty executable'
  Assert-Policy ($Hashed.Count -eq 0) 'Windows corpus refuses these inputs before hashing any file'
}
foreach($Route in @(
  @('Invoke-HumCompilerFrontChecks','Invoke-HumRuntimeProgramChecks','. Invoke-HumRuntimeProgramChecks $Cargo $Hum'),
  @('Invoke-HumCompilerFrontChecks','Invoke-HumCompilerPrivacyChecks','Invoke-HumCompilerPrivacyChecks $Cargo'),
  @('Invoke-HumCompilerCorpusChecks','Invoke-HumLanguageProgramChecks','Invoke-HumLanguageProgramChecks $Hum')
)) {
  $Body=$SharedDefinitions[$Route[0]].Body;$Name=$Route[1]
  $Calls=@($Body.FindAll({param($Node)$Node -is [Management.Automation.Language.CommandAst] -and $Node.GetCommandName() -ceq $Name},$true))
  $Direct=@($Body.EndBlock.Statements|Where-Object{& $SharedCommand $_ $Route[2]})
  Assert-Policy ($Calls.Count -eq 1 -and $Direct.Count -eq 1 -and [object]::ReferenceEquals($Calls[0],$Direct[0].PipelineElements[0])) "Full shared transitive ownership: $Name"
}
$AqCorpusCalls=@($SharedDefinitions['Invoke-HumCompilerCorpusChecks'].Body.FindAll({
  param($Node)
  $Node -is [Management.Automation.Language.CommandAst] -and $Node.GetCommandName() -ceq 'Get-AqRustProductionSource'
},$true))
Assert-Policy ($AqCorpusCalls.Count -eq 3) 'isolated corpus retains the three shared scanner calls'

function Get-SourceAuditTextDigest([string] $Text) {
  [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Text))).ToLowerInvariant()
}

function Assert-HumF4CoreSourceOnlyRoutes([Management.Automation.Language.ScriptBlockAst] $Tree) {
  $ModeParam = @($Tree.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -ceq 'F4CoreSourceOnly' })
  Assert-Policy ($ModeParam.Count -eq 1 -and $ModeParam[0].StaticType -eq [switch]) 'F4 source-only switch ownership'

  $Startup = @($Tree.EndBlock.Statements | Where-Object { $_ -isnot [Management.Automation.Language.FunctionDefinitionAst] })
  Assert-Policy ($Startup.Count -ge 3 -and $Startup[0].Extent.Text -ceq '$ErrorActionPreference = ''Stop''' -and
    $Startup[1] -is [Management.Automation.Language.IfStatementAst] -and $Startup[1].Clauses[0].Item1.Extent.Text -ceq '$F4CoreSourceOnly') 'F4 source-only route is first after error policy'
  $Route = $Startup[1]
  # Bind the complete early route, including admission, read-only commands,
  # information suppression and terminal exits. The two readers and assertion
  # own separate pins, so this cannot hide a change behind a shared call.
  Assert-Policy ((Get-SourceAuditTextDigest $Route.Extent.Text) -ceq 'e6281bf6e54db9d97fea03b3f3da4c806ea96745eb9eeddd2876a1529688859e') 'F4 source-only admission, effects and exits'

  $Owners = @{}
  foreach ($Name in 'Get-HumRepoRustSources','Get-AqRustProductionSource','Assert-HumF4CoreSourceAudit','Invoke-HumCompilerFrontChecks') {
    $Definitions = @($Tree.FindAll({
      param($Node)
      $Node -is [Management.Automation.Language.FunctionDefinitionAst] -and
        ($Node.Name -replace '^(?:global|local|script|private):', '') -eq $Name
    }, $true))
    Assert-Policy ($Definitions.Count -eq 1 -and $Definitions[0].Name -ceq $Name -and
      [object]::ReferenceEquals($Definitions[0].Parent,$Tree.EndBlock)) "F4 source-only unique owner: $Name"
    if ($Name -cne 'Invoke-HumCompilerFrontChecks') {
      Assert-Policy ($Definitions[0].Extent.EndOffset -lt $Route.Extent.StartOffset) "F4 source-only early owner: $Name"
    }
    $Owners[$Name] = $Definitions[0]
  }
  $Statements = @($Owners['Assert-HumF4CoreSourceAudit'].Body.EndBlock.Statements)
  Assert-Policy ($Statements.Count -eq 50) 'F4 assertion retains all original statements'
  $First = $Statements[0].Extent.StartOffset
  $Last = $Statements[-1].Extent.EndOffset
  $Span = $Tree.Extent.Text.Substring($First - $Tree.Extent.StartOffset,$Last - $First)
  Assert-Policy ((Get-SourceAuditTextDigest $Span) -ceq '466e7dad900e0a319c480d81b18547116a2fbf10ff0d4f653c8501f7b54cc105') 'F4 shared statement span is unchanged'

  $Normal = @($Owners['Invoke-HumCompilerFrontChecks'].Body.EndBlock.Statements)
  $DotCall = @($Normal | Where-Object { $_.Extent.Text -ceq '. Assert-HumF4CoreSourceAudit' })
  $At = if ($DotCall.Count -eq 1) { [Array]::IndexOf($Normal,$DotCall[0]) } else { -1 }
  Assert-Policy ($At -gt 0 -and $At -lt $Normal.Count - 1 -and
    $Normal[$At - 1].Extent.Text -ceq 'Assert-AqRustProductionSourceContract' -and
    $Normal[$At + 1].Extent.Text -ceq 'Invoke-HumCompilerPrivacyChecks $Cargo') 'F4 compiler front retains its dot-source scope and slot'
  $Calls = @($Tree.FindAll({
    param($Node) $Node -is [Management.Automation.Language.CommandAst] -and $Node.GetCommandName() -eq 'Assert-HumF4CoreSourceAudit'
  }, $true))
  Assert-Policy ($Calls.Count -eq 2) 'F4 assertion has only its focused and compiler-front callers'
  $Route.Extent.Text
}

$F4SourceRoute = Assert-HumF4CoreSourceOnlyRoutes $SharedAst
$F4NormalCall = '. Assert-HumF4CoreSourceAudit'
$F4FocusCall = 'Assert-HumF4CoreSourceAudit 6>$null'
$F4PrivacyCall = 'Invoke-HumCompilerPrivacyChecks $Cargo'
$F4Cases = @(
  @('late focused route', $Source.Replace($F4SourceRoute, '') + [char]10 + $F4SourceRoute),
  @('mixed AQ admission', $Source.Replace($F4SourceRoute, $F4SourceRoute.Replace('$PSBoundParameters.ContainsKey(''SessionAqMainSourceOnly'') -or ', ''))),
  @('missing focused call', $Source.Replace($F4FocusCall, 'Write-Output ignored')),
  @('focused fallthrough', $Source.Replace($F4SourceRoute, $F4SourceRoute.Replace('exit 0', ''))),
  @('focused native invocation', $Source.Replace($F4FocusCall, "$F4FocusCall; cargo build")),
  @('focused source write', $Source.Replace($F4FocusCall, "$F4FocusCall; Set-Content src/parser.rs changed")),
  @('focused inventory breadcrumb', $Source.Replace($F4FocusCall, 'Assert-HumF4CoreSourceAudit')),
  @('focused Full credit', $Source.Replace('F4 Core source audit passed (source-only)', 'All Hum preflight checks passed.')),
  @('plain compiler call', $Source.Replace($F4NormalCall, 'Assert-HumF4CoreSourceAudit')),
  @('duplicated compiler call', $Source.Replace($F4NormalCall, "$F4NormalCall; $F4NormalCall")),
  @('case-variant duplicate call', $Source.Replace($F4NormalCall, "$F4NormalCall; assert-humf4coresourceaudit")),
  @('late compiler call', $Source.Replace($F4NormalCall, '').Replace($F4PrivacyCall, "$F4PrivacyCall; $F4NormalCall")),
  @('case-variant duplicate owner', $Source.Replace($F4SourceRoute, "function assert-humf4coresourceaudit {}" + [char]10 + $F4SourceRoute)),
  @('scope-qualified duplicate owner', $Source.Replace($F4SourceRoute, "function script:Assert-HumF4CoreSourceAudit {}" + [char]10 + $F4SourceRoute)),
  @('omitted final assertion', $Source.Replace("throw 'Replacement F4 F4-selector audit-arm pinning drifted'", 'return'))
)
foreach ($Case in $F4Cases) {
  Assert-Policy ($Case[1] -cne $Source) "initialized F4 corruption: $($Case[0])"
  $F4Tokens = $null; $F4Errors = $null
  $F4Ast = [Management.Automation.Language.Parser]::ParseInput($Case[1],[ref]$F4Tokens,[ref]$F4Errors)
  Assert-Policy ($F4Errors.Count -eq 0) "F4 corruption is valid PowerShell: $($Case[0])"
  Assert-PolicyRejects { Assert-HumF4CoreSourceOnlyRoutes $F4Ast } "F4 rejects: $($Case[0])"
}

function Assert-HumSessionAqMainSourceRoutes([Management.Automation.Language.ScriptBlockAst] $Tree) {
  $Params = @($Tree.ParamBlock.Parameters)
  $ModeParam = @($Params | Where-Object { $_.Name.VariablePath.UserPath -ceq 'SessionAqMainSourceOnly' })
  $RootParam = @($Params | Where-Object { $_.Name.VariablePath.UserPath -ceq 'RepoRoot' })
  Assert-Policy ($ModeParam.Count -eq 1 -and $ModeParam[0].StaticType -eq [switch] -and
    $RootParam.Count -eq 1 -and $RootParam[0].StaticType -eq [string]) 'Session AQ source-only parameter ownership'

  $Startup = @($Tree.EndBlock.Statements | Where-Object { $_ -isnot [Management.Automation.Language.FunctionDefinitionAst] })
  Assert-Policy ($Startup.Count -ge 3 -and $Startup[0].Extent.Text -ceq '$ErrorActionPreference = ''Stop''' -and
    $Startup[1].Extent.Text -ceq $F4SourceRoute -and $Startup[2] -is [Management.Automation.Language.IfStatementAst] -and
    $Startup[2].Clauses.Count -eq 1 -and $Startup[2].Clauses[0].Item1.Extent.Text -ceq '$SessionAqMainSourceOnly' -and
    $null -eq $Startup[2].ElseClause) 'Session AQ source-only dispatch precedes preflight setup'
  $Route = $Startup[2].Clauses[0].Item2
  $RouteStatements = @($Route.Statements)
  Assert-Policy ($RouteStatements.Count -eq 3 -and $RouteStatements[0] -is [Management.Automation.Language.TryStatementAst] -and
    $RouteStatements[1].Extent.Text -ceq '[Console]::WriteLine(''Session AQ main source audit passed (source-only)'')' -and
    $RouteStatements[2].Extent.Text -ceq 'exit 0') 'Session AQ source-only success exits without preflight fallthrough'
  $Admission = $RouteStatements[0]
  $Guard = $Admission.Body.Statements[0]
  Assert-Policy ($Guard -is [Management.Automation.Language.IfStatementAst] -and $Guard.Clauses.Count -eq 1 -and
    ($Guard.Clauses[0].Item1.Extent.Text -replace '\s+', ' ') -ceq
      '$PSBoundParameters.ContainsKey(''EvidenceTier'') -or $PSBoundParameters.ContainsKey(''PhaseDiagnostics'') -or -not [string]::IsNullOrEmpty($env:HUM_EVIDENCE_RECEIPT)' -and
    $Guard.Clauses[0].Item2.Statements[0] -is [Management.Automation.Language.ThrowStatementAst]) 'Session AQ source-only excludes profile, phase and receipt arguments'
  $Location = $Admission.Body.Statements[-1]
  Assert-Policy ($Location -is [Management.Automation.Language.TryStatementAst] -and
    $Location.Finally.Statements.Count -eq 1 -and
    $Location.Finally.Statements[0].Extent.Text -ceq 'Pop-Location') 'Session AQ source-only restores the checkout location'
  $Audit = $Location.Body.Statements[-1]
  Assert-Policy ($Audit -is [Management.Automation.Language.TryStatementAst] -and
    $Audit.Body.Statements.Count -eq 1 -and (& $SharedCommand $Audit.Body.Statements[0] 'Assert-HumSessionAqMainSource') -and
    $Audit.CatchClauses.Count -eq 1 -and $Audit.CatchClauses[0].Body.Statements[-1].Extent.Text -ceq 'exit 1' -and
    $Admission.CatchClauses.Count -eq 1 -and $Admission.CatchClauses[0].Body.Statements[-1].Extent.Text -ceq 'exit 2') 'Session AQ source-only assertion and exit ownership'
  $Commands = @($Route.FindAll({ param($Node) $Node -is [Management.Automation.Language.CommandAst] }, $true))
  Assert-Policy (($Commands.GetCommandName() -join ',') -ceq 'Join-Path,Get-Item,Push-Location,Get-Item,Assert-HumSessionAqMainSource,Pop-Location' -and
    @($Commands | Where-Object InvocationOperator -NE ([Management.Automation.Language.TokenKind]::Unknown)).Count -eq 0) 'Session AQ source-only has no native or evidence route'
  $Methods = @($Route.FindAll({ param($Node)
    $Node -is [Management.Automation.Language.InvokeMemberExpressionAst]
  }, $true) | ForEach-Object { $_.Extent.Text })
  Assert-Policy (($Methods -join ',') -ceq (
    '$PSBoundParameters.ContainsKey(''EvidenceTier''),$PSBoundParameters.ContainsKey(''PhaseDiagnostics''),[string]::IsNullOrEmpty($env:HUM_EVIDENCE_RECEIPT),' +
    '$PSBoundParameters.ContainsKey(''RepoRoot''),[Console]::Error.WriteLine($_.Exception.Message),' +
    '[Console]::Error.WriteLine("Session AQ source audit UNAVAILABLE - $($_.Exception.Message)"),[Console]::WriteLine(''Session AQ main source audit passed (source-only)'')'
  )) 'Session AQ source-only owns only its result output'

  $Corpus = @($Tree.EndBlock.Statements | Where-Object {
    $_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -ceq 'Invoke-HumCompilerCorpusChecks'
  })
  Assert-Policy ($Corpus.Count -eq 1) 'Session AQ corpus owner'
  $Statements = @($Corpus[0].Body.EndBlock.Statements)
  $Call = @($Statements | Where-Object { & $SharedCommand $_ 'Assert-HumSessionAqMainSource' })
  $Index = if ($Call.Count -eq 1) { [Array]::IndexOf($Statements, $Call[0]) } else { -1 }
  Assert-Policy ($Index -gt 0 -and $Index -lt $Statements.Count - 1 -and
    $Statements[$Index - 1].Extent.Text.EndsWith('throw ''Session AP predicate typed-owner transport evidence is missing'' }', [StringComparison]::Ordinal) -and
    $Statements[$Index + 1] -is [Management.Automation.Language.AssignmentStatementAst] -and
    $Statements[$Index + 1].Left.VariablePath.UserPath -ceq 'ApCoreValidationNeedle') 'Session AQ corpus call preserves its AP-before-AQ slot'
  $AllCalls = @($Tree.FindAll({ param($Node)
    $Node -is [Management.Automation.Language.CommandAst] -and $Node.GetCommandName() -ceq 'Assert-HumSessionAqMainSource'
  }, $true))
  Assert-Policy ($AllCalls.Count -eq 2) 'Session AQ assertion has exactly two callers'
  $Startup[2].Extent.Text
}
$AqSourceRoute = Assert-HumSessionAqMainSourceRoutes $SharedAst
$AqCall = 'Assert-HumSessionAqMainSource'
$AqCorpusCall = [regex]::Match($Source, '(?m)^  Assert-HumSessionAqMainSource\r?\n(?=  \$ApCoreValidationNeedle)').Value
Assert-Policy ($AqCorpusCall.Length -gt 0) 'Session AQ corpus corruption target exists'
$AqCases = @(
  @('missing focused call', $Source.Replace($AqSourceRoute, $AqSourceRoute.Replace($AqCall, 'Write-Output ignored'))),
  @('late focused route', $Source.Replace($AqSourceRoute, '') + [char]10 + $AqSourceRoute),
  @('missing corpus call', $Source.Replace($AqCorpusCall, '')),
  @('late corpus call', $Source.Replace($AqCorpusCall, '').Replace('  $ApIrValidationNeedle = ', $AqCorpusCall + '  $ApIrValidationNeedle = ')),
  @('focused fallthrough', $Source.Replace($AqSourceRoute, $AqSourceRoute.Replace('exit 0', ''))),
  @('focused native invocation', $Source.Replace($AqSourceRoute, $AqSourceRoute.Replace($AqCall, "$AqCall; cargo build"))),
  @('focused Full credit', $Source.Replace($AqSourceRoute, $AqSourceRoute.Replace('Session AQ main source audit passed (source-only)', 'All Hum preflight checks passed.')))
)
foreach ($AqCase in $AqCases) {
  Assert-Policy ($AqCase[1] -cne $Source) "initialized Session AQ corruption: $($AqCase[0])"
  $AqTokens=$null; $AqErrors=$null
  $AqAst=[Management.Automation.Language.Parser]::ParseInput($AqCase[1],[ref]$AqTokens,[ref]$AqErrors)
  Assert-Policy ($AqErrors.Count -eq 0) "Session AQ corruption is valid PowerShell: $($AqCase[0])"
  Assert-PolicyRejects { Assert-HumSessionAqMainSourceRoutes $AqAst } "Session AQ rejects: $($AqCase[0])"
}

& {
  . (Import-PolicyTestFunction $Source 'Get-Wo25UnitCProcessEvidence')
  $FixturePid=[int]::MaxValue-1
  $AncestorPid=[int]::MaxValue-2
  $MissingPid=[int]::MaxValue-3
  $Created=[datetime]::new(2026,1,1,0,0,0,[DateTimeKind]::Utc)
  $AncestorCreated=$Created
  $ComparedFrom=$Created.AddSeconds(1)
  $ComparedTo=$Created.AddSeconds(2)
  $Unavailable=$false
  function Get-CimInstance {
    [CmdletBinding()]
    param([string] $ClassName,[string[]] $Property)
    if ($Unavailable -or $ClassName -cne 'Win32_Process' -or
        ($Property -join ',') -cne 'Name,ProcessId,ParentProcessId,CreationDate') { throw 'modeled process provider refused' }
    [pscustomobject]@{Name='pwsh.exe'; ProcessId=$PID; ParentProcessId=$AncestorPid; CreationDate=$Created}
    [pscustomobject]@{Name='cargo.exe'; ProcessId=$AncestorPid; ParentProcessId=0; CreationDate=$AncestorCreated}
    [pscustomobject]@{Name='rustc.exe'; ProcessId=$FixturePid; ParentProcessId=$PID; CreationDate=$Created}
  }
  $Snapshot=Get-Wo25UnitCProcessEvidence @($FixturePid,$MissingPid) $ComparedFrom $ComparedTo
  $Fixture=@($Snapshot.rows | Where-Object pid -EQ $FixturePid)
  Assert-Policy ($Snapshot.status -ceq 'observed' -and $Snapshot.observer_pid -eq $PID -and
    $Snapshot.rows.Count -eq 3 -and $Fixture.Count -eq 1 -and $Fixture[0].parent_pid -eq $PID -and
    $Fixture[0].name -ceq 'rustc.exe' -and $Fixture[0].created_utc -ceq $Created.ToString('o')) 'Unit C records identities and parent links'
  Assert-Policy (($Snapshot.compared_pids -join ',') -ceq "$FixturePid,$MissingPid" -and
    @($Snapshot.rows | Where-Object pid -EQ $MissingPid).Count -eq 0) 'Unit C keeps a compared PID even when attribution missed it'
  Assert-Policy ($Snapshot.compared_from_utc -ceq $ComparedFrom.ToString('o') -and
    $Snapshot.compared_to_utc -ceq $ComparedTo.ToString('o')) 'Unit C preserves the comparison window separately from the provider window'
  $AncestorCreated=$Created.AddMilliseconds(500)
  $Snapshot=Get-Wo25UnitCProcessEvidence @($FixturePid) $ComparedFrom $ComparedTo
  $Observer=@($Snapshot.rows | Where-Object pid -EQ $PID)
  Assert-Policy ($Observer.Count -eq 1 -and $Observer[0].parent_pid -eq $AncestorPid -and
    @($Snapshot.rows | Where-Object pid -EQ $AncestorPid).Count -eq 0) 'Unit C preserves but does not follow a reused parent PID'
  $Unavailable=$true
  $Snapshot=Get-Wo25UnitCProcessEvidence @($FixturePid) $ComparedFrom $ComparedTo
  Assert-Policy ($Snapshot.status -ceq 'unavailable' -and $Snapshot.rows.Count -eq 0 -and
    $Snapshot.compared_pids.Count -eq 1 -and $Snapshot.compared_pids[0] -eq $FixturePid) 'Unit C preserves compared IDs when attribution is unavailable'
}
$Isolation=@($SharedAst.EndBlock.Statements | Where-Object {
  $_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -ceq 'Assert-Wo25UnitCIsolationContract'
})
Assert-Policy ($Isolation.Count -eq 1) 'Unit C owns its existing process guard'
$PidMismatch=@($Isolation[0].Body.FindAll({
  param($Node)
  $Node -is [Management.Automation.Language.IfStatementAst] -and $Node.Clauses[0].Item1.Extent.Text -ceq
    '[string]::Join('','',$PriorProcesses) -cne [string]::Join('','',$FinalProcesses)'
},$true))
Assert-Policy ($PidMismatch.Count -eq 1 -and $PidMismatch[0].Clauses[0].Item2.Statements.Count -eq 1 -and
  $PidMismatch[0].Clauses[0].Item2.Statements[0] -is [Management.Automation.Language.TryStatementAst] -and
  $PidMismatch[0].Clauses[0].Item2.Statements[0].Finally.Statements[0].Extent.Text -ceq
    'throw ''Unit C isolation control process quiescence failed''') 'Unit C PID mismatch still throws even if evidence collection fails'

# These pins protect the mechanically shared bodies from silent omissions.
# They are source-closure evidence, never a claim that the full corpus ran.
$CompilerBodies=@{
  'Invoke-HumCompilerFrontChecks'='5b40a77c364f34e8fc97cb577e9a68195d8940c4f0210d6ff6bbdf111dcf24d2'
  'Assert-HumF4CoreSourceAudit'='6a6a0b9e93645c757c07bd4bb258ee569885a2d79fe7f2f6eac561499be353fd'
  'Get-HumRepoRustSources'='f42cf0d03d3cd6660f29d4cbefafde65d125933cd36652fb97de51508f027b2d'
  'Get-AqRustProductionSource'='51fe78de6bd0fe820c67ca238ed344ed8f45a12f9d74b34b8109d9a9ac6ac379'
  'Invoke-HumWo22Wo23MutationCampaigns'='853630100c06b135c7a806576ce280de12b9b7634872b24a1d62d5ffab967ec4'
  'Invoke-HumCompilerCorpusChecks'='21ed9e6c4fcf3b698f52830dd5d489b24bb0c121ee68330212c588f721a97649'
  'Assert-HumSessionAqMainSource'='6bc7e48f079a505f76ffac3414a3c49d3acaa410f1ddae61ee81201de4077ec6'
  'Invoke-HumUseAfterMoveRuntimeCheck'='a7c5db7146519cba950ec4ba2de9a0f15bf505bbfde0bc855b2e49c9a74a34f8'
  'Invoke-HumUseAfterMoveProjectionCheck'='d1708df1234a0cbdf4f686d48facad32ccfb2bcc7baa834281d2246b748f41f0'
}
foreach($Name in $CompilerBodies.Keys){
  $Definition=(Import-PolicyTestFunction $Source $Name).ToString()
  $Tokens=$null;$Errors=$null;$Ast=[Management.Automation.Language.Parser]::ParseInput($Definition,[ref]$Tokens,[ref]$Errors)
  $Function=@($Ast.EndBlock.Statements)[0]
  $Body=$Function.Body.Extent.Text
  $Hasher=[Security.Cryptography.SHA256]::Create()
  try {
    $Digest=-join($Hasher.ComputeHash([Text.Encoding]::UTF8.GetBytes($Body))|ForEach-Object{$_.ToString('x2')})
    $ExpectedDigest = $CompilerBodies[$Name]
    Assert-Policy ($Digest -ceq $ExpectedDigest) "complete shared body ${Name} changed: expected ${ExpectedDigest}, found ${Digest}. If the change is intended, update the pin in the `$CompilerBodies table in tools/test_ci_policy.ps1"
    $First=@($Function.Body.EndBlock.Statements)[0].Extent.Text
    $Omitted=$Body.Replace($First,'')
    $BadDigest=-join($Hasher.ComputeHash([Text.Encoding]::UTF8.GetBytes($Omitted))|ForEach-Object{$_.ToString('x2')})
    Assert-Policy ($Omitted -cne $Body -and $BadDigest -cne $CompilerBodies[$Name]) "initialized body omission $Name"
  } finally {$Hasher.Dispose()}
}
foreach($Name in @('Get-Wo25Sha256','Assert-Wo25EvidenceTierDispatcherContract','Assert-Wo25UnitBFullPreflightWorkflowRoute','Get-Wo25ExhaustiveWorkflowRouteFailure')) {
  . (Import-PolicyTestFunction $Source $Name)
}
Assert-Wo25EvidenceTierDispatcherContract $Source -SkipStaleControl
Assert-Policy $true 'complete corpus helper source passes the actual WO25 dispatcher contract'
foreach ($Admission in @(
  @('function Get-HumCorpusCompiler([string] $Target, [string] $Name) {',
    'function Get-HumCorpusCompiler([string] $Target, [ValidateSet(''hum.exe'',''hum'')][string] $Name) {'),
  @('  param([string] $Cargo, [string] $Platform)',
    '  param([string] $Cargo, [ValidateSet(''Windows'',''Ubuntu'')][string] $Platform)'))) {
  Assert-Policy (([regex]::Matches($Source,[regex]::Escape($Admission[0]))).Count -eq 1) 'corpus helper admission regression targets one actual owner'
  $Failure=$null
  try { Assert-Wo25EvidenceTierDispatcherContract ($Source.Replace($Admission[0],$Admission[1])) -SkipStaleControl } catch { $Failure=$_ }
  Assert-Policy ($null -ne $Failure -and $Failure.Exception.Message -ceq 'Work Order 25 evidence-tier dispatcher retained a stale or additional admission rule or boundary invocation') 'dispatcher still refuses an additional corpus helper admission attribute'
}
Assert-Wo25UnitBFullPreflightWorkflowRoute $Ci
& {
  # Exercise the real transport consumer on complete workflow bytes. Only
  # its three read-only inputs are copied; no workflow or project is run.
  Set-StrictMode -Version Latest
  . (Import-PolicyTestFunction $Source 'Assert-Wo25UnitBTransportContract')
  $RepoRoot=[IO.Path]::GetFullPath((Join-Path ([IO.Path]::GetTempPath()) ('hum-ci-transport-'+[Guid]::NewGuid().ToString('N'))))
  if(Test-Path -LiteralPath $RepoRoot){throw 'ci_policy_test: transport fixture collision'}
  $null=New-Item -ItemType Directory -Path $RepoRoot -ErrorAction Stop
  $Directories=@('.github','.github/workflows','fixtures','fixtures/evidence','crates','crates/hum-dev','crates/hum-dev/src')
  $Inputs=@('.github/workflows/ci.yml','fixtures/evidence/summary_corruption_cases.v1.json','crates/hum-dev/src/status.rs')
  try {
    foreach($Relative in $Directories){$null=New-Item -ItemType Directory -Path (Join-Path $RepoRoot $Relative) -ErrorAction Stop}
    foreach($Relative in $Inputs){[IO.File]::Copy((Join-Path $Root $Relative),(Join-Path $RepoRoot $Relative),$false)}
    $WorkflowPath=Join-Path $RepoRoot $Inputs[0]
    $OriginalWorkflow=[IO.File]::ReadAllText($WorkflowPath)
    Assert-Wo25UnitBTransportContract
    Assert-Policy $true 'actual Unit B transport consumer admits the complete current workflow'
    $UbuntuUploads=@([regex]::Matches($OriginalWorkflow,'(?ms)^      - name: Retain Ubuntu Full main transcript\r?\n.*?(?=^      - |\z)'))
    Assert-Policy ($UbuntuUploads.Count -eq 1) 'transport regressions select one actual Ubuntu main upload'
    $Upload=$UbuntuUploads[0].Value
    $Cases=@(
      @('missing','', 'Unit B upload configuration drifted: actual upload step cardinality must match the exact owner table'),
      @('duplicate',($Upload+$Upload), 'Unit B upload configuration drifted: actual upload step cardinality must match the exact owner table'),
      @('foreign owner',$Upload.Replace('Retain Ubuntu Full main transcript','Retain foreign main transcript'), "Unit B upload configuration drifted: missing or duplicate owner 'Retain Ubuntu Full main transcript'"),
      @('wrong identity',$Upload.Replace('id: ubuntu_full_retain','id: foreign_full_retain'), "Unit B upload configuration drifted: owned step 'id' in 'Retain Ubuntu Full main transcript'"),
      @('wrong condition',$Upload.Replace("if: steps.ubuntu_full_capture.outputs.ubuntu_full_part != ''",'if: always()'), "Unit B upload configuration drifted: owned step 'if' in 'Retain Ubuntu Full main transcript'"),
      @('wrong action pin',$Upload.Replace('043fb46d1a93c77aae656e7c1c64a875d1fc6a0a','0000000000000000000000000000000000000000'), "Unit B upload configuration drifted: owned step 'uses' in 'Retain Ubuntu Full main transcript'"),
      @('wrong artifact name',$Upload.Replace('name: hum-ubuntu-full-main-','name: hum-foreign-full-main-'), "Unit B upload configuration drifted: owned with 'name' in 'Retain Ubuntu Full main transcript'"),
      @('wrong path',$Upload.Replace('/stdout.bin','/stderr.bin'), "Unit B upload configuration drifted: owned with 'path' in 'Retain Ubuntu Full main transcript'"),
      @('wrong retention',$Upload.Replace('retention-days: 14','retention-days: 1'), "Unit B upload configuration drifted: owned with 'retention-days' in 'Retain Ubuntu Full main transcript'"),
      @('missing file permissive',$Upload.Replace('if-no-files-found: error','if-no-files-found: warn'), "Unit B upload configuration drifted: owned with 'if-no-files-found' in 'Retain Ubuntu Full main transcript'"),
      @('hidden files',$Upload.Replace('include-hidden-files: false','include-hidden-files: true'), "Unit B upload configuration drifted: owned with 'include-hidden-files' in 'Retain Ubuntu Full main transcript'"),
      @('overwrite',$Upload.Replace('overwrite: false','overwrite: true'), "Unit B upload configuration drifted: owned with 'overwrite' in 'Retain Ubuntu Full main transcript'")
    )
    foreach($Case in $Cases){
      $Changed=$OriginalWorkflow.Replace($Upload,$Case[1])
      Assert-Policy ($Changed -cne $OriginalWorkflow) "initialized transport corruption: $($Case[0])"
      [IO.File]::WriteAllText($WorkflowPath,$Changed)
      $Failure=$null
      try { Assert-Wo25UnitBTransportContract } catch { $Failure=$_ }
      Assert-Policy ($null -ne $Failure -and $Failure.Exception.Message -ceq $Case[2]) "actual transport refusal: $($Case[0])"
    }
    [IO.File]::Copy((Join-Path $Root $Inputs[0]),$WorkflowPath,$true)
    Assert-Wo25UnitBTransportContract
    Assert-Policy $true 'actual Unit B transport consumer admits restored original workflow bytes'
  } finally {
    # Delete only these owned files and empty directories; never recurse.
    foreach($Relative in $Inputs){$Path=Join-Path $RepoRoot $Relative;if([IO.File]::Exists($Path)){[IO.File]::Delete($Path)}}
    for($Index=$Directories.Count-1;$Index -ge 0;$Index--){$Path=Join-Path $RepoRoot $Directories[$Index];if([IO.Directory]::Exists($Path)){[IO.Directory]::Delete($Path,$false)}}
    [IO.Directory]::Delete($RepoRoot,$false)
  }
}
Assert-Policy ($null -eq (Get-Wo25ExhaustiveWorkflowRouteFailure $Ci)) 'Full exhaustive route unchanged'
Assert-Policy ($Workflow.Contains('if: always()') -and $Workflow.Contains('needs: [plan, evaluate, ubuntu_corpus, windows_corpus, windows_mutations]')) 'aggregate runs after any required leg fails'
Assert-Policy ($Workflow.Contains('git show "$($AcceptedBase):tools/check_ci_policy.ps1"')) 'accepted-base policy selection'
Assert-Policy ($Workflow -notmatch 'git show "\$\(\$env:HUM_BASE\):tools/check_ci_policy\.ps1"') 'stale event base never feeds the policy read'
Assert-Policy ($Workflow -notmatch '(?m)^\s*(checks|statuses|id-token):\s*write\s*$' -and $Workflow -notmatch 'pull_request_target:') 'no privileged publisher'
foreach ($Step in @('Generate evidence summary','Upload evidence summary','Upload hum-dev executable')) {
  $Block=[regex]::Match($Ci,'(?ms)^      - name: '+[regex]::Escape($Step)+'\n.*?(?=^      - name: |\z)').Value
  Assert-Policy ($Block.Contains("if: steps.classify.outputs.mode == 'full' && github.event_name == 'push'")) 'push-only anchor contract'
}
# Regression: the ci.yml push classify step must reset $LASTEXITCODE after the
# accepted-policy probe. A failed git show (bootstrap: base without the policy)
# leaves a non-zero native exit code; GitHub fails the step when $LASTEXITCODE
# is non-zero at step end even though the bootstrap branch handles the case
# explicitly. This extracts the real probe block from ci.yml and executes it
# against a policy-less base, asserting exit 0 and the bootstrap path.
$ClassifyStep=[regex]::Match($Ci,'(?ms)^      - name: Classify CI evidence lane\n.*?(?=^      - name: |\z)').Value
Assert-Policy ($ClassifyStep.Length -gt 0) 'classify step found in ci.yml'
# Decision 0025 amendment (2026-09-23, boolean transport; corrected 2026-09-24):
# when the boundary_required boolean arrives as the reusable input (published
# by validation.yml's plan step from the accepted base policy), the classify
# step must forward it to its boundary_required output; the fixed profiles
# read steps.classify.outputs.boundary_required. The 2026-09-23 version gated
# the forward on $env:HUM_CI_EVENT_NAME -ceq 'workflow_call' -- but inside a
# reusable workflow github.event_name is the CALLER's event (pull_request,
# schedule, workflow_dispatch), never 'workflow_call', so the forward NEVER
# ran and the status-boundary skip never took effect on a PR (PR #32, run
# 35961363986: plan published false, input arrived, output stayed empty, the
# suite ran fail-safe). The forward now runs on every event except 'push'
# (push publishes its own boolean above; last-wins would overwrite it) and
# only for the exact inputs 'true'/'false'; anything else stays empty and
# fails safe downstream.
Assert-Policy ($ClassifyStep -match 'HUM_CI_BOUNDARY_REQUIRED_INPUT: \$\{\{ inputs\.boundary_required \}\}') 'classify maps the reusable boundary_required input'
$ForwardProbe=[regex]::Match($ClassifyStep, '(?ms)^\s*if \(\s*\$env:HUM_CI_EVENT_NAME\s+-cne\s+''push''.*?\{\s*"boundary_required=\$env:HUM_CI_BOUNDARY_REQUIRED_INPUT" >> \$env:GITHUB_OUTPUT\s*\}').Value
Assert-Policy ($ForwardProbe.Length -gt 0) 'classify forward block found in ci.yml'
# Execute the extracted forward block under the REAL caller event values and
# assert the forward fires exactly when it should.
function Invoke-BoundaryForwardProbe {
  param([string]$EventName, [string]$InputValue)
  $SavedEvent=$env:HUM_CI_EVENT_NAME
  $SavedInput=$env:HUM_CI_BOUNDARY_REQUIRED_INPUT
  $SavedOutput=$env:GITHUB_OUTPUT
  $TmpFile=$null
  try {
    $env:HUM_CI_EVENT_NAME=$EventName
    $env:HUM_CI_BOUNDARY_REQUIRED_INPUT=$InputValue
    $TmpFile=New-TemporaryFile
    $env:GITHUB_OUTPUT=$TmpFile.FullName
    Invoke-Expression $ForwardProbe
    return Get-Content -LiteralPath $TmpFile.FullName -Raw
  } finally {
    $env:HUM_CI_EVENT_NAME=$SavedEvent
    $env:HUM_CI_BOUNDARY_REQUIRED_INPUT=$SavedInput
    $env:GITHUB_OUTPUT=$SavedOutput
    if ($TmpFile) { Remove-Item -LiteralPath $TmpFile.FullName -Force -ErrorAction SilentlyContinue }
  }
}
Assert-Policy ((Invoke-BoundaryForwardProbe 'pull_request' 'false') -cmatch '^boundary_required=false') 'forward fires on pull_request with false'
Assert-Policy ((Invoke-BoundaryForwardProbe 'pull_request' 'true') -cmatch '^boundary_required=true') 'forward fires on pull_request with true'
Assert-Policy ((Invoke-BoundaryForwardProbe 'schedule' 'false') -cmatch '^boundary_required=false') 'forward fires on schedule'
Assert-Policy ((Invoke-BoundaryForwardProbe 'workflow_dispatch' 'true') -cmatch '^boundary_required=true') 'forward fires on workflow_dispatch'
Assert-Policy (-not (Invoke-BoundaryForwardProbe 'push' 'false')) 'forward does not fire on push (push publishes its own boolean)'
Assert-Policy (-not (Invoke-BoundaryForwardProbe 'pull_request' '')) 'empty input stays empty and fails safe'
Assert-Policy (-not (Invoke-BoundaryForwardProbe 'pull_request' 'bogus')) 'unexpected input stays empty and fails safe'
$ProbeStart=$ClassifyStep.IndexOf('$SavedPreference = $ErrorActionPreference')
$ProbeEndMarker="} else { Write-Host 'Accepted pre-push policy unavailable: Full bootstrap required.' }"
$ProbeEnd=$ClassifyStep.IndexOf($ProbeEndMarker)
Assert-Policy (($ProbeStart -ge 0) -and ($ProbeEnd -gt $ProbeStart)) 'classify probe block located in ci.yml'
$ProbeBlock=$ClassifyStep.Substring($ProbeStart,$ProbeEnd-$ProbeStart+$ProbeEndMarker.Length)
Assert-Policy ($ProbeBlock -match '\$global:LASTEXITCODE = 0') 'classify probe resets LASTEXITCODE after capture'
$OldProbeBase=[Environment]::GetEnvironmentVariable('HUM_CI_BASE_SHA','Process')
Push-Location $Root
try {
  [Environment]::SetEnvironmentVariable('HUM_CI_BASE_SHA','3cd2e8c0d3abdaf7786d710c39891409128cb17e','Process')
  $global:LASTEXITCODE=0
  & ([scriptblock]::Create($ProbeBlock+"`n`$script:ProbePolicyExit = `$PolicyExit"))
  Assert-Policy ($script:ProbePolicyExit -ne 0) 'classify probe takes bootstrap path on policy-less base'
  Assert-Policy ($LASTEXITCODE -eq 0) 'classify probe leaves LASTEXITCODE 0 (no leak)'
} finally {
  [Environment]::SetEnvironmentVariable('HUM_CI_BASE_SHA',$OldProbeBase,'Process')
  Pop-Location
}
# Regression: the ci.yml classify step dot-sourced the accepted policy script,
# whose param() block ($Mode defaults to 'Library') overwrote the step's $Mode.
# The completion check then saw HUM_SELECTED_MODE=Library and threw, failing
# every main push once the base contained the policy. The fix loads the policy
# in a child scope. This extracts the real policy-load block from ci.yml and
# executes it against a policy-bearing base, asserting the step's $Mode is not
# clobbered. Fails on the pre-fix ci.yml.
$LoadStart=$ClassifyStep.IndexOf('$PolicyPath = Join-Path $env:RUNNER_TEMP')
$LoadEndMarker="} else { Write-Host 'Accepted pre-push policy unavailable: Full bootstrap required.' }"
$LoadEnd=$ClassifyStep.IndexOf($LoadEndMarker)
Assert-Policy (($LoadStart -ge 0) -and ($LoadEnd -gt $LoadStart)) 'classify policy-load block located in ci.yml'
$LoadBlock=$ClassifyStep.Substring($LoadStart,$LoadEnd-$LoadStart).TrimEnd()
Assert-Policy ($LoadBlock -match '(?s)& \{\s*\. \$PolicyPath') 'classify policy loads in a child scope'
$ScopeFixture=[IO.Path]::GetFullPath((Join-Path ([IO.Path]::GetTempPath()) ('hum-ci-scope-'+[Guid]::NewGuid().ToString('N'))))
if(Test-Path -LiteralPath $ScopeFixture){throw 'ci_policy_test: fixture collision'}
[IO.Directory]::CreateDirectory($ScopeFixture)|Out-Null
$ScopeIdentity=@('-c','user.name=HumPolicyFixture','-c','user.email=fixture@example.invalid')
$OldScopeEnv=@{}
$ScopeSummary=$null
try {
  $null=Read-HumCiGit $ScopeFixture @('init','-q','-b','main')
  [IO.Directory]::CreateDirectory((Join-Path $ScopeFixture 'tools'))|Out-Null
  [IO.File]::Copy((Join-Path $PSScriptRoot 'check_ci_policy.ps1'),(Join-Path $ScopeFixture 'tools/check_ci_policy.ps1'))
  # Decision 0025: the fixture change lives under the tools/ hygiene-script
  # pin (check_text_hygiene.ps1 selects language rank), so production selects
  # the language profile and the classify step's health gate runs. The fixture
  # installs the isolated gh mock; the regression under test is that the
  # child-scope policy load does not clobber the step's $Mode.
  [IO.File]::WriteAllText((Join-Path $ScopeFixture 'tools/check_text_hygiene.ps1'),"base`n")
  $null=Read-HumCiGit $ScopeFixture @('add','--','tools/check_ci_policy.ps1','tools/check_text_hygiene.ps1')
  $ScopeTreeA=(Read-HumCiGit $ScopeFixture @('write-tree')).Trim()
  $ScopeBase=(Read-HumCiGit $ScopeFixture ($ScopeIdentity+@('commit-tree',$ScopeTreeA,'-m','policy-base'))).Trim()
  [IO.File]::WriteAllText((Join-Path $ScopeFixture 'tools/check_text_hygiene.ps1'),"changed`n")
  $null=Read-HumCiGit $ScopeFixture @('add','--','tools/check_text_hygiene.ps1')
  $ScopeTreeB=(Read-HumCiGit $ScopeFixture @('write-tree')).Trim()
  $ScopeHead=(Read-HumCiGit $ScopeFixture ($ScopeIdentity+@('commit-tree',$ScopeTreeB,'-p',$ScopeBase,'-m','push-head'))).Trim()
  $null=Read-HumCiGit $ScopeFixture @('update-ref','HEAD',$ScopeHead)
  $null=Read-HumCiGit $ScopeFixture @('checkout','-q','--detach',$ScopeHead)
  foreach ($Name in @('HUM_CI_BASE_SHA','HUM_CI_HEAD_SHA','RUNNER_TEMP','GITHUB_STEP_SUMMARY','GITHUB_RUN_ID','GITHUB_RUN_ATTEMPT','GITHUB_REPOSITORY')) {
    $OldScopeEnv[$Name]=[Environment]::GetEnvironmentVariable($Name,'Process')
  }
  [Environment]::SetEnvironmentVariable('HUM_CI_BASE_SHA',$ScopeBase,'Process')
  [Environment]::SetEnvironmentVariable('HUM_CI_HEAD_SHA',$ScopeHead,'Process')
  [Environment]::SetEnvironmentVariable('RUNNER_TEMP',[IO.Path]::GetTempPath(),'Process')
  [Environment]::SetEnvironmentVariable('GITHUB_REPOSITORY','owner/repo','Process')
  $ScopeSummary=Join-Path ([IO.Path]::GetTempPath()) ('hum-ci-scope-summary-'+[Guid]::NewGuid().ToString('N')+'.md')
  [Environment]::SetEnvironmentVariable('GITHUB_STEP_SUMMARY',$ScopeSummary,'Process')
  [Environment]::SetEnvironmentVariable('GITHUB_RUN_ID','0','Process')
  [Environment]::SetEnvironmentVariable('GITHUB_RUN_ATTEMPT','1','Process')
  Push-Location $ScopeFixture
  try {
    $Mode='full'
    $SelectedProfile='full'
    $Policy=git -C $ScopeFixture show "$($ScopeBase):tools/check_ci_policy.ps1" 2>$null
    Assert-Policy ($LASTEXITCODE -eq 0) 'scope fixture policy readable'
    $ScopeGhState = Install-HumCiTestGhMock
    try {
      & ([scriptblock]::Create($LoadBlock+"`n`$script:ScopeModeAfter = `$Mode`n`$script:ScopeProfileAfter = `$SelectedProfile"))
    } finally { Remove-HumCiTestGhMock $ScopeGhState }
    Assert-Policy ($script:ScopeModeAfter -ceq 'full') 'classify policy load leaves step $Mode at full (not Library)'
    Assert-Policy ($script:ScopeProfileAfter -ceq 'language') 'classify push selection honestly selects language for the owned-prefix change'
    Assert-Policy ($LASTEXITCODE -eq 0) 'classify policy load leaves LASTEXITCODE 0'
  } finally { Pop-Location }
} finally {
  foreach ($Entry in $OldScopeEnv.GetEnumerator()) { [Environment]::SetEnvironmentVariable($Entry.Key,$Entry.Value,'Process') }
  if (Test-Path -LiteralPath $ScopeFixture) { Remove-Item -LiteralPath $ScopeFixture -Recurse -Force }
  if ($ScopeSummary -and (Test-Path -LiteralPath $ScopeSummary)) { Remove-Item -LiteralPath $ScopeSummary -Force }
}
# Regression: validation.yml's plan step compared the test merge commit's parents
# against the event's pull_request.base.sha, which goes stale when the target
# branch moves after GitHub builds the merge commit. Every PR open across a
# merge then failed with 'integration parents differ', and re-running could not
# help. The fix derives the accepted base from the merge commit's first parent,
# verifies the second parent is the event head and the base is on the target
# branch. This extracts the real plan block from validation.yml and executes it
# with a stale event base behind the merge commit's first parent, asserting it
# passes and reports the verified base. Fails on the pre-fix validation.yml.
$PlanStepAt=$Workflow.IndexOf('      - name: Select accepted-policy route')
Assert-Policy ($PlanStepAt -ge 0) 'plan step found in validation.yml'
$PlanRunMarker="`n        run: |`n"
$PlanRunAt=$Workflow.IndexOf($PlanRunMarker,$PlanStepAt)
Assert-Policy ($PlanRunAt -ge 0) 'plan run block found in validation.yml'
$PlanBodyAt=$PlanRunAt+$PlanRunMarker.Length
$PlanLines=$Workflow.Substring($PlanBodyAt) -split "`n"
$PlanBody=@()
foreach ($PlanLine in $PlanLines) {
  if ($PlanLine -match '^          (.*)$') { $PlanBody+=$Matches[1] }
  elseif ($PlanLine -eq '') { $PlanBody+='' }
  else { break }
}
$PlanBlock=$PlanBody -join "`n"
Assert-Policy ($PlanBlock -match 'ParentIds\[1\]') 'plan derives the accepted base from the merge commit'
$PlanFixture=[IO.Path]::GetFullPath((Join-Path ([IO.Path]::GetTempPath()) ('hum-ci-plan-'+[Guid]::NewGuid().ToString('N'))))
$PlanRemote="$PlanFixture-remote.git"
if((Test-Path -LiteralPath $PlanFixture) -or (Test-Path -LiteralPath $PlanRemote)){throw 'ci_policy_test: fixture collision'}
[IO.Directory]::CreateDirectory($PlanFixture)|Out-Null
$PlanIdentity=@('-c','user.name=HumPolicyFixture','-c','user.email=fixture@example.invalid')
$OldPlanEnv=@{}
$PlanOutput=$null
$PlanSummary=$null
try {
  $null=Read-HumCiGit $PlanFixture @('init','-q','-b','main')
  [IO.Directory]::CreateDirectory((Join-Path $PlanFixture 'tools'))|Out-Null
  [IO.File]::Copy((Join-Path $PSScriptRoot 'check_ci_policy.ps1'),(Join-Path $PlanFixture 'tools/check_ci_policy.ps1'))
  # Decision 0025: the fixture change uses the tools/ hygiene-script pin
  # (check_text_hygiene.ps1 selects language rank), so production selects the
  # language profile and the plan step's health gate runs. The fixture
  # installs the isolated gh mock; the regression under test is that the
  # verified merge-parent base is used, not the stale event base.
  [IO.File]::WriteAllText((Join-Path $PlanFixture 'tools/check_text_hygiene.ps1'),"base`n")
  $null=Read-HumCiGit $PlanFixture @('add','--','tools/check_ci_policy.ps1','tools/check_text_hygiene.ps1')
  $PlanTreeA=(Read-HumCiGit $PlanFixture @('write-tree')).Trim()
  # A is the stale event base: the main tip the PR was opened against.
  $PlanStaleBase=(Read-HumCiGit $PlanFixture ($PlanIdentity+@('commit-tree',$PlanTreeA,'-m','stale-base'))).Trim()
  [IO.File]::WriteAllText((Join-Path $PlanFixture 'tools/check_text_hygiene.ps1'),"main tip`n")
  $null=Read-HumCiGit $PlanFixture @('add','--','tools/check_text_hygiene.ps1')
  $PlanTreeB=(Read-HumCiGit $PlanFixture @('write-tree')).Trim()
  # B is the current main tip: the merge commit's first parent.
  $PlanTip=(Read-HumCiGit $PlanFixture ($PlanIdentity+@('commit-tree',$PlanTreeB,'-p',$PlanStaleBase,'-m','main-tip'))).Trim()
  $null=Read-HumCiGit $PlanFixture @('update-ref','refs/heads/main',$PlanTip)
  $null=Read-HumCiGit $PlanFixture @('init','--bare','-q',$PlanRemote)
  $null=Read-HumCiGit $PlanFixture @('remote','add','origin',$PlanRemote)
  $null=Read-HumCiGit $PlanFixture @('push','-q','origin','main')
  # H is the PR head, branched from the stale base.
  $null=Read-HumCiGit $PlanFixture @('read-tree',$PlanTreeA)
  [IO.File]::WriteAllText((Join-Path $PlanFixture 'tools/check_text_hygiene.ps1'),"pr change`n")
  $null=Read-HumCiGit $PlanFixture @('add','--','tools/check_text_hygiene.ps1')
  $PlanTreeH=(Read-HumCiGit $PlanFixture @('write-tree')).Trim()
  $PlanHead=(Read-HumCiGit $PlanFixture ($PlanIdentity+@('commit-tree',$PlanTreeH,'-p',$PlanStaleBase,'-m','pr-head'))).Trim()
  # M is GitHub's test merge commit, built on the current main tip.
  $PlanMerge=(Read-HumCiGit $PlanFixture ($PlanIdentity+@('commit-tree',$PlanTreeH,'-p',$PlanTip,'-p',$PlanHead,'-m','integration'))).Trim()
  $null=Read-HumCiGit $PlanFixture @('checkout','-q','--detach',$PlanMerge)
  foreach ($Name in @('HUM_EVENT','HUM_BASE','HUM_BASE_REF','HUM_HEAD','HUM_INTEGRATION','HUM_FULL_REQUESTED','RUNNER_TEMP','GITHUB_OUTPUT','GITHUB_STEP_SUMMARY','GITHUB_REPOSITORY','GITHUB_RUN_ID','GITHUB_RUN_ATTEMPT')) {
    $OldPlanEnv[$Name]=[Environment]::GetEnvironmentVariable($Name,'Process')
  }
  [Environment]::SetEnvironmentVariable('HUM_EVENT','pull_request','Process')
  [Environment]::SetEnvironmentVariable('HUM_BASE',$PlanStaleBase,'Process')
  [Environment]::SetEnvironmentVariable('HUM_BASE_REF','main','Process')
  [Environment]::SetEnvironmentVariable('HUM_HEAD',$PlanHead,'Process')
  [Environment]::SetEnvironmentVariable('HUM_INTEGRATION',$PlanMerge,'Process')
  [Environment]::SetEnvironmentVariable('HUM_FULL_REQUESTED','false','Process')
  [Environment]::SetEnvironmentVariable('RUNNER_TEMP',[IO.Path]::GetTempPath(),'Process')
  $PlanOutput=Join-Path ([IO.Path]::GetTempPath()) ('hum-ci-plan-output-'+[Guid]::NewGuid().ToString('N')+'.txt')
  $PlanSummary=Join-Path ([IO.Path]::GetTempPath()) ('hum-ci-plan-summary-'+[Guid]::NewGuid().ToString('N')+'.md')
  [Environment]::SetEnvironmentVariable('GITHUB_OUTPUT',$PlanOutput,'Process')
  [Environment]::SetEnvironmentVariable('GITHUB_STEP_SUMMARY',$PlanSummary,'Process')
  [Environment]::SetEnvironmentVariable('GITHUB_REPOSITORY','owner/repo','Process')
  [Environment]::SetEnvironmentVariable('GITHUB_RUN_ID','0','Process')
  [Environment]::SetEnvironmentVariable('GITHUB_RUN_ATTEMPT','1','Process')
  Push-Location $PlanFixture
  try {
    $PlanError=$null
    $PlanGhState = Install-HumCiTestGhMock
    try { & ([scriptblock]::Create($PlanBlock)) } catch { $PlanError=$_.Exception.Message }
    Remove-HumCiTestGhMock $PlanGhState
    Assert-Policy ($null -eq $PlanError) "plan block passes with a stale event base (error: $PlanError)"
    $PlanOutLines=@(Get-Content -LiteralPath $PlanOutput)
    Assert-Policy ($PlanOutLines -contains "base=$PlanTip") 'plan reports the verified base, not the stale event base'
    Assert-Policy ($PlanOutLines -contains 'profile=language') 'plan selects language for the owned-prefix fixture change'
    # Decision 0025 amendment (2026-09-23, boolean transport): the plan step
    # publishes boundary_required computed from the ACCEPTED BASE policy's
    # trigger function, never the path inventory. The fixture change
    # (tools/check_text_hygiene.ps1) is not a boundary consumer, so the
    # boolean must be false.
    Assert-Policy ($PlanOutLines -contains 'boundary_required=false') 'plan publishes boundary_required=false for non-consumer change'
  } finally { Pop-Location }
} finally {
  foreach ($Entry in $OldPlanEnv.GetEnumerator()) { [Environment]::SetEnvironmentVariable($Entry.Key,$Entry.Value,'Process') }
  if (Test-Path -LiteralPath $PlanFixture) { Remove-Item -LiteralPath $PlanFixture -Recurse -Force }
  if (Test-Path -LiteralPath $PlanRemote) { Remove-Item -LiteralPath $PlanRemote -Recurse -Force }
  if ($PlanOutput -and (Test-Path -LiteralPath $PlanOutput)) { Remove-Item -LiteralPath $PlanOutput -Force }
  if ($PlanSummary -and (Test-Path -LiteralPath $PlanSummary)) { Remove-Item -LiteralPath $PlanSummary -Force }
}
# StrictMode regression contract. StrictMode is deliberately NOT enabled
# globally: these scripts depend on PowerShell's lenient semantics in
# load-bearing ways (see the leniency inventory below), and flipping the
# switch globally would churn hundreds of unrelated lines for no safety gain.
# Instead, the security-critical contract assertions run inside a confined
# `& { Set-StrictMode -Version Latest; ... }` scope, which proves they never
# read an unset variable. That is exactly the failure shape of the 2026-09-23
# stale-rename incident: renaming $FastStart to $HygieneBoundary left stale
# references that silently evaluated to $null and surfaced as a confusing
# ".Replace($null,'') cannot convert newChar to System.Char" error. Under
# confined StrictMode the same staleness throws
# "The variable '$HygieneBoundary' cannot be retrieved because it has not
# been set." at the read site. The dispatcher contract, Unit B transport
# contract, and Unit C isolation contract run under confined StrictMode in
# check_all.ps1's Invoke-Wo25StrictModeContract (hygiene group, every
# profile); this file covers the classifier and the stale-rename mutation.
#
# Lenient-dependency inventory (why StrictMode stays confined). Do not add new
# instances of these patterns inside contract assertions; the confined scopes
# are the tripwire.
# - Unset-variable reads are load-bearing in check_all.ps1: the WO25
#   stale-control matrix builds needle variables ($HygieneBoundary and
#   friends) and reads them across 41 in-memory corruption cases; optional
#   env reads ($env:HUM_CANONICAL_SEAL_EVIDENCE_TIER, $env:GITHUB_RUN_ATTEMPT)
#   return $null when unset and the code branches on that.
# - $Matches is read after -match in check_all.ps1 (14 sites),
#   run_fast_evidence.ps1 (4), check_ci_policy.ps1 (3), test_ci_policy.ps1
#   (4). The safe idiom — read $Matches immediately after the matching
#   operation in the same scope — is used everywhere; separating the read
#   from the match would silently pick up a stale $Matches.
# - $null is always on the left of -eq/-ne comparisons (75 sites in
#   check_all.ps1, 19 in run_fast_evidence.ps1); the reversed form would apply
#   lenient array filtering instead of a null test.
# - Native-command probes rely on the $LASTEXITCODE reset protocol
#   ($global:LASTEXITCODE = 0 after capturing the code of interest); see the
#   regression above and the workspace AGENTS.md entry.
$StrictSource=[IO.File]::ReadAllText((Join-Path $PSScriptRoot 'check_all.ps1'))
$StrictFixtures=@(
  @(@('docs/bakeoff/EFFECT_POLYMORPHISM_CORPUS.md'),'language'),
  @(@('docs/DIAGNOSTICS.md'),'compiler'),
  @(@('src/parser.rs'),'compiler'),
  @(@('tools/check_all.ps1'),'full'),
  @(@('workorders/active/WO27.md'),'language')
)
$StrictBaseline=@($StrictFixtures | ForEach-Object { Get-HumCiProfile $_[0] })
$StrictError=$null
$StrictProfiles=& {
  Set-StrictMode -Version Latest
  try {
    @($StrictFixtures | ForEach-Object { Get-HumCiProfile $_[0] })
  } catch { $script:StrictError=$_ }
}
Assert-Policy ($null -eq $StrictError) "classifier runs under confined StrictMode (error: $($StrictError.Exception.Message))"
Assert-Policy ((@($StrictProfiles | ForEach-Object { "$_" }) -join '|') -ceq ((@($StrictBaseline | ForEach-Object { "$_" }) -join '|'))) 'classifier routes identically under confined StrictMode'
# Stale-rename regression: rename the $HygieneBoundary initialization in a copy
# of check_all.ps1, define the MUTATED contract function, and execute it under
# confined StrictMode. The stale $HygieneBoundary read must throw the
# unset-variable error instead of silently evaluating to $null. This is the
# 2026-09-23 incident shape ($FastStart renamed, stale references left
# behind); executing the mutated definition is what makes the test honest —
# passing mutated text as -Source would only analyze it as data and could
# never catch a stale read.
$StaleInitCount=([regex]::Matches($StrictSource,'\$HygieneBoundary =')).Count
Assert-Policy ($StaleInitCount -eq 1) 'stale-rename mutation target is unique'
$StaleSource=$StrictSource -creplace '\$HygieneBoundary =','$HygieneBoundaryRenamed ='
$StaleFailure=$null
& {
  Set-StrictMode -Version Latest
  try {
    $StaleTokens=$null; $StaleErrors=$null
    $StaleAst=[Management.Automation.Language.Parser]::ParseInput($StaleSource,[ref]$StaleTokens,[ref]$StaleErrors)
    $StaleDef=@($StaleAst.FindAll({ param($Node) $Node -is [Management.Automation.Language.FunctionDefinitionAst] -and $Node.Name -ceq 'Assert-Wo25EvidenceTierDispatcherContract' },$true))
    if ($StaleDef.Count -ne 1) { throw 'stale-rename mutation lost the contract function' }
    Invoke-Expression $StaleDef[0].Extent.Text
    Assert-Wo25EvidenceTierDispatcherContract -Source $StaleSource -SkipStaleControl
  } catch { $script:StaleFailure=$_ }
}
Assert-Policy (($null -ne $StaleFailure) -and ($StaleFailure.Exception.Message -match '\$HygieneBoundary') -and ($StaleFailure.Exception.Message -match 'has not been set')) 'stale variable rename fails closed with unset-variable error under StrictMode'
Write-Output "CI policy focused controls passed: $Count assertions; no Full execution credit."
