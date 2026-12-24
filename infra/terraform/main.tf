locals {
  common_tags = { Project = var.project, Environment = var.environment, ManagedBy = "Terraform" }
}
module "region_a" {
  source                 = "./modules/region"
  providers              = { aws = aws }
  name                   = "${var.project}-${var.environment}-a"
  vpc_cidr               = "10.0.0.0/16"
  allowed_postgres_cidrs = var.environment == "prod" ? ["10.0.0.0/16", "10.1.0.0/16", "10.2.0.0/16"] : ["10.0.0.0/16"]
  cluster_version        = var.cluster_version
  node_instance_type     = var.node_instance_type
  desired_nodes          = var.node_desired
  tags                   = local.common_tags
}
module "region_b" {
  count                  = var.environment == "prod" ? 1 : 0
  source                 = "./modules/region"
  providers              = { aws = aws.west }
  name                   = "${var.project}-${var.environment}-b"
  vpc_cidr               = "10.1.0.0/16"
  allowed_postgres_cidrs = ["10.1.0.0/16"]
  cluster_version        = var.cluster_version
  node_instance_type     = var.node_instance_type
  desired_nodes          = var.node_desired
  tags                   = local.common_tags
}
module "region_c" {
  count                  = var.environment == "prod" ? 1 : 0
  source                 = "./modules/region"
  providers              = { aws = aws.eu }
  name                   = "${var.project}-${var.environment}-c"
  vpc_cidr               = "10.2.0.0/16"
  allowed_postgres_cidrs = ["10.2.0.0/16"]
  cluster_version        = var.cluster_version
  node_instance_type     = var.node_instance_type
  desired_nodes          = var.node_desired
  tags                   = local.common_tags
}
resource "aws_db_subnet_group" "primary" {
  name       = "${var.project}-${var.environment}-db"
  subnet_ids = module.region_a.private_subnet_ids
  tags       = local.common_tags
}
resource "aws_kms_key" "rds_primary" {
  description             = "KMS key for Reddit primary RDS databases"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  tags                    = local.common_tags
}
resource "aws_db_instance" "post_db" {
  identifier                  = "${var.project}-${var.environment}-post-db"
  engine                      = "postgres"
  engine_version              = "16.4"
  instance_class              = var.db_instance_class
  allocated_storage           = var.db_storage_gb
  storage_type                = "gp3"
  storage_encrypted           = true
  kms_key_id                  = aws_kms_key.rds_primary.arn
  db_name                     = "reddit_posts"
  username                    = "reddit_admin"
  manage_master_user_password = true
  db_subnet_group_name        = aws_db_subnet_group.primary.name
  vpc_security_group_ids      = [module.region_a.database_security_group_id]
  multi_az                    = var.environment == "prod"
  backup_retention_period     = var.environment == "prod" ? 30 : 1
  deletion_protection         = var.environment == "prod"
  skip_final_snapshot         = var.environment != "prod"
  tags                        = local.common_tags
}
resource "aws_db_instance" "community_db" {
  identifier                  = "${var.project}-${var.environment}-community-db"
  engine                      = "postgres"
  engine_version              = "16.4"
  instance_class              = var.db_instance_class
  allocated_storage           = var.community_db_storage_gb
  storage_type                = "gp3"
  storage_encrypted           = true
  kms_key_id                  = aws_kms_key.rds_primary.arn
  db_name                     = "reddit_communities"
  username                    = "reddit_admin"
  manage_master_user_password = true
  db_subnet_group_name        = aws_db_subnet_group.primary.name
  vpc_security_group_ids      = [module.region_a.database_security_group_id]
  multi_az                    = var.environment == "prod"
  backup_retention_period     = var.environment == "prod" ? 30 : 1
  deletion_protection         = var.environment == "prod"
  skip_final_snapshot         = var.environment != "prod"
  tags                        = local.common_tags
}
resource "aws_db_instance" "ad_db" {
  identifier                  = "${var.project}-${var.environment}-ad-db"
  engine                      = "postgres"
  engine_version              = "16.4"
  instance_class              = var.db_instance_class
  allocated_storage           = var.ad_db_storage_gb
  storage_type                = "gp3"
  storage_encrypted           = true
  kms_key_id                  = aws_kms_key.rds_primary.arn
  db_name                     = "reddit_ads"
  username                    = "reddit_admin"
  manage_master_user_password = true
  db_subnet_group_name        = aws_db_subnet_group.primary.name
  vpc_security_group_ids      = [module.region_a.database_security_group_id]
  multi_az                    = var.environment == "prod"
  backup_retention_period     = var.environment == "prod" ? 30 : 1
  deletion_protection         = var.environment == "prod"
  skip_final_snapshot         = var.environment != "prod"
  tags                        = local.common_tags
}
resource "aws_elasticache_subnet_group" "primary" {
  name       = "${var.project}-${var.environment}-redis"
  subnet_ids = module.region_a.private_subnet_ids
}
resource "aws_elasticache_replication_group" "cache" {
  replication_group_id       = "${var.project}-${var.environment}-cache"
  description                = "Disposable Reddit cache"
  engine                     = "redis"
  engine_version             = "7.1"
  node_type                  = var.environment == "prod" ? "cache.r7g.xlarge" : "cache.t4g.small"
  num_cache_clusters         = var.environment == "prod" ? 3 : 1
  subnet_group_name          = aws_elasticache_subnet_group.primary.name
  security_group_ids         = [module.region_a.database_security_group_id]
  at_rest_encryption_enabled = true
  transit_encryption_enabled = true
  automatic_failover_enabled = var.environment == "prod"
  multi_az_enabled           = var.environment == "prod"
  tags                       = local.common_tags
}
output "region_a_cluster_name" { value = module.region_a.cluster_name }
output "region_a_cluster_endpoint" { value = module.region_a.cluster_endpoint }
output "region_b_cluster_name" { value = var.environment == "prod" ? module.region_b[0].cluster_name : null }
output "region_c_cluster_name" { value = var.environment == "prod" ? module.region_c[0].cluster_name : null }

# Regional PostgreSQL read replicas for the three-region topology.
resource "aws_db_subnet_group" "west" {
  provider   = aws.west
  count      = var.environment == "prod" ? 1 : 0
  name       = "${var.project}-${var.environment}-db-west"
  subnet_ids = module.region_b[0].private_subnet_ids
  tags       = local.common_tags
}
resource "aws_db_subnet_group" "eu" {
  provider   = aws.eu
  count      = var.environment == "prod" ? 1 : 0
  name       = "${var.project}-${var.environment}-db-eu"
  subnet_ids = module.region_c[0].private_subnet_ids
  tags       = local.common_tags
}
resource "aws_db_instance" "post_db_west" {
  provider               = aws.west
  count                  = var.environment == "prod" ? 1 : 0
  identifier             = "${var.project}-${var.environment}-post-west"
  replicate_source_db    = aws_db_instance.post_db.arn
  storage_encrypted      = true
  kms_key_id             = aws_kms_key.rds_west[0].arn
  instance_class         = var.db_instance_class
  db_subnet_group_name   = aws_db_subnet_group.west[0].name
  vpc_security_group_ids = [module.region_b[0].database_security_group_id]
  publicly_accessible    = false
  skip_final_snapshot    = true
  tags                   = local.common_tags
}
resource "aws_db_instance" "post_db_eu" {
  provider               = aws.eu
  count                  = var.environment == "prod" ? 1 : 0
  identifier             = "${var.project}-${var.environment}-post-eu"
  replicate_source_db    = aws_db_instance.post_db.arn
  storage_encrypted      = true
  kms_key_id             = aws_kms_key.rds_eu[0].arn
  instance_class         = var.db_instance_class
  db_subnet_group_name   = aws_db_subnet_group.eu[0].name
  vpc_security_group_ids = [module.region_c[0].database_security_group_id]
  publicly_accessible    = false
  skip_final_snapshot    = true
  tags                   = local.common_tags
}
resource "aws_db_instance" "community_db_west" {
  provider               = aws.west
  count                  = var.environment == "prod" ? 1 : 0
  identifier             = "${var.project}-${var.environment}-community-west"
  replicate_source_db    = aws_db_instance.community_db.arn
  storage_encrypted      = true
  kms_key_id             = aws_kms_key.rds_west[0].arn
  instance_class         = var.db_instance_class
  db_subnet_group_name   = aws_db_subnet_group.west[0].name
  vpc_security_group_ids = [module.region_b[0].database_security_group_id]
  publicly_accessible    = false
  skip_final_snapshot    = true
  tags                   = local.common_tags
}
resource "aws_db_instance" "community_db_eu" {
  provider               = aws.eu
  count                  = var.environment == "prod" ? 1 : 0
  identifier             = "${var.project}-${var.environment}-community-eu"
  replicate_source_db    = aws_db_instance.community_db.arn
  storage_encrypted      = true
  kms_key_id             = aws_kms_key.rds_eu[0].arn
  instance_class         = var.db_instance_class
  db_subnet_group_name   = aws_db_subnet_group.eu[0].name
  vpc_security_group_ids = [module.region_c[0].database_security_group_id]
  publicly_accessible    = false
  skip_final_snapshot    = true
  tags                   = local.common_tags
}
resource "aws_db_instance" "ad_db_west" {
  provider               = aws.west
  count                  = var.environment == "prod" ? 1 : 0
  identifier             = "${var.project}-${var.environment}-ad-west"
  replicate_source_db    = aws_db_instance.ad_db.arn
  storage_encrypted      = true
  kms_key_id             = aws_kms_key.rds_west[0].arn
  instance_class         = var.db_instance_class
  db_subnet_group_name   = aws_db_subnet_group.west[0].name
  vpc_security_group_ids = [module.region_b[0].database_security_group_id]
  publicly_accessible    = false
  skip_final_snapshot    = true
  tags                   = local.common_tags
}
resource "aws_db_instance" "ad_db_eu" {
  provider               = aws.eu
  count                  = var.environment == "prod" ? 1 : 0
  identifier             = "${var.project}-${var.environment}-ad-eu"
  replicate_source_db    = aws_db_instance.ad_db.arn
  storage_encrypted      = true
  kms_key_id             = aws_kms_key.rds_eu[0].arn
  instance_class         = var.db_instance_class
  db_subnet_group_name   = aws_db_subnet_group.eu[0].name
  vpc_security_group_ids = [module.region_c[0].database_security_group_id]
  publicly_accessible    = false
  skip_final_snapshot    = true
  tags                   = local.common_tags
}
# Regional Redis caches are disposable and are rebuilt from PostgreSQL on cache miss.
resource "aws_elasticache_subnet_group" "west" {
  provider   = aws.west
  count      = var.environment == "prod" ? 1 : 0
  name       = "${var.project}-${var.environment}-redis-west"
  subnet_ids = module.region_b[0].private_subnet_ids
}
resource "aws_elasticache_subnet_group" "eu" {
  provider   = aws.eu
  count      = var.environment == "prod" ? 1 : 0
  name       = "${var.project}-${var.environment}-redis-eu"
  subnet_ids = module.region_c[0].private_subnet_ids
}
resource "aws_elasticache_replication_group" "cache_west" {
  provider                   = aws.west
  count                      = var.environment == "prod" ? 1 : 0
  replication_group_id       = "${var.project}-${var.environment}-cache-west"
  description                = "Regional disposable cache"
  engine                     = "redis"
  engine_version             = "7.1"
  node_type                  = "cache.r7g.xlarge"
  num_cache_clusters         = 3
  subnet_group_name          = aws_elasticache_subnet_group.west[0].name
  security_group_ids         = [module.region_b[0].database_security_group_id]
  at_rest_encryption_enabled = true
  transit_encryption_enabled = true
  automatic_failover_enabled = true
  multi_az_enabled           = true
  tags                       = local.common_tags
}
resource "aws_elasticache_replication_group" "cache_eu" {
  provider                   = aws.eu
  count                      = var.environment == "prod" ? 1 : 0
  replication_group_id       = "${var.project}-${var.environment}-cache-eu"
  description                = "Regional disposable cache"
  engine                     = "redis"
  engine_version             = "7.1"
  node_type                  = "cache.r7g.xlarge"
  num_cache_clusters         = 3
  subnet_group_name          = aws_elasticache_subnet_group.eu[0].name
  security_group_ids         = [module.region_c[0].database_security_group_id]
  at_rest_encryption_enabled = true
  transit_encryption_enabled = true
  automatic_failover_enabled = true
  multi_az_enabled           = true
  tags                       = local.common_tags
}

resource "aws_kms_key" "rds_west" {
  provider                = aws.west
  count                   = var.environment == "prod" ? 1 : 0
  description             = "KMS key for Reddit cross-region RDS replicas"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  tags                    = local.common_tags
}
resource "aws_kms_key" "rds_eu" {
  provider                = aws.eu
  count                   = var.environment == "prod" ? 1 : 0
  description             = "KMS key for Reddit cross-region RDS replicas"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  tags                    = local.common_tags
}

# Private inter-region connectivity: application pods in B/C can reach the primary writer.
resource "aws_vpc_peering_connection" "west" {
  count       = var.environment == "prod" ? 1 : 0
  vpc_id      = module.region_a.vpc_id
  peer_vpc_id = module.region_b[0].vpc_id
  peer_region = var.secondary_region
  auto_accept = false
  tags        = local.common_tags
}
resource "aws_vpc_peering_connection_accepter" "west" {
  provider                  = aws.west
  count                     = var.environment == "prod" ? 1 : 0
  vpc_peering_connection_id = aws_vpc_peering_connection.west[0].id
  auto_accept               = true
  tags                      = local.common_tags
}
resource "aws_vpc_peering_connection" "eu" {
  count       = var.environment == "prod" ? 1 : 0
  vpc_id      = module.region_a.vpc_id
  peer_vpc_id = module.region_c[0].vpc_id
  peer_region = var.tertiary_region
  auto_accept = false
  tags        = local.common_tags
}
resource "aws_vpc_peering_connection_accepter" "eu" {
  provider                  = aws.eu
  count                     = var.environment == "prod" ? 1 : 0
  vpc_peering_connection_id = aws_vpc_peering_connection.eu[0].id
  auto_accept               = true
  tags                      = local.common_tags
}

resource "aws_vpc_peering_connection_options" "west_requester" {
  count                     = var.environment == "prod" ? 1 : 0
  vpc_peering_connection_id = aws_vpc_peering_connection.west[0].id
  requester {
    allow_remote_vpc_dns_resolution = true
  }
  depends_on = [aws_vpc_peering_connection_accepter.west]
}
resource "aws_vpc_peering_connection_options" "west_accepter" {
  provider                  = aws.west
  count                     = var.environment == "prod" ? 1 : 0
  vpc_peering_connection_id = aws_vpc_peering_connection.west[0].id
  accepter {
    allow_remote_vpc_dns_resolution = true
  }
  depends_on = [aws_vpc_peering_connection_accepter.west]
}
resource "aws_vpc_peering_connection_options" "eu_requester" {
  count                     = var.environment == "prod" ? 1 : 0
  vpc_peering_connection_id = aws_vpc_peering_connection.eu[0].id
  requester {
    allow_remote_vpc_dns_resolution = true
  }
  depends_on = [aws_vpc_peering_connection_accepter.eu]
}
resource "aws_vpc_peering_connection_options" "eu_accepter" {
  provider                  = aws.eu
  count                     = var.environment == "prod" ? 1 : 0
  vpc_peering_connection_id = aws_vpc_peering_connection.eu[0].id
  accepter {
    allow_remote_vpc_dns_resolution = true
  }
  depends_on = [aws_vpc_peering_connection_accepter.eu]
}
resource "aws_route" "primary_to_west" {
  count                     = var.environment == "prod" ? 3 : 0
  route_table_id            = module.region_a.private_route_table_ids[count.index]
  destination_cidr_block    = module.region_b[0].vpc_cidr
  vpc_peering_connection_id = aws_vpc_peering_connection.west[0].id
  depends_on                = [aws_vpc_peering_connection_accepter.west]
}
resource "aws_route" "west_to_primary" {
  provider                  = aws.west
  count                     = var.environment == "prod" ? 3 : 0
  route_table_id            = module.region_b[0].private_route_table_ids[count.index]
  destination_cidr_block    = module.region_a.vpc_cidr
  vpc_peering_connection_id = aws_vpc_peering_connection.west[0].id
  depends_on                = [aws_vpc_peering_connection_accepter.west]
}
resource "aws_route" "primary_to_eu" {
  count                     = var.environment == "prod" ? 3 : 0
  route_table_id            = module.region_a.private_route_table_ids[count.index]
  destination_cidr_block    = module.region_c[0].vpc_cidr
  vpc_peering_connection_id = aws_vpc_peering_connection.eu[0].id
  depends_on                = [aws_vpc_peering_connection_accepter.eu]
}
resource "aws_route" "eu_to_primary" {
  provider                  = aws.eu
  count                     = var.environment == "prod" ? 3 : 0
  route_table_id            = module.region_c[0].private_route_table_ids[count.index]
  destination_cidr_block    = module.region_a.vpc_cidr
  vpc_peering_connection_id = aws_vpc_peering_connection.eu[0].id
  depends_on                = [aws_vpc_peering_connection_accepter.eu]
}

output "post_db_endpoint" { value = aws_db_instance.post_db.address }
output "community_db_endpoint" { value = aws_db_instance.community_db.address }
output "ad_db_endpoint" { value = aws_db_instance.ad_db.address }
output "redis_primary_endpoint" { value = aws_elasticache_replication_group.cache.primary_endpoint_address }
output "redis_west_endpoint" { value = var.environment == "prod" ? aws_elasticache_replication_group.cache_west[0].primary_endpoint_address : null }
output "redis_eu_endpoint" { value = var.environment == "prod" ? aws_elasticache_replication_group.cache_eu[0].primary_endpoint_address : null }
output "post_db_west_replica" { value = var.environment == "prod" ? aws_db_instance.post_db_west[0].address : null }
output "post_db_eu_replica" { value = var.environment == "prod" ? aws_db_instance.post_db_eu[0].address : null }

output "community_db_west_replica" { value = var.environment == "prod" ? aws_db_instance.community_db_west[0].address : null }
output "community_db_eu_replica" { value = var.environment == "prod" ? aws_db_instance.community_db_eu[0].address : null }
output "ad_db_west_replica" { value = var.environment == "prod" ? aws_db_instance.ad_db_west[0].address : null }
output "ad_db_eu_replica" { value = var.environment == "prod" ? aws_db_instance.ad_db_eu[0].address : null }
