# Terraform CI/CD の初期設定

対象は `terraform/` のアプリです。管理者が先に state バケット、IAM、GitHub Environment を設定します。

## AWS

1. [Terraform の手順](../README.md#terraform-state-用の-s3-バケット)に従って、東京リージョンの既存 state バケットを用意します。バージョニングとパブリックアクセスブロックを有効にします。
2. バケットのライフサイクルに、プレフィックス `practice-terraform/ci-plans/` に限ったルールを追加します。現行オブジェクトを7日で期限切れにし、非現行バージョンは非現行化の1日後に削除します。期限切れの削除マーカーも別のルールで清掃できます。バージョニングされたバケットでの物理削除は、S3 のライフサイクル処理のタイミングで行われます。
3. IAM に OIDC プロバイダー `https://token.actions.githubusercontent.com` を登録し、audience に `sts.amazonaws.com` を設定します。そのプロバイダーを信頼する plan 用と apply 用の IAM ロールを作ります。信頼ポリシーは `sts:AssumeRoleWithWebIdentity` に絞り、`StringEquals` で `token.actions.githubusercontent.com:aud` と `token.actions.githubusercontent.com:sub` を照合します。

| ロール | このリポジトリで許可する `sub` |
| --- | --- |
| plan | `repo:WashizuRyo@124658697/practice-terraform@1497315278:pull_request` と `repo:WashizuRyo@124658697/practice-terraform@1497315278:ref:refs/heads/main` |
| apply | `repo:WashizuRyo@124658697/practice-terraform@1497315278:environment:terraform-apply` |

別リポジトリでは `gh api repos/OWNER/REPO/actions/oidc/customization/sub` で設定を確認し、対象リポジトリの値に置き換えます。apply 用 Environment のブランチ制限は次節で設定します。

| 対象 | plan ロール | apply ロール |
| --- | --- | --- |
| バケット一覧 | バケットに `s3:ListBucket`。アプリの state に必要なプレフィックスに限定 | 同左 |
| `practice-terraform/terraform.tfstate` | `s3:GetObject` | `s3:GetObject`、`s3:PutObject` |
| `practice-terraform/terraform.tfstate.tflock` | `s3:GetObject`、`s3:PutObject`、`s3:DeleteObject` | 同左 |
| `practice-terraform/ci-plans/pr/*` と `practice-terraform/ci-plans/final/*` | `s3:PutObject` | `final/*` の `s3:GetObjectVersion` |
| `practice-terraform/ci-plans/apply/*` | | `s3:PutObject` |

AWS リソースについては、両ロールに Ubuntu AMI 用の SSM パラメータの読み取りと、VPC、EC2、RDS の refresh に必要な参照権限を付けます。apply 用だけに、このアプリが管理する VPC、サブネット、ルート、ゲートウェイ、セキュリティグループ、キーペア、EC2、RDS サブネットグループと DB の作成・変更・削除およびタグ操作を許可します。対象リージョン、タグ、リソース ARN に対応するサービス操作はそれらで絞ります。レビューする管理者には CI の plan と診断ファイルの読み取り権限が必要です。

[GitHub OIDC の AWS 設定](https://docs.github.com/en/actions/how-tos/secure-your-work/security-harden-deployments/oidc-in-aws) · [Terraform S3 backend の権限](https://developer.hashicorp.com/terraform/language/backend/s3) · [S3 ライフサイクル](https://docs.aws.amazon.com/AmazonS3/latest/userguide/intro-lifecycle-rules.html)

## GitHub

リポジトリの **Settings → Secrets and variables → Actions → Variables** に次を登録します。

| 変数 | 値 |
| --- | --- |
| `TF_STATE_BUCKET` | 非公開の state バケット名 |
| `TF_AWS_ACCOUNT_ID` | デプロイ先の12桁の AWS アカウント ID |
| `TF_PLAN_ROLE_ARN` | plan 用 IAM ロールの ARN |
| `TF_SSH_IPV4_CIDR` | SSH を許可する Mac 側の公開 IPv4 の `/32` |
| `TF_SSH_PUBLIC_KEY` | Mac 側の SSH 公開鍵の1行 |

**Settings → Environments** で `terraform-apply` を作成します。

- デプロイ可能なブランチを `main` に限定します。
- Required reviewers に自分を設定し、Prevent self-review はオフにします。管理者による保護ルールのバイパスも無効にします。
- Environment の変数に `TF_APPLY_ROLE_ARN`、Secret に `TF_RDS_ADMIN_PASSWORD` を登録します。どちらも Environment 側に登録します。

`main` のブランチ保護では PR を必須にし、`Required Terraform checks` を必須チェックに設定します。ステータスチェックの候補はチェックが一度実行された後に選べます。必須承認レビューは0件です。

## 対象の plan を確認する

Actions の実行概要から `Private plan` の S3 パスと `S3 version` を確認します。例えば Mac で AWS にログインし、表示された値を使って次を実行します。

```sh
aws s3api get-object --bucket BUCKET \
  --key 'practice-terraform/ci-plans/final/RUN_ID/ATTEMPT/plan.txt' \
  --version-id 'VERSION' plan.txt
less plan.txt
```

差分を確認して Actions の **Review deployments** から `terraform-apply` を承認します。PR では `pr/` 配下に詳細があります。失敗時は実行概要の非公開診断ファイルを確認し、最新の `main` で **Run workflow** または **Re-run all jobs** を使います。再実行でも新しい plan の確認・承認が必要です。古い実行を再実行すると、apply の開始前に最新コミットの照合で止まります。
