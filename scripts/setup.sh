#!/usr/bin/env bash
# Check and install prerequisites for llm-serving-bench.
# Usage:
#   bash scripts/setup.sh               # Check and install missing tools
#   bash scripts/setup.sh --check-only  # Audit only, do not install anything
set -euo pipefail

CHECK_ONLY=false
if [ "${1:-}" = "--check-only" ]; then
  CHECK_ONLY=true
fi

OS="$(uname -s)"
SUDO=""
if [ "$(id -u)" -ne 0 ] && command -v sudo >/dev/null 2>&1; then
  SUDO="sudo"
fi

ok()   { printf "  [OK]   %s\n" "$1"; }
warn() { printf "  [WARN] %s\n" "$1"; }
miss() { printf "  [MISS] %s\n" "$1"; }

echo "=== llm-serving-bench setup (OS: $OS, check-only: $CHECK_ONLY) ==="

# 1. Python 3.10+
if command -v python3 >/dev/null 2>&1; then
  PY_VER="$(python3 -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")')"
  PY_OK="$(python3 -c 'import sys; print(1 if sys.version_info >= (3, 10) else 0)')"
  if [ "$PY_OK" -eq 1 ]; then
    ok "python3 ($PY_VER)"
  else
    miss "python3 is $PY_VER (< 3.10)"
    if [ "$CHECK_ONLY" = false ] && [ "$OS" = "Linux" ] && command -v apt-get >/dev/null 2>&1; then
      echo "  -> Installing python3..."
      $SUDO apt-get update -qq && $SUDO apt-get install -y -qq python3 python3-pip python3-venv
    fi
  fi
else
  miss "python3"
  if [ "$CHECK_ONLY" = false ] && [ "$OS" = "Linux" ] && command -v apt-get >/dev/null 2>&1; then
    echo "  -> Installing python3..."
    $SUDO apt-get update -qq && $SUDO apt-get install -y -qq python3 python3-pip python3-venv
  fi
fi

# 2. Docker & Docker Compose v2
if command -v docker >/dev/null 2>&1; then
  ok "docker ($(docker --version | awk '{print $3}' | tr -d ','))"
else
  miss "docker"
  if [ "$CHECK_ONLY" = false ]; then
    if [ "$OS" = "Linux" ]; then
      echo "  -> Installing Docker via get.docker.com..."
      curl -fsSL https://get.docker.com | $SUDO sh
      $SUDO usermod -aG docker "${USER:-root}" || true
      warn "Re-login (or run 'newgrp docker') to use Docker without sudo."
    else
      warn "On macOS, install Docker Desktop from https://www.docker.com/products/docker-desktop/"
    fi
  fi
fi

if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
  ok "docker compose ($(docker compose version --short 2>/dev/null || echo 'v2'))"
else
  miss "docker compose v2"
  if [ "$CHECK_ONLY" = false ] && [ "$OS" = "Linux" ] && command -v apt-get >/dev/null 2>&1; then
    echo "  -> Installing docker-compose-plugin..."
    $SUDO apt-get update -qq && $SUDO apt-get install -y -qq docker-compose-plugin
  fi
fi

# 3. NVIDIA GPU driver (never auto-installed blindly)
HAS_GPU=false
if command -v nvidia-smi >/dev/null 2>&1 && nvidia-smi >/dev/null 2>&1; then
  GPU_NAME="$(nvidia-smi --query-gpu=name --format=csv,noheader | head -1)"
  ok "NVIDIA GPU ($GPU_NAME)"
  HAS_GPU=true
else
  warn "NVIDIA GPU / nvidia-smi not detected (required only for vLLM GPU serving)"
fi

# 4. NVIDIA Container Toolkit (Linux + GPU only)
if [ "$OS" = "Linux" ] && [ "$HAS_GPU" = true ]; then
  if command -v nvidia-ctk >/dev/null 2>&1; then
    ok "nvidia-container-toolkit"
  else
    miss "nvidia-container-toolkit"
    if [ "$CHECK_ONLY" = false ] && command -v apt-get >/dev/null 2>&1; then
      echo "  -> Installing nvidia-container-toolkit..."
      curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey \
        | $SUDO gpg --dearmor -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg
      curl -s -L https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list \
        | sed 's#deb https://#deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://#g' \
        | $SUDO tee /etc/apt/sources.list.d/nvidia-container-toolkit.list >/dev/null
      $SUDO apt-get update -qq && $SUDO apt-get install -y -qq nvidia-container-toolkit
      $SUDO nvidia-ctk runtime configure --runtime=docker
      $SUDO systemctl restart docker || true
    fi
  fi
fi

# 5. vLLM CLI (for running scripts/bench.sh)
if command -v vllm >/dev/null 2>&1; then
  ok "vllm CLI ($(command -v vllm))"
else
  miss "vllm CLI"
  if [ "$CHECK_ONLY" = false ]; then
    if [ "$OS" = "Linux" ]; then
      if command -v uv >/dev/null 2>&1; then
        echo "  -> Installing vllm via uv..."
        uv pip install --system vllm
      elif command -v pip3 >/dev/null 2>&1; then
        echo "  -> Installing vllm via pip3..."
        pip3 install vllm
      else
        warn "Neither uv nor pip3 found. Install vllm manually."
      fi
    else
      warn "Skipping auto-install of vllm on $OS (run benchmarks on a Linux GPU host)."
    fi
  fi
fi

echo "=== Done ==="
