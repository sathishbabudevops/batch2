variable "participant_name" {
  description = "Your participant name (lowercase, no spaces)"
  type        = string
}

variable "aws_region" {
  description = "AWS region for deployment"
  type        = string
  default     = "us-east-1"
}
