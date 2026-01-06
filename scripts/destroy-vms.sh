#!/usr/bin/env bash
set -euo pipefail

PROJECT_ID=${1:-$(gcloud config get-value project 2>/dev/null)}
ZONE=${2:-"europe-central2-a"}

instances=(control-plane app-worker-1 app-worker-2 data-worker loadgen)

echo "About to permanently delete instances in project $PROJECT_ID zone $ZONE:" >&2
printf '  %s\n' "${instances[@]}" >&2
read -r -p "Type DELETE to continue: " confirm
if [[ "$confirm" != "DELETE" ]]; then
  echo "Aborted." >&2
  exit 1
fi

for i in "${instances[@]}"; do
  echo "Deleting $i" >&2
  gcloud compute instances delete "$i" --project "$PROJECT_ID" --zone "$ZONE" --quiet || {
    echo "Failed to delete $i" >&2
  }
done

echo "Deletion process finished." >&2
