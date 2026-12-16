#!/usr/bin/env bash
# Google Cloud side of the demo: everything that can be scripted before the console steps.
#   1. enable APIs   2. IAM   3. org policy override for custom MCP   4. budget alert
# Safe to re-run: each step checks state first and only changes what's missing.
# Usage: src/setup_gcp.sh
source "$(dirname "$0")/gcp_env.sh"
start_log gcp-setup

bold "Project $GCP_PROJECT_ID (#$GCP_PROJECT_NUMBER), user $GCP_USER, location $GE_LOCATION"
CHANGES=0

# --- 1. APIs ----------------------------------------------------------------
step "1. Enable APIs"
missing=()
for api in "${APIS[@]}"; do
  if api_enabled "$api"; then ok "$api"; else missing+=("$api"); fi
done
if ((${#missing[@]})); then
  gcloud services enable "${missing[@]}" --project "$GCP_PROJECT_ID"
  for api in "${missing[@]}"; do changed "$api enabled"; done
  CHANGES=$((CHANGES + ${#missing[@]}))
fi

# --- 2. IAM -----------------------------------------------------------------
step "2. IAM for $GCP_USER"
# Discovery Engine Editor: required by the Gemini Enterprise docs to create the data store.
if has_role projects "$GCP_PROJECT_ID" roles/discoveryengine.editor; then
  ok "roles/discoveryengine.editor on project"
else
  gcloud projects add-iam-policy-binding "$GCP_PROJECT_ID" --member="user:$GCP_USER" \
    --role=roles/discoveryengine.editor --condition=None --quiet >/dev/null
  changed "roles/discoveryengine.editor granted on project"
  CHANGES=$((CHANGES + 1))
fi
# Org Policy Administrator: needed to override the constraint in step 3.
# Google only allows this role at the organization level, not on a project.
if has_role organizations "$GCP_ORG_ID" roles/orgpolicy.policyAdmin; then
  ok "roles/orgpolicy.policyAdmin on organization"
else
  gcloud organizations add-iam-policy-binding "$GCP_ORG_ID" --member="user:$GCP_USER" \
    --role=roles/orgpolicy.policyAdmin --condition=None --quiet >/dev/null
  changed "roles/orgpolicy.policyAdmin granted on organization (the lowest level Google allows)"
  CHANGES=$((CHANGES + 1))
  echo "   waiting 60 s for the IAM change to propagate ..."
  sleep 60
fi

# --- 3. Org policy ----------------------------------------------------------
step "3. Org policy: allow custom MCP data stores in this project"

# set_policy CONSTRAINT YAML_RULES  (retries on CONCURRENT_POLICY_CHANGES / IAM propagation)
set_policy() {
  local constraint=$1 rules=$2 tmp attempt
  tmp=$(mktemp)
  printf 'name: projects/%s/policies/%s\nspec:\n  rules:\n%s\n' \
    "$GCP_PROJECT_ID" "$constraint" "$rules" >"$tmp"
  for attempt in 1 2 3 4 5; do
    if gcloud org-policies set-policy "$tmp" --quiet >/dev/null 2>"$tmp.err"; then
      rm -f "$tmp" "$tmp.err"
      return 0
    fi
    warn "set-policy $constraint failed (attempt $attempt): $(tail -1 "$tmp.err")"
    sleep $((attempt * 15))
  done
  rm -f "$tmp" "$tmp.err"
  return 1
}

# (a) Required: the managed constraint is ON by default and denies custom_mcp connectors.
current=$(project_policy "$MCP_CONSTRAINT" | jq -c '.spec.rules // empty')
if [[ $current == '[{"enforce":false}]' ]]; then
  ok "$MCP_CONSTRAINT: enforce=false (project override)"
else
  set_policy "$MCP_CONSTRAINT" "  - enforce: false"
  changed "$MCP_CONSTRAINT: project override set to enforce=false"
  CHANGES=$((CHANGES + 1))
fi

# (b) Optional: restrict connectors in this project to custom_mcp and the Snowflake host only.
# These two constraints only apply to VPC-SC projects or projects in enforcedProjects, so they
# are a no-op unless GE_STRICT_EGRESS=true adds this project to enforcedProjects.
if [[ $GE_STRICT_EGRESS == true ]]; then
  : "${SNOWFLAKE_HOST:?Set SNOWFLAKE_HOST in .env}"
  enforced="[\"projects/$GCP_PROJECT_NUMBER/\", \"projects/$GCP_PROJECT_ID/\"]"
  set_policy "$SOURCES_CONSTRAINT" "  - enforce: true
    parameters:
      allowedDataSources: [\"custom_mcp\"]
      enforcedProjects: $enforced"
  changed "$SOURCES_CONSTRAINT: only custom_mcp"
  set_policy "$EGRESS_CONSTRAINT" "  - enforce: true
    parameters:
      allowedEgressFqdns: [\"$SNOWFLAKE_HOST\"]
      enforcedProjects: $enforced"
  changed "$EGRESS_CONSTRAINT: only the Snowflake host"
  CHANGES=$((CHANGES + 2))
else
  skip "$SOURCES_CONSTRAINT / $EGRESS_CONSTRAINT (not needed; set GE_STRICT_EGRESS=true to lock egress to Snowflake)"
fi

# --- 4. Budget --------------------------------------------------------------
step "4. Budget alert ($BUDGET_USD USD/month, project only)"
BA=$(billing_account)
if [[ -z $BA ]]; then
  warn "no billing account linked to the project; skipping"
elif gcloud billing budgets list --billing-account="$BA" "${BILLING_FLAGS[@]}" \
  --filter="displayName=$BUDGET_NAME" --format='value(name)' 2>/dev/null | grep -q .; then
  ok "budget '$BUDGET_NAME' exists"
else
  gcloud billing budgets create --billing-account="$BA" "${BILLING_FLAGS[@]}" \
    --display-name="$BUDGET_NAME" --budget-amount="${BUDGET_USD}USD" \
    --filter-projects="projects/$GCP_PROJECT_NUMBER" \
    --threshold-rule=percent=0.5 --threshold-rule=percent=0.9 --threshold-rule=percent=1.0 \
    --quiet >/dev/null
  changed "budget '$BUDGET_NAME' created (alerts at 50/90/100%)"
  CHANGES=$((CHANGES + 1))
fi

step "Done: $CHANGES change(s)"
cat <<EOF
Next (console, see README.md, Steps 5-8):
  1. Gemini Enterprise: start the trial, assign yourself a license, and create an app in '$GE_LOCATION'
  2. Add a Custom MCP server data store; get the form values with: uv run demo oauth-info --show-secret
  3. Check it from here with: src/status_gcp.sh
EOF
