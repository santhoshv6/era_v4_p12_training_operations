"""P12 POC Training Script"""
import time
import torch
import torch.nn as nn
import torch.optim as optim
from monitoring.metrics_server import get_metrics_server
from checkpoints.checkpoint_manager import CheckpointManager

class TinyMoEModel(nn.Module):
    def __init__(self, vocab_size=1000, embed_dim=128, hidden_dim=64, num_experts=4):
        super().__init__()
        self.embedding = nn.Embedding(vocab_size, embed_dim)
        self.experts = nn.ModuleList([
            nn.Linear(embed_dim, hidden_dim) for _ in range(num_experts)
        ])
        self.router = nn.Linear(embed_dim, num_experts)
        self.output = nn.Linear(hidden_dim, vocab_size)
        self.num_experts = num_experts
        
        total_params = sum(p.numel() for p in self.parameters())
        print(f"✓ TinyMoEModel created")
        print(f"  Parameters: {total_params:,} (~{total_params*4/1024:.1f} KB)")
        print(f"  Experts: {num_experts}")
    
    def forward(self, x):
        embedded = self.embedding(x)
        pooled = embedded.mean(dim=1)
        routing_logits = self.router(pooled)
        routing_probs = torch.softmax(routing_logits, dim=-1)
        expert_idx = routing_probs.argmax(dim=-1)
        
        batch_size = x.size(0)
        hidden = torch.zeros(batch_size, 64)
        
        for i in range(self.num_experts):
            mask = (expert_idx == i)
            if mask.any():
                hidden[mask] = self.experts[i](pooled[mask])
        
        logits = self.output(hidden)
        return logits, routing_probs

def train_poc():
    print("\n" + "="*70)
    print("P12 POC - TRAINING DEMONSTRATION")
    print("Team 12: Training Operations & Observability")
    print("="*70 + "\n")
    
    print("Initializing monitoring...")
    metrics = get_metrics_server()
    metrics.start()
    print()
    
    print("Initializing checkpoint manager...")
    checkpoint_manager = CheckpointManager()
    print()
    
    print("Creating model...")
    model = TinyMoEModel()
    optimizer = optim.Adam(model.parameters(), lr=0.001)
    criterion = nn.CrossEntropyLoss()
    print()
    
    metrics.update_training_status('running', 'POC training started')
    
    print("="*70)
    print("TRAINING STARTED (200 steps)")
    print("="*70)
    print()
    
    try:
        for step in range(200):
            step_start = time.time()
            
            # Generate dummy data
            inputs = torch.randint(0, 1000, (8, 32))
            targets = torch.randint(0, 1000, (8,))
            
            # Training step
            optimizer.zero_grad()
            logits, routing_probs = model(inputs)
            loss = criterion(logits, targets)
            loss.backward()
            grad_norm = torch.nn.utils.clip_grad_norm_(model.parameters(), max_norm=1.0)
            optimizer.step()
            
            # Calculate metrics
            step_time = time.time() - step_start
            tokens_per_sec = (8 * 32) / step_time if step_time > 0 else 0
            
            # Update metrics
            metrics.update_training_metrics(
                loss=loss.item(),
                lr=0.001,
                step=step,
                grad_norm=grad_norm.item()
            )
            metrics.update_throughput(tokens_per_sec)
            
            # Log progress
            if step % 10 == 0:
                expert_dist = routing_probs.mean(dim=0).tolist()
                expert_str = ", ".join([f"E{i}:{v:.2f}" for i, v in enumerate(expert_dist)])
                print(f"Step {step:3d} | Loss: {loss.item():.4f} | "
                      f"{tokens_per_sec:5.0f} tok/s | [{expert_str}]")
            
            # Save checkpoints
            if (step + 1) % 50 == 0:
                checkpoint_manager.save_checkpoint(
                    model=model,
                    optimizer=optimizer,
                    step=step,
                    epoch=0,
                    loss=loss.item(),
                    checkpoint_type='regular'
                )
            
            time.sleep(0.05)
        
        # Final checkpoint
        print()
        print("="*70)
        print("TRAINING COMPLETE")
        print("="*70)
        print()
        
        checkpoint_manager.save_checkpoint(
            model=model,
            optimizer=optimizer,
            step=199,
            epoch=0,
            loss=loss.item(),
            checkpoint_type='final'
        )
        
        metrics.update_training_status('completed', 'POC training finished')
        
        # Summary
        print("="*70)
        print("POC SUMMARY")
        print("="*70)
        print(f"Total steps: 200")
        print(f"Final loss: {loss.item():.4f}")
        print(f"Checkpoints saved: {len(checkpoint_manager.list_checkpoints())}")
        print()
        for cp in checkpoint_manager.list_checkpoints():
            print(f"  Step {cp['step']:3d}: {cp['name']} ({cp['size_mb']:.2f} MB)")
        print()
        print("Access monitoring:")
        print("  Metrics: http://localhost:8000/metrics")
        print("  Prometheus: http://localhost:9090")
        print("="*70)
        print()
        
    except KeyboardInterrupt:
        print("\n⚠️  Training interrupted")
    finally:
        metrics.stop()

if __name__ == "__main__":
    train_poc()
