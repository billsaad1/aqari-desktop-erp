# Only for a disposable AppVeyor Windows worker with a clean user profile.
$ErrorActionPreference = 'Stop'
if ($env:APPVEYOR -ne 'True' -or -not $env:APPVEYOR_BUILD_FOLDER) {
    throw 'This test requires an isolated AppVeyor worker.'
}
$setup = Join-Path $env:APPVEYOR_BUILD_FOLDER 'build\windows\installer\Aqari-ERP-Setup.exe'
$folder = Join-Path $env:TEMP ('AqariInstall-' + [Guid]::NewGuid().ToString('N'))
$exe = Join-Path $folder 'aqari_erp.exe'
$database = Join-Path $env:APPDATA 'Abdullah Al-Naqeeb Trading Est\Aqari ERP\AbdullahAlNaqeebERP\desktop_erp.db'
$legacy = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'AbdullahAlNaqeebERP\desktop_erp.db'
if ((Test-Path -LiteralPath $database) -or (Test-Path -LiteralPath $legacy)) {
    throw 'The worker profile already contains application data.'
}

function Install-AqariTestBuild {
    $arguments = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /NOICONS /TASKS="!desktopicon" /DIR="' + $folder + '"'
    $installer = Start-Process -FilePath $setup -ArgumentList $arguments -PassThru -Wait
    if ($installer.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $exe)) {
        throw "Installation failed with exit code $($installer.ExitCode)"
    }
}

function Test-AqariStartup {
    $app = Start-Process -FilePath $exe -WorkingDirectory $folder -PassThru
    try {
        $limit = [DateTime]::UtcNow.AddSeconds(90)
        do {
            Start-Sleep -Seconds 1
            $app.Refresh()
            if ($app.HasExited) { throw 'Application exited during startup.' }
            $ready = ($app.MainWindowHandle -ne [IntPtr]::Zero) -and $app.Responding -and (Test-Path -LiteralPath $database)
        } until ($ready -or [DateTime]::UtcNow -ge $limit)
        if (-not $ready) { throw 'The application window or database did not become ready.' }
        if (-not $app.CloseMainWindow() -or -not $app.WaitForExit(15000)) {
            throw 'The application failed to close normally.'
        }
    } finally {
        if (-not $app.HasExited) { $app.Kill() }
        $app.Dispose()
    }
}

Install-AqariTestBuild
Test-AqariStartup
if ((Get-Item -LiteralPath $database).Length -lt 512) { throw 'The application database is empty.' }
$before = (Get-FileHash -LiteralPath $database -Algorithm SHA256).Hash
Install-AqariTestBuild
if ((Get-FileHash -LiteralPath $database -Algorithm SHA256).Hash -ne $before) {
    throw 'Reinstallation changed the database before the next launch.'
}
Test-AqariStartup
Write-Output 'Passed clean installation, startup, reinstallation, database preservation and relaunch.'
