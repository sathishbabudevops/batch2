output "app_instance_id" {
  value       = aws_instance.app.id
  description = "Instance ID of the app server"
}

output "app_private_ip" {
  value       = aws_instance.app.private_ip
  description = "Private IP of the app server"
}

output "db_instance_id" {
  value       = aws_instance.db.id
  description = "Instance ID of the database server"
}

output "db_private_ip" {
  value       = aws_instance.db.private_ip
  description = "Private IP of the database server"
}

output "win_instance_id" {
  value       = aws_instance.win.id
  description = "Instance ID of the Windows server"
}

output "win_private_ip" {
  value       = aws_instance.win.private_ip
  description = "Private IP of the Windows server"
}

output "vpc_id" {
  value       = aws_vpc.lab.id
  description = "VPC ID"
}

output "s3_bucket_name" {
  value       = aws_s3_bucket.lab.id
  description = "S3 bucket name for diagnostics and storage"
}

output "cloudwatch_log_group" {
  value       = aws_cloudwatch_log_group.lab.name
  description = "CloudWatch log group for instance diagnostics"
}

output "nat_gateway_ip" {
  value       = aws_eip.nat.public_ip
  description = "Elastic IP of NAT Gateway (outbound internet access)"
}

output "instance_connect_info" {
  value       = <<-EOT
    # EC2 Instance Connect Information
    # Connect via AWS Console > EC2 > Instances > Select Instance > EC2 Instance Connect tab
    # Or use AWS CLI:
    # aws ec2-instance-connect send-ssh-public-key --instance-id <instance-id> --instance-os-user ec2-user --ssh-public-key-file ~/.ssh/id_rsa.pub --region us-east-1
    # For Windows, use Systems Manager Session Manager: aws ssm start-session --target <instance-id>
  EOT
  description = "Instructions for connecting to instances"
}
