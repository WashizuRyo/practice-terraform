terraform {
  backend "s3" {
    region       = "ap-northeast-1"
    key          = "practice-terraform/terraform.tfstate"
    use_lockfile = true
  }
}
