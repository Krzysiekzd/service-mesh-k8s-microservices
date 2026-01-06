#!/bin/bash
# setup-cluster.sh - Automated Kubernetes cluster setup script
# This script automates steps 7-8 from the README: join workers, apply CNI, and label nodes

set -euo pipefail

# Configuration - update these values as needed
ZONE="europe-central2-a"
PROJECT_ID=" " #🐸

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

# Check prerequisites
check_prerequisites() {
    log_info "Checking prerequisites..."
    
    if ! command -v gcloud &> /dev/null; then
        log_error "gcloud CLI is not installed or not in PATH"
        exit 1
    fi
    
    if ! gcloud auth list --filter=status:ACTIVE --format="value(account)" | head -n1 &> /dev/null; then
        log_error "No active gcloud authentication found. Run 'gcloud auth login'"
        exit 1
    fi
    
    # Set project if provided
    if [ -n "${PROJECT_ID}" ]; then
        gcloud config set project "${PROJECT_ID}"
    fi
    
    log_success "Prerequisites check passed"
}

# Wait for control plane to be ready
wait_for_control_plane() {
    log_info "Waiting for control plane to be ready..."
    
    local max_attempts=30
    local attempt=1
    
    while [ $attempt -le $max_attempts ]; do
        log_info "Attempt $attempt/$max_attempts: Checking control plane status..."
        
        if gcloud compute ssh control-plane --zone "$ZONE" --command "sudo kubectl get nodes --kubeconfig /etc/kubernetes/admin.conf" &> /dev/null; then
            log_success "Control plane is ready!"
            return 0
        fi

        log_info "Control plane not ready yet, waiting 10 seconds..."
        sleep 10
        ((attempt++))
    done
    
    log_error "Control plane failed to become ready after $max_attempts attempts"
    exit 1
}

# Get join command from control plane
get_join_command() {
    log_info "Retrieving join command from control plane..."
    
    local join_command
    join_command=$(gcloud compute ssh control-plane --zone "$ZONE" --command "sudo kubeadm token create --print-join-command" 2>/dev/null)
    
    if [ -z "$join_command" ]; then
        log_error "Failed to retrieve join command"
        exit 1
    fi
    
    log_success "Join command retrieved successfully"
    echo "$join_command"
}

# Join worker nodes to cluster
join_workers() {
    local join_command="$1"
    local workers=("app-worker-1" "app-worker-2" "data-worker")
    
    log_info "Joining worker nodes to the cluster..."
    
    # Check which nodes are already in the cluster
    local existing_nodes
    existing_nodes=$(gcloud compute ssh control-plane --zone "$ZONE" --command "sudo kubectl get nodes --kubeconfig /etc/kubernetes/admin.conf --no-headers | cut -d' ' -f1" 2>/dev/null || echo "")
    
    for worker in "${workers[@]}"; do
        if echo "$existing_nodes" | grep -q "^$worker$"; then
            log_warning "$worker is already part of the cluster, skipping..."
            continue
        fi
        
        log_info "Joining $worker to the cluster..."
        
        if gcloud compute ssh "$worker" --zone "$ZONE" --command "sudo $join_command --cri-socket=unix:///var/run/cri-dockerd.sock" &> /dev/null; then
            log_success "$worker joined successfully"
        else
            log_error "Failed to join $worker"
            exit 1
        fi
    done
    
    log_success "Worker node joining process completed"
}

# Configure Docker authentication for GCP Artifact Registry
configure_docker_auth() {
    local workers=("app-worker-1" "app-worker-2" "data-worker")
    
    log_info "Configuring Docker authentication for Artifact Registry..."
    
    for worker in "${workers[@]}"; do
        log_info "Configuring Docker auth on $worker..."
        
        # Install gcloud on the worker node if not present and configure Docker auth
        if gcloud compute ssh "$worker" --zone "$ZONE" --command "
            # Install gcloud if not present
            if ! command -v gcloud &> /dev/null; then
                echo 'deb [signed-by=/usr/share/keyrings/cloud.google.gpg] https://packages.cloud.google.com/apt cloud-sdk main' | sudo tee -a /etc/apt/sources.list.d/google-cloud-sdk.list
                curl https://packages.cloud.google.com/apt/doc/apt-key.gpg | sudo apt-key --keyring /usr/share/keyrings/cloud.google.gpg add -
                sudo apt-get update && sudo apt-get install -y google-cloud-cli
            fi
            # Configure Docker for GCP authentication
            gcloud auth configure-docker europe-central2-docker.pkg.dev --quiet
        " &> /dev/null; then
            log_success "$worker Docker authentication configured"
        else
            log_error "Failed to configure Docker authentication on $worker"
            exit 1
        fi
    done
    
    log_success "Docker authentication configuration completed"
}

# Apply Flannel CNI
apply_flannel() {
    log_info "Applying Flannel CNI..."
    
    # Check if Flannel is already applied
    if gcloud compute ssh control-plane --zone "$ZONE" --command "sudo kubectl get pods -n kube-flannel --kubeconfig /etc/kubernetes/admin.conf" &> /dev/null; then
        log_warning "Flannel appears to already be installed, skipping..."
        return 0
    fi
    
    # Apply Flannel
    if gcloud compute ssh control-plane --zone "$ZONE" --command "sudo kubectl apply -f https://github.com/flannel-io/flannel/releases/latest/download/kube-flannel.yml --kubeconfig /etc/kubernetes/admin.conf" &> /dev/null; then
        log_success "Flannel CNI applied successfully"
    else
        log_error "Failed to apply Flannel CNI"
        exit 1
    fi
}

# Wait for nodes to be ready
wait_for_nodes_ready() {
    log_info "Waiting for all nodes to be ready..."
    
    local max_attempts=20
    local attempt=1
    
    while [ $attempt -le $max_attempts ]; do
        log_info "Attempt $attempt/$max_attempts: Checking node status..."
        
        local not_ready_count
        not_ready_count=$(gcloud compute ssh control-plane --zone "$ZONE" --command "sudo kubectl get nodes --kubeconfig /etc/kubernetes/admin.conf --no-headers | grep -c NotReady || true" 2>/dev/null)
        
        if [ "$not_ready_count" -eq 0 ]; then
            log_success "All nodes are ready!"
            return 0
        fi
        
        log_info "$not_ready_count nodes still not ready, waiting 30 seconds..."
        sleep 30
        ((attempt++))
    done
    
    log_error "Nodes failed to become ready after $max_attempts attempts"
    gcloud compute ssh control-plane --zone "$ZONE" --command "sudo kubectl get nodes --kubeconfig /etc/kubernetes/admin.conf" || true
    exit 1
}

# Label nodes with roles
label_nodes() {
    log_info "Labeling nodes with roles..."
    
    local labels=(
        "app-worker-1 role=app1"
        "app-worker-2 role=app2"
        "data-worker role=data"
    )
    
    for label in "${labels[@]}"; do
        local node_name=$(echo "$label" | cut -d' ' -f1)
        local role_label=$(echo "$label" | cut -d' ' -f2)
        
        # Check if node exists in cluster
        if ! gcloud compute ssh control-plane --zone "$ZONE" --command "sudo kubectl get node $node_name --kubeconfig /etc/kubernetes/admin.conf" &> /dev/null; then
            log_warning "$node_name not found in cluster, skipping label..."
            continue
        fi
        
        log_info "Labeling $node_name with $role_label..."
        
        if gcloud compute ssh control-plane --zone "$ZONE" --command "sudo kubectl label node $node_name $role_label --overwrite --kubeconfig /etc/kubernetes/admin.conf" &> /dev/null; then
            log_success "$node_name labeled successfully"
        else
            log_error "Failed to label $node_name"
            exit 1
        fi
    done
    
    log_success "Node labeling process completed"
}

# Install and verify storage provisioner
install_storage_provisioner() {
    log_info "Setting up storage provisioner for persistent volumes..."
    
    # Check if local-path-storage namespace exists
    if gcloud compute ssh control-plane --zone "$ZONE" --command "sudo kubectl get namespace local-path-storage --kubeconfig /etc/kubernetes/admin.conf" &> /dev/null; then
        log_info "Storage provisioner namespace already exists, verifying status..."
    else
        log_info "Installing local-path storage provisioner..."
        
        # Install storage provisioner
        if ! gcloud compute ssh control-plane --zone "$ZONE" --command "sudo kubectl apply -f https://raw.githubusercontent.com/rancher/local-path-provisioner/v0.0.28/deploy/local-path-storage.yaml --kubeconfig /etc/kubernetes/admin.conf" &> /dev/null; then
            log_error "Failed to install storage provisioner"
            exit 1
        fi
        
        log_success "Storage provisioner manifests applied"
        sleep 5
    fi
    
    # Wait for storage provisioner pod to be ready
    local max_attempts=30
    local attempt=1
    
    while [ $attempt -le $max_attempts ]; do
        if gcloud compute ssh control-plane --zone "$ZONE" --command "sudo kubectl get pods -n local-path-storage -l app=local-path-provisioner --kubeconfig /etc/kubernetes/admin.conf | grep -q Running" &> /dev/null; then
            log_success "Storage provisioner pod is running!"
            break
        fi
        
        if [ $attempt -eq 1 ]; then
            log_info "Waiting for storage provisioner pod to be ready..."
        fi
        
        sleep 10
        ((attempt++))
    done
    
    if [ $attempt -gt $max_attempts ]; then
        log_error "Storage provisioner pod failed to become ready"
        exit 1
    fi
    
    # Set as default storage class
    local storage_class_info
    storage_class_info=$(gcloud compute ssh control-plane --zone "$ZONE" --command "sudo kubectl get storageclass local-path --kubeconfig /etc/kubernetes/admin.conf -o jsonpath='{.metadata.annotations.storageclass\.kubernetes\.io/is-default-class}'" 2>/dev/null || echo "")
    
    if [ "$storage_class_info" != "true" ]; then
        log_info "Setting local-path as default storage class..."
        if gcloud compute ssh control-plane --zone "$ZONE" --command "sudo kubectl patch storageclass local-path -p '{\"metadata\": {\"annotations\":{\"storageclass.kubernetes.io/is-default-class\":\"true\"}}}' --kubeconfig /etc/kubernetes/admin.conf" &> /dev/null; then
            log_success "local-path set as default storage class"
        else
            log_warning "Failed to set default storage class, but continuing..."
        fi
    else
        log_success "local-path is already set as default storage class"
    fi
}

# Show cluster status
show_cluster_status() {
    log_info "Current cluster status:"
    echo
    gcloud compute ssh control-plane --zone "$ZONE" --command "sudo kubectl get nodes --kubeconfig /etc/kubernetes/admin.conf -o wide" || true
    echo
    gcloud compute ssh control-plane --zone "$ZONE" --command "sudo kubectl get pods -A --kubeconfig /etc/kubernetes/admin.conf" || true
    echo
    log_info "Storage classes:"
    gcloud compute ssh control-plane --zone "$ZONE" --command "sudo kubectl get storageclass --kubeconfig /etc/kubernetes/admin.conf" || true
}

# Main execution
main() {
    log_info "Starting Kubernetes cluster setup..."
    log_info "Project: $PROJECT_ID"
    log_info "Zone: $ZONE"
    echo
    
    check_prerequisites
    wait_for_control_plane
    
    local join_command
    join_command=$(get_join_command)
    
    join_workers "$join_command"
    configure_docker_auth
    apply_flannel
    wait_for_nodes_ready
    label_nodes
    install_storage_provisioner
    
    echo
    log_success "Kubernetes cluster setup completed successfully!"
    echo
    show_cluster_status
    
    echo
    log_info "Next steps:"
    log_info "1. Verify all pods are running: kubectl get pods -A"
    log_info "2. Deploy baseline applications: cd kubernetes/manifests/overlays/baseline && kustomize build . | kubectl apply -f -"
    log_info "3. Check the README for additional deployment steps"
}

# Handle script arguments
case "${1:-main}" in
    "check")
        check_prerequisites
        ;;
    "status")
        show_cluster_status
        ;;
    "main"|*)
        main
        ;;
esac
