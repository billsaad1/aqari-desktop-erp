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

# Run the extra upgrade on the release branch only. When the retained
# installer expires, replace the baseline with a verified main build.
if ($env:APPVEYOR_REPO_BRANCH -eq 'fix/verified-collections-and-unit-aging' -and -not $env:APPVEYOR_PULL_REQUEST_NUMBER) {
    $currentSetup = $setup
    $setup = Join-Path $env:TEMP 'aqari-schema36-299.exe'
    Invoke-WebRequest -UseBasicParsing -Uri 'https://ci.appveyor.com/api/buildjobs/kmlr18cyo3dd341a/artifacts/build/windows/installer/Aqari-ERP-Setup.exe' -OutFile $setup
    if ((Get-FileHash -LiteralPath $setup -Algorithm SHA256).Hash -ne '706be5db0d98a73ef6de20e945cde10d1766dea7feb587e5c2f1a63daddb49cf') {
        throw 'Unrecognized baseline installer.'
    }
    # Preserve the entire test database directory including any SQLite sidecars.
    $dataFolder = Split-Path -Parent $database
    Move-Item -LiteralPath $dataFolder -Destination ($dataFolder + '-clean-' + [Guid]::NewGuid().ToString('N'))
    $folder = Join-Path $env:TEMP ('AqariUpgrade-' + [Guid]::NewGuid().ToString('N'))
    $exe = Join-Path $folder 'aqari_erp.exe'
    Install-AqariTestBuild
    Test-AqariStartup
    $env:AQARI_SMOKE_DB = $database
    @'
import os, sqlite3
db = sqlite3.connect(os.environ['AQARI_SMOKE_DB'])
assert db.execute('pragma user_version').fetchone()[0] == 36
db.execute("insert into owners(name) values (?)", ('Upgrade fixture 299',))
db.commit()
db.close()
'@ | python -
    if ($LASTEXITCODE -ne 0) { throw 'Baseline schema or fixture failed.' }
    $before = (Get-FileHash -LiteralPath $database -Algorithm SHA256).Hash
    $setup = $currentSetup
    Install-AqariTestBuild
    if ((Get-FileHash -LiteralPath $database -Algorithm SHA256).Hash -ne $before) {
        throw 'Upgrade installer changed user data before first launch.'
    }
    Test-AqariStartup
    @'
import os, sqlite3
db = sqlite3.connect(os.environ['AQARI_SMOKE_DB'])
assert db.execute('pragma user_version').fetchone()[0] >= 40
assert db.execute("select count(*) from owners where name=?", ('Upgrade fixture 299',)).fetchone()[0] == 1
assert db.execute('pragma integrity_check').fetchall() == [('ok',)]
assert not db.execute('pragma foreign_key_check').fetchall()
db.close()
'@ | python -
    if ($LASTEXITCODE -ne 0) { throw 'Upgraded data validation failed.' }
    Write-Output 'Passed Windows upgrade from build 299 with preserved owner and SQLite integrity.'
}
