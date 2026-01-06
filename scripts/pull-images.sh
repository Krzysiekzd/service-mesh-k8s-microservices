#!/bin/bash
# pull-images.sh - Pre-pull container images on worker nodes
# This script pulls all microservice images directly on worker nodes to bypass authentication issues

set -euo pipefail

# Configuration - can be overridden by environment variables
ZONE="${ZONE:-europe-central2-a}"
PROJECT_ID="${PROJECT_ID:- }" #🐸
REGISTRY="${REGISTRY:-europe-central2-docker.pkg.dev}"
ARTIFACT_REPO="${ARTIFACT_REPO:-containers}"
TAG="latest"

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

Pre-pull container images on all worker nodes.

Options:
    --tag TAG       Image tag to pull (default: latest)
    --parallel      Pull images on all workers in parallel
    --help          Show this help message

Environment Variables:
    ZONE            GCP zone (default: europe-central2-a)
    PROJECT_ID      GCP project ID (default:  ) #🐸
    REGISTRY        Docker registry (default: europe-central2-docker.pkg.dev)
    ARTIFACT_REPO   Artifact repository name (default: containers)
    TAG             Image tag (default: latest)

Examples:
    $0                      # Pull latest images
    $0 --tag v1.0           # Pull v1.0 images
    $0 --parallel           # Pull images in parallel on all workers

EOF
    exit 0
}

# Parse arguments
PARALLEL=false

while [[ $# -gt 0 ]]; do
    case "${1}" in
        --tag)
            TAG="${2}"
            shift 2
            ;;
        --parallel)
            PARALLEL=true
            shift
            ;;
        --help)
            usage
            ;;
        *)
            log_error "Unknown option: ${1}"
            usage
            ;;
    esac
done

# List of services to pull
SERVICES=(
    "api-gateway"
    "user-service"
    "product-service"
    "order-service"
    "inventory-service"
    "notification-service"
    "order-event-listener"
    "product-event-listener"
)

# Worker nodes
WORKERS=(
    "app-worker-1"
    "app-worker-2"
    "data-worker"
)

log_info "Starting image pull on worker nodes"
log_info "Configuration: ZONE=${ZONE}, PROJECT=${PROJECT_ID}, TAG=${TAG}"
log_info "Registry: ${REGISTRY}/${PROJECT_ID}/${ARTIFACT_REPO}"

# Function to pull images on a worker node
pull_images_on_worker() {
    local worker=$1
    log_info "Processing ${worker}..."
    
    # Build the pull commands
    local pull_commands=""
    for service in "${SERVICES[@]}"; do
        local image="${REGISTRY}/${PROJECT_ID}/${ARTIFACT_REPO}/${service}:${TAG}"
        pull_commands="${pull_commands}sudo docker pull ${image} 2>&1 | grep -E '(Pulling|Downloaded|Status|Error)' || true; "
    done
    
    # Execute pulls on the worker
    log_info "Pulling ${#SERVICES[@]} images on ${worker}..."
    if gcloud compute ssh "${worker}" --zone "${ZONE}" --command "${pull_commands}" 2>&1 | grep -v "^Warning:"; then
        log_success "Images pulled on ${worker}"
        
        # Verify images
        log_info "Verifying images on ${worker}..."
        local verify_cmd="sudo docker images --format '{{.Repository}}:{{.Tag}}' | grep '${REGISTRY}/${PROJECT_ID}/${ARTIFACT_REPO}' | wc -l"
        local count=$(gcloud compute ssh "${worker}" --zone "${ZONE}" --command "${verify_cmd}" 2>&1 | grep -v "^Warning:" | tail -1)
        log_info "${worker}: ${count} images available locally"
    else
        log_error "Failed to pull images on ${worker}"
        return 1
    fi
}

# Pull images on all workers
if [[ "${PARALLEL}" == "true" ]]; then
    log_info "Pulling images in parallel on all workers..."
    for worker in "${WORKERS[@]}"; do
        pull_images_on_worker "${worker}" &
    done
    wait
    log_success "Parallel pull complete"
else
    log_info "Pulling images sequentially on workers..."
    for worker in "${WORKERS[@]}"; do
        pull_images_on_worker "${worker}"
        echo ""
    done
fi

# Summary
echo ""
log_success "Image pull complete!"
log_info "Images pulled:"
for service in "${SERVICES[@]}"; do
    echo "  - ${REGISTRY}/${PROJECT_ID}/${ARTIFACT_REPO}/${service}:${TAG}"
done

echo ""
log_info "Next steps:"
log_info "  1. Deploy manifests: bash scripts/deploy.sh baseline"
log_info "  2. Check pod status: gcloud compute ssh control-plane --zone ${ZONE} -- sudo kubectl get pods -n app --kubeconfig /etc/kubernetes/admin.conf"
log_info "  3. If pods still fail, restart them: bash scripts/deploy.sh baseline --restart-pods"
