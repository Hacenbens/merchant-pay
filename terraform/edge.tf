# HTTPS for the app: an API Gateway HTTP API in front of the web Service's load balancer.
# (CloudFront is not available in the Learner Lab.) The endpoint
# https://<id>.execute-api.<region>.amazonaws.com has an AWS certificate, so no domain is needed.
#
# The load balancer is created by Kubernetes, so its hostname is only known after the first
# deploy: `make edge` passes it as origin_domain. Until then nothing here is created.
#
# On every request API Gateway OVERWRITES two headers (a client cannot set them itself):
#   X-Origin-Verify   the secret below; nginx refuses requests without it, so the load balancer
#                     cannot be used to go around the gateway (and its throttling)
#   X-Viewer-Address  the real client IP, used by the API's login throttle
resource "random_password" "origin_secret" {
  length  = 48
  special = false
}

locals {
  edge_enabled = var.origin_domain != ""
}

resource "aws_apigatewayv2_api" "app" {
  count         = local.edge_enabled ? 1 : 0
  name          = "${var.name}-edge"
  protocol_type = "HTTP"
  description   = "HTTPS entry point: forwards everything to the web load balancer"
}

resource "aws_apigatewayv2_integration" "web" {
  count              = local.edge_enabled ? 1 : 0
  api_id             = aws_apigatewayv2_api.app[0].id
  integration_type   = "HTTP_PROXY"
  integration_method = "ANY"
  # Plain HTTP to the load balancer: it has no certificate (no domain). See docs/deployment.md.
  integration_uri        = "http://${var.origin_domain}"
  timeout_milliseconds   = 29000
  payload_format_version = "1.0"
  request_parameters = {
    "overwrite:path"                    = "$request.path" # keep the path (query string is kept as is)
    "overwrite:header.X-Origin-Verify"  = random_password.origin_secret.result
    "overwrite:header.X-Viewer-Address" = "$context.identity.sourceIp"
  }
}

# One catch-all route: the app shell, its assets and /api/* all go to nginx.
resource "aws_apigatewayv2_route" "all" {
  count     = local.edge_enabled ? 1 : 0
  api_id    = aws_apigatewayv2_api.app[0].id
  route_key = "$default"
  target    = "integrations/${aws_apigatewayv2_integration.web[0].id}"
}

resource "aws_cloudwatch_log_group" "edge" {
  count             = local.edge_enabled ? 1 : 0
  name              = "/aws/apigateway/${var.name}-edge"
  retention_in_days = 7
}

resource "aws_apigatewayv2_stage" "default" {
  count       = local.edge_enabled ? 1 : 0
  api_id      = aws_apigatewayv2_api.app[0].id
  name        = "$default"
  auto_deploy = true

  # First line of defence against floods: beyond this, the gateway answers 429 itself.
  default_route_settings {
    throttling_rate_limit  = 100
    throttling_burst_limit = 200
  }

  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.edge[0].arn
    format = jsonencode({
      requestId = "$context.requestId", ip = "$context.identity.sourceIp",
      method    = "$context.httpMethod", path = "$context.path", status = "$context.status",
      latencyMs = "$context.responseLatency", upstreamMs = "$context.integrationLatency",
      error     = "$context.integrationErrorMessage"
    })
  }
}
