# practice-terraform

Terraform を使って AWS に学習用の環境を作り、`../rails-x` をデプロイする練習用リポジトリです。最初の目標は、手元のブラウザから Rails にアクセスし、PostgreSQL への読み書きを確認してから AWS リソースを削除することです。

AWS リソースの構成は `main.tf` に定義しています。

## 初版の構成

| 項目 | 構成 |
| --- | --- |
| AWS | 個人の AWS アカウント、東京リージョン（`ap-northeast-1`） |
| EC2 | `t4g.nano`（Arm、0.5 GiB）、Ubuntu 24.04、ルートボリュームは `gp3` 12 GiB。スワップを用意し、Docker コンテナ内で Ruby 3.4.1 と Puma を起動 |
| RDS | PostgreSQL 16、`db.t4g.micro`、`gp3` 20 GiB、Single-AZ |
| ネットワーク | 学習用 VPC を作成。EC2 はパブリックサブネットに置き、SSH の接続元を自分の IP に限定。RDS は非公開にし、2 つの AZ にまたがるプライベートサブネットを DB サブネットグループに指定。DB への接続元は EC2 に限定 |
| ブラウザからの接続 | 手元の Mac から SSH トンネルを張り、`localhost` 経由で Rails にアクセス |
| ソースコード | `rails-x` のコミット `0d2d936` を `git archive` で取り出し、Mac で `linux/arm64` イメージをビルドして SSH で EC2 に転送 |
| 認証情報 | RDS の管理者パスワードは手元の Mac の `.env` で管理。Rails 専用の DB ユーザーを作成し、接続情報と `SECRET_KEY_BASE` は権限を絞った EC2 上のファイルに設定。DB 接続には RDS の CA 証明書と `sslmode=verify-full` を使用 |
| Terraform state | 手元の Mac に保存し、Git の追跡対象から外す |

## RDS 管理者の認証

初版では Secrets Manager を使わず、手元の `.env` を Git の追跡対象から外します。`.env` から読み込んだ管理者パスワードを一時変数（`ephemeral`）として渡し、RDS の書き込み専用引数 `password_wo` に設定します。これには Terraform 1.11 以降が必要で、パスワードは plan や state に保存されません。 [Terraform の書き込み専用引数](https://developer.hashicorp.com/terraform/language/manage-sensitive-data/write-only)

将来は RDS 管理者のログインを IAM DB 認証に移行する方針です。OIDC は AWS の一時認証情報を取得するために使い、その認証情報で RDS 接続用の短命トークンを発行します。 [AWS の OIDC 認証](https://docs.aws.amazon.com/STS/latest/APIReference/API_AssumeRoleWithWebIdentity.html)・[RDS の IAM DB 認証](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/UsingWithRDS.IAMDBAuth.html)

## 初回の流れ

1. **Mac** で AWS CLI の接続先アカウントを確認し、`.env` の設定を読み込む。`terraform plan` で作成対象を確認し、EC2、RDS、ストレージ、パブリック IPv4 の料金を見積もってから `terraform apply` を実行する。
2. **Mac** で Docker イメージをビルドする。このとき gem のインストールとアセットのプリコンパイルを行う。**EC2** にイメージを転送し、DB の接続設定とマイグレーションを行ってからコンテナを起動する。
3. **Mac** から SSH トンネルを張る。ブラウザでユーザー登録、ログイン、投稿作成を行い、ページを再読み込みして投稿が表示されることを確認する。
4. **Mac** で削除対象を確認してから `terraform destroy` を実行する。初回のテストデータは使い捨てとし、RDS の最終スナップショットは作成しない。

GitHub Actions によるデプロイの自動化、メール送信、リアルタイム通信は次の段階で扱います。

## 作成計画の確認

`.env` に `export TF_VAR_aws_account_id=<接続先のアカウントID>` と `export TF_VAR_rds_admin_password=<RDS管理者パスワード>` を設定し、ファイルの権限を `600` にします。SSH 公開鍵のパスは、Mac で使用する鍵に合わせます。

```sh
aws sts get-caller-identity --region ap-northeast-1
(
  set -e
  . ./.env
  ssh_ipv4=$(curl -fsS https://checkip.amazonaws.com)
  ssh_public_key=$(cat ~/.ssh/id_ed25519.pub)
  export TF_VAR_ssh_ipv4_cidr="${ssh_ipv4}/32"
  export TF_VAR_ssh_public_key="$ssh_public_key"
  terraform init
  terraform plan -input=false
)
```

Mac で mise に入れた Terraform を使う場合は、`terraform` を `mise exec terraform@1.14.9 -- terraform` に置き換えます。

## Docker イメージのビルドと転送

Mac で Docker を起動して、リポジトリのルートから実行します。

```sh
(
  set -e
  set -o pipefail
  context_dir=$(mktemp -d)
  git -C ../rails-x archive 0d2d936 | tar -x -C "$context_dir"
  cp deploy/rails-x/.dockerignore "$context_dir/.dockerignore"
  docker buildx build --platform linux/arm64 --load \
    --file deploy/rails-x/Dockerfile --tag rails-x:0d2d936-container "$context_dir"
)
```

EC2 では `sudo apt-get install -y docker.io` で Docker を用意します。Mac からイメージを転送します。

```sh
ec2_ip=$(terraform output -raw ec2_public_ip)
docker image save rails-x:0d2d936-container | gzip -1 | \
  ssh "ubuntu@$ec2_ip" 'sudo docker image load'
```

EC2 上の `$HOME/.config/rails-x/docker.env` に `SECRET_KEY_BASE` と、Rails 専用ユーザーで接続する `DATABASE_URL` を設定します。権限は `600` にし、値を引用符で囲まず `名前=値` の形式で記述します。`DATABASE_URL` のクエリには `sslmode=verify-full&sslrootcert=/run/rails-x/rds-ca.pem` を指定し、RDS の CA バンドルを `$HOME/.config/rails-x/rds-ca.pem` に置きます。

```sh
config_dir="$HOME/.config/rails-x"
ca_mount="type=bind,src=$config_dir/rds-ca.pem,dst=/run/rails-x/rds-ca.pem,readonly"

sudo docker run --rm --env-file "$config_dir/docker.env" --mount "$ca_mount" \
  -e SCHEMA=/tmp/rails-x-schema.rb \
  rails-x:0d2d936-container bundle _2.6.3_ exec rails db:migrate
sudo docker run -d --name rails-x --restart unless-stopped --init \
  --env-file "$config_dir/docker.env" --mount "$ca_mount" \
  -p 127.0.0.1:3000:3000 rails-x:0d2d936-container
```

Mac で `ssh -N -L 3000:127.0.0.1:3000 "ubuntu@$ec2_ip"` を実行してから、ブラウザで `http://localhost:3000` を開きます。
