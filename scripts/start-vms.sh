#!/usr/bin/env bash
set -euo pipefail

PROJECT_ID=${1:-$(gcloud config get-value project 2>/dev/null)}
ZONE=${2:-"europe-central2-a"}

instances=(control-plane app-worker-1 app-worker-2 data-worker loadgen)

echo "Starting instances in project $PROJECT_ID zone $ZONE" >&2
for i in "${instances[@]}"; do
  gcloud compute instances start "$i" --project "$PROJECT_ID" --zone "$ZONE" || true

done
