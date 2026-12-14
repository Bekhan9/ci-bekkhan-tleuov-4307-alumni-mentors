variable "p" { type = string }
variable "bucket" { type = string }
variable "days" { type = number }
resource "aws_s3_bucket" "files" {
  bucket        = var.bucket
  force_destroy = false
}
resource "aws_s3_bucket_public_access_block" "files" {
  bucket                  = aws_s3_bucket.files.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}
resource "aws_s3_bucket_server_side_encryption_configuration" "files" {
  bucket = aws_s3_bucket.files.id
  rule {
    apply_server_side_encryption_by_default { sse_algorithm = "AES256" }
  }
}
resource "aws_s3_bucket_versioning" "files" {
  bucket = aws_s3_bucket.files.id
  versioning_configuration { status = "Enabled" }
}
resource "aws_s3_bucket_lifecycle_configuration" "files" {
  bucket     = aws_s3_bucket.files.id
  depends_on = [aws_s3_bucket_versioning.files]
  rule {
    id     = "attachments"
    status = "Enabled"
    filter { prefix = "items/" }
    transition {
      days          = 30
      storage_class = "STANDARD_IA"
    }
    noncurrent_version_expiration { noncurrent_days = var.days }
  }
  rule {
    id     = "dumps"
    status = "Enabled"
    filter { prefix = "backup/" }
    expiration { days = var.days }
    noncurrent_version_expiration { noncurrent_days = 1 }
  }
}
resource "aws_ecr_repository" "app" {
  name                 = var.p
  image_tag_mutability = "IMMUTABLE"
  image_scanning_configuration { scan_on_push = true }
  encryption_configuration { encryption_type = "AES256" }
}
output "url" { value = aws_ecr_repository.app.repository_url }
output "arn" { value = aws_ecr_repository.app.arn }
