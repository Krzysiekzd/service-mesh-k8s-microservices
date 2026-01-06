#!/bin/bash
# install-istio.sh - Automated Istio installation script
# This script downloads and installs Istio service mesh on the Kubernetes cluster

set -euo pipefail

# Configuration
ZONE="${ZONE:-europe-central2-a}"
ISTIO_VERSION="${ISTIO_VERSION:-1.28.0}"  # Can be overridden
ISTIO_PROFILE="${ISTIO_PROFILE:-default}"  # minimal, default, or demo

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

Install Istio service mesh on the Kubernetes cluster.

Options:
    --version VERSION    Istio version to install (default: 1.28.0)
    --profile PROFILE    Istio profile: minimal, default, or demo (default: minimal)
    --check-only         Only check if Istio is installed, don't install
    --uninstall          Uninstall Istio from the cluster
    --help               Show this help message

Environment Variables:
    ZONE                 GCP zone (default: europe-central2-a)
    ISTIO_VERSION        Istio version to install
    ISTIO_PROFILE        Istio installation profile

Examples:
    $0                              # Install Istio with default profile
    $0 --profile minimal            # Install with minimal profile (control plane only)
    $0 --profile demo               # Install with demo profile (includes gateways + tracing)
    $0 --version 1.27.0             # Install specific version
    $0 --check-only                 # Check if Istio is installed
    $0 --uninstall                  # Remove Istio from cluster

Profiles:
    minimal    - Only installs Istiod (control plane), no ingress/egress gateways
    default    - Istiod + ingress gateway (recommended, required for Gateway resources)
    demo       - All components including ingress/egress gateways and tracing

EOF
    exit 0
}

# Parse arguments
CHECK_ONLY=false
UNINSTALL=false

while [[ $# -gt 0 ]]; do
    case "${1}" in
        --version)
            ISTIO_VERSION="${2}"
            shift 2
            ;;
        --profile)
            ISTIO_PROFILE="${2}"
            shift 2
            ;;
        --check-only)
            CHECK_ONLY=true
            shift
            ;;
        --uninstall)
            UNINSTALL=true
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

# Check if Istio is already installed
check_istio_installed() {
    if gcloud compute ssh control-plane --zone "${ZONE}" --command \
        "sudo kubectl get namespace istio-system --kubeconfig /etc/kubernetes/admin.conf" \
        &> /dev/null; then
        return 0  # Installed
    else
        return 1  # Not installed
    fi
}

# Check Istio health
check_istio_health() {
    log_info "Checking Istio control plane health..."
    
    if gcloud compute ssh control-plane --zone "${ZONE}" --command \
        "sudo kubectl get pods -n istio-system -l app=istiod --kubeconfig /etc/kubernetes/admin.conf" \
        | grep -q "Running"; then
        log_success "Istio control plane (istiod) is running"
        return 0
    else
        log_error "Istio control plane is not healthy"
        return 1
    fi
}

# Uninstall Istio
uninstall_istio() {
    log_warning "Uninstalling Istio from cluster..."
    
    if ! check_istio_installed; then
        log_info "Istio is not installed, nothing to uninstall"
        return 0
    fi
    
    log_info "Running istioctl uninstall..."
    gcloud compute ssh control-plane --zone "${ZONE}" --command \
        "cd istio-${ISTIO_VERSION} 2>/dev/null && sudo ./bin/istioctl uninstall --purge -y || \
         (cd ~/istio-* 2>/dev/null && sudo ./bin/istioctl uninstall --purge -y) || \
         echo 'istioctl not found, will delete namespace directly'"
    
    log_info "Deleting istio-system namespace..."
    gcloud compute ssh control-plane --zone "${ZONE}" --command \
        "sudo kubectl delete namespace istio-system --kubeconfig /etc/kubernetes/admin.conf --ignore-not-found=true" \
        2>&1 | grep -v "^Warning:" || true
    
    log_success "Istio uninstalled successfully"
}

# Main installation function
install_istio() {
    log_info "Starting Istio installation..."
    log_info "Version: ${ISTIO_VERSION}, Profile: ${ISTIO_PROFILE}, Zone: ${ZONE}"
    
    # Check if already installed
    if check_istio_installed; then
        log_warning "Istio is already installed"
        check_istio_health
        log_info ""
        log_info "To reinstall, first uninstall with: $0 --uninstall"
        return 0
    fi
    
    # Download Istio
    log_info "Downloading Istio ${ISTIO_VERSION}..."
    gcloud compute ssh control-plane --zone "${ZONE}" --command \
        "curl -L https://istio.io/downloadIstio | ISTIO_VERSION=${ISTIO_VERSION} sh -" \
        2>&1 | grep -v "^Warning:"
    
    log_success "Istio ${ISTIO_VERSION} downloaded"
    
    # Run pre-installation check
    log_info "Running Istio pre-installation check..."
    gcloud compute ssh control-plane --zone "${ZONE}" --command \
        "cd istio-${ISTIO_VERSION} && ./bin/istioctl x precheck" \
        2>&1 | grep -v "^Warning:" || true
    
    # Install Istio
    log_info "Installing Istio with profile: ${ISTIO_PROFILE}..."
    gcloud compute ssh control-plane --zone "${ZONE}" --command \
        "cd istio-${ISTIO_VERSION} && sudo ./bin/istioctl install --set profile=${ISTIO_PROFILE} -y" \
        2>&1 | grep -v "^Warning:"
    
    log_success "Istio installed successfully"
    
    # Wait for istiod to be ready
    log_info "Waiting for Istio control plane to be ready..."
    sleep 5
    
    for i in {1..30}; do
        if check_istio_health; then
            break
        fi
        if [ $i -eq 30 ]; then
            log_error "Timeout waiting for Istio control plane to be ready"
            return 1
        fi
        echo -n "."
        sleep 2
    done
    echo ""
    
    # Show installation status
    log_info ""
    log_info "=== Istio Installation Status ==="
    gcloud compute ssh control-plane --zone "${ZONE}" --command \
        "sudo kubectl get pods -n istio-system --kubeconfig /etc/kubernetes/admin.conf" \
        2>&1 | grep -v "^Warning:"
    
    echo ""
    gcloud compute ssh control-plane --zone "${ZONE}" --command \
        "sudo kubectl get svc -n istio-system --kubeconfig /etc/kubernetes/admin.conf" \
        2>&1 | grep -v "^Warning:"
    
    log_info ""
    log_success "✅ Istio service mesh is now installed and ready!"
    log_info ""
    log_info "Next steps:"
    log_info "  1. Deploy mesh overlay: ./scripts/deploy-with-mesh-switch.sh mesh"
    log_info "  2. Verify sidecar injection: kubectl get pods -n app -o jsonpath='{.items[0].spec.containers[*].name}'"
    log_info "  3. Check Istio status: kubectl get pods -n istio-system"
    log_info ""
    log_info "Useful commands:"
    log_info "  Check Istio version: gcloud compute ssh control-plane --zone ${ZONE} -- 'cd istio-${ISTIO_VERSION} && ./bin/istioctl version'"
    log_info "  Analyze mesh: gcloud compute ssh control-plane --zone ${ZONE} -- 'cd istio-${ISTIO_VERSION} && sudo ./bin/istioctl analyze -n app'"
}

# Main execution
if [[ "${UNINSTALL}" == "true" ]]; then
    uninstall_istio
    exit 0
fi

if [[ "${CHECK_ONLY}" == "true" ]]; then
    log_info "Checking Istio installation status..."
    if check_istio_installed; then
        log_success "Istio is installed"
        check_istio_health
        
        log_info ""
        log_info "Istio components:"
        gcloud compute ssh control-plane --zone "${ZONE}" --command \
            "sudo kubectl get pods -n istio-system --kubeconfig /etc/kubernetes/admin.conf" \
            2>&1 | grep -v "^Warning:"
    else
        log_warning "Istio is not installed"
        log_info "To install Istio, run: $0"
    fi
    exit 0
fi

# Install Istio
install_istio
