output "region" { value = var.region }
output "vpc_id" { value = aws_vpc.main.id }
output "cluster_name" { value = aws_eks_cluster.main.name }
output "ecr_api" { value = aws_ecr_repository.app["api"].repository_url }
output "ecr_web" { value = aws_ecr_repository.app["web"].repository_url }
output "ops_bucket" { value = aws_s3_bucket.ops.bucket }
output "incidents_table" { value = aws_dynamodb_table.incidents.name }
output "alerts_topic" { value = aws_sns_topic.alerts.arn }
output "jenkins_url" { value = "http://${aws_eip.jenkins.public_ip}:8080" }
output "jenkins_instance_id" { value = aws_instance.jenkins.id }
output "app_url" {
  value = length(aws_cloudfront_distribution.app) > 0 ? "https://${aws_cloudfront_distribution.app[0].domain_name}" : "(run make edge after the first deploy)"
}
output "origin_secret" {
  value     = random_password.origin_secret.result
  sensitive = true
}
