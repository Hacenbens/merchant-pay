# CloudWatch alarm on the EKS nodes' CPU -> SNS -> Lambda (LabRole) -> DynamoDB + S3 report.
# Not encrypted with a KMS key: CloudWatch alarms cannot publish to a topic encrypted with the
# AWS-managed SNS key, and the Learner Lab cannot grant a customer key's policy to CloudWatch.
# trivy:ignore:AWS-0095
resource "aws_sns_topic" "alerts" {
  name = "${var.name}-alerts"
}

resource "aws_sns_topic_subscription" "email" {
  count     = var.alert_email == "" ? 0 : 1
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

data "archive_file" "incident_handler" {
  type        = "zip"
  source_file = "${path.module}/../ops/lambda/incident_handler/handler.py"
  output_path = "${path.module}/.build/incident_handler.zip"
}

resource "aws_cloudwatch_log_group" "incident_handler" {
  name              = "/aws/lambda/${var.name}-incident-handler"
  retention_in_days = 14
}

resource "aws_lambda_function" "incident_handler" {
  function_name    = "${var.name}-incident-handler"
  role             = data.aws_iam_role.lab_role.arn
  runtime          = "python3.12"
  handler          = "handler.lambda_handler"
  filename         = data.archive_file.incident_handler.output_path
  source_code_hash = data.archive_file.incident_handler.output_base64sha256
  timeout          = 15
  memory_size      = 128
  environment {
    variables = {
      TABLE_NAME = aws_dynamodb_table.incidents.name
      BUCKET     = aws_s3_bucket.ops.bucket
    }
  }
  depends_on = [aws_cloudwatch_log_group.incident_handler]
}

resource "aws_lambda_permission" "from_sns" {
  statement_id  = "AllowSNS"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.incident_handler.function_name
  principal     = "sns.amazonaws.com"
  source_arn    = aws_sns_topic.alerts.arn
}

resource "aws_sns_topic_subscription" "incident_handler" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "lambda"
  endpoint  = aws_lambda_function.incident_handler.arn
}

resource "aws_cloudwatch_metric_alarm" "nodes_cpu" {
  alarm_name          = "${var.name}-nodes-cpu-high"
  alarm_description   = "Average CPU of the EKS worker nodes above 75% for 10 minutes"
  namespace           = "AWS/EC2"
  metric_name         = "CPUUtilization"
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 2
  threshold           = 75
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  dimensions = {
    AutoScalingGroupName = aws_eks_node_group.workers.resources[0].autoscaling_groups[0].name
  }
  alarm_actions = [aws_sns_topic.alerts.arn]
  ok_actions    = [aws_sns_topic.alerts.arn]
}
