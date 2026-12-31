<#
.SYNOPSIS
  Puts the installation script of the latest release on the site, with its size and SHA-256 (the Pages workflow runs it).
.DESCRIPTION
  Downloads FastWrappers-TSQL.sql and SHA256SUMS of the release into <Site>\download, checks the script against
  SHA256SUMS and against -MaxBytes (GitHub Pages is not meant for large files), then fills the placeholders of the
  HTML pages: @VERSION@, @FASTTRANSFER@, @FASTBCP@ (versions validated, read in Properties/AssemblyInfo.cs of the
  release), @SQL_FILE@, @SQL_SIZE@ and @SQL_SHA256@.
  On the site, the script has the version in its name: FastWrappers-TSQL-1.4.0.sql. SHA256SUMS is written again with it.
  Fails, and the site is not deployed, when the script is missing, too large, does not match, or a placeholder is left.
.EXAMPLE
  .\scripts\site-downloads.ps1 -Site _site -Tag v1.4.0
#>
param(
    [Parameter(Mandatory)] [string] $Site,
    [Parameter(Mandatory)] [string] $Tag,
    [long] $MaxBytes = 10MB
)
$ErrorActionPreference = 'Stop'

$name = 'FastWrappers-TSQL.sql'
$download = Join-Path $Site 'download'
New-Item -ItemType Directory -Force $download | Out-Null
gh release download $Tag --pattern $name --pattern SHA256SUMS --dir $download --clobber
if ($LASTEXITCODE -ne 0) { throw "gh release download $Tag failed ($LASTEXITCODE)." }

$sums = @{}
foreach ($line in Get-Content (Join-Path $download 'SHA256SUMS')) {
    if ($line -match '^([0-9a-fA-F]{64})\s+\*?(.+)$') { $sums[$Matches[2].Trim()] = $Matches[1].ToLowerInvariant() }
}

function Format-Size([long] $bytes) {
    $culture = [Globalization.CultureInfo]::InvariantCulture
    if ($bytes -ge 1MB) { return [string]::Format($culture, '{0:0.0} MB', $bytes / 1MB) }
    return [string]::Format($culture, '{0:0} KB', [Math]::Max(1, $bytes / 1KB))
}

$assemblyInfo = (gh api "repos/{owner}/{repo}/contents/Properties/AssemblyInfo.cs?ref=$Tag" -H 'Accept: application/vnd.github.raw') -join "`n"
if ($LASTEXITCODE -ne 0) { throw "AssemblyInfo.cs of $Tag cannot be read ($LASTEXITCODE)." }
$values = @{ VERSION = $Tag -replace '^v', '' }
foreach ($product in 'FastTransfer', 'FastBCP') {
    if ($assemblyInfo -notmatch "\b$product = `"([\d.]+)`"") { throw "The validated version of $product is not in AssemblyInfo.cs." }
    $values[$product.ToUpperInvariant()] = $Matches[1]
}

$path = Join-Path $download $name
if (-not (Test-Path $path)) { throw "$name is not an asset of $Tag." }
$length = (Get-Item $path).Length
if ($length -gt $MaxBytes) { throw "$name is $(Format-Size $length), more than $(Format-Size $MaxBytes): it is not put on the site." }
$hash = (Get-FileHash $path -Algorithm SHA256).Hash.ToLowerInvariant()
if ($sums[$name] -ne $hash) { throw "$name does not match the SHA256SUMS of $Tag." }

$siteName = "FastWrappers-TSQL-$($values.VERSION).sql"
Move-Item $path (Join-Path $download $siteName) -Force
[IO.File]::WriteAllText((Join-Path (Resolve-Path $download) 'SHA256SUMS'), "$hash  $siteName`n")
$values.SQL_FILE = $siteName
$values.SQL_SIZE = Format-Size $length
$values.SQL_SHA256 = $hash
Write-Host "$siteName  $(Format-Size $length)  $hash"

foreach ($page in Get-ChildItem $Site -Filter *.html) {
    $html = [IO.File]::ReadAllText($page.FullName)
    foreach ($key in $values.Keys) { $html = $html.Replace("@$key@", $values[$key]) }
    $left = [regex]::Matches($html, '@[A-Z0-9_]+@') | ForEach-Object Value | Select-Object -Unique
    if ($left) { throw "$($page.Name): placeholders left: $($left -join ', ')" }
    [IO.File]::WriteAllText($page.FullName, $html)
}
Write-Host "Site: FastWrappers-TSQL $($values.VERSION) in download/."
