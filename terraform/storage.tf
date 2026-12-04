# One private bucket for operations: Postgres backups (14 days) and incident reports (90 days).
#
# The bucket itself is created by scripts/tf-bootstrap.sh, not here: the Learner Lab forbids
# s3:GetBucketObjectLockConfiguration, which the aws_s3_bucket resource reads on every plan
# (so every plan, destroy included, would fail). Its settings below use other API calls.
# Side effect: the bucket survives `make destroy`, so backups outlive a lab session.
locals {
  ops_bucket = "${var.name}-ops-${data.aws_caller_identity.current.account_id}"
}

resource "aws_s3_bucket_public_access_block" "ops" {
  bucket                  = local.ops_bucket
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "ops" {
  bucket = local.ops_bucket
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# trivy:ignore:AWS-0132 -- SSE-S3 (AES-256) is enough for backups of synthetic demo data
resource "aws_s3_bucket_server_side_encryption_configuration" "ops" {
  bucket = local.ops_bucket
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "ops" {
  bucket = local.ops_bucket
  rule {
    id     = "postgres-backups"
    status = "Enabled"
    filter {
      prefix = "postgres/"
    }
    expiration {
      days = 14
    }
  }
  rule {
    id     = "incident-reports"
    status = "Enabled"
    filter {
      prefix = "incidents/"
    }
    expiration {
      days = 90
    }
  }
}

resource "aws_dynamodb_table" "incidents" {
  name         = "${var.name}-incidents"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "id"
  attribute {
    name = "id"
    type = "S"
  }
  ttl {
    attribute_name = "expires_at"
    enabled        = true
  }
}
