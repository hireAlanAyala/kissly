$ErrorActionPreference = "Stop"

# Kissly: the sources and the limit of download.sh, which says what they are.
# A test in src/toolchain.zig holds the two files to the same.
$ZIG_SOURCES = "https://zig.linus.dev/zig https://zig.chainsafe.dev https://zig.mirror.mschae23.de/zig https://ziglang.org/download/0.14.1"
$ZIG_SILENCE_SECONDS=30
$ZIG_RELEASE = "0.14.1"
$ZIG_CHECKSUMS = @"
zig-aarch64-windows-0.14.1.zip b5aac0ccc40dd91e8311b1f257717d8e3903b5fefb8f659de6d65a840ad1d0e7
zig-x86_64-windows-0.14.1.zip 554f5378228923ffd558eac35e21af020c73789d87afeabf4bfd16f2e6feed2c
"@

$ZIG_ARCH = if ($env:PROCESSOR_ARCHITECTURE -eq "ARM64") {
    "aarch64"
} elseif ($env:PROCESSOR_ARCHITECTURE -eq "AMD64") {
    "x86_64"
} else {
    Write-Error "Unsupported architecture: $($env:PROCESSOR_ARCHITECTURE)"
    exit 1
}
$ZIG_OS = "windows"
$ZIG_EXTENSION = ".zip"

# Kissly: the archive's name does not come from the URL, which depends on the source.
$ZIG_ARCHIVE = "zig-$ZIG_ARCH-$ZIG_OS-$ZIG_RELEASE$ZIG_EXTENSION"
$ZIG_DIRECTORY = "$ZIG_ARCHIVE" -replace [regex]::Escape($ZIG_EXTENSION), ""

# Find expected checksum from list:
$ZIG_CHECKSUM_EXPECTED = ($ZIG_CHECKSUMS -split "`n" | Where-Object { $_ -like "$ZIG_ARCHIVE *" }) -split ' ' | Select-Object -Last 1

Write-Output "Downloading Zig $ZIG_RELEASE for Windows..."
# Kissly: each source in order, until one gives the archive. With the curl that is part of Windows, not
# Invoke-WebRequest: that one has no bound on a source that stops sending which every PowerShell knows.
$PSNativeCommandUseErrorActionPreference = $false
$ZIG_DOWNLOADED = $false
foreach ($ZIG_SOURCE in $ZIG_SOURCES -split " ") {
    $ZIG_URL = "$ZIG_SOURCE/$ZIG_ARCHIVE"
    curl.exe --silent --show-error --fail --location --retry 3 --retry-all-errors `
        --retry-max-time $ZIG_SILENCE_SECONDS --connect-timeout $ZIG_SILENCE_SECONDS `
        --speed-limit 1 --speed-time $ZIG_SILENCE_SECONDS `
        --output "$ZIG_ARCHIVE" "$ZIG_URL"
    if ($LASTEXITCODE -eq 0) {
        $ZIG_DOWNLOADED = $true
        Write-Output "Downloaded $ZIG_URL"
        break
    }
    Write-Output "Could not download $ZIG_URL"
}
if (-not $ZIG_DOWNLOADED) {
    Write-Error "Could not download $ZIG_ARCHIVE from any source: $ZIG_SOURCES"
    exit 1
}

# Verify the checksum.
$ZIG_CHECKSUM_ACTUAL=(Get-FileHash "${ZIG_ARCHIVE}").Hash

if ($ZIG_CHECKSUM_ACTUAL -ne $ZIG_CHECKSUM_EXPECTED) {
    Write-Error "Checksum mismatch. Expected '$ZIG_CHECKSUM_EXPECTED' but got '$ZIG_CHECKSUM_ACTUAL'."
    exit 1
}

# Extract and then remove the downloaded archive:
Write-Output "Extracting $ZIG_ARCHIVE..."
Expand-Archive -Path "$ZIG_ARCHIVE" -DestinationPath .
Remove-Item "$ZIG_ARCHIVE"

# Replace these existing directories and files so that we can install or upgrade:
Remove-Item -Recurse -Force -ErrorAction SilentlyContinue zig/doc, zig/lib
Move-Item "$ZIG_DIRECTORY/LICENSE" zig/
Move-Item "$ZIG_DIRECTORY/README.md" zig/
Move-Item "$ZIG_DIRECTORY/doc" zig/
Move-Item "$ZIG_DIRECTORY/lib" zig/
Move-Item "$ZIG_DIRECTORY/zig.exe" zig/

# We expect to have now moved all directories and files out of the extracted directory.
# Do not force remove so that we can get an error if the above list of files ever changes:
Remove-Item "$ZIG_DIRECTORY"

# It's up to the user to add this to their path if they want to:
$ZIG_BIN = Join-Path (Get-Location) "zig\zig.exe"
Write-Output "Downloading completed ($ZIG_BIN)! Enjoy!"
