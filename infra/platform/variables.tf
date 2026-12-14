variable "environment" {
  type = string
  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be dev or prod"
  }
}

variable "infra_state_bucket" {
  type = string
}

variable "infra_state_key" {
  type = string
}

variable "infra_state_region" {
  type = string
}

variable "istio_version" {
  type    = string
  default = "1.32.1"
}

variable "prometheus_chart_version" {
  type    = string
  default = "96.2.1"
}

variable "istiod_values_file" {
  type = string
}

variable "gateway_values_file" {
  type = string
}

variable "monitoring_values_file" {
  type = string
}