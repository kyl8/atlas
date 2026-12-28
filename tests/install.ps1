# Run in a fresh PowerShell process with the release archive as the argument.
param([Parameter(Mandatory)][string]$Zip)
$ErrorActionPreference = 'Stop'
$installer = Join-Path (Split-Path $PSScriptRoot) 'install.ps1'
$root = Join-Path ([IO.Path]::GetTempPath()) ('Atlas install ' + [guid]::NewGuid().ToString('N'))
$env:USERPROFILE = $root
$env:LOCALAPPDATA = Join-Path $root 'local'
$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
$profileFile = Join-Path $root 'Documents\WindowsPowerShell\profile.ps1'
$config = Join-Path $root '.atlas\config.lua'
$null = New-Item -ItemType Directory -Path (Split-Path $profileFile),(Split-Path $config)
[IO.File]::WriteAllText($profileFile, '# existing profile', [Text.Encoding]::Unicode)
[IO.File]::WriteAllText($config, 'atlas.theme="cute"')
Push-Location
try {
    . $installer -Archive $Zip -SessionOnly
    $diag = atlas doctor --json | ConvertFrom-Json
    if ($diag.issues.Count -ne 0) { throw 'Packaged plugins did not load' }
    if ((atlas ytdl providers --json | ConvertFrom-Json) -notcontains 'youtube') { throw 'Missing download plugin' }
    if ((atlas kew path --json | ConvertFrom-Json) -notlike '*/Music') { throw 'Missing Kew plugin' }
    $customFile = Join-Path $root '.atlas\plugins\download\config.lua'
    [IO.File]::AppendAllText($customFile, [Environment]::NewLine + '-- local changes')
    $customHash = (Get-FileHash -LiteralPath $customFile).Hash
    $path = $env:Path
    $profileHash = (Get-FileHash -LiteralPath $profileFile).Hash
    . $installer -Archive $Zip -SessionOnly
    if ((Get-FileHash -LiteralPath $customFile).Hash -ne $customHash) { throw 'Custom plugin was replaced' }
    if ($userPath -cne [Environment]::GetEnvironmentVariable('Path', 'User') -or $path -cne $env:Path) {
        throw 'Repeated installation changed PATH'
    }
    if (!$env:ATLAS_POWERSHELL_EXE.StartsWith($env:LOCALAPPDATA) -or
        (Get-Command atlas.exe).Source -ne $env:ATLAS_POWERSHELL_EXE) { throw 'Wrong executable' }
    if ((Get-FileHash -LiteralPath $profileFile).Hash -ne $profileHash -or
        ![IO.File]::ReadAllText($profileFile).StartsWith('# existing profile') -or
        [IO.File]::ReadAllBytes($profileFile)[0] -ne 255) { throw 'Profile was duplicated or re-encoded' }
    if ([IO.File]::ReadAllText($config) -cne 'atlas.theme="cute"') { throw 'Config changed' }
    if ((TabExpansion2 'atlas doc' 9).CompletionMatches.CompletionText -notcontains 'doctor') { throw 'Tab completion failed' }
    $null = atlas project add $root --name example
    atlas cd example
    if ($LASTEXITCODE -ne 0 -or $PWD.Path -ne $root) { throw 'Shell navigation failed' }
    atlas completion uninstall powershell
    if ([IO.File]::ReadAllText($profileFile).Trim() -ne '# existing profile') { throw 'Profile cleanup failed' }
} finally {
    Pop-Location
    if ((Split-Path $root -Leaf) -match '^Atlas install [0-9a-f]{32}$' -and
        (Split-Path $root) -eq [IO.Path]::GetTempPath().TrimEnd('\')) {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
