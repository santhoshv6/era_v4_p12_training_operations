Write-Host "Starting Prometheus..."
Start-Process -FilePath ".\prometheus\prometheus.exe" -ArgumentList "--config.file=prometheus\prometheus.yml", "--storage.tsdb.path=prometheus\data" -WindowStyle Hidden
Start-Sleep -Seconds 2
Write-Host "Prometheus started at http://localhost:9090"
