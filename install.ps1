# Run in Windows PowerShell 5.1 or PowerShell 7. Re-running installs the current release.
param([string]$Archive, [switch]$SessionOnly)

& {
    $ErrorActionPreference = 'Stop'
    $version = '1.2.0'
    $sha256 = 'CC5CF7815BCA9D9DEACCA3D38E7F3657D170048F1FDE423E6EA6D57C227F4581'
    if ($env:OS -ne 'Windows_NT' -or -not [Environment]::Is64BitOperatingSystem) {
        throw 'Atlas requires 64-bit Windows.'
    }

    $root = Join-Path $env:LOCALAPPDATA 'Programs\Atlas'
    $target = Join-Path $root $version
    $bin = Join-Path $target 'bin'
    $exe = Join-Path $bin 'atlas.exe'
    $config = Join-Path $env:USERPROFILE '.atlas'
    $stage = Join-Path $root ([Guid]::NewGuid().ToString('N'))
    $oldProcessPath = $env:Path
    $oldUserPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    $pathChanged = $false
    $null = New-Item -ItemType Directory -Path $stage -Force
    try {
        $zip = Join-Path $stage 'atlas.zip'
        if ($Archive) {
            Copy-Item -LiteralPath $Archive -Destination $zip
        } else {
            $ProgressPreference = 'SilentlyContinue'
            $url = "https://github.com/kyl8/atlas/releases/download/v$version/atlas-$version-windows-x64.zip"
            Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $zip
        }
        if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ne $sha256) {
            throw 'Atlas download failed the SHA-256 check. Download the installer again.'
        }
        $package = Join-Path $stage 'package'
        Expand-Archive -LiteralPath $zip -DestinationPath $package
        if (Test-Path -LiteralPath $target) {
            foreach ($file in Get-ChildItem -LiteralPath $package -File -Recurse) {
                $installed = Join-Path $target $file.FullName.Substring($package.Length + 1)
                if (!(Test-Path -LiteralPath $installed -PathType Leaf) -or
                    (Get-FileHash -LiteralPath $installed).Hash -ne (Get-FileHash -LiteralPath $file.FullName).Hash) {
                    throw "Existing Atlas files differ in $target. Move that directory aside and retry."
                }
            }
        } else {
            [IO.Directory]::Move($package, $target)
        }
        if ((& $exe --version) -ne "atlas $version" -or $LASTEXITCODE) { throw 'Atlas version check failed.' }

        foreach ($folder in 'commands','plugins','themes','data','tools') {
            $null = New-Item -ItemType Directory -Force -Path (Join-Path $config $folder)
        }
        $bundle = Join-Path $target 'share\atlas'
        foreach ($name in 'project','agy','download','kew') {
            # Preserve local extensions as a unit, including intentionally disabled plugins.
            if ((Test-Path -LiteralPath "$config\commands\$name.lua") -or
                (Test-Path -LiteralPath "$config\plugins\$name.lua") -or
                (Test-Path -LiteralPath "$config\disabled-plugins\$name.lua")) { continue }
            if ($name -in 'project','agy') {
                [IO.File]::Copy("$bundle\commands\$name.lua", "$config\commands\$name.lua")
            } else {
                if (Test-Path -LiteralPath "$config\plugins\$name") { continue }
                Copy-Item -LiteralPath "$bundle\plugins\$name" -Destination "$config\plugins" -Recurse
                [IO.File]::Copy("$bundle\plugins\$name.lua", "$config\plugins\$name.lua")
            }
        }

        function Get-AtlasUpdatedPath([string]$Value) {
            $managed = '^' + [regex]::Escape($root) + '\\\d+\.\d+\.\d+\\bin\\?$'
            $others = @($Value -split ';' | Where-Object { $_ -and $_ -notmatch $managed })
            return (@($bin) + $others) -join ';'
        }
        $env:Path = Get-AtlasUpdatedPath $oldProcessPath
        $newUserPath = Get-AtlasUpdatedPath $oldUserPath
        if (!$SessionOnly -and $newUserPath -cne $oldUserPath) {
            [Environment]::SetEnvironmentVariable('Path', $newUserPath, 'User')
            $pathChanged = $true
        }
        & $exe --plain completion install powershell
        if ($LASTEXITCODE) { throw 'Could not install PowerShell completion.' }
        Write-Host "Atlas $version installed in $bin"
        Write-Host 'Run atlas doctor to check Everything, Lua and terminal support.'
    } catch {
        $env:Path = $oldProcessPath
        if ($pathChanged) { [Environment]::SetEnvironmentVariable('Path', $oldUserPath, 'User') }
        throw
    } finally {
        if ((Split-Path -Parent $stage) -eq $root -and (Split-Path -Leaf $stage) -match '^[0-9a-f]{32}$') {
            Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}
if ((Get-ExecutionPolicy) -in 'Restricted','AllSigned') {
    Write-Warning 'PowerShell policy blocks unsigned profiles. Atlas is on PATH, but Tab completion and atlas cd require a permitted profile.'
} else {
    . (Join-Path $env:USERPROFILE '.atlas\completion\atlas.ps1')
}
