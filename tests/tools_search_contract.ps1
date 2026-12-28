param([string]$AtlasExecutable, [string]$Helper, [string]$Work)
$ErrorActionPreference = 'Stop'
$Work = [IO.Path]::GetFullPath($Work)
$Helper = [IO.Path]::GetFullPath($Helper)
$testRoot = Join-Path $Work ('tools-search-' + [guid]::NewGuid().ToString('N'))
try {
$profileRoot = Join-Path $testRoot 'profile'
$atlasDir = Join-Path $profileRoot '.atlas'
$toolsDir = Join-Path $testRoot ('tools space ' + [char]0x00e7 + [char]0x00e3)
$packageDir = Join-Path $toolsDir 'package'
$deepDir = Join-Path $packageDir 'too-deep'
$null = New-Item -ItemType Directory -Path $atlasDir,$packageDir,$deepDir
Copy-Item -LiteralPath $Helper -Destination (Join-Path $packageDir 'fixture-tool.exe')
Copy-Item -LiteralPath $Helper -Destination (Join-Path $packageDir 'Everything.exe')
Copy-Item -LiteralPath $Helper -Destination (Join-Path $toolsDir 'duplicate.exe')
Copy-Item -LiteralPath $Helper -Destination (Join-Path $packageDir 'duplicate.exe')
Copy-Item -LiteralPath $Helper -Destination (Join-Path $deepDir 'not-discovered.exe')
Copy-Item -LiteralPath $Helper -Destination (Join-Path $packageDir 'fixture.dotted.exe')
$utf8 = [Text.UTF8Encoding]::new($false)
$config = 'atlas.tools_dir = [[' + $toolsDir + ']]' + [Environment]::NewLine +
    'atlas.tools = { custom = [[' + $Helper + ']], missing = [[' + (Join-Path $testRoot 'missing.exe') + ']] }' + [Environment]::NewLine
[IO.File]::WriteAllText((Join-Path $atlasDir 'config.lua'), $config, $utf8)

function Invoke-Atlas([string[]]$Arguments, [string]$Index = 'healthy') {
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $AtlasExecutable
    $start.Arguments = $Arguments -join ' '
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.StandardOutputEncoding = $utf8
    $start.StandardErrorEncoding = $utf8
    $start.EnvironmentVariables['USERPROFILE'] = $profileRoot
    $start.EnvironmentVariables['ATLAS_ES'] = $Helper
    $start.EnvironmentVariables['ATLAS_TEST_INDEX'] = $Index
    $start.EnvironmentVariables['ATLAS_TEST_BACKEND_MARKER'] = (Join-Path $testRoot 'backend.started')
    $start.EnvironmentVariables['ATLAS_TEST_REQUIRE_BACKEND'] =
        $(if ($Arguments -contains 'ipc-autostart-query') { '1' } else { '0' })
    $start.EnvironmentVariables.Remove('ATLAS_TOOLS')
    $process = [Diagnostics.Process]::Start($start)
    try {
        $out = $process.StandardOutput.ReadToEndAsync()
        $err = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(15000)) { $process.Kill(); throw 'Atlas timed out' }
        return @{ Code = $process.ExitCode; Out = $out.Result; Err = $err.Result }
    } finally { $process.Dispose() }
}

function Require($Condition, [string]$Message) { if (-not $Condition) { throw $Message } }

$list = Invoke-Atlas @('tools', '--json')
Require ($list.Code -eq 0) $list.Err
$records = $list.Out | ConvertFrom-Json
$nested = @($records | Where-Object name -eq 'fixture-tool')
Require ($nested.Count -eq 1 -and $nested[0].path -eq (Join-Path $packageDir 'fixture-tool.exe')) 'Nested executable path was lost'
Require ((@($records | Where-Object name -eq 'custom'))[0].path -eq $Helper) 'Configured executable missing'
Require ((@($records | Where-Object name -eq 'missing'))[0].status -eq 'missing') 'Missing configuration not reported'
Require ((@($records | Where-Object name -eq 'duplicate'))[0].status -eq 'ambiguous') 'Duplicate executable incorrectly resolved'
Require (@($records | Where-Object name -eq 'not-discovered').Count -eq 0) 'Discovery exceeded resolution depth'
Require ((@($records | Where-Object name -eq 'es'))[0].path -eq $Helper) 'Environment override ignored'
Require ((@($records | Where-Object name -eq 'fixture.dotted'))[0].status -eq 'found') 'Dotted executable name was not resolved'
$alias = Invoke-Atlas @('tool', '--json')
Require ($alias.Out -eq $list.Out -and $alias.Code -eq 0) 'tool alias differs from tools'
$plain = Invoke-Atlas @('tools', '--plain')
Require ($plain.Code -eq 0 -and $plain.Out.Contains($packageDir) -and -not $plain.Out.Contains([char]27)) 'Plain inventory lost full paths or included ANSI'
$single = Invoke-Atlas @('tool', 'fixture-tool')
Require ($single.Code -eq 0 -and $single.Out.Trim() -eq $nested[0].path) 'Single-tool lookup changed'

foreach ($mode in @('--plain', '--json', '--color=always')) {
    $failure = Invoke-Atlas @('search', 'ipc-error-query', $mode)
    Require ($failure.Code -eq 8 -and $failure.Err.Contains('Everything is not running')) 'Missing backend diagnostic/exit code lost'
    Require (-not $failure.Out.Contains('Error 8:') -and $failure.Err.Contains('Error 8:')) 'ES error polluted stdout or disappeared'
}
$invalid = Invoke-Atlas @('search', 'invalid-option-query', '--json')
Require ($invalid.Code -eq 6 -and $invalid.Out -eq '' -and $invalid.Err.Contains('Unknown switch')) 'External stderr was hidden'
$raw = Invoke-Atlas @('search', 'ipc-error-query', '--raw')
Require ($raw.Code -eq 8 -and $raw.Out.Contains('Error 8:')) 'Raw mode did not preserve tool output'
$json = Invoke-Atlas @('search', 'structured-query', '--json')
Require ($json.Code -eq 0) $json.Err
$items = $json.Out | ConvertFrom-Json
Require ($items[0].modified -eq 1788488092 -and $items[0].size -eq 18841) 'FILETIME/date or numeric size parsing failed'
Require ($items[1].size -eq $null -and $items[1].mode -eq 'd-----') 'Directory metadata changed'
$unicodeName = 'a' + [char]0x00e7 + [char]0x00e3 + 'o, com espa' + [char]0x00e7 + 'o.txt'
Require ($items[2].name -eq $unicodeName -and $items[2].modified -eq $null) 'CSV Unicode/comma or absent date parsing failed'
$empty = Invoke-Atlas @('search', 'empty-query', '--json')
Require ($empty.Code -eq 0 -and ($empty.Out -replace '\s', '') -eq '[]') 'Empty search did not return an empty JSON array'
foreach ($mode in @('--plain', '--json', '--color=always', '--quiet')) {
    $noIndex = Invoke-Atlas @('search', 'empty-query', $mode) 'empty'
    Require ($noIndex.Code -eq 1 -and $noIndex.Err.Contains('its index is empty')) 'Empty index was reported as a successful search'
    Require (-not $noIndex.Out.Contains('results') -and -not $noIndex.Out.Contains('index')) 'Index failure polluted stdout'
    $noMatch = Invoke-Atlas @('search', 'empty-query', $mode)
    Require ($noMatch.Code -eq 0 -and $noMatch.Err -eq '') 'No matches in a populated index became an error'
}
foreach ($instance in @(@('-instance','empty'), @('/instance','empty'), @('-instance=empty'), @('/INSTANCE=empty'))) {
    $named = Invoke-Atlas (@('search', 'empty-query', '--json') + $instance)
    Require ($named.Code -eq 1 -and $named.Err.Contains('its index is empty')) 'Index check queried the wrong Everything instance'
}
$probeFailure = Invoke-Atlas @('search', 'empty-query', '--json') 'unavailable'
Require ($probeFailure.Code -eq 1 -and $probeFailure.Err.Contains('Could not check')) 'Probe failure was mistaken for a healthy index'
$badCount = Invoke-Atlas @('search', 'empty-query', '--json') 'malformed'
Require ($badCount.Code -eq 1 -and $badCount.Err.Contains('invalid index count')) 'Malformed index count accepted'
$rawEmpty = Invoke-Atlas @('search', 'empty-query', '--raw') 'empty'
Require ($rawEmpty.Code -eq 0 -and $rawEmpty.Out -eq '' -and $rawEmpty.Err -eq '') 'Raw mode must not run index diagnostics'
$noProbe = Invoke-Atlas @('search', 'structured-query', '--json') 'unavailable'
Require ($noProbe.Code -eq 0) 'Successful search ran an unnecessary index probe'
$noProbePlain = Invoke-Atlas @('search', 'large-plain-query', '--plain') 'unavailable'
Require ($noProbePlain.Code -eq 0) 'Successful plain search ran an unnecessary index probe'
$marker = Join-Path $testRoot 'backend.started'
if (Test-Path -LiteralPath $marker) { Remove-Item -LiteralPath $marker }
$autoStart = Invoke-Atlas @('search', 'ipc-autostart-query', '--json')
Require ($autoStart.Code -eq 0 -and (Test-Path -LiteralPath $marker)) ('Everything was not started on demand: ' + $autoStart.Err)
$autoItem = @($autoStart.Out | ConvertFrom-Json)[0]
Require ($autoItem.path -eq 'D:\started.txt') 'Root path was not normalized after automatic startup'
Remove-Item -LiteralPath $marker
$autoRaw = Invoke-Atlas @('search', 'ipc-autostart-query', '--raw')
Require ($autoRaw.Code -eq 0 -and $autoRaw.Out.Contains('D:\started.txt') -and -not $autoRaw.Out.Contains('Error 8')) 'Raw search did not start Everything before forwarding output'
$status = Invoke-Atlas @('search', '--status', '--json')
Require ($status.Code -eq 0) $status.Err
$health = $status.Out | ConvertFrom-Json
Require ($health.ready -and $health.es.status -eq 'found' -and $health.application.status -eq 'running' -and
    $health.index.status -eq 'ready' -and $health.index.items -eq 12345) 'Search status is incomplete'
$large = Invoke-Atlas @('search', 'large-plain-query')
$lines = @($large.Out.TrimEnd() -split '\r?\n')
Require ($large.Code -eq 0 -and $lines.Count -eq 2000 -and $lines[-1].EndsWith('file1999.txt')) 'Streaming dropped results at a pipe chunk boundary'
Require ($large.Out.Contains([char]0x00e7) -and -not $large.Out.Contains([char]27)) 'Streaming changed Unicode or added ANSI'
Write-Output 'Tools inventory and search contracts passed'
}
finally {
    if (Test-Path -LiteralPath $testRoot) { Remove-Item -LiteralPath $testRoot -Recurse -Force }
}
