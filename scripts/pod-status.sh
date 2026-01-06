#!/bin/bash
# pod-status.sh - Simple one-liner to check all pod statuses sorted by node

set -euo pipefail

ZONE="${ZONE:-europe-central2-a}"

gcloud compute ssh control-plane --zone "${ZONE}" --command \
    "sudo kubectl get pods -A -o wide --sort-by=.spec.nodeName --kubeconfig /etc/kubernetes/admin.conf" \
    2>&1 | grep -v "^Warning:"
