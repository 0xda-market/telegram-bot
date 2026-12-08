#!/usr/bin/env bash
# © 2026 aiaiaiai · aiaiaiai.org
# SPDX-License-Identifier: MIT
#
# Asks aiaiaiai-org/infra to run a job that a workload contract declares for this repository, and
# prints the job's answer. No credential for infra is used: the request is a deployment in this
# repository (environment jobs/run, payload {workload, job, arguments, input}); infra's Relay jobs
# finds it, runs the contract's fixed command in the workload's container with the input on stdin,
# and the answer is read back from infra's public API (see infra docs/producer-jobs.md).
#
# Usage: request-job.sh WORKLOAD JOB ARGUMENTS_JSON [INPUT_PATH]
#        (needs GH_TOKEN with deployments: write, GITHUB_REPOSITORY)
set -Eeuo pipefail

workload="${1:?workload}"
job="${2:?job}"
arguments="${3:?arguments JSON object}"
input_path="${4:-}"
[[ "$workload" =~ ^[a-z0-9][a-z0-9-]*$ && "$job" =~ ^[a-z0-9][a-z0-9-]*$ ]] || { echo "bad workload or job name" >&2; exit 2; }
jq -e 'type == "object"' <<<"$arguments" > /dev/null || { echo "arguments must be a JSON object" >&2; exit 2; }
repo="${GITHUB_REPOSITORY:?}"
infra="${INFRA_REPOSITORY:-aiaiaiai-org/infra}"
# Infra's relay runs on a best-effort schedule, often hours apart, and honours a request for 12 hours.
# Waiting longer than this leaves the request filed rather than failing it.
wait_seconds="${WAIT_SECONDS:-1200}"
poll_seconds="${POLL_SECONDS:-30}"
slug="$(printf '%s' "$repo" | tr '/' '-' | tr '[:upper:]' '[:lower:]')"

default_branch="$(gh api "repos/$repo" --jq .default_branch)"
if [[ -n "$input_path" ]]; then input_arg=(--rawfile input "$input_path"); else input_arg=(--argjson input null); fi
request="$(jq -n --arg ref "$default_branch" --arg workload "$workload" --arg job "$job" \
  --argjson arguments "$arguments" "${input_arg[@]}" \
  '{ref: $ref, environment: "jobs/run", auto_merge: false, required_contexts: [],
    transient_environment: true, production_environment: false,
    description: "Job \($workload)/\($job)",
    payload: ({workload: $workload, job: $job}
              + (if $arguments == {} then {} else {arguments: $arguments} end)
              + (if $input == null then {} else {input: $input} end))}' \
  | gh api -X POST "repos/$repo/deployments" --input - --jq .id)"
[[ "$request" =~ ^[0-9]+$ ]]
echo "Requested $workload/$job: deployment $request in $repo. Infra runs it on its next relay run (within 12 hours)."

# Infra records the request as a deployment of its own before running it, carrying our request id.
record() {
  gh api "repos/$infra/deployments?environment=jobs%2F$slug&per_page=50" \
    --jq "[.[] | select(.payload.request == $request) | .id][0] // empty"
}

started="$(date +%s)"
while :; do
  id="$(record)"
  if [[ -n "$id" ]]; then
    read -r state log_url <<<"$(gh api "repos/$infra/deployments/$id/statuses?per_page=1" --jq '.[0] | "\(.state) \(.log_url)"')"
    case "$state" in success|failure|error) break ;; esac
  fi
  if (( $(date +%s) - started > wait_seconds )); then
    msg="No answer from infra within ${wait_seconds}s. Request $request is filed and stays valid for 12 hours; dispatching infra's Relay jobs runs it at once. Its answer will be a $infra deployment in environment jobs/$slug."
    echo "::warning title=Job request pending::$msg"
    printf '## Job %s/%s (request %s): pending\n%s\n' "$workload" "$job" "$request" "$msg" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
    exit 0
  fi
  sleep "$poll_seconds"
done

run_id="${log_url##*/runs/}"; run_id="${run_id%%[^0-9]*}"
{
  echo "## Job $workload/$job (request $request): $state"
  echo "$log_url"
  if [[ "$run_id" =~ ^[0-9]+$ ]]; then
    # The answer is a notice annotation of the run job, titled with our request id and the exit code.
    for check in $(gh api "repos/$infra/actions/runs/$run_id/jobs?per_page=100" --jq '.jobs[] | select(.name | test("Run ")) | .id'); do
      gh api "repos/$infra/check-runs/$check/annotations?per_page=100" \
        --jq ".[] | select(.title | startswith(\"job request=$request \")) | \"\(.title)\n~~~text\n\(.message)\n~~~\""
    done
  fi
} | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
[[ "$state" == success ]]
