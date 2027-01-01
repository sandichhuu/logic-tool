param()

$ErrorActionPreference = 'Stop'
$installDirectory = Join-Path $env:USERPROFILE 'UserData\.uwu\logictool'
$architecture = [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString()
$target = switch ($architecture) {
    'X64' { 'windows_x64' }
    'Arm64' { 'windows_arm64' }
    default { throw "Unsupported Windows architecture: $architecture" }
}
$release = Invoke-RestMethod -Uri 'https://api.github.com/repos/sandichhuu/logic-tool/releases/latest' -Headers @{ 'User-Agent' = 'logictool-installer' }
$assetName = "$target.tar.gz"
$asset = $release.assets | Where-Object { $_.name -eq $assetName } | Select-Object -First 1
if (-not $asset) { throw "Release asset $assetName was not found." }
$workingDirectory = Join-Path ([System.IO.Path]::GetTempPath()) ("logictool-install-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $workingDirectory -Force | Out-Null
try {
    $archive = Join-Path $workingDirectory $assetName
    Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $archive
    & tar.exe -xzf $archive -C $workingDirectory
    if ($LASTEXITCODE -ne 0) { throw 'Could not extract the release archive.' }
    $source = Join-Path $workingDirectory 'logictool.exe'
    if (-not (Test-Path -LiteralPath $source -PathType Leaf)) { throw 'Release archive has no logictool.exe.' }
    New-Item -ItemType Directory -Path $installDirectory -Force | Out-Null
    $destination = Join-Path $installDirectory 'logictool.exe'
    for ($attempt = 0; $attempt -lt 30; $attempt++) {
        try {
            Copy-Item -LiteralPath $source -Destination $destination -Force -ErrorAction Stop
            break
        } catch {
            if ($attempt -eq 29) { throw }
            Start-Sleep -Milliseconds 500
        }
    }
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    $pathEntries = @($userPath -split ';' | Where-Object { $_ })
    if (-not ($pathEntries | Where-Object { $_.TrimEnd('\') -ieq $installDirectory.TrimEnd('\') })) {
        [Environment]::SetEnvironmentVariable('Path', (($pathEntries + $installDirectory) -join ';'), 'User')
    }
    if (-not (@($env:Path -split ';') | Where-Object { $_.TrimEnd('\') -ieq $installDirectory.TrimEnd('\') })) {
        $env:Path += ";$installDirectory"
    }
    Write-Output "Installed $destination from $($release.tag_name)."
} finally {
    Remove-Item -LiteralPath $workingDirectory -Recurse -Force -ErrorAction SilentlyContinue
}
