.DEFAULT_GOAL := help
.PHONY: help setup check up dcgm down vllm-baseline vllm-tuned bench-baseline bench-tuned compare clean

# Configurable defaults (override via: make bench-tuned MODEL=... RATES="1 2 4")
# Hugging Face model ID to serve and benchmark
MODEL            ?= Qwen/Qwen2.5-1.5B-Instruct
# Target OpenAI-compatible vLLM server URL
BASE_URL         ?= http://localhost:8000
# Sweep mode: "rate" (requests/second) or "ccu" (max concurrent requests)
MODE             ?= rate
# Space-separated arrival rates (requests/second) to sweep when MODE=rate
RATES            ?= 1 2 4 8
# Space-separated concurrency levels to sweep when MODE=ccu
CCUS             ?= 4 8 16 32
# Prompt length in tokens (for random dataset)
INPUT_LEN        ?= 512
# Generated output length in tokens per request
OUTPUT_LEN       ?= 128
# Shared prefix length in tokens (0 disables; >0 tests prefix caching)
PREFIX_LEN       ?= 256
# Total requests sent per rate step
NUM_PROMPTS      ?= 100
# Warmup requests sent before sweep to eliminate cold-start skew (0 skips)
WARMUP           ?= 5
# Max allowed p95 Time To First Token (ms)
SLO_TTFT         ?= 600
# Max allowed p95 Time Per Output Token (ms)
SLO_TPOT         ?= 50
# Docker image tag for vllm/vllm-openai (use latest on CUDA 13.2+ hosts)
VLLM_TAG         ?= latest-cu130
# Hourly GPU rental price in USD (used for $/1M output tokens)
GPU_USD_PER_HOUR ?= 0.237
# Optional scenario name to isolate outputs under results/<SCENARIO>/ (prevents overwriting)
SCENARIO         ?=
# Output path for the generated Markdown report (auto-set when SCENARIO is provided)
REPORT           ?= $(if $(SCENARIO),results/$(SCENARIO)/report.md,results/report.md)
# Run directory prefix (results/<SCENARIO> or results)
RESULT_ROOT      := $(if $(SCENARIO),results/$(SCENARIO),results)
RUN_A            ?= $(RESULT_ROOT)/baseline
RUN_B            ?= $(RESULT_ROOT)/tuned

# vLLM flags for baseline (optimizations off) and tuned runs
BASELINE_ARGS ?= --no-enable-prefix-caching --no-enable-chunked-prefill
TUNED_ARGS    ?= --enable-prefix-caching --enable-chunked-prefill --max-num-seqs 32

help: ## Show available targets
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2}'

setup: ## Check prerequisites and install missing tools (Linux)
	bash scripts/setup.sh

check: ## Audit prerequisites without installing anything
	bash scripts/setup.sh --check-only

up: ## Start Prometheus and Grafana
	docker compose up -d

dcgm: ## Start NVIDIA DCGM Exporter for GPU VRAM/utilization metrics (GPU host)
	docker compose --profile gpu up -d dcgm-exporter

down: ## Stop all containers
	docker compose --profile gpu down

vllm-baseline: ## Start/recreate vLLM with baseline flags (GPU host)
	VLLM_TAG="$(VLLM_TAG)" VLLM_MODEL="$(MODEL)" VLLM_ARGS="$(BASELINE_ARGS)" docker compose --profile gpu up -d --wait --force-recreate vllm

vllm-tuned: ## Start/recreate vLLM with tuned flags (GPU host)
	VLLM_TAG="$(VLLM_TAG)" VLLM_MODEL="$(MODEL)" VLLM_ARGS="$(TUNED_ARGS)" docker compose --profile gpu up -d --wait --force-recreate vllm

bench-baseline: ## Run benchmark sweep and save to results/[SCENARIO/]baseline/
	MODE="$(MODE)" BASE_URL="$(BASE_URL)" MODEL="$(MODEL)" RATES="$(RATES)" CCUS="$(CCUS)" \
	INPUT_LEN="$(INPUT_LEN)" OUTPUT_LEN="$(OUTPUT_LEN)" PREFIX_LEN="$(PREFIX_LEN)" \
	NUM_PROMPTS="$(NUM_PROMPTS)" WARMUP="$(WARMUP)" bash scripts/bench.sh "$(if $(SCENARIO),$(SCENARIO)/baseline,baseline)"

bench-tuned: ## Run benchmark sweep and save to results/[SCENARIO/]tuned/
	MODE="$(MODE)" BASE_URL="$(BASE_URL)" MODEL="$(MODEL)" RATES="$(RATES)" CCUS="$(CCUS)" \
	INPUT_LEN="$(INPUT_LEN)" OUTPUT_LEN="$(OUTPUT_LEN)" PREFIX_LEN="$(PREFIX_LEN)" \
	NUM_PROMPTS="$(NUM_PROMPTS)" WARMUP="$(WARMUP)" bash scripts/bench.sh "$(if $(SCENARIO),$(SCENARIO)/tuned,tuned)"

compare: ## Compare baseline vs tuned results against SLO thresholds and write report
	python3 scripts/compare.py "$(RUN_A)" "$(RUN_B)" \
		--slo-ttft "$(SLO_TTFT)" \
		--slo-tpot "$(SLO_TPOT)" \
		--gpu-usd-per-hour "$(GPU_USD_PER_HOUR)" \
		--report "$(REPORT)"

clean: ## Remove generated benchmark results
	rm -rf results/*
	touch results/.gitkeep
