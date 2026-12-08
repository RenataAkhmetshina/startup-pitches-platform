output "app_url" {
  value = "https://${module.alb.alb_dns_name}"
}

output "alb_dns_name" {
  value = module.alb.alb_dns_name
}

output "ecr_repository_url" {
  value = module.registry.repository_url
}

output "bucket_name" {
  value = module.storage.bucket_name
}

output "k3s_server_instance_id" {
  value = module.cluster.server_instance_id
}

output "agent_asg_name" {
  value = module.cluster.agent_asg_name
}

output "db_primary_instance_id" {
  value = module.database.primary_instance_id
}

output "db_replica_instance_id" {
  value = module.database.replica_instance_id
}

output "db_primary_ip" {
  value = module.database.primary_ip
}

output "db_replica_ip" {
  value = module.database.replica_ip
}

output "nat_instance_id" {
  value = module.nat.nat_instance_id
}

output "ssm_parameter_names" {
  description = "Names (not values) of the secrets in SSM Parameter Store"
  value       = module.secrets.parameter_names
}

output "dashboard" {
  value = "https://${var.region}.console.aws.amazon.com/cloudwatch/home?region=${var.region}#dashboards/dashboard/${module.monitoring.dashboard_name}"
}
