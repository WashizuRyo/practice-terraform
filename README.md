# practice-terraform

Terraform を使って AWS に学習用の環境を作り、`../rails-x` をデプロイする練習用リポジトリです。最初の目標は、手元のブラウザから Rails にアクセスし、PostgreSQL への読み書きを確認してから AWS リソースを削除することです。

アプリの AWS リソースは `terraform/main.tf`、S3 バックエンドへの接続設定は `terraform/backend.tf`、state 用の S3 バケットは `terraform/bootstrap/main.tf` に定義しています。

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
| Terraform state | 東京リージョンの専用 S3 バケットに保存。S3 のロックファイルで同時更新を防止 |

## RDS 管理者の認証

初版では Secrets Manager を使わず、手元の `.env` を Git の追跡対象から外します。`.env` から読み込んだ管理者パスワードを一時変数（`ephemeral`）として渡し、RDS の書き込み専用引数 `password_wo` に設定します。これには Terraform 1.11 以降が必要で、パスワードは plan や state に保存されません。 [Terraform の書き込み専用引数](https://developer.hashicorp.com/terraform/language/manage-sensitive-data/write-only)

将来は RDS 管理者のログインを IAM DB 認証に移行する方針です。OIDC は AWS の一時認証情報を取得するために使い、その認証情報で RDS 接続用の短命トークンを発行します。 [AWS の OIDC 認証](https://docs.aws.amazon.com/STS/latest/APIReference/API_AssumeRoleWithWebIdentity.html)・[RDS の IAM DB 認証](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/UsingWithRDS.IAMDBAuth.html)

## 初回の流れ

1. **Mac** で [state 用の S3 バケットを作成し、バックエンドを初期化する](#terraform-state-用の-s3-バケット)。`terraform -chdir=terraform plan` で作成対象を確認し、EC2、RDS、ストレージ、パブリック IPv4 の料金を見積もってから `terraform -chdir=terraform apply` を実行する。
2. **Mac** で Docker イメージをビルドする。このとき gem のインストールとアセットのプリコンパイルを行う。**EC2** にイメージを転送し、DB の接続設定とマイグレーションを行ってからコンテナを起動する。
3. **Mac** から SSH トンネルを張る。ブラウザでユーザー登録、ログイン、投稿作成を行い、ページを再読み込みして投稿が表示されることを確認する。
4. **Mac** で削除対象を確認してから `terraform -chdir=terraform destroy` を実行する。初回のテストデータは使い捨てとし、RDS の最終スナップショットは作成しない。

GitHub Actions では PR の Terraform を検証し、`main` へのマージ後は最終 plan を確認・承認してから apply します。利用前に [Terraform CI/CD の初期設定](.github/terraform-setup.md)を行ってください。メール送信とリアルタイム通信は次の段階で扱います。

## Terraform state 用の S3 バケット

アプリとバケット管理の state は、同じ S3 バケットに個別のキーで保存します。両方で S3 のロックファイルを有効にしています。

| 構成 | S3 のキー |
| --- | --- |
| アプリ | `practice-terraform/terraform.tfstate` |
| バケット管理 | `practice-terraform/bootstrap/terraform.tfstate` |

### 新しいチェックアウトで初期化する

リポジトリのルートで、両方の構成を既存バケットに接続します。

```sh
export TF_STATE_BUCKET='practice-terraform-state-d153f2f50708'
terraform -chdir=terraform init -backend-config="bucket=$TF_STATE_BUCKET"
terraform -chdir=terraform/bootstrap init -backend-config="bucket=$TF_STATE_BUCKET"
```

### 新しいバケットを作成する場合

新規環境では、`terraform/bootstrap/` の S3 バックエンド設定を一時的に無効にし、ローカル state でバケットを作ります。作成先は EC2・RDS と同じ AWS アカウントの東京リージョンです。`.env` に `TF_VAR_aws_account_id` を設定し、`aws sts get-caller-identity` の `Account` と一致することを確認します。`TF_STATE_BUCKET` には利用可能な一意のバケット名を指定します。

```sh
aws sts get-caller-identity --region ap-northeast-1
export TF_STATE_BUCKET='practice-terraform-state-replace-me'
(
  set -e
  . ./.env
  test ! -e terraform/bootstrap/backend.tf.disabled
  mv terraform/bootstrap/backend.tf terraform/bootstrap/backend.tf.disabled
  trap 'mv terraform/bootstrap/backend.tf.disabled terraform/bootstrap/backend.tf' EXIT
  terraform -chdir=terraform/bootstrap init
  terraform -chdir=terraform/bootstrap apply -var="bucket_name=$TF_STATE_BUCKET"
)
```

この構成はバケットのパブリックアクセスをすべてブロックし、SSE-S3 暗号化とバージョニングを設定します。`terraform -chdir=terraform destroy` でアプリを削除した後も、バケットは保持されます。

バージョニングを初めて有効にしてから 15 分待ち、同じターミナルでバケット管理の state を移行します。表示された移行先を確認してコピーを承認します。[S3 バージョニング](https://docs.aws.amazon.com/AmazonS3/latest/userguide/manage-versioning-examples.html)

```sh
terraform -chdir=terraform/bootstrap init -migrate-state -backend-config="bucket=$TF_STATE_BUCKET"
terraform -chdir=terraform/bootstrap state list
```

アプリ側にローカル state がある場合は下記の切り替え手順を使います。新規のアプリ構成は `terraform -chdir=terraform init -backend-config="bucket=$TF_STATE_BUCKET"` で初期化します。

### ローカル state から切り替える

アプリのローカル state から切り替える場合は、`terraform/terraform.tfstate` に移行元があることを確認してから初期化します。

```sh
terraform -chdir=terraform init -migrate-state -backend-config="bucket=$TF_STATE_BUCKET"
```

移行元の管理対象と出力が 0 件の場合、Terraform はコピーを省略するため、初期化直後は S3 に state オブジェクトが存在しないことがあります。管理対象がある場合は、表示された移行先を確認してからコピーを承認し、`terraform -chdir=terraform state list` で移行前と同じリソースが表示されることを確認します。S3 上の state のキーは `practice-terraform/terraform.tfstate` です。[Terraform の移行処理](https://github.com/hashicorp/terraform/blob/main/internal/command/meta_backend_migrate.go#L265-L269)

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
  terraform -chdir=terraform plan -input=false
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
ec2_ip=$(terraform -chdir=terraform output -raw ec2_public_ip)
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
