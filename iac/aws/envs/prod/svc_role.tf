# svc 인스턴스 역할. 설정·로그·지표 권한은 params.tf, logs.tf, alarms.tf에서 붙인다
# 역할에 남아 있는 devine-private-bucket-policy는 쓰지 않는 버킷용이라 가져오지 않았다. 버킷과 함께 지운다
resource "aws_iam_role" "svc" {
  name        = "devine-s3-role"
  description = "Allows EC2 instances to call AWS services on your behalf."
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_iam_instance_profile" "svc" {
  name = "devine-s3-role"
  role = aws_iam_role.svc.name

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_iam_policy" "svc_images" {
  name = "devine-public-bucket-policy"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["s3:PutObject", "s3:GetObject", "s3:DeleteObject"]
      Resource = "${aws_s3_bucket.prod_images.arn}/*"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "svc" {
  for_each = {
    images       = aws_iam_policy.svc_images.arn
    s3_read_only = "arn:aws:iam::aws:policy/AmazonS3ReadOnlyAccess"
    ssm          = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
  }
  role       = aws_iam_role.svc.name
  policy_arn = each.value
}
