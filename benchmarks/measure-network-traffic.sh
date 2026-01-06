#!/bin/bash
# measure-network-traffic.sh - Measure network traffic during k6 load test
# Simple script to capture network I/O on any node during test execution
#
# Usage: ./measure-network-traffic.sh [NODE_NAME]
#   NODE_NAME: control-plane, app-worker-1, app-worker-2, data-worker (default: control-plane)
#
# Examples:
#   ./measure-network-traffic.sh                    # Measures control-plane
#   ./measure-network-traffic.sh app-worker-1       # Measures app-worker-1
#   ./measure-network-traffic.sh app-worker-2       # Measures app-worker-2

set -euo pipefail

# Configuration
ZONE="${ZONE:-europe-central2-a}"
PROJECT_ID="${PROJECT_ID:- }" #🐸
LOADGEN_VM="loadgen"
CONTROL_PLANE_VM="control-plane"
K6_SCRIPT="load-test.js"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
K6_SCRIPT_PATH="${SCRIPT_DIR}/../k6/${K6_SCRIPT}"

# Parse command line arguments
MEASURE_NODE="${1:-control-plane}"

# Validate node name
VALID_NODES=("control-plane" "app-worker-1" "app-worker-2" "data-worker")
if [[ ! " ${VALID_NODES[@]} " =~ " ${MEASURE_NODE} " ]]; then
    echo "ERROR: Invalid node name: $MEASURE_NODE"
    echo "Valid nodes: ${VALID_NODES[*]}"
    exit 1
fi

echo "========================================"
echo "Network Traffic Measurement"
echo "========================================"
echo ""
echo "Measuring node: $MEASURE_NODE"
echo ""

# Check if k6 script exists
if [ ! -f "$K6_SCRIPT_PATH" ]; then
    echo "ERROR: k6 script not found: $K6_SCRIPT_PATH"
    exit 1
fi

# Get control-plane internal IP for k6
echo "Getting control-plane internal IP..."
CONTROL_PLANE_IP=$(gcloud compute instances describe "$CONTROL_PLANE_VM" --zone "$ZONE" --format='get(networkInterfaces[0].networkIP)')
API_URL="http://${CONTROL_PLANE_IP}:30080"
echo "API URL: $API_URL"
echo ""

# Auto-detect and use Flannel CNI interface (where pod-to-pod traffic happens)
echo "Detecting CNI network interface..."
INTERFACE=$(gcloud compute ssh "$MEASURE_NODE" --zone "$ZONE" --command \
    "ip -o link show | grep -oP '(flannel\.1|cni0|tunl0)' | head -1" 2>/dev/null || echo "")

if [ -z "$INTERFACE" ]; then
    echo "WARNING: Could not detect CNI interface, falling back to ens4"
    INTERFACE="ens4"
else
    echo "Detected CNI interface: $INTERFACE (pod network overlay)"
fi

# Also measure physical interface for comparison
PHYSICAL_INTERFACE="ens4"
echo "Physical interface: $PHYSICAL_INTERFACE"
echo ""

# Function to get network stats from the target node
get_network_stats() {
    local interface=$1
    gcloud compute ssh "$MEASURE_NODE" --zone "$ZONE" --command \
        "cat /proc/net/dev | grep '$interface:' | awk '{print \$2,\$3,\$10,\$11}'" 2>/dev/null || echo "0 0 0 0"
}

# Transfer k6 script to loadgen (suppress output)
echo "Transferring k6 script to loadgen..."
gcloud compute scp "$K6_SCRIPT_PATH" "${LOADGEN_VM}:/tmp/${K6_SCRIPT}" --zone "$ZONE" 2>&1 | grep -v "^Warning:" | grep -v "^External IP" > /dev/null
echo "Done"
echo ""

# Capture baseline network stats for both interfaces
echo "Capturing baseline network stats..."
BASELINE_CNI=$(get_network_stats "$INTERFACE")
read RX_BYTES_START RX_PACKETS_START TX_BYTES_START TX_PACKETS_START <<< "$BASELINE_CNI"

BASELINE_PHYSICAL=$(get_network_stats "$PHYSICAL_INTERFACE")
read RX_BYTES_START_PHY RX_PACKETS_START_PHY TX_BYTES_START_PHY TX_PACKETS_START_PHY <<< "$BASELINE_PHYSICAL"
echo "Baseline captured for both interfaces"
echo ""

# Record start time
START_TIME=$(date +%s)
echo "Starting k6 test at $(date +%H:%M:%S)..."
echo "This will take approximately 5-6 minutes..."
echo ""

# Execute k6 test (minimal output)
K6_COMMAND="cd /tmp && k6 run --quiet -e API_URL=${API_URL} ${K6_SCRIPT}"
set +e  # Don't exit on k6 error
gcloud compute ssh "$LOADGEN_VM" --zone "$ZONE" --command "$K6_COMMAND" 2>&1 | grep -v "^Warning:" | grep -v "^External IP"
K6_EXIT_CODE=${PIPESTATUS[0]}
set -e

if [ $K6_EXIT_CODE -ne 0 ]; then
    echo ""
    echo "WARNING: k6 test failed with exit code $K6_EXIT_CODE"
    echo "Continuing with network measurement anyway..."
fi

# Record end time
END_TIME=$(date +%s)
DURATION=$((END_TIME - START_TIME))

echo ""
echo "Test completed at $(date +%H:%M:%S)"
echo ""

# Capture final network stats
echo "Capturing final network stats..."
FINAL_CNI=$(get_network_stats "$INTERFACE")
read RX_BYTES_END RX_PACKETS_END TX_BYTES_END TX_PACKETS_END <<< "$FINAL_CNI"

FINAL_PHYSICAL=$(get_network_stats "$PHYSICAL_INTERFACE")
read RX_BYTES_END_PHY RX_PACKETS_END_PHY TX_BYTES_END_PHY TX_PACKETS_END_PHY <<< "$FINAL_PHYSICAL"
echo "Final stats captured for both interfaces"
echo ""

# Calculate deltas for CNI interface
RX_BYTES_DELTA=$((RX_BYTES_END - RX_BYTES_START))
TX_BYTES_DELTA=$((TX_BYTES_END - TX_BYTES_START))
TOTAL_BYTES_DELTA=$((RX_BYTES_DELTA + TX_BYTES_DELTA))

RX_PACKETS_DELTA=$((RX_PACKETS_END - RX_PACKETS_START))
TX_PACKETS_DELTA=$((TX_PACKETS_END - TX_PACKETS_START))
TOTAL_PACKETS_DELTA=$((RX_PACKETS_DELTA + TX_PACKETS_DELTA))

# Calculate deltas for physical interface
RX_BYTES_DELTA_PHY=$((RX_BYTES_END_PHY - RX_BYTES_START_PHY))
TX_BYTES_DELTA_PHY=$((TX_BYTES_END_PHY - TX_BYTES_START_PHY))
TOTAL_BYTES_DELTA_PHY=$((RX_BYTES_DELTA_PHY + TX_BYTES_DELTA_PHY))

RX_PACKETS_DELTA_PHY=$((RX_PACKETS_END_PHY - RX_PACKETS_START_PHY))
TX_PACKETS_DELTA_PHY=$((TX_PACKETS_END_PHY - TX_PACKETS_START_PHY))
TOTAL_PACKETS_DELTA_PHY=$((RX_PACKETS_DELTA_PHY + TX_PACKETS_DELTA_PHY))

# Calculate rates (using bc for floating point)
RX_RATE=$(echo "scale=2; $RX_BYTES_DELTA / 1048576 / $DURATION" | bc)
TX_RATE=$(echo "scale=2; $TX_BYTES_DELTA / 1048576 / $DURATION" | bc)
TOTAL_RATE=$(echo "scale=2; $TOTAL_BYTES_DELTA / 1048576 / $DURATION" | bc)

RX_RATE_PHY=$(echo "scale=2; $RX_BYTES_DELTA_PHY / 1048576 / $DURATION" | bc)
TX_RATE_PHY=$(echo "scale=2; $TX_BYTES_DELTA_PHY / 1048576 / $DURATION" | bc)
TOTAL_RATE_PHY=$(echo "scale=2; $TOTAL_BYTES_DELTA_PHY / 1048576 / $DURATION" | bc)

# Convert to human-readable format
format_bytes() {
    local bytes=$1
    if [ $bytes -ge 1073741824 ]; then
        echo "scale=2; $bytes / 1073741824" | bc | awk '{printf "%.2f GB", $1}'
    elif [ $bytes -ge 1048576 ]; then
        echo "scale=2; $bytes / 1048576" | bc | awk '{printf "%.2f MB", $1}'
    elif [ $bytes -ge 1024 ]; then
        echo "scale=2; $bytes / 1024" | bc | awk '{printf "%.2f KB", $1}'
    else
        echo "${bytes} bytes"
    fi
}

# Format numbers with thousand separators
format_number() {
    printf "%'d" $1
}

# Cleanup remote files
gcloud compute ssh "$LOADGEN_VM" --zone "$ZONE" --command "rm -f /tmp/${K6_SCRIPT}" 2>&1 | grep -v "^Warning:" | grep -v "^External IP" > /dev/null || true

# Display results
echo "========================================"
echo "Network Traffic Results"
echo "========================================"
echo ""
echo "Measured Node: $MEASURE_NODE"
echo "Test Duration: ${DURATION} seconds"
echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "CNI Overlay Network: $INTERFACE (Pod-to-Pod Traffic)"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
printf "%-25s %15s (%s)\n" "Bytes Received:" "$(format_number $RX_BYTES_DELTA)" "$(format_bytes $RX_BYTES_DELTA)"
printf "%-25s %15s (%s)\n" "Bytes Transmitted:" "$(format_number $TX_BYTES_DELTA)" "$(format_bytes $TX_BYTES_DELTA)"
printf "%-25s %15s (%s)\n" "Total Traffic:" "$(format_number $TOTAL_BYTES_DELTA)" "$(format_bytes $TOTAL_BYTES_DELTA)"
echo ""
printf "%-25s %15s\n" "Packets Received:" "$(format_number $RX_PACKETS_DELTA)"
printf "%-25s %15s\n" "Packets Transmitted:" "$(format_number $TX_PACKETS_DELTA)"
printf "%-25s %15s\n" "Total Packets:" "$(format_number $TOTAL_PACKETS_DELTA)"
echo ""
printf "%-25s %15s MB/s\n" "Average RX Rate:" "$RX_RATE"
printf "%-25s %15s MB/s\n" "Average TX Rate:" "$TX_RATE"
printf "%-25s %15s MB/s\n" "Total Rate:" "$TOTAL_RATE"
echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "Physical Interface: $PHYSICAL_INTERFACE (Node-to-Node Traffic)"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
printf "%-25s %15s (%s)\n" "Bytes Received:" "$(format_number $RX_BYTES_DELTA_PHY)" "$(format_bytes $RX_BYTES_DELTA_PHY)"
printf "%-25s %15s (%s)\n" "Bytes Transmitted:" "$(format_number $TX_BYTES_DELTA_PHY)" "$(format_bytes $TX_BYTES_DELTA_PHY)"
printf "%-25s %15s (%s)\n" "Total Traffic:" "$(format_number $TOTAL_BYTES_DELTA_PHY)" "$(format_bytes $TOTAL_BYTES_DELTA_PHY)"
echo ""
printf "%-25s %15s\n" "Packets Received:" "$(format_number $RX_PACKETS_DELTA_PHY)"
printf "%-25s %15s\n" "Packets Transmitted:" "$(format_number $TX_PACKETS_DELTA_PHY)"
printf "%-25s %15s\n" "Total Packets:" "$(format_number $TOTAL_PACKETS_DELTA_PHY)"
echo ""
printf "%-25s %15s MB/s\n" "Average RX Rate:" "$RX_RATE_PHY"
printf "%-25s %15s MB/s\n" "Average TX Rate:" "$TX_RATE_PHY"
printf "%-25s %15s MB/s\n" "Total Rate:" "$TOTAL_RATE_PHY"
echo "========================================"
echo ""

# Export raw data for easy parsing/comparison
echo "# Raw data for parsing:"
echo "NODE=$MEASURE_NODE"
echo "DURATION=$DURATION"
echo "# CNI Interface ($INTERFACE - Pod Network):"
echo "CNI_RX_BYTES=$RX_BYTES_DELTA"
echo "CNI_TX_BYTES=$TX_BYTES_DELTA"
echo "CNI_TOTAL_BYTES=$TOTAL_BYTES_DELTA"
echo "CNI_RX_PACKETS=$RX_PACKETS_DELTA"
echo "CNI_TX_PACKETS=$TX_PACKETS_DELTA"
echo "CNI_TOTAL_PACKETS=$TOTAL_PACKETS_DELTA"
echo "# Physical Interface ($PHYSICAL_INTERFACE - Node Network):"
echo "PHY_RX_BYTES=$RX_BYTES_DELTA_PHY"
echo "PHY_TX_BYTES=$TX_BYTES_DELTA_PHY"
echo "PHY_TOTAL_BYTES=$TOTAL_BYTES_DELTA_PHY"
echo "PHY_RX_PACKETS=$RX_PACKETS_DELTA_PHY"
echo "PHY_TX_PACKETS=$TX_PACKETS_DELTA_PHY"
echo "PHY_TOTAL_PACKETS=$TOTAL_PACKETS_DELTA_PHY"
