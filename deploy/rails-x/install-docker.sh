#!/usr/bin/env bash
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive

# The t4g.nano has 512 MiB RAM. Give package installation and Rails room to start.
if [[ ! -e /swapfile ]]; then
  (umask 077; fallocate -l 1G /swapfile)
  mkswap /swapfile
fi
if ! swapon --noheadings --show=NAME | grep -Fxq /swapfile; then
  swapon /swapfile
fi
if ! grep -q '^/swapfile ' /etc/fstab; then
  printf '/swapfile none swap sw 0 0\n' >> /etc/fstab
fi

apt-get -o Acquire::Retries=3 update
apt-get install -y ca-certificates curl openssl unzip

install -d -m 0755 /etc/apt/keyrings
curl --retry 5 --retry-all-errors -fsSL https://download.docker.com/linux/ubuntu/gpg \
  -o /etc/apt/keyrings/docker.asc
chmod a+r /etc/apt/keyrings/docker.asc
. /etc/os-release
cat > /etc/apt/sources.list.d/docker.sources <<SOURCES
Types: deb
URIs: https://download.docker.com/linux/ubuntu
Suites: $VERSION_CODENAME
Components: stable
Architectures: $(dpkg --print-architecture)
Signed-By: /etc/apt/keyrings/docker.asc
SOURCES

apt-get -o Acquire::Retries=3 update
apt-get install -y docker-ce docker-ce-cli containerd.io docker-compose-plugin
systemctl enable --now docker

if ! command -v aws >/dev/null; then
  aws_cli_dir=$(mktemp -d)
  trap 'find "$aws_cli_dir" -depth -delete' EXIT
  curl --retry 5 --retry-all-errors -fsSL https://awscli.amazonaws.com/awscli-exe-linux-aarch64.zip \
    -o "$aws_cli_dir/awscli.zip"
  unzip -q "$aws_cli_dir/awscli.zip" -d "$aws_cli_dir"
  "$aws_cli_dir/aws/install"
fi
