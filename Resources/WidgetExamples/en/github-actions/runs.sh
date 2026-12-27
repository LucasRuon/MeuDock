#!/bin/sh
# Latest Actions runs of a repository, as JSON. Uses the gh that is already signed in (gh auth login).
# Fill in owner/name:
REPO=""

[ -n "$REPO" ] || { echo '{"error":"Set REPO in runs.sh."}'; exit 0; }
command -v gh >/dev/null || { echo '{"error":"Install the GitHub CLI (brew install gh)."}'; exit 0; }
runs=$(gh run list -R "$REPO" -L 12 --json workflowName,displayTitle,status,conclusion,url,headBranch) ||
  { echo '{"error":"gh could not read the runs. Check gh auth status."}'; exit 0; }
printf '{"repo":"%s","runs":%s}\n' "$REPO" "$runs"
