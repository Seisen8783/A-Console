$ErrorActionPreference = 'Stop'
$destination = Join-Path $PSScriptRoot 'dist\apple-devices'
if (Test-Path $destination) { Remove-Item $destination -Recurse -Force }
New-Item -ItemType Directory -Path $destination -Force | Out-Null

# Download official Store packages at build time, never on the target computer.
if (-not (Get-Command winget.exe -ErrorAction SilentlyContinue)) {
    Install-Module Microsoft.WinGet.Client -Force -Repository PSGallery
    Repair-WinGetPackageManager -AllUsers -Force -Latest
}
& winget.exe download --id 9NP83LWLPZ9K --exact --source msstore --architecture x64 --platform Windows.Desktop --skip-license --accept-source-agreements --accept-package-agreements --disable-interactivity --download-directory $destination
if ($LASTEXITCODE -ne 0) { throw "Apple Devices download failed: $LASTEXITCODE" }

Add-Type -AssemblyName System.IO.Compression.FileSystem
$packages = @(Get-ChildItem $destination -Recurse -File | Where-Object { $_.Extension -in '.msix', '.appx', '.msixbundle', '.appxbundle' })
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
            Name = [string]$identity.Name
            Publisher = [string]$identity.Publisher
            Version = [string]$identity.Version
            SHA256 = (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        }
    } finally { $zip.Dispose() }
})
$main = @($records | Where-Object { $_.Name -eq 'AppleInc.AppleDevices' })
if ($main.Count -ne 1 -or $main[0].Publisher -notmatch 'O=Apple Inc\.') { throw 'Expected exactly one official Apple Devices package' }
if ($records.Count -lt 2) { throw 'Apple Devices dependency packages were not downloaded' }
[ordered]@{ ProductId = '9NP83LWLPZ9K'; Packages = $records } | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $destination 'packages.json') -Encoding UTF8
$records | Format-Table Name, Version, File
