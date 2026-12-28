param(
    [Parameter(Mandatory=$true)][string]$AtlasExecutable,
    [Parameter(Mandatory=$true)][string]$Helper,
    [Parameter(Mandatory=$true)][string]$Probe,
    [Parameter(Mandatory=$true)][string]$Source,
    [Parameter(Mandatory=$true)][string]$Work
)
$ErrorActionPreference = 'Stop'
$utf8 = [Text.UTF8Encoding]::new($false)
$AtlasExecutable = [IO.Path]::GetFullPath($AtlasExecutable)
$Helper = [IO.Path]::GetFullPath($Helper)
$Probe = [IO.Path]::GetFullPath($Probe)
$profile = Join-Path $Source 'tests/ui-profile'
$artifacts = Join-Path $Work 'ui-verification'
$null = New-Item -ItemType Directory -Force $artifacts

function Require($condition, [string]$message) { if (-not $condition) { throw $message } }
function Run([string]$exe, [string]$arguments, [hashtable]$environment = @{}) {
    # Windows PowerShell 5.1 exposes ProcessStartInfo.EnvironmentVariables as
    # null when UseShellExecute is false. Set the inherited process environment
    # around each child instead so the contract runs on both PS 5.1 and modern
    # PowerShell without changing the executable under test.
    $names = @('USERPROFILE', 'ATLAS_ES', 'COLORTERM', 'NO_COLOR', 'CI') + @($environment.Keys)
    $previous = @{}
    foreach ($name in $names | Select-Object -Unique) {
        $previous[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
    }
    $base = @{
        USERPROFILE = $profile
        ATLAS_ES = $Helper
        COLORTERM = 'truecolor'
    }
    foreach ($entry in $base.GetEnumerator()) {
        [Environment]::SetEnvironmentVariable($entry.Key, $entry.Value, 'Process')
    }
    [Environment]::SetEnvironmentVariable('NO_COLOR', $null, 'Process')
    [Environment]::SetEnvironmentVariable('CI', $null, 'Process')
    foreach ($entry in $environment.GetEnumerator()) {
        [Environment]::SetEnvironmentVariable($entry.Key, $entry.Value, 'Process')
    }
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $exe
    $start.Arguments = $arguments
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.StandardOutputEncoding = $utf8
    $start.StandardErrorEncoding = $utf8
    try {
        $process = [Diagnostics.Process]::Start($start)
        $out = $process.StandardOutput.ReadToEndAsync()
        $err = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(15000)) { $process.Kill(); throw "Timed out: $arguments" }
        return @{ Out=$out.Result; Err=$err.Result; Code=$process.ExitCode }
    } finally {
        if ($null -ne $process) { $process.Dispose() }
        foreach ($name in $previous.Keys) {
            [Environment]::SetEnvironmentVariable($name, $previous[$name], 'Process')
        }
    }
}
function Strip([string]$text) {
    return [regex]::Replace($text, ([string][char]27 + '\[[0-?]*[ -/]*[@-~]'), '').Replace([string][char]13, '')
}
function Cell-Width([string]$text) {
    $count = 0
    for ($i=0; $i -lt $text.Length; $i++) {
        $point = [char]::ConvertToUtf32($text, $i)
        if ($point -gt 65535) { $i++ }
        if (($point -ge 0x300 -and $point -le 0x36f) -or $point -eq 0x200d) { continue }
        if (($point -ge 0x2e80 -and $point -le 0xa4cf) -or ($point -ge 0x1f300 -and $point -le 0x1faff)) { $count += 2 }
        else { $count++ }
    }
    return $count
}

foreach ($width in 50,80,120,200) {
    foreach ($screen in @(
        @{Name='home'; Args=''},
        @{Name='help'; Args='--help'},
        @{Name='preview'; Args='theme preview custom'},
        @{Name='search'; Args='search structured-query'},
        @{Name='lua'; Args='meta hello'}
    )) {
        $result = Run $AtlasExecutable ($screen.Args + ' --color=always') @{COLUMNS="$width"; LINES='32'}
        Require ($result.Code -eq 0) ($screen.Name + ': ' + $result.Err)
        $plain = Strip $result.Out
        if ($screen.Name -eq 'home' -or $screen.Name -eq 'help') {
            Require ($plain.Contains('Automation shaped by you.')) ($screen.Name + ': custom tagline missing')
            Require ($plain.Contains('atlas personal') -and -not $plain.Contains('ATLAS  /  0.2.0')) `
                ($screen.Name + ': custom identity or hidden version missing')
        }
        foreach ($line in $plain.Split([char]10)) {
            Require ((Cell-Width $line) -le $width) ("Overflow $width columns in " + $screen.Name + ': ' + $line)
        }
        [IO.File]::WriteAllText((Join-Path $artifacts ($screen.Name + "-$width.ansi.txt")), $result.Out, $utf8)
        [IO.File]::WriteAllText((Join-Path $artifacts ($screen.Name + "-$width.txt")), $plain, $utf8)
    }
    $capture = Join-Path $artifacts "interactive-$width.vt"
    $keys = '/meta' + [char]13 + [char]13 + '?q'
    $result = Run $Probe ('"' + $capture + '" ' + $width + ' 30 "' + $AtlasExecutable + '" help') @{ATLAS_PROBE_KEYS=$keys}
    Require ($result.Code -eq 0) ("Interactive help failed: " + $result.Out + $result.Err)
    $transcript = [IO.File]::ReadAllText($capture, $utf8)
    Require ($transcript.Contains('Command explorer') -and $transcript.Contains('Examples')) 'Interactive search or command details missing'
    Require ($transcript.Contains('Global options')) 'Interactive global options were not available'
}
$metadata = Run $AtlasExecutable 'help meta --json'
$capture = Join-Path $artifacts 'help-resize.vt'
$resized = Run $Probe ('"' + $capture + '" 200 50 "' + $AtlasExecutable + '" help') @{
    ATLAS_PROBE_RESIZES='80x24;200x50;20x10;120x32;50x18'
    ATLAS_PROBE_PREFIX_KEYS=('/meta' + [char]13 + [char]13)
    ATLAS_PROBE_KEYS='q'
}
Require ($resized.Code -eq 0) 'Interactive help failed during resize'
$transcript = [IO.File]::ReadAllText($capture, $utf8)
Require ($transcript.Contains('meta') -and $transcript.Contains('Page')) 'Help state was lost during resize'

$capture = Join-Path $artifacts 'progress-resize.vt'
$fixture = Join-Path $Source 'tests/fixtures/resize_ui.lua'
$resized = Run $Probe ('"' + $capture + '" 80 24 "' + $AtlasExecutable + '" run "' + $fixture + '"') @{
    ATLAS_PROBE_RESIZES='200x50;50x18;120x32;80x24'
    ATLAS_PROBE_KEYS=$null
    ATLAS_PROBE_PREFIX_KEYS=$null
}
Require ($resized.Code -eq 0) 'Progress failed during resize'
$transcript = [IO.File]::ReadAllText($capture, $utf8)
foreach ($size in '80x24','200x50','50x18','120x32') {
    Require ($transcript.Contains('SIZE=' + $size)) ('Terminal size was stale: ' + $size)
}
Require ($transcript.Contains('RESIZE_OK')) 'Resize fixture did not finish cleanly'
foreach ($term in 'ansi','xterm-256color') {
    $result = Run $AtlasExecutable '--help --color=always' @{TERM=$term; WT_SESSION=$null; COLORTERM=$null}
    Require ($result.Code -eq 0 -and -not $result.Out.Contains(';2;')) 'Color depth fallback failed'
    if ($term -eq 'ansi') { Require (-not $result.Out.Contains(';5;')) 'Basic ANSI used indexed color' }
    else { Require ($result.Out.Contains(';5;')) '256-color fallback was not selected' }
}
$commands = $metadata.Out | ConvertFrom-Json
Require ($metadata.Code -eq 0 -and $commands[0].name -eq 'metadata' -and $commands[0].category -eq 'Development') 'Lua metadata/alias was not registered'
$plain = Run $AtlasExecutable '--help --plain --color=always'
Require (-not $plain.Out.Contains([char]27)) 'Plain overrides forced color'
foreach ($mode in '', '--plain', '--raw', '--quiet') {
    $result = Run $AtlasExecutable ("search integration-query $mode")
    Require ($result.Code -eq 0 -and -not $result.Out.Contains([char]27) -and -not $result.Err.Contains([char]27)) 'Pipe contains escapes'
    Require (-not $result.Out.Contains('Search') -and -not $result.Err.Contains('Searching')) 'Pipe contains decoration'
}
$json = Run $AtlasExecutable 'search structured-query --json --color=always'
Require ($json.Code -eq 0 -and -not $json.Out.Contains([char]27)) 'JSON contains escapes'
$null = $json.Out | ConvertFrom-Json

foreach ($name in 'no-color', 'ctrl-c', 'cmd', 'powershell') {
    $capture = Join-Path $artifacts "$name.vt"
    $environment = @{}
    $commandLine = '"' + $capture + '" 80 30 "' + $AtlasExecutable + '" --help'
    if ($name -eq 'no-color') { $environment['NO_COLOR'] = '1' }
    if ($name -eq 'ctrl-c') {
        $environment['ATLAS_PROBE_KEYS'] = [string][char]3
        $commandLine = '"' + $capture + '" 80 30 "' + $AtlasExecutable + '" help'
    }
    if ($name -eq 'cmd') { $commandLine = '"' + $capture + '" 80 30 "' + $env:ComSpec + '" /d /c ' + $AtlasExecutable + ' --help' }
    if ($name -eq 'powershell') {
        $shell = Join-Path $PSHOME 'powershell.exe'
        $commandLine = '"' + $capture + '" 80 30 "' + $shell + '" -NoProfile -Command "& ''' + $AtlasExecutable + ''' --help"'
    }
    $result = Run $Probe $commandLine $environment
    Require ($result.Code -eq 0) ("Console failed: $name " + $result.Out + $result.Err)
    if ($name -eq 'no-color') {
        $captured = [IO.File]::ReadAllText($capture)
        Require (-not ($captured -match ([string][char]27 + '\[(?:\d+;)*(?:38|48|3[0-7]|9[0-7])(?:;\d+)*m'))) 'NO_COLOR emitted chromatic ANSI'
    }
}
foreach ($arguments in 'theme --json', 'theme preview custom --json', '--help --json') {
    $result = Run $AtlasExecutable $arguments
    Require ($result.Code -eq 0 -and -not $result.Out.Contains([char]27)) 'JSON view failed'
    $null = $result.Out | ConvertFrom-Json
}
$fallbackRoot = Join-Path $artifacts 'fallback-profile'
$fallbackAtlas = Join-Path $fallbackRoot '.atlas'
$null = New-Item -ItemType Directory -Force (Join-Path $fallbackAtlas 'themes')
$cases = @(
    @{Name='missing-theme'; Config='atlas.theme="does-not-exist"'},
    @{Name='broken-config'; Config='atlas.theme = {'},
    @{Name='replaced-api'; Config='atlas = nil'},
    @{Name='missing-ascii'; Config='atlas.ui={art={type="ascii",source="missing.txt"}}'},
    @{Name='missing-image'; Config='atlas.ui={art={type="image",source="missing.png"}}'},
    @{Name='bad-tagline'; Config='atlas.ui={tagline=42}'},
    @{Name='bad-identity'; Config='atlas.ui={identity={name=42,version={}}}'},
    @{Name='disabled-art'; Config='atlas.ui={art=false}'}
)
[IO.File]::WriteAllText((Join-Path $fallbackAtlas 'config.lua'),
    'for i=1,26 do atlas.command("test_"..i,function() end) end', $utf8)
$capture = Join-Path $artifacts 'many-commands.vt'
$paged = Run $Probe ('"' + $capture + '" 80 30 "' + $AtlasExecutable + '" help') @{
    USERPROFILE=$fallbackRoot; ATLAS_PROBE_KEYS=([string][char]27 + '[Cq')
}
Require ($paged.Code -eq 0) 'Paged help failed'
$transcript = [IO.File]::ReadAllText($capture, $utf8)
Require ($transcript.Contains('Page 2 / 4')) 'Right arrow did not change help page'
foreach ($case in $cases) {
    [IO.File]::WriteAllText((Join-Path $fallbackAtlas 'config.lua'), $case.Config, $utf8)
    $result = Run $AtlasExecutable '--help --color=always' @{USERPROFILE=$fallbackRoot}
    Require ($result.Code -eq 0 -and $result.Out.Contains('Global options')) ('Fallback failed: ' + $case.Name)
    if ($case.Name -ne 'disabled-art') { Require ($result.Err.Length -gt 0) 'Broken presentation did not warn' }
    $version = Run $AtlasExecutable '--version' @{USERPROFILE=$fallbackRoot}
    Require ($version.Code -eq 0 -and $version.Err -eq '') 'Version unnecessarily evaluated configuration'
}
[IO.File]::WriteAllText((Join-Path $fallbackAtlas 'themes/broken.lua'), 'return { styles = {', $utf8)
[IO.File]::WriteAllText((Join-Path $fallbackAtlas 'config.lua'), 'atlas.theme="broken"', $utf8)
$result = Run $AtlasExecutable '--help --color=always' @{USERPROFILE=$fallbackRoot}
Require ($result.Code -eq 0 -and $result.Err.Length -gt 0) 'Syntax-error theme blocked help'

Add-Type -AssemblyName System.Drawing
$image = [Drawing.Bitmap]::new(12,24)
try {
    for ($y=0; $y -lt 24; $y++) { for ($x=0; $x -lt 12; $x++) {
        $image.SetPixel($x,$y,[Drawing.Color]::FromArgb(255, $x*20, $y*10, 150))
    } }
    $image.Save((Join-Path $fallbackAtlas 'sample.png'), [Drawing.Imaging.ImageFormat]::Png)
} finally { $image.Dispose() }
[IO.File]::WriteAllText((Join-Path $fallbackAtlas 'config.lua'),
    'atlas.ui={art={type="image",source="sample.png",size="auto"}}', $utf8)
$imageResult = Run $AtlasExecutable '--color=always' @{USERPROFILE=$fallbackRoot; COLUMNS='80'; LINES='32'}
Require ($imageResult.Code -eq 0 -and $imageResult.Err -eq '' -and $imageResult.Out.Contains([char]0x2580)) 'Auto-sized image half-block backend failed'
foreach ($dimensions in @(@{W=50; H=18}, @{W=60; H=24}, @{W=60; H=30}, @{W=80; H=30}, @{W=100; H=30})) {
    $narrow = Run $AtlasExecutable '--color=always' @{
        USERPROFILE=$fallbackRoot; COLUMNS=[string]$dimensions.W; LINES=[string]$dimensions.H
    }
    Require ($narrow.Code -eq 0 -and $narrow.Err -eq '' -and $narrow.Out.Contains([char]0x2580)) `
        ('Narrow home omitted configured image: ' + $dimensions.W + 'x' + $dimensions.H)
    $plain = Strip $narrow.Out
    foreach ($line in $plain.Split([char]10)) {
        Require ((Cell-Width $line) -le $dimensions.W) 'Stacked image or content overflowed the terminal'
    }
    $imageRows = @($plain.Split([char]10) | Where-Object { $_.Contains([char]0x2580) })
    Require ($imageRows.Count -le 12) 'Stacked auto-sized art dominates the narrow home'
    foreach ($row in $imageRows) {
        Require ($row.Trim().Trim([char]0x2580).Trim().Length -eq 0) `
            'Image should be above the content rather than squeezed into a narrow side column'
    }
}
$manualConfig = 'atlas.ui={art={type="image",source="sample.png",width=20,height=6}}'
[IO.File]::WriteAllText((Join-Path $fallbackAtlas 'config.lua'), $manualConfig, $utf8)
$manualImage = Run $AtlasExecutable '--color=always' @{USERPROFILE=$fallbackRoot; COLUMNS='80'; LINES='32'}
$manualLines = @((Strip $manualImage.Out) -split "`n" | Where-Object { $_.Contains([char]0x2580) })
$manualRuns = foreach ($line in $manualLines) {
    $text = $line.TrimStart(); $length = 0
    while ($length -lt $text.Length -and $text[$length] -eq [char]0x2580) { $length++ }
    if ($length) { $length }
}
Require ($manualImage.Code -eq 0 -and $manualLines.Count -eq 6 -and
    ($manualRuns | Measure-Object -Maximum).Maximum -eq 20) 'Manual image width and height were not respected'
$imagePipe = Run $AtlasExecutable '--plain' @{USERPROFILE=$fallbackRoot}
Require ($imagePipe.Code -eq 0 -and -not $imagePipe.Out.Contains([char]0x2580)) 'Image loaded in plain mode'
[IO.File]::WriteAllText((Join-Path $artifacts 'image-80.ansi.txt'), $imageResult.Out, $utf8)
[IO.File]::WriteAllText((Join-Path $fallbackAtlas 'config.lua'), @'
atlas.ui = {
    art = false,
    home = {
        show_default_actions = false,
        actions_title = "Launch",
        facts = { { label = "Editor", value = "Code" } },
        actions = { { command = "atlas projects", description = "Browse projects" } }
    }
}
'@, $utf8)
$homeResult = Run $AtlasExecutable '--color=always' @{USERPROFILE=$fallbackRoot; COLUMNS='100'; LINES='32'}
$homePlain = Strip $homeResult.Out
Require ($homeResult.Code -eq 0 -and $homeResult.Err -eq '' -and $homePlain.Contains('Editor') -and
    $homePlain.Contains('Launch') -and $homePlain.Contains('atlas projects') -and
    -not $homePlain.Contains('atlas help            Explore')) 'Configurable home content contract failed'
$capture = Join-Path $artifacts 'spinner-cancel.vt'
$cancelled = Run $Probe ('"' + $capture + '" 80 30 "' + $AtlasExecutable + '" activity') @{
    ATLAS_PROBE_KEYS=[string][char]3
}
Require ($cancelled.Code -eq 1) ('Cancelled process did not unwind: ' + $cancelled.Out + $cancelled.Err)
$transcript = [IO.File]::ReadAllText($capture, $utf8)
Require ($transcript.Contains('cancelled')) 'Cancellation was not reported'
'UI contracts passed: widths, Unicode, Lua metadata, pipes, ConPTY, help input, NO_COLOR, PowerShell, cmd, theme/art fallback and image decoding.'
