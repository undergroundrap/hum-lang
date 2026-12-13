# Local feedback only. Every invocation builds and checks the current checkout.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$utf8 = [Text.UTF8Encoding]::new($false, $true)
$rows = [ordered]@{}
$order = 'Build', 'H0646', 'Integer', 'AQ', 'F4'
$clock = [Diagnostics.Stopwatch]::StartNew()
$unavailable = $false

function Invoke-Child([string] $Program, [string[]] $Arguments, [string] $Directory) {
  $process = [Diagnostics.Process]::new()
  $start = $process.StartInfo
  $start.FileName = $Program
  $start.WorkingDirectory = $Directory
  $start.UseShellExecute = $false
  $start.Environment['CARGO_TERM_COLOR'] = 'never'
  $start.RedirectStandardOutput = $true
  $start.RedirectStandardError = $true
  foreach ($arg in $Arguments) { $start.ArgumentList.Add($arg) }

  # Drain both pipes concurrently. Strict UTF-8 decoding preserves BOMs, CRs
  # and final newlines, unlike the PowerShell native text pipeline.
  $outBytes = [IO.MemoryStream]::new()
  $errBytes = [IO.MemoryStream]::new()
  try {
    if (!$process.Start()) { throw "Cannot start $Program" }
    $stdout = $process.StandardOutput.BaseStream.CopyToAsync($outBytes)
    $stderr = $process.StandardError.BaseStream.CopyToAsync($errBytes)
    if (!$process.WaitForExit(300000)) {
      $process.Kill($true)
      throw "$Program timed out after 300 seconds"
    }
    if (![Threading.Tasks.Task]::WaitAll(@($stdout, $stderr), 10000)) {
      throw "Incomplete output from $Program"
    }
    return [pscustomobject]@{
      Exit = $process.ExitCode
      Out = $utf8.GetString($outBytes.ToArray())
      Err = $utf8.GetString($errBytes.ToArray())
    }
  } finally {
    $outBytes.Dispose()
    $errBytes.Dispose()
    $process.Dispose()
  }
}

function Result([string] $State, [string] $Reason) {
  [pscustomobject]@{ State = $State; Reason = $Reason }
}

function Invoke-Row([string] $Name, [scriptblock] $Check) {
  if ($rows.Contains($Name)) { throw "Duplicate row $Name" }
  $started = $clock.Elapsed
  try { $result = & $Check }
  catch { $result = Result 'UNAVAILABLE' $_.Exception.Message }
  $rows.Add($Name, $result.State)
  $elapsed = ($clock.Elapsed - $started).TotalSeconds.ToString('F3', [cultureinfo]::InvariantCulture)
  [Console]::WriteLine("[$elapsed s] $Name | $($result.State) | $($result.Reason)")
  [Console]::Out.Flush()
}

function Get-HumArtifact([string] $Json) {
  if (!$Json.EndsWith("`n")) { throw 'Missing or truncated Cargo JSON' }
  $options = [Text.Json.JsonDocumentOptions]::new()
  $options.AllowDuplicateProperties = $false
  $finished = $false
  $executable = $null
  foreach ($line in $Json.Substring(0, $Json.Length - 1).Split("`n")) {
    if ($finished) { throw 'Unexpected output after build-finished' }
    $document = [Text.Json.JsonDocument]::Parse([string]$line, $options)
    try {
      $event = $document.RootElement
      switch -CaseSensitive ($event.GetProperty('reason').GetString()) {
        'build-finished' {
          if (!$event.GetProperty('success').GetBoolean()) { throw 'Cargo reported an unsuccessful build' }
          $finished = $true
        }
        'compiler-artifact' {
          $file = $event.GetProperty('executable').GetString()
          if ($null -eq $file) { continue }
          $target = $event.GetProperty('target')
          $package = $event.GetProperty('package_id').GetString()
          # Cargo shortens the fragment when the directory is named hum-lang.
          $lock = [IO.File]::ReadAllText((Join-Path $root 'Cargo.lock'))
          $versions = [regex]::Matches($lock, '(?m)^name = "hum-lang"\r?\nversion = "([^"]+)"\r?$')
          if ($versions.Count -ne 1) { throw 'Expected one locked hum-lang version' }
          $version = $versions[0].Groups[1].Value
          $uri = [uri]$package.Substring(5)
          if (!$package.StartsWith('path+file:', [StringComparison]::Ordinal) -or
              !$uri.LocalPath.Equals($root) -or $uri.Query -or
              !($uri.Fragment.Equals("#hum-lang@$version") -or
                ([IO.Path]::GetFileName($root).Equals('hum-lang') -and $uri.Fragment.Equals("#$version")))) {
            throw "Expected hum-lang@$version at $root, got $package"
          }
          $kind = $target.GetProperty('kind')
          if ($executable -or !$target.GetProperty('name').GetString().Equals('hum') -or
              $kind.GetArrayLength() -ne 1 -or !$kind[0].GetString().Equals('bin') -or
              !$event.GetProperty('manifest_path').GetString().Equals((Join-Path $root 'Cargo.toml')) -or
              !$target.GetProperty('src_path').GetString().Equals((Join-Path $root 'src/main.rs'))) {
            throw 'Expected one hum binary from the root manifest and src/main.rs'
          }
          $outputs = $event.GetProperty('filenames').EnumerateArray()
          if (!($outputs | Where-Object { $file.Equals($_.GetString()) })) {
            throw "Cargo did not list $file among the artifact outputs"
          }
          $executable = $file
        }
        'compiler-message' {
          if ($event.GetProperty('message').GetProperty('level').GetString() -ceq 'error') {
            throw 'Compiler reported an error despite a successful Cargo exit'
          }
        }
        'build-script-executed' {}
        default { throw 'Unexpected Cargo message' }
      }
    } finally {
      $document.Dispose()
    }
  }
  if (!$finished -or !$executable) { throw 'Missing terminal build-finished or hum artifact' }
  $name = if ($IsWindows) { 'hum.exe' } else { 'hum' }
  $expected = Join-Path $root "target/local-feedback/debug/$name"
  # Cargo can retain the forward slash in --target-dir on Windows.
  if (![IO.Path]::IsPathFullyQualified($executable) -or
      !$expected.Equals([IO.Path]::GetFullPath($executable))) {
    throw "Expected $expected, got $executable"
  }
  $item = Get-Item -LiteralPath $expected -Force
  if ($item -isnot [IO.FileInfo] -or !$item.Length) { throw "Invalid executable $executable" }
  foreach ($path in 'target', 'target/local-feedback', 'target/local-feedback/debug', "target/local-feedback/debug/$name") {
    if ([IO.File]::GetAttributes((Join-Path $root $path)) -band [IO.FileAttributes]::ReparsePoint) {
      throw "Expected an ordinary local build path at $path"
    }
  }
  return $item.FullName
}

function Invoke-Build {
  $cargo = (Get-Command cargo -CommandType Application -ErrorAction Stop)[0].Source
  $build = Invoke-Child $cargo @('build', '--offline', '--locked', '--bin', 'hum',
    '--target-dir', 'target/local-feedback', '--message-format=json-render-diagnostics') $root
  if ($build.Exit -ne 0) {
    # Cargo also exits 101 for missing dependencies. Look for an actual
    # rendered Rust diagnostic with a source location before calling it a failure.
    $state = 'UNAVAILABLE'
    if ($build.Err -cmatch '(?m)^error(?:\[E\d+\])?: .+' -and
        $build.Err -cmatch '(?m)^\s*--> .+\.rs:\d+:\d+') { $state = 'FAIL' }
    return Result $state "cargo build exited $($build.Exit), expected 0. $($build.Err)"
  }
  $script:hum = Get-HumArtifact $build.Out
  Result 'PASS' "Cargo confirmed $hum"
}

function Write-Fixture([string] $File, [byte[]] $Bytes, [string] $Digest) {
  $actual = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant()
  if ($actual -cne $Digest) { throw "Expected SHA-256 $Digest for $File, got $actual" }
  [IO.File]::WriteAllBytes((Join-Path $fixtureDir $File), $Bytes)
}

function Compare-Probe([string] $File, [int] $Exit, [string] $Out, [string] $Err, [string] $Expected) {
  $run = Invoke-Child $hum @('check', $File) $fixtureDir
  if ($run.Exit -eq $Exit -and $run.Out.Equals($Out) -and $run.Err.Equals($Err)) {
    return Result 'PASS' "$File — $Expected"
  }
  $observed = ConvertTo-Json -InputObject $run -Compress
  $wanted = ConvertTo-Json -InputObject @{ Exit = $Exit; Out = $Out; Err = $Err } -Compress
  $reason = "$File expected $Expected $wanted, got $observed"
  $summary = [regex]::Match(($run.Out + $run.Err), '(?m)^checked \d+ file\(s\): (\d+) error\(s\), \d+ warning\(s\)\r?$')
  if ($run.Exit -notin 0, 1 -or !$summary.Success -or
      ($summary.Groups[1].Value -ne '0' -and !$run.Err) -or
      ($run.Out -and !$run.Out.EndsWith("`n")) -or ($run.Err -and !$run.Err.EndsWith("`n"))) {
    return Result 'UNAVAILABLE' $reason
  }
  Result 'FAIL' $reason
}

function Invoke-Audit([string] $Switch, [string] $Success, [string] $Rejection) {
  $shell = (Get-Command pwsh -CommandType Application -ErrorAction Stop)[0].Source
  $audit = Invoke-Child $shell @('-NoProfile', '-File', './tools/check_all.ps1', $Switch) $root
  if ($audit.Exit -eq 0 -and !$audit.Err -and $audit.Out.Equals($Success + [Environment]::NewLine)) {
    return Result 'PASS' $Success
  }
  if ($audit.Exit -eq 1 -and !$audit.Out -and $audit.Err -cmatch $Rejection -and
      $audit.Err -cmatch '\A[^\r\n]+\r?\n\z') {
    [Console]::Error.Write($audit.Err)
    return Result 'FAIL' $audit.Err.TrimEnd("`r", "`n")
  }
  if ($audit.Exit -eq 2 -and $audit.Err) { [Console]::Error.Write($audit.Err) }
  $observed = ConvertTo-Json -InputObject $audit -Compress
  Result 'UNAVAILABLE' "Expected exit 0, '$Success' and empty stderr, got $observed"
}

if ($args.Count -or $env:HUM_EVIDENCE_RECEIPT) {
  $unavailable = $true
  [Console]::Error.WriteLine('Admission UNAVAILABLE - use no arguments and unset HUM_EVIDENCE_RECEIPT.')
  foreach ($name in $order) { Invoke-Row $name { Result 'NOT RUN' 'Admission unavailable' } }
} else {
  Invoke-Row Build { Invoke-Build }
  $fixtureDir = $null
  $missing = 'Build ' + $rows.Build
  try {
    if ($rows.Build -eq 'PASS') {
      try {
        $relative = [IO.Path]::GetRelativePath($root, [IO.Path]::GetTempPath())
        if (![IO.Path]::IsPathRooted($relative) -and $relative -cnotmatch '^\.\.([\\/]|$)') {
          throw 'Use a temporary directory outside the checkout'
        }
        $fixtureDir = [IO.Directory]::CreateTempSubdirectory('hum-feedback-').FullName
      } catch {
        $unavailable = $true
        $missing = "Fixture directory UNAVAILABLE - $($_.Exception.Message)"
      }
    }
    Invoke-Row H0646 {
      if (!$fixtureDir) { return Result 'NOT RUN' $missing }
      $literal = @(
        'task render_issue() -> Text {'
        '  does:'
        '    let prefix: Text = "error="'
        '    let field: Text = "hostname"'
        '    return prefix + field'
        '}'
        ''
      ) -join "`n"
      Write-Fixture 'original.hum' $utf8.GetBytes($literal) 'feb2c2bd06cc0c8224f2b0ea99fe3d40ce4bc91dc9a7afb1c7038a1733bee6bf'
      $diagnostic = 'original.hum:5:12: error[H0646]: Integer `+` requires integer operands. Both operands have type `Text`.'
      $help = '  help: Supply integer operands to `+`.'
      Compare-Probe 'original.hum' 1 "checked 1 file(s): 1 error(s), 0 warning(s)`n" "$diagnostic`n$help`n" 'one H0646 at 5:12 with integer help'
    }
    Invoke-Row Integer {
      if (!$fixtureDir) { return Result 'NOT RUN' $missing }
      $add = [IO.File]::ReadAllBytes((Join-Path $root 'examples/core/add.hum'))
      Write-Fixture 'add.hum' $add 'b5a230e6e1e754de90c745f123495c2d4739c6391865888a853c3f85ff143937'
      Compare-Probe 'add.hum' 0 "checked 1 file(s): 0 error(s), 0 warning(s)`n" '' 'clean integer addition'
    }
  } finally {
    if ($fixtureDir) {
      try {
        foreach ($file in 'original.hum', 'add.hum') { [IO.File]::Delete((Join-Path $fixtureDir $file)) }
        [IO.Directory]::Delete($fixtureDir)
      } catch {
        $unavailable = $true
        [Console]::Error.WriteLine("Fixture cleanup UNAVAILABLE - $($_.Exception.Message)")
      }
    }
  }
  Invoke-Row AQ {
    Invoke-Audit '-SessionAqMainSourceOnly' 'Session AQ main source audit passed (source-only)' '^Session (AP top-level |AQ main |AQ source extraction )'
  }
  Invoke-Row F4 {
    Invoke-Audit '-F4CoreSourceOnly' 'F4 Core source audit passed (source-only)' '^Replacement F4 '
  }
}

$summary = foreach ($name in $order) { "$name=$($rows[$name])" }
[Console]::WriteLine("Summary | $($summary -join ', ') | Advisory only. No CI, Full or merge credit.")
if ($unavailable -or $rows.Values -contains 'UNAVAILABLE') { exit 2 }
if ($rows.Values -contains 'FAIL') { exit 1 }
if ($rows.Count -ne $order.Count -or @($rows.Values -cne 'PASS').Count) { exit 2 }
exit 0
