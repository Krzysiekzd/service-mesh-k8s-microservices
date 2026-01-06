#!/usr/bin/env bash
set -euo pipefail

PROJECT_ID=${1:-$(gcloud config get-value project 2>/dev/null)}
if [[ -z "${PROJECT_ID}" ]]; then
  echo "Project ID not found. Pass explicitly as first arg or set gcloud config." >&2
  exit 1
fi

APIS=(
  compute.googleapis.com
  artifactregistry.googleapis.com
  iam.googleapis.com
  billingbudgets.googleapis.com
  iap.googleapis.com
)

echo "Enabling APIs in project: ${PROJECT_ID}" >&2
for api in "${APIS[@]}"; do
  echo "-> ${api}" >&2
  gcloud services enable "${api}" --project "${PROJECT_ID}" || true
done

echo "Done." >&2
