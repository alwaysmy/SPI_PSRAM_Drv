$ErrorActionPreference='Stop'
$runStamp=Get-Date -Format yyyyMMdd_HHmmss_fff
$testFolder=Join-Path $PSScriptRoot "run_$runStamp"
if(Test-Path -LiteralPath $testFolder){throw 'Output exists'}
New-Item -ItemType Directory -Path $testFolder|Out-Null
foreach($version in @('before','after')){
 foreach($db in @(4,8,32)){
  foreach($freq in @(125,200,250)){
   $name="${version}_db${db}_f${freq}"
   $image=Join-Path $testFolder "$name.vvp"
   & iverilog -g2012 -DSIM_BEHAVIORAL -s tb "-Ptb.DB=$db" "-Ptb.FREQ=$freq" -o $image (Join-Path $PSScriptRoot 'tb_multichunk_20260907_204914.v') (Join-Path $PSScriptRoot "$version/psram_phy_ef.v") (Join-Path $PSScriptRoot "$version/qspi_engine_ef.v") (Join-Path $PSScriptRoot qspi_io.v) *> (Join-Path $testFolder "$name.compile.log")
   if($LASTEXITCODE-ne 0){throw "Compile $name"}
   & vvp $image *> (Join-Path $testFolder "$name.run.log")
   Get-Content (Join-Path $testFolder "$name.run.log") | Where-Object {$_ -match 'RESULT|GAP|HOLD|TIMEOUT'} | ForEach-Object {"$name $_"}
  }
 }
}
