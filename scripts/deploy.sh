#!/bin/bash
# deploy.sh - Automated deployment script for baseline/mesh overlays
# This script builds manifests, substitutes variables, copies to control plane, and applies them

set -euo pipefail

# Configuration - can be overridden by environment variables
ZONE="${ZONE:-europe-central2-a}"
PROJECT_ID="${PROJECT_ID:- }" #🐸
REGISTRY="${REGISTRY:-europe-central2-docker.pkg.dev}"
ARTIFACT_REPO="${ARTIFACT_REPO:-containers}"
OVERLAY="${1:-baseline}"  # baseline or mesh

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
Usage: $0 [overlay] [options]

Deploy Kubernetes manifests to the cluster.

Arguments:
    overlay         Overlay to deploy: baseline or mesh (default: baseline)

Options:
    --restart-pods  Delete all pods after applying manifests to force image pull
    --restart-services  Restart Docker/kubelet services on worker nodes
    --no-build      Skip building manifests, use existing /tmp file
    --help          Show this help message

Environment Variables:
    ZONE            GCP zone (default: europe-central2-a)
    PROJECT_ID      GCP project ID (default:  ) #🐸
    REGISTRY        Docker registry (default: europe-central2-docker.pkg.dev)
    ARTIFACT_REPO   Artifact repository name (default: containers)

Examples:
    $0 baseline                    # Deploy baseline overlay
    $0 mesh                        # Deploy mesh overlay
    $0 baseline --restart-pods     # Deploy and restart all pods
    $0 baseline --restart-services # Deploy and restart worker node services

EOF
    exit 0
}

# Parse arguments
RESTART_PODS=false
RESTART_SERVICES=false
NO_BUILD=false

while [[ $# -gt 1 ]]; do
    case "${2}" in
        --restart-pods)
            RESTART_PODS=true
            shift
            ;;
        --restart-services)
            RESTART_SERVICES=true
            shift
            ;;
        --no-build)
            NO_BUILD=true
            shift
            ;;
        --help)
            usage
            ;;
        *)
            log_error "Unknown option: ${2}"
            usage
            ;;
    esac
done

if [[ "${1:-}" == "--help" ]]; then
    usage
fi

# Validate overlay
if [[ "${OVERLAY}" != "baseline" && "${OVERLAY}" != "mesh" ]]; then
    log_error "Invalid overlay: ${OVERLAY}. Must be 'baseline' or 'mesh'"
    exit 1
fi

log_info "Starting deployment for overlay: ${OVERLAY}"
log_info "Configuration: ZONE=${ZONE}, PROJECT=${PROJECT_ID}, REGISTRY=${REGISTRY}"

# Get script directory and repo root
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
MANIFESTS_DIR="${REPO_ROOT}/kubernetes/manifests/overlays/${OVERLAY}"

# Check if manifests directory exists
if [[ ! -d "${MANIFESTS_DIR}" ]]; then
    log_error "Manifests directory not found: ${MANIFESTS_DIR}"
    exit 1
fi

# Build manifests
OUTPUT_FILE="/tmp/${OVERLAY}-manifests-$(date +%Y%m%d-%H%M%S).yaml"

if [[ "${NO_BUILD}" == "false" ]]; then
    log_info "Building manifests from ${MANIFESTS_DIR}..."
    
    cd "${MANIFESTS_DIR}"
    
    # Check if kustomize is available
    if ! command -v kustomize &> /dev/null; then
        log_error "kustomize is not installed. Please install it first."
        exit 1
    fi
    
    # Build with kustomize and substitute environment variables
    log_info "Running kustomize build..."
    kustomize build . | \
        REGISTRY="${REGISTRY}" PROJECT="${PROJECT_ID}" envsubst '$REGISTRY $PROJECT' > "${OUTPUT_FILE}"
    
    # Fix image paths to include artifact repository name
    log_info "Fixing image paths to include /${ARTIFACT_REPO}/..."
    sed -i "s|${REGISTRY}/${PROJECT_ID}/\([^:]*\):|\
${REGISTRY}/${PROJECT_ID}/${ARTIFACT_REPO}/\1:|g" "${OUTPUT_FILE}"
    
    # Verify manifests were generated
    if [[ ! -s "${OUTPUT_FILE}" ]]; then
        log_error "Failed to generate manifests file"
        exit 1
    fi
    
    log_success "Manifests built successfully: ${OUTPUT_FILE}"
    log_info "Manifest size: $(wc -l < "${OUTPUT_FILE}") lines"
    
    # Show image references
    log_info "Images in manifests:"
    grep "image:" "${OUTPUT_FILE}" | grep "${REGISTRY}" | sort -u | sed 's/^/  /'
else
    log_warning "Skipping manifest build (--no-build specified)"
    # Find most recent manifest file
    OUTPUT_FILE=$(ls -t /tmp/${OVERLAY}-manifests-*.yaml 2>/dev/null | head -1)
    if [[ -z "${OUTPUT_FILE}" ]]; then
        log_error "No existing manifest file found in /tmp"
        exit 1
    fi
    log_info "Using existing manifest file: ${OUTPUT_FILE}"
fi

# Copy manifests to control plane
REMOTE_FILE="/tmp/$(basename "${OUTPUT_FILE}")"
log_info "Copying manifests to control-plane..."
gcloud compute scp "${OUTPUT_FILE}" control-plane:"${REMOTE_FILE}" --zone "${ZONE}" 2>&1 | grep -v "^Warning:" || true
log_success "Manifests copied to control-plane:${REMOTE_FILE}"

# Restart services on worker nodes if requested
if [[ "${RESTART_SERVICES}" == "true" ]]; then
    log_info "Restarting Docker, cri-dockerd, and kubelet on worker nodes..."
    
    for worker in app-worker-1 app-worker-2 data-worker; do
        log_info "Restarting services on ${worker}..."
        gcloud compute ssh "${worker}" --zone "${ZONE}" --command \
            "sudo systemctl restart docker && sudo systemctl restart cri-docker && sudo systemctl restart kubelet" \
            2>&1 | grep -v "^Warning:" || true
        log_success "Services restarted on ${worker}"
    done
    
    # Wait for nodes to stabilize
    log_info "Waiting 10 seconds for nodes to stabilize..."
    sleep 10
fi

# Apply manifests
log_info "Applying manifests to cluster..."
gcloud compute ssh control-plane --zone "${ZONE}" --command \
    "sudo kubectl apply -f ${REMOTE_FILE} --kubeconfig /etc/kubernetes/admin.conf" \
    2>&1 | grep -v "^Warning:" || true
log_success "Manifests applied successfully"

# Restart pods if requested
if [[ "${RESTART_PODS}" == "true" ]]; then
    log_info "Deleting all pods in app namespace to force recreation..."
    gcloud compute ssh control-plane --zone "${ZONE}" --command \
        "sudo kubectl delete pods --all -n app --kubeconfig /etc/kubernetes/admin.conf" \
        2>&1 | grep -v "^Warning:" || true
    log_success "Pods deleted, new pods will be created automatically"
    
    log_info "Waiting 15 seconds for pods to start..."
    sleep 15
fi

# Show deployment status
log_info "Checking deployment status..."
echo ""
log_info "=== Nodes Status ==="
gcloud compute ssh control-plane --zone "${ZONE}" --command \
    "sudo kubectl get nodes --kubeconfig /etc/kubernetes/admin.conf" \
    2>&1 | grep -v "^Warning:"

echo ""
log_info "=== App Namespace Pods ==="
gcloud compute ssh control-plane --zone "${ZONE}" --command \
    "sudo kubectl get pods -n app --kubeconfig /etc/kubernetes/admin.conf" \
    2>&1 | grep -v "^Warning:"

echo ""
log_info "=== Data Namespace Pods ==="
gcloud compute ssh control-plane --zone "${ZONE}" --command \
    "sudo kubectl get pods -n data --kubeconfig /etc/kubernetes/admin.conf" \
    2>&1 | grep -v "^Warning:"

echo ""
log_success "Deployment complete!"
log_info "Manifest file saved at: ${OUTPUT_FILE}"
log_info ""
log_info "Useful commands:"
log_info "  View app logs:  gcloud compute ssh control-plane --zone ${ZONE} -- sudo kubectl logs -n app <pod-name> --kubeconfig /etc/kubernetes/admin.conf"
log_info "  Check events:   gcloud compute ssh control-plane --zone ${ZONE} -- sudo kubectl get events -n app --sort-by='.lastTimestamp' --kubeconfig /etc/kubernetes/admin.conf"
log_info "  Describe pod:   gcloud compute ssh control-plane --zone ${ZONE} -- sudo kubectl describe pod -n app <pod-name> --kubeconfig /etc/kubernetes/admin.conf"
