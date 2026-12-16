#!/usr/bin/env bash
# Read-only report of the Google Cloud side: APIs, IAM, org policy, budget, and the
# Gemini Enterprise licenses, apps and data stores (with their state).
# Usage: src/status_gcp.sh [--raw]   (--raw also dumps connector JSON, params reduced to keys)
source "$(dirname "$0")/gcp_env.sh"
start_log gcp-status
RAW=false; [[ ${1:-} == --raw ]] && RAW=true

bold "Project $GCP_PROJECT_ID (#$GCP_PROJECT_NUMBER), user $GCP_USER, location $GE_LOCATION"

step "APIs"
for api in "${APIS[@]}"; do
  if api_enabled "$api"; then ok "$api"; else warn "$api NOT enabled"; fi
done

step "IAM"
has_role projects "$GCP_PROJECT_ID" roles/discoveryengine.editor \
  && ok "roles/discoveryengine.editor (project)" || warn "roles/discoveryengine.editor missing"
has_role organizations "$GCP_ORG_ID" roles/orgpolicy.policyAdmin \
  && ok "roles/orgpolicy.policyAdmin (organization)" || warn "roles/orgpolicy.policyAdmin missing"

step "Org policy (effective on this project)"
for c in "$MCP_CONSTRAINT" "$SOURCES_CONSTRAINT" "$EGRESS_CONSTRAINT"; do
  eff=$(gcloud org-policies describe "$c" --project "$GCP_PROJECT_ID" --effective --format=json 2>/dev/null \
    | jq -c '[.spec.rules[]? | {enforce} + (if .parameters then {parameters} else {} end)]')
  own=$(project_policy "$c" | jq -r 'if .spec then "project override" else "inherited" end' 2>/dev/null)
  printf '   %-58s %s (%s)\n' "$c" "${eff:-?}" "${own:-inherited}"
done
echo "   (custom MCP needs disableCustomMcpServerConnector = enforce:false)"

step "Budget"
BA=$(billing_account)
gcloud billing budgets list --billing-account="$BA" "${BILLING_FLAGS[@]}" --format=json 2>/dev/null \
  | jq -r --arg n "$BUDGET_NAME" '.[] | select(.displayName == $n)
      | "   ok      \(.displayName): \(.amount.specifiedAmount.units) \(.amount.specifiedAmount.currencyCode)/month, thresholds \([.thresholdRules[].thresholdPercent * 100 | floor | tostring + "%"] | join("/"))"' \
  | grep . || warn "budget '$BUDGET_NAME' not found"

# Print .error.message if the response is an error, else run the jq filter
show() {
  local json=$1 filter=$2
  if jq -e '.error' <<<"$json" >/dev/null 2>&1; then
    warn "$(jq -r '.error.status + ": " + .error.message' <<<"$json")"
  else
    jq -r "$filter" <<<"$json"
  fi
}

step "Gemini Enterprise: licenses"
show "$(ge_api GET licenseConfigs)" \
  '(.licenseConfigs // [])[] | "   \(.name | split("/") | last): \(.subscriptionTier // "?") \(.state // "") seats=\(.licenseCount // "?") \(.startDate // {} | [.year, .month, .day] | map(tostring) | join("-"))..\(.endDate // {} | [.year, .month, .day] | map(tostring) | join("-"))"' \
  | grep . || echo "   none yet (start the trial in the console)"
show "$(ge_api GET userStores/default_user_store/userLicenses)" \
  '(.userLicenses // [])[] | "   \(.userPrincipal): \(.licenseAssignmentState // "?")"' \
  | grep . || echo "   no user licenses assigned yet"

step "Gemini Enterprise: apps"
show "$(ge_api GET collections/default_collection/engines)" \
  '(.engines // [])[] | "   \(.name | split("/") | last)  \"\(.displayName)\"  \(.solutionType) \(.appType // "")  data stores: \(.dataStoreIds // [] | join(", "))"' \
  | grep . || echo "   none yet (create an app in the console)"

step "Gemini Enterprise: data stores and connectors"
collections=$(ge_api GET collections | jq -r '(.collections // [])[].name | split("/") | last')
found=false
for c in $collections; do
  ds=$(ge_api GET "collections/$c/dataStores")
  show "$ds" '(.dataStores // [])[] | "   \(.name | split("/") | last)  \"\(.displayName)\"  collection=\"'"$c"'\""' | grep . && found=true
  [[ $c == default_collection ]] && continue
  # One collection per MCP connector. Enabled actions come from bapConfig: actionState isn't
  # always filled in, even when the actions are enabled.
  conn=$(ge_api GET "collections/$c/dataConnector")
  show "$conn" '"   connector \("'"$c"'"): source=\(.dataSource // "?") state=\(.state // "?")" +
    (if (.errors // []) | length > 0 then "  errors: \([.errors[].message] | join("; "))" else "" end) +
    "\n     enabled actions (\(.bapConfig.enabledActions // [] | length)): " +
    (.bapConfig.enabledActions // [] | if length > 0 then join(", ") else "none (Actions > Reload custom actions > Enable actions)" end)' \
    && found=true
  if $RAW; then
    jq '(.params // {}) |= keys | (.actionConfig.actionParams // {}) |= keys' <<<"$conn"
  fi
done
$found || echo "   none yet (add a Custom MCP server data store in the console)"
