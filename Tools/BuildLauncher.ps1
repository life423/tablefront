param([Parameter(Mandatory=$true)][string]$BuildDirectory)
$ErrorActionPreference='Stop'
$buildRoot=(Resolve-Path -LiteralPath $BuildDirectory).Path
if(!(Test-Path -LiteralPath (Join-Path $buildRoot 'Tablefront.exe'))){throw 'Select the folder containing Tablefront.exe'}
$compiler=Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$icon=Join-Path $PSScriptRoot '..\Assets\Branding\Tablefront.ico'
$publicKey=Join-Path $PSScriptRoot 'Updates\PublicKey.xml'
if(!(Test-Path -LiteralPath $publicKey)){throw 'Missing pinned update public key.'}
& $compiler /nologo /target:winexe /platform:x64 /optimize+ /reference:System.Windows.Forms.dll ('/win32icon:'+$icon) ('/out:'+(Join-Path $buildRoot 'StartTablefront.exe')) (Join-Path $PSScriptRoot 'TablefrontBootstrap.cs')
if($LASTEXITCODE -ne 0){throw 'Tablefront launcher build failed'}
& $compiler /nologo /target:winexe /platform:x64 /optimize+ /reference:System.Windows.Forms.dll /reference:System.Drawing.dll /reference:System.Runtime.Serialization.dll ('/resource:'+$publicKey+',TablefrontUpdatePublicKey') ('/win32icon:'+$icon) ('/out:'+(Join-Path $buildRoot 'TablefrontRuntime.exe')) (Join-Path $PSScriptRoot 'TablefrontLauncher.cs') (Join-Path $PSScriptRoot 'Updates\UpdateClient.cs') (Join-Path $PSScriptRoot 'Updates\UpdateEnvironment.cs') (Join-Path $PSScriptRoot 'Updates\TablefrontUpdater.cs')
if($LASTEXITCODE -ne 0){throw 'Tablefront launcher/update runtime build failed'}
Get-Item -LiteralPath (Join-Path $buildRoot 'StartTablefront.exe'),(Join-Path $buildRoot 'TablefrontRuntime.exe')
