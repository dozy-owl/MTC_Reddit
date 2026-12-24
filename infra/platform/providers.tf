provider "aws" {
  alias  = "use1"
  region = "us-east-1"
}

provider "aws" {
  alias  = "usw2"
  region = "us-west-2"
}

provider "aws" {
  alias  = "euw1"
  region = "eu-west-1"
}

data "aws_eks_cluster" "use1" {
  provider = aws.use1
  name     = local.use1_cluster_name
}

data "aws_eks_cluster_auth" "use1" {
  provider = aws.use1
  name     = local.use1_cluster_name
}

data "aws_eks_cluster" "usw2" {
  count    = var.environment == "prod" ? 1 : 0
  provider = aws.usw2
  name     = local.usw2_cluster_name
}

data "aws_eks_cluster_auth" "usw2" {
  count    = var.environment == "prod" ? 1 : 0
  provider = aws.usw2
  name     = local.usw2_cluster_name
}

data "aws_eks_cluster" "euw1" {
  count    = var.environment == "prod" ? 1 : 0
  provider = aws.euw1
  name     = local.euw1_cluster_name
}

data "aws_eks_cluster_auth" "euw1" {
  count    = var.environment == "prod" ? 1 : 0
  provider = aws.euw1
  name     = local.euw1_cluster_name
}

provider "helm" {
  alias = "use1"
  kubernetes {
    host                   = data.aws_eks_cluster.use1.endpoint
    cluster_ca_certificate = base64decode(data.aws_eks_cluster.use1.certificate_authority[0].data)
    token                  = data.aws_eks_cluster_auth.use1.token
  }
}

provider "helm" {
  alias = "usw2"
  kubernetes {
    host                   = try(data.aws_eks_cluster.usw2[0].endpoint, "https://127.0.0.1:6443")
    cluster_ca_certificate = try(base64decode(data.aws_eks_cluster.usw2[0].certificate_authority[0].data), "ZHVtbXk=")
    token                  = try(data.aws_eks_cluster_auth.usw2[0].token, "dummy")
  }
}

provider "helm" {
  alias = "euw1"
  kubernetes {
    host                   = try(data.aws_eks_cluster.euw1[0].endpoint, "https://127.0.0.1:6443")
    cluster_ca_certificate = try(base64decode(data.aws_eks_cluster.euw1[0].certificate_authority[0].data), "ZHVtbXk=")
    token                  = try(data.aws_eks_cluster_auth.euw1[0].token, "dummy")
  }
}

provider "kubernetes" {
  alias                  = "use1"
  host                   = data.aws_eks_cluster.use1.endpoint
  cluster_ca_certificate = base64decode(data.aws_eks_cluster.use1.certificate_authority[0].data)
  token                  = data.aws_eks_cluster_auth.use1.token
}

provider "kubernetes" {
  alias                  = "usw2"
  host                   = try(data.aws_eks_cluster.usw2[0].endpoint, "https://127.0.0.1:6443")
  cluster_ca_certificate = try(base64decode(data.aws_eks_cluster.usw2[0].certificate_authority[0].data), "ZHVtbXk=")
  token                  = try(data.aws_eks_cluster_auth.usw2[0].token, "dummy")
}

provider "kubernetes" {
  alias                  = "euw1"
  host                   = try(data.aws_eks_cluster.euw1[0].endpoint, "https://127.0.0.1:6443")
  cluster_ca_certificate = try(base64decode(data.aws_eks_cluster.euw1[0].certificate_authority[0].data), "ZHVtbXk=")
  token                  = try(data.aws_eks_cluster_auth.euw1[0].token, "dummy")
}