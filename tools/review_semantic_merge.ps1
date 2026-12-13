#requires -Version 7.5
# Local advisory for approved offline fixture packets only. No validation credit.
param(
    [string] $Manifest, [string] $ManifestSha256, [string] $Repository,
    [string] $ScratchRoot, [string] $Git, [string] $Hum, [string] $HumSha256
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$clock = [Diagnostics.Stopwatch]::StartNew()
$utf8 = [Text.UTF8Encoding]::new($false,$true)
$stages = 'base','left','right','merge'
$checks = 'graph','resolve','check','type-env','type-check','core-preview','core-lower','core-verify',
    'full-type-check','effect-check','ownership-check','resource-check','profile-check','ir-readiness','test-skeletons'

function Assert-Review($Condition, [string] $Reason) {
    if (!$Condition) { throw $Reason }
}
function Assert-Time {
    Assert-Review ($clock.ElapsedMilliseconds -lt 900000) '900 second review deadline'
}
function Get-Digest([byte[]] $Bytes) {
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant()
}
function Get-FileDigest([string] $Path) {
    $stream = [IO.File]::OpenRead($Path)
    try { [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($stream)).ToLowerInvariant() }
    finally { $stream.Dispose() }
}
function ConvertTo-Record($Value) {
    ConvertTo-Json -InputObject $Value -Depth 64 -Compress -WarningAction Stop
}
function Read-Record([string] $Text) {
    ConvertFrom-Json -InputObject $Text -Depth 64 -AsHashtable -DateKind String -NoEnumerate
}
function Write-Record($Path,$Value) {
    [IO.File]::WriteAllText($Path,(ConvertTo-Record $Value),$utf8)
}
function Get-Single($Values,$What) {
    if (@($Values).Count -ne 1 -or $null -eq $Values) { throw "Missing or ambiguous $What" }
    $Values[0]
}

# Inspect the uncollapsed JSON tokens first. JsonDocument rejects comments,
# trailing commas and invalid UTF-8. No duplicate or escaped field spellings.
function Test-Token([Text.Json.JsonElement] $Element, [int] $Depth) {
    Assert-Review ($Depth -le 6) 'Manifest nesting'
    switch ($Element.ValueKind.ToString()) {
        Object {
            $seen = @{}
            foreach ($entry in $Element.EnumerateObject()) {
                Assert-Review (!$seen.ContainsKey($entry.Name)) 'Duplicate field'
                $seen.Add($entry.Name,$true)
                Test-Token $entry.Value ($Depth+1)
            }
        }
        Array { foreach ($child in $Element.EnumerateArray()) { Test-Token $child ($Depth+1) } }
        Number {
            Assert-Review ($Element.GetRawText() -cmatch '\A(?:0|-?[1-9][0-9]{0,15})\z' -and
                [Math]::Abs($Element.GetInt64()) -le 9007199254740991) 'Expected safe integer'
        }
        String {
            Assert-Review ($Element.GetString() -cnotmatch '[\x00-\x1f\x7f-\x9f]') 'Control character'
        }
        Null { throw 'Null manifest value' }
    }
}
function Assert-Fields($Object,[string[]] $Names) {
    Assert-Review ($Object -is [Collections.IDictionary] -and @($Object.GetEnumerator()).Count -eq $Names.Count) 'Unexpected manifest shape'
    foreach ($name in $Names) { Assert-Review ([array]::IndexOf([string[]]$Object.get_Keys(),$name) -ge 0) "Missing $name" }
}
function Assert-LogicalPath($Name) {
    Assert-Review ($Name -is [string] -and $Name.Length -le 156 -and
        $Name -cmatch '\A(?:[A-Za-z_][A-Za-z0-9_-]*/)*[A-Za-z_][A-Za-z0-9_-]*\.hum\z' -and
        $Name -notmatch '(?:^|/)(con|prn|aux|nul|com[0-9]|lpt[0-9])(?:/|\.)') 'Unsafe Hum path'
}
function Read-Probes([byte[]] $Raw) {
    Assert-Review ($ManifestSha256 -cmatch '\A[0-9a-f]{64}\z') 'Manifest pin'
    Assert-Review ($Raw.Length -gt 0 -and $Raw.Length -le 131072 -and (Get-Digest $Raw) -ceq $ManifestSha256) 'Manifest size or hash'
    $text = $utf8.GetString($Raw)
    $doc = [Text.Json.JsonDocument]::Parse($text)
    try { Test-Token $doc.RootElement 0 } finally { $doc.Dispose() }
    $unescaped = $text.Replace('\\','')
    Assert-Review (!$unescaped.Contains('\u') -and !$unescaped.Contains('\/')) 'Noncanonical escape'
    $m = Read-Record $text
    Assert-Fields $m ('schema','buildSha256','base','left','right','mergeTree','probes')
    Assert-Review ($m.schema -is [string] -and $m.schema.Equals('hum.review/1') -and
        $m.buildSha256 -is [string] -and $m.buildSha256.Equals($HumSha256) -and
        $HumSha256 -cmatch '\A[0-9a-f]{64}\z') 'Schema or Hum build pin'
    foreach ($key in 'base','left','right') { Assert-Fields $m[$key] ('commit','tree') }
    foreach ($oid in $m.base.commit,$m.base.tree,$m.left.commit,$m.left.tree,$m.right.commit,$m.right.tree,$m.mergeTree) {
        Assert-Review ($oid -is [string] -and $oid -cmatch '\A[0-9a-f]{40}\z') 'Expected full Git ID'
    }
    Assert-Review ($m.probes -is [array] -and $m.probes.Count -in 1..128) 'Probe count'
    $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $calls = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $prefixes = @{}
    $files = [ordered]@{}
    foreach ($p in $m.probes) {
        Assert-Fields $p ('name','file','task','args')
        Assert-LogicalPath $p.file
        $prefix = ''
        foreach ($part in $p.file.Split('/')) {
            $prefix += '/' + $part
            Assert-Review (!$prefixes.Contains($prefix) -or $prefixes[$prefix].Equals($prefix)) 'Path alias'
            $prefixes[$prefix] = $prefix
        }
        $files[$p.file] = $p.file
        Assert-Review ($p.name -is [string] -and $p.name -cmatch '\A[A-Za-z0-9][A-Za-z0-9_ -]{0,63}\z' -and
            $names.Add($p.name) -and $p.task -is [string] -and $p.task -cmatch '\A[A-Za-z_][A-Za-z0-9_]{0,95}\z') 'Probe name or task'
        Assert-Review ($p.args -is [array] -and $p.args.Count -le 24) 'Argument count'
        $argv = @('run',$p.file,'--entry',$p.task)
        if ($p.args.Count) { $argv += '--args' }
        $ordered = @(foreach ($a in $p.args) {
            Assert-Fields $a ('type','value')
            $v = $a.value
            Assert-Review ($a.type -is [string] -and $a.type -cmatch '\A(Bool|Int|UInt|Text)\z') 'Invalid type'
            switch -CaseSensitive ($a.type) {
                Bool { Assert-Review ($v -is [bool]) 'Expected Bool'; $argv += $v.ToString().ToLowerInvariant() }
                Text {
                    Assert-Review ($v -is [string] -and $v.Length -le 512 -and !$v.StartsWith('-')) 'Invalid Text'
                    $argv += $v
                }
                { $_ -cin 'UInt','Int' } {
                    Assert-Review ($v -is [long] -and ($a.type -ceq 'Int' -or $v -ge 0)) 'Invalid integer argument'
                    $argv += $v.ToString([Globalization.CultureInfo]::InvariantCulture)
                }
                default { throw 'Unsupported argument type' }
            }
            [ordered]@{type=$a.type;value=$v}
        })
        Assert-Review ($calls.Add((ConvertTo-Record $argv))) 'Duplicate invocation'
        $spec = [ordered]@{name=$p.name;file=$p.file;task=$p.task;args=$ordered}
        # JSON escapes U+2028/2029 in PowerShell but the sealed digest uses
        # literal Unicode. Controls were refused, so only quote and slash escape.
        $typed = @(foreach ($pair in $spec.args) {
            $token = if ($pair.type -ceq 'Text') {
                '"' + $pair.value.Replace('\',('\' * 2)).Replace('"','\"') + '"'
            } else { ConvertTo-Record $pair.value }
            '{"type":"' + $pair.type + '","value":' + $token + '}'
        })
        $canonical = '{"name":"' + $p.name + '","file":"' + $p.file + '","task":"' +
            $p.task + '","args":[' + ($typed -join ',') + ']}'
        $p.id = Get-Digest $utf8.GetBytes($canonical)
        $p.argv = $argv
    }
    $m.files = @($files.Values)
    $m
}

# Windows-only process boundary. CreateProcess receives exactly three handles
# and enters the kill-on-close job at creation, before any child code runs.
# Both pumps run outside the PowerShell runspace. The caller polls so that
# stopping the pipeline also enters the finally block.
function Initialize-Capture {
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.IO.Pipes;
using System.Text;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.ComponentModel;
using System.Threading;
using System.Threading.Tasks;

public sealed class ReviewChild : IDisposable {
    const string K = "kernel32.dll";
    [StructLayout(LayoutKind.Sequential)]
    struct Startup {
        public int size;
        public IntPtr reserved, desktop, title;
        public int x,y,w,h,cols,rows,fill,flags;
        public short show, count;
        public IntPtr data, stdin, stdout, stderr, attributes;
    }
    [StructLayout(LayoutKind.Sequential)]
    struct Info { public IntPtr proc, thread; public int pid, tid; }
    [DllImport(K,SetLastError=true)] static extern IntPtr CreateJobObjectW(IntPtr a,IntPtr name);
    [DllImport(K,SetLastError=true)] static extern bool SetInformationJobObject(IntPtr j,int key,byte[] b,int size);
    [DllImport(K,SetLastError=true)] static extern bool QueryInformationJobObject(IntPtr j,int key,[Out] byte[] b,int n,IntPtr size);
    [DllImport(K,SetLastError=true)] static extern bool InitializeProcThreadAttributeList(IntPtr p,int n,int flags,ref IntPtr size);
    [DllImport(K,SetLastError=true)] static extern bool UpdateProcThreadAttribute(IntPtr p,int f,IntPtr k,IntPtr v,IntPtr n,IntPtr old,IntPtr size);
    [DllImport(K)] static extern void DeleteProcThreadAttributeList(IntPtr p);
    [DllImport(K,SetLastError=true,CharSet=CharSet.Unicode)]
    static extern bool CreateProcessW(string exe,StringBuilder line,IntPtr a,IntPtr b,bool inherit,int flags,
        string env,string cwd,ref Startup s,out Info i);
    [DllImport(K,SetLastError=true)] static extern bool TerminateJobObject(IntPtr j,uint exit);
    [DllImport(K,SetLastError=true)] static extern bool GetExitCodeProcess(IntPtr p,out int code);
    [DllImport(K)] static extern uint WaitForSingleObject(IntPtr p,uint ms);
    [DllImport(K)] static extern bool CloseHandle(IntPtr h);

    static void Check(bool ok) { if (!ok) throw new Win32Exception(Marshal.GetLastWin32Error()); }
    // Windows native argv quoting, including empty arguments and trailing slashes.
    static void Append(StringBuilder b,string arg) {
        if (arg.IndexOf('\0')>=0) throw new ArgumentException("NUL in argument");
        b.Append('"');
        int n=0;
        foreach(char c in arg) {
            if (c=='\\') { n++; continue; }
            b.Append('\\', c=='"' ? 2*n+1 : n).Append(c);
            n=0;
        }
        b.Append('\\',2*n).Append('"');
    }
    readonly Stopwatch time=Stopwatch.StartNew();
    readonly AnonymousPipeServerStream stdout=new AnonymousPipeServerStream(PipeDirection.In,HandleInheritability.Inheritable);
    readonly AnonymousPipeServerStream stderr=new AnonymousPipeServerStream(PipeDirection.In,HandleInheritability.Inheritable);
    readonly MemoryStream output=new MemoryStream(), error=new MemoryStream();
    Task readOut, readErr;
    IntPtr job, proc;
    long remaining;
    int perStream;
    public int Id {get;private set;}
    public byte[] Output => output.ToArray();
    public byte[] Error => error.ToArray();
    public int Exit {get { Check(GetExitCodeProcess(proc,out int n)); return n; }}
    void Pump(Stream from,MemoryStream to) {
        byte[] buffer=new byte[16384];
        int n;
        while((n=from.Read(buffer,0,buffer.Length))!=0) {
            if (to.Length+n>perStream) throw new IOException("Stream limit");
            if (Interlocked.Add(ref remaining,-n)<0) throw new IOException("Aggregate capture limit");
            to.Write(buffer,0,n);
        }
    }
    public void Start(string exe,string[] args,string cwd,string[] env,long budget,int streamLimit) {
        remaining=budget; perStream=streamLimit;
        var line=new StringBuilder();
        Append(line,exe);
        foreach(string a in args) { line.Append(' '); Append(line,a); }
        Array.Sort(env,StringComparer.OrdinalIgnoreCase);
        job=CreateJobObjectW(IntPtr.Zero,IntPtr.Zero);
        Check(job!=IntPtr.Zero);
        // x64 JOBOBJECT_EXTENDED_LIMIT_INFORMATION, BasicLimitInformation.LimitFlags
        byte[] limits=new byte[144];
        BitConverter.GetBytes(0x2000).CopyTo(limits,16);
        Check(SetInformationJobObject(job,9,limits,limits.Length));
        using var input=new AnonymousPipeServerStream(PipeDirection.Out,HandleInheritability.Inheritable);
        var s=new Startup { size=Marshal.SizeOf<Startup>(),flags=0x100,
            stdin=input.ClientSafePipeHandle.DangerousGetHandle(),
            stdout=stdout.ClientSafePipeHandle.DangerousGetHandle(),
            stderr=stderr.ClientSafePipeHandle.DangerousGetHandle() };
        IntPtr size=IntPtr.Zero;
        InitializeProcThreadAttributeList(IntPtr.Zero,2,0,ref size);
        s.attributes=Marshal.AllocHGlobal(size);
        IntPtr values=Marshal.AllocHGlobal(32);
        bool initialized=false;
        try {
            Check(InitializeProcThreadAttributeList(s.attributes,2,0,ref size));
            initialized=true;
            Marshal.WriteIntPtr(values,0,s.stdin); Marshal.WriteIntPtr(values,8,s.stdout);
            Marshal.WriteIntPtr(values,16,s.stderr); Marshal.WriteIntPtr(values,24,job);
            Check(UpdateProcThreadAttribute(s.attributes,0,(IntPtr)0x20002,values,(IntPtr)24,IntPtr.Zero,IntPtr.Zero));
            Check(UpdateProcThreadAttribute(s.attributes,0,(IntPtr)0x2000D,values+24,(IntPtr)8,IntPtr.Zero,IntPtr.Zero));
            // CREATE_NO_WINDOW | EXTENDED_STARTUPINFO_PRESENT | CREATE_UNICODE_ENVIRONMENT
            Check(CreateProcessW(exe,line,IntPtr.Zero,IntPtr.Zero,true,0x08080400,
                String.Join("\0",env)+"\0\0",cwd,ref s,out Info i));
            proc=i.proc; Id=i.pid; CloseHandle(i.thread);
        } finally {
            if(initialized) DeleteProcThreadAttributeList(s.attributes);
            Marshal.FreeHGlobal(s.attributes); Marshal.FreeHGlobal(values);
        }
        input.Dispose();
        stdout.DisposeLocalCopyOfClientHandle(); stderr.DisposeLocalCopyOfClientHandle();
        readOut=Task.Run(()=>Pump(stdout,output));
        readErr=Task.Run(()=>Pump(stderr,error));
    }
    bool Empty() {
        var accounting=new byte[48];
        Check(QueryInformationJobObject(job,1,accounting,48,IntPtr.Zero));
        return BitConverter.ToInt32(accounting,40)==0;
    }
    public bool Done(long timeout) {
        if(time.ElapsedMilliseconds>=timeout) throw new TimeoutException("Child deadline");
        if(readOut.IsFaulted) readOut.GetAwaiter().GetResult();
        if(readErr.IsFaulted) readErr.GetAwaiter().GetResult();
        return WaitForSingleObject(proc,5)==0 && readOut.IsCompletedSuccessfully &&
               readErr.IsCompletedSuccessfully && Empty() && time.ElapsedMilliseconds<timeout;
    }
    public bool Quiescent {get;private set;}
    public void Dispose() {
        var cleanup=Stopwatch.StartNew();
        try {
            if (proc!=IntPtr.Zero) {
                if(!Empty()) Check(TerminateJobObject(job,2));
                while(!Empty() || (readOut!=null&&!readOut.IsCompleted) || (readErr!=null&&!readErr.IsCompleted)) {
                    if(cleanup.ElapsedMilliseconds>=9900) throw new IOException("Uncertain child cleanup");
                    Thread.Sleep(5);
                }
            }
            Quiescent=true;
        } finally {
            if(job!=IntPtr.Zero) CloseHandle(job);
            if(proc!=IntPtr.Zero) CloseHandle(proc);
            stdout.Dispose(); stderr.Dispose(); output.Dispose(); error.Dispose();
        }
        if(cleanup.ElapsedMilliseconds>10000) throw new IOException("Cleanup deadline");
    }
}
'@
}

function Invoke-Captured([string] $Exe,[string[]] $Argv,[string] $Cwd,[string[]] $Environment) {
    Assert-Time
    $child = [ReviewChild]::new()
    $start = $clock.ElapsedMilliseconds
    try {
        $child.Start($Exe,$Argv,$Cwd,$Environment,(256MB - $script:captured),32MB)
        while (!$child.Done(180000)) { Assert-Time }
        $out = $child.Output
        $err = $child.Error
        $exitCode = $child.Exit
        $script:captured += $out.Length + $err.Length
    } finally {
        $child.Dispose()
    }
    Assert-Time
    Assert-Review $child.Quiescent 'Uncertain cleanup'
    [ordered]@{argv=$Argv;cwd=$Cwd;exit=$exitCode;stdout=$out;stderr=$err;complete=$true
        pid=$child.Id;startedMs=$start;endedMs=$clock.ElapsedMilliseconds}
}

function Get-LocalPath([string] $Path,[bool] $Directory) {
    Assert-Review ($Path -cmatch '\A[A-Za-z]:[\\/][^:*?"<>|\x00-\x1f]+\z' -and
        $Path -notmatch '(?:^|[\\/])(?:\.{1,2}|[^\\/]*[ .]|(?:con|prn|aux|nul|com\d|lpt\d)(?:\.[^\\/]*)?)(?:[\\/]|\z)') 'Expected ordinary absolute path'
    $p = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Path))
    Assert-Review ([IO.DriveInfo]::new($p).DriveType -eq 'Fixed') 'Expected fixed local disk'
    $item = Get-Item -Force -LiteralPath $p
    Assert-Review ($item.PSIsContainer -eq $Directory) 'Wrong file kind'
    while ($item) {
        Assert-Review (!($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) 'Reparse point in input or destination'
        $item = if ($item -is [IO.DirectoryInfo]) { $item.Parent } else { $item.Directory }
    }
    $p
}
function Get-PacketState {
    $map = [Collections.Generic.SortedDictionary[string,string]]::new([StringComparer]::Ordinal)
    $todo = [Collections.Generic.Stack[string]]::new()
    $todo.Push($Repository)
    while ($todo.Count) {
        foreach ($path in [IO.Directory]::EnumerateFileSystemEntries($todo.Pop())) {
            Assert-Time
            $attr = [IO.File]::GetAttributes($path)
            Assert-Review (!($attr -band [IO.FileAttributes]::ReparsePoint)) 'Link in Git packet'
            $key = [IO.Path]::GetRelativePath($Repository,$path).Replace('\','/')
            if ($attr -band [IO.FileAttributes]::Directory) {
                $todo.Push($path)
                $map.Add($key,'directory')
            } else {
                $map.Add($key,(Get-FileDigest $path))
            }
        }
    }
    $map
}
function Save-Capture($Record,[string] $Tag) {
    foreach ($stream in 'stdout','stderr') {
        $file = "$Tag.$stream"
        $bytes = $Record[$stream]
        [IO.File]::WriteAllBytes((Join-Path $outDir $file),$bytes)
        $Record[$stream] = [ordered]@{path=$file;length=$bytes.Length;sha256=(Get-Digest $bytes)}
    }
}
function Invoke-OfflineGit {
    $tag = 'git-' + $gitCalls.Count
    $script:current = "Git $($args[0]) at $tag"
    $record = Invoke-Captured $Git $args $private $gitEnv
    $result = $record.stdout
    Save-Capture $record $tag
    $gitCalls.Add($record)
    Assert-Review ($record.exit -eq 0) ("Git $($args[0]) rejected history, object or merge. See $tag.")
    if ($args[0] -ceq 'cat-file') { return ,$result }
    $utf8.GetString($result).TrimEnd([char[]]"%r`n")
}
function Get-Inventory([string] $Tree) {
    $rows = (Invoke-OfflineGit ls-tree -r -z $Tree).Split([char]0)
    $names = @{}
    $inventory = [ordered]@{}
    foreach ($row in $rows) {
        Assert-Time
        if (!$row) { continue }
        Assert-Review ($row -cmatch '\A100644 blob ([0-9a-f]{40})\t(.+)\z') 'Nonregular file or unsupported mode'
        $blob = $Matches[1]
        $name = $Matches[2]
        # A repository can carry unrelated docs and configuration. Never
        # materialize those entries. Still check the entire tree for aliases.
        Assert-Review ($name -cmatch '\A[ -~]+\z' -and $name -notmatch '[:*?"<>|\x5c]|(?:^|/)(?:\.\.?|[^/]*[ .]|(?:con|prn|aux|nul|com\d|lpt\d)(?:\.[^/]*)?)(?:/|\z)') 'Unsafe Git tree path'
        $prefix = ''
        foreach ($part in $name.Split('/')) {
            $prefix += '/' + $part
            Assert-Review (!$names.Contains($prefix) -or $names[$prefix] -ceq $prefix) 'Case alias in tree'
            $names[$prefix]=$prefix
        }
        Assert-Review (!$inventory.Contains($name)) 'Duplicate path in tree'
        $inventory[$name]=$blob
    }
    foreach ($file in $plan.files) {
        Assert-Review ($inventory[$file] -and $file -cin $inventory.Keys) "Missing exact file $file"
    }
    $inventory
}
function Initialize-History {
    # Copy only ordinary object bytes. Never load the packet's config, refs,
    # hooks, attributes, shallow boundaries, alternates or working tree.
    foreach ($dir in 'objects','refs','empty') { [void][IO.Directory]::CreateDirectory("$private/$dir") }
    [IO.File]::WriteAllText("$private/HEAD","ref: refs/heads/unused`n",$utf8)
    [IO.File]::WriteAllText("$private/config","[core]`n    bare = true`n    hooksPath = empty`n",$utf8)
    foreach ($key in $before.Keys) {
        Assert-Time
        if ($key -cnotmatch '\Aobjects/(?:[a-f0-9]{2}/[a-f0-9]{38}|pack/pack-[a-f0-9]{40}\.(?:idx|pack|rev))\z') { continue }
        $dest = Join-Path $private $key
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($dest))
        [IO.File]::Copy((Join-Path $Repository $key),$dest)
        Assert-Review ((Get-FileDigest $dest) -ceq $before[$key]) 'Object copy changed'
    }
    $inventory = @{}
    foreach ($key in 'base','left','right') {
        $revision = $plan[$key]
        $oid = $revision.commit
        Assert-Review ((Invoke-OfflineGit rev-parse --verify "$oid^{commit}") -ceq $oid) "Wrong $key commit"
        Assert-Review ((Invoke-OfflineGit rev-parse --verify "$oid^{tree}") -ceq $revision.tree) "Wrong $key tree"
        $inventory[$key] = Get-Inventory $revision.tree
    }
    $left = $plan.left.commit
    $right = $plan.right.commit
    $base = $plan.base.commit
    Assert-Review ((Invoke-OfflineGit merge-base --all $left $right) -ceq $base) 'Missing or nonunique common base'
    $merged = Invoke-OfflineGit merge-tree --write-tree "--merge-base=$base" $left $right
    Assert-Review ($merged -ceq $plan.mergeTree) 'Merge tree mismatch'
    $inventory.merge = Get-Inventory $merged
    foreach ($stage in $stages) {
        $cwd = Join-Path $outDir $stage
        [void][IO.Directory]::CreateDirectory($cwd)
        $sources = [ordered]@{}
        foreach ($file in $plan.files) {
            $blob = $inventory[$stage][$file]
            $raw = Invoke-OfflineGit cat-file blob $blob
            Assert-Review ($raw.Length -gt 0 -and $raw.Length -le 2MB) 'Source size'
            [void]$utf8.GetString($raw)
            $header = $utf8.GetBytes("blob $($raw.Length)`0")
            $actual = [Convert]::ToHexString([Security.Cryptography.SHA1]::HashData([byte[]]($header + $raw))).ToLowerInvariant()
            Assert-Review ($actual -ceq $blob) 'Source blob mismatch'
            $dest = [IO.Path]::GetFullPath($file,$cwd)
            Assert-Review ($dest.StartsWith($cwd+'\',[StringComparison]::Ordinal)) 'Scratch escape'
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($dest))
            [IO.File]::WriteAllBytes($dest,$raw)
            $sources[$file] = [ordered]@{blob=$blob;sourceSha256=(Get-Digest $raw)}
        }
        $frames[$stage] = [ordered]@{
            manifest=$ManifestSha256;build=$HumSha256;stage=$stage;cwd=$cwd
            commit=$(if ($stage -ne 'merge') { $plan[$stage].commit })
            tree=$(if ($stage -eq 'merge') { $merged } else { $plan[$stage].tree })
            files=$sources
        }
    }
}

function Get-Matrix($Frame) {
    foreach ($file in $plan.files) {
        foreach ($op in $checks) {
            $argv = if ($op -cin 'graph','test-skeletons') { @($op,$file) } else { @($op,'--format','json',$file) }
            [ordered]@{file=$file;op=$op;argv=$argv}
        }
    }
    foreach ($probe in $plan.probes) {
        [ordered]@{file=$probe.file;op='run';argv=$probe.argv;probe=$probe.id;name=$probe.name;typed=$probe.args}
    }
}
function Assert-Standalone($Graph,$File) {
    $parsed = Get-Single $Graph.files 'parser file'
    Assert-Review ($Graph.schema -ceq 'hum.semantic_graph.v0' -and $parsed.path.Equals($File)) 'Parser source'
    # Hum's explicit entry search also descends into apps. Exclude that
    # ambiguity before runtime, including a nested task with the same name.
    Assert-Review (!@($parsed.items | Where-Object kind -CEQ 'app').Count) 'App entries outside standalone scope'
}
function Invoke-Stage($Frame) {
    $stage = $Frame.stage
    $records = [Collections.Generic.List[object]]::new()
    foreach ($spec in Get-Matrix $Frame) {
        $tag = "$stage-$($records.Count)"
        $script:current = "$tag $(ConvertTo-Record $spec.argv)"
        $call = Invoke-Captured $Hum $spec.argv $Frame.cwd $clean
        $graphBytes = $call.stdout
        Save-Capture $call $tag
        if ($spec.op -ceq 'graph') {
            Assert-Review ($call.exit -eq 0) 'Standalone graph unavailable'
            Assert-Standalone (Read-Record $utf8.GetString($graphBytes)) $spec.file
        }
        $records.Add([ordered]@{spec=$spec;source=$Frame.files[$spec.file];capture=$call})
    }
    $path = "$outDir/$stage.json"
    $bytes = $utf8.GetBytes((ConvertTo-Record ([ordered]@{frame=$Frame;records=$records})))
    $seals[$stage] = Get-Digest $bytes
    [IO.File]::WriteAllBytes($path,$bytes)
}
function Read-Stage($Frame) {
    $stage = $Frame.stage
    $raw = [IO.File]::ReadAllBytes("$outDir/$stage.json")
    Assert-Review ((Get-Digest $raw) -ceq $seals[$stage]) "$stage receipt changed"
    $receipt = Read-Record $utf8.GetString($raw)
    Assert-Review ((ConvertTo-Record $receipt.frame).Equals((ConvertTo-Record $Frame))) "$stage binding mismatch"
    $inventory = @(Get-Matrix $Frame)
    Assert-Review ($inventory.Count -eq $receipt.records.Count) "$stage inventory incomplete"
    # Treat an incomplete source directory as evidence loss for this
    # stage. Other stages can still explain their own observations.
    $actual = @(Get-ChildItem -LiteralPath $Frame.cwd -Recurse -File -Force)
    Assert-Review ($actual.Count -eq $plan.files.Count) "Missing source or unexpected file under $stage"
    $inputs = @{}
    $runs = @{}
    foreach ($file in $plan.files) {
        $source = [IO.File]::ReadAllBytes((Get-LocalPath (Join-Path $Frame.cwd $file) $false))
        Assert-Review ((Get-Digest $source) -ceq $Frame.files[$file].sourceSha256) "$stage source mismatch"
        $inputs[$file] = @{file=$file;lines=$utf8.GetString($source) -split '\r?\n'}
    }
    $blocked = @{}
    for ($i=0; $i -lt $inventory.Count; $i++) {
        Assert-Time
        $spec = $inventory[$i]
        $rec = $receipt.records[$i]
        $call = $rec.capture
        Assert-Review ($call.complete -eq $true -and $call.exit -is [long] -and $call.cwd -ceq $Frame.cwd -and
            (ConvertTo-Record $spec).Equals((ConvertTo-Record $rec.spec)) -and
            (ConvertTo-Record $call.argv).Equals((ConvertTo-Record $spec.argv)) -and
            (ConvertTo-Record $rec.source).Equals((ConvertTo-Record $Frame.files[$spec.file]))) "$stage call $i binding mismatch"
        $data = @{exit=$call.exit;slot=$i}
        foreach ($stream in 'stdout','stderr') {
            $pin = $call[$stream]
            Assert-Review ($pin.path -ceq "$stage-$i.$stream") 'Swapped capture'
            $bytes = [IO.File]::ReadAllBytes((Get-LocalPath (Join-Path $outDir $pin.path) $false))
            Assert-Review ($bytes.Length -eq $pin.length -and (Get-Digest $bytes) -ceq $pin.sha256) "$stage $i $stream mismatch"
            $data[$stream] = $utf8.GetString($bytes)
        }
        if ($spec.op -ceq 'run') { $runs.Add($spec.probe,$data); continue }
        if ($call.exit -ne 0) { $blocked[$spec.file] = "$($spec.op) on $($spec.file)"; continue }
        if ($spec.op -cin 'graph','resolve') { $inputs[$spec.file][$spec.op] = Read-Record $data.stdout }
    }
    # Keep the verified observations bound through projection. Resolver
    # projections used only by inference are deliberately separate.
    $view = @{inputs=$inputs;runs=$runs;blocked=$blocked;blocker='';frame=$Frame}
    foreach ($probe in $plan.probes) {
        Assert-Time
        $bindings["$stage-$($probe.id)"] = Get-Binding $view $probe
    }
    $view
}

function Test-Site($A,$B) {
    $A.file -ceq $B.file -and $A.line -eq $B.line -and $A.column -eq $B.column
}
function Assert-Anchor($Facts,$Span,[string] $Text,[switch] $Whole) {
    Assert-Review ($Span.file -ceq $Facts.file -and $Span.line -gt 0 -and
        $Span.line -le $Facts.lines.Count -and $Span.column -gt 0) 'Invalid source span'
    $tail = $Facts.lines[$Span.line-1].Substring($Span.column-1)
    Assert-Review ($tail.StartsWith($Text,[StringComparison]::Ordinal) -and
        (!$Whole -or $tail.TrimEnd().Equals($Text))) "Unverified source location for $Text"
}
function Get-TaskItem($Facts,$Name) {
    Assert-Standalone $Facts.graph $Facts.file
    $item = Get-Single @($Facts.graph.files[0].items | Where-Object { $_.kind -ceq 'task' -and $_.name -ceq $Name }) "task $Name"
    Assert-Anchor $Facts $item.span "task $Name("
    $item
}
function Get-Lines($Facts,$Task,$Section) {
    $part = Get-Single @($Task.sections | Where-Object name -CEQ $Section) "$Section section"
    foreach ($row in $part.line_items) {
        if ($row.meaningful) {
            Assert-Anchor $Facts $row.span $row.text -Whole
            $row
        }
    }
}
function Get-Refusal($Facts,$Run) {
    $pattern = '\A(.+):(\d+):(\d+): error\[H0702\]: caller did not satisfy needs: (.+?)\r?\n' +
        '  help: The caller must pass arguments that make this predicate true before task `(\w+)` runs\.\r?\n\z'
    Assert-Review ($Run.exit -eq 1 -and !$Run.stdout -and $Run.stderr -cmatch $pattern) 'Unsupported task outcome'
    $file,$line,$column,$clause,$name = $Matches[1],$Matches[2],$Matches[3],$Matches[4],$Matches[5]
    $task = Get-TaskItem $Facts $name
    $predicate = Get-Single @(Get-Lines $Facts $task 'needs' | Where-Object { $_.text.Equals($clause) }) 'needs clause'
    Assert-Review ($file -ceq $Facts.file -and $line -ceq [string]$predicate.span.line -and
        $column -ceq [string]$predicate.span.column) 'Stale diagnostic location'
    $key = [ordered]@{kind='needs';code='H0702';exit=1;file=$file;module=$Facts.graph.files[0].module
        provider=$name;parameters=@(foreach ($p in $task.params) { @($p.name,$p.type) })
        result=$task.result;clause=$clause}
    @{identity=$key;digest=(Get-Digest $utf8.GetBytes((ConvertTo-Record $key)));span=$predicate.span}
}
function Get-Binding($View,$Probe) {
    $facts = $View.inputs[$Probe.file]
    $record = [ordered]@{frame=$View.frame;probe=$Probe;run=$View.runs[$Probe.id]
        source=$facts.lines;file=$facts.file;blockers=$View.blocked}
    if ($facts.Contains('graph')) { $record.parser = $facts.graph }
    Get-Digest $utf8.GetBytes((ConvertTo-Record $record))
}
function Get-Observation($Evidence,$Probe,$Stage) {
    $result = [ordered]@{stage=$Stage;state='NOT RUN';bound=$false;reason='Missing stage';failure=$null}
    try {
        $frame = $Evidence[$Stage]
        Assert-Review ($null -ne $frame) 'Missing stage'
        Assert-Review (!$frame.blocker) "Unavailable evidence or static blocker $($frame.blocker)"
        Assert-Review ((Get-Binding $frame $Probe) -ceq $bindings["$Stage-$($Probe.id)"]) 'Misbound invocation evidence'
        $facts = $frame.inputs[$Probe.file]
        $run = $frame.runs[$Probe.id]
        $result.exit=$run.exit
        $result.stdout=$run.stdout
        $result.stderr=$run.stderr
        $result.slot=$run.slot
        Assert-Review (!$frame.blocked[$Probe.file]) "Static blocker $($frame.blocked[$Probe.file])"
        $result.bound=$true
        $entry = Get-TaskItem $facts $Probe.task
        Assert-Review ($entry.params.Count -eq $Probe.args.Count) 'Task arity mismatch'
        for ($i=0;$i -lt $entry.params.Count;$i++) {
            Assert-Review ($entry.params[$i].type -ceq $Probe.args[$i].type) 'Task argument type mismatch'
        }
        $result.reason=''
        if ($run.exit -eq 0 -and !$run.stderr) { $result.state='PASS' }
        else {
            $result.state='UNKNOWN'
            $result.failure = Get-Refusal $facts $run
            $result.state='FAIL'
        }
    } catch { $result.reason=$_.Exception.Message }
    $result
}

# A reference is usable only at its parsed occurrence, in this caller's
# scope. IDs do not leave the current graph or participate in attribution.
function Resolve-Use($Facts,$Scope,$At,$Kind) {
    $r = $Facts.resolve
    $ref = Get-Single @($r.references | Where-Object { Test-Site $_.source_span $At }) "$Kind occurrence"
    $def = Get-Single @($r.definitions | Where-Object id -CEQ $ref.resolved_definition_id) 'resolved definition'
    [void](Get-Single @($r.definitions | Where-Object { Test-Site $_.source_span $def.source_span }) 'definition site')
    [void](Get-Single @($r.references | Where-Object id -CEQ $ref.id) 'reference ID')
    Assert-Review ($ref.reference_kind -ceq $Kind -and $ref.scope_id -ceq $Scope.id -and
        $ref.resolution_status -ceq 'resolved_v0' -and $def.status -ceq 'defined_v0' -and
        $ref.name -ceq $def.name) 'Unresolved use or foreign binding'
    $def
}
function Resolve-Return($Facts,$Caller,$Scope,$Row) {
    Assert-Review ($Row.text -cmatch '\Areturn ([a-zA-Z_]\w*)\((?:\w+(?:, \w+)*)?\)\z') 'Unsupported return'
    $name = $Matches[1]
    $at = @{file=$Facts.file;line=$Row.span.line;column=($Row.span.column+7)}
    $target = Resolve-Use $Facts $Scope $at 'callee_ref'
    $task = Get-TaskItem $Facts $name
    Assert-Anchor $Facts $at "$name("
    Assert-Review ($target.name -ceq $name -and $target.definition_kind -ceq 'task' -and
        $target.scope_id -ceq $Scope.parent_scope_id -and (Test-Site $target.source_span $task.span)) 'Wrong resolved callee'
    @{from=$Caller.name;to=$name;span=$at}
}
function Get-Inference($Facts,$Probe,$Provider) {
    $path = [ordered]@{status='UNKNOWN';edges=@();guard=$null;entry=$Probe.task}
    try {
        $r = $Facts.resolve
        Assert-Review ($r.schema -ceq 'hum.resolve.v0' -and $r.status -ceq 'checked_resolver_v0') 'Resolver unavailable'
        $node = Get-TaskItem $Facts $Probe.task
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        while ($node.name -cne $Provider) {
            Assert-Time
            Assert-Review ($seen.Add($node.name)) 'Cyclic path'
            $scope = Get-Single @($r.scopes | Where-Object {
                $_.owner_kind -ceq 'task' -and $_.owner_name -ceq $node.name -and (Test-Site $_.source_span $node.span)
            }) 'caller scope'
            [void](Get-Single @($r.scopes | Where-Object id -CEQ $scope.id) 'caller scope ID')
            $parent = Get-Single @($r.scopes | Where-Object id -CEQ $scope.parent_scope_id) 'file scope'
            Assert-Review ($parent.owner_kind -ceq 'file' -and $parent.owner_name -ceq $Facts.file) 'Foreign scope'
            $body = @(Get-Lines $Facts $node 'does')
            $i = 0
            while ($i -lt $body.Count -and $body[$i].text -cmatch '\Alet \w+: (?:Int = \d+|Bool = (?:true|false))\z') { $i++ }
            $calls = @($r.references | Where-Object { $_.reference_kind -ceq 'callee_ref' -and $_.scope_id -ceq $scope.id })
            if ($body.Count-$i -eq 1 -and $calls.Count -eq 1) {
                $edge = Resolve-Return $Facts $node $scope $body[$i]
            } else {
                Assert-Review ($body.Count-$i -eq 4 -and $calls.Count -eq 2 -and !$path.edges.Count -and
                    $node.params.Count -eq 1 -and $node.params[0].type -ceq 'Bool') 'Unsupported or ambiguous control flow'
                $param = $node.params[0]
                $condition = $body[$i]
                Assert-Review ($condition.text -ceq "if $($param.name) {" -and $body[$i+2].text -ceq '}') 'Unsupported guard'
                $site = @{file=$Facts.file;line=$condition.span.line;column=($condition.span.column+3)}
                Assert-Anchor $Facts $site "$($param.name) {"
                Assert-Anchor $Facts $param.span "$($param.name):"
                $def = Resolve-Use $Facts $scope $site 'name_ref'
                Assert-Review ($def.definition_kind -ceq 'parameter' -and $def.mutable -is [bool] -and !$def.mutable -and
                    $def.name -ceq $param.name -and $def.scope_id -ceq $scope.id -and
                    (Test-Site $param.span $def.source_span)) 'Guard does not resolve to this immutable parameter'
                $yes = Resolve-Return $Facts $node $scope $body[$i+1]
                $no = Resolve-Return $Facts $node $scope $body[$i+3]
                $value = $Probe.args[0].value
                $path.guard = @{parameter=$param.name;value=$value;span=$site}
                $edge = if ($value) { $yes } else { $no }
            }
            $path.edges += $edge
            $node = Get-TaskItem $Facts $edge.to
        }
        # The same clause can reject a later recursive activation. Without
        # a trace, stop at leaf providers only, even for a direct probe.
        $providerBody = @(Get-Lines $Facts $node 'does')
        Assert-Review ($providerBody.Count -gt 0 -and !($providerBody.text -cmatch '\w\s*\(')) 'Possible provider re-entry'
        $path.status = if ($path.edges.Count) { 'INFERRED' } else { 'DIRECT' }
        $path
    } catch { @{status='UNKNOWN';reason=$_.Exception.Message} }
}
function Get-Attribution($States) {
    $base,$left,$right,$merge = $States
    $missing = @($States | Where-Object { !$_.bound -or ($_.stage -cne 'base' -and $_.state -cnotin 'PASS','FAIL') })
    if ($missing.Count) {
        $reasons = @($missing | ForEach-Object { "$($_.stage) $($_.reason)" })
        return @{status='UNKNOWN';reason=($reasons -join ', ')}
    }
    if ($merge.state -ceq 'PASS') {
        return @{status='NO OBSERVED REGRESSION';reason='Only this invocation passed. Other behavior remains untested.'}
    }
    $failed = @($left,$right | Where-Object state -CEQ 'FAIL')
    if (!$failed.Count) { return @{status='NEW FOR THIS PROBE';reason='Both parents passed this invocation.'} }
    foreach ($prior in $failed) {
        if ($prior.failure.digest -cne $merge.failure.digest) {
            return @{status='UNKNOWN';reason="Different failure on $($prior.stage)"}
        }
    }
    @{status='ALREADY PRESENT';parents=@($failed.stage);reason="Same failure on $($failed.stage -join ', ')"}
}
function Protect-Argument([string] $Value) {
    "'" + ($Value -creplace "['\u2018\u2019\u201a\u201b]",'$0$0') + "'"
}
function Get-Review($Evidence) {
    foreach ($p in $plan.probes) {
        Assert-Time
        $states = @(foreach ($key in $stages) { Get-Observation $Evidence $p $key })
        $merged = $states[-1]
        $route = @{status='NOT APPLICABLE'}
        $command = $null
        if ($merged.state -ceq 'FAIL') {
            $route = Get-Inference $Evidence.merge.inputs[$p.file] $p $merged.failure.identity.provider
            $words = @(foreach ($word in (@($Hum)+$p.argv)) { Protect-Argument $word })
            $command = 'Push-Location -LiteralPath ' + (Protect-Argument $frames.merge.cwd) +
                ' -ErrorAction Stop; try { & ' + ($words -join ' ') + ' } finally { Pop-Location }'
        } elseif ($merged.state -cne 'PASS') {
            $route = @{status='UNKNOWN';reason=$merged.reason}
        }
        [ordered]@{name=$p.name;probe=$p.id;argv=$p.argv;observations=$states;route=$route
            attribution=(Get-Attribution $states);reproducer=$command}
    }
}

function Assert-Inputs {
    Assert-Time
    Assert-Review ((Get-FileDigest $Hum) -ceq $HumSha256 -and (Get-FileDigest $Git) -ceq $gitHash -and
        (Get-FileDigest $Manifest) -ceq $ManifestSha256) 'Build or manifest drift'
}
function Show-Review($Row) {
    "PROBE $($Row.name) $(ConvertTo-Record $Row.argv)"
    foreach ($s in $Row.observations) {
        $detail = if ($s.Contains('exit')) {
            "exit $($s.exit) stdout=$(ConvertTo-Record $s.stdout) stderr=$(ConvertTo-Record $s.stderr)"
        } else { 'no verified exit' }
        "OBSERVED $($s.stage) $($s.state) $detail $($s.reason)".TrimEnd()
    }
    $path = $Row.route
    switch ($path.status) {
        INFERRED {
            $chain = $path.entry
            if ($path.guard) {
                $g = $path.guard
                $chain += " ($($g.parameter)=$(ConvertTo-Record $g.value) at $($g.span.file):$($g.span.line):$($g.span.column))"
            }
            foreach ($edge in $path.edges) {
                $chain += " -> $($edge.to) at $($edge.span.file):$($edge.span.line):$($edge.span.column)"
            }
            "PATH INFERRED $chain (static inference only)"
        }
        DIRECT { "PATH DIRECT $($path.entry)" }
        UNKNOWN { "PATH UNKNOWN $($path.reason)" }
        default { 'PATH NOT APPLICABLE' }
    }
    "ATTRIBUTION $($Row.attribution.status) $($Row.attribution.reason)"
    if ($Row.reproducer) { "REPLAY $($Row.reproducer)" }
}

$current = 'admission'
$outDir = $null
$plan = $null
$before = $null
$captured = 0L
$gitCalls = [Collections.Generic.List[object]]::new()
$frames = [ordered]@{}
$seals = [ordered]@{}
$bindings = @{}
$locks = [Collections.Generic.List[IO.FileStream]]::new()
$exitCode = 2
try {
    Assert-Review ($IsWindows -and [IntPtr]::Size -eq 8 -and !$args.Count) 'Expected 64-bit Windows, PowerShell 7.5+ and only documented options'
    $Manifest = Get-LocalPath $Manifest $false
    $Repository = Get-LocalPath $Repository $true
    $ScratchRoot = Get-LocalPath $ScratchRoot $true
    $Git = Get-LocalPath $Git $false
    $Hum = Get-LocalPath $Hum $false
    foreach ($root in $Repository,([IO.Path]::GetDirectoryName($PSScriptRoot))) {
        Assert-Review (!(($ScratchRoot+'\').StartsWith($root+'\',[StringComparison]::OrdinalIgnoreCase))) 'Scratch must be outside source and history'
    }
    Assert-Review ([IO.Path]::GetFileName($Git) -ieq 'git.exe' -and [IO.Path]::GetFileName($Hum) -ieq 'hum.exe' -and
        [IO.FileInfo]::new($Manifest).Length -le 128KB) 'Expected ordinary git.exe, hum.exe and bounded manifest'
    foreach ($path in $Git,$Hum,$Manifest) { $locks.Add([IO.File]::OpenRead($path)) }
    $raw = [IO.File]::ReadAllBytes($Manifest)
    $plan = Read-Probes $raw
    $gitHash = Get-FileDigest $Git
    Assert-Inputs
    $before = Get-PacketState
    Assert-Review ($before.ContainsKey('HEAD') -and $before.ContainsKey('objects')) 'Expected offline bare Git directory'
    $outDir = Join-Path $ScratchRoot ('review-' + [guid]::NewGuid().ToString('N'))
    if ([IO.Path]::Exists($outDir)) { $outDir=$null; throw 'Existing output' }
    [void][IO.Directory]::CreateDirectory($outDir)
    "OUTPUT $outDir"
    [IO.File]::WriteAllBytes("$outDir/manifest.json",$raw)
    $private = Join-Path $outDir 'private.git'
    $clean = @("SystemRoot=$([Environment]::SystemDirectory | Split-Path)","TEMP=$outDir","TMP=$outDir")
    $gitEnv = $clean + @("GIT_DIR=$private","HOME=$private/empty","XDG_CONFIG_HOME=$private/empty",
        'GIT_CONFIG_NOSYSTEM=1','GIT_CONFIG_GLOBAL=NUL','GIT_ATTR_NOSYSTEM=1','GIT_NO_REPLACE_OBJECTS=1',
        'GIT_ALLOW_PROTOCOL=none','GIT_NO_LAZY_FETCH=1','GIT_TERMINAL_PROMPT=0','GIT_OPTIONAL_LOCKS=0','LC_ALL=C')
    Initialize-Capture
    Initialize-History
    foreach ($stage in $stages) {
        Assert-Inputs
        Invoke-Stage $frames[$stage]
    }
    $current = 'evidence verification'
    $evidence = @{}
    foreach ($stage in $stages) {
        try { $evidence[$stage] = Read-Stage $frames[$stage] }
        catch { $evidence[$stage] = @{blocker=$_.Exception.Message} }
    }
    foreach ($call in $gitCalls) {
        foreach ($pin in $call.stdout,$call.stderr) {
            Assert-Time
            Assert-Review ((Get-FileDigest (Join-Path $outDir $pin.path)) -ceq $pin.sha256) 'Git evidence changed'
        }
    }
    $rows = @(Get-Review $evidence)
    Assert-Inputs
    Assert-Review ((Get-Digest ([IO.File]::ReadAllBytes("$outDir/manifest.json"))) -ceq $ManifestSha256) 'Retained manifest drift'
    $after = Get-PacketState
    Assert-Review ((ConvertTo-Record $before).Equals((ConvertTo-Record $after))) 'History changed'
    $exitCode = if ($rows.attribution.status -ccontains 'UNKNOWN') { 2 }
        elseif ($rows.attribution.status -ccontains 'NEW FOR THIS PROBE') { 1 } else { 0 }
    $report = [ordered]@{manifest=$ManifestSha256;git=$Git;gitSha256=$gitHash;build=$HumSha256;hum=$Hum
        generated=@{root=$outDir;privateGit=$private;stages=$stages;streams='git-* and stage-slot stdout/stderr';records='manifest, stage receipts, report'}
        history=$Repository;historyDigest=(Get-Digest $utf8.GetBytes((ConvertTo-Record $before)))
        gitCalls=$gitCalls;receipts=$seals;rows=$rows;exit=$exitCode;captured=$captured;elapsedMs=$clock.ElapsedMilliseconds}
    Write-Record "$outDir/report.json" $report
    Assert-Time
    foreach ($row in $rows) { Assert-Time; Show-Review $row }
    Assert-Time
} catch {
    $exitCode = 2
    $reason = "$current - $($_.Exception.Message)"
    "ATTRIBUTION UNKNOWN $reason"
    if ($outDir) {
        $rows = @(foreach ($p in $plan.probes) {
            @{name=$p.name;probe=$p.id;attribution=@{status='UNKNOWN';reason=$reason}}
        })
        Write-Record "$outDir/report.json" @{blocker=$reason;exit=2;manifest=$ManifestSha256;build=$HumSha256
            gitCalls=$gitCalls;receipts=$seals;rows=$rows;captured=$captured;elapsedMs=$clock.ElapsedMilliseconds}
    }
} finally {
    foreach ($handle in $locks) { $handle.Dispose() }
}
exit $exitCode
