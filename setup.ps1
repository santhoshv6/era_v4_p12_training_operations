# P12 POC Complete Setup Script
# Run this once to create everything

Write-Host "=========================================="
Write-Host "P12 POC - Complete Setup"
Write-Host "=========================================="
Write-Host ""

# Create directory structure
Write-Host "Creating directories..."
$dirs = @("monitoring", "checkpoints", "alerts", "scripts", "logs")
foreach ($dir in $dirs) {
    New-Item -Path $dir -ItemType Directory -Force | Out-Null
}
Write-Host "✓ Directories created"

# Get bucket name
$accountId = (aws sts get-caller-identity --query Account --output text)
$bucketName = "p12-poc-checkpoints-$accountId"

# Create config.yaml
Write-Host "Creating configuration..."
$timestamp = Get-Date -Format "yyyyMMdd-HHmmss"
@"
aws:
  region: "us-east-1"
  s3_bucket: "$bucketName"
  checkpoint_prefix: "poc/"

training:
  run_name: "poc-run-$timestamp"
  checkpoint_interval: 50
  metrics_port: 8000

monitoring:
  prometheus_port: 9090
  scrape_interval: 5

alerting:
  slack_webhook: "DISABLED_FOR_POC"
  email_recipients: []

spot_instance:
  warning_minutes: 2
  checkpoint_timeout: 30
"@ | Out-File -FilePath "config.yaml" -Encoding UTF8
Write-Host "✓ Configuration created"

# Download Prometheus
Write-Host "Downloading Prometheus..."
$promUrl = "https://github.com/prometheus/prometheus/releases/download/v2.48.0/prometheus-2.48.0.windows-amd64.zip"
Invoke-WebRequest -Uri $promUrl -OutFile "prometheus.zip"
Expand-Archive -Path "prometheus.zip" -DestinationPath "." -Force
Rename-Item -Path "prometheus-2.48.0.windows-amd64" -NewName "prometheus"
Remove-Item "prometheus.zip"
Write-Host "✓ Prometheus downloaded"

# Create Prometheus config
@"
global:
  scrape_interval: 5s
  evaluation_interval: 5s

scrape_configs:
  - job_name: 'poc-training'
    static_configs:
      - targets: ['localhost:8000']
        labels:
          instance: 'poc-local'
"@ | Out-File -FilePath "prometheus\prometheus.yml" -Encoding UTF8
Write-Host "✓ Prometheus configured"

# Create Python __init__ files
New-Item -Path "monitoring\__init__.py" -ItemType File -Force | Out-Null
New-Item -Path "checkpoints\__init__.py" -ItemType File -Force | Out-Null

# Create metrics_server.py
@'
"""Metrics server for P12 POC"""
import time, yaml, psutil, threading
from prometheus_client import start_http_server, Gauge, Counter, Info

class MetricsServer:
    def __init__(self, config_path="config.yaml"):
        with open(config_path, 'r') as f:
            self.config = yaml.safe_load(f)
        self.loss = Gauge('training_loss', 'Training loss')
        self.learning_rate = Gauge('learning_rate', 'Learning rate')
        self.throughput = Gauge('tokens_per_second', 'Training throughput')
        self.global_step = Gauge('global_step', 'Training step')
        self.gradient_norm = Gauge('gradient_norm', 'Gradient norm')
        self.checkpoint_saves = Counter('checkpoint_saves_total', 'Checkpoints saved')
        self.checkpoint_failures = Counter('checkpoint_failures_total', 'Checkpoint failures')
        self.last_checkpoint_time = Gauge('last_checkpoint_timestamp', 'Last checkpoint time')
        self.cpu_usage = Gauge('cpu_usage_percent', 'CPU usage')
        self.memory_usage = Gauge('memory_usage_percent', 'Memory usage')
        self.training_status = Info('training_status', 'Training status')
        self.running = False
        self.collection_thread = None
        print("✓ MetricsServer initialized")
    
    def start(self):
        port = self.config['training']['metrics_port']
        start_http_server(port)
        print(f"✓ Metrics server started on port {port}")
        self.running = True
        self.collection_thread = threading.Thread(target=self._collect_system_metrics, daemon=True)
        self.collection_thread.start()
    
    def _collect_system_metrics(self):
        while self.running:
            try:
                self.cpu_usage.set(psutil.cpu_percent(interval=1))
                self.memory_usage.set(psutil.virtual_memory().percent)
            except: pass
            time.sleep(5)
    
    def stop(self):
        self.running = False
        if self.collection_thread:
            self.collection_thread.join(timeout=5)
    
    def update_training_metrics(self, loss, lr, step, tokens=None, grad_norm=None):
        self.loss.set(loss)
        self.learning_rate.set(lr)
        self.global_step.set(step)
        if grad_norm: self.gradient_norm.set(grad_norm)
    
    def update_throughput(self, tps):
        self.throughput.set(tps)
    
    def record_checkpoint(self, duration, success=True):
        if success:
            self.checkpoint_saves.inc()
            self.last_checkpoint_time.set(time.time())
        else:
            self.checkpoint_failures.inc()
    
    def update_training_status(self, status, message=""):
        self.training_status.info({'status': status, 'message': message})

_metrics_server = None
def get_metrics_server(config_path="config.yaml"):
    global _metrics_server
    if _metrics_server is None:
        _metrics_server = MetricsServer(config_path)
    return _metrics_server
'@ | Out-File -FilePath "monitoring\metrics_server.py" -Encoding UTF8
Write-Host "✓ metrics_server.py created"

# Create checkpoint_manager.py
@'
"""Checkpoint manager for P12 POC"""
import time, boto3, torch, yaml
from pathlib import Path
from datetime import datetime

class CheckpointManager:
    def __init__(self, config_path="config.yaml"):
        with open(config_path, 'r') as f:
            self.config = yaml.safe_load(f)
        self.s3_client = boto3.client('s3', region_name=self.config['aws']['region'])
        self.bucket = self.config['aws']['s3_bucket']
        self.prefix = self.config['aws']['checkpoint_prefix']
        self.run_name = self.config['training']['run_name']
        self.local_dir = Path(f"checkpoints_local/{self.run_name}")
        self.local_dir.mkdir(parents=True, exist_ok=True)
        self.metadata = {'checkpoints': [], 'latest': None}
        print(f"✓ CheckpointManager initialized")
        print(f"  S3: s3://{self.bucket}/{self.prefix}{self.run_name}/")
    
    def save_checkpoint(self, model, optimizer, step, epoch, loss, **kwargs):
        start_time = time.time()
        checkpoint_name = f"checkpoint_step{step}_epoch{epoch}.pt"
        local_path = self.local_dir / checkpoint_name
        print(f"\n[CHECKPOINT] Saving step {step}...")
        
        checkpoint_state = {
            'step': step, 'epoch': epoch,
            'model_state_dict': model.state_dict(),
            'optimizer_state_dict': optimizer.state_dict(),
            'loss': loss, 'timestamp': datetime.now().isoformat()
        }
        checkpoint_state.update(kwargs)
        
        try:
            torch.save(checkpoint_state, local_path)
            print(f"  ✓ Saved locally: {checkpoint_name}")
            s3_key = f"{self.prefix}{self.run_name}/{checkpoint_name}"
            self.s3_client.upload_file(str(local_path), self.bucket, s3_key)
            print(f"  ✓ Uploaded to S3")
            
            checkpoint_info = {
                'name': checkpoint_name, 'step': step, 'epoch': epoch,
                'loss': loss, 'local_path': str(local_path), 's3_key': s3_key,
                'size_mb': local_path.stat().st_size / (1024**2)
            }
            self.metadata['checkpoints'].append(checkpoint_info)
            self.metadata['latest'] = checkpoint_info
            
            duration = time.time() - start_time
            print(f"  ✓ Complete in {duration:.1f}s\n")
            
            from monitoring.metrics_server import get_metrics_server
            get_metrics_server().record_checkpoint(duration, success=True)
            return checkpoint_info
        except Exception as e:
            print(f"  ✗ Failed: {e}")
            from monitoring.metrics_server import get_metrics_server
            get_metrics_server().record_checkpoint(0, success=False)
            raise
    
    def list_checkpoints(self):
        return self.metadata['checkpoints']
'@ | Out-File -FilePath "checkpoints\checkpoint_manager.py" -Encoding UTF8
Write-Host "✓ checkpoint_manager.py created"

# Create train_poc.py
@'
"""P12 POC Training Script"""
import time, torch, torch.nn as nn, torch.optim as optim
from monitoring.metrics_server import get_metrics_server
from checkpoints.checkpoint_manager import CheckpointManager

class TinyMoEModel(nn.Module):
    def __init__(self, vocab_size=1000, embed_dim=128, hidden_dim=64, num_experts=4):
        super().__init__()
        self.embedding = nn.Embedding(vocab_size, embed_dim)
        self.experts = nn.ModuleList([nn.Linear(embed_dim, hidden_dim) for _ in range(num_experts)])
        self.router = nn.Linear(embed_dim, num_experts)
        self.output = nn.Linear(hidden_dim, vocab_size)
        self.num_experts = num_experts
        total_params = sum(p.numel() for p in self.parameters())
        print(f"✓ TinyMoEModel: {total_params:,} params (~{total_params*4/1024:.1f} KB)")
    
    def forward(self, x):
        embedded = self.embedding(x)
        pooled = embedded.mean(dim=1)
        routing_logits = self.router(pooled)
        routing_probs = torch.softmax(routing_logits, dim=-1)
        expert_idx = routing_probs.argmax(dim=-1)
        hidden = torch.zeros(x.size(0), 64)
        for i in range(self.num_experts):
            mask = (expert_idx == i)
            if mask.any():
                hidden[mask] = self.experts[i](pooled[mask])
        return self.output(hidden), routing_probs

def train_poc():
    print("\n" + "="*70)
    print("P12 POC - TRAINING DEMONSTRATION")
    print("="*70 + "\n")
    
    metrics = get_metrics_server()
    metrics.start()
    checkpoint_manager = CheckpointManager()
    
    model = TinyMoEModel()
    optimizer = optim.Adam(model.parameters(), lr=0.001)
    criterion = nn.CrossEntropyLoss()
    metrics.update_training_status('running', 'POC started')
    
    print("\n" + "="*70)
    print("TRAINING STARTED (200 steps)")
    print("="*70 + "\n")
    
    for step in range(200):
        step_start = time.time()
        inputs = torch.randint(0, 1000, (8, 32))
        targets = torch.randint(0, 1000, (8,))
        
        optimizer.zero_grad()
        logits, routing_probs = model(inputs)
        loss = criterion(logits, targets)
        loss.backward()
        grad_norm = torch.nn.utils.clip_grad_norm_(model.parameters(), 1.0)
        optimizer.step()
        
        step_time = time.time() - step_start
        throughput = (8 * 32) / step_time if step_time > 0 else 0
        
        metrics.update_training_metrics(loss.item(), 0.001, step, grad_norm=grad_norm.item())
        metrics.update_throughput(throughput)
        
        if step % 10 == 0:
            expert_dist = routing_probs.mean(0).tolist()
            exp_str = ", ".join([f"E{i}:{v:.2f}" for i,v in enumerate(expert_dist)])
            print(f"Step {step:3d} | Loss: {loss.item():.4f} | {throughput:5.0f} tok/s | [{exp_str}]")
        
        if (step + 1) % 50 == 0:
            checkpoint_manager.save_checkpoint(model, optimizer, step, 0, loss.item())
        
        time.sleep(0.05)
    
    checkpoint_manager.save_checkpoint(model, optimizer, 199, 0, loss.item(), checkpoint_type='final')
    metrics.update_training_status('completed', 'POC finished')
    
    print("\n" + "="*70)
    print("✓ POC COMPLETE!")
    print("="*70)
    print(f"Checkpoints saved: {len(checkpoint_manager.list_checkpoints())}")
    print("\nAccess monitoring:")
    print("  Metrics: http://localhost:8000/metrics")
    print("  Prometheus: http://localhost:9090")
    print("="*70 + "\n")
    
    metrics.stop()

if __name__ == "__main__":
    train_poc()
'@ | Out-File -FilePath "train_poc.py" -Encoding UTF8
Write-Host "✓ train_poc.py created"

# Create helper scripts
@'
Write-Host "Starting Prometheus..."
Start-Process -FilePath ".\prometheus\prometheus.exe" -ArgumentList "--config.file=prometheus\prometheus.yml --storage.tsdb.path=prometheus\data" -WindowStyle Hidden
Start-Sleep -Seconds 2
Write-Host "✓ Prometheus started at http://localhost:9090"
'@ | Out-File -FilePath "start_prometheus.ps1" -Encoding UTF8

@'
Stop-Process -Name "prometheus" -Force -ErrorAction SilentlyContinue
Write-Host "✓ Prometheus stopped"
'@ | Out-File -FilePath "stop_prometheus.ps1" -Encoding UTF8

@'
try {
    $response = Invoke-WebRequest -Uri "http://localhost:8000/metrics" -UseBasicParsing
    Write-Host "✓ Metrics accessible"
    $response.Content -split "`n" | Select-String "training_loss|checkpoint" | Select-Object -First 5
} catch {
    Write-Host "✗ Metrics not accessible (training not running?)"
}
'@ | Out-File -FilePath "check_metrics.ps1" -Encoding UTF8

Write-Host ""
Write-Host "=========================================="
Write-Host "✓ Setup Complete!"
Write-Host "=========================================="
Write-Host ""
Write-Host "Next steps:"
Write-Host "1. .\start_prometheus.ps1"
Write-Host "2. python train_poc.py"
Write-Host ""
