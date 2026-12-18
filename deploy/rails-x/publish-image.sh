#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 ]]; then
  echo "Usage: $0 <rails-x Git revision> [ECR image tag]" >&2
  exit 1
fi

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo_dir=$(cd -- "$script_dir/../.." && pwd)
rails_dir="$repo_dir/../rails-x"
region=ap-northeast-1
repository_name=practice-terraform-rails

commit=$(git -C "$rails_dir" rev-parse --verify --end-of-options "$1^{commit}")
tag=${2:-$(git -C "$rails_dir" rev-parse --short=7 "$commit")}
if [[ ! $tag =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$ ]]; then
  echo "Invalid ECR image tag: $tag" >&2
  exit 1
fi

if ! repository_url=$(aws ecr describe-repositories --region "$region" \
  --repository-names "$repository_name" --query 'repositories[0].repositoryUri' --output text 2>&1); then
  printf '%s\n' "$repository_url" >&2
  if [[ $repository_url == *'(RepositoryNotFoundException)'* ]]; then
    echo "Check your AWS account, then run ./terraform/bootstrap/create_ecr.sh from the repository root." >&2
  fi
  exit 1
fi

if [[ ! $repository_url =~ ^[0-9]{12}\.dkr\.ecr\.$region\.amazonaws\.com/$repository_name$ ]]; then
  echo "ECR did not return a repository URL for $repository_name in $region." >&2
  exit 1
fi

registry=${repository_url%%/*}
registry_id=${registry%%.*}
describe_digest() {
  aws ecr describe-images --region "$region" --registry-id "$registry_id" \
    --repository-name "$repository_name" --image-ids "imageTag=$tag" \
    --query 'imageDetails[0].imageDigest' --output text
}

if digest=$(describe_digest 2>&1); then
  printf 'Using the existing ECR image %s:%s.\n' "$repository_url" "$tag" >&2
elif [[ $digest == *'(ImageNotFoundException)'* ]]; then
  build_context=$(mktemp -d)
  trap 'find "$build_context" -depth -delete' EXIT
  git -C "$rails_dir" archive "$commit" | tar -x -C "$build_context"
  cp "$script_dir/.dockerignore" "$build_context/.dockerignore"
  install -m 0755 "$script_dir/docker-entrypoint" "$build_context/bin/docker-entrypoint"

  aws ecr get-login-password --region "$region" |
    docker login --username AWS --password-stdin "$registry" >&2
  docker buildx build --platform linux/arm64 --push \
    --file "$script_dir/Dockerfile" --tag "$repository_url:$tag" "$build_context" >&2
  digest=$(describe_digest)
else
  printf '%s\n' "$digest" >&2
  exit 1
fi

if [[ ! $digest =~ ^sha256:[0-9a-f]{64}$ ]]; then
  echo "ECR did not return an image digest for $repository_url:$tag." >&2
  exit 1
fi
printf '%s\n' "$digest"
