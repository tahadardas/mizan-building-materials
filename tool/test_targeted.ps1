# Only what the current changes touch: the changed tests, and the tests that
# import a changed source file. Or name the tests: test_targeted.ps1 crud weekly
param([string[]]$Names)
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
if ($Names) {
  $files = $Names | ForEach-Object { "test/${_}_test.dart" }
} else {
  $changed = @(git diff --name-only HEAD) + @(git ls-files --others --exclude-standard)
  $files = @($changed | Where-Object { $_ -like 'test/*_test.dart' })
  foreach ($lib in $changed | Where-Object { $_ -like 'lib/*.dart' }) {
    $import = 'package:mizan/' + $lib.Substring(4)
    $files += @(Get-ChildItem test/*_test.dart |
      Where-Object { Select-String -Path $_ -SimpleMatch $import -Quiet } |
      ForEach-Object { "test/$($_.Name)" })
  }
}
$files = @($files | Where-Object { $_ -and (Test-Path $_) } | Sort-Object -Unique)
if (-not $files) { Write-Host 'No test touches these changes.'; exit 0 }
& "$PSScriptRoot/run_tests.ps1" -Files $files
exit $LASTEXITCODE
