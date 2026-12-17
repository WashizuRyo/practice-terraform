# practice-terraform

Terraform で AWS に学習用の環境を作り、`../rails-x` をデプロイするリポジトリです。今回は ECR から Rails イメージを取得して EC2 上で起動し、Mac から `/up` が HTTP 200 を返すことを確認します。

| 項目 | 構成 |
| --- | --- |
| AWS | 東京リージョン（`ap-northeast-1`） |
| EC2 | `t4g.small`（Arm、2 GiB）、Ubuntu 24.04 の検証済み AMI、`gp3` 12 GiB、スワップ 1 GiB |
| デプロイ | Mac で Arm64 イメージをビルドして ECR に push。EC2 は IAM ロールで pull し、Docker Compose で起動 |
| 接続 | SSH は Mac の IPv4 アドレスのみに許可。Rails は EC2 上の `127.0.0.1:3000` に公開し、Mac から SSH トンネルで接続 |
| RDS | EC2 の検証が終わるまで `terraform/main.tf` でコメントアウト |

## Terraform の初期化

リポジトリのルートで実行します。

```sh
terraform -chdir=terraform init
```

state は `terraform/terraform.tfstate` に保存します。このファイルとバックアップは `.gitignore` の対象です。以前のバックエンド設定がこのチェックアウトに残っている場合は、`terraform -chdir=terraform init -reconfigure` で現在のローカル設定を読み込みます。

### Mac ごとの設定

`terraform/local.auto.tfvars` に、デプロイ先の AWS アカウント ID、Mac の公開 IPv4、SSH 公開鍵を設定します。Terraform はこのファイルを自動で読み込みます。値は実際の環境に合わせて置き換えてください。

```hcl
aws_account_id = "123456789012"
ssh_ipv4_cidr  = "203.0.113.10/32"
ssh_public_key = "ssh-ed25519 AAAA..."
```

AWS アカウント ID は `aws sts get-caller-identity --query Account --output text` で照合できます。公開 IPv4 は `curl -fsS https://checkip.amazonaws.com` で確認し、末尾に `/32` を付けます。SSH 公開鍵には、使用する `.pub` ファイルの内容を指定します。この設定ファイルは `.gitignore` の対象です。Mac の公開 IP が変わったら `ssh_ipv4_cidr` を更新します。

## 1. ECR を用意してイメージを公開する

Mac で Docker を起動し、リポジトリのルートで実行します。イメージのダイジェストを引き継ぐため、以降は同じターミナルを使います。

```sh
rails_image_digest=$(./deploy/rails-x/publish-image.sh 0d2d936) &&
  export TF_VAR_rails_image_digest="$rails_image_digest"
```

[`publish-image.sh`](deploy/rails-x/publish-image.sh) は初回だけ Terraform で ECR の作成計画を表示し、承認後にリポジトリを作ります。指定した Git コミットから Arm64 イメージをビルドして ECR に push し、起動に使うダイジェストを返します。同じタグが ECR にあれば、公開済みイメージを使います。

スクリプトの第2引数でタグを指定できます。同じコミットを再ビルドして別のリリースにするなら、`./deploy/rails-x/publish-image.sh 0d2d936 0d2d936-v2` を使います。Terraform を mise 経由で使う場合は、スクリプトも `mise exec terraform@1.14.9 -- ./deploy/rails-x/publish-image.sh 0d2d936` のように実行します。

## 2. EC2 を作り、Rails の起動を確認する

```sh
terraform -chdir=terraform plan
terraform -chdir=terraform apply
```

EC2 の初回起動時に `user_data` が [初期化スクリプト](deploy/rails-x/install-docker.sh)と[デプロイスクリプト](deploy/rails-x/deploy.sh)を実行します。デプロイスクリプトは ECR からダイジェストでイメージを取得し、[`compose.yml`](deploy/rails-x/compose.yml) で Rails を起動します。初回は EC2 上で `SECRET_KEY_BASE` を生成し、`/opt/rails-x/rails.env` に保存します。パッケージのインストールに時間がかかることがあるため、`cloud-init status --wait` で完了を待ちます。

```sh
ec2_ip=$(terraform -chdir=terraform output -raw ec2_public_ip)
ssh "ubuntu@$ec2_ip" 'sudo cloud-init status --wait'
ssh -N -L 3000:127.0.0.1:3000 "ubuntu@$ec2_ip"
```

別のターミナルで `curl -i http://127.0.0.1:3000/up` を実行し、HTTP 200 を確認します。初期化ログは EC2 上の `/var/log/cloud-init-output.log` にあります。Rails のログは `sudo docker compose -p rails-x logs rails` を `/opt/rails-x` で実行すると確認できます。

Ubuntu の AMI は `terraform/main.tf` の `aws_instance.rails.ami` に固定しています。更新するときは東京リージョンの Ubuntu 24.04 Arm64 イメージで `/up` を確認し、AMI ID の差分と `terraform plan` に出る EC2 の置換を確認します。

## 3. イメージを更新する

公開スクリプトに新しいコミットやタグを指定し、新しいダイジェストを `TF_VAR_rails_image_digest` に設定します。既存の EC2 には同じデプロイスクリプトで反映できます。

```sh
repository_url=$(terraform -chdir=terraform output -raw ecr_repository_url)
ec2_ip=$(terraform -chdir=terraform output -raw ec2_public_ip)
ssh "ubuntu@$ec2_ip" "sudo /opt/rails-x/deploy.sh '$repository_url@$TF_VAR_rails_image_digest'"
```

EC2 を作り直すときも同じリリースを使えるよう、次に Terraform を実行するときは同じ `TF_VAR_rails_image_digest` を渡します。

## RDS の検証と練習環境の片付け

今回は `/up` で Rails の起動を確認します。RDS を検証するときは `terraform/main.tf` の RDS 関連ブロックを戻し、管理者パスワードを一時変数 `TF_VAR_rds_admin_password` で渡します。Rails 用の DB 接続情報、接続先証明書とマイグレーションはその段階で設定します。

練習を終えたら EC2 などを `terraform destroy` で削除できます。ECR リポジトリも削除する場合は、不要になったイメージを ECR から先に削除し、`terraform -chdir=terraform plan -destroy` で対象を確認してから `terraform -chdir=terraform destroy` を実行します。
