#!/usr/bin/env sh
# Exit 0 when any version of the named package is listed in the public
# registry index, 1 when none is (a first publication that is still private).
set -eu

package_name=${1:?usage: package-is-public.sh <scope/name>}
registry_url=${MOONSTONE_REGISTRY_URL:-https://registry.moonstone.sh/registry/v0}
registry_url=${registry_url%/}

index=$(mktemp)
trap 'rm -f "$index"' EXIT INT TERM
curl --fail --silent --show-error --retry 3 "$registry_url/index.toml" -o "$index"
grep -Fqx "name = \"$package_name\"" "$index"
