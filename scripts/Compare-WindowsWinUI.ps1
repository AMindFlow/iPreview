#requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Repository,
    [Parameter(Mandatory)][string]$OutputDirectory,
    [string]$Commit = 'HEAD'
)

$ErrorActionPreference = 'Stop'
if ($env:OS -ne 'Windows_NT') {
    throw 'Run both builds on the same Windows x64 build machine.'
}
foreach ($command in 'git', 'dotnet', 'python') {
    Get-Command $command -CommandType Application -ErrorAction Stop | Out-Null
}

function Invoke-Checked([string]$Program, [string[]]$Arguments) {
    & $Program @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$Program failed with exit code $LASTEXITCODE."
    }
}

function Save-Json($Value, [string]$Path) {
    ConvertTo-Json -InputObject $Value -Depth 10 | Set-Content -LiteralPath $Path -Encoding UTF8
}

$repo = (Resolve-Path -LiteralPath $Repository).Path
$sha = (Invoke-Checked git @('-C', $repo, 'rev-parse', '--verify', "$Commit^{commit}")).Trim()
if (Test-Path -LiteralPath $OutputDirectory) {
    throw 'Choose a new output directory for this comparison.'
}
$output = (New-Item -ItemType Directory -Path $OutputDirectory).FullName
$work = (New-Item -ItemType Directory -Path (Join-Path $output 'work')).FullName
$report = (New-Item -ItemType Directory -Path (Join-Path $output 'report')).FullName
$project = 'apps/windows/iPreview/iPreview.csproj'
$beforeReference = 'Include="Microsoft.WindowsAppSDK" Version="2.6.5"'
$afterReference = 'Include="Microsoft.WindowsAppSDK.WinUI" Version="2.6.5"'
$required = @(
    'iPreview.exe', 'iPreview.pri', 'App.xbf', 'MainWindow.xbf', 'AlbumMediaPicker.xbf', 'AudioRecordDeck.xbf',
    'Assets/AppIcon.ico', 'IPreviewMetadataNative.dll', 'coreclr.dll', 'hostfxr.dll',
    'Microsoft.UI.Xaml.dll', 'Microsoft.UI.pri', 'Microsoft.UI.Xaml.Controls.pri', 'Microsoft.WindowsAppRuntime.dll'
)

# Read the embedded Windows RT_GROUP_ICON entries and their linked RT_ICON payloads.
# This checks the icon resources without starting the application.
$inspectIcons = @'
import hashlib
import json
import struct
import sys
from pathlib import Path

exe = Path(sys.argv[1]).read_bytes()

def read(format, offset):
    return struct.unpack_from("<" + format, exe, offset)

pe = read("I", 0x3C)[0]
if exe[pe:pe + 4] != b"PE\0\0":
    raise ValueError("Missing PE signature")
section_count = read("H", pe + 6)[0]
optional_size = read("H", pe + 20)[0]
optional = pe + 24
if read("HH", pe + 4)[0] != 0x8664 or read("H", optional)[0] != 0x20B:
    raise ValueError("Expected an x64 PE32+ executable")
resource_rva = read("I", optional + 112 + 16)[0]
sections = [read("IIII", optional + optional_size + 40 * i + 8) for i in range(section_count)]

def file_offset(rva):
    for virtual_size, address, raw_size, raw_offset in sections:
        if address <= rva < address + max(virtual_size, raw_size):
            return raw_offset + rva - address
    raise ValueError(f"Unmapped RVA: {rva}")

root = file_offset(resource_rva)
directory_flag = 0x80000000

def entries(directory):
    named, numbered = read("HH", root + directory + 12)
    return dict(read("II", root + directory + 16 + 8 * i) for i in range(named + numbered))

def subdirectory(value):
    if not (value & directory_flag):
        raise ValueError("Expected a PE resource directory")
    return entries(value & ~directory_flag)

def payload_range(entry):
    if entry & directory_flag:
        raise ValueError("Expected a PE resource payload")
    rva, length = read("II", root + entry)
    start = file_offset(rva)
    return start, length

def resource_name(identifier):
    if not (identifier & directory_flag):
        return identifier
    start = root + (identifier & ~directory_flag)
    length = read("H", start)[0]
    return exe[start + 2:start + 2 + 2 * length].decode("utf-16le")

types = entries(0)
image_ids = subdirectory(types[3])
result = []
for group_id, group in subdirectory(types[14]).items():
    for language, entry in subdirectory(group).items():
        offset, length = payload_range(entry)
        reserved, kind, count = read("HHH", offset)
        if reserved != 0 or kind != 1 or count == 0 or length != 6 + 14 * count:
            raise ValueError("Invalid icon group")
        images = []
        for index in range(count):
            width, height, _, _, _, depth, size, icon_id = read("BBBBHHIH", offset + 6 + 14 * index)
            icon_languages = subdirectory(image_ids[icon_id])
            icon_entry = icon_languages.get(language, next(iter(icon_languages.values())))
            icon_start, icon_size = payload_range(icon_entry)
            if icon_size != size or size == 0:
                raise ValueError("Icon image size differs from its group entry")
            images.append({
                "width": width or 256,
                "height": height or 256,
                "depth": depth,
                "sha256": hashlib.sha256(exe[icon_start:icon_start + icon_size]).hexdigest(),
            })
        result.append({"group": resource_name(group_id), "language": language, "images": images})
if not result:
    raise ValueError("No embedded Windows icon groups")
print(json.dumps(result))
'@

Invoke-Checked dotnet @('--info') | Set-Content -LiteralPath (Join-Path $report 'dotnet-info.txt') -Encoding UTF8
Get-CimInstance Win32_OperatingSystem | Select-Object Caption, BuildNumber, OSArchitecture |
    ConvertTo-Json | Set-Content -LiteralPath (Join-Path $report 'build-host.json') -Encoding UTF8
$results = @{}
foreach ($variant in 'before', 'after') {
    $source = Join-Path $work "$variant-source"
    $publish = Join-Path $work "$variant-publish"
    $expanded = Join-Path $work "$variant-expanded"
    $variantReport = (New-Item -ItemType Directory -Path (Join-Path $report $variant)).FullName
    $zip = Join-Path $variantReport 'iPreview-windows-x64.zip'
    Invoke-Checked git @('clone', '--quiet', '--shared', '--no-checkout', '--', $repo, $source)
    Invoke-Checked git @('-C', $source, 'checkout', '--quiet', '--detach', $sha)

    $projectPath = Join-Path $source $project
    $candidate = [IO.File]::ReadAllText($projectPath)
    if ([regex]::Matches($candidate, [regex]::Escape($afterReference)).Count -ne 1) {
        throw 'The selected commit must contain exactly one WinUI 2.6.5 component reference.'
    }
    if ($variant -eq 'before') {
        [IO.File]::WriteAllText($projectPath, $candidate.Replace($afterReference, $beforeReference))
    }
    $sourceDiff = @(Invoke-Checked git @('-C', $source, 'diff', '--no-ext-diff', 'HEAD', '--'))
    [IO.File]::WriteAllLines((Join-Path $variantReport 'source-diff.patch'), [string[]]$sourceDiff)
    $sha | Set-Content -LiteralPath (Join-Path $variantReport 'source-sha.txt') -Encoding UTF8

    Push-Location -LiteralPath $source
    try {
        Invoke-Checked dotnet @('publish', $project, '-c', 'Release', '-r', 'win-x64', '--self-contained', 'true', '-o', $publish) |
            Tee-Object -FilePath (Join-Path $variantReport 'publish.log')
        $assetsPath = 'apps/windows/iPreview/obj/project.assets.json'
        Copy-Item -LiteralPath $assetsPath -Destination $variantReport
        $assets = Get-Content -LiteralPath $assetsPath -Raw | ConvertFrom-Json
        $packages = @($assets.libraries.PSObject.Properties.Name | ForEach-Object { ($_ -split '/', 2)[0] } | Sort-Object -Unique)
        Invoke-Checked python @('scripts/libvlc-runtime.py', 'stage', (Join-Path $publish 'LibVLC'), '--platform', 'windows')
        Compress-Archive -Path (Join-Path $publish '*') -DestinationPath $zip
        Expand-Archive -LiteralPath $zip -DestinationPath $expanded
        Invoke-Checked python @('scripts/libvlc-runtime.py', 'check', (Join-Path $expanded 'LibVLC'), '--platform', 'windows')
    } finally {
        Pop-Location
    }

    $resources = foreach ($relative in $required) {
        $file = Get-Item -LiteralPath (Join-Path $expanded $relative)
        if ($file.PSIsContainer -or !$file.Length) { throw "Missing or empty publish file: $relative" }
        [pscustomobject]@{
            path = $relative
            bytes = $file.Length
            sha256 = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        }
    }
    $resources | Export-Csv -LiteralPath (Join-Path $variantReport 'resources.csv') -NoTypeInformation -Encoding UTF8
    $icons = $inspectIcons | & python '-' (Join-Path $expanded 'iPreview.exe')
    if ($LASTEXITCODE -ne 0) { throw 'Embedded icon inspection failed.' }
    $icons | Set-Content -LiteralPath (Join-Path $variantReport 'embedded-icons.json') -Encoding UTF8

    $files = @(Get-ChildItem -LiteralPath $expanded -File -Recurse -Force | Sort-Object FullName | ForEach-Object {
        [pscustomobject]@{
            path = $_.FullName.Substring($expanded.Length + 1).Replace('\', '/')
            bytes = $_.Length
        }
    })
    $files | Export-Csv -LiteralPath (Join-Path $variantReport 'files.csv') -NoTypeInformation -Encoding UTF8
    $sizes = [pscustomobject]@{
        zipBytes = (Get-Item -LiteralPath $zip).Length
        expandedBytes = [long]($files | Measure-Object -Property bytes -Sum).Sum
        fileCount = $files.Count
        sha256 = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
    }
    Save-Json $sizes (Join-Path $variantReport 'sizes.json')
    $results[$variant] = @{
        sizes = $sizes
        packages = $packages
        files = $files.path
        icons = $icons
        icoHash = ($resources | Where-Object path -eq 'Assets/AppIcon.ico').sha256
    }
}

$before = $results.before
$after = $results.after
if ($before.icoHash -ne $after.icoHash -or $before.icons -cne $after.icons) {
    throw 'The standalone or embedded application icons differ between the two builds.'
}
$winUIRequirements = @('Microsoft.WindowsAppSDK.WinUI', 'Microsoft.WindowsAppSDK.Base',
    'Microsoft.WindowsAppSDK.Foundation', 'Microsoft.WindowsAppSDK.InteractiveExperiences', 'Microsoft.Web.WebView2')
$missingWinUIRequirements = @($winUIRequirements | Where-Object { $_ -notin $after.packages })
$featureChecks = [ordered]@{
    ML = '^Microsoft\.Windows\.AI\.MachineLearning\.'
    AI = '^Microsoft\.Windows\.AI\.(ContentSafety|Imaging|Text|Video|Foundation)\.'
    Search = '^Microsoft\.Windows\.(AI\.Search|Search|SemanticSearch|Internal\.SemanticSearch)\.'
    Widgets = '^Microsoft\.Windows\.Widgets\.'
}
$featureEvidence = foreach ($feature in $featureChecks.Keys) {
    $package = "Microsoft.WindowsAppSDK.$feature"
    $beforeFiles = @($before.files -match $featureChecks[$feature])
    $afterFiles = @($after.files -match $featureChecks[$feature])
    [pscustomobject]@{
        name = $feature
        packageInMetapackage = $package -in $before.packages
        packageInComponent = $package -in $after.packages
        filesInMetapackage = $beforeFiles
        filesInComponent = $afterFiles
        removed = ($package -in $before.packages -and $package -notin $after.packages -and $beforeFiles.Count -gt 0 -and !$afterFiles.Count)
    }
}

$comparison = [ordered]@{
    sourceCommit = $sha
    metapackage = $before.sizes
    winUIComponent = $after.sizes
    zipReductionPercent = [math]::Round(100 * (1 - $after.sizes.zipBytes / $before.sizes.zipBytes), 2)
    expandedReductionPercent = [math]::Round(100 * (1 - $after.sizes.expandedBytes / $before.sizes.expandedBytes), 2)
    removedPackages = @($before.packages | Where-Object { $_ -notin $after.packages })
    addedPackages = @($after.packages | Where-Object { $_ -notin $before.packages })
    removedFiles = @($before.files | Where-Object { $_ -notin $after.files })
    addedFiles = @($after.files | Where-Object { $_ -notin $before.files })
    featureEvidence = @($featureEvidence)
    missingWinUIRequirements = $missingWinUIRequirements
    applicationIconsMatch = $true
}
Save-Json $comparison (Join-Path $report 'comparison.json')
if ($missingWinUIRequirements.Count -gt 0) {
    throw 'At least one declared WinUI dependency was absent. Inspect comparison.json.'
}
if (@($featureEvidence | Where-Object { !$_.removed }).Count -gt 0) {
    throw 'At least one expected PLAT-004 dependency or payload difference was absent. Inspect comparison.json.'
}
if ($comparison.zipReductionPercent -le 0 -or $comparison.expandedReductionPercent -le 0) {
    throw 'The component build did not reduce both ZIP and expanded size. Inspect comparison.json.'
}
$comparison | ConvertTo-Json -Depth 10

