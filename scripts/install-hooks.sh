#!/bin/sh
# Installs the repository's git hooks (scripts/hooks): the five-platform parity gate on commit and the definition-of-done
# checks on commit and push. Run once after cloning.
cd "$(dirname "$0")/.." || exit 1
git config core.hooksPath scripts/hooks
chmod +x scripts/hooks/*
echo "Hooks installed: $(ls scripts/hooks | tr '\n' ' ')"
