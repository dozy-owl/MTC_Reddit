terraform {
  required_version = ">= 1.10.0"
  required_providers {
    aws = { source = "hashicorp/aws", version = "= 6.75.0" }
  }
  backend "s3" {}
}
provider "aws" { region = var.primary_region }
provider "aws" {
  alias  = "west"
  region = var.secondary_region
}
provider "aws" {
  alias  = "eu"
  region = var.tertiary_region
}
