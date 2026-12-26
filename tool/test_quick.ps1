# Daily work: the books, the money arithmetic and the invoice rules.
$t = 'core', 'numeric_safety', 'invoice_calc', 'number_input', 'data_grid',
  'report_layout', 'tafqeet' | ForEach-Object { "test/${_}_test.dart" }
& "$PSScriptRoot/run_tests.ps1" -Files $t
exit $LASTEXITCODE
