#!/bin/sh
# Run once per clone. Hooks under .git/hooks are not version-controlled, so
# this points git at the tracked .githooks directory instead.
set -eu
cd "$(dirname "$0")/.."
git config core.hooksPath .githooks
echo "commit-msg hook installed: commits must follow Conventional Commits"
