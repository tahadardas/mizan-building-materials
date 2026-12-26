# accounting: the books under long random work and every accounting rule.
# ui: screens and windows. visual: screenshots. performance: timings.
param([Parameter(Mandatory = $true)]
  [ValidateSet('accounting', 'ui', 'visual', 'performance')][string]$Group)
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
if ($Group -eq 'visual') { flutter test --no-pub test_perf/audit_shots_test.dart; exit $LASTEXITCODE }
if ($Group -eq 'performance') { flutter test --no-pub test_perf/perf_test.dart; exit $LASTEXITCODE }
$ui = Get-ChildItem test/*_test.dart | Where-Object { Select-String -Path $_ -SimpleMatch 'testWidgets' -Quiet }
$all = Get-ChildItem test/*_test.dart
$pick = if ($Group -eq 'ui') { $ui } else { $all | Where-Object { $ui.Name -notcontains $_.Name } }
& "$PSScriptRoot/run_tests.ps1" -Files @($pick | ForEach-Object { "test/$($_.Name)" })
exit $LASTEXITCODE
