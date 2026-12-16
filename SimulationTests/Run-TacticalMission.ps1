$ErrorActionPreference='Stop'
$testRoot=$PSScriptRoot
$repo=Split-Path -Parent $testRoot
$runtimeRoot=Join-Path $repo 'Assets\Scripts'
. (Join-Path $testRoot 'CompilerEnvironment.ps1')
$outputRoot=Join-Path $testRoot 'bin\TacticalMission'
New-Item -ItemType Directory -Path $outputRoot -Force | Out-Null
$outputDll=Join-Path $outputRoot 'tactical-mission-tests.dll'
& $TablefrontDotnet $TablefrontCompiler /nologo /noconfig /nostdlib /target:exe ('/out:'+$outputDll) @TablefrontReferenceArgs ('/reference:'+$TablefrontCoreModule) ('/reference:'+$TablefrontJsonModule) (Join-Path $runtimeRoot 'BattleSimulation.cs') (Join-Path $runtimeRoot 'TablefrontBattlefields.cs') (Join-Path $runtimeRoot 'TablefrontBridge.cs') (Join-Path $runtimeRoot 'TablefrontTactics.cs') (Join-Path $runtimeRoot 'NeuralCommander.cs') (Join-Path $testRoot 'VerifyTacticalMission.cs')
if($LASTEXITCODE -ne 0){throw 'Tactical mission compile failed'}
Copy-Item -LiteralPath $TablefrontCoreModule -Destination (Join-Path $outputRoot 'UnityEngine.CoreModule.dll') -Force
Copy-Item -LiteralPath $TablefrontJsonModule -Destination (Join-Path $outputRoot 'UnityEngine.JSONSerializeModule.dll') -Force
'{"runtimeOptions":{"tfm":"net9.0","framework":{"name":"Microsoft.NETCore.App","version":"9.0.0"}}}' | Set-Content -LiteralPath (Join-Path $outputRoot 'tactical-mission-tests.runtimeconfig.json')
& $TablefrontDotnet $outputDll (Join-Path $repo 'Assets\Resources\commander-policy.json') (Join-Path $repo 'TestResults\tactical-mission-simulation.json')
if($LASTEXITCODE -ne 0){throw 'Tactical mission verification failed'}
