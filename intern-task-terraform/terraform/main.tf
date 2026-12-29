locals {
  name = var.name_prefix

  tags = {
    Project   = var.name_prefix
    Component = "intern-task-app"
  }

  # The instance builds intern-task-app's own Dockerfile against its own
  # app.py. Both are embedded here, base64-encoded, straight from the files in
  # ../intern-task-app - so the box runs the same image the other task builds,
  # and there is exactly one copy of the source in the repo.
  dockerfile_b64 = filebase64("${path.module}/../../intern-task-app/Dockerfile")
  app_py_b64     = filebase64("${path.module}/../../intern-task-app/app/app.py")

  user_data = templatefile("${path.module}/templates/user_data.sh.tpl", {
    app_port       = var.app_port
    ssh_cidr       = var.ssh_cidr
    dockerfile_b64 = local.dockerfile_b64
    app_py_b64     = local.app_py_b64
  })
}

# ---------------------------------------------------------------------------
# Networking: a VPC, one subnet, and the three pieces that make the subnet
# actually public (internet gateway, default route, route table association).
# A CIDR block on its own is not "public" - without the IGW and the 0.0.0.0/0
# route, the instance would get a public IP and still be unreachable.
# ---------------------------------------------------------------------------
resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = merge(local.tags, { Name = "${local.name}-vpc" })
}

resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.this.id
  cidr_block              = var.public_subnet_cidr
  availability_zone       = "${var.aws_region}a"
  map_public_ip_on_launch = true

  tags = merge(local.tags, { Name = "${local.name}-public" })
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id

  tags = merge(local.tags, { Name = "${local.name}-igw" })
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id

  tags = merge(local.tags, { Name = "${local.name}-public" })
}

resource "aws_route" "default_ipv4" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.this.id
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

# ---------------------------------------------------------------------------
# Security group: least privilege, nothing else.
#   22        <- one CIDR, from a required variable (never 0.0.0.0/0)
#   app_port  <- 0.0.0.0/0, the only thing the world may reach
# Egress is unrestricted so the first-boot bootstrap can apt-get and
# docker pull its base image.
# ---------------------------------------------------------------------------
resource "aws_security_group" "instance" {
  name        = "${local.name}-instance"
  description = "intern-task-app: SSH from the operator CIDR, app port from anywhere, nothing else"
  vpc_id      = aws_vpc.this.id

  tags = merge(local.tags, { Name = "${local.name}-instance" })
}

resource "aws_vpc_security_group_ingress_rule" "ssh" {
  security_group_id = aws_security_group.instance.id
  description       = "SSH from the operator CIDR only"
  cidr_ipv4         = var.ssh_cidr
  ip_protocol       = "tcp"
  from_port         = 22
  to_port           = 22
}

resource "aws_vpc_security_group_ingress_rule" "app" {
  security_group_id = aws_security_group.instance.id
  description       = "intern-task-app on its own port, the only port open to the internet"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = var.app_port
  to_port           = var.app_port
}

resource "aws_vpc_security_group_egress_rule" "all" {
  security_group_id = aws_security_group.instance.id
  description       = "All outbound, needed for the first-boot apt/docker pull"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

# ---------------------------------------------------------------------------
# The instance. Everything it needs to become a running app is in user_data.
#
# user_data_replace_on_change = false is the fix for "changing user_data wants
# to destroy the instance". AWS cannot push new user_data into a running
# instance - cloud-init only runs at first boot - so replacing the instance
# would be a destructive no-op for the running service. With this argument the
# provider updates the attribute in place and leaves the instance alone. The
# alternative, lifecycle { ignore_changes = [user_data] }, hides the change
# from the plan entirely; this keeps it visible, which is what you want when
# the box is running older bootstrap code than the repo says.
# ---------------------------------------------------------------------------
resource "aws_instance" "app" {
  ami                         = var.ami_id
  instance_type               = var.instance_type
  subnet_id                   = aws_subnet.public.id
  vpc_security_group_ids      = [aws_security_group.instance.id]
  associate_public_ip_address = true
  key_name                    = var.key_name

  user_data                   = local.user_data
  user_data_replace_on_change = false

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required" # IMDSv2 only
  }

  root_block_device {
    volume_size = 8
    volume_type = "gp3"
    encrypted   = true
  }

  tags = merge(local.tags, { Name = "${local.name}-app" })

  depends_on = [aws_route_table_association.public]
}
