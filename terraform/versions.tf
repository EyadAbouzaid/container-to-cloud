terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.40"
    }
  }

  # No backend block on purpose: this module is validated and planned with fake
  # credentials and no state of its own. In a real setup this is where the
  # remote backend (S3 + DynamoDB lock) would go.
}
