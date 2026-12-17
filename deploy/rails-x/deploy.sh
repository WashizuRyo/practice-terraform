#!/usr/bin/env bash
set -euo pipefail

image=${1:-}
if [[ $# != 1 || ! $image =~ ^[0-9]{12}\.dkr\.ecr\.ap-northeast-1\.amazonaws\.com/practice-terraform-rails@sha256:[0-9a-f]{64}$ ]]; then
  echo "Usage: sudo $0 <Rails ECR repository URL>@sha256:<digest>" >&2
  exit 1
fi

cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
umask 077
exec 9>.deploy.lock
flock 9

if [[ ! -s rails.env ]]; then
  secret_key_base=$(openssl rand -hex 64)
  printf 'RAILS_ENV=production\nSECRET_KEY_BASE=%s\n' "$secret_key_base" > rails.env.tmp
  mv rails.env.tmp rails.env
fi

export DOCKER_CONFIG
DOCKER_CONFIG=$(mktemp -d)
trap 'find "$DOCKER_CONFIG" -depth -delete' EXIT
registry=${image%%/*}
login() {
  aws ecr get-login-password --region ap-northeast-1 |
    docker login --username AWS --password-stdin "$registry"
}

# A new instance profile can take a short time to become available.
for delay in 5 10 20; do
  if login; then
    break
  fi
  sleep "$delay"
done
if [[ ! -s $DOCKER_CONFIG/config.json ]]; then
  login
fi

export RAILS_IMAGE=$image
docker compose pull
docker compose up -d --pull never --wait --wait-timeout 120
