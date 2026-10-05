#!/usr/bin/env bash
set -euo pipefail

CANON_REPO="${1:?usage: history-clean-dryrun.sh <canon-repo-path>}"
TMPDIR_BASE="${TMPDIR:-/tmp}"
CLONE_DIR="$TMPDIR_BASE/canon-clone-$(date +%s)"
REPLACE_FILE="${REPLACE_FILE:-$TMPDIR_BASE/replace_patterns.txt}"
PATTERNS_FILE="${PATTERNS_FILE:-$TMPDIR_BASE/privacy_patterns.txt}"
MAILMAP_FILE="${MAILMAP_FILE:-$TMPDIR_BASE/mailmap.txt}"
MSG_CALLBACK_FILE="${MSG_CALLBACK_FILE:-$TMPDIR_BASE/message_callback.py}"

echo "=== history-clean-dryrun ==="
echo "canon: $CANON_REPO"
echo "clone: $CLONE_DIR"
echo "replace_file: $REPLACE_FILE"
echo "patterns_file: $PATTERNS_FILE"
echo "mailmap_file: $MAILMAP_FILE"
echo "msg_callback_file: $MSG_CALLBACK_FILE"

git clone --mirror "$CANON_REPO" "$CLONE_DIR"

cd "$CLONE_DIR"

echo "=== BASELINE ==="
while IFS='|' read -r name pattern; do
    count=$(git log -p --all 2>/dev/null | grep -cE "$pattern")
    echo "$name: $count"
done < "$PATTERNS_FILE"

if [ ! -f "$REPLACE_FILE" ]; then
    echo "ERROR: REPLACE_FILE not found: $REPLACE_FILE"
    exit 1
fi
if [ ! -f "$MAILMAP_FILE" ]; then
    echo "ERROR: MAILMAP_FILE not found: $MAILMAP_FILE"
    exit 1
fi
if [ ! -f "$MSG_CALLBACK_FILE" ]; then
    echo "ERROR: MSG_CALLBACK_FILE not found: $MSG_CALLBACK_FILE"
    exit 1
fi

MSG_CALLBACK=$(cat "$MSG_CALLBACK_FILE")

git filter-repo \
    --replace-text "$REPLACE_FILE" \
    --message-callback "$MSG_CALLBACK" \
    --mailmap "$MAILMAP_FILE" \
    --force

echo "=== AFTER ==="
while IFS='|' read -r name pattern; do
    count=$(git log -p --all 2>/dev/null | grep -cE "$pattern")
    echo "$name: $count"
done < "$PATTERNS_FILE"

echo "=== SCOPE NOTES ==="
echo "replace-text: exact string matches in commit messages and diffs"
echo "message-callback: regex patterns in commit messages (loaded from MSG_CALLBACK_FILE)"
echo "mailmap: author/committer name/email fields"
echo "NOT handled:"
echo "  - file path renames: need --path-rename or --filename-callback"

echo "=== DONE ==="
