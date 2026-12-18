#!/usr/bin/env bash
set -euo pipefail

bootstrap_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

terraform -chdir="$bootstrap_dir" init
terraform -chdir="$bootstrap_dir" apply
