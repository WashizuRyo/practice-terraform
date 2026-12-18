# practice-terraform

Terraform で AWS に学習用の環境を作り、`../rails-x` をデプロイするリポジトリです。Arm64 イメージを ECR に公開し、Kamal で EC2 にデプロイします。Mac から SSH トンネルで `/up` が HTTP 200 を返すことを確認します。

| 項目 | 構成 |
| --- | --- |
| AWS | 東京リージョン（`ap-northeast-1`） |
| EC2 | `t4g.small`（Arm、2 GiB）、Ubuntu 24.04 の検証済み AMI、`gp3` 12 GiB、スワップ 1 GiB |
| デプロイ | Mac で Arm64 イメージをビルドして ECR に push。EC2 は IAM ロールで pull し、Kamal で起動・切り替え |
| 接続 | SSH は Mac の IPv4 アドレスのみに許可。Kamal Proxy は EC2 上の `127.0.0.1:3000` で待ち受け。Mac から SSH トンネルで接続 |
| RDS | EC2 の検証が終わるまで `terraform/network.tf` と `terraform/rails.tf` でコメントアウト |

## 初回セットアップ

リポジトリのルートで作業します。AWS CLI の認証情報を設定し、デプロイ先の AWS アカウント ID を確認します。

```sh
aws sts get-caller-identity --query Account --output text
```

### 1. イメージを保存する ECR リポジトリを作る

`terraform/bootstrap/local.auto.tfvars` を作り、確認した AWS アカウント ID を設定します。

```hcl
aws_account_id = "123456789012"
```

```sh
./terraform/bootstrap/create_ecr.sh
```

スクリプトが `terraform/bootstrap/` の Terraform を初期化し、作成計画を表示します。東京リージョンに `practice-terraform-rails` が作成されることを確認し、`yes` を入力します。ECR の作成は初回だけです。

### 2. EC2 用の Terraform を設定する

`terraform/local.auto.tfvars` に、ECR と同じ AWS アカウント ID、Mac の公開 IPv4、SSH 公開鍵を設定します。値は実際の環境に合わせて置き換えてください。

```hcl
aws_account_id = "123456789012"
ssh_ipv4_cidr  = "203.0.113.10/32"
ssh_public_key = "ssh-ed25519 AAAA..."
```

公開 IPv4 は `curl -fsS https://checkip.amazonaws.com` で確認し、末尾に `/32` を付けます。SSH 公開鍵には、使用する `.pub` ファイルの内容を指定します。Mac の公開 IP が変わったら `ssh_ipv4_cidr` を更新します。

```sh
terraform -chdir=terraform init
```

state は ECR が `terraform/bootstrap/terraform.tfstate`、EC2 などが `terraform/terraform.tfstate` に保存されます。state、バックアップ、両方の `local.auto.tfvars` は `.gitignore` の対象です。

### 3. Mac に Kamal と Rails のシークレットを用意する

Mac に Ruby と Docker を用意し、Kamal 2.12.0 をインストールします。実機検証では Ruby 3.4.1 を使いました。`SECRET_KEY_BASE` は初回だけ生成します。このファイルは Git の管理対象外で、更新や EC2 の作り直しでも同じ値を使います。

```sh
gem install kamal -v 2.12.0
(umask 077; set -C; openssl rand -hex 64 > deploy/rails-x/.kamal/secret-key-base)
```

## 1. Rails イメージを ECR に公開する

Mac で Docker を起動してから実行します。第1引数は `../rails-x` の Git コミット、第2引数は ECR のタグです。タグを省略するとコミットの短縮 ID を使います。

```sh
./deploy/rails-x/publish-image.sh 0d2d936 0d2d936-kamal
```

[`publish-image.sh`](deploy/rails-x/publish-image.sh) は `linux/arm64` のイメージをビルドして ECR に push します。ECR のタグは上書き禁止です。同じタグがあれば公開済みのイメージを使います。以前の Docker Compose 用に公開したイメージを使っていた場合は、新しいタグで公開し直して Kamal が確認するサービスラベルを付けます。

[`Dockerfile`](deploy/rails-x/Dockerfile) は Rails 8.1 の標準テンプレートに沿って、`bin/docker-entrypoint` から Thruster 経由で Puma を起動します。Kamal Proxy の転送先は Thruster の `3000` 番で、Thruster は Puma の `3001` 番に転送します。`DATABASE_URL` を設定した環境では、Rails の起動前に `db:prepare` を実行します。

## 2. EC2 を作る

```sh
terraform -chdir=terraform plan
terraform -chdir=terraform apply
```

EC2 の初回起動時に `user_data` が Docker と AWS CLI をセットアップします。SSH 接続後、`cloud-init` の完了を確認します。初期化ログは EC2 上の `/var/log/cloud-init-output.log` にあります。

```sh
ec2_ip=$(terraform -chdir=terraform output -raw ec2_public_ip)
ssh "ubuntu@$ec2_ip" 'sudo cloud-init status --wait'
```

パスフレーズ付きの SSH 鍵を使う場合は、デプロイ前に `ssh-add` で使う秘密鍵をエージェントに登録します。

以前の設定に `rails_image_tag` があれば、`terraform/local.auto.tfvars` から削除してください。Ubuntu の AMI は `terraform/rails.tf` の `aws_instance.rails.ami` に固定しています。AMI を変更するときは `terraform plan` で EC2 の置換を確認し、新しい EC2 にデプロイして `/up` を確認します。

## 3. 公開済みのタグを選んでデプロイする

リポジトリのルートから Kamal の設定ディレクトリへ移動し、Terraform の出力から接続先を設定します。EC2 を作り直したときは接続先を取り直します。

```sh
cd deploy/rails-x &&
  KAMAL_EC2_HOST=$(terraform -chdir=../../terraform output -raw ec2_public_ip) &&
  repository_url=$(terraform -chdir=../../terraform output -raw ecr_repository_url) &&
  export KAMAL_EC2_HOST KAMAL_ECR_REGISTRY="${repository_url%%/*}"
```

同じターミナルで、公開済みのタグを指定します。`--skip-push` でビルドと公開を省略します。Kamal は SSH 経由で EC2 の pull 専用 IAM ロールから ECR の短期トークンを取得します。

```sh
kamal _2.12.0_ deploy --config-file kamal.yml --skip-push --version 0d2d936-kamal
```

Kamal は新しい Rails コンテナの `/up` に成功してから、[Kamal Proxy](deploy/rails-x/kamal.yml) の転送先を切り替えます。起動確認に失敗した場合、既存のコンテナが引き続き応答します。

```sh
ssh -N -L 3000:127.0.0.1:3000 "ubuntu@$KAMAL_EC2_HOST"
```

別のターミナルで `curl -i http://127.0.0.1:3000/up` を実行し、HTTP 200 を確認します。起動中のコンテナやタグは、EC2 上で `docker ps` を実行すると確認できます。

## 4. 更新とロールバック

新しい版を ECR に公開し、切り替えると決めたら `kamal deploy` の `--version` にそのタグを指定します。別のターミナルを使う場合は、[接続先の設定](#3-公開済みのタグを選んでデプロイする)から実行します。

前のコンテナが EC2 に残っていれば、タグを指定して戻せます。コンテナが削除済みなら、ECR に残っているタグを通常の手順で再デプロイします。

```sh
kamal _2.12.0_ rollback --config-file kamal.yml 0d2d936-kamal
```

## RDS の検証と練習環境の片付け

今回は `/up` で Rails の起動を確認します。RDS を検証するときは `terraform/network.tf` と `terraform/rails.tf` の RDS 関連ブロックを戻し、管理者パスワードを一時変数 `TF_VAR_rds_admin_password` で渡します。Rails 用の DB 接続情報、接続先証明書とマイグレーションはその段階で設定します。

練習を終えたら、リポジトリのルートで EC2 などの削除対象を確認してから削除します。ECR と公開済みイメージは次回も使えます。

```sh
terraform -chdir=terraform plan -destroy
terraform -chdir=terraform destroy
```

### ECR も削除する場合

EC2 などの削除後、イメージも不要になったら、ECR からイメージを削除します。その後、リポジトリの削除対象を確認してから削除します。

```sh
terraform -chdir=terraform/bootstrap plan -destroy
terraform -chdir=terraform/bootstrap destroy
```
