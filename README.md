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

> **Prometheus target note:** `deploy/prometheus/prometheus.yml` defaults to `vllm:8000` (matches the Docker Compose `vllm` profile) with a `1s` scrape interval. Change it to `host.docker.internal:8000` if running `vllm serve` directly on the host.

> **CUDA image tag:** `docker-compose.yml` defaults to `vllm/vllm-openai:latest-cu130` (works on CUDA 13.0 drivers). Override with `VLLM_TAG=latest` on CUDA 13.2+ hosts.

### Start Monitoring
```bash
make up      # Start Prometheus + Grafana
make dcgm    # Start NVIDIA DCGM Exporter (GPU VRAM & utilization panels)
# Grafana:            http://localhost:3000  (admin / admin)
# Prometheus targets: http://localhost:9090/targets
```

### End-to-End Workflow (Fresh GPU → Final Report)
1. **Audit & install:** `make setup` (or `make check` first).
2. **Start observability:** `make up && make dcgm` (verify `vllm` and `dcgm` targets are `UP` in Prometheus).
3. **Run baseline:** `make vllm-baseline && make bench-baseline SCENARIO=rag INPUT_LEN=1024 PREFIX_LEN=512 NUM_PROMPTS=200`.
4. **Inspect Grafana & bottleneck:** Check `KV Cache %`, `GPU VRAM / Util (DCGM)`, `Running vs Waiting`, `Preemptions/min`, and `Prefix Cache Hit Rate %`.
5. **Tune one variable at a time:** Update `TUNED_ARGS`, recreate with `make vllm-tuned`, and run `make bench-tuned SCENARIO=rag ...`.
6. **Generate report:** `make compare SCENARIO=rag SLO_TTFT=600 SLO_TPOT=50 GPU_USD_PER_HOUR=0.237`.
7. **Analyze the generated `results/rag/report.md`:**
   - What is the **highest passing `RATE` / `CCU`** before vs after tuning?
   - How much did **`p95/p99 TTFT`**, **`p95 TPOT`**, and **`$/1M tok`** improve at that load?
   - According to Grafana + DCGM, is the **next bottleneck** VRAM/KV cache, `--max-num-seqs`, prefill stalls, or GPU compute saturation?
8. **Clean up GPU cost:** Destroy the rented VM when finished (`Stop` still bills disk storage).

Run `make` anytime to list all targets.

### General Rule
- **Changing only workload parameters** (`MODE`, `RATES`, `CCUS`, `INPUT_LEN`, `OUTPUT_LEN`, `PREFIX_LEN`, `NUM_PROMPTS`, `WARMUP`): **no need to restart vLLM**.
- **Changing vLLM flags** (`BASELINE_ARGS`, `TUNED_ARGS`, `MODEL`): **recreate the container** with `make vllm-baseline` / `make vllm-tuned`.
- **Change one variable per experiment** so you can attribute every gain or regression clearly.

### Parameters Reference
All defaults are defined in `Makefile` and can be overridden on the command line (e.g., `make bench-tuned SCENARIO=rag INPUT_LEN=1024 PREFIX_LEN=512`):

| Parameter | Default | Description |
|---|---|---|
| `MODEL` | `Qwen/Qwen2.5-1.5B-Instruct` | Hugging Face model ID to serve and benchmark |
| `BASE_URL` | `http://localhost:8000` | Target OpenAI-compatible vLLM server URL |
| `VLLM_TAG` | `latest-cu130` | `vllm/vllm-openai` Docker tag (`latest` for CUDA 13.2+) |
| `MODE` | `rate` | Sweep mode: `rate` (`req/s`) or `ccu` (`--max-concurrency`) |
| `RATES` | `1 2 4 8` | Space-separated arrival rates (`req/s`) for `MODE=rate` |
| `CCUS` | `4 8 16 32` | Space-separated concurrency levels for `MODE=ccu` |
| `INPUT_LEN` | `512` | Prompt length in tokens (random dataset) |
| `OUTPUT_LEN` | `128` | Generated output length in tokens per request |
| `PREFIX_LEN` | `256` | Shared prefix tokens (`0` disables; `>0` tests prefix caching) |
| `NUM_PROMPTS` | `100` | Total requests sent at each sweep step |
| `WARMUP` | `5` | Warmup requests sent before sweep to avoid cold-start skew (`0` skips) |
| `SCENARIO` | *(empty)* | Optional subfolder under `results/<SCENARIO>/` to prevent overwriting |
| `SLO_TTFT` | `600` | Max allowed `p95 TTFT` threshold (ms) for `PASS/FAIL` |
| `SLO_TPOT` | `50` | Max allowed `p95 TPOT` threshold (ms) for `PASS/FAIL` |
| `GPU_USD_PER_HOUR` | `0.237` | Hourly GPU rental price in USD (used for `$/1M tok`) |
| `REPORT` | `results/[<SCENARIO>/]report.md` | Output path for the generated Markdown report |
| `BASELINE_ARGS` | `--no-enable-prefix-caching --no-enable-chunked-prefill` | Extra flags passed to `vllm serve` for baseline |
| `TUNED_ARGS` | `--enable-prefix-caching --enable-chunked-prefill --max-num-seqs 32` | Extra flags passed to `vllm serve` for tuned |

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
make bench-baseline SCENARIO=rag PREFIX_LEN=512 INPUT_LEN=1024

# Tuned (prefix caching on only)
make vllm-tuned TUNED_ARGS="--enable-prefix-caching --no-enable-chunked-prefill"
make bench-tuned SCENARIO=rag PREFIX_LEN=512 INPUT_LEN=1024

make compare SCENARIO=rag
```
Saves to `results/rag/baseline/`, `results/rag/tuned/`, and `results/rag/report.md`.  
**Expected:** Lower `p95 TTFT` and higher `output_throughput` (tok/s) for Run B.

### Scenario 3 — Chunked Prefill (Long-Prompt Workload)
**Goal:** Check whether splitting long prefills prevents decode stalls when long prompts arrive concurrently.
```bash
# Baseline (chunked prefill off)
make vllm-baseline
make bench-baseline SCENARIO=long_prompt PREFIX_LEN=0 INPUT_LEN=2048 RATES="1 2 4"

# Tuned (chunked prefill enabled)
make vllm-tuned TUNED_ARGS="--enable-prefix-caching --enable-chunked-prefill --max-num-batched-tokens 512"
make bench-tuned SCENARIO=long_prompt PREFIX_LEN=0 INPUT_LEN=2048 RATES="1 2 4"

make compare SCENARIO=long_prompt
```
Saves to `results/long_prompt/baseline/`, `results/long_prompt/tuned/`, and `results/long_prompt/report.md`.  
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
make vllm-baseline
make bench-baseline SCENARIO=ccu MODE=ccu CCUS="4 8 16 32"

make vllm-tuned
make bench-tuned SCENARIO=ccu MODE=ccu CCUS="4 8 16 32"

make compare SCENARIO=ccu SLO_TTFT=600 SLO_TPOT=50
```
Saves to `results/ccu/baseline/`, `results/ccu/tuned/`, and `results/ccu/report.md`.  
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
- Included Grafana dashboard (`deploy/grafana/dashboards/vllm-serving.json`): KV Cache Usage %, Running vs Waiting, Preemptions/min, Prefix Cache Hit Rate %, **GPU VRAM Usage (MiB)**, and **GPU Utilization (%)**.

### Bottleneck Diagnosis Guide
| Symptom | Likely Cause | Next Flag to Try |
|---|---|---|
| High `p95 TTFT` with repeated prefixes | Redundant prefill computation | `--enable-prefix-caching` |
| High or spiky `p95 TPOT` with long prompts | Long prefill blocking decode steps | `--enable-chunked-prefill --max-num-batched-tokens 512` |
| High `num_requests_waiting` & `kv_cache_usage ~ 1.0` | Insufficient KV cache memory | Increase `--gpu-memory-utilization`, reduce `--max-model-len` |
| High `waiting` while `kv_cache_usage < 0.6` | Concurrency cap too low | Increase `--max-num-seqs` |
| Still slow / memory-bound at target load | Weight bandwidth bottleneck | Quantization (e.g., AWQ / FP8) or scale horizontally |

---

## 4. Sample Results (RTX 5060 Ti, Qwen2.5-1.5B-Instruct)

Measured on a rented Vast.ai **1× RTX 5060 Ti (16 GB VRAM, `$0.237/hr`)** with `INPUT_LEN=512`, `OUTPUT_LEN=128`, `PREFIX_LEN=256`, `NUM_PROMPTS=100`:

| Rate | Baseline TTFT p95 | Tuned TTFT p95 | Δ TTFT | Baseline TPOT p95 | Tuned TPOT p95 | Δ TPOT | Baseline E2E p95 | Tuned E2E p95 | Tuned tok/s | Tuned $/1M tok |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 2 req/s | 128.1ms | **54.2ms** | **−58%** | 11.9ms | **9.5ms** | **−20%** | 1601.3ms | **1253.2ms** | 250.0 | $0.263 |
| 4 req/s | 141.0ms | **55.6ms** | **−61%** | 14.3ms | **9.7ms** | **−32%** | 1922.4ms | **1283.8ms** | 487.9 | $0.135 |
| 8 req/s | 238.0ms | **62.5ms** | **−74%** | 20.5ms | **10.2ms** | **−50%** | 2716.7ms | **1350.6ms** | 930.9 | **$0.071** |

- **Key lesson:** `rate=1` (the very first cold step before `WARMUP=5` was added) suffered ~80s cold-start tail latency on both baseline and tuned runs — confirming why explicit warmup requests are mandatory before any sweep.
- **Grafana finding:** At high burst load with `--max-num-seqs 32`, `running` hit the hard cap of `32` and `waiting` peaked at `~51` while `kv_cache_usage` stayed below `5%` — showing the bottleneck was the concurrency cap rather than VRAM.

---

## 5. Cleanup
```bash
make down    # Stop all containers
make clean   # Delete saved benchmark JSON files in results/
```
