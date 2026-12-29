output "instance_public_ip" {
  description = "Public IP of the instance running intern-task-app."
  value       = aws_instance.app.public_ip
}

output "app_port" {
  description = "Port intern-task-app listens on (matches the Dockerfile)."
  value       = var.app_port
}

output "app_url" {
  description = "Convenience URL for the running app."
  value       = "http://${aws_instance.app.public_ip}:${var.app_port}"
}

output "ssh_command" {
  description = "SSH as the non-root operator user created by user_data (only works if key_name was set)."
  value       = "ssh intern@${aws_instance.app.public_ip}"
}
