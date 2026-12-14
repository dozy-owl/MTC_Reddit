variable "name" { type = string }
variable "cluster_version" { type = string }
variable "node_instance_type" { type = string }
variable "desired_nodes" { type = number }
variable "tags" { type = map(string) }

variable "vpc_cidr" { type = string }
variable "allowed_postgres_cidrs" { type = list(string) }
