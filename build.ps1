# Builds the SourceSync Studio plugin (rojo) and installs it into the local Plugins folder.
# Usage:  ./build.ps1
$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$proj = Join-Path $here "plugin\plugin.project.json"
$out  = Join-Path $here "plugin\SourceSync.rbxmx"

function Test-Rojo($p) {
	if (-not $p) { return $false }
	try { & $p --version *> $null; return ($LASTEXITCODE -eq 0) } catch { return $false }
}

# Prefer rojo on PATH; otherwise fall back to a rokit/aftman tool-storage build (>= 7.5 packs init scripts fine).
$rojo = (Get-Command rojo -ErrorAction SilentlyContinue).Source
if (-not (Test-Rojo $rojo)) {
	$candidates = Get-ChildItem `
		"$env:USERPROFILE\.rokit\tool-storage\rojo-rbx\rojo\*\rojo.exe", `
		"$env:USERPROFILE\.aftman\tool-storage\rojo-rbx\rojo\*\rojo.exe" `
		-ErrorAction SilentlyContinue | Sort-Object FullName -Descending
	$rojo = $null
	foreach ($c in $candidates) { if (Test-Rojo $c.FullName) { $rojo = $c.FullName; break } }
}
if (-not $rojo) { throw "rojo not found. Install it (rokit add rojo-rbx/rojo) and retry." }

Write-Host "Using rojo: $rojo"
& $rojo build $proj -o $out
if ($LASTEXITCODE -ne 0) { throw "rojo build failed" }

$dest = Join-Path $env:LOCALAPPDATA "Roblox\Plugins\SourceSync.rbxmx"
Copy-Item $out $dest -Force
Write-Host "Installed plugin -> $dest"
Write-Host "Reload Roblox Studio to pick up the updated plugin."
