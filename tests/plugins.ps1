param([string]$Atlas)
$ErrorActionPreference = 'Stop'
$root = Join-Path (Split-Path $Atlas) ('plugins-' + [guid]::NewGuid().ToString('N'))
$env:USERPROFILE = $root
$env:APPDATA = Join-Path $root 'AppData'
$base = Join-Path $root '.atlas'
$source = Join-Path (Split-Path $PSScriptRoot) 'scripts'
function Invoke-AtlasCheck([int]$Expected, [string[]]$Arguments) {
    $ErrorActionPreference = 'Continue'
    $out = & $Atlas @Arguments 2>"$root/stderr.txt"
    if ($LASTEXITCODE -ne $Expected) {
        throw "$Arguments returned $LASTEXITCODE. $(Get-Content -LiteralPath "$root/stderr.txt" -Raw)"
    }
    if ((Get-Content -LiteralPath "$root/stderr.txt" -Raw) -match 'Lua command .* failed') { throw "Lua failed for $Arguments" }
    return $out
}
try {
    $null = New-Item -ItemType Directory -Path "$base/tools","$root/Music/Sample album"
    Copy-Item -LiteralPath "$source/plugins","$source/commands" -Destination $base -Recurse
    Copy-Item -LiteralPath "$PSScriptRoot/fixtures/plugins.lua" -Destination "$base/config.lua"
    foreach ($name in 'agy','yt-dlp','ffmpeg','ffprobe') {
        [IO.File]::WriteAllText("$base/tools/$name.exe", '')
    }
    $diag = Invoke-AtlasCheck 0 @('doctor','--json') | ConvertFrom-Json
    if ($diag.issues.Count) { throw 'Plugins failed to load' }
    Invoke-AtlasCheck 17 @('agy','--','--version')
    foreach ($value in 'invalid','0','51','2.5') {
        Invoke-AtlasCheck 2 @('dl','search','example','--limit',$value)
    }
    Invoke-AtlasCheck 2 @('dl','-s','example','--page','0')
    $page = Invoke-AtlasCheck 0 @('ytdl','search','two','words','-L','2','-G','2','--json') | ConvertFrom-Json
    if ($page.Count -ne 2 -or $page[0].title -ne 'Item 3') { throw 'Incorrect search page' }
    $out = Invoke-AtlasCheck 0 @('dl','https://youtu.be/example','-f','ogg','-i','1,3','--json') | ConvertFrom-Json
    if ($out.files[0] -ne 'sample.ogg') { throw 'Streamed filename was lost' }
    $out = Invoke-AtlasCheck 0 @('dl','https://youtu.be/example','--quality','720','--json') | ConvertFrom-Json
    if ($out.files[0] -ne 'sample.mp4') { throw 'Missing final filename' }
    if (Test-Path -LiteralPath "$base/plugins/download/download.ini") { throw 'Read-only calls wrote preferences' }
    $null = Invoke-AtlasCheck 0 @('dl','config','set','thumbnail','off','--json')
    $settings = Invoke-AtlasCheck 0 @('dl','config','--json') | ConvertFrom-Json
    if ($settings.thumbnail -ne $false) { throw 'Boolean setting was lost' }
    $ini = "$base/plugins/download/download.ini"
    [IO.File]::WriteAllText($ini, '[download]' + [Environment]::NewLine + 'mode = invalid')
    $before = (Get-FileHash -LiteralPath $ini).Hash
    Invoke-AtlasCheck 1 @('dl','config','set','thumbnail','on')
    if ((Get-FileHash -LiteralPath $ini).Hash -ne $before) { throw 'Malformed config was overwritten' }
    $track = "$root/Music/Sample album/track one.mp3"
    [IO.File]::WriteAllText($track, '')
    $paths = Invoke-AtlasCheck 0 @('play','track','one','--json') | ConvertFrom-Json
    if (@($paths)[0] -ne [IO.Path]::GetFullPath($track)) { throw 'Offline library search failed' }
    Invoke-AtlasCheck 1 @('kew','playlist','add','unknown',$track)
    Invoke-AtlasCheck 1 @('kew','playlist','create','NUL',$track)
    $list = Invoke-AtlasCheck 0 @('kew','playlist','create','sample',$track,'--json') | ConvertFrom-Json
    $hash = (Get-FileHash -LiteralPath $list).Hash
    Invoke-AtlasCheck 1 @('kew','playlist','create','sample',$track)
    Invoke-AtlasCheck 1 @('kew','playlist','add','sample')
    if ((Get-FileHash -LiteralPath $list).Hash -ne $hash) { throw 'A failed operation changed the playlist' }
    if (Test-Path -LiteralPath "$base/plugins/kew/kew.ini") { throw 'Search wrote player settings' }
} finally {
    if ((Split-Path $root) -eq (Split-Path $Atlas) -and (Split-Path $root -Leaf) -match '^plugins-[0-9a-f]{32}$') {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
