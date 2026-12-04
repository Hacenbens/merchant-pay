# Jenkins on EC2. AWS access (ECR push) through LabInstanceProfile: no access key anywhere.
# Cluster access through a namespaced Kubernetes token stored in Jenkins (see docs/deployment.md).
data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

resource "aws_security_group" "jenkins" {
  name        = "${var.name}-jenkins"
  description = "Jenkins UI for admins, webhooks from GitHub"
  vpc_id      = aws_vpc.main.id
}

resource "aws_vpc_security_group_ingress_rule" "jenkins_ui" {
  for_each          = toset(concat(var.admin_cidrs, var.github_hook_cidrs))
  security_group_id = aws_security_group.jenkins.id
  cidr_ipv4         = each.value
  ip_protocol       = "tcp"
  from_port         = 8080
  to_port           = 8080
  description       = contains(var.admin_cidrs, each.value) ? "admin" : "GitHub webhooks"
}

# Jenkins pulls from GitHub, Docker Hub, ghcr.io, ECR and OS mirrors, whose addresses change
# constantly; inbound is what is restricted (admins + GitHub hooks).
# trivy:ignore:AWS-0104
resource "aws_vpc_security_group_egress_rule" "jenkins_out" {
  security_group_id = aws_security_group.jenkins.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
  description       = "GitHub, ECR, package mirrors, EKS API"
}

resource "aws_instance" "jenkins" {
  ami                    = data.aws_ssm_parameter.al2023.value
  instance_type          = var.jenkins_instance_type
  subnet_id              = aws_subnet.public[0].id
  vpc_security_group_ids = [aws_security_group.jenkins.id]
  iam_instance_profile   = var.lab_instance_profile
  user_data = templatefile("${path.module}/templates/jenkins-user-data.sh.tftpl", {
    kube_minor = var.eks_version
    region     = var.region
  })
  user_data_replace_on_change = true

  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }
  root_block_device {
    volume_size = 30
    volume_type = "gp3"
    encrypted   = true
  }
  tags = { Name = "${var.name}-jenkins" }
  # No SSH port: use Session Manager (aws ssm start-session --target <instance id>).
}

# Stable address: the GitHub webhook URL survives an instance stop/start.
resource "aws_eip" "jenkins" {
  instance = aws_instance.jenkins.id
  domain   = "vpc"
  tags     = { Name = "${var.name}-jenkins" }
}
