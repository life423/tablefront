$ErrorActionPreference='Stop'
$testRoot=$PSScriptRoot
$repo=Split-Path -Parent $testRoot
$runtimeRoot=Join-Path $repo 'Assets\Scripts'
. (Join-Path $testRoot 'CompilerEnvironment.ps1')
$outputRoot=Join-Path $testRoot 'bin\ExpandedSkirmish'
New-Item -ItemType Directory -Path $outputRoot -Force | Out-Null
$outputDll=Join-Path $outputRoot 'expanded-skirmish-tests.dll'
& $TablefrontDotnet $TablefrontCompiler /nologo /noconfig /nostdlib /target:exe ('/out:'+$outputDll) @TablefrontReferenceArgs ('/reference:'+$TablefrontCoreModule) ('/reference:'+$TablefrontJsonModule) (Join-Path $runtimeRoot 'BattleSimulation.cs') (Join-Path $runtimeRoot 'TablefrontBattlefields.cs') (Join-Path $runtimeRoot 'TablefrontBridge.cs') (Join-Path $runtimeRoot 'TablefrontTactics.cs') (Join-Path $runtimeRoot 'NeuralCommander.cs') (Join-Path $testRoot 'VerifyExpandedSkirmish.cs')
if($LASTEXITCODE -ne 0){throw 'Expanded skirmish compile failed'}
Copy-Item -LiteralPath $TablefrontCoreModule -Destination (Join-Path $outputRoot 'UnityEngine.CoreModule.dll') -Force
Copy-Item -LiteralPath $TablefrontJsonModule -Destination (Join-Path $outputRoot 'UnityEngine.JSONSerializeModule.dll') -Force
'{"runtimeOptions":{"tfm":"net9.0","framework":{"name":"Microsoft.NETCore.App","version":"9.0.0"}}}' | Set-Content -LiteralPath (Join-Path $outputRoot 'expanded-skirmish-tests.runtimeconfig.json')
$resultPath=Join-Path $repo 'TestResults\expanded-skirmish-simulation.json'
& $TablefrontDotnet $outputDll (Join-Path $repo 'Assets\Resources\commander-policy.json') $resultPath
if($LASTEXITCODE -ne 0){throw 'Expanded skirmish verification failed'}
