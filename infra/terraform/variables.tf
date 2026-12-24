variable "environment" {
  type = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be dev or prod"
  }
}

variable "project" {
  type    = string
  default = "mtc-reddit"
}

variable "primary_region" {
  type    = string
  default = "us-east-1"
}

variable "secondary_region" {
  type    = string
  default = "us-west-2"
}

variable "tertiary_region" {
  type    = string
  default = "eu-west-1"
}

variable "cluster_version" {
  type    = string
  default = "1.36"
}

variable "node_instance_type" {
  type    = string
  default = "m6i.4xlarge"
}

variable "node_desired" {
  type    = number
  default = 3
}

variable "db_instance_class" {
  type    = string
  default = "db.r6g.large"
}

variable "db_storage_gb" {
  type    = number
  default = 4000
}

variable "community_db_storage_gb" {
  type    = number
  default = 100
}

variable "ad_db_storage_gb" {
  type    = number
  default = 100
}