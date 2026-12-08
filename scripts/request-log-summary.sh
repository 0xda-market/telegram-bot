#!/usr/bin/env bash
# © 2026 aiaiaiai · aiaiaiai.org
# SPDX-License-Identifier: MIT
#
# Asks aiaiaiai-org/infra for a read-only, counts-only log summary of this repository's workloads and
# prints the answer. No credential for infra is used: the request is a deployment in this repository
# (environment diagnostics/logs, payload {"hours": N}); infra's Relay diagnostics finds it, and the
# answer is read back from infra's public API (see infra docs/producer-diagnostics.md).
#
# Usage: request-log-summary.sh HOURS     (needs GH_TOKEN with deployments: write, GITHUB_REPOSITORY)
set -Eeuo pipefail

hours="${1:?hours}"
[[ "$hours" =~ ^[0-9]{1,3}$ ]] && (( hours >= 1 && hours <= 168 )) || { echo "hours must be 1-168" >&2; exit 2; }
repo="${GITHUB_REPOSITORY:?}"
infra="${INFRA_REPOSITORY:-aiaiaiai-org/infra}"
wait_seconds="${WAIT_SECONDS:-1500}"
poll_seconds="${POLL_SECONDS:-30}"
settle_seconds="${SETTLE_SECONDS:-60}"
slug="$(printf '%s' "$repo" | tr '/' '-' | tr '[:upper:]' '[:lower:]')"

default_branch="$(gh api "repos/$repo" --jq .default_branch)"
request="$(jq -n --arg ref "$default_branch" --argjson hours "$hours" \
  '{ref: $ref, environment: "diagnostics/logs", auto_merge: false, required_contexts: [],
    transient_environment: true, production_environment: false,
    description: "Log summary request (hours=\($hours))", payload: {hours: $hours}}' \
  | gh api -X POST "repos/$repo/deployments" --input - --jq .id)"
[[ "$request" =~ ^[0-9]+$ ]]
echo "Requested a ${hours}h log summary: deployment $request in $repo. Infra answers within about 15 minutes."

# Infra records its answer as deployments of its own, one per server, carrying our request id.
answers() {
  gh api "repos/$infra/deployments?environment=diagnostics%2F$slug&per_page=50" \
    --jq "[.[] | select(.payload.request == $request) | {id, target: .payload.target}]"
}
state_of() {
  gh api "repos/$infra/deployments/$1/statuses?per_page=1" --jq '.[0] | "\(.state) \(.log_url)"'
}

started="$(date +%s)"
first_seen=""
while :; do
  records="$(answers)"
  count="$(jq length <<<"$records")"
  now="$(date +%s)"
  if (( count > 0 )); then
    [[ -n "$first_seen" ]] || first_seen="$now"
    pending=0
    while read -r id; do
      case "$(state_of "$id")" in success*|failure*|error*) ;; *) pending=1 ;; esac
    done < <(jq -r '.[].id' <<<"$records")
    # Several servers are answered in the same relay run; give the others a moment to appear.
    if (( pending == 0 && now - first_seen >= settle_seconds )); then break; fi
  fi
  if (( now - started > wait_seconds )); then
    echo "No complete answer from infra within ${wait_seconds}s. Request $request stays valid for an hour." >&2
    exit 1
  fi
  sleep "$poll_seconds"
done

status=0
{
  echo "## Log summary (request $request, last ${hours}h)"
  while read -r id target; do
    read -r state log_url <<<"$(state_of "$id")"
    echo
    echo "### $target: $state"
    if [[ "$state" != success ]]; then echo "Infra reports $state: $log_url"; status=1; continue; fi
    run_id="${log_url##*/runs/}"; run_id="${run_id%%[^0-9]*}"
    [[ "$run_id" =~ ^[0-9]+$ ]] || { echo "no run in $log_url"; status=1; continue; }
    echo '~~~text'
    # The summary is published as notice annotations of the run's collect jobs; ours carry the request id.
    for job in $(gh api "repos/$infra/actions/runs/$run_id/jobs?per_page=100" --jq '.jobs[] | select(.name | test("Summarize logs")) | .id'); do
      gh api "repos/$infra/check-runs/$job/annotations?per_page=100" \
        --jq ".[] | select(.title | startswith(\"diagnostics request=$request \")) | .message"
    done
    echo '~~~'
  done < <(jq -r '.[] | "\(.id) \(.target)"' <<<"$records")
} | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
exit "$status"
