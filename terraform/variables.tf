variable "region" {
  type    = string
  default = "us-east-1"
}

variable "name" {
  description = "Prefix of every resource name"
  type        = string
  default     = "merchantpay"
}

variable "admin_cidrs" {
  description = "Who may reach the EKS API and Jenkins: your public IP as x.x.x.x/32 (make sets it)"
  type        = list(string)
  validation {
    condition     = !contains(var.admin_cidrs, "0.0.0.0/0")
    error_message = "Do not open the cluster API and Jenkins to the whole internet."
  }
}

variable "github_hook_cidrs" {
  description = "GitHub webhook source ranges (the 'hooks' list of https://api.github.com/meta)"
  type        = list(string)
  default     = ["192.30.252.0/22", "185.199.108.0/22", "140.82.112.0/20", "143.55.64.0/20"]
}

variable "eks_version" {
  description = "Kubernetes version (check: aws eks describe-cluster-versions --default-only)"
  type        = string
  default     = "1.37"
}

variable "node_instance_type" {
  type    = string
  default = "t3.medium"
}

variable "jenkins_instance_type" {
  description = "t3.small in the course brief; t3.medium avoids running out of memory during Docker builds"
  type        = string
  default     = "t3.medium"
}

variable "lab_instance_profile" {
  description = "The Learner Lab's instance profile wrapping LabRole"
  type        = string
  default     = "LabInstanceProfile"
}

variable "origin_domain" {
  description = "Hostname of the web Service's load balancer. Empty = no CloudFront yet (make edge sets it)"
  type        = string
  default     = ""
}

variable "alert_email" {
  description = "Optional: also email CloudWatch alarms here (confirm the subscription email)"
  type        = string
  default     = ""
}
