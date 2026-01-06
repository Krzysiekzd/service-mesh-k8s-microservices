#!/usr/bin/env bash
# build-push-all.sh
# Build and push all Node.js microservice images to Artifact Registry.
# Requires env vars: REGISTRY, PROJECT, TAG (export before running).
# Optional: USE_BUILDX=1 to use docker buildx, PARALLEL=<n> to build concurrently.

set -euo pipefail

# Determine repo root so script can run from any directory
REPO_ROOT=$(git rev-parse --show-toplevel 2>/dev/null || pwd)

# Auto-load optional config file (can override defaults)
CONFIG_FILE=${CONFIG_FILE:-${REPO_ROOT}/scripts/images.env}
if [[ -f "${CONFIG_FILE}" ]]; then
  # shellcheck disable=SC1090
  source "${CONFIG_FILE}"
fi

TFVARS=${TFVARS_PATH:-${REPO_ROOT}/terraform-gcp/envs/prod/terraform.tfvars}

# Derive PROJECT/REGION from terraform vars if unset
if [[ -z "${PROJECT:-}" && -f "${TFVARS}" ]]; then
  PROJECT=$(awk -F '"' '/project_id/ {print $2}' "${TFVARS}" | head -n1 || true)
fi
if [[ -z "${REGION:-}" && -f "${TFVARS}" ]]; then
  REGION=$(awk -F '"' '/region/ {print $2}' "${TFVARS}" | head -n1 || true)
fi
# Derive REGISTRY from REGION if unset
if [[ -z "${REGISTRY:-}" && -n "${REGION:-}" ]]; then
  REGISTRY="${REGION}-docker.pkg.dev"
fi
# Derive artifact repo name if unset
if [[ -z "${ARTIFACT_REPO:-}" && -f "${TFVARS}" ]]; then
  ARTIFACT_REPO=$(awk -F '"' '/artifact_repo_name/ {print $2}' "${TFVARS}" | head -n1 || true)
fi
# Fallback
ARTIFACT_REPO=${ARTIFACT_REPO:-containers}
# Derive TAG from git if unset
if [[ -z "${TAG:-}" ]]; then
  if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    TAG=$(git rev-parse --short HEAD)-$(date +%Y%m%d%H%M%S)
  else
    TAG="manual"
  fi
fi

if [[ -z "${REGISTRY:-}" || -z "${PROJECT:-}" || -z "${TAG:-}" ]]; then
  echo "ERROR: Could not determine REGISTRY, PROJECT or TAG." >&2
  echo "Set them manually or provide terraform tfvars and/or config file." >&2
  exit 1
fi

echo "==> Using configuration:" >&2
printf '    PROJECT=%s\n    REGION=%s\n    REGISTRY=%s\n    ARTIFACT_REPO=%s\n    TAG=%s\n' "${PROJECT}" "${REGION:-<unknown>}" "${REGISTRY}" "${ARTIFACT_REPO}" "${TAG}" >&2

SERVICES=( \
  api-gateway \
  inventory-service \
  notification-service \
  order-event-listener \
  order-service \
  product-event-listener \
  product-service \
  user-service \
)

DRY_RUN=${DRY_RUN:-0}

# Authenticate docker to Artifact Registry (skip if DRY_RUN=1)
if [[ "${DRY_RUN}" != "1" ]]; then
  echo "==> Configuring docker auth for ${REGISTRY}"
  gcloud auth configure-docker "${REGISTRY}" >/dev/null
else
  echo "==> DRY_RUN: Skipping docker auth"
fi

build_image() {
  local svc="$1"
  local dir="${REPO_ROOT}/nodejs-microservices/${svc}"
  if [[ ! -f "${dir}/Dockerfile" ]]; then
    echo "[SKIP] ${svc} (Dockerfile not found)" >&2
    return 0
  fi
  local image="${REGISTRY}/${PROJECT}/${ARTIFACT_REPO}/${svc}:${TAG}"
  echo "==> Building ${image}" >&2
  if [[ "${DRY_RUN}" == "1" ]]; then
    echo "docker build -t ${image} ${dir}" >&2
    echo "docker push ${image}" >&2
    return 0
  fi
  if [[ "${USE_BUILDX:-}" == "1" ]]; then
    docker buildx build --progress=plain -t "${image}" "${dir}" --push
  else
    docker build -t "${image}" "${dir}"
    docker push "${image}"
  fi
}

PARALLEL=${PARALLEL:-1}

if [[ "${PARALLEL}" -gt 1 ]]; then
  echo "==> Parallel build enabled (PARALLEL=${PARALLEL})"
  export -f build_image
  export REGISTRY PROJECT TAG USE_BUILDX DRY_RUN
  printf '%s\n' "${SERVICES[@]}" | xargs -n1 -P "${PARALLEL}" bash -c 'build_image "$0"'
else
  for svc in "${SERVICES[@]}"; do
    build_image "${svc}"
  done
fi

echo "==> Done. Images processed with tag ${TAG} (DRY_RUN=${DRY_RUN})"
