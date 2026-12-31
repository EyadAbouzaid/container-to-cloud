provider "aws" {
  region = var.aws_region

  # These three make the provider skip every call it would otherwise make to
  # AWS to check the credentials, the account id and the region. With them,
  # `terraform plan` computes a real plan offline against placeholder
  # credentials, which is how this module is checked in CI and locally.
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_region_validation      = true

  default_tags {
    tags = {
      ManagedBy = "terraform"
    }
  }
}
