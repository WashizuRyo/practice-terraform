#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 ]]; then
  echo "Usage: $0 <rails-x Git revision> [ECR image tag]" >&2
  exit 1
fi

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo_dir=$(cd -- "$script_dir/../.." && pwd)
rails_dir="$repo_dir/../rails-x"
terraform_dir="$repo_dir/terraform"
region=ap-northeast-1

commit=$(git -C "$rails_dir" rev-parse --verify --end-of-options "$1^{commit}")
tag=${2:-$(git -C "$rails_dir" rev-parse --short=7 "$commit")}
if [[ ! $tag =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$ ]]; then
  echo "Invalid ECR image tag: $tag" >&2
  exit 1
fi

if ! repository_url=$(terraform -chdir="$terraform_dir" output -raw ecr_repository_url 2>/dev/null) || [[ -z $repository_url ]]; then
  # Terraform shows the plan and asks for approval before creating the repository.
  terraform -chdir="$terraform_dir" apply -target=aws_ecr_repository.rails >&2
  repository_url=$(terraform -chdir="$terraform_dir" output -raw ecr_repository_url)
fi

repository_name=${repository_url##*/}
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
