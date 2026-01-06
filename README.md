# gcp-terraform-mesh

End‑to‑end reference for provisioning self‑managed Kubernetes on GCP VMs, deploying microservices (baseline & Istio mesh), and running load tests.
Microservices sourced (with modifications) from: [https://github.com/JawherKl/nodejs-microservices](https://github.com/JawherKl/nodejs-microservices)

## 0. Setup Terraform Backend

Set up tf backend first. Instructions: [terraform-gcp/backend/README.md](terraform-gcp/backend/README.md)

## 1. Prerequisites

- Tools: `gcloud` (>= 470), `terraform` (~> 1.12.0), `docker`, `kustomize` (or `kubectl kustomize`), `kubectl` local (optional), `jq`.
- GCP project with billing enabled.
- Enable APIs (only once) using helper script:

```bash
bash scripts/enable-apis.sh              # or: bash scripts/enable-apis.sh <project-id>
```

## 2. Repo Layout (key parts)

```text
terraform-gcp/
  backend/
  envs/prod/
  modules/
scripts/
kubernetes/
  manifests/
    base/
    overlays/
      baseline/
      mesh/
nodejs-microservices/
k6/
benchmarks/
```

## 3. Variables to Set / Replace

Edit `terraform-gcp/envs/prod/terraform.tfvars`:

- `project_id` (GCP project)
- `region` (e.g. `europe-central2`)
- `zone` (e.g. `europe-central2-a`)
- `ssh_source_ip` (your current public IP in CIDR `/32`)
- Optional: uncomment `billing_account`, `budget_amount`
- Adjust machine types / `boot_disk_gb` as needed.
- `image_tag` (default `v1`) used by image build script.

Artifact Registry:

- `artifact_repo_name` (default `containers`)
- `artifact_repo_format` (default `DOCKER`)

Helper script auto-derives build vars; manual exports only if overriding:

- `REGISTRY=<region>-docker.pkg.dev`
- `PROJECT=<project_id>`
- `TAG=<image tag>` (override; otherwise script uses git SHA + timestamp or `image_tag`)

## 5. Provision Infrastructure

```bash
cd ../envs/prod
terraform init
terraform apply
```

Creates:

- VPC `main-vpc`, subnet `main-subnet`
- Firewalls (internal, SSH, NodePort range)
- VMs: control-plane, app-worker-1 (role=app1), app-worker-2 (role=app2), data-worker (role=data), loadgen
- Artifact Registry repository
- **IAM service account** `k8s-worker-nodes` with Artifact Registry access
- **IAM permissions** for container image pulls and node functionality
- Optional budget

Startup scripts:

- Control-plane: containerd, kubeadm init, Flannel, join script `/root/join.sh`
- Workers: prerequisites only (await join) + **proper service account**
- Loadgen: k6, wrk, hey, kubectl

**Key Infrastructure Improvements:**

- Worker nodes automatically configured with service account for Artifact Registry
- Proper IAM roles: `artifactregistry.reader`, `logging.logWriter`, `monitoring.metricWriter`
- Cloud-platform scope for comprehensive GCP API access

## 6. Build & Push Images (All Services)

Script `scripts/build-push-all.sh` auto-derives project, region, registry, artifact repo and tag (from git + timestamp or `image_tag` in tfvars). It pushes images under:
`<REGISTRY>/<PROJECT>/<artifact_repo_name>/<service>:<TAG>`

**IMPORTANT** - use the `latest` tag for simplicity in deployment manifests.

### Step 1: Build and Push Images

Run from repo root (or any directory):

```bash
TAG=latest bash scripts/build-push-all.sh  # build & push with latest tag
# Optional overrides:
TAG=mytag REGISTRY=europe-central2-docker.pkg.dev bash scripts/build-push-all.sh
DRY_RUN=1 bash scripts/build-push-all.sh  # show commands only
PARALLEL=4 bash scripts/build-push-all.sh # concurrent builds
```

### Step 2: Pre-pull Images on Worker Nodes (Required)

Due to Docker authentication complexities with Artifact Registry, images must be pre-pulled directly on worker nodes:

```bash
# Pull latest images on all workers
bash scripts/pull-images.sh

# Pull specific tag
bash scripts/pull-images.sh --tag v1.0

# Pull in parallel (faster)
bash scripts/pull-images.sh --parallel
```

This script:
- Pulls all microservice images directly to worker nodes
- Bypasses Kubernetes image pull authentication issues
- Verifies images are available locally on each node

Retrieve values via terraform outputs if needed:

```bash
cd terraform-gcp/envs/prod
terraform output -raw artifact_repo_url   # registry URL
terraform output -raw image_tag           # default tag (v1 unless changed)
```

## 7. Setup Kubernetes Cluster (Automated)

### Option A: Automated Setup (Recommended)

```bash
# Set your zone and project (optional, will use defaults from terraform.tfvars)
export ZONE=europe-central2-a
export PROJECT_ID=  #🐸 - replace all occurrences of this project id if you want to replicate the setup

# Run the automated setup script
bash scripts/setup-cluster.sh
```

This script will:

- Wait for control plane to be ready
- Join all worker nodes to the cluster
- Apply Flannel CNI for pod networking
- Label nodes with appropriate roles
- Verify cluster health

### Option B: Manual Setup

If you prefer manual control, follow these steps:

SSH to control plane and get join command:

```bash
gcloud compute ssh control-plane --zone <zone>
sudo kubeadm token create --print-join-command
```

Join workers (run the printed command on each):

```bash
gcloud compute ssh app-worker-1 --zone <zone>
# paste join command
gcloud compute ssh app-worker-2 --zone <zone>
# paste join command
gcloud compute ssh data-worker --zone <zone>
# paste join command
```

Apply Flannel CNI (if not applied by startup script):

```bash
gcloud compute ssh control-plane --zone <zone>
sudo kubectl apply -f https://github.com/flannel-io/flannel/releases/latest/download/kube-flannel.yml --kubeconfig /etc/kubernetes/admin.conf
```

Wait for nodes to be Ready:

```bash
sudo kubectl get nodes --kubeconfig /etc/kubernetes/admin.conf
```

## 8. Label Kubernetes Nodes

**Note**: This step is automatically handled by the `scripts/setup-cluster.sh` script if you used Option A above.

For manual labeling:

```bash
gcloud compute ssh control-plane --zone <zone>
sudo kubectl label node app-worker-1 role=app1 --overwrite --kubeconfig /etc/kubernetes/admin.conf
sudo kubectl label node app-worker-2 role=app2 --overwrite --kubeconfig /etc/kubernetes/admin.conf
sudo kubectl label node data-worker role=data --overwrite --kubeconfig /etc/kubernetes/admin.conf
```

## 9. Deploy Baseline

### Option A: Automated Deployment (Recommended)

Use the automated deployment script that handles manifest building, variable substitution, and deployment:

```bash
# Basic deployment
bash scripts/deploy.sh baseline

# Deploy and restart pods to force image pull
bash scripts/deploy.sh baseline --restart-pods

# Deploy with full service restart on worker nodes
bash scripts/deploy.sh baseline --restart-services --restart-pods
```

The script will:
- Build manifests with kustomize
- Substitute environment variables (REGISTRY, PROJECT)
- Fix image paths to include artifact repository
- Copy manifests to control plane
- Apply to cluster
- Show deployment status

### Option B: Manual Deployment

```bash
cd kubernetes/manifests/overlays/baseline
kustomize build . | kubectl apply -f -
```

Check:

```bash
kubectl get pods -n app
kubectl get pods -n data
```

Access via NodePort:

```bash
EXTERNAL_IP=$(gcloud compute instances describe app-worker-1 --zone <zone> --format='get(networkInterfaces[0].accessConfigs[0].natIP)')
curl http://$EXTERNAL_IP:30080/healthz
```

## 10. Install Istio Service Mesh

Before deploying the mesh overlay, you need to install Istio on your cluster.

### Option A: Automated Installation (Recommended)

```bash
# Install Istio with default profile (control plane + ingress gateway)
bash scripts/install-istio.sh

# Install with minimal profile (control plane only, no gateway)
bash scripts/install-istio.sh --profile minimal

# Install with demo profile (all components + tracing)
bash scripts/install-istio.sh --profile demo

# Check installation status
bash scripts/install-istio.sh --check-only
```

The script will:
- Download Istio (default version 1.28.0)
- Run pre-installation checks
- Install Istio with your chosen profile
- Verify the installation
- Wait for control plane to be ready

**Istio Profiles:**
- `default` - Istiod + ingress gateway - **recommended for this project** (required for Gateway resources)
- `minimal` - Only Istiod (control plane), no gateways
- `demo` - All components including ingress/egress gateways and tracing

### Option B: Manual Installation

```bash
# SSH to control plane
gcloud compute ssh control-plane --zone <zone>

# Download Istio
curl -L https://istio.io/downloadIstio | sh -
cd istio-1.28.0

# Add istioctl to PATH
export PATH=$PWD/bin:$PATH

# Run pre-installation check
istioctl x precheck

# Install Istio with default profile (includes ingress gateway)
sudo istioctl install --set profile=default -y

# Verify installation (should see istiod and istio-ingressgateway)
sudo kubectl get pods -n istio-system --kubeconfig /etc/kubernetes/admin.conf
```

### Verify Istio Installation

```bash
# Check Istio control plane and ingress gateway
gcloud compute ssh control-plane --zone <zone>
sudo kubectl get pods -n istio-system --kubeconfig /etc/kubernetes/admin.conf

# Expected output: istiod and istio-ingressgateway pods in Running status
# NAME                                    READY   STATUS    RESTARTS   AGE
# istio-ingressgateway-xxxxx-xxxxx        1/1     Running   0          2m
# istiod-xxxxx-xxxxx                      1/1     Running   0          2m
```

## 11. Deploy Mesh Variant

After Istio is installed, deploy the mesh overlay to enable service mesh features.

### Option A: Automated Deployment with Mesh Switch

```bash
# Deploy mesh overlay (automatically restarts pods to inject sidecars)
bash scripts/deploy-with-mesh-switch.sh mesh
```

The script will:
- Validate Istio is installed and healthy
- Build and apply mesh manifests
- Label namespaces for sidecar injection
- Apply Istio configurations (PeerAuthentication, DestinationRules, etc.)
- Automatically restart all app pods to inject Istio sidecars
- Verify sidecar injection
- Show deployment status

### Option B: Manual Deployment

```bash
cd kubernetes/manifests/overlays/mesh
kustomize build . | kubectl apply -f -

# Restart pods to inject sidecars
kubectl delete pods --all -n app
```

### Verify Mesh Deployment

Check that pods have Istio sidecars injected:

```bash
# Check pod containers (should see istio-proxy alongside your app container)
gcloud compute ssh control-plane --zone <zone>
sudo kubectl get pods -n app -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.containers[*].name}{"\n"}{end}' --kubeconfig /etc/kubernetes/admin.conf

# Expected output format:
# api-gateway-xxxxx        api-gateway istio-proxy
# user-service-xxxxx       user-service istio-proxy
```

Check Istio configuration:

```bash
# View sidecar injection status
sudo kubectl get namespace app --show-labels --kubeconfig /etc/kubernetes/admin.conf

# Check peer authentication (mTLS configuration)
sudo kubectl get peerauthentication -n istio-system --kubeconfig /etc/kubernetes/admin.conf

# Check destination rules
sudo kubectl get destinationrule -n app --kubeconfig /etc/kubernetes/admin.conf
```

### Switch Between Baseline and Mesh

You can easily switch between baseline (no mesh) and mesh configurations:

```bash
# Switch to mesh mode
bash scripts/deploy-with-mesh-switch.sh mesh

# Switch back to baseline mode
bash scripts/deploy-with-mesh-switch.sh baseline
```

### Uninstall Istio

If you need to completely remove Istio:

```bash
# Uninstall Istio from cluster
bash scripts/install-istio.sh --uninstall
```

## 12. Load Testing

```bash
gcloud compute ssh loadgen --zone <zone>
hey -z 30s http://$EXTERNAL_IP:30080/api/products
wrk -t2 -c50 -d30s http://$EXTERNAL_IP:30080/api/products
```

## 13. Observability

```bash
kubectl top nodes
kubectl top pods -n app
```

## 14. Helper Scripts

**Cluster Management:**

```bash
bash scripts/setup-cluster.sh                    # automated cluster setup (steps 7-8)
bash scripts/setup-cluster.sh check              # check prerequisites
bash scripts/setup-cluster.sh status             # show cluster status
bash scripts/install-storage-provisioner.sh      # install storage provisioner (if not auto-installed)
```

**Pod Management & Troubleshooting:**

```bash
bash scripts/check-pods.sh                       # check status of all pods
bash scripts/check-pods.sh --namespace app       # check specific namespace
bash scripts/check-pods.sh --detailed --events   # show detailed info and events
bash scripts/check-pods.sh --logs                # show logs from failed pods
bash scripts/cleanup-cluster.sh                  # clean up old ReplicaSets and pods
bash scripts/cleanup-cluster.sh --delete-all-pods --force  # force cleanup without confirmation
```

**Service Mesh:**

```bash
bash scripts/install-istio.sh                       # install Istio service mesh
bash scripts/install-istio.sh --profile default     # install with ingress gateway
bash scripts/install-istio.sh --check-only          # check Istio installation status
bash scripts/install-istio.sh --uninstall           # remove Istio from cluster
```

**Deployment:**

```bash
bash scripts/deploy.sh baseline                     # deploy baseline overlay
bash scripts/deploy.sh mesh                         # deploy mesh overlay (requires Istio)
bash scripts/deploy.sh baseline --restart-pods      # deploy and restart pods
bash scripts/deploy.sh baseline --restart-services  # deploy with service restart

# New mesh-aware deployment script
bash scripts/deploy-with-mesh-switch.sh baseline    # switch to baseline (mesh OFF)
bash scripts/deploy-with-mesh-switch.sh mesh        # switch to mesh (mesh ON)
```

**Image Building:**

```bash
bash scripts/build-push-all.sh            # build & push all service images
TAG=latest bash scripts/build-push-all.sh # build & push with specific tag
bash scripts/pull-images.sh               # pre-pull images on worker nodes
bash scripts/pull-images.sh --parallel    # pre-pull in parallel (faster)
```

**VM Management:**

```bash
bash vm-scripts/list-ips.sh      # list VM IP addresses
bash vm-scripts/stop-vms.sh      # stop all VMs
bash vm-scripts/destroy-vms.sh   # destroy all VMs
```

**API Setup:**

```bash
bash scripts/enable-apis.sh      # enable required GCP APIs
```

## 15. Changes & Updates

- Infra tweaks: edit `terraform.tfvars` then `terraform apply`
- New image: rerun build script with new TAG or updated code
- Node placement: adjust node labels or `nodeSelector`
- Switch mesh on/off: use `deploy-with-mesh-switch.sh baseline` or `mesh`

## 16. Cleanup

```bash
kubectl delete ns app data || true
bash vm-scripts/destroy-vms.sh
cd terraform-gcp/envs/prod && terraform destroy
cd ../backend && terraform destroy
```
