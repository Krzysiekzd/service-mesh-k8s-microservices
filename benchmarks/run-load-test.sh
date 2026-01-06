#!/bin/bash
# run-load-test.sh - Execute k6 load test on loadgen VM
# This script transfers the k6 test script to loadgen and executes it

set -euo pipefail

# Configuration
ZONE="${ZONE:-europe-central2-a}"
PROJECT_ID="${PROJECT_ID:- }" #🐸
LOADGEN_VM="loadgen"
CONTROL_PLANE_VM="control-plane"
K6_SCRIPT="load-test.js"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
K6_SCRIPT_PATH="${SCRIPT_DIR}/../k6/${K6_SCRIPT}"
RESULTS_DIR="${SCRIPT_DIR}/../k6/results"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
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

echo -e "${CYAN}========================================${NC}"
echo -e "${CYAN}k6 Load Test Execution${NC}"
echo -e "${CYAN}========================================${NC}"
echo ""

# Check if k6 script exists
if [ ! -f "$K6_SCRIPT_PATH" ]; then
    log_error "k6 script not found: $K6_SCRIPT_PATH"
    exit 1
fi

log_info "k6 script: $K6_SCRIPT_PATH"
echo ""

# Get control-plane internal IP
log_info "Getting control-plane internal IP..."
CONTROL_PLANE_IP=$(gcloud compute instances describe "$CONTROL_PLANE_VM" --zone "$ZONE" --format='get(networkInterfaces[0].networkIP)')
API_URL="http://${CONTROL_PLANE_IP}:30080"
log_success "API URL: $API_URL"
echo ""

# Check if loadgen VM is running
log_info "Checking loadgen VM status..."
if ! gcloud compute instances describe "$LOADGEN_VM" --zone "$ZONE" --format="get(status)" | grep -q "RUNNING"; then
    log_error "VM $LOADGEN_VM is not running"
    exit 1
fi
log_success "Loadgen VM is running"
echo ""

# Transfer k6 script to loadgen VM
log_info "Transferring k6 script to loadgen VM..."
if gcloud compute scp "$K6_SCRIPT_PATH" "${LOADGEN_VM}:/tmp/${K6_SCRIPT}" --zone "$ZONE" 2>&1 | grep -v "^Warning:" | grep -v "^External IP" | tail -5; then
    log_success "Script transferred successfully"
else
    log_error "Failed to transfer script"
    exit 1
fi
echo ""

# Create results directory if it does not exist
mkdir -p "$RESULTS_DIR"

# Execute k6 test on loadgen VM
log_info "Starting k6 load test..."
log_info "This will take approximately 5-6 minutes..."
echo ""
echo -e "${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"

TIMESTAMP=$(date +%Y%m%d_%H%M%S)
SUMMARY_FILE="${RESULTS_DIR}/summary_${TIMESTAMP}.json"
OUTPUT_FILE="${RESULTS_DIR}/output_${TIMESTAMP}.txt"
METRICS_FILE="${RESULTS_DIR}/metrics_${TIMESTAMP}.txt"
ERRORS_FILE="${RESULTS_DIR}/errors_${TIMESTAMP}.txt"

# Start metrics collection in background
log_info "Starting background metrics collection..."

{
    echo "=== Kubernetes Metrics Collection ===" > "$METRICS_FILE"
    echo "Timestamp: $(date)" >> "$METRICS_FILE"
    echo "" >> "$METRICS_FILE"
    
    # Collect metrics every 5 seconds during the test
    while true; do
        echo "--- Metrics at $(date +%H:%M:%S) ---" >> "$METRICS_FILE"
        
        # Get pod metrics for app namespace
        gcloud compute ssh "$CONTROL_PLANE_VM" --zone "$ZONE" --command \
            "sudo kubectl top pods -n app --kubeconfig /etc/kubernetes/admin.conf 2>/dev/null" >> "$METRICS_FILE" 2>&1 || echo "Failed to collect pod metrics" >> "$METRICS_FILE"
        
        echo "" >> "$METRICS_FILE"
        sleep 5
    done
} &

METRICS_PID=$!
log_success "Metrics collection started (PID: $METRICS_PID)"
echo ""

# Run k6 with output redirection
K6_COMMAND="cd /tmp && k6 run --summary-export=/tmp/k6-summary.json -e API_URL=${API_URL} ${K6_SCRIPT}"

# Run k6 test and capture exit code
set +e  # Don't exit on error
gcloud compute ssh "$LOADGEN_VM" --zone "$ZONE" --command "$K6_COMMAND" 2>&1 | tee "$OUTPUT_FILE" | grep -v "^Warning:" | grep -v "^External IP"
K6_EXIT_CODE=${PIPESTATUS[0]}
set -e  # Re-enable exit on error

# Extract error messages to separate file
log_info "Extracting error details..."
grep -E "\[.*_FAIL\]|level=error" "$OUTPUT_FILE" > "$ERRORS_FILE" 2>/dev/null || echo "No errors found" > "$ERRORS_FILE"

# Stop metrics collection
kill $METRICS_PID 2>/dev/null || true
echo ""

if [ $K6_EXIT_CODE -eq 0 ]; then
    log_success "k6 test completed successfully"
else
    log_warning "k6 test completed with errors (exit code: $K6_EXIT_CODE)"
fi

# Retrieve summary file
log_info "Retrieving test summary..."
if gcloud compute scp "${LOADGEN_VM}:/tmp/k6-summary.json" "$SUMMARY_FILE" --zone "$ZONE" 2>&1 | grep -v "^Warning:" | grep -v "^External IP" > /dev/null; then
    log_success "Summary saved to: $SUMMARY_FILE"
else
    log_warning "Could not retrieve summary file"
fi

# Cleanup remote files
gcloud compute ssh "$LOADGEN_VM" --zone "$ZONE" --command "rm -f /tmp/${K6_SCRIPT} /tmp/k6-summary.json" 2>&1 | grep -v "^Warning:" | grep -v "^External IP" > /dev/null || true

echo ""
echo -e "${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
log_success "Load test completed"
echo -e "${CYAN}========================================${NC}"
echo ""
log_info "Results saved to:"
echo "  - Output: $OUTPUT_FILE"
if [ -f "$SUMMARY_FILE" ]; then
    echo "  - Summary: $SUMMARY_FILE"
fi
if [ -f "$METRICS_FILE" ]; then
    echo "  - Metrics: $METRICS_FILE"
fi
if [ -f "$ERRORS_FILE" ]; then
    echo "  - Errors: $ERRORS_FILE"
fi
echo ""

# Display quick summary if jq is available
if command -v jq &> /dev/null && [ -f "$SUMMARY_FILE" ]; then
    echo -e "${CYAN}Quick Summary:${NC}"
    echo ""
    
    # Extract key metrics
    HTTP_REQS=$(jq -r '.metrics.http_reqs.values.count // "N/A"' "$SUMMARY_FILE")
    HTTP_REQ_DURATION_P95=$(jq -r '.metrics.http_req_duration.values["p(95)"] // "N/A"' "$SUMMARY_FILE")
    HTTP_REQ_FAILED=$(jq -r '.metrics.http_req_failed.values.rate // "N/A"' "$SUMMARY_FILE")
    CHECKS_PASS=$(jq -r '.metrics.checks.values.passes // "N/A"' "$SUMMARY_FILE")
    CHECKS_FAIL=$(jq -r '.metrics.checks.values.fails // "N/A"' "$SUMMARY_FILE")
    
    echo "  Total HTTP Requests: $HTTP_REQS"
    echo "  P95 Response Time: ${HTTP_REQ_DURATION_P95}ms"
    echo "  Error Rate: $(echo "$HTTP_REQ_FAILED" | awk '{printf "%.2f%%", $1*100}')"
    echo "  Checks Passed: $CHECKS_PASS"
    echo "  Checks Failed: $CHECKS_FAIL"
    echo ""
fi

log_info "To view detailed results, check the output file"

# Display error analysis if available
if [ -f "$ERRORS_FILE" ] && [ -s "$ERRORS_FILE" ]; then
    echo ""
    echo -e "${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo -e "${RED}Error Analysis${NC}"
    echo -e "${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo ""
    
    # Count failures by type
    REGISTER_FAILS=$(grep -c "\[REGISTER_FAIL\]" "$ERRORS_FILE" 2>/dev/null || echo "0")
    LOGIN_FAILS=$(grep -c "\[LOGIN_FAIL\]" "$ERRORS_FILE" 2>/dev/null || echo "0")
    PRODUCT_CREATE_FAILS=$(grep -c "\[PRODUCT_CREATE_FAIL\]" "$ERRORS_FILE" 2>/dev/null || echo "0")
    ORDER_CREATE_FAILS=$(grep -c "\[ORDER_CREATE_FAIL\]" "$ERRORS_FILE" 2>/dev/null || echo "0")
    STOCK_FAILS=$(grep -c "\[STOCK_REPLENISH_FAIL\]" "$ERRORS_FILE" 2>/dev/null || echo "0")
    OTHER_FAILS=$(grep -c "\[REQUEST_FAIL\]" "$ERRORS_FILE" 2>/dev/null || echo "0")
    TOTAL_FAILS=$((REGISTER_FAILS + LOGIN_FAILS + PRODUCT_CREATE_FAILS + ORDER_CREATE_FAILS + STOCK_FAILS + OTHER_FAILS))
    
    echo -e "${YELLOW}Failure Count by Endpoint:${NC}"
    echo ""
    printf "  %-30s %6s\n" "User Registration Failures:" "$REGISTER_FAILS"
    printf "  %-30s %6s\n" "User Login Failures:" "$LOGIN_FAILS"
    printf "  %-30s %6s\n" "Product Creation Failures:" "$PRODUCT_CREATE_FAILS"
    printf "  %-30s %6s\n" "Order Creation Failures:" "$ORDER_CREATE_FAILS"
    printf "  %-30s %6s\n" "Stock Update Failures:" "$STOCK_FAILS"
    printf "  %-30s %6s\n" "Other Request Failures:" "$OTHER_FAILS"
    echo "  ────────────────────────────────────────"
    printf "  %-30s %6s\n" "TOTAL FAILURES:" "$TOTAL_FAILS"
    echo ""
    
    if [ $TOTAL_FAILS -gt 0 ]; then
        echo -e "${YELLOW}HTTP Status Code Distribution:${NC}"
        echo ""
        grep -oP "Status: \K\d+" "$ERRORS_FILE" 2>/dev/null | sort | uniq -c | sort -rn | while read count status; do
            printf "  HTTP %-4s : %4s occurrences\n" "$status" "$count"
        done
        echo ""
        
        echo -e "${YELLOW}Sample Error Messages (first 10):${NC}"
        echo ""
        head -10 "$ERRORS_FILE" | while IFS= read -r line; do
            echo -e "  ${RED}•${NC} $line"
        done
        echo ""
        
        if [ $(wc -l < "$ERRORS_FILE") -gt 10 ]; then
            echo -e "${YELLOW}... $(($TOTAL_FAILS - 10)) more errors in $ERRORS_FILE${NC}"
            echo ""
        fi
    fi
    
    echo -e "${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
fi

# Display metrics summary if available
if [ -f "$METRICS_FILE" ]; then
    echo ""
    echo -e "${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo -e "${CYAN}Cluster Metrics Summary${NC}"
    echo -e "${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo ""
    
    # Extract peak resource usage for each service
    echo "Peak CPU Usage by Service:"
    echo ""
    for service in "user-service" "api-gateway" "product-service" "order-service" "inventory-service" "notification-service" "order-event-listener" "product-event-listener"; do
        peak_cpu=$(grep "$service" "$METRICS_FILE" | awk '{print $2}' | sed 's/m$//' | sort -n | tail -1)
        if [ -n "$peak_cpu" ]; then
            printf "  %-25s %6s millicores\n" "$service:" "$peak_cpu"
        fi
    done
    
    echo ""
    echo "Peak Memory Usage by Service:"
    echo ""
    for service in "user-service" "api-gateway" "product-service" "order-service" "inventory-service" "notification-service" "order-event-listener" "product-event-listener"; do
        peak_mem=$(grep "$service" "$METRICS_FILE" | awk '{print $3}' | sed 's/Mi$//' | sort -n | tail -1)
        if [ -n "$peak_mem" ]; then
            printf "  %-25s %6s Mi\n" "$service:" "$peak_mem"
        fi
    done
    
    echo ""
    echo -e "${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo -e "${CYAN}Detailed Metrics Timeline${NC}"
    echo -e "${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo ""
    
    # Display metrics for each timestamp with user-service highlighted
    grep -A 10 "^--- Metrics at" "$METRICS_FILE" | while IFS= read -r line; do
        if [[ "$line" =~ ^---\ Metrics\ at ]]; then
            # Print timestamp header
            echo -e "${YELLOW}$line${NC}"
        elif [[ "$line" =~ user-service ]]; then
            # Highlight user-service in green
            echo -e "  ${GREEN}$line${NC}"
        elif [[ "$line" =~ ^NAME ]]; then
            # Print column headers
            echo "  $line"
        elif [[ -n "$line" ]] && [[ ! "$line" =~ ^-- ]]; then
            # Print other services
            echo "  $line"
        fi
    done
    
    echo ""
    echo -e "${CYAN}Full metrics file: $METRICS_FILE${NC}"
fi

echo ""
# Exit with the k6 exit code
if [ $K6_EXIT_CODE -ne 0 ]; then
    log_error "Test failed with exit code $K6_EXIT_CODE"
    exit $K6_EXIT_CODE
fi
