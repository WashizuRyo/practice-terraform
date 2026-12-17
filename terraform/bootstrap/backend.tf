terraform {
  backend "s3" {
    region       = "ap-northeast-1"
    key          = "practice-terraform/bootstrap/terraform.tfstate"
    use_lockfile = true
  }
}
