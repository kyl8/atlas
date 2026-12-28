param([string]$Atlas, [string]$Helper, [string]$Probe)
$ErrorActionPreference = 'Stop'
$root = Join-Path (Split-Path $Atlas) ('profile-' + [guid]::NewGuid().ToString('N'))
$env:USERPROFILE = $root
$env:ATLAS_ES = $Helper
$env:CI = $null
$env:NO_COLOR = $null
$dir = Join-Path $root '.atlas'
$utf8 = [Text.UTF8Encoding]::new($false)
function Assert-AtlasResult($ok, $message) { if (!$ok) { throw $message } }
try {
    $null = New-Item -ItemType Directory -Path "$dir/plugins","$dir/data"
    [IO.File]::WriteAllText("$dir/config.lua", @'
local f = assert(io.open(os.getenv("USERPROFILE") .. "/calls", "a"))
f:write("x")
f:close()
atlas.completion.register("flavors", function() return {"original"} end)
'@, $utf8)
    [IO.File]::WriteAllText("$dir/plugins/a.lua", @'
atlas.command("ghost", function() end)
atlas.completion.register("flavors", function() return {"leaked"} end)
error("broken fixture")
'@, $utf8)
    [IO.File]::WriteAllText("$dir/plugins/b.lua", @'
atlas.command("partial", function() end)
atlas.command("zzconflict", function() end, {aliases={"search"}})
'@, $utf8)
    [IO.File]::WriteAllText("$dir/plugins/c.lua", @'
atlas.command("working", function() print("OK") end,
    {arguments={{name="choice", completion="flavors"}}})
'@, $utf8)
    $diag = & $Atlas doctor --json | ConvertFrom-Json
    Assert-AtlasResult ($LASTEXITCODE -eq 1 -and $diag.issues.Count -eq 2 -and $diag.everything.status -eq 'ready') 'Missing diagnostics'
    Assert-AtlasResult ([IO.File]::ReadAllText("$root/calls") -eq 'x') 'Config executed twice'
    $result = & $Atlas --quiet working
    Assert-AtlasResult ($LASTEXITCODE -eq 0 -and $result -eq 'OK') 'Broken plugin blocked valid command'
    $commands = & $Atlas --quiet --help --json | ConvertFrom-Json
    Assert-AtlasResult ($commands.name -notcontains 'ghost' -and $commands.name -notcontains 'partial') 'Partial registration leaked'
    $matches = & $Atlas __complete json 'atlas working ' | ConvertFrom-Json
    Assert-AtlasResult ($matches.value -contains 'original' -and $matches.value -notcontains 'leaked') 'Provider rollback failed'
    [IO.File]::WriteAllText("$root/calls", '', $utf8)
    $null = & $Atlas search --status --color always
    Assert-AtlasResult ([IO.File]::ReadAllText("$root/calls") -eq 'x') 'Search loaded config more than once'

    $log = "$dir/data/recent.txt"
    [IO.File]::WriteAllLines($log, [string[]](1..35 | ForEach-Object { "$root\file $_.txt" }), $utf8)
    $items = & $Atlas recent --json | ConvertFrom-Json
    Assert-AtlasResult ($items.Count -eq 30 -and $items[0] -eq "$root\file 1.txt") 'History limit or order failed'
    $null = & $Atlas recent --clear --json
    Assert-AtlasResult ((& $Atlas recent --json) -eq '[]') 'History clear failed'

    $env:ATLAS_PROBE_KEYS = [string][char]27 + '[Bq'
    $null = & $Probe "$root/pick.vt" 90 20 $Atlas search structured-query --pick
    $capture = [IO.File]::ReadAllText("$root/pick.vt")
    Assert-AtlasResult ($LASTEXITCODE -eq 0 -and $capture.Contains('main.cpp') -and $capture.Contains('assets')) 'Picker did not display search results or cancel'

    $image = Join-Path (Split-Path $PSScriptRoot) 'screens/atlas.png'
    [IO.File]::Copy($image, "$dir/sample.png")
    [IO.File]::WriteAllText("$dir/config.lua", 'atlas.ui={art={type="image",source="sample.png",width=36,height=12,backend="sixel"}}', $utf8)
    $env:LINES = '30'
    foreach ($width in 60,120) {
        $env:COLUMNS = "$width"
        $output = (& $Atlas --quiet --color always) -join "`n"
        $esc = [char]27
        $prefix = ("`n" * 12) + "$esc[12F$esc[s"
        Assert-AtlasResult ($output.Contains($prefix) -and $output.Contains("$esc" + 'P0;1;0q')) "Sixel scroll reservation at width $width"
    }
} finally {
    if ((Split-Path $root) -eq (Split-Path $Atlas) -and (Split-Path $root -Leaf) -match '^profile-[0-9a-f]{32}$') {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
