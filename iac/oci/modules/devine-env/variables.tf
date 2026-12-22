variable "env" {
  type = string
  validation {
    condition     = contains(["qa", "prod"], var.env)
    error_message = "env는 qa 또는 prod."
  }
}

variable "tenancy_ocid" { type = string }
variable "compartment_id" { type = string }
variable "region" { type = string }
variable "availability_domain" { type = string }

variable "domain" { type = string }

variable "vcn_cidr" {
  type    = string
  default = "10.2.0.0/16"
}
variable "public_subnet_cidr" {
  type    = string
  default = "10.2.0.0/24"
}
variable "private_subnet_cidr" {
  type    = string
  default = "10.2.1.0/24"
}
# NLB 백엔드를 인스턴스보다 먼저 만들 수 있게 사설 IP를 고정한다
variable "svc_private_ip" {
  type    = string
  default = "10.2.1.10"
}
variable "db_private_ip" {
  type    = string
  default = "10.2.1.20"
}

# 무료 A1 한도(2 OCPU/12GB)를 옛 QA가 쓰는 동안은 false로 두고 네트워크·NLB·Vault만 먼저 만든다
variable "create_instances" {
  type    = bool
  default = false
}

variable "instance_ocpus" {
  type    = number
  default = 1
}
variable "instance_memory_gbs" {
  type    = number
  default = 6
}
variable "boot_volume_size_gb" {
  type    = number
  default = 50
}
variable "db_data_volume_size_gb" {
  type    = number
  default = 50
}
variable "swap_size_gb" {
  type    = number
  default = 2
}

variable "ssh_public_key" { type = string }

variable "deploy_ssh_public_key" {
  type        = string
  description = "CI가 svc deployer로 접속할 때 쓰는 공개키(고정 명령으로 등록)"
}

variable "ci_api_public_key" {
  type        = string
  description = "CI OCI 사용자 API 키(PEM 공개키)"
}

variable "bastion_client_cidrs" {
  type    = list(string)
  default = ["0.0.0.0/0"]
}

variable "backup_retention_days" {
  type    = number
  default = 8
}

variable "alert_email" {
  type        = string
  default     = ""
  description = "알림 주제 구독·예산 알림을 받을 메일. 비우면 구독 없이 주제·알람만 만든다"
}

variable "budget_amount" {
  type    = number
  default = 1
}

variable "developer_group" {
  type        = string
  default     = ""
  description = "사람용 Bastion 세션을 만들 수 있는 그룹. 비우면 정책을 만들지 않는다"
}
