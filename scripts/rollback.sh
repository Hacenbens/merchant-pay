#!/usr/bin/env bash
# Return api and web to the revisions they ran before the last scripts/deploy.sh, when that
# release fails (rollout, or the pipeline's smoke test). A deployment the release did not
# change is left alone: `rollout undo` without a revision would move it to an OLDER build.
# Migrations are NOT reverted: they must stay backward compatible (add first, remove one
# release later), so the previous code still works against the new schema.
#   scripts/rollback.sh <overlay: eks|local>
set -uo pipefail
NS=merchantpay
FILE="$(cd "$(dirname "$0")/.." && pwd)/deploy/k8s/.render/$1/previous-revisions"
[ -f "$FILE" ] || { echo "no recorded revisions in $FILE: nothing to roll back to" >&2; exit 1; }
status=0
while read -r d rev; do
  now=$(kubectl -n "$NS" get "deploy/$d" -o jsonpath='{.metadata.annotations.deployment\.kubernetes\.io/revision}')
  if [ "$now" = "$rev" ]; then
    echo "$d unchanged by this release (revision $rev): kept"
    continue
  fi
  echo "$d: revision $now -> back to $rev"
  kubectl -n "$NS" rollout undo "deploy/$d" --to-revision="$rev" &&
    kubectl -n "$NS" rollout status "deploy/$d" --timeout=300s || status=1
done < "$FILE"
exit $status
