#!/bin/bash
# cleanup-cluster.sh - Clean up old ReplicaSets and failing pods
# This script removes old ReplicaSets and recreates pods cleanly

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

Clean up old ReplicaSets and failing pods in the Kubernetes cluster.

Options:
    --namespace <ns>    Clean specific namespace only (default: app)
    --delete-all-pods   Delete ALL pods in the namespace and let them recreate
    --force             Skip confirmation prompt
    --help              Show this help message

Environment Variables:
    ZONE            GCP zone (default: europe-central2-a)
    PROJECT_ID      GCP project ID (default:  ) #🐸

Examples:
    $0                              # Clean app namespace
    $0 --namespace data             # Clean data namespace
    $0 --delete-all-pods --force    # Delete all pods without confirmation

EOF
    exit 0
}

# Parse arguments
NAMESPACE="app"
DELETE_ALL_PODS=false
FORCE=false

while [[ $# -gt 0 ]]; do
    case "${1}" in
        --namespace)
            NAMESPACE="${2}"
            shift 2
            ;;
        --delete-all-pods)
            DELETE_ALL_PODS=true
            shift
            ;;
        --force)
            FORCE=true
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

# Function to run kubectl commands on control plane
run_kubectl() {
    gcloud compute ssh control-plane --zone "${ZONE}" --command \
        "sudo kubectl $* --kubeconfig /etc/kubernetes/admin.conf" \
        2>&1 | grep -v "^Warning:" || true
}

log_info "Starting cluster cleanup for namespace: ${NAMESPACE}"

# Show current state
log_info "Current pod status:"
run_kubectl get pods -n "${NAMESPACE}" 2>/dev/null || log_warning "No pods found in namespace ${NAMESPACE}"

echo ""
log_info "Current ReplicaSets:"
run_kubectl get replicasets -n "${NAMESPACE}" 2>/dev/null || log_warning "No ReplicaSets found in namespace ${NAMESPACE}"

# Confirm action unless --force is used
if [[ "${FORCE}" == "false" ]]; then
    echo ""
    log_warning "This will clean up old ReplicaSets and may delete pods."
    if [[ "${DELETE_ALL_PODS}" == "true" ]]; then
        log_warning "⚠️  ALL PODS in namespace '${NAMESPACE}' will be deleted!"
    fi
    echo ""
    read -p "Do you want to continue? (yes/no): " -r
    if [[ ! $REPLY =~ ^[Yy]es$ ]]; then
        log_info "Cleanup cancelled."
        exit 0
    fi
fi

echo ""
log_info "Starting cleanup process..."

# Step 1: Scale down all deployments to 0
log_info "Step 1: Scaling down all deployments to 0..."
DEPLOYMENTS=$(run_kubectl get deployments -n "${NAMESPACE}" -o jsonpath='{.items[*].metadata.name}' 2>/dev/null || echo "")

if [[ -n "${DEPLOYMENTS}" ]]; then
    for deployment in ${DEPLOYMENTS}; do
        log_info "  Scaling down ${deployment}..."
        run_kubectl scale deployment "${deployment}" --replicas=0 -n "${NAMESPACE}" 2>/dev/null || true
    done
    log_success "All deployments scaled down"
    
    # Wait for pods to terminate
    log_info "Waiting for pods to terminate..."
    sleep 10
else
    log_warning "No deployments found in namespace ${NAMESPACE}"
fi

# Step 2: Delete all pods if requested
if [[ "${DELETE_ALL_PODS}" == "true" ]]; then
    log_info "Step 2: Deleting all remaining pods..."
    run_kubectl delete pods --all -n "${NAMESPACE}" --grace-period=0 --force 2>/dev/null || true
    log_success "All pods deleted"
    sleep 5
fi

# Step 3: Delete all ReplicaSets
log_info "Step 3: Deleting all ReplicaSets..."
REPLICASETS=$(run_kubectl get replicasets -n "${NAMESPACE}" -o jsonpath='{.items[*].metadata.name}' 2>/dev/null || echo "")

if [[ -n "${REPLICASETS}" ]]; then
    for rs in ${REPLICASETS}; do
        log_info "  Deleting ReplicaSet ${rs}..."
        run_kubectl delete replicaset "${rs}" -n "${NAMESPACE}" 2>/dev/null || true
    done
    log_success "All ReplicaSets deleted"
else
    log_info "No ReplicaSets to delete"
fi

# Wait a bit for cleanup
sleep 5

# Step 4: Scale deployments back up to 1
log_info "Step 4: Scaling deployments back up to 1 replica..."

if [[ -n "${DEPLOYMENTS}" ]]; then
    for deployment in ${DEPLOYMENTS}; do
        log_info "  Scaling up ${deployment}..."
        run_kubectl scale deployment "${deployment}" --replicas=1 -n "${NAMESPACE}" 2>/dev/null || true
    done
    log_success "All deployments scaled back up"
    
    # Wait for new pods to be created
    log_info "Waiting for new pods to be created..."
    sleep 15
else
    log_warning "No deployments to scale up"
fi

# Show final state
echo ""
log_success "Cleanup complete!"
echo ""
log_info "Current pod status:"
run_kubectl get pods -n "${NAMESPACE}" -o wide

echo ""
log_info "Current ReplicaSets:"
run_kubectl get replicasets -n "${NAMESPACE}"

echo ""
log_info "Deployments:"
run_kubectl get deployments -n "${NAMESPACE}"

echo ""
log_info "If pods are still failing, check:"
log_info "  1. Image availability: gcloud artifacts docker images list ${REGISTRY}/${PROJECT_ID}/containers"
log_info "  2. Pod logs: ./scripts/check-pods.sh --namespace ${NAMESPACE} --logs"
log_info "  3. Events: ./scripts/check-pods.sh --namespace ${NAMESPACE} --events"
