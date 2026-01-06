#!/usr/bin/env bash
set -euo pipefail

PROJECT_ID=${1:-$(gcloud config get-value project 2>/dev/null)}
ZONE=${2:-"europe-central2-a"}
USER=${3:-$USER}

instances=(control-plane app-worker-1 app-worker-2 data-worker loadgen)

for i in "${instances[@]}"; do
  echo "gcloud compute ssh --project $PROJECT_ID --zone $ZONE $i -- -l $USER"

done
