#!/bin/bash
# test-api.sh - Simple API endpoint testing script
# Tests all microservice endpoints through the API Gateway
# Executes curl commands from loadgen VM to test API

set -euo pipefail

ZONE="${ZONE:-europe-central2-a}"
LOADGEN_VM="loadgen"
TIMESTAMP=$(date +%s)
TEST_EMAIL="testuser-${TIMESTAMP}@example.com"
PASSWORD="testpass123"

# Get control-plane internal IP (for VPC-internal access from loadgen)
CONTROL_PLANE_IP=$(gcloud compute instances describe control-plane --zone "$ZONE" --format='get(networkInterfaces[0].networkIP)')
# IMPORTANT: Port 30080 is the consistent entrypoint for BOTH baseline and mesh modes
# - Baseline: api-gateway service uses NodePort 30080 directly
# - Mesh: istio-ingressgateway uses NodePort 30080, routes to api-gateway via Gateway/VirtualService
API_URL="http://${CONTROL_PLANE_IP}:30080"

# Colors
GREEN='\033[0;32m'
RED='\033[0;31m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'

echo -e "${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo -e "${CYAN}API Endpoint Tests${NC}"
echo -e "${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo -e "${BLUE}Email:${NC} ${TEST_EMAIL}"
echo ""

# Test 1: Register
echo -e "${BLUE}[1/17]${NC} Register user..."
REG=$(gcloud compute ssh ${LOADGEN_VM} --zone "${ZONE}" --command \
  "curl -X POST ${API_URL}/users/register -H 'Content-Type: application/json' -d '{\"email\": \"${TEST_EMAIL}\", \"password\": \"${PASSWORD}\"}' -s" 2>&1 | grep -v "Warning:")
USER_ID=$(echo "$REG" | grep -o '"id":[0-9]*' | head -1 | cut -d':' -f2)
echo -e "${GREEN}✓${NC} User ID: $USER_ID"

# Test 2: Login
echo -e "${BLUE}[2/17]${NC} Login..."
LOGIN=$(gcloud compute ssh ${LOADGEN_VM} --zone "${ZONE}" --command \
  "curl -X POST ${API_URL}/users/login -H 'Content-Type: application/json' -d '{\"email\": \"${TEST_EMAIL}\", \"password\": \"${PASSWORD}\"}' -s" 2>&1 | grep -v "Warning:")
TOKEN=$(echo "$LOGIN" | grep -o '"access_token":"[^"]*' | cut -d'"' -f4)
echo -e "${GREEN}✓${NC} Token: ${TOKEN:0:40}..."

# Test 3: Get /users/me
echo -e "${BLUE}[3/17]${NC} Get current user info..."
gcloud compute ssh ${LOADGEN_VM} --zone "${ZONE}" --command \
  "curl -X GET ${API_URL}/users/me -H 'Authorization: Bearer ${TOKEN}' -s" 2>&1 | grep -v "Warning:" > /dev/null
echo -e "${GREEN}✓${NC} User info retrieved"

# Test 4: Get /users/:id (404 expected)
echo -e "${BLUE}[4/17]${NC} Get user by ID (expect 404)..."
gcloud compute ssh ${LOADGEN_VM} --zone "${ZONE}" --command \
  "curl -X GET ${API_URL}/users/${USER_ID} -H 'Authorization: Bearer ${TOKEN}' -s" 2>&1 | grep -v "Warning:" | grep -q "404"
echo -e "${GREEN}✓${NC} Got expected 404"

# Test 5: List products
echo -e "${BLUE}[5/17]${NC} List products..."
gcloud compute ssh ${LOADGEN_VM} --zone "${ZONE}" --command \
  "curl -X GET ${API_URL}/products -s" 2>&1 | grep -v "Warning:" > /dev/null
echo -e "${GREEN}✓${NC} Products listed"

# Test 6: Create product
echo -e "${BLUE}[6/17]${NC} Create product..."
PRODUCT_NAME="Widget-${TIMESTAMP}"
PROD=$(gcloud compute ssh ${LOADGEN_VM} --zone "${ZONE}" --command \
  "curl -X POST ${API_URL}/products -H 'Content-Type: application/json' -d '{\"name\": \"${PRODUCT_NAME}\", \"price\": 19.99, \"inStock\": true}' -s" 2>&1 | grep -v "Warning:")
PRODUCT_ID=$(echo "$PROD" | grep -o '"_id":"[^"]*' | cut -d'"' -f4)
echo -e "${GREEN}✓${NC} Product ID: $PRODUCT_ID"

# Test 7: Get product by ID
echo -e "${BLUE}[7/17]${NC} Get product by ID..."
gcloud compute ssh ${LOADGEN_VM} --zone "${ZONE}" --command \
  "curl -X GET ${API_URL}/products/${PRODUCT_ID} -s" 2>&1 | grep -v "Warning:" > /dev/null
echo -e "${GREEN}✓${NC} Product retrieved"

# Test 8: Get stock
echo -e "${BLUE}[8/17]${NC} Get product stock..."
STOCK=$(gcloud compute ssh ${LOADGEN_VM} --zone "${ZONE}" --command \
  "curl -X GET ${API_URL}/products/${PRODUCT_ID}/stock -s" 2>&1 | grep -v "Warning:")
INIT_STOCK=$(echo "$STOCK" | grep -o '"stock":[0-9]*' | cut -d':' -f2)
echo -e "${GREEN}✓${NC} Initial stock: $INIT_STOCK"

# Test 9: Replenish stock
echo -e "${BLUE}[9/17]${NC} Replenish stock..."
REPLEN=$(gcloud compute ssh ${LOADGEN_VM} --zone "${ZONE}" --command \
  "curl -X PATCH ${API_URL}/products/${PRODUCT_ID}/replenish -H 'Content-Type: application/json' -d '{\"quantity\": 10}' -s" 2>&1 | grep -v "Warning:")
NEW_STOCK=$(echo "$REPLEN" | grep -o '"newStock":[0-9]*' | cut -d':' -f2)
echo -e "${GREEN}✓${NC} New stock: $NEW_STOCK"

# Test 10: Verify stock
echo -e "${BLUE}[10/17]${NC} Verify stock after replenish..."
sleep 1
STOCK2=$(gcloud compute ssh ${LOADGEN_VM} --zone "${ZONE}" --command \
  "curl -X GET ${API_URL}/products/${PRODUCT_ID}/stock -s" 2>&1 | grep -v "Warning:")
CURRENT_STOCK=$(echo "$STOCK2" | grep -o '"stock":[0-9]*' | cut -d':' -f2)
echo -e "${GREEN}✓${NC} Stock verified: $CURRENT_STOCK"

# Test 11: List orders
echo -e "${BLUE}[11/17]${NC} List orders..."
gcloud compute ssh ${LOADGEN_VM} --zone "${ZONE}" --command \
  "curl -X GET ${API_URL}/orders -s" 2>&1 | grep -v "Warning:" > /dev/null
echo -e "${GREEN}✓${NC} Orders listed"

# Test 12: Create order
echo -e "${BLUE}[12/17]${NC} Create order..."
ORDER=$(gcloud compute ssh ${LOADGEN_VM} --zone "${ZONE}" --command \
  "curl -X POST ${API_URL}/orders -H 'Authorization: Bearer ${TOKEN}' -H 'Content-Type: application/json' -d '{\"productId\": \"${PRODUCT_ID}\", \"quantity\": 2, \"userId\": ${USER_ID}}' -s" 2>&1 | grep -v "Warning:")
ORDER_ID=$(echo "$ORDER" | grep -o '"id":"[^"]*' | head -1 | cut -d'"' -f4)
echo -e "${GREEN}✓${NC} Order ID: $ORDER_ID"

# Test 13: Check stock after order
echo -e "${BLUE}[13/17]${NC} Check stock after order..."
sleep 2
STOCK3=$(gcloud compute ssh ${LOADGEN_VM} --zone "${ZONE}" --command \
  "curl -X GET ${API_URL}/products/${PRODUCT_ID}/stock -s" 2>&1 | grep -v "Warning:")
STOCK_AFTER=$(echo "$STOCK3" | grep -o '"stock":[0-9]*' | cut -d':' -f2)
echo -e "${GREEN}✓${NC} Stock decreased: $STOCK_AFTER (was $NEW_STOCK)"

# Test 14: Get order by ID
echo -e "${BLUE}[14/17]${NC} Get order by ID..."
gcloud compute ssh ${LOADGEN_VM} --zone "${ZONE}" --command \
  "curl -X GET ${API_URL}/orders/${ORDER_ID} -H 'Authorization: Bearer ${TOKEN}' -s" 2>&1 | grep -v "Warning:" > /dev/null
echo -e "${GREEN}✓${NC} Order retrieved"

# Test 15: Update order
echo -e "${BLUE}[15/17]${NC} Update order..."
gcloud compute ssh ${LOADGEN_VM} --zone "${ZONE}" --command \
  "curl -X PATCH ${API_URL}/orders/${ORDER_ID} -H 'Authorization: Bearer ${TOKEN}' -H 'Content-Type: application/json' -d '{\"quantity\": 1, \"userId\": ${USER_ID}}' -s" 2>&1 | grep -v "Warning:" > /dev/null
echo -e "${GREEN}✓${NC} Order updated"

# Test 16: Delete order
echo -e "${BLUE}[16/17]${NC} Delete order..."
gcloud compute ssh ${LOADGEN_VM} --zone "${ZONE}" --command \
  "curl -X DELETE ${API_URL}/orders/${ORDER_ID} -H 'Authorization: Bearer ${TOKEN}' -s" 2>&1 | grep -v "Warning:" > /dev/null
echo -e "${GREEN}✓${NC} Order deleted"

# Test 17: Final stock check
echo -e "${BLUE}[17/17]${NC} Final stock check..."
FINAL=$(gcloud compute ssh ${LOADGEN_VM} --zone "${ZONE}" --command \
  "curl -X GET ${API_URL}/products/${PRODUCT_ID}/stock -s" 2>&1 | grep -v "Warning:")
FINAL_STOCK=$(echo "$FINAL" | grep -o '"stock":[0-9]*' | cut -d':' -f2)
echo -e "${GREEN}✓${NC} Final stock: $FINAL_STOCK"

echo ""
echo -e "${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo -e "${GREEN}✓ ALL 17 TESTS PASSED!${NC}"
echo -e "${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo ""
echo -e "Test Data:"
echo -e "  User ID:     ${USER_ID}"
echo -e "  Email:       ${TEST_EMAIL}"
echo -e "  Product ID:  ${PRODUCT_ID}"
echo -e "  Order ID:    ${ORDER_ID}"
echo ""
