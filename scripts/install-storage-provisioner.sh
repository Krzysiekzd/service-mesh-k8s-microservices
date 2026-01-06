#!/bin/bash
# install-storage-provisioner.sh - Install local-path storage provisioner
# This script installs the storage provisioner for persistent volumes in Kubernetes

set -euo pipefail

# Configuration - can be overridden by environment variables
ZONE="${ZONE:-europe-central2-a}"
PROJECT_ID="${PROJECT_ID:- }" #🐸

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

log_info() {
    echo -e "${BLUE}[INFO]${NC} $1"
}

log_success() {
    echo -e "${GREEN}[SUCCESS]${NC} $1"
}

log_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

# Usage information
usage() {
    cat << EOF
Usage: $0 [options]

Install local-path storage provisioner for Kubernetes persistent volumes.

Options:
    --help              Show this help message

Environment Variables:
    ZONE            GCP zone (default: europe-central2-a)
    PROJECT_ID      GCP project ID (default:  ) #🐸

Examples:
    $0                  # Install storage provisioner

EOF
    exit 0
}

# Parse arguments
while [[ $# -gt 0 ]]; do
    case "${1}" in
        --help)
            usage
            ;;
        *)
            log_error "Unknown option: ${1}"
            usage
            ;;
    esac
done

log_info "Installing local-path storage provisioner..."
log_info "Zone: ${ZONE}, Project: ${PROJECT_ID}"

# Check if storage provisioner is already installed
log_info "Checking if storage provisioner is already installed..."
if gcloud compute ssh control-plane --zone "${ZONE}" --command \
    "sudo kubectl get namespace local-path-storage --kubeconfig /etc/kubernetes/admin.conf" \
    2>&1 | grep -v "^Warning:" | grep -q "local-path-storage"; then
    
    log_warning "Storage provisioner namespace already exists"
    
    # Check if it's running
    if gcloud compute ssh control-plane --zone "${ZONE}" --command \
        "sudo kubectl get pods -n local-path-storage -l app=local-path-provisioner --kubeconfig /etc/kubernetes/admin.conf" \
        2>&1 | grep -v "^Warning:" | grep -q "Running"; then
        
        log_success "Storage provisioner is already running"
        log_info "Checking storage class status..."
        
        gcloud compute ssh control-plane --zone "${ZONE}" --command \
            "sudo kubectl get storageclass --kubeconfig /etc/kubernetes/admin.conf" \
            2>&1 | grep -v "^Warning:"
        
        exit 0
    fi
fi

# Install storage provisioner
log_info "Installing local-path storage provisioner..."
if gcloud compute ssh control-plane --zone "${ZONE}" --command \
    "sudo kubectl apply -f https://raw.githubusercontent.com/rancher/local-path-provisioner/v0.0.28/deploy/local-path-storage.yaml --kubeconfig /etc/kubernetes/admin.conf" \
    2>&1 | grep -v "^Warning:"; then
    
    log_success "Storage provisioner manifests applied"
else
    log_error "Failed to apply storage provisioner manifests"
    exit 1
fi

# Wait for storage provisioner pod to be ready
log_info "Waiting for storage provisioner pod to be ready..."
sleep 5

MAX_ATTEMPTS=30
ATTEMPT=1

while [ $ATTEMPT -le $MAX_ATTEMPTS ]; do
    log_info "Attempt $ATTEMPT/$MAX_ATTEMPTS: Checking storage provisioner pod status..."
    
    if gcloud compute ssh control-plane --zone "${ZONE}" --command \
        "sudo kubectl get pods -n local-path-storage -l app=local-path-provisioner --kubeconfig /etc/kubernetes/admin.conf" \
        2>&1 | grep -v "^Warning:" | grep -q "Running"; then
        
        log_success "Storage provisioner pod is running!"
        break
    fi
    
    log_info "Storage provisioner pod not ready yet, waiting 10 seconds..."
    sleep 10
    ((ATTEMPT++))
done

if [ $ATTEMPT -gt $MAX_ATTEMPTS ]; then
    log_error "Storage provisioner pod failed to become ready"
    exit 1
fi

# Set local-path as default storage class
log_info "Setting local-path as default storage class..."
if gcloud compute ssh control-plane --zone "${ZONE}" --command \
    "sudo kubectl patch storageclass local-path -p '{\"metadata\": {\"annotations\":{\"storageclass.kubernetes.io/is-default-class\":\"true\"}}}' --kubeconfig /etc/kubernetes/admin.conf" \
    2>&1 | grep -v "^Warning:"; then
    
    log_success "local-path set as default storage class"
else
    log_error "Failed to set default storage class"
    exit 1
fi

# Show storage class status
echo ""
log_success "Storage provisioner installation complete!"
echo ""
log_info "Storage classes:"
gcloud compute ssh control-plane --zone "${ZONE}" --command \
    "sudo kubectl get storageclass --kubeconfig /etc/kubernetes/admin.conf" \
    2>&1 | grep -v "^Warning:"

echo ""
log_info "Storage provisioner pods:"
gcloud compute ssh control-plane --zone "${ZONE}" --command \
    "sudo kubectl get pods -n local-path-storage --kubeconfig /etc/kubernetes/admin.conf" \
    2>&1 | grep -v "^Warning:"

echo ""
log_info "Now you can deploy applications that require persistent volumes!"
log_info "Example: Deploy baseline with databases:"
log_info "  bash scripts/deploy.sh baseline"
