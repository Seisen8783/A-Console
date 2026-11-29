$ErrorActionPreference = 'Stop'
$destination = Join-Path $PSScriptRoot 'dist\apple-devices'
if (Test-Path $destination) { Remove-Item $destination -Recurse -Force }
New-Item -ItemType Directory -Path $destination -Force | Out-Null

# Query the public Microsoft Store catalog and Windows Update delivery service.
# Only original Retail packages and dependencies are downloaded; no account is used.
& (Join-Path $PSScriptRoot 'vendor\store-download\Download-StoreApp.ps1') -Id 9NP83LWLPZ9K -Arch x64 -Ring Retail -OutDir $destination

Add-Type -AssemblyName System.IO.Compression.FileSystem
$packages = @(Get-ChildItem $destination -Recurse -File | Where-Object { $_.Extension -in '.msix', '.appx', '.msixbundle', '.appxbundle' })
$signTool = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\*\x64\signtool.exe" | Sort-Object FullName -Descending | Select-Object -First 1
if (-not $signTool) { throw 'Windows SDK signtool is required to verify Store packages' }
foreach ($package in $packages) {
    & $signTool.FullName verify /pa /all $package.FullName
    if ($LASTEXITCODE -ne 0) { throw "Store signature verification failed: $($package.Name)" }
}
$records = @($packages | ForEach-Object {
    $zip = [IO.Compression.ZipFile]::OpenRead($_.FullName)
    try {
        $entry = $zip.GetEntry('AppxManifest.xml')
        if (-not $entry) { $entry = $zip.GetEntry('AppxMetadata/AppxBundleManifest.xml') }
        if (-not $entry) { throw "Package manifest missing: $($_.Name)" }
        $reader = [IO.StreamReader]::new($entry.Open())
        try { [xml]$xml = $reader.ReadToEnd() } finally { $reader.Dispose() }
        $identity = $xml.DocumentElement.Identity
        if (-not $identity.Name -or -not $identity.Publisher -or -not $identity.Version) { throw 'Invalid package identity' }
        [ordered]@{
            File = $_.FullName.Substring($destination.Length + 1)
            Name = $identity.GetAttribute('Name')
            Publisher = $identity.GetAttribute('Publisher')
            Version = $identity.GetAttribute('Version')
            Architecture = if ($identity.HasAttribute('ProcessorArchitecture')) { $identity.GetAttribute('ProcessorArchitecture') } else { 'neutral' }
            SHA256 = (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        }
    } finally { $zip.Dispose() }
})
$records | Format-List Name, Publisher, Version, File
$main = @($records | Where-Object { $_.Name -eq 'AppleInc.AppleDevices' })
if ($main.Count -ne 1 -or $main[0].File -notmatch '_nzyj5cx40ttqa\.(msixbundle|appxbundle|msix|appx)$') { throw 'Expected exactly one official Apple Devices package' }
if ($records.Count -lt 2) { throw 'Apple Devices dependency packages were not downloaded' }
[ordered]@{ ProductId = '9NP83LWLPZ9K'; Packages = $records } | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $destination 'packages.json') -Encoding UTF8
$records | Format-Table Name, Version, File
