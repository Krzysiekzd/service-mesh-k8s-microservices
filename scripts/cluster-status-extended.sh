#!/bin/bash
# check-pods.sh - Check status of all pods in the Kubernetes cluster
# Provides detailed information about pod health, images, and issues

set -euo pipefail

# Configuration - can be overridden by environment variables
ZONE="${ZONE:-europe-central2-a}"
PROJECT_ID="${PROJECT_ID:- }" #🐸

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
MAGENTA='\033[0;35m'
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

log_section() {
    echo ""
    echo -e "${CYAN}================================${NC}"
    echo -e "${CYAN}$1${NC}"
    echo -e "${CYAN}================================${NC}"
}

# Usage information
usage() {
    cat << EOF
Usage: $0 [options]

Check the status of all pods in the Kubernetes cluster.

Options:
    --namespace <ns>    Check specific namespace only (default: all)
    --detailed          Show detailed pod descriptions
    --events            Show recent events
    --logs              Show logs from failed pods
    --help              Show this help message

Environment Variables:
    ZONE            GCP zone (default: europe-central2-a)
    PROJECT_ID      GCP project ID (default:  ) #🐸

Examples:
    $0                          # Check all pods in all namespaces
    $0 --namespace app          # Check only app namespace
    $0 --detailed               # Show detailed pod information
    $0 --events --logs          # Show events and logs from failed pods

EOF
    exit 0
}

# Parse arguments
NAMESPACE="all"
DETAILED=false
SHOW_EVENTS=false
SHOW_LOGS=false

while [[ $# -gt 0 ]]; do
    case "${1}" in
        --namespace)
            NAMESPACE="${2}"
            shift 2
            ;;
        --detailed)
            DETAILED=true
            shift
            ;;
        --events)
            SHOW_EVENTS=true
            shift
            ;;
        --logs)
            SHOW_LOGS=true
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

log_info "Checking pod status in cluster..."
log_info "Zone: ${ZONE}, Project: ${PROJECT_ID}"

# Function to run kubectl commands on control plane
run_kubectl() {
    gcloud compute ssh control-plane --zone "${ZONE}" --command \
        "sudo kubectl $* --kubeconfig /etc/kubernetes/admin.conf" \
        2>&1 | grep -v "^Warning:" || true
}

# Show cluster nodes status
log_section "Cluster Nodes"
run_kubectl get nodes -o wide

# Get namespaces to check
if [[ "${NAMESPACE}" == "all" ]]; then
    NAMESPACES=$(run_kubectl get namespaces -o jsonpath='{.items[*].metadata.name}')
else
    NAMESPACES="${NAMESPACE}"
fi

# Check pods in each namespace
for ns in ${NAMESPACES}; do
    log_section "Namespace: ${ns}"
    
    # Get pod count
    POD_COUNT=$(run_kubectl get pods -n "${ns}" --no-headers 2>/dev/null | wc -l || echo "0")
    
    if [[ "${POD_COUNT}" -eq 0 ]]; then
        log_info "No pods in namespace ${ns}"
        continue
    fi
    
    # Show pods with status
    echo ""
    echo -e "${MAGENTA}Pods Overview:${NC}"
    run_kubectl get pods -n "${ns}" -o wide
    
    # Count pods by status
    echo ""
    echo -e "${MAGENTA}Status Summary:${NC}"
    RUNNING=$(run_kubectl get pods -n "${ns}" --field-selector=status.phase=Running --no-headers 2>/dev/null | wc -l || echo "0")
    PENDING=$(run_kubectl get pods -n "${ns}" --field-selector=status.phase=Pending --no-headers 2>/dev/null | wc -l || echo "0")
    FAILED=$(run_kubectl get pods -n "${ns}" --field-selector=status.phase=Failed --no-headers 2>/dev/null | wc -l || echo "0")
    SUCCEEDED=$(run_kubectl get pods -n "${ns}" --field-selector=status.phase=Succeeded --no-headers 2>/dev/null | wc -l || echo "0")
    
    echo -e "  ${GREEN}Running:${NC} ${RUNNING}"
    echo -e "  ${YELLOW}Pending:${NC} ${PENDING}"
    echo -e "  ${RED}Failed:${NC} ${FAILED}"
    echo -e "  ${CYAN}Succeeded:${NC} ${SUCCEEDED}"
    
    # Show image pull errors
    IMAGE_PULL_ERRORS=$(run_kubectl get pods -n "${ns}" --no-headers 2>/dev/null | \
        grep -c "ImagePull" || echo "0")
    if [[ "${IMAGE_PULL_ERRORS}" -gt 0 ]]; then
        echo -e "  ${RED}⚠ Image Pull Errors:${NC} ${IMAGE_PULL_ERRORS}"
    fi
    
    # Show crash loop backoffs
    CRASH_LOOPS=$(run_kubectl get pods -n "${ns}" --no-headers 2>/dev/null | \
        grep -c "CrashLoopBackOff" || echo "0")
    if [[ "${CRASH_LOOPS}" -gt 0 ]]; then
        echo -e "  ${RED}⚠ Crash Loop BackOffs:${NC} ${CRASH_LOOPS}"
    fi
    
    # Show pods not ready
    echo ""
    echo -e "${MAGENTA}Pods Not Ready:${NC}"
    NOT_READY=$(run_kubectl get pods -n "${ns}" --field-selector=status.phase!=Succeeded 2>/dev/null | \
        grep -v "Running.*1/1\|Running.*2/2\|Running.*3/3\|NAME\|Completed" || echo "")
    
    if [[ -n "${NOT_READY}" ]]; then
        echo "${NOT_READY}"
    else
        log_success "All pods are ready!"
    fi
    
    # Show deployments and replica sets
    echo ""
    echo -e "${MAGENTA}Deployments:${NC}"
    run_kubectl get deployments -n "${ns}" 2>/dev/null || echo "No deployments found"
    
    echo ""
    echo -e "${MAGENTA}ReplicaSets (non-zero):${NC}"
    run_kubectl get replicasets -n "${ns}" 2>/dev/null | grep -v "0         0         0" || echo "No active replica sets"
    
    # Show statefulsets if any
    STATEFULSETS=$(run_kubectl get statefulsets -n "${ns}" --no-headers 2>/dev/null | wc -l || echo "0")
    if [[ "${STATEFULSETS}" -gt 0 ]]; then
        echo ""
        echo -e "${MAGENTA}StatefulSets:${NC}"
        run_kubectl get statefulsets -n "${ns}"
    fi
    
    # Show detailed information if requested
    if [[ "${DETAILED}" == "true" ]]; then
        echo ""
        echo -e "${MAGENTA}Detailed Pod Information:${NC}"
        
        # Get all pod names
        POD_NAMES=$(run_kubectl get pods -n "${ns}" -o jsonpath='{.items[*].metadata.name}')
        
        for pod in ${POD_NAMES}; do
            echo ""
            echo -e "${YELLOW}--- Pod: ${pod} ---${NC}"
            run_kubectl describe pod "${pod}" -n "${ns}" | head -50
        done
    fi
done

# Show recent events if requested
if [[ "${SHOW_EVENTS}" == "true" ]]; then
    log_section "Recent Cluster Events"
    
    if [[ "${NAMESPACE}" == "all" ]]; then
        run_kubectl get events --all-namespaces --sort-by='.lastTimestamp' | tail -50
    else
        run_kubectl get events -n "${NAMESPACE}" --sort-by='.lastTimestamp' | tail -30
    fi
fi

# Show logs from failed pods if requested
if [[ "${SHOW_LOGS}" == "true" ]]; then
    log_section "Logs from Failed Pods"
    
    for ns in ${NAMESPACES}; do
        # Get failed pods
        FAILED_PODS=$(run_kubectl get pods -n "${ns}" --no-headers 2>/dev/null | \
            grep -E "Error|CrashLoopBackOff|ImagePullBackOff" | awk '{print $1}' || echo "")
        
        if [[ -n "${FAILED_PODS}" ]]; then
            echo ""
            echo -e "${YELLOW}Namespace: ${ns}${NC}"
            
            for pod in ${FAILED_PODS}; do
                echo ""
                echo -e "${RED}--- Logs for ${pod} ---${NC}"
                run_kubectl logs "${pod}" -n "${ns}" --tail=30 2>&1 || \
                    log_warning "Could not retrieve logs for ${pod}"
            done
        fi
    done
fi

# Show summary
echo ""
log_section "Summary"

TOTAL_PODS=$(run_kubectl get pods --all-namespaces --no-headers 2>/dev/null | wc -l || echo "0")
TOTAL_RUNNING=$(run_kubectl get pods --all-namespaces --field-selector=status.phase=Running --no-headers 2>/dev/null | wc -l || echo "0")
TOTAL_ISSUES=$(run_kubectl get pods --all-namespaces --no-headers 2>/dev/null | \
    grep -E "Error|CrashLoopBackOff|ImagePullBackOff|Pending" | wc -l || echo "0")

echo -e "Total Pods: ${TOTAL_PODS}"
echo -e "${GREEN}Running Pods: ${TOTAL_RUNNING}${NC}"
if [[ "${TOTAL_ISSUES}" -gt 0 ]]; then
    echo -e "${RED}Pods with Issues: ${TOTAL_ISSUES}${NC}"
    log_warning "Some pods have issues. Run with --detailed, --events, or --logs for more information."
else
    log_success "All pods are healthy!"
fi

echo ""
log_info "Check complete!"
log_info ""
log_info "Useful commands:"
log_info "  Describe pod:    gcloud compute ssh control-plane --zone ${ZONE} -- sudo kubectl describe pod -n <namespace> <pod-name> --kubeconfig /etc/kubernetes/admin.conf"
log_info "  View logs:       gcloud compute ssh control-plane --zone ${ZONE} -- sudo kubectl logs -n <namespace> <pod-name> --kubeconfig /etc/kubernetes/admin.conf"
log_info "  Exec into pod:   gcloud compute ssh control-plane --zone ${ZONE} -- sudo kubectl exec -it -n <namespace> <pod-name> -- /bin/sh --kubeconfig /etc/kubernetes/admin.conf"
