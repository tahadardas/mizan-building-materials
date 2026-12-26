# Everything, once: before a release or on request.
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
$files = Get-ChildItem test/*_test.dart | ForEach-Object { "test/$($_.Name)" }
& "$PSScriptRoot/run_tests.ps1" -Files $files
exit $LASTEXITCODE
