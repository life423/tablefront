$ErrorActionPreference = 'Stop'
$testRoot = $PSScriptRoot
$stagingRoot = Split-Path -Parent $testRoot
$runtimeRoot = Join-Path $stagingRoot 'Assets\Scripts'
if (!(Test-Path -LiteralPath $runtimeRoot)) { $runtimeRoot = Join-Path $stagingRoot 'Runtime' }
. (Join-Path $testRoot 'CompilerEnvironment.ps1')
$outputDll = Join-Path $testRoot 'simulation-tests.dll'
& $TablefrontDotnet $TablefrontCompiler /nologo /noconfig /nostdlib /target:exe ('/out:' + $outputDll) @TablefrontReferenceArgs ('/reference:' + $TablefrontCoreModule) (Join-Path $runtimeRoot 'BattleSimulation.cs') (Join-Path $runtimeRoot 'TablefrontBattlefields.cs') (Join-Path $runtimeRoot 'TablefrontBridge.cs') (Join-Path $runtimeRoot 'TablefrontTactics.cs') (Join-Path $testRoot 'NeuralCommanderStub.cs') (Join-Path $testRoot 'VerifySimulation.cs')
if ($LASTEXITCODE -ne 0) { throw 'Mechanics compile failed' }
Copy-Item -LiteralPath $TablefrontCoreModule -Destination (Join-Path $testRoot 'UnityEngine.CoreModule.dll') -Force
'{"runtimeOptions":{"tfm":"net9.0","framework":{"name":"Microsoft.NETCore.App","version":"9.0.0"}}}' | Set-Content -LiteralPath (Join-Path $testRoot 'simulation-tests.runtimeconfig.json')
& $TablefrontDotnet $outputDll | Tee-Object -FilePath (Join-Path $testRoot 'mechanics-results.txt')
if ($LASTEXITCODE -ne 0) { throw 'Mechanics verification failed' }
