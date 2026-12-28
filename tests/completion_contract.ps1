param([string]$AtlasExecutable, [string]$Work)
$ErrorActionPreference = 'Stop'
$utf8 = [Text.UTF8Encoding]::new($false)
$root = Join-Path ([IO.Path]::GetFullPath($Work)) ('completion-' + [guid]::NewGuid().ToString('N'))
try {
$profile = Join-Path $root 'profile'
$atlas = Join-Path $profile '.atlas'
$commands = Join-Path $atlas 'commands'
$themes = Join-Path $atlas 'themes'
$browse = Join-Path $root 'browse'
$null = New-Item -ItemType Directory -Path $commands,$themes,$browse,(Join-Path $browse 'folder'),(Join-Path $browse 'empty')
[IO.File]::WriteAllText((Join-Path $themes 'moon.lua'), 'return {name="Moon"}', $utf8)
[IO.File]::WriteAllText((Join-Path $browse 'alpha.txt'), 'a', $utf8)
[IO.File]::WriteAllText((Join-Path $browse 'folder/beta.txt'), 'b', $utf8)
[IO.File]::WriteAllText((Join-Path $commands 'dynamic.lua'), @'
atlas.completion.register("flavors", function()
  return {{value="vanilla",description="Light",kind="value"},{value="violet",description="Purple",kind="value"}}
end)
atlas.command({name="dessert",description="Choose dessert",arguments={{name="flavor",completion="flavors"}},run=function() end})
atlas.command({name="build",description="Build profile",arguments={{name="profile",completion={"debug","release"}}},run=function() end})
atlas.command({
  name="custom",
  description="Custom option parser",
  options={{name="--force",description="Force it"},{name="--mode",value_name="value",completion={"fast","safe"}}},
  run=function(args)
    return (#args == 3 and args[1] == "--force" and args[2] == "--mode" and args[3] == "fast") and 0 or 9
  end
})
atlas.completion.register("broken-provider", function() error("provider failed") end)
atlas.command({name="fragile",arguments={{name="value",completion="broken-provider"}},run=function() end})
'@, $utf8)
[IO.File]::WriteAllText((Join-Path $commands 'broken.lua'), 'error("broken fixture")', $utf8)

function Run([string[]]$Arguments, [string]$Directory = $root) {
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = [IO.Path]::GetFullPath($AtlasExecutable)
    $start.Arguments = (($Arguments | ForEach-Object { '"' + $_.Replace('"','\"') + '"' }) -join ' ')
    $start.WorkingDirectory = $Directory
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.StandardOutputEncoding = $utf8
    $start.StandardErrorEncoding = $utf8
    $start.EnvironmentVariables['USERPROFILE'] = $profile
    $process = [Diagnostics.Process]::Start($start)
    try {
        $out = $process.StandardOutput.ReadToEndAsync(); $err = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(10000)) { $process.Kill(); throw 'completion timed out' }
        return @{Code=$process.ExitCode;Out=$out.Result;Err=$err.Result}
    } finally { $process.Dispose() }
}
function Need($Condition, [string]$Message) { if (-not $Condition) { throw $Message } }
function Complete([string]$Line) {
    $result = Run @('__complete','json',$Line)
    Need ($result.Code -eq 0 -and $result.Err -eq '' -and -not $result.Out.Contains([char]27)) 'machine endpoint emitted diagnostics'
    return @($result.Out | ConvertFrom-Json)
}

$rootItems = Complete 'atlas sear'
Need ($rootItems.value -contains 'search') 'registry root completion changed'
Need ((Complete 'atlas search --').value -contains '--here') 'command option metadata missing'
Need ((Complete 'atlas search -').value -contains '-h') 'short option metadata missing'
Need ((Complete 'atlas --color a').value -contains 'auto') 'global value completion missing'
Need ((Complete 'atlas theme set m').value -contains 'moon') 'theme provider did not inspect actual files'
Need ((Complete 'atlas dess').value -contains 'dessert') 'Lua command missing after a broken neighboring plugin'
Need ((Complete 'atlas dessert v').value -contains 'vanilla') 'Lua dynamic provider missing'
Need ((Complete 'atlas build d').value -contains 'debug') 'Lua static completion missing'
Need ((Complete 'atlas custom -').value -contains '-f') 'automatic Lua short option missing from completion'
Need ((Complete 'atlas fragile x').Count -eq 0) 'broken Lua provider leaked an error or suggestions'
Need ((Complete 'atlas open "bro').value -contains 'browse\') 'incomplete quoted path was not completed'

$snapshot = Run @('__complete','snapshot','cache')
Need ($snapshot.Code -eq 0 -and $snapshot.Err -eq '' -and
    $snapshot.Out.Contains("atlas search `t") -and $snapshot.Out.Contains("atlas theme set `t")) `
    'registry-derived predictive completion snapshot is incomplete'

$files = Run @('search','-hf','-n2','--plain') $browse
Need ($files.Code -eq 0 -and $files.Out.Contains('alpha.txt') -and $files.Out.Contains('beta.txt') -and -not $files.Out.Contains('\empty')) 'grouped search flags or files-only tree failed'
$directories = Run @('search','-hD','-d1','-n2','--plain') $browse
Need ($directories.Code -eq 0 -and $directories.Out.Contains('\folder')) 'grouped directory/depth flags failed'
Remove-Item -LiteralPath (Join-Path $commands 'broken.lua')
$custom = Run @('custom','-fmfast')
Need ($custom.Code -eq 0) 'Lua command did not receive centrally normalized grouped options'

$env:PATH = ([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($AtlasExecutable))) + ';' + $env:PATH
$env:USERPROFILE = $profile
$script = (Run @('completion','powershell')).Out
Invoke-Expression $script
$tab = TabExpansion2 'atlas dess' 10
Need ($tab.CompletionMatches.CompletionText -contains 'dessert') 'PowerShell Register-ArgumentCompleter adapter failed'
$middle = TabExpansion2 'atlas dessert v trailing' 15
Need ($middle.CompletionMatches.CompletionText -contains 'vanilla') 'PowerShell cursor-in-the-middle completion failed'

[IO.File]::WriteAllText((Join-Path $atlas 'config.lua'), 'atlas = nil', $utf8)
Need ((Complete 'atlas sear').value -contains 'search') 'broken config suppressed built-in completion'

Write-Output 'Completion engine, Lua providers, grouped flags and PowerShell adapter passed'
}
finally {
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
