output "elastic_ip" {
  description = "Point the mdm.manateebingo.com A record here at cutover (Cloudflare: DNS only, grey cloud)."
  value       = aws_eip.mdm.public_ip
}

output "instance_id" {
  description = "For aws ssm start-session --target <id>."
  value       = aws_instance.mdm.id
}

output "bucket" {
  description = "Config, nightly pg_dump and migration bundle bucket."
  value       = aws_s3_bucket.this.id
}

output "ssm_session_command" {
  value = "aws ssm start-session --region ${var.region} --target ${aws_instance.mdm.id}"
}
