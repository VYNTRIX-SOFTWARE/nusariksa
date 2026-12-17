# Local activation pipe; called only with the installed common.ps1 contract.
function Start-InitialSetupProcess {
    $provision = Join-Path $DataRoot 'admin\provision.env'
    $script = Join-Path $Application 'scripts\windows-initial-setup.js'
    foreach ($path in @($DataRoot,(Join-Path $DataRoot 'admin'),$provision,$Node,$script)) { Assert-NotLink $path }
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = $Node
    $info.Arguments = ('"' + $script + '" "' + $provision + '"')
    $info.WorkingDirectory = $Application
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    foreach ($key in @($info.EnvironmentVariables.Keys)) {
        if ($key -match '^(?i:PG|NODE_OPTIONS$|NODE_PATH$|DATABASE_URL$)') { $info.EnvironmentVariables.Remove($key) }
    }
    $process = New-Object Diagnostics.Process
    $process.StartInfo = $info
    try {
        $oldEncoding = [Console]::InputEncoding
        try {
            if ($info.PSObject.Properties['StandardInputEncoding']) {
                $info.StandardInputEncoding = [Text.Encoding]::ASCII
            } else {
                [Console]::InputEncoding = [Text.Encoding]::ASCII
            }
            if (-not $process.Start()) { throw 'Penyiapan awal tidak dapat dijalankan.' }
        } finally {
            if (-not $info.PSObject.Properties['StandardInputEncoding']) { [Console]::InputEncoding = $oldEncoding }
        }
        if ($process.StandardInput.Encoding.CodePage -ne 20127 -or $process.StandardInput.Encoding.GetPreamble().Length -ne 0) { throw 'Invalid setup pipe encoding.' }
        return $process
    } catch {
        try { if (-not $process.HasExited) { $process.Kill(); $process.WaitForExit() } } catch {}
        $process.Dispose()
        throw
    }
}
