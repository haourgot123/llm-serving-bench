#!/usr/bin/env bash
# Sweep request rates (MODE=rate) or concurrent users (MODE=ccu) via `vllm bench serve`
# and save JSON results to results/<name>/.
# Usage:
#   bash scripts/bench.sh baseline
#   MODE=rate RATES="1 2 4 8" bash scripts/bench.sh tuned
#   MODE=ccu  CCUS="4 8 16 32" bash scripts/bench.sh tuned
set -euo pipefail

NAME="${1:-baseline}"                          # Run label used for results/<NAME>/
MODE="${MODE:-rate}"                           # Sweep mode: "rate" (req/s) or "ccu" (max concurrency)
BASE_URL="${BASE_URL:-http://localhost:8000}"  # Target OpenAI-compatible vLLM server URL
MODEL="${MODEL:-Qwen/Qwen2.5-1.5B-Instruct}"   # Hugging Face model ID matching the server
INPUT_LEN="${INPUT_LEN:-512}"                  # Prompt length in tokens (random dataset)
OUTPUT_LEN="${OUTPUT_LEN:-128}"                # Output tokens generated per request
PREFIX_LEN="${PREFIX_LEN:-256}"                # Shared prefix tokens (0 disables; >0 tests prefix caching)
NUM_PROMPTS="${NUM_PROMPTS:-100}"              # Total requests sent at each sweep step
WARMUP="${WARMUP:-5}"                          # Warmup requests sent before sweep to avoid cold-start skew (0 skips)
RATES="${RATES:-1 2 4 8}"                      # Space-separated arrival rates (req/s) for MODE=rate
CCUS="${CCUS:-4 8 16 32}"                      # Space-separated concurrency levels for MODE=ccu

OUT="results/$NAME"
mkdir -p "$OUT"

EXTRA=()
if [ "$PREFIX_LEN" -gt 0 ]; then
  EXTRA+=(--random-prefix-len "$PREFIX_LEN")
fi

if [ "$MODE" = "rate" ]; then
  VALUES="$RATES"
elif [ "$MODE" = "ccu" ]; then
  VALUES="$CCUS"
else
  echo "Invalid MODE='$MODE'. Use 'rate' or 'ccu'." >&2
  exit 1
fi

if [ "$WARMUP" -gt 0 ]; then
  echo ">>> [$NAME] warmup ($WARMUP requests, not saved)"
  vllm bench serve \
    --backend openai-chat \
    --base-url "$BASE_URL" \
    --endpoint /v1/chat/completions \
    --model "$MODEL" \
    --dataset-name random \
    --random-input-len "$INPUT_LEN" \
    --random-output-len 16 \
    "${EXTRA[@]}" \
    --num-prompts "$WARMUP" \
    --request-rate inf \
    --ignore-eos > /dev/null
fi

for VAL in $VALUES; do
  if [ "$MODE" = "rate" ]; then
    echo ">>> [$NAME] rate=$VAL req/s"
    LOAD_ARGS=(--request-rate "$VAL")
    RESULT_FILE="rate_${VAL}.json"
  else
    echo ">>> [$NAME] ccu=$VAL concurrent requests"
    LOAD_ARGS=(--request-rate inf --max-concurrency "$VAL")
    RESULT_FILE="ccu_${VAL}.json"
  fi

  vllm bench serve \
    --backend openai-chat \
    --base-url "$BASE_URL" \
    --endpoint /v1/chat/completions \
    --model "$MODEL" \
    --dataset-name random \
    --random-input-len "$INPUT_LEN" \
    --random-output-len "$OUTPUT_LEN" \
    "${EXTRA[@]}" \
    --num-prompts "$NUM_PROMPTS" \
    "${LOAD_ARGS[@]}" \
    --ignore-eos \
    --percentile-metrics ttft,tpot,itl,e2el \
    --metric-percentiles 50,95,99 \
    --save-result \
    --result-dir "$OUT" \
    --result-filename "$RESULT_FILE"
done

echo ">>> Done! Results saved to: $OUT"
