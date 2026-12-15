#!/usr/bin/env bash
# Undo the Google Cloud side, in reverse order:
#   1. Gemini Enterprise apps, then their data stores / MCP connectors (REST)
#   2. project-level org policy overrides   3. IAM grants from setup.sh   4. budget
#   5. optionally (--delete-project) shut down the whole project
# The Gemini Enterprise trial/subscription itself is ended in the console (see docs/gemini-setup.md).
# Usage: scripts/gcp/teardown.sh [--dry-run] [--yes] [--delete-project]
source "$(dirname "$0")/_env.sh"

DRY=false YES=false DELETE_PROJECT=false
for a in "$@"; do
  case $a in
    --dry-run) DRY=true ;;
    --yes) YES=true ;;
    --delete-project) DELETE_PROJECT=true ;;
    *) echo "unknown option: $a" >&2; exit 2 ;;
  esac
done
start_log gcp-teardown

# do_it DESCRIPTION CMD...   (prints instead of running with --dry-run)
do_it() {
  local what=$1; shift
  if $DRY; then printf '   would   %s\n' "$what"; return 0; fi
  if "$@"; then changed "$what"; else warn "failed: $what"; return 1; fi
}

# Wait for a Discovery Engine long-running operation (full resource name) to finish
wait_op() {
  local op=$1 i done
  [[ -z $op || $op == null ]] && return 0
  for i in $(seq 1 24); do
    done=$(printf 'Authorization: Bearer %s\n' "$(gcloud auth print-access-token)" \
      | curl -sS -H @- -H "X-Goog-User-Project: $GCP_PROJECT_ID" "https://$GE_HOST/v1alpha/$op" | jq -r '.done // false')
    [[ $done == true ]] && return 0
    sleep 5
  done
  warn "still running after 2 min: $op"
}

# ge_delete REL_PATH  -> DELETE, wait for the operation, fail on API error
ge_delete() {
  local resp
  resp=$(ge_api DELETE "$1")
  if jq -e '.error' <<<"$resp" >/dev/null; then
    warn "$(jq -r '.error.status + ": " + .error.message' <<<"$resp")"
    return 1
  fi
  wait_op "$(jq -r '.name // empty' <<<"$resp")"
}

bold "Project $GCP_PROJECT_ID (#$GCP_PROJECT_NUMBER), location $GE_LOCATION$($DRY && echo '  [dry run]')"
engines=$(ge_api GET collections/default_collection/engines | jq -r '(.engines // [])[].name | split("/") | last')
collections=$(ge_api GET collections | jq -r '(.collections // [])[].name | split("/") | last')
default_ds=$(ge_api GET collections/default_collection/dataStores | jq -r '(.dataStores // [])[].name | split("/") | last')

connector_colls=$(grep -vx default_collection <<<"$collections" || true)
# shellcheck disable=SC2086  # unquoted on purpose: one line per list
echo "Will remove:"
echo "  apps:                  " ${engines:-none}
echo "  data stores:           " ${default_ds:-none}
echo "  MCP connector colls:   " ${connector_colls:-none}
echo "  org policy overrides on the project, IAM grants from setup.sh, budget '$BUDGET_NAME'"
if ! $DRY && ! $YES; then confirm "Proceed?" || exit 1; fi

step "1. Gemini Enterprise apps and data stores"
# Apps first: a data store can't be deleted while an app still uses it.
for e in $engines; do
  do_it "app $e deleted" ge_delete "collections/default_collection/engines/$e" || true
done
# Each custom MCP data store has its own collection holding the data connector
# (e.g. snowflake-tools-mcp_<id>); its data store sits in default_collection as <collection>_mcp_data.
# Delete the connector's collection first, then whatever data stores are left.
for c in $connector_colls; do
  if ! do_it "MCP connector collection $c deleted" ge_delete "collections/$c"; then
    warn "delete it in the console: Gemini Enterprise > Data stores > $c > Delete"
  fi
done
if ! $DRY; then
  default_ds=$(ge_api GET collections/default_collection/dataStores | jq -r '(.dataStores // [])[].name | split("/") | last')
fi
for d in $default_ds; do
  do_it "data store $d deleted" ge_delete "collections/default_collection/dataStores/$d" || true
done

step "2. Org policy overrides (back to inherited)"
for c in "$MCP_CONSTRAINT" "$SOURCES_CONSTRAINT" "$EGRESS_CONSTRAINT"; do
  if [[ -n $(project_policy "$c") ]]; then
    do_it "$c override removed" gcloud org-policies delete "$c" --project "$GCP_PROJECT_ID" --quiet || true
  else
    skip "$c (no project override)"
  fi
done

step "3. IAM grants from setup.sh"
# Org policy admin goes last in this step: it was needed for step 2.
if has_role projects "$GCP_PROJECT_ID" roles/discoveryengine.editor; then
  do_it "roles/discoveryengine.editor removed (project)" gcloud projects remove-iam-policy-binding \
    "$GCP_PROJECT_ID" --member="user:$GCP_USER" --role=roles/discoveryengine.editor --condition=None --quiet || true
else
  skip "roles/discoveryengine.editor (not granted)"
fi
if has_role organizations "$GCP_ORG_ID" roles/orgpolicy.policyAdmin; then
  do_it "roles/orgpolicy.policyAdmin removed (organization)" gcloud organizations remove-iam-policy-binding \
    "$GCP_ORG_ID" --member="user:$GCP_USER" --role=roles/orgpolicy.policyAdmin --condition=None --quiet || true
else
  skip "roles/orgpolicy.policyAdmin (not granted)"
fi

step "4. Budget"
BA=$(billing_account)
budget=$(gcloud billing budgets list --billing-account="$BA" "${BILLING_FLAGS[@]}" \
  --filter="displayName=$BUDGET_NAME" --format='value(name)' 2>/dev/null | head -1)
if [[ -n $budget ]]; then
  do_it "budget '$BUDGET_NAME' deleted" gcloud billing budgets delete "$budget" "${BILLING_FLAGS[@]}" --quiet || true
else
  skip "budget '$BUDGET_NAME' (not found)"
fi

if $DELETE_PROJECT; then
  step "5. Shut down project"
  if $DRY; then
    printf '   would   shut down project %s (30-day recovery window)\n' "$GCP_PROJECT_ID"
  else
    read -r -p "Type the project ID to shut it down ($GCP_PROJECT_ID): " typed
    if [[ $typed == "$GCP_PROJECT_ID" ]]; then
      do_it "project $GCP_PROJECT_ID shut down (recoverable for 30 days)" \
        gcloud projects delete "$GCP_PROJECT_ID" --quiet || true
    else
      skip "project shutdown (ID did not match)"
    fi
  fi
fi

step "Done"
echo "Still manual: end the Gemini Enterprise trial in the console (see docs/gemini-setup.md, Cleanup)."
echo "Snowflake side: uv run demo teardown"
