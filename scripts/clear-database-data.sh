#!/bin/bash
# Script to clear all data from MongoDB and PostgreSQL databases in the cluster
# This script removes all data but preserves database structures (tables, collections, schemas)

set -euo pipefail

# Configuration
ZONE="${ZONE:-europe-central2-a}"
CONTROL_PLANE_VM="control-plane"
KUBECONFIG_PATH="/etc/kubernetes/admin.conf"

# Color codes for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

echo -e "${BLUE}========================================${NC}"
echo -e "${BLUE}Database Data Cleanup Script${NC}"
echo -e "${BLUE}========================================${NC}"
echo ""

# MongoDB databases
MONGO_DATABASES=("product-db" "inventory-db" "notification-db")
MONGO_POD="mongodb-0"
MONGO_NAMESPACE="data"

# PostgreSQL databases
POSTGRES_DATABASES=("orders" "userdb")
POSTGRES_POD="postgres-0"
POSTGRES_NAMESPACE="data"
POSTGRES_USER="postgres"

# Helper function to run kubectl commands on control plane
run_kubectl() {
    gcloud compute ssh "${CONTROL_PLANE_VM}" --zone "${ZONE}" --command \
        "sudo kubectl --kubeconfig ${KUBECONFIG_PATH} $*" 2>&1 | grep -v "^Warning:"
}

# Function to check if a pod is ready
check_pod_ready() {
    local pod=$1
    local namespace=$2
    
    # Check if pod exists and get its ready status
    local pod_info=$(run_kubectl get pod "$pod" -n "$namespace" -o jsonpath='{.status.phase},{.status.containerStatuses[0].ready}' 2>/dev/null || echo "NotFound,false")
    
    local phase=$(echo "$pod_info" | cut -d',' -f1)
    local ready=$(echo "$pod_info" | cut -d',' -f2)
    
    if [ "$phase" = "NotFound" ] || [ -z "$phase" ]; then
        echo -e "${RED}Error: Pod $pod not found in namespace $namespace${NC}"
        return 1
    fi
    
    if [ "$ready" != "true" ]; then
        echo -e "${RED}Error: Pod $pod is not ready (phase: $phase, ready: $ready)${NC}"
        return 1
    fi
    
    return 0
}

# Function to clear MongoDB databases
clear_mongodb() {
    echo -e "${YELLOW}Checking MongoDB pod...${NC}"
    if ! check_pod_ready "$MONGO_POD" "$MONGO_NAMESPACE"; then
        echo -e "${RED}Skipping MongoDB cleanup${NC}"
        return 0
    fi
    
    echo -e "${GREEN}MongoDB pod is ready${NC}"
    echo ""
    
    for db in "${MONGO_DATABASES[@]}"; do
        echo -e "${YELLOW}Clearing data from MongoDB database: ${BLUE}$db${NC}"
        
        # Drop all collections in the database (but keep the database)
        local drop_command="db.getCollectionNames().forEach(function(c) { if (c.indexOf('system.') == -1) db[c].deleteMany({}); })"
        
        # Execute the command via gcloud ssh
        if gcloud compute ssh "${CONTROL_PLANE_VM}" --zone "${ZONE}" --command \
            "sudo kubectl --kubeconfig ${KUBECONFIG_PATH} exec -n ${MONGO_NAMESPACE} ${MONGO_POD} -- mongosh ${db} --quiet --eval \"${drop_command}\"" \
            >/dev/null 2>&1; then
            echo -e "${GREEN}✓ Cleared all data from $db${NC}"
        else
            echo -e "${RED}✗ Failed to clear data from $db${NC}"
        fi
        echo ""
    done
}

# Function to clear PostgreSQL databases
clear_postgresql() {
    echo -e "${YELLOW}Checking PostgreSQL pod...${NC}"
    if ! check_pod_ready "$POSTGRES_POD" "$POSTGRES_NAMESPACE"; then
        echo -e "${RED}Skipping PostgreSQL cleanup${NC}"
        return 0
    fi
    
    echo -e "${GREEN}PostgreSQL pod is ready${NC}"
    echo ""
    
    for db in "${POSTGRES_DATABASES[@]}"; do
        echo -e "${YELLOW}Clearing data from PostgreSQL database: ${BLUE}$db${NC}"
        
        # Get all tables in the database and truncate them (cascade to handle foreign keys)
        local truncate_command="DO \\\$\\\$ DECLARE r RECORD; BEGIN FOR r IN (SELECT tablename FROM pg_tables WHERE schemaname = 'public') LOOP EXECUTE 'TRUNCATE TABLE ' || quote_ident(r.tablename) || ' CASCADE'; END LOOP; END \\\$\\\$;"
        
        # Execute the command via gcloud ssh
        if gcloud compute ssh "${CONTROL_PLANE_VM}" --zone "${ZONE}" --command \
            "sudo kubectl --kubeconfig ${KUBECONFIG_PATH} exec -n ${POSTGRES_NAMESPACE} ${POSTGRES_POD} -- psql -U ${POSTGRES_USER} -d ${db} -c \"${truncate_command}\"" \
            >/dev/null 2>&1; then
            echo -e "${GREEN}✓ Cleared all data from $db${NC}"
        else
            echo -e "${RED}✗ Failed to clear data from $db${NC}"
        fi
        echo ""
    done
}

# Confirmation prompt
echo -e "${RED}WARNING: This will delete ALL data from the following databases:${NC}"
echo ""
echo -e "${YELLOW}MongoDB:${NC}"
for db in "${MONGO_DATABASES[@]}"; do
    echo "  - $db"
done
echo ""
echo -e "${YELLOW}PostgreSQL:${NC}"
for db in "${POSTGRES_DATABASES[@]}"; do
    echo "  - $db"
done
echo ""
echo -e "${RED}Database structures (tables, collections) will be preserved.${NC}"
echo ""
read -p "Are you sure you want to continue? (yes/no): " confirmation

if [ "$confirmation" != "yes" ]; then
    echo -e "${YELLOW}Operation cancelled.${NC}"
    exit 0
fi

echo ""
echo -e "${BLUE}Starting database cleanup...${NC}"
echo ""

# Clear MongoDB
echo -e "${BLUE}=== MongoDB Cleanup ===${NC}"
clear_mongodb

# Clear PostgreSQL
echo -e "${BLUE}=== PostgreSQL Cleanup ===${NC}"
clear_postgresql

echo ""
echo -e "${GREEN}========================================${NC}"
echo -e "${GREEN}Database cleanup completed!${NC}"
echo -e "${GREEN}========================================${NC}"
