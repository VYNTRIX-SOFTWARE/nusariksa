# Fixed native process contract, shared by Manager and the Windows build smoke.
function Assert-ManagerPackageDirectory([string]$Path) {
    # PowerShell can inspect the actual Windows reparse attribute, including
    # reparse types that Node may not classify as symbolic links.
    $full = [IO.Path]::GetFullPath($Path)
    if ($full -notmatch '^[A-Za-z]:\\' -or $full.Substring(2).Contains(':')) { throw 'Package directory must be on a local drive.' }
    $current = Get-Item -LiteralPath $full -Force
    if (-not $current.PSIsContainer) { throw 'Package directory required.' }
    while ($current) {
        if ($current.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Package path contains a reparse point.' }
        $current = $current.Parent
    }
    foreach ($entry in @(Get-ChildItem -LiteralPath $full -Force)) {
        if ($entry.PSIsContainer -or ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Package entry contains a reparse point or directory.' }
    }
}
function Invoke-ManagerPackageProcess([string]$Executable,[string]$Script,[string]$Operation,[string]$Source,[string]$Destination,[string]$Password) {
    if ($Operation -cnotin @('seal','open')) { throw 'Invalid package operation.' }
    foreach ($path in @($Executable,$Script,$Source,$Destination)) {
        if (-not [IO.Path]::IsPathRooted($path) -or $path.Contains('"') -or $path.EndsWith('\') -or $path -match '[\r\n]') { throw 'Invalid package process path.' }
    }
    Assert-ManagerPackageDirectory $Source
    Assert-ManagerPackageDirectory $Destination
    if ($Password -notmatch '^[A-Za-z0-9+/]{20,1368}={0,2}$') { throw 'Invalid package input.' }
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = $Executable
    $info.Arguments = '"' + $Script + '" ' + $Operation + ' "' + $Source + '" "' + $Destination + '"'
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $process = New-Object Diagnostics.Process
    $process.StartInfo = $info
    try {
        # .NET Framework creates StandardInput's StreamWriter from Console.InputEncoding
        # at Process.Start and enables AutoFlush (which can emit a UTF-8 BOM).
        # Set ASCII BEFORE Start; restore the console immediately afterwards.
        $originalEncoding = [Console]::InputEncoding
        try {
            if ($info.PSObject.Properties['StandardInputEncoding']) {
                $info.StandardInputEncoding = [Text.Encoding]::ASCII
            } else {
                [Console]::InputEncoding = [Text.Encoding]::ASCII
            }
            if (-not $process.Start()) { throw 'Package helper failed to start.' }
        } finally {
            if (-not $info.PSObject.Properties['StandardInputEncoding']) {
                [Console]::InputEncoding = $originalEncoding
            }
        }
        $output = $process.StandardOutput.ReadToEndAsync()
        $errors = $process.StandardError.ReadToEndAsync()
        $writer = $process.StandardInput
        try {
            if ($writer.Encoding.CodePage -ne 20127 -or $writer.Encoding.GetPreamble().Length -ne 0) { throw 'Unexpected package stdin encoding.' }
            # Use the configured writer, not its underlying stream.
            $writer.WriteLine($Password)
            $writer.Flush()
        } finally { $writer.Close() }
        $process.WaitForExit()
        $stdout = $output.GetAwaiter().GetResult()
        $stderr = $errors.GetAwaiter().GetResult()
        # Only fixed, credential-free messages are allowed to leave the helper.
        foreach ($line in ($stdout -split '\r?\n')) {
            if ($line -ceq ('PASS: authenticated backup package ' + $Operation + '.')) { Write-Output $line }
        }
        foreach ($line in ($stderr -split '\r?\n')) {
            if ($line -cmatch '^Backup package failure: operation=(seal|open|invalid) stage=[a-z-]+ code=[A-Z0-9_]+$') { Write-Output $line }
        }
        if ($process.ExitCode -ne 0 -or $stdout.Trim() -cne ('PASS: authenticated backup package ' + $Operation + '.')) {
            throw ('Backup package authentication failed: ' + $Operation + ' exit=' + $process.ExitCode)
        }
    } finally { $process.Dispose() }
}
