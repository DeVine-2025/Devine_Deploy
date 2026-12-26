# 예전 CloudFormation 리소스를 한 번만 가져온다. apply가 끝나면 이 파일을 지운다
# 공개 레포라 ID는 로컬 import.auto.tfvars(git 제외)에 둔다. 값이 없으면 plan이 멈춰 같은 리소스를 새로 만들지 않는다
variable "import_ids" {
  type = object({
    vpc            = string
    igw            = string
    subnets        = map(string)
    public_rt      = string
    private_rt     = string
    app_sg         = string
    db_sg          = string
    eip            = string
    images_cdn     = string
    images_cdn_oac = string
  })
}

import {
  to = aws_vpc.prod
  id = var.import_ids.vpc
}
import {
  to = aws_internet_gateway.prod
  id = var.import_ids.igw
}
import {
  for_each = local.subnets
  to       = aws_subnet.prod[each.key]
  id       = var.import_ids.subnets[each.key]
}
import {
  to = aws_route_table.public
  id = var.import_ids.public_rt
}
import {
  to = aws_route_table.private
  id = var.import_ids.private_rt
}
import {
  for_each = local.subnets
  to       = aws_route_table_association.prod[each.key]
  id       = "${var.import_ids.subnets[each.key]}/${each.value.public ? var.import_ids.public_rt : var.import_ids.private_rt}"
}
import {
  to = aws_security_group.app
  id = var.import_ids.app_sg
}
import {
  to = aws_security_group.db
  id = var.import_ids.db_sg
}
import {
  to = aws_eip.svc
  id = var.import_ids.eip
}
import {
  to = aws_iam_role.svc
  id = "devine-s3-role"
}
import {
  to = aws_iam_instance_profile.svc
  id = "devine-s3-role"
}
import {
  to = aws_iam_policy.svc_images
  id = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:policy/devine-public-bucket-policy"
}
import {
  for_each = {
    images       = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:policy/devine-public-bucket-policy"
    s3_read_only = "arn:aws:iam::aws:policy/AmazonS3ReadOnlyAccess"
    ssm          = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
  }
  to = aws_iam_role_policy_attachment.svc[each.key]
  id = "devine-s3-role/${each.value}"
}
import {
  to = aws_s3_bucket.prod_images
  id = "public-devine-bucket"
}
import {
  to = aws_s3_bucket_public_access_block.prod_images
  id = "public-devine-bucket"
}
import {
  to = aws_s3_bucket_policy.prod_images
  id = "public-devine-bucket"
}
import {
  to = aws_s3_bucket_cors_configuration.prod_images
  id = "public-devine-bucket"
}
import {
  to = aws_cloudfront_origin_access_control.prod_images
  id = var.import_ids.images_cdn_oac
}
import {
  to = aws_cloudfront_distribution.prod_images
  id = var.import_ids.images_cdn
}
