param()

$ErrorActionPreference = 'Stop'
$projectRoot = (Get-Location).Path
if (-not (Test-Path -LiteralPath (Join-Path $projectRoot '.git')) -and -not (Test-Path -LiteralPath (Join-Path $projectRoot '.logictool'))) {
    throw "Run logictool update from the project root, or pass --root to logictool."
}
$installer = Invoke-RestMethod -Uri 'https://raw.githubusercontent.com/sandichhuu/logic-tool/release/scripts/install.ps1'
& ([scriptblock]::Create($installer))
if ($LASTEXITCODE -and $LASTEXITCODE -ne 0) { throw 'LogicTool installation failed.' }
$binary = Join-Path $env:USERPROFILE 'UserData\.uwu\logictool\logictool.exe'
& $binary init-skills --root $projectRoot
if ($LASTEXITCODE -ne 0) { throw 'Could not update project skills and AGENTS.md.' }
