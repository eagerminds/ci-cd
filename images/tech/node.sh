#!/usr/bin/env bash
# Node runner: enables Corepack (yarn/pnpm pinned by "packageManager" in
# package.json). Optional headless Chromium for Angular/Karma tests.
set -Eeuo pipefail
if ! corepack enable; then
  npm install -g corepack
  corepack enable
fi
if [[ "${INSTALL_BROWSERS:-false}" == true ]]; then
  # The toolkit exports CHROME_BIN=/usr/bin/chromium when present.
  for attempt in 1 2 3 4 5; do  # a mirror may be syncing
    apt-get update -qq && break
    (( attempt < 5 )) || exit 1
    sleep 30
  done
  apt-get install -y -qq --no-install-recommends chromium fonts-liberation >/dev/null
  rm -rf /var/lib/apt/lists/*
fi
node --version
npm --version
