# practice-terraform

Terraform を使って AWS に学習用の環境を作り、`../rails-x` をデプロイする練習用リポジトリです。最初の目標は、手元のブラウザから Rails にアクセスし、PostgreSQL への読み書きを確認してから AWS リソースを削除することです。

この README は初版の計画です。Terraform の設定と実行手順は、次の段階で追加します。

## 初版の構成

| 項目 | 構成 |
| --- | --- |
| AWS | 個人の AWS アカウント、東京リージョン（`ap-northeast-1`） |
| EC2 | `t4g.nano`（Arm、0.5 GiB）、Ubuntu 24.04。スワップを用意し、Ruby 3.4.1 と Puma を使って Rails を `systemd` で起動 |
| RDS | PostgreSQL 16、`db.t4g.micro`、`gp3` 20 GiB、Single-AZ |
| ネットワーク | 学習用 VPC を作成。EC2 はパブリックサブネットに置き、SSH の接続元を自分の IP に限定。RDS は非公開にし、2 つの AZ にまたがるプライベートサブネットを DB サブネットグループに指定。DB への接続元は EC2 に限定 |
| ブラウザからの接続 | 手元の Mac から SSH トンネルを張り、`localhost` 経由で Rails にアクセス |
| ソースコード | `rails-x` のコミット `0d2d936` を `git archive` で取り出し、`scp` で EC2 に転送 |
| 認証情報 | RDS の管理者パスワードは手元の Mac の `.env` で管理。Rails 専用の DB ユーザーを作成し、接続情報と `SECRET_KEY_BASE` は権限を絞った EC2 上のファイルに設定。DB 接続には RDS の CA 証明書と `sslmode=verify-full` を使用 |
| Terraform state | 手元の Mac に保存し、Git の追跡対象から外す |

## RDS 管理者の認証

初版では Secrets Manager を使わず、手元の `.env` を Git の追跡対象から外します。Terraform を実装する際は、`.env` から読み込んだ管理者パスワードを一時変数（`ephemeral`）として渡し、RDS の書き込み専用引数 `password_wo` に設定します。これには Terraform 1.11 以降が必要で、パスワードは plan や state に保存されません。 [Terraform の書き込み専用引数](https://developer.hashicorp.com/terraform/language/manage-sensitive-data/write-only)

将来は RDS 管理者のログインを IAM DB 認証に移行する方針です。OIDC は AWS の一時認証情報を取得するために使い、その認証情報で RDS 接続用の短命トークンを発行します。 [AWS の OIDC 認証](https://docs.aws.amazon.com/STS/latest/APIReference/API_AssumeRoleWithWebIdentity.html)・[RDS の IAM DB 認証](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/UsingWithRDS.IAMDBAuth.html)

## 初回の流れ

1. **Mac** で AWS CLI の接続先アカウントを確認し、`.env` の設定を読み込む。`terraform plan` で作成対象を確認し、EC2、RDS、ストレージ、パブリック IPv4 の料金を見積もってから `terraform apply` を実行する。
2. **Mac** から Rails のソースを EC2 に転送する。**EC2** で Ruby と依存ライブラリをセットアップし、DB の接続設定、マイグレーション、アセットのプリコンパイルを行い、Puma を起動する。
3. **Mac** から SSH トンネルを張る。ブラウザでユーザー登録、ログイン、投稿作成を行い、ページを再読み込みして投稿が表示されることを確認する。
4. **Mac** で削除対象を確認してから `terraform destroy` を実行する。初回のテストデータは使い捨てとし、RDS の最終スナップショットは作成しない。

GitHub Actions によるデプロイの自動化、メール送信、リアルタイム通信は次の段階で扱います。
