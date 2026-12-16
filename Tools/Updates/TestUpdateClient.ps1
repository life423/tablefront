param()
$ErrorActionPreference = 'Stop'
$projectRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (!(Test-Path -LiteralPath $compiler)) { $compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
if (!(Test-Path -LiteralPath $compiler)) { throw '.NET Framework 4 C# compiler is required.' }
$temporaryRoot = Join-Path $projectRoot ('Logs\UpdateClientTests\' + [Guid]::NewGuid().ToString('N'))
$resultDirectory = Join-Path $projectRoot 'TestResults'
New-Item -ItemType Directory -Path $temporaryRoot, $resultDirectory -Force | Out-Null
$testExecutable = Join-Path $temporaryRoot 'UpdateClientTests.exe'
$resultPath = Join-Path $resultDirectory 'updater-client-tests.json'
& $compiler /nologo /target:exe /optimize+ /reference:System.dll /reference:System.Runtime.Serialization.dll ('/out:' + $testExecutable) (Join-Path $PSScriptRoot 'UpdateClient.cs') (Join-Path $PSScriptRoot 'UpdateClientTests.cs')
if ($LASTEXITCODE -ne 0) { throw 'Update client tests could not compile.' }
& $testExecutable $resultPath
$testExitCode = $LASTEXITCODE
Remove-Item -LiteralPath $testExecutable -Force
Remove-Item -LiteralPath $temporaryRoot -Force
if ($testExitCode -ne 0) { throw "Update client tests failed. See $resultPath" }
Get-Item -LiteralPath $resultPath
