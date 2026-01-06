#!/bin/bash
# count-k8s-loc.sh - Count lines of code in Kubernetes configurations
# Usage: ./count-k8s-loc.sh [baseline|mesh|all]
# Returns the number of lines of code in the specified Kubernetes overlay

set -euo pipefail

# Get script directory and repo root
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
MANIFESTS_BASE="${REPO_ROOT}/kubernetes/manifests"

# Colors
BLUE='\033[0;34m'
GREEN='\033[0;32m'
CYAN='\033[0;36m'
YELLOW='\033[1;33m'
NC='\033[0m'

# Usage
usage() {
    cat << EOF
Usage: $0 [overlay]

Count lines of code in Kubernetes configurations.

Arguments:
    overlay    Configuration to count: baseline, mesh, or all (default: all)

Examples:
    $0 baseline    # Count LOC for baseline configuration
    $0 mesh        # Count LOC for mesh configuration
    $0 all         # Count LOC for all configurations (default)

EOF
    exit 0
}

if [[ "${1:-}" == "--help" ]] || [[ "${1:-}" == "-h" ]]; then
    usage
fi

OVERLAY="${1:-all}"

# Validate overlay
if [[ "${OVERLAY}" != "baseline" && "${OVERLAY}" != "mesh" && "${OVERLAY}" != "all" ]]; then
    echo "Error: Invalid overlay '${OVERLAY}'. Must be 'baseline', 'mesh', or 'all'" >&2
    exit 1
fi

# Check if kustomize is available
if ! command -v kustomize &> /dev/null; then
    echo "Error: kustomize is not installed. Please install it first." >&2
    exit 1
fi

# Function to count lines in a kustomize build output
count_overlay_loc() {
    local overlay_name="$1"
    local overlay_path="${MANIFESTS_BASE}/overlays/${overlay_name}"
    
    if [[ ! -d "${overlay_path}" ]]; then
        echo "Error: Overlay directory not found: ${overlay_path}" >&2
        return 1
    fi
    
    # Build with kustomize and count lines
    local total_lines
    local yaml_lines
    local comment_lines
    local blank_lines
    local code_lines
    
    # Build manifests
    local manifest_output
    manifest_output=$(cd "${overlay_path}" && kustomize build . 2>/dev/null)
    
    # Count different types of lines
    total_lines=$(echo "$manifest_output" | wc -l)
    comment_lines=$(echo "$manifest_output" | grep -c '^\s*#' || true)
    blank_lines=$(echo "$manifest_output" | grep -c '^\s*$' || true)
    code_lines=$((total_lines - comment_lines - blank_lines))
    
    # Also count source files (before kustomize build)
    local source_files
    source_files=$(find "${overlay_path}" -name "*.yaml" -o -name "*.yml" 2>/dev/null || true)
    local source_loc=0
    if [[ -n "$source_files" ]]; then
        source_loc=$(cat $source_files 2>/dev/null | wc -l || echo 0)
    fi
    
    # Include base manifests for accurate count
    local base_loc=0
    if [[ -f "${overlay_path}/kustomization.yaml" ]] && grep -q "../../base" "${overlay_path}/kustomization.yaml" 2>/dev/null; then
        base_loc=$(find "${MANIFESTS_BASE}/base" -name "*.yaml" -o -name "*.yml" 2>/dev/null | xargs cat 2>/dev/null | wc -l || echo 0)
    fi
    
    echo "$overlay_name|$total_lines|$code_lines|$comment_lines|$blank_lines|$source_loc|$base_loc"
}

# Function to print results
print_results() {
    local overlay="$1"
    local total="$2"
    local code="$3"
    local comments="$4"
    local blank="$5"
    local source="$6"
    local base="$7"
    
    echo -e "${CYAN}=== ${overlay^^} Configuration ===${NC}"
    echo -e "${GREEN}Generated manifest:${NC}"
    echo -e "  Total lines:     ${BLUE}${total}${NC}"
    echo -e "  Code lines:      ${BLUE}${code}${NC} (excluding comments and blank lines)"
    echo -e "  Comment lines:   ${BLUE}${comments}${NC}"
    echo -e "  Blank lines:     ${BLUE}${blank}${NC}"
    if [[ "$base" -gt 0 ]]; then
        echo -e "${GREEN}Source files:${NC}"
        echo -e "  Base manifests:  ${BLUE}${base}${NC} lines (shared)"
        echo -e "  Overlay files:   ${BLUE}${source}${NC} lines (${overlay}-specific)"
        echo -e "  Total source:    ${BLUE}$((base + source))${NC} lines"
    fi
    echo ""
}

# Main logic
if [[ "${OVERLAY}" == "all" ]]; then
    echo -e "${YELLOW}Kubernetes Configuration Lines of Code Report${NC}"
    echo -e "${YELLOW}=============================================${NC}"
    echo ""
    
    # Count baseline
    if baseline_result=$(count_overlay_loc "baseline"); then
        IFS='|' read -r name total code comments blank source base <<< "$baseline_result"
        print_results "$name" "$total" "$code" "$comments" "$blank" "$source" "$base"
    fi
    
    # Count mesh
    if mesh_result=$(count_overlay_loc "mesh"); then
        IFS='|' read -r name total code comments blank source base <<< "$mesh_result"
        print_results "$name" "$total" "$code" "$comments" "$blank" "$source" "$base"
    fi
    
    # Summary comparison
    if [[ -n "${baseline_result:-}" ]] && [[ -n "${mesh_result:-}" ]]; then
        IFS='|' read -r _ b_total b_code _ _ b_source b_base <<< "$baseline_result"
        IFS='|' read -r _ m_total m_code _ _ m_source m_base <<< "$mesh_result"
        
        echo -e "${CYAN}=== COMPARISON ===${NC}"
        echo -e "Mesh overhead (generated):"
        echo -e "  Additional lines: ${BLUE}$((m_code - b_code))${NC} ($((100 * (m_code - b_code) / b_code))% increase)"
        echo -e "Mesh overhead (source):"
        echo -e "  Additional lines: ${BLUE}$((m_source - b_source))${NC} overlay-specific lines"
        echo ""
    fi
else
    # Count single overlay
    if result=$(count_overlay_loc "${OVERLAY}"); then
        IFS='|' read -r name total code comments blank source base <<< "$result"
        print_results "$name" "$total" "$code" "$comments" "$blank" "$source" "$base"
    else
        exit 1
    fi
fi

# JSON output option for automation
if [[ "${JSON_OUTPUT:-false}" == "true" ]]; then
    echo '{'
    if [[ "${OVERLAY}" == "all" ]]; then
        if [[ -n "${baseline_result:-}" ]]; then
            IFS='|' read -r _ b_total b_code b_comments b_blank b_source b_base <<< "$baseline_result"
            echo "  \"baseline\": {\"total\": $b_total, \"code\": $b_code, \"comments\": $b_comments, \"blank\": $b_blank, \"source\": $b_source, \"base\": $b_base},"
        fi
        if [[ -n "${mesh_result:-}" ]]; then
            IFS='|' read -r _ m_total m_code m_comments m_blank m_source m_base <<< "$mesh_result"
            echo "  \"mesh\": {\"total\": $m_total, \"code\": $m_code, \"comments\": $m_comments, \"blank\": $m_blank, \"source\": $m_source, \"base\": $m_base}"
        fi
    else
        if [[ -n "${result:-}" ]]; then
            IFS='|' read -r name total code comments blank source base <<< "$result"
            echo "  \"$name\": {\"total\": $total, \"code\": $code, \"comments\": $comments, \"blank\": $blank, \"source\": $source, \"base\": $base}"
        fi
    fi
    echo '}'
fi
