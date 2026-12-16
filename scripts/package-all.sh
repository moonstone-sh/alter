#!/usr/bin/env sh
set -eu

scripts/sync-local-packages.sh

# Each package exports with its own Ballad tool (in CI, the Ballad checkout
# added as a path tool). The tool's launcher puts Ballad's own dependencies
# on its module path; running Ballad's main.lua through a bare `lua` does not.
for package_dir in host json-backend toml-backend jsonc-backend mcoptions-backend; do
  moon -C "$package_dir" exec ballad -- play partiture.lua
done
