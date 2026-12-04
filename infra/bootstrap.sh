#!/usr/bin/env bash
# Prepare a GPU machine: copy this repository to it, install the Hugging Face token, install the latest mur release
# (0.14.0 or later is required), install vLLM 0.31.0, download both models, serve both on localhost (one GPU, 0.45 of its
# memory each). Safe to rerun, each step skips what is done.
# Use:  infra/bootstrap.sh [sync|token|mur|delegate|vllm|models|serve|all]
#
# Machine: HOST (user@address) and SSH_KEY for any machine you can ssh into; without HOST, the AWS VM in infra/state.json.
# Token:   HF_TOKEN in your environment, else ~/.cache/huggingface/token. It goes to the machine over ssh only, and needs
#          access to the gated meta-llama/Llama-3.1-8B-Instruct model.
set -euo pipefail
cd "$(dirname "$0")/.."
if [ -n "${HOST:-}" ]; then
  TARGET="$HOST"; KEY="${SSH_KEY:-}"
else
  IP=$(python3 -I -c "import json;print(json.load(open('infra/state.json'))['ip'])")
  TARGET="ubuntu@$IP"; KEY="infra/.keys/${PROJECT_TAG:-ultimatum-swarm}-key.pem"
fi
SSHO=(-o StrictHostKeyChecking=accept-new -o ServerAliveInterval=30 -o ConnectTimeout=15); [ -n "$KEY" ] && SSHO+=(-i "$KEY")
SSH=(ssh "${SSHO[@]}" "$TARGET")
step="${1:-all}"
want() { [ "$step" = all ] || [ "$step" = "$1" ]; }

if want sync; then
  echo "== copy the repository to the machine"
  rsync -az --delete -e "ssh $(printf '%q ' "${SSHO[@]}")" \
    --exclude .git --exclude runs --exclude infra/.keys --exclude infra/state.json --exclude infra/auto.log \
    ./ "$TARGET":~/swarm/
fi

if want token; then
  echo "== hf token to the machine"
  TOK="${HF_TOKEN:-}"; [ -z "$TOK" ] && [ -s ~/.cache/huggingface/token ] && TOK="$(cat ~/.cache/huggingface/token)"
  [ -n "$TOK" ] || { echo "set HF_TOKEN (or log in with huggingface-cli) first"; exit 1; }
  printf '%s' "$TOK" | "${SSH[@]}" 'umask 077; mkdir -p ~/.cache/huggingface; cat > ~/.cache/huggingface/token; wc -c < ~/.cache/huggingface/token | sed "s/^/token bytes: /"'
fi

if want mur; then
  echo "== mur (latest release, into ~/bin)"
  # Murmur's installer checks the release checksum and runs the binary once before installing it.
  v=$("${SSH[@]}" 'curl -fsSL https://install.murmur.rs -o /tmp/mur-install.sh && MUR_INSTALL_DIR=$HOME/bin sh /tmp/mur-install.sh >/dev/null
    ~/bin/mur version | awk "NR==1{print \$2}" | sed "s/-.*//"')
  awk -v a="$v" 'BEGIN { split(a, x, "."); exit !(x[1] > 0 || x[2] >= 14) }' || { echo "mur $v on the machine is older than 0.14.0"; exit 1; }
  echo "mur $v"
fi

if want delegate; then
  echo "== cgroup delegation for mur (cpu and io are not delegated to user sessions by default on Ubuntu 22.04)"
  # Restarting the user's systemd manager stops that user's user services: use a machine or user dedicated to the run.
  "${SSH[@]}" 'sudo mkdir -p /etc/systemd/system/user@.service.d
    printf "[Service]\nDelegate=memory pids cpu io\n" | sudo tee /etc/systemd/system/user@.service.d/delegate.conf >/dev/null
    sudo systemctl daemon-reload; sudo systemctl restart "user@$(id -u).service"; sleep 2
    cat "/sys/fs/cgroup/user.slice/user-$(id -u).slice/cgroup.subtree_control"; sudo loginctl enable-linger "$(id -un)"'
fi

if want vllm; then
  echo "== vllm"
  "${SSH[@]}" 'test -x ~/venv/bin/vllm || (python3 -m venv ~/venv && ~/venv/bin/pip install -q --upgrade pip && ~/venv/bin/pip install -q vllm==0.31.0 ninja)
    ~/venv/bin/vllm --version; nvidia-smi --query-gpu=name,memory.total --format=csv,noheader'
fi

if want models; then
  echo "== models (both, bf16)"
  "${SSH[@]}" '~/venv/bin/pip install -q "huggingface_hub[cli]" >/dev/null 2>&1 || true
    for m in meta-llama/Llama-3.1-8B-Instruct marcelbinz/Llama-3.1-Minitaur-8B; do
      ~/venv/bin/hf download "$m" --exclude "original/*" --quiet >/dev/null && echo "ok $m"
    done; du -sh ~/.cache/huggingface/hub'
fi

if want serve; then
  echo "== serve both on one GPU, localhost only"
  cat > /tmp/serve.sh.$$ <<'EOS'
#!/bin/bash
export PATH=$HOME/venv/bin:/usr/local/cuda/bin:$PATH CUDA_HOME=/usr/local/cuda
pkill -f "[v]llm serve" || true; sleep 2
for spec in "meta-llama/Llama-3.1-8B-Instruct llama31-8b-instruct 8000 llama" "marcelbinz/Llama-3.1-Minitaur-8B minitaur-8b 8001 minitaur"; do
  set -- $spec
  nohup ~/venv/bin/vllm serve "$1" --served-model-name "$2" --host 127.0.0.1 --port "$3" \
    --gpu-memory-utilization 0.45 --max-model-len 8192 --enable-prefix-caching > ~/vllm-"$4".log 2>&1 &
  for i in $(seq 1 120); do curl -sf http://127.0.0.1:$3/v1/models >/dev/null && echo "port $3 up ($2)" && break; sleep 5; done
done
nvidia-smi --query-gpu=memory.used,memory.total --format=csv,noheader
EOS
  scp -q "${SSHO[@]}" /tmp/serve.sh.$$ "$TARGET":~/serve.sh; rm -f /tmp/serve.sh.$$
  "${SSH[@]}" 'chmod +x ~/serve.sh; nohup ~/serve.sh > ~/serve.out 2>&1 < /dev/null &'
  echo "serving started on the machine, progress: ssh ... 'cat ~/serve.out'"
fi
echo "bootstrap step '$step' done"
