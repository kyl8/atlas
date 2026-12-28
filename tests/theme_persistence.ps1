param(
    [Parameter(Mandatory=$true)][string]$AtlasExecutable,
    [Parameter(Mandatory=$true)][string]$Work
)

$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetFullPath($Work)) 'theme-persistence-profile'
$atlasDir = Join-Path $root '.atlas'
$config = Join-Path $atlasDir 'config.lua'
$utf8 = [Text.UTF8Encoding]::new($false)

if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
[IO.Directory]::CreateDirectory($atlasDir) | Out-Null
[IO.File]::WriteAllText($config, @'
atlas.theme = "old-theme"
atlas.ui.tagline = "preserve me"
'@, $utf8)

$stream = [IO.File]::Open($config, [IO.FileMode]::Open, [IO.FileAccess]::Read,
                          [IO.FileShare]::ReadWrite)
try {
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = [IO.Path]::GetFullPath($AtlasExecutable)
    $start.Arguments = 'theme set default --plain'
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.EnvironmentVariables['USERPROFILE'] = $root
    $process = [Diagnostics.Process]::Start($start)
    try {
        $stdout = $process.StandardOutput.ReadToEnd()
        $stderr = $process.StandardError.ReadToEnd()
        if (-not $process.WaitForExit(10000)) { $process.Kill(); throw 'theme set timed out' }
        if ($process.ExitCode -ne 0) { throw "theme set failed: $stdout$stderr" }
    } finally { $process.Dispose() }
} finally { $stream.Dispose() }

$saved = [IO.File]::ReadAllText($config, $utf8)
if (-not $saved.Contains('atlas.theme = "default"') -or
    -not $saved.Contains('atlas.ui.tagline = "preserve me"')) {
    throw "theme persistence changed unrelated config: $saved"
}

Remove-Item -LiteralPath $root -Recurse -Force
Write-Output 'Theme persistence survives a config file opened without delete sharing'
