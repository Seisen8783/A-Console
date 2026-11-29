param([string]$PackageDirectory = (Join-Path $PSScriptRoot 'apple-devices'))
$ErrorActionPreference = 'Stop'
try {
    $logDirectory = Join-Path $env:LOCALAPPDATA 'A Console'
    New-Item -ItemType Directory -Path $logDirectory -Force | Out-Null
    Start-Transcript -Path (Join-Path $logDirectory 'apple-devices-setup.log') -Append | Out-Null
    $existing = Get-AppxPackage -Name AppleInc.AppleDevices
    if ($existing -and $existing.Status -eq 'Ok') {
        Write-Output "Apple Devices is already installed: $($existing.Version)"
        exit 0
    }
    $manifest = Get-Content -LiteralPath (Join-Path $PackageDirectory 'packages.json') -Raw | ConvertFrom-Json
    if ($manifest.ProductId -ne '9NP83LWLPZ9K') { throw 'Unexpected Apple Devices product' }
    $main = @($manifest.Packages | Where-Object { $_.Name -eq 'AppleInc.AppleDevices' })
    if ($main.Count -ne 1 -or $main[0].File -notmatch '_nzyj5cx40ttqa\.(msixbundle|appxbundle|msix|appx)$') { throw 'Invalid Apple Devices identity' }
    foreach ($package in $manifest.Packages) {
        $path = Join-Path $PackageDirectory $package.File
        if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $package.SHA256) {
            throw "Package integrity check failed: $($package.File)"
        }
    }
    $dependencies = @($manifest.Packages | Where-Object { $_.Name -ne 'AppleInc.AppleDevices' } | ForEach-Object {
        $dependency = $_
        $installed = Get-AppxPackage -Name $dependency.Name | Where-Object {
            $_.Publisher -eq $dependency.Publisher -and $_.Architecture.ToString() -eq $dependency.Architecture -and [version]$_.Version -ge [version]$dependency.Version -and $_.Status -eq 'Ok'
        }
        if (-not $installed) { Join-Path $PackageDirectory $dependency.File }
    })
    $arguments = @{ Path = (Join-Path $PackageDirectory $main[0].File); ErrorAction = 'Stop' }
    if ($dependencies.Count) { $arguments.DependencyPath = [string[]]$dependencies }
    # Windows validates the original Store signatures. No trust settings are changed.
    Add-AppxPackage @arguments
    $installed = Get-AppxPackage -Name AppleInc.AppleDevices
    if (-not $installed -or $installed.Status -ne 'Ok') { throw 'Apple Devices registration failed' }
    Write-Output "Installed Apple Devices $($installed.Version) from bundled files."
    exit 0
} catch {
    Write-Error -ErrorRecord $_ -ErrorAction Continue
    exit 1
} finally {
    Stop-Transcript -ErrorAction SilentlyContinue | Out-Null
}
