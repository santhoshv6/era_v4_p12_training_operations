try {
    $response = Invoke-WebRequest -Uri "http://localhost:8000/metrics" -UseBasicParsing
    Write-Host "Metrics accessible"
    $response.Content -split "`n" | Select-String "training_loss|checkpoint" | Select-Object -First 5
} catch {
    Write-Host "Metrics not accessible (training not running?)"
}
