locals {
  iam_arn = "arn:aws:iam::${data.aws_caller_identity.current.account_id}"
}

resource "aws_s3_bucket" "prod_images" {
  bucket = "public-devine-bucket"

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_versioning" "prod_images" {
  bucket = aws_s3_bucket.prod_images.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "prod_images" {
  bucket     = aws_s3_bucket.prod_images.id
  depends_on = [aws_s3_bucket_versioning.prod_images]

  rule {
    id     = "expire-old-versions"
    status = "Enabled"
    filter {}
    noncurrent_version_expiration {
      noncurrent_days = 30
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

resource "aws_s3_bucket_public_access_block" "prod_images" {
  bucket                  = aws_s3_bucket.prod_images.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_cors_configuration" "prod_images" {
  bucket = aws_s3_bucket.prod_images.id
  cors_rule {
    allowed_headers = ["*"]
    allowed_methods = ["GET", "PUT", "POST", "DELETE", "HEAD"]
    allowed_origins = ["*"]
    expose_headers  = ["ETag"]
  }
}

resource "aws_cloudfront_origin_access_control" "prod_images" {
  name                              = "oac-public-devine-bucket"
  description                       = ""
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

resource "aws_cloudfront_distribution" "prod_images" {
  #checkov:skip=CKV_AWS_86:접근 로그를 볼 곳이 없고 로그 버킷 비용만 든다
  #checkov:skip=CKV_AWS_174:별도 도메인 없이 기본 인증서를 써서 최소 TLS 버전을 정할 수 없다
  #checkov:skip=CKV_AWS_68:WAF는 월 $5 이상이라 비용 원칙상 쓰지 않는다. 버킷은 OAC로만 읽힌다
  #checkov:skip=CKV_AWS_310:원본이 버킷 하나뿐이라 장애 조치 대상이 없다
  #checkov:skip=CKV_AWS_305:이미지 전용이라 루트 문서가 없다
  #checkov:skip=CKV_AWS_374:접속 국가를 제한할 이유가 없다
  enabled         = true
  is_ipv6_enabled = true
  http_version    = "http2"
  price_class     = "PriceClass_200"

  origin {
    origin_id                = "devine-public-bucket-origin"
    domain_name              = aws_s3_bucket.prod_images.bucket_regional_domain_name
    origin_access_control_id = aws_cloudfront_origin_access_control.prod_images.id
  }

  default_cache_behavior {
    target_origin_id       = "devine-public-bucket-origin"
    viewer_protocol_policy = "redirect-to-https"
    allowed_methods        = ["GET", "HEAD"]
    cached_methods         = ["GET", "HEAD"]
    compress               = true
    cache_policy_id        = "658327ea-f89d-4fab-a63d-7e88639e58f6" # Managed-CachingOptimized
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = true
  }

  lifecycle {
    prevent_destroy = true
  }
}

# 없어진 사용자·역할(my-app-s3-server-role, devine-admin, devine-s3-only)도 실제 정책 그대로 옮겼다. 정리는 따로 한다
resource "aws_s3_bucket_policy" "prod_images" {
  bucket = aws_s3_bucket.prod_images.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "EnforceHTTPS"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource  = [aws_s3_bucket.prod_images.arn, "${aws_s3_bucket.prod_images.arn}/*"]
        Condition = { Bool = { "aws:SecureTransport" = "false" } }
      },
      {
        Sid       = "DenyAccessExceptServerAndAdminAndCloudFront"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource  = [aws_s3_bucket.prod_images.arn, "${aws_s3_bucket.prod_images.arn}/*"]
        Condition = {
          StringNotLike = {
            "aws:PrincipalArn" = [
              "${local.iam_arn}:role/my-app-s3-server-role",
              "${local.iam_arn}:role/${aws_iam_role.svc.name}",
              "${local.iam_arn}:user/devine-heo",
              "${local.iam_arn}:user/devine-sun",
              "${local.iam_arn}:user/devine-strfunctionk",
              "${local.iam_arn}:user/devine-admin",
              "${local.iam_arn}:user/devine-s3-only",
              "${local.iam_arn}:root",
              "${local.iam_arn}:role/aws-service-role/cloudfront.amazonaws.com/AWSServiceRoleForCloudFrontLogger",
            ]
          }
          ArnNotLike = {
            "aws:SourceArn" = [
              aws_cloudfront_distribution.prod_images.arn,
              "${local.iam_arn}:user/devine-s3-only",
            ]
          }
        }
      },
      {
        Sid       = "AllowCloudFrontServicePrincipal"
        Effect    = "Allow"
        Principal = { Service = "cloudfront.amazonaws.com" }
        Action    = "s3:GetObject"
        Resource  = "${aws_s3_bucket.prod_images.arn}/*"
        Condition = { StringEquals = { "AWS:SourceArn" = aws_cloudfront_distribution.prod_images.arn } }
      },
    ]
  })
}

resource "aws_s3_bucket" "qa_images" {
  bucket = "devine-qa-images"
}

resource "aws_s3_bucket_public_access_block" "qa_images" {
  bucket                  = aws_s3_bucket.qa_images.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_cors_configuration" "qa_images" {
  bucket = aws_s3_bucket.qa_images.id
  cors_rule {
    allowed_headers = ["*"]
    allowed_methods = ["GET", "PUT", "HEAD"]
    allowed_origins = ["*"]
    expose_headers  = ["ETag"]
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "qa_images" {
  bucket = aws_s3_bucket.qa_images.id
  rule {
    id     = "abort-multipart"
    status = "Enabled"
    filter {}
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

resource "aws_cloudfront_origin_access_control" "qa_images" {
  name                              = "oac-devine-qa-images"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

resource "aws_cloudfront_distribution" "qa_images" {
  #checkov:skip=CKV_AWS_86:QA 이미지 CDN이라 접근 로그를 볼 곳이 없고 로그 버킷 비용만 든다
  #checkov:skip=CKV_AWS_174:별도 도메인 없이 기본 인증서를 써서 최소 TLS 버전을 정할 수 없다(운영 이미지 배포와 같은 구성)
  #checkov:skip=CKV_AWS_68:WAF는 월 $5 이상이라 비용 원칙상 쓰지 않는다. 버킷은 OAC로만 읽힌다
  #checkov:skip=CKV_AWS_310:원본이 버킷 하나뿐이라 장애 조치 대상이 없다
  #checkov:skip=CKV_AWS_305:이미지 전용이라 루트 문서가 없다
  #checkov:skip=CKV_AWS_374:접속 국가를 제한할 이유가 없다
  comment         = "devine QA images"
  enabled         = true
  is_ipv6_enabled = true
  http_version    = "http2"
  price_class     = "PriceClass_200"

  origin {
    origin_id                = "qa-images"
    domain_name              = aws_s3_bucket.qa_images.bucket_regional_domain_name
    origin_access_control_id = aws_cloudfront_origin_access_control.qa_images.id
  }

  default_cache_behavior {
    target_origin_id       = "qa-images"
    viewer_protocol_policy = "redirect-to-https"
    allowed_methods        = ["GET", "HEAD"]
    cached_methods         = ["GET", "HEAD"]
    compress               = true
    cache_policy_id        = "658327ea-f89d-4fab-a63d-7e88639e58f6" # Managed-CachingOptimized
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = true
  }
}

resource "aws_s3_bucket_policy" "qa_images" {
  bucket = aws_s3_bucket.qa_images.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "CloudFrontRead"
      Effect    = "Allow"
      Principal = { Service = "cloudfront.amazonaws.com" }
      Action    = "s3:GetObject"
      Resource  = "${aws_s3_bucket.qa_images.arn}/*"
      Condition = { StringEquals = { "AWS:SourceArn" = aws_cloudfront_distribution.qa_images.arn } }
    }]
  })
}

# QA 서버는 OCI에 있어 장기 키가 필요하다. 키는 Terraform state에 두지 않고 CLI로 만들어 QA Vault에 바로 넣는다
resource "aws_iam_user" "qa_images" {
  #checkov:skip=CKV_AWS_273:QA 서버가 OCI에 있어 SSO·역할을 쓸 수 없고 장기 키가 필요하다
  name = "devine-qa-images"
}

resource "aws_iam_user_policy" "qa_images" {
  #checkov:skip=CKV_AWS_40:이 권한을 쓰는 주체는 이 사용자 하나뿐이라 그룹을 두지 않는다
  name = "qa-images-put-delete"
  user = aws_iam_user.qa_images.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["s3:PutObject", "s3:DeleteObject"]
      Resource = "${aws_s3_bucket.qa_images.arn}/*"
    }]
  })
}

output "qa_images_cloudfront_domain" {
  value = aws_cloudfront_distribution.qa_images.domain_name
}
