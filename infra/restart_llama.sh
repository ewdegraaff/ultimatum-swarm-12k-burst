#!/bin/bash
# Runs ON a host (piped to `bash -s`, so its own command line never matches the kill pattern): restart the Llama server cold.
export PATH=$HOME/venv/bin:/usr/local/cuda/bin:$PATH CUDA_HOME=/usr/local/cuda
pkill -f "vllm serve meta-llama"; sleep 6
nohup ~/venv/bin/vllm serve meta-llama/Llama-3.1-8B-Instruct --served-model-name llama31-8b-instruct --host 127.0.0.1 --port 8000 \
  --gpu-memory-utilization 0.45 --max-model-len 8192 --enable-prefix-caching > ~/vllm-llama.log 2>&1 < /dev/null &
