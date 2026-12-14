data "terraform_remote_state" "infra" {
  backend = "s3"
  config = {
    bucket = var.infra_state_bucket
    key    = var.infra_state_key
    region = var.infra_state_region
  }
}

locals {
  use1_cluster_name = data.terraform_remote_state.infra.outputs.region_a_cluster_name
  usw2_cluster_name = var.environment == "prod" ? data.terraform_remote_state.infra.outputs.region_b_cluster_name : ""
  euw1_cluster_name = var.environment == "prod" ? data.terraform_remote_state.infra.outputs.region_c_cluster_name : ""
}