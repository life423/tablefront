$ErrorActionPreference='Stop'
$testRoot=$PSScriptRoot
$runtimeRoot=Join-Path (Split-Path -Parent $testRoot) 'Assets\Scripts'
. (Join-Path $testRoot 'CompilerEnvironment.ps1')
$outputDll=Join-Path $testRoot 'tactical-tests.dll'
& $TablefrontDotnet $TablefrontCompiler /nologo /noconfig /nostdlib /target:exe ('/out:'+$outputDll) @TablefrontReferenceArgs ('/reference:'+$TablefrontCoreModule) (Join-Path $runtimeRoot 'BattleSimulation.cs') (Join-Path $runtimeRoot 'TablefrontBattlefields.cs') (Join-Path $runtimeRoot 'TablefrontBridge.cs') (Join-Path $runtimeRoot 'TablefrontTactics.cs') (Join-Path $testRoot 'NeuralCommanderStub.cs') (Join-Path $testRoot 'VerifyTactics.cs')
if($LASTEXITCODE -ne 0){throw 'Tactical verification compile failed'}
Copy-Item -LiteralPath $TablefrontCoreModule -Destination (Join-Path $testRoot 'UnityEngine.CoreModule.dll') -Force
'{"runtimeOptions":{"tfm":"net9.0","framework":{"name":"Microsoft.NETCore.App","version":"9.0.0"}}}' | Set-Content -LiteralPath (Join-Path $testRoot 'tactical-tests.runtimeconfig.json')
$result=& $TablefrontDotnet $outputDll
$exitCode=$LASTEXITCODE
$result | ForEach-Object { Write-Output $_ }
[IO.File]::WriteAllText((Join-Path $testRoot 'tactical-results.txt'),(($result -join "`n")+"`n"),[Text.UTF8Encoding]::new($false))
if($exitCode -ne 0){throw 'Tactical verification failed'}
