# Shared helpers for scripts/gcp/*.sh. Source it; don't run it.
# Reads settings from .env (see .env.example). Values already exported in the shell win.
# shellcheck shell=bash

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

load_env() {
  local f="$ROOT/.env" key val
  [[ -f $f ]] || return 0
  while IFS= read -r line || [[ -n $line ]]; do
    [[ $line =~ ^[[:space:]]*([A-Z_][A-Z0-9_]*)=(.*)$ ]] || continue
    key=${BASH_REMATCH[1]}
    val=${BASH_REMATCH[2]}
    val=${val%\"}; val=${val#\"}; val=${val%\'}; val=${val#\'}
    [[ -z ${!key:-} ]] && export "$key=$val"
  done <"$f"
}
load_env

# --- settings ---------------------------------------------------------------
GCP_PROJECT_ID=${GCP_PROJECT_ID:-$(gcloud config get-value project 2>/dev/null)}
[[ -n $GCP_PROJECT_ID ]] || { echo "Set GCP_PROJECT_ID in .env" >&2; exit 1; }
GCP_USER=${GCP_USER:-$(gcloud config get-value account 2>/dev/null)}
GE_LOCATION=${GE_LOCATION:-global}
BUDGET_USD=${BUDGET_USD:-5}
BUDGET_NAME=${BUDGET_NAME:-snowflake-mcp-demo}
GE_STRICT_EGRESS=${GE_STRICT_EGRESS:-false}

# Derived (looked up once, unless set in .env)
GCP_PROJECT_NUMBER=${GCP_PROJECT_NUMBER:-$(gcloud projects describe "$GCP_PROJECT_ID" --format='value(projectNumber)')}
GCP_ORG_ID=${GCP_ORG_ID:-$(gcloud projects get-ancestors "$GCP_PROJECT_ID" --format=json \
  | jq -r '.[] | select(.type=="organization") | .id')}

# Billing calls are charged to this project's quota (not gcloud's shared client project, which
# is often rate limited). Needs cloudbilling + billingbudgets enabled here (setup step 1).
BILLING_FLAGS=(--billing-project "$GCP_PROJECT_ID")
billing_account() {
  [[ -n ${GCP_BILLING_ACCOUNT:-} ]] && { echo "$GCP_BILLING_ACCOUNT"; return; }
  gcloud billing projects describe "$GCP_PROJECT_ID" "${BILLING_FLAGS[@]}" \
    --format='value(billingAccountName)' | sed 's#billingAccounts/##'
}

case $GE_LOCATION in
  global) GE_HOST=discoveryengine.googleapis.com ;;
  us | eu) GE_HOST=$GE_LOCATION-discoveryengine.googleapis.com ;;
  *) echo "GE_LOCATION must be global, us or eu" >&2; exit 1 ;;
esac
GE_PARENT="projects/$GCP_PROJECT_NUMBER/locations/$GE_LOCATION"

# Org policy constraints that gate custom MCP data stores
MCP_CONSTRAINT=discoveryengine.managed.disableCustomMcpServerConnector
SOURCES_CONSTRAINT=discoveryengine.managed.allowedDataSources
EGRESS_CONSTRAINT=discoveryengine.managed.allowedEgressFqdns

APIS=(
  discoveryengine.googleapis.com
  orgpolicy.googleapis.com
  cloudresourcemanager.googleapis.com
  cloudbilling.googleapis.com
  billingbudgets.googleapis.com
  serviceusage.googleapis.com
)

# --- output -----------------------------------------------------------------
bold() { printf '\033[1m%s\033[0m\n' "$*"; }
step() { printf '\n\033[1m== %s\033[0m\n' "$*"; }
ok() { printf '   ok      %s\n' "$*"; }
changed() { printf '   changed %s\n' "$*"; }
skip() { printf '   skip    %s\n' "$*"; }
warn() { printf '   WARN    %s\n' "$*" >&2; }

# Tee everything to logs/<name>-<timestamp>.log (gitignored)
start_log() {
  mkdir -p "$ROOT/logs"
  LOG_FILE="$ROOT/logs/$1-$(date +%Y%m%d-%H%M%S).log"
  exec > >(tee -a "$LOG_FILE") 2>&1
  echo "log: ${LOG_FILE#"$ROOT"/}"
}

confirm() {
  local reply
  read -r -p "$1 [y/N] " reply
  [[ $reply =~ ^[Yy]$ ]]
}

# --- Discovery Engine REST ----------------------------------------------------
# ge_api METHOD PATH_UNDER_PARENT [JSON_BODY]
# The token goes in via stdin (-H @-), so it never shows up in `ps`.
ge_api() {
  local method=$1 rel=$2 body=${3:-} version=${GE_API_VERSION:-v1alpha}
  local url="https://$GE_HOST/$version/$GE_PARENT/$rel"
  local args=(-sS -X "$method" -H @- -H "Content-Type: application/json"
    -H "X-Goog-User-Project: $GCP_PROJECT_ID")
  [[ -n $body ]] && args+=(--data "$body")
  printf 'Authorization: Bearer %s\n' "$(gcloud auth print-access-token)" | curl "${args[@]}" "$url"
}

# --- small checks -----------------------------------------------------------
api_enabled() {
  gcloud services list --enabled --project "$GCP_PROJECT_ID" \
    --filter="config.name=$1" --format='value(config.name)' 2>/dev/null | grep -q .
}

# has_role RESOURCE_KIND(projects|organizations) RESOURCE_ID ROLE
has_role() {
  gcloud "$1" get-iam-policy "$2" --format=json 2>/dev/null | jq -e --arg r "$3" --arg m "user:$GCP_USER" \
    '[.bindings[]? | select(.role == $r and .condition == null and (.members | index($m)))] | length > 0' \
    >/dev/null
}

# Project-level policy (not inherited) for a constraint, as JSON, or empty
project_policy() {
  gcloud org-policies describe "$1" --project "$GCP_PROJECT_ID" --format=json 2>/dev/null || true
}
