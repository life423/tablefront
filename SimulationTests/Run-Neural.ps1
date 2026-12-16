param([string]$PolicyPath)
$ErrorActionPreference = 'Stop'
$testRoot = $PSScriptRoot
$stagingRoot = Split-Path -Parent $testRoot
$runtimeRoot = Join-Path $stagingRoot 'Assets\Scripts'
if (!(Test-Path -LiteralPath $runtimeRoot)) { $runtimeRoot = Join-Path $stagingRoot 'Runtime' }
. (Join-Path $testRoot 'CompilerEnvironment.ps1')
$outputDll = Join-Path $testRoot 'neural-tests.dll'
& $TablefrontDotnet $TablefrontCompiler /nologo /noconfig /nostdlib /target:exe ('/out:' + $outputDll) @TablefrontReferenceArgs ('/reference:' + $TablefrontCoreModule) ('/reference:' + $TablefrontJsonModule) (Join-Path $runtimeRoot 'BattleSimulation.cs') (Join-Path $runtimeRoot 'TablefrontBattlefields.cs') (Join-Path $runtimeRoot 'TablefrontBridge.cs') (Join-Path $runtimeRoot 'TablefrontTactics.cs') (Join-Path $runtimeRoot 'NeuralCommander.cs') (Join-Path $testRoot 'VerifyNeural.cs')
if ($LASTEXITCODE -ne 0) { throw 'Neural verification compile failed' }
Copy-Item -LiteralPath $TablefrontCoreModule -Destination (Join-Path $testRoot 'UnityEngine.CoreModule.dll') -Force
Copy-Item -LiteralPath $TablefrontJsonModule -Destination (Join-Path $testRoot 'UnityEngine.JSONSerializeModule.dll') -Force
'{"runtimeOptions":{"tfm":"net9.0","framework":{"name":"Microsoft.NETCore.App","version":"9.0.0"}}}' | Set-Content -LiteralPath (Join-Path $testRoot 'neural-tests.runtimeconfig.json')
if (!$PolicyPath) { $PolicyPath = Join-Path $stagingRoot 'Assets\Resources\commander-policy.json' }
& $TablefrontDotnet $outputDll $PolicyPath | Tee-Object -FilePath (Join-Path $testRoot 'neural-runtime-results.txt')
if ($LASTEXITCODE -ne 0) { throw 'Neural runtime verification failed' }
