#!/usr/bin/env bash
#
# Resolves the Wayfinder context for one CI stage and exports it to the job.
#
#   usage: .wayfinder/ci-env.sh <preview|develop|prod>
#
# Reads .wayfinder/ci.env, which Wayfinder wrote when this repository was
# scaffolded, combines it with the WF_* GitHub variables set on the repository
# or organisation, and writes the result to $GITHUB_ENV so later steps can use
# it directly. Deployment target flags are written one per line to a file whose
# path lands in WF_DEPLOY_ARGS_FILE; read them with `mapfile -t args < "$FILE"`.
#
# Exports:
#   WAYFINDER_TENANT, WAYFINDER_WORKSPACE, WAYFINDER_ENVIRONMENT
#   WAYFINDER_SERVICE_ACCOUNT  the CLI authenticates with this implicitly
#   WF_INSTANCE                the stack instance for this stage
#   WF_DEPLOY_ARGS_FILE        --connection/--dns-zone flags
#   plus everything in .wayfinder/ci.env
set -euo pipefail

stage="${1:-}"
if [[ -z "${stage}" ]]; then
  echo "::error::usage: .wayfinder/ci-env.sh <preview|develop|prod>"
  exit 1
fi

# shellcheck source=ci.env disable=SC1091
source .wayfinder/ci.env

case "${stage}" in
  preview)
    if [[ -z "${PR_NUMBER:-}" ]]; then
      echo "::error::PR_NUMBER must be set for the preview stage."
      exit 1
    fi
    environment="${WF_ENV_PREVIEW}"
    account="${WF_SA_PREVIEW}"
    instance="${WF_SERVICE_NAME}-pr${PR_NUMBER}"
    ;;
  develop)
    environment="${WF_ENV_DEVELOP}"
    account="${WF_SA_DEVELOP}"
    instance="${WF_INSTANCE_DEVELOP}"
    ;;
  prod)
    environment="${WF_ENV_PROD}"
    account="${WF_SA_PROD}"
    instance="${WF_INSTANCE_PROD}"
    ;;
  *)
    echo "::error::Unknown stage '${stage}'. Expected preview, develop or prod."
    exit 1
    ;;
esac

# The workspace the repository was scaffolded into, from .wayfinder/ci.env. A
# repository written by hand has nothing there, and takes the workspace from the
# WF_WORKSPACE repository or organisation variable instead.
workspace="${WF_WORKSPACE:-${WF_WORKSPACE_VAR:-}}"
if [[ -z "${workspace}" ]]; then
  echo "::error::No Wayfinder workspace. Set the WF_WORKSPACE repository or organisation variable."
  exit 1
fi

args_file="${RUNNER_TEMP:-/tmp}/wf-deploy-args"
: >"${args_file}"

# The environment's Kubernetes connection, which the workload deploys through. A
# new stack instance has to name one. Connect it with a namespace prefix, so
# Wayfinder gives each instance a namespace of its own.
if [[ -n "${WF_KUBERNETES_CONNECTION:-}" ]]; then
  printf '%s\n' "--connection" "k8s=${WF_KUBERNETES_CONNECTION}" >>"${args_file}"
fi
# The environment's Terraform connection, which cloud resources deploy through.
# Wayfinder chooses it when the environment has only one for the stack's cloud.
if [[ -n "${WF_TERRAFORM_CONNECTION:-}" ]]; then
  printf '%s\n' "--connection" "cloud=${WF_TERRAFORM_CONNECTION}" >>"${args_file}"
fi
if [[ -n "${WF_DNS_ZONE:-}" ]]; then
  printf '%s\n' "--dns-zone" "${WF_DNS_ZONE}" >>"${args_file}"
fi

{
  # $GITHUB_ENV accepts KEY=value lines only, so the comments in ci.env are
  # filtered out rather than passed through.
  grep -E '^[A-Z][A-Z0-9_]*=' .wayfinder/ci.env
  echo "WF_INSTANCE=${instance}"
  echo "WF_DEPLOY_ARGS_FILE=${args_file}"
  echo "WAYFINDER_TENANT=${WF_TENANT}"
  echo "WAYFINDER_WORKSPACE=${workspace}"
  echo "WAYFINDER_ENVIRONMENT=${environment}"
  echo "WAYFINDER_SERVICE_ACCOUNT=${WF_TENANT}:${workspace}:${account}"
} >>"${GITHUB_ENV:?GITHUB_ENV is not set; this script is meant to run in GitHub Actions}"

echo "Stage ${stage}: instance ${instance} in ${WF_TENANT}:${workspace}:${environment}"
echo "Deploying as service account ${WF_TENANT}:${workspace}:${account}"
