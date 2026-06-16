#!/usr/bin/env bash
set -euo pipefail

die() { echo "Error: $*" >&2; exit 1; }

usage() {
  echo "Usage: $0 <RUN_ID>" >&2
  echo "       or: RUN_ID=<run_id> $0" >&2
  exit 1
}

# ---------------------------------------------------------------------------
# 1. Resolve RUN_ID
# ---------------------------------------------------------------------------
if [[ "${1:-}" != "" ]]; then
  RUN_ID="$1"
elif [[ "${RUN_ID:-}" != "" ]]; then
  : # already set via env
else
  usage
fi

# Validate RUN_ID — it's interpolated into shell paths, git refs, and the
# commit message; reject anything outside a conservative alnum/dot/dash/under
# set so traversal sequences (../) and shell metachars can't slip through.
if [[ ! "$RUN_ID" =~ ^[a-zA-Z0-9._-]+$ ]]; then
  die "RUN_ID contains invalid characters (allowed: A-Z a-z 0-9 . _ -): got '$RUN_ID'"
fi

# Refuse to archive screenshots from non-local sources. The qa-screenshots
# branch is for local dev runs only; pushing customer/staging UI to git
# history is a permanent leak. Override only if you're certain no PII is
# captured.
case "${BIRD_PUBLIC_URL:-}" in
  http://localhost:*|http://127.0.0.1:*|"")
    ;;
  *)
    if [[ "${ALLOW_NON_LOCAL_ARCHIVE:-0}" != "1" ]]; then
      die "Refusing to archive screenshots captured against non-localhost BIRD_PUBLIC_URL=$BIRD_PUBLIC_URL. Set ALLOW_NON_LOCAL_ARCHIVE=1 to override (you are responsible for verifying no PII)."
    fi
    ;;
esac

# ---------------------------------------------------------------------------
# 2. Resolve repo root
# ---------------------------------------------------------------------------
REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" \
  || die "Not inside a git checkout."

# ---------------------------------------------------------------------------
# 3. Source dir check
# ---------------------------------------------------------------------------
SRC="$REPO_ROOT/ship/bird/tmp/qa-screenshots/$RUN_ID"
if [[ ! -d "$SRC" ]]; then
  die "Source directory not found: $SRC"
fi
# Treat an empty directory as missing
if [[ -z "$(ls -A "$SRC")" ]]; then
  die "Source directory is empty: $SRC"
fi

# ---------------------------------------------------------------------------
# 4. Flow name discovery
# ---------------------------------------------------------------------------
mapfile -t FLOWS < <(find "$SRC" -mindepth 1 -maxdepth 1 -type d -exec basename {} \;)

# ---------------------------------------------------------------------------
# 5. Fetch + branch existence check (ordering is load-bearing)
# ---------------------------------------------------------------------------
git fetch origin qa-screenshots 2>/dev/null || true
if git rev-parse --verify --quiet refs/remotes/origin/qa-screenshots >/dev/null; then
  REMOTE_HAS_BRANCH=1
  # Ensure local tracking ref exists
  git rev-parse --verify --quiet refs/heads/qa-screenshots >/dev/null \
    || git branch --track qa-screenshots origin/qa-screenshots
else
  REMOTE_HAS_BRANCH=0
fi

# ---------------------------------------------------------------------------
# 6. Tmp worktree + trap
# ---------------------------------------------------------------------------
TMPWT="$(mktemp -d -t qa-archive-XXXXXX)"
trap 'git worktree remove --force "$TMPWT" 2>/dev/null; rm -rf "$TMPWT"' EXIT

# ---------------------------------------------------------------------------
# 7 / 8. Bootstrap or tracking path
# ---------------------------------------------------------------------------
if [[ "$REMOTE_HAS_BRANCH" -eq 0 ]]; then
  # Bootstrap path
  git worktree add --detach "$TMPWT"
  (
    cd "$TMPWT"
    git checkout --orphan qa-screenshots
    git rm -rf . 2>/dev/null || true
  )
else
  # Tracking path
  git worktree add "$TMPWT" qa-screenshots
fi

# ---------------------------------------------------------------------------
# 9. Copy screenshots
# ---------------------------------------------------------------------------
mkdir -p "$TMPWT/$RUN_ID"
cp -R "$SRC"/. "$TMPWT/$RUN_ID"/

# ---------------------------------------------------------------------------
# 10. Commit + push
# ---------------------------------------------------------------------------
SOURCE_BRANCH="$(git -C "$REPO_ROOT" rev-parse --abbrev-ref HEAD)"
SOURCE_SHA="$(git -C "$REPO_ROOT" rev-parse --short HEAD)"

(
  cd "$TMPWT"
  git add -- "$RUN_ID"
  git commit -m "qa: $RUN_ID from $SOURCE_BRANCH@$SOURCE_SHA"

  if [[ "$REMOTE_HAS_BRANCH" -eq 0 ]]; then
    # Bootstrap push
    git push -u origin qa-screenshots \
      || { echo "bootstrap race detected — branch was created by another archive run while this one was bootstrapping; re-run this script and the steady-state path will take over." >&2; exit 1; }
  else
    # Tracking push — one retry on non-fast-forward
    if ! git push origin qa-screenshots; then
      git fetch origin qa-screenshots
      git rebase origin/qa-screenshots
      git push origin qa-screenshots
    fi
  fi
)

# ---------------------------------------------------------------------------
# 11. Echo URL pattern
# ---------------------------------------------------------------------------
ORIGIN_URL="$(git config --get remote.origin.url)"
# Handle both git@github.com:org/repo.git and https://github.com/org/repo.git
if [[ "$ORIGIN_URL" =~ ^git@github\.com:(.+/[^.]+)(\.git)?$ ]]; then
  REPO_PATH="${BASH_REMATCH[1]}"
elif [[ "$ORIGIN_URL" =~ ^https://github\.com/(.+/[^.]+)(\.git)?$ ]]; then
  REPO_PATH="${BASH_REMATCH[1]}"
else
  REPO_PATH="$ORIGIN_URL"
fi

if [[ "${#FLOWS[@]}" -eq 0 ]]; then
  echo "https://github.com/$REPO_PATH/tree/qa-screenshots/$RUN_ID"
else
  for flow in "${FLOWS[@]}"; do
    echo "https://github.com/$REPO_PATH/tree/qa-screenshots/$RUN_ID/$flow"
  done
fi

# ---------------------------------------------------------------------------
# 12. Exit 0 on success
# ---------------------------------------------------------------------------
exit 0
