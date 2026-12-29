variable "aws_region" {
  description = "AWS region for every resource in this module."
  type        = string
  default     = "us-east-1"
}

variable "name_prefix" {
  description = "Prefix for the Name tags of the VPC, subnet, security group and instance."
  type        = string
  default     = "intern-task"
}

variable "vpc_cidr" {
  description = "CIDR block of the VPC."
  type        = string
  default     = "10.0.0.0/16"
}

variable "public_subnet_cidr" {
  description = "CIDR block of the single public subnet. Must sit inside vpc_cidr."
  type        = string
  default     = "10.0.1.0/24"
}

variable "ami_id" {
  description = "AMI for the instance. Defaults to Ubuntu 24.04 LTS (Noble, amd64, us-east-1, published 2026-12-18). Nothing is launched when this module is only planned, so this is a plausible default rather than a lookup."
  type        = string
  default     = "ami-0bc61800db4b2b4d5"
}

variable "instance_type" {
  description = "Instance type. t3.micro is enough for one Python container."
  type        = string
  default     = "t3.micro"
}

variable "app_port" {
  description = "Port intern-task-app listens on. Must match the Dockerfile's EXPOSE/PORT (5000)."
  type        = number
  default     = 5000

  validation {
    condition     = var.app_port > 0 && var.app_port <= 65535
    error_message = "app_port must be a valid TCP port (1-65535)."
  }
}

variable "ssh_cidr" {
  description = "The one CIDR allowed to reach SSH (22), e.g. \"203.0.113.10/32\". Required on purpose: there is no sensible default for somebody else's IP, and a default of 0.0.0.0/0 would quietly open SSH to the internet."
  type        = string

  validation {
    condition     = can(cidrnetmask(var.ssh_cidr))
    error_message = "ssh_cidr must be a CIDR block, for example 203.0.113.10/32."
  }

  validation {
    condition     = var.ssh_cidr != "0.0.0.0/0"
    error_message = "ssh_cidr must not be 0.0.0.0/0 - SSH is not exposed to the whole internet."
  }
}

variable "key_name" {
  description = "Optional existing EC2 key pair for SSH. Null means no key is attached; the instance still boots and runs the app."
  type        = string
  default     = null
}
