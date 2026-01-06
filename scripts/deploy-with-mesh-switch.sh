#!/bin/bash
# deploy-with-mesh-switch.sh - Enhanced deployment script with proper mesh on/off switching
# This script properly handles switching between baseline and mesh configurations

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

Deploy Kubernetes manifests to the cluster with proper mesh switching.

Arguments:
    overlay         Overlay to deploy: baseline or mesh (default: baseline)

Options:
    --skip-pod-restart    Don't automatically restart pods (not recommended)
    --skip-validation     Skip pre-deployment validation checks
    --help                Show this help message

Environment Variables:
    ZONE            GCP zone (default: europe-central2-a)
    PROJECT_ID      GCP project ID (default:  ) #🐸
    REGISTRY        Docker registry (default: europe-central2-docker.pkg.dev)
    ARTIFACT_REPO   Artifact repository name (default: containers)

Examples:
    $0 baseline    # Switch to baseline (mesh OFF) - will restart pods
    $0 mesh        # Switch to mesh (mesh ON) - will restart pods

Note: Switching modes will always restart app pods to ensure proper configuration.
      Use --skip-pod-restart only if you know what you're doing.

EOF
    exit 0
}

# Parse arguments
SKIP_POD_RESTART=false
SKIP_VALIDATION=false

while [[ $# -gt 1 ]]; do
    case "${2}" in
        --skip-pod-restart)
            SKIP_POD_RESTART=true
            shift
            ;;
        --skip-validation)
            SKIP_VALIDATION=true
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

# Validation checks
if [[ "${SKIP_VALIDATION}" == "false" ]]; then
    log_info "Running pre-deployment validation..."
    
    if [[ "${OVERLAY}" == "mesh" ]]; then
        # Check if Istio is installed
        log_info "Checking if Istio is installed..."
        if ! gcloud compute ssh control-plane --zone "${ZONE}" --command \
            "sudo kubectl get namespace istio-system --kubeconfig /etc/kubernetes/admin.conf" \
            &> /dev/null; then
            log_error "Istio is not installed! Cannot deploy mesh overlay."
            log_error "Please install Istio first:"
            log_error "  1. SSH to control-plane: gcloud compute ssh control-plane --zone ${ZONE}"
            log_error "  2. Install Istio: curl -L https://istio.io/downloadIstio | sh -"
            log_error "  3. Run: cd istio-* && export PATH=\$PWD/bin:\$PATH"
            log_error "  4. Run: istioctl install --set profile=minimal -y"
            exit 1
        fi
        log_success "Istio is installed"
        
        # Check if istiod is running
        log_info "Checking if Istio control plane is healthy..."
        if ! gcloud compute ssh control-plane --zone "${ZONE}" --command \
            "sudo kubectl get pods -n istio-system -l app=istiod --kubeconfig /etc/kubernetes/admin.conf" \
            | grep -q "Running"; then
            log_error "Istio control plane (istiod) is not running!"
            exit 1
        fi
        log_success "Istio control plane is healthy"
    fi
fi

# Build manifests
OUTPUT_FILE="/tmp/${OVERLAY}-manifests-$(date +%Y%m%d-%H%M%S).yaml"

log_info "Building manifests from ${MANIFESTS_DIR}..."

cd "${MANIFESTS_DIR}"

# Check if kustomize is available
if ! command -v kustomize &> /dev/null; then
    log_error "kustomize is not installed. Please install it first."
    exit 1
fi

# Build with kustomize (images are now hardcoded in manifests)
log_info "Running kustomize build..."
kustomize build . > "${OUTPUT_FILE}"

# Verify manifests were generated
if [[ ! -s "${OUTPUT_FILE}" ]]; then
    log_error "Failed to generate manifests file"
    exit 1
fi

log_success "Manifests built successfully: ${OUTPUT_FILE}"
log_info "Manifest size: $(wc -l < "${OUTPUT_FILE}") lines"

# Show image references
log_info "Images in manifests:"
grep "image:" "${OUTPUT_FILE}" | grep "europe-central2-docker.pkg.dev" | sort -u | sed 's/^/  /' || echo "  (no custom images found)"

# Copy manifests to control plane
REMOTE_FILE="/tmp/$(basename "${OUTPUT_FILE}")"
log_info "Copying manifests to control-plane..."
gcloud compute scp "${OUTPUT_FILE}" control-plane:"${REMOTE_FILE}" --zone "${ZONE}" 2>&1 | grep -v "^Warning:" || true
log_success "Manifests copied to control-plane:${REMOTE_FILE}"

# Pre-apply cleanup when switching to baseline (must happen BEFORE applying manifests)
if [[ "${OVERLAY}" == "baseline" ]]; then
    log_info "Switching to baseline mode - cleaning up mesh resources BEFORE applying manifests..."
    
    # Delete custom Istio ingress gateway service to free up NodePort 30080
    if gcloud compute ssh control-plane --zone "${ZONE}" --command \
        "sudo kubectl get svc -n istio-system istio-ingressgateway --kubeconfig /etc/kubernetes/admin.conf 2>/dev/null | grep -q 30080" \
        2>/dev/null; then
        log_warning "Deleting custom Istio ingress gateway service to free NodePort 30080..."
        gcloud compute ssh control-plane --zone "${ZONE}" --command \
            "sudo kubectl delete svc -n istio-system istio-ingressgateway --kubeconfig /etc/kubernetes/admin.conf 2>/dev/null || true" \
            2>&1 | grep -v "^Warning:" || true
        sleep 2
    fi
    
    # Delete api-gateway service if it exists as ClusterIP (so it can be recreated as NodePort)
    if gcloud compute ssh control-plane --zone "${ZONE}" --command \
        "sudo kubectl get svc -n app api-gateway --kubeconfig /etc/kubernetes/admin.conf 2>/dev/null | grep -q ClusterIP" \
        2>/dev/null; then
        log_warning "Deleting api-gateway ClusterIP service (will be recreated as NodePort)..."
        gcloud compute ssh control-plane --zone "${ZONE}" --command \
            "sudo kubectl delete svc -n app api-gateway --kubeconfig /etc/kubernetes/admin.conf 2>/dev/null || true" \
            2>&1 | grep -v "^Warning:" || true
        sleep 1
    fi
    
    # Check if mesh gateway resources exist
    if gcloud compute ssh control-plane --zone "${ZONE}" --command \
        "sudo kubectl get gateway -n app --kubeconfig /etc/kubernetes/admin.conf 2>/dev/null" \
        &> /dev/null; then
        log_warning "Found Istio Gateway resources, removing them..."
        gcloud compute ssh control-plane --zone "${ZONE}" --command \
            "sudo kubectl delete gateway --all -n app --kubeconfig /etc/kubernetes/admin.conf 2>/dev/null || true" \
            2>&1 | grep -v "^Warning:" || true
    fi
    
    if gcloud compute ssh control-plane --zone "${ZONE}" --command \
        "sudo kubectl get virtualservice -n app --kubeconfig /etc/kubernetes/admin.conf 2>/dev/null" \
        &> /dev/null; then
        log_warning "Found Istio VirtualService resources, removing them..."
        gcloud compute ssh control-plane --zone "${ZONE}" --command \
            "sudo kubectl delete virtualservice --all -n app --kubeconfig /etc/kubernetes/admin.conf 2>/dev/null || true" \
            2>&1 | grep -v "^Warning:" || true
    fi
    
    log_success "Pre-apply cleanup complete - NodePort 30080 is now available"
fi

# Apply manifests
log_info "Applying manifests to cluster..."
gcloud compute ssh control-plane --zone "${ZONE}" --command \
    "sudo kubectl apply -f ${REMOTE_FILE} --kubeconfig /etc/kubernetes/admin.conf" \
    2>&1 | grep -v "^Warning:" || true
log_success "Manifests applied successfully"

# Restart pods to apply changes (sidecar injection/removal)
if [[ "${SKIP_POD_RESTART}" == "false" ]]; then
    if [[ "${OVERLAY}" == "mesh" ]]; then
        log_warning "Switching to MESH mode - pods will be restarted to inject Istio sidecars"
    else
        log_warning "Switching to BASELINE mode - pods will be restarted to remove Istio sidecars"
    fi
    
    log_info "Deleting all pods in app namespace to force recreation with correct configuration..."
    gcloud compute ssh control-plane --zone "${ZONE}" --command \
        "sudo kubectl delete pods --all -n app --kubeconfig /etc/kubernetes/admin.conf" \
        2>&1 | grep -v "^Warning:" || true
    log_success "Pods deleted, new pods will be created automatically"
    
    log_info "Waiting 30 seconds for pods to start..."
    sleep 30
else
    log_warning "Skipping pod restart - pods will NOT have correct sidecar configuration!"
    log_warning "You must manually restart pods for changes to take effect:"
    log_warning "  kubectl delete pods --all -n app"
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

# Show mesh-specific status if in mesh mode
if [[ "${OVERLAY}" == "mesh" ]]; then
    echo ""
    log_info "=== Istio Sidecar Status ==="
    log_info "Checking if pods have Istio sidecars..."
    
    # Wait a bit more for sidecars to fully initialize
    sleep 10
    
    gcloud compute ssh control-plane --zone "${ZONE}" --command \
        "sudo kubectl get pods -n app -o jsonpath='{range .items[*]}{.metadata.name}{\"\\t\"}{.spec.containers[*].name}{\"\\n\"}{end}' --kubeconfig /etc/kubernetes/admin.conf" \
        2>&1 | grep -v "^Warning:" || true
    
    echo ""
    log_info "Pods with 'istio-proxy' container have sidecars injected."
fi

echo ""
log_success "Deployment complete!"
log_info "Manifest file saved at: ${OUTPUT_FILE}"
log_info ""

if [[ "${OVERLAY}" == "mesh" ]]; then
    log_success "✅ Service mesh is now ENABLED"
    log_info "Verify sidecar injection: kubectl get pods -n app -o jsonpath='{.items[0].spec.containers[*].name}'"
    log_info "Check Istio proxy logs: kubectl logs -n app <pod-name> -c istio-proxy"
else
    log_success "✅ Service mesh is now DISABLED"
    log_info "Pods should have only 1 container (no istio-proxy sidecar)"
fi

log_info ""
log_info "Useful commands:"
log_info "  View app logs:  gcloud compute ssh control-plane --zone ${ZONE} -- sudo kubectl logs -n app <pod-name> --kubeconfig /etc/kubernetes/admin.conf"
log_info "  Check events:   gcloud compute ssh control-plane --zone ${ZONE} -- sudo kubectl get events -n app --sort-by='.lastTimestamp' --kubeconfig /etc/kubernetes/admin.conf"
