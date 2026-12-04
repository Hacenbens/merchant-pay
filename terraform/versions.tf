terraform {
  required_version = ">= 1.10" # S3-native state locking (use_lockfile)
  required_providers {
    aws     = { source = "hashicorp/aws", version = "~> 6.0" }
    random  = { source = "hashicorp/random", version = "~> 3.6" }
    archive = { source = "hashicorp/archive", version = "~> 2.7" }
  }
  # Partial configuration: bucket/key/region come from backend.hcl, written by
  # scripts/tf-bootstrap.sh (`terraform init -backend-config=backend.hcl`).
  backend "s3" {}
}

provider "aws" {
  region = var.region
  default_tags {
    tags = { Project = "merchantpay", ManagedBy = "terraform" }
  }
}

data "aws_caller_identity" "current" {}

# AWS Academy Learner Lab: IAM roles cannot be created, every service uses the existing LabRole.
data "aws_iam_role" "lab_role" {
  name = "LabRole"
}
