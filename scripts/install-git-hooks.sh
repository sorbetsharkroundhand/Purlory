#!/bin/sh
# Enable versioned git hooks from .githooks/ for this repository.
set -eu
cd "$(dirname "$0")/.."
chmod +x .githooks/pre-commit scripts/lint.sh scripts/check-unused-code.py
git config --local core.hooksPath .githooks
echo "Installed git hooks path: .githooks"
