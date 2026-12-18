# practice-terraform

Terraform で AWS に学習用の環境を作り、`../rails-x` をデプロイするリポジトリです。今回は ECR から Rails イメージを取得して EC2 上で起動し、Mac から `/up` が HTTP 200 を返すことを確認します。

| 項目 | 構成 |
| --- | --- |
| AWS | 東京リージョン（`ap-northeast-1`） |
| EC2 | `t4g.small`（Arm、2 GiB）、Ubuntu 24.04 の検証済み AMI、`gp3` 12 GiB、スワップ 1 GiB |
| デプロイ | Mac で Arm64 イメージをビルドして ECR に push。EC2 は IAM ロールで pull し、Docker Compose で起動 |
| 接続 | SSH は Mac の IPv4 アドレスのみに許可。Rails は EC2 上の `127.0.0.1:3000` に公開し、Mac から SSH トンネルで接続 |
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

## 1. Rails イメージを ECR に公開する

Mac で Docker を起動します。

```sh
./deploy/rails-x/publish-image.sh 0d2d936 0d2d936
```

[`publish-image.sh`](deploy/rails-x/publish-image.sh) の第1引数はビルドする Git コミット、第2引数は ECR に付けるタグです。第2引数を省略すると、コミットの短縮 ID がタグになります。スクリプトは現在の AWS アカウントの東京リージョンに Arm64 イメージを公開します。同じタグが ECR にあれば、公開済みイメージを使います。リポジトリが見つからない場合は、[初回セットアップ](#初回セットアップ)で ECR を作成します。

## 2. EC2 を作り、Rails の起動を確認する

デプロイするタグを選び、`terraform/local.auto.tfvars` に設定します。公開後に手動で行う手順です。

```hcl
rails_image_tag = "0d2d936"
```

Terraform は ECR でタグを検索し、対応するダイジェストを EC2 に渡します。計画を確認してから適用します。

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

Ubuntu の AMI は `terraform/rails.tf` の `aws_instance.rails.ami` に固定しています。更新するときは東京リージョンの Ubuntu 24.04 Arm64 イメージで `/up` を確認し、AMI ID の差分と `terraform plan` に出る EC2 の置換を確認します。

## 3. イメージを更新する

新しいイメージを公開したら、デプロイするタグを指定して既存の EC2 に反映します。コマンドが ECR からダイジェストを取得し、デプロイスクリプトに渡します。以下の `image_tag` は実際に公開したタグに置き換えてください。

```sh
image_tag=0d2d936-v2
repository_url=$(terraform -chdir=terraform output -raw ecr_repository_url) &&
  ec2_ip=$(terraform -chdir=terraform output -raw ec2_public_ip) &&
  registry=${repository_url%%/*} &&
  image_digest=$(aws ecr describe-images --region ap-northeast-1 \
    --registry-id "${registry%%.*}" --repository-name "${repository_url##*/}" \
    --image-ids "imageTag=$image_tag" --query 'imageDetails[0].imageDigest' --output text) &&
  ssh "ubuntu@$ec2_ip" "sudo /opt/rails-x/deploy.sh '$repository_url@$image_digest'"
```

起動を確認したら、EC2 を作り直すときにも同じ版を使えるよう、`terraform/local.auto.tfvars` の `rails_image_tag` を手動で更新します。

## RDS の検証と練習環境の片付け

今回は `/up` で Rails の起動を確認します。RDS を検証するときは `terraform/network.tf` と `terraform/rails.tf` の RDS 関連ブロックを戻し、管理者パスワードを一時変数 `TF_VAR_rds_admin_password` で渡します。Rails 用の DB 接続情報、接続先証明書とマイグレーションはその段階で設定します。

練習を終えたら、EC2 などの削除対象を確認してから削除します。ECR と公開済みイメージは次回も使えます。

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
