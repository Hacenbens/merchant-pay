# HTTPS for the app: CloudFront in front of the web Service's load balancer (created by
# Kubernetes, so its hostname is only known after the first deploy: `make edge` passes it).
# The secret below is added by CloudFront to every request; nginx refuses requests without it.
resource "random_password" "origin_secret" {
  length  = 48
  special = false
}

data "aws_cloudfront_cache_policy" "disabled" {
  name = "Managed-CachingDisabled"
}

data "aws_cloudfront_cache_policy" "optimized" {
  name = "Managed-CachingOptimized"
}

# Forwards cookies, query strings and CloudFront-Viewer-Address (the real client IP).
data "aws_cloudfront_origin_request_policy" "all_viewer" {
  name = "Managed-AllViewerAndCloudFrontHeaders-2022-06"
}

resource "aws_cloudfront_distribution" "app" {
  count           = var.origin_domain == "" ? 0 : 1
  enabled         = true
  comment         = "${var.name} web app"
  price_class     = "PriceClass_100" # North America + Europe edges (Europe serves Algeria)
  http_version    = "http2and3"
  is_ipv6_enabled = true

  origin {
    origin_id   = "web-lb"
    domain_name = var.origin_domain
    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "http-only" # the load balancer has no certificate (no domain)
      origin_ssl_protocols   = ["TLSv1.2"]
    }
    custom_header {
      name  = "X-Origin-Verify"
      value = random_password.origin_secret.result
    }
  }

  # App shell and API: never cached at the edge (per-user data, and deploys show at once).
  default_cache_behavior {
    target_origin_id         = "web-lb"
    viewer_protocol_policy   = "redirect-to-https"
    allowed_methods          = ["GET", "HEAD", "OPTIONS", "PUT", "POST", "PATCH", "DELETE"]
    cached_methods           = ["GET", "HEAD"]
    compress                 = true
    cache_policy_id          = data.aws_cloudfront_cache_policy.disabled.id
    origin_request_policy_id = data.aws_cloudfront_origin_request_policy.all_viewer.id
  }

  # Hashed static assets: cached at the edge (file names change on every build).
  ordered_cache_behavior {
    path_pattern           = "/assets/*"
    target_origin_id       = "web-lb"
    viewer_protocol_policy = "redirect-to-https"
    allowed_methods        = ["GET", "HEAD"]
    cached_methods         = ["GET", "HEAD"]
    compress               = true
    cache_policy_id        = data.aws_cloudfront_cache_policy.optimized.id
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }
  viewer_certificate {
    cloudfront_default_certificate = true
  }
}
