# llm-serving-bench

Minimal benchmark and observability kit built around `vllm bench serve`, `Makefile`, and **Prometheus / Grafana**.

## Layout

```text
llm-serving-bench/
├── Makefile               # One-command workflows for all scenarios
├── docker-compose.yml     # Prometheus + Grafana (+ optional vLLM gpu profile)
├── deploy/
│   ├── prometheus/        # Prometheus scrape config & alert rules
│   └── grafana/           # Auto-provisioned datasource & vLLM dashboard
├── scripts/
│   ├── setup.sh           # Check/install prerequisites (Linux GPU)
│   ├── bench.sh           # Sweep request rates via `vllm bench serve`, save JSON
│   └── compare.py         # Compare two runs, compute $/1M tok, export report.md
└── results/               # Saved JSON outputs (gitignored)
```

---

## 1. How to Run a Benchmark

### Prerequisites & Setup
```bash
make check   # Audit prerequisites without installing anything
make setup   # Check and install missing tools on Linux (Docker, Compose v2, NVIDIA toolkit, vLLM)
```
Required:
- **Docker Compose v2** (`docker compose`)
- **Linux host with NVIDIA GPU + NVIDIA Container Toolkit** (for the `vllm` profile)
- **`vllm` CLI** installed where `scripts/bench.sh` runs
- **Python 3.10+** (standard library only for `scripts/compare.py`)

> **Prometheus target note:** `deploy/prometheus/prometheus.yml` defaults to `host.docker.internal:8000` (for a vLLM server running on the host). When running vLLM inside Docker Compose (`make vllm-baseline` / `make vllm-tuned`), change the target to `vllm:8000`.

### Start Monitoring
```bash
make up
# Grafana:            http://localhost:3000  (admin / admin)
# Prometheus targets: http://localhost:9090/targets
```

Run `make` anytime to list all targets.

### General Rule
- **Changing only workload parameters** (`MODE`, `RATES`, `CCUS`, `INPUT_LEN`, `OUTPUT_LEN`, `PREFIX_LEN`, `NUM_PROMPTS`): **no need to restart vLLM**.
- **Changing vLLM flags** (`BASELINE_ARGS`, `TUNED_ARGS`, `MODEL`): **recreate the container** with `make vllm-baseline` / `make vllm-tuned`.
- **Change one variable per experiment** so you can attribute every gain or regression clearly.

---

## 2. Test Scenarios

### Scenario 1 — Baseline Breakdown
**Goal:** Find where the unoptimized server starts saturating and violating SLO.
```bash
make vllm-baseline
make bench-baseline
```
**What to watch:** Rising `num_requests_waiting` and `kv_cache_usage_perc` approaching 100% in Prometheus/Grafana as `RATE` increases.

### Scenario 2 — Prefix Caching (RAG-like Workload)
**Goal:** Measure how much `--enable-prefix-caching` reduces prefill latency when prompts share a long prefix.
```bash
# Baseline (prefix caching off)
make vllm-baseline
make bench-baseline PREFIX_LEN=512 INPUT_LEN=1024

# Tuned (prefix caching on only)
make vllm-tuned TUNED_ARGS="--enable-prefix-caching --no-enable-chunked-prefill"
make bench-tuned PREFIX_LEN=512 INPUT_LEN=1024

make compare
```
**Expected:** Lower `p95 TTFT` and higher `output_throughput` (tok/s) for Run B.

### Scenario 3 — Chunked Prefill (Long-Prompt Workload)
**Goal:** Check whether splitting long prefills prevents decode stalls when long prompts arrive concurrently.
```bash
# Baseline (chunked prefill off)
make vllm-baseline
make bench-baseline PREFIX_LEN=0 INPUT_LEN=2048 RATES="1 2 4"

# Tuned (chunked prefill enabled)
make vllm-tuned TUNED_ARGS="--enable-prefix-caching --enable-chunked-prefill --max-num-batched-tokens 512"
make bench-tuned PREFIX_LEN=0 INPUT_LEN=2048 RATES="1 2 4"

make compare
```
**Expected:** More stable and lower `p95 TPOT` under higher request rates.

### Scenario 4 — Final Tuned Capacity Sweep (RPS)
**Goal:** Find the maximum sustainable RPS that still satisfies your SLO thresholds and save a Markdown report.
```bash
make vllm-tuned
make bench-tuned
make compare SLO_TTFT=500 SLO_TPOT=40 GPU_USD_PER_HOUR=0.35 REPORT=results/report.md
```
The highest `RATE` that still prints `PASS` is the server's practical capacity under that SLO. The generated report is written to `results/report.md`.

### Scenario 5 — Max CCU Sweep (Concurrent Users)
**Goal:** Find the maximum number of concurrent requests (`--max-concurrency`) the server can handle while meeting SLO.
```bash
make clean
make vllm-baseline
make bench-baseline MODE=ccu CCUS="4 8 16 32"

make vllm-tuned
make bench-tuned MODE=ccu CCUS="4 8 16 32"

make compare SLO_TTFT=600 SLO_TPOT=50 REPORT=results/report_ccu.md
```
`scripts/compare.py` automatically detects `ccu_*.json` vs `rate_*.json`.

### External vLLM Server (Optional)
Skip `make vllm-*` and point `BASE_URL` at any running vLLM endpoint:
```bash
make bench-baseline BASE_URL=http://<server-ip>:8000 MODEL=Qwen/Qwen2.5-1.5B-Instruct
```

---

## 3. How to Evaluate Results

### Key Metrics
| Metric | Meaning | Goal |
|---|---|---|
| **`p95 / p99 TTFT` (ms)** | Time to First Token (tail wait before first output token) | Lower is better |
| **`p95 TPOT` (ms)** | Time Per Output Token (95th percentile decode smoothness) | Lower is better |
| **`p95 E2E` (ms)** | End-to-end latency per request (included in `report.md`) | Lower is better |
| **`req/s`** | Achieved request throughput (`request_throughput`) | Higher is better |
| **`output_throughput` (tok/s)** | Total generated output tokens per second across all clients | Higher is better |
| **`$/1M tok`** | Estimated cost per 1M output tokens based on `GPU_USD_PER_HOUR` | Lower is better |
| **`SLO PASS / FAIL`** | Pass only when both `p95 TTFT <= SLO_TTFT` and `p95 TPOT <= SLO_TPOT` | Highest passing `RATE` / `CCU` |

### Reading `make compare` Output
```text
Mode: ccu | SLO: p95 TTFT <= 600 ms, p95 TPOT <= 50 ms | GPU: $0.35/hr

 CCU | A req/s | B req/s |  A TTFT95 |  B TTFT95 |  A TTFT99 |  B TTFT99 |  A tok/s |  B tok/s |  A $/1M |  B $/1M |   A/B SLO
----------------------------------------------------------------------------------------------------------------------------
   8 |    1.80 |    2.50 |   510.0ms |   220.0ms |   740.0ms |   310.0ms |    230.0 |    320.0 |  $0.423 |  $0.304 | PASS/PASS
  16 |    2.40 |    4.10 |  1180.0ms |   390.0ms |  1600.0ms |   520.0ms |    310.0 |    525.0 |  $0.314 |  $0.185 | FAIL/PASS
```
- **Run A** = `results/baseline`, **Run B** = `results/tuned`.
- Focus on the **highest `RATE` or `CCU` that passes SLO**, **throughput delta**, and **`$/1M tok`** at that point.
- Included Prometheus alerts (`deploy/prometheus/alerts.yml`): `VllmDown`, `VllmHighKvCacheUsage`, `VllmQueueBacklog`, `VllmPreemptionsDetected`.
- Included Grafana dashboard (`deploy/grafana/dashboards/vllm-serving.json`): KV Cache Usage %, Running vs Waiting, Preemptions/min, Prefix Cache Hit Rate %.

### Bottleneck Diagnosis Guide
| Symptom | Likely Cause | Next Flag to Try |
|---|---|---|
| High `p95 TTFT` with repeated prefixes | Redundant prefill computation | `--enable-prefix-caching` |
| High or spiky `p95 TPOT` with long prompts | Long prefill blocking decode steps | `--enable-chunked-prefill --max-num-batched-tokens 512` |
| High `num_requests_waiting` & `kv_cache_usage ~ 1.0` | Insufficient KV cache memory | Increase `--gpu-memory-utilization`, reduce `--max-model-len` |
| High `waiting` while `kv_cache_usage < 0.6` | Concurrency cap too low | Increase `--max-num-seqs` |
| Still slow / memory-bound at target load | Weight bandwidth bottleneck | Quantization (e.g., AWQ / FP8) or scale horizontally |

---

## 4. Cleanup
```bash
make down    # Stop all containers
make clean   # Delete saved benchmark JSON files in results/
```
