#!/usr/bin/env bash
# Keeps a single open issue per label.
#
# Usage: report-issue.sh <label> <title> <body file>
#   Create the issue, or update existing one if body has changed.
# Usage: report-issue.sh <label> --resolved <comment>
#   Close the issue, if there is one.
#
# Requires GH_TOKEN and GH_REPO.
set -euo pipefail

label="$1"
number="$(gh issue list --state open --label "$label" --limit 1 --json number --jq '.[].number // empty')"

if [ "$2" = --resolved ]; then
  if [ -n "$number" ]; then
    gh issue close "$number" --comment "$3"
  fi
  exit
fi

title="$2"
body="$3"
if [ -z "$number" ]; then
  gh label create "$label" --force --description "Reported automatically" >/dev/null
  gh issue create --title "$title" --label "$label" --body-file "$body"
elif [ "$(gh issue view "$number" --json body --jq .body | tr -d '\r')" != "$(<"$body")" ]; then
  gh issue edit "$number" --title "$title" --body-file "$body"
  # Editing doesn't send notifications, comments do.
  gh issue comment "$number" --body "Report has changed, see updated description."
fi
