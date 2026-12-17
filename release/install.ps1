# Copyright (c) 2026 Arsene Gandote
# Use of this source code is governed by the MIT License
# that can be found in the LICENSE file.

# Installs Larder on Windows from a release, in PowerShell 5.1 or later:
#
#	irm https://raw.githubusercontent.com/Tochemey/larder/main/release/install.ps1 | iex
#
# It downloads the archive for this processor, of the latest release, of
# the newest pre-release while there is no release yet, or of the one
# LARDER_VERSION names, checks it against the release's SHA256SUMS,
# puts larder.exe into %LOCALAPPDATA%\Programs\larder, or into
# LARDER_INSTALL, and adds that directory to the user's Path. Run again,
# it upgrades; removing the directory uninstalls.
& {
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue' # the progress bar makes a download crawl on PowerShell 5.1
    $repo = 'Tochemey/larder'
    $directory = if ($env:LARDER_INSTALL) { $env:LARDER_INSTALL } else { Join-Path $env:LOCALAPPDATA 'Programs\larder' }

    function Say($text) { Write-Host "install.ps1: $text" }
    # Fail ends the script with an error, never with exit, which under
    # iex would close the window the line was pasted into.
    function Fail($text) { throw "install.ps1: $text" }

    if ($PSVersionTable.PSVersion.Major -lt 6) {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    }

    # A 32-bit PowerShell names the real processor in the first of these.
    $machine = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
    $processor = switch ($machine) {
        'AMD64' { 'amd64' }
        'ARM64' { 'arm64' }
        default { Fail "no release for a $machine processor" }
    }

    if ($env:LARDER_VERSION) {
        $tag = 'v' + $env:LARDER_VERSION.TrimStart('v')
    } else {
        $releases = "https://api.github.com/repos/$repo/releases"
        $tag = $null
        try { $tag = (Invoke-RestMethod "$releases/latest").tag_name } catch { } # none but pre-releases
        if (-not $tag) { $tag = @(Invoke-RestMethod "${releases}?per_page=1")[0].tag_name }
        if (-not $tag) { Fail "no release found at https://github.com/$repo/releases" }
    }

    $name = "larder-$($tag.TrimStart('v'))-windows-$processor"
    $archive = "$name.zip"
    $from = "https://github.com/$repo/releases/download/$tag"
    $work = Join-Path ([IO.Path]::GetTempPath()) ('larder-' + [IO.Path]::GetRandomFileName())
    New-Item -ItemType Directory -Path $work | Out-Null
    try {
        Say "downloading $from/$archive"
        try {
            Invoke-WebRequest "$from/$archive" -OutFile (Join-Path $work $archive) -UseBasicParsing
            Invoke-WebRequest "$from/SHA256SUMS" -OutFile (Join-Path $work 'SHA256SUMS') -UseBasicParsing
        } catch {
            Fail "release $tag has no $archive or no SHA256SUMS"
        }

        $line = Get-Content (Join-Path $work 'SHA256SUMS') | Where-Object { ($_ -split '\s+')[1] -eq $archive }
        $got = (Get-FileHash (Join-Path $work $archive) -Algorithm SHA256).Hash
        if (-not $line -or ($line -split '\s+')[0] -ne $got) { Fail "$archive does not match the release's SHA256SUMS" }

        Expand-Archive (Join-Path $work $archive) -DestinationPath $work -Force
        $new = Join-Path $work "$name\larder.exe"
        $version = & $new --version
        if ($LASTEXITCODE -ne 0 -or -not $version) { Fail "$name does not start on this machine: it needs Windows 10 or later" }

        # A program that runs may be renamed, not written over or removed:
        # the one installed before is renamed aside, under a name of its
        # own, and removed now or, while it runs, by a later install.
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
        $binary = Join-Path $directory 'larder.exe'
        if (Test-Path $binary) { Move-Item $binary "$binary.$([IO.Path]::GetRandomFileName()).old" }
        Copy-Item $new $binary
        Remove-Item "$binary.*.old" -Force -ErrorAction SilentlyContinue
        Say "installed $version into $directory"
    } finally {
        Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
    }

    $path = [Environment]::GetEnvironmentVariable('Path', 'User')
    if (($path -split ';') -notcontains $directory) {
        [Environment]::SetEnvironmentVariable('Path', ((@($path, $directory) | Where-Object { $_ }) -join ';'), 'User')
        $env:Path = "$env:Path;$directory"
        Say "added $directory to your Path, for every window opened from now on"
    }
}
