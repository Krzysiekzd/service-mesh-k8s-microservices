#!/bin/bash
# count-k8s-objects.sh - Count live Kubernetes objects in the cluster
# Counts CRDs and regular Kubernetes resources in the running cluster
# Does NOT deploy anything - only reads current cluster state

set -euo pipefail

# Configuration
ZONE="${ZONE:-europe-central2-a}"
CONTROL_PLANE="${CONTROL_PLANE:-control-plane}"

# Colors
BLUE='\033[0;34m'
GREEN='\033[0;32m'
CYAN='\033[0;36m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

# Usage
usage() {
    cat << EOF
Usage: $0 [options]

Count live Kubernetes objects in the currently running cluster.

Options:
    --namespace <ns>   Count objects only in specific namespace (default: all)
    --json             Output results in JSON format
    --help, -h         Show this help message

Environment Variables:
    ZONE               GCP zone (default: europe-central2-a)
    CONTROL_PLANE      Control plane VM name (default: control-plane)

Examples:
    $0                      # Count all objects in cluster
    $0 --namespace app      # Count objects only in 'app' namespace
    $0 --json               # Output in JSON format

EOF
    exit 0
}

# Parse arguments
NAMESPACE=""
JSON_OUTPUT=false

while [[ $# -gt 0 ]]; do
    case "$1" in
        --namespace)
            NAMESPACE="$2"
            shift 2
            ;;
        --json)
            JSON_OUTPUT=true
            shift
            ;;
        --help|-h)
            usage
            ;;
        *)
            echo -e "${RED}Error: Unknown option: $1${NC}" >&2
            usage
            ;;
    esac
done

# Check if control plane is accessible
if ! gcloud compute instances describe "${CONTROL_PLANE}" --zone "${ZONE}" &> /dev/null; then
    echo -e "${RED}Error: Cannot access control plane VM '${CONTROL_PLANE}' in zone '${ZONE}'${NC}" >&2
    echo "Make sure the VM is running and you have access." >&2
    exit 1
fi

# Function to execute kubectl commands on control plane
kctl() {
    gcloud compute ssh "${CONTROL_PLANE}" --zone "${ZONE}" --command \
        "sudo kubectl --kubeconfig=/etc/kubernetes/admin.conf $*" 2>&1 | grep -v "^Warning:"
}

# Get all API resources
echo -e "${BLUE}[INFO]${NC} Connecting to cluster..." >&2

# Count Custom Resource Definitions
echo -e "${BLUE}[INFO]${NC} Counting Custom Resource Definitions (CRDs)..." >&2
CRD_COUNT=$(kctl get crd --no-headers 2>/dev/null | wc -l | tr -d ' \n' || echo 0)
CRD_COUNT=${CRD_COUNT:-0}

# Get all namespaces
if [[ -z "$NAMESPACE" ]]; then
    echo -e "${BLUE}[INFO]${NC} Scanning all namespaces..." >&2
    NAMESPACES=$(kctl get namespaces -o jsonpath='{.items[*].metadata.name}' 2>/dev/null)
else
    echo -e "${BLUE}[INFO]${NC} Scanning namespace: ${NAMESPACE}..." >&2
    NAMESPACES="$NAMESPACE"
fi

# Initialize counters
declare -A RESOURCE_COUNTS
TOTAL_OBJECTS=0
ISTIO_OBJECTS=0
declare -a ISTIO_RESOURCES

# Get all API resources available in the cluster
echo -e "${BLUE}[INFO]${NC} Discovering all API resource types..." >&2
ALL_API_RESOURCES=$(gcloud compute ssh "${CONTROL_PLANE}" --zone "${ZONE}" --command \
    "sudo kubectl --kubeconfig=/etc/kubernetes/admin.conf api-resources --verbs=list --no-headers -o name" 2>&1 | \
    grep -v "^Warning:" | grep -v "^External" | grep -v "^To increase")
TOTAL_API_RESOURCES=$(echo "$ALL_API_RESOURCES" | grep -v "^$" | wc -l | tr -d ' \n')
echo -e "${GREEN}[INFO]${NC} Found ${TOTAL_API_RESOURCES} resource types in cluster" >&2

# Count objects for each API resource type
echo -e "${BLUE}[INFO]${NC} Counting objects for all resource types..." >&2

resource_num=0

# Convert to array for iteration
IFS=$'\n' read -d '' -r -a RESOURCE_ARRAY <<< "$ALL_API_RESOURCES" || true

for resource in "${RESOURCE_ARRAY[@]}"; do
    # Skip empty lines
    [[ -z "$resource" ]] && continue
    
    resource_num=$((resource_num + 1))
    echo -e "${BLUE}[${resource_num}/${TOTAL_API_RESOURCES}]${NC} Checking ${resource}..." >&2
    
    # Skip events as they're too numerous and change constantly
    if [[ "$resource" == "events" ]] || [[ "$resource" == "events.events.k8s.io" ]]; then
        echo -e "${YELLOW}  ↷${NC} Skipping ${resource} (too transient)" >&2
        continue
    fi
    
    # Determine if this is an Istio resource
    is_istio=false
    if [[ "$resource" == *".istio.io" ]]; then
        is_istio=true
        ISTIO_RESOURCES+=("$resource")
    fi
    
    # Try to count the resource
    count=0
    if [[ -z "$NAMESPACE" ]]; then
        # Try all namespaces first (works for both namespaced and cluster-scoped resources)
        result=$(kctl get "$resource" --all-namespaces --no-headers 2>/dev/null || echo "")
        if [[ -n "$result" ]]; then
            count=$(echo "$result" | wc -l | tr -d ' \n')
        else
            # If --all-namespaces doesn't work, try without it (some cluster-scoped resources)
            result=$(kctl get "$resource" --no-headers 2>/dev/null || echo "")
            if [[ -n "$result" ]]; then
                count=$(echo "$result" | wc -l | tr -d ' \n')
            fi
        fi
    else
        # Count in specific namespace
        result=$(kctl get "$resource" -n "$NAMESPACE" --no-headers 2>/dev/null || echo "")
        if [[ -n "$result" ]]; then
            count=$(echo "$result" | wc -l | tr -d ' \n')
        fi
    fi
    
    # Ensure count is a valid number
    count=${count:-0}
    
    if [[ "$count" -gt 0 ]]; then
        RESOURCE_COUNTS["$resource"]=$count
        TOTAL_OBJECTS=$((TOTAL_OBJECTS + count))
        
        if [[ "$is_istio" == "true" ]]; then
            ISTIO_OBJECTS=$((ISTIO_OBJECTS + count))
            echo -e "${GREEN}  ✓${NC} Found ${count} ${resource} ${CYAN}(Istio)${NC}" >&2
        else
            echo -e "${GREEN}  ✓${NC} Found ${count} ${resource}" >&2
        fi
    fi
done

echo -e "${GREEN}[INFO]${NC} Finished counting all resources." >&2

# Detect if Istio is installed
ISTIO_INSTALLED=false
if [[ "$ISTIO_OBJECTS" -gt 0 ]]; then
    ISTIO_INSTALLED=true
    echo -e "${GREEN}[INFO]${NC} Istio detected! Found ${ISTIO_OBJECTS} Istio objects across ${#ISTIO_RESOURCES[@]} resource types." >&2
else
    echo -e "${YELLOW}[INFO]${NC} No Istio resources detected in cluster." >&2
fi

# Count pods by readiness
echo -e "${BLUE}[INFO]${NC} Analyzing pod status..." >&2
if [[ -z "$NAMESPACE" ]]; then
    POD_INFO=$(kctl get pods --all-namespaces --no-headers 2>/dev/null)
else
    POD_INFO=$(kctl get pods -n "$NAMESPACE" --no-headers 2>/dev/null)
fi

TOTAL_PODS=$(echo "$POD_INFO" | wc -l)
RUNNING_PODS=$(echo "$POD_INFO" | grep -c "Running" || echo 0)

# Count pods with Istio sidecar (2/2 or more containers)
PODS_WITH_SIDECAR=0
if [[ -n "$POD_INFO" ]]; then
    while read -r line; do
        ready=$(echo "$line" | awk '{print $2}')
        if [[ "$ready" =~ ^([0-9]+)/([0-9]+)$ ]]; then
            total_containers="${BASH_REMATCH[2]}"
            if [[ "$total_containers" -ge 2 ]]; then
                PODS_WITH_SIDECAR=$((PODS_WITH_SIDECAR + 1))
            fi
        fi
    done <<< "$POD_INFO"
fi

# Output results
if [[ "$JSON_OUTPUT" == "true" ]]; then
    # JSON output
    echo "{"
    echo "  \"cluster\": {"
    echo "    \"zone\": \"$ZONE\","
    echo "    \"control_plane\": \"$CONTROL_PLANE\","
    if [[ -n "$NAMESPACE" ]]; then
        echo "    \"namespace\": \"$NAMESPACE\","
    else
        echo "    \"scope\": \"all-namespaces\","
    fi
    echo "    \"istio_installed\": $ISTIO_INSTALLED"
    echo "  },"
    echo "  \"summary\": {"
    echo "    \"total_objects\": $TOTAL_OBJECTS,"
    echo "    \"total_crds\": $CRD_COUNT,"
    echo "    \"total_pods\": $TOTAL_PODS,"
    echo "    \"running_pods\": $RUNNING_PODS,"
    echo "    \"pods_with_sidecar\": $PODS_WITH_SIDECAR,"
    echo "    \"istio_objects\": $ISTIO_OBJECTS"
    echo "  },"
    echo "  \"resources\": {"
    
    first=true
    for resource in "${!RESOURCE_COUNTS[@]}"; do
        if [[ "$first" == "true" ]]; then
            first=false
        else
            echo ","
        fi
        echo -n "    \"$resource\": ${RESOURCE_COUNTS[$resource]}"
    done
    echo ""
    echo "  }"
    echo "}"
else
    # Human-readable output
    echo ""
    echo -e "${YELLOW}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo -e "${YELLOW}Kubernetes Objects Count Report${NC}"
    echo -e "${YELLOW}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo ""
    echo -e "${CYAN}Cluster Information:${NC}"
    echo -e "  Zone:            ${BLUE}${ZONE}${NC}"
    echo -e "  Control Plane:   ${BLUE}${CONTROL_PLANE}${NC}"
    if [[ -n "$NAMESPACE" ]]; then
        echo -e "  Namespace:       ${BLUE}${NAMESPACE}${NC}"
    else
        echo -e "  Scope:           ${BLUE}All Namespaces${NC}"
    fi
    if [[ "$ISTIO_INSTALLED" == "true" ]]; then
        echo -e "  Service Mesh:    ${GREEN}Istio ENABLED${NC}"
    else
        echo -e "  Service Mesh:    ${YELLOW}Not Detected${NC}"
    fi
    echo ""
    
    echo -e "${CYAN}Summary:${NC}"
    echo -e "  Total Objects:         ${GREEN}${TOTAL_OBJECTS}${NC}"
    echo -e "  Custom Resources (CRDs): ${BLUE}${CRD_COUNT}${NC}"
    echo -e "  Total Pods:            ${BLUE}${TOTAL_PODS}${NC}"
    echo -e "  Running Pods:          ${GREEN}${RUNNING_PODS}${NC}"
    if [[ "$ISTIO_INSTALLED" == "true" ]]; then
        echo -e "  Pods with Sidecar:     ${GREEN}${PODS_WITH_SIDECAR}${NC}"
        echo -e "  Istio Objects:         ${BLUE}${ISTIO_OBJECTS}${NC}"
    fi
    echo ""
    
    # Top resource types
    echo -e "${CYAN}Top Resource Types:${NC}"
    
    # Sort and display top 15 resource types
    for resource in "${!RESOURCE_COUNTS[@]}"; do
        echo "${RESOURCE_COUNTS[$resource]} $resource"
    done | sort -rn | head -15 | while read -r count resource; do
        printf "  %-40s ${BLUE}%4d${NC}\n" "$resource" "$count"
    done
    
    echo ""
    echo -e "${YELLOW}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    
    # Show mesh-specific breakdown if Istio is installed
    if [[ "$ISTIO_INSTALLED" == "true" ]]; then
        echo ""
        echo -e "${CYAN}Istio/Service Mesh Resources:${NC}"
        
        for resource in "${ISTIO_RESOURCES[@]}"; do
            if [[ -n "${RESOURCE_COUNTS[$resource]:-}" ]]; then
                count="${RESOURCE_COUNTS[$resource]}"
                if [[ "$count" -gt 0 ]]; then
                    printf "  %-40s ${BLUE}%4d${NC}\n" "$resource" "$count"
                fi
            fi
        done
        echo ""
    fi
fi
