#!/usr/bin/env bash
set -euo pipefail

PROJECT_ID=${1:-$(gcloud config get-value project 2>/dev/null)}
ZONE=${2:-"europe-central2-a"}

format='table(name, networkInterfaces[0].networkIP, networkInterfaces[0].accessConfigs[0].natIP)'

gcloud compute instances list --project "$PROJECT_ID" --zones "$ZONE" --format "$format"
