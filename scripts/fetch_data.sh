#!/usr/bin/env bash
# Download the Twin-2K-500 files the harness needs into ./data (CC BY 4.0, see its dataset card, arXiv 2505.17479).
# The dataset is public and not gated. Nothing from it is committed to this repository.
set -euo pipefail
cd "$(dirname "$0")/.."
BASE="https://huggingface.co/datasets/LLM-Digital-Twin/Twin-2K-500/resolve/main/question_catalog_and_human_response_csv"
mkdir -p data
for f in wave1_3_response.csv wave1_3_response_label.csv question_catalog.json; do
  [ -s "data/$f" ] && { echo "have data/$f"; continue; }
  echo "fetching $f"
  curl -fL --retry 3 -o "data/$f.part" "$BASE/$f" && mv "data/$f.part" "data/$f"
done
ls -l data
