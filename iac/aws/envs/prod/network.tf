resource "aws_vpc" "prod" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = "devine-vpc-prod" }

  lifecycle {
    prevent_destroy = true
    # IPv6 대역은 aws_vpc_ipv6_cidr_block_association.prod가 관리한다
    ignore_changes = [assign_generated_ipv6_cidr_block, ipv6_cidr_block]
  }
}

resource "aws_internet_gateway" "prod" {
  vpc_id = aws_vpc.prod.id
  tags   = { Name = "devine-igw-prod" }

  lifecycle {
    prevent_destroy = true
  }
}

locals {
  subnets = {
    public_a      = { az = "a", cidr = "10.0.1.0/24", name = "devine-public-a-prod", public = true }
    public_c      = { az = "c", cidr = "10.0.2.0/24", name = "devine-public-c-prod", public = true }
    private_app_a = { az = "a", cidr = "10.0.10.0/24", name = "devine-private-app-a-prod", public = false }
    private_app_c = { az = "c", cidr = "10.0.20.0/24", name = "devine-private-app-c-prod", public = false }
    private_db_a  = { az = "a", cidr = "10.0.30.0/24", name = "devine-private-db-a-prod", public = false }
    private_db_c  = { az = "c", cidr = "10.0.31.0/24", name = "devine-private-db-c-prod", public = false }
  }
}

resource "aws_subnet" "prod" {
  #checkov:skip=CKV_AWS_130:NAT 비용을 쓰지 않으려고 svc를 공인 IP가 있는 서브넷에 둔다. 인바운드는 보안 그룹이 80·443만 연다
  for_each                = local.subnets
  vpc_id                  = aws_vpc.prod.id
  availability_zone       = "${var.region}${each.value.az}"
  cidr_block              = each.value.cidr
  map_public_ip_on_launch = each.value.public
  tags                    = { Name = each.value.name }

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.prod.id
  tags   = { Name = "devine-public-rt-prod" }

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.prod.id
  }

  lifecycle {
    prevent_destroy = true
  }
}

# 바깥으로 나가는 경로가 없다. S3 게이트웨이 엔드포인트 연결은 db_dump.tf에 있다
# route를 아예 적지 않으면 콘솔에서 추가한 경로가 plan에 나오지 않는다
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.prod.id
  route  = []
  tags   = { Name = "devine-private-rt-prod" }

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_route_table_association" "prod" {
  for_each       = local.subnets
  subnet_id      = aws_subnet.prod[each.key].id
  route_table_id = each.value.public ? aws_route_table.public.id : aws_route_table.private.id

  lifecycle {
    prevent_destroy = true
  }
}

# 보안 그룹 이름은 CloudFormation이 붙인 것이고 바꾸면 그룹이 새로 만들어지므로 name을 적지 않는다
resource "aws_security_group" "app" {
  #checkov:skip=CKV_AWS_23:기본 아웃바운드 규칙에 설명이 없다. 설명만 넣어도 운영 규칙을 다시 만들게 되어 그대로 가져온다
  #checkov:skip=CKV_AWS_260:80은 https로 돌려보내기와 certbot 발급에 쓴다
  #checkov:skip=CKV_AWS_382:apt, Docker Hub, 외부 API로 나가야 한다
  description = "App servers - HTTP/HTTPS inbound, internal 8080"
  vpc_id      = aws_vpc.prod.id
  tags        = { Name = "devine-app-sg-prod" }

  ingress {
    description = "HTTP from internet"
    protocol    = "tcp"
    from_port   = 80
    to_port     = 80
    cidr_blocks = ["0.0.0.0/0"]
  }
  ingress {
    description = "HTTPS from internet"
    protocol    = "tcp"
    from_port   = 443
    to_port     = 443
    cidr_blocks = ["0.0.0.0/0"]
  }
  ingress {
    description = "Internal app communication"
    protocol    = "tcp"
    from_port   = 8080
    to_port     = 8080
    self        = true
  }
  egress {
    protocol         = "-1"
    from_port        = 0
    to_port          = 0
    cidr_blocks      = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
  }

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_security_group" "db" {
  #checkov:skip=CKV_AWS_23:기본 아웃바운드 규칙에 설명이 없다. 설명만 넣어도 운영 규칙을 다시 만들게 되어 그대로 가져온다
  #checkov:skip=CKV_AWS_382:서브넷에 바깥 경로가 없어 S3 엔드포인트로만 나간다
  description = "DB server - access only from App SG"
  vpc_id      = aws_vpc.prod.id
  tags        = { Name = "devine-db-sg-prod" }

  ingress {
    description     = "PostgreSQL from App SG"
    protocol        = "tcp"
    from_port       = 5432
    to_port         = 5432
    security_groups = [aws_security_group.app.id]
  }
  ingress {
    description     = "Redis from App SG"
    protocol        = "tcp"
    from_port       = 6379
    to_port         = 6379
    security_groups = [aws_security_group.app.id]
  }
  ingress {
    description     = "SSH from bastion (App SG)"
    protocol        = "tcp"
    from_port       = 22
    to_port         = 22
    security_groups = [aws_security_group.app.id]
  }
  egress {
    protocol         = "-1"
    from_port        = 0
    to_port          = 0
    cidr_blocks      = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
  }

  lifecycle {
    prevent_destroy = true
  }
}

# api.devine.kr이 가리키는 주소. 서버 연결은 svc를 바꿀 때(D10) 함께 가져온다
resource "aws_eip" "svc" {
  domain = "vpc"
  tags   = { Name = "devine-prod-eip" }

  lifecycle {
    prevent_destroy = true
  }
}
