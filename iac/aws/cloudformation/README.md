# DeVine IaC - CloudFormation Nested Stack

## 구조

| 스택 | 파일 | 설명 |
|------|------|------|
| main | `main.yaml` | 루트 스택, 전체 파라미터 관리 |
| network | `network.yaml` | VPC, Subnet, IGW, Route Table |
| security | `security.yaml` | Security Group |
| iam | `iam.yaml` | Role, Instance Profile, IAM User |
| compute | `compute.yaml` | EC2 인스턴스, EIP |
| services | `services.yaml` | S3, CloudFront, Route53, CloudWatch |

## 배포 전 선행 작업

1. **EC2 KeyPair 생성** — AWS 콘솔에서 `devine-key` 생성 후 `.pem` 저장
2. **S3 버킷 수동 생성** — `devine-private-bucket` (Nested Stack 템플릿 업로드용)
3. **템플릿 및 스크립트 S3 업로드**
   ```bash
   aws s3 sync iac/aws/cloudformation/ s3://devine-private-bucket/cloudformation/
   aws s3 cp iac/aws/scripts/setup-prod.sh s3://devine-private-bucket/scripts/setup-prod.sh
   aws s3 cp iac/aws/scripts/setup-db.sh   s3://devine-private-bucket/scripts/setup-db.sh
   ```
4. **앱 설정 파일 업로드** — `config/` 하위 `.env`, `docker-compose.yml`, nginx 설정 등

## 배포

> **⚠️ 반드시 changeset 먼저 확인할 것**
> 루트 스택 배포는 `TemplateBaseUrl` 등 파라미터 변경이 모든 nested stack에 연쇄적으로 영향을 줄 수 있다.
> `compute.yaml`이 업데이트되면 **ProdInstance가 stop/start** 된다 — 서비스 중단 발생.
> 실행 전 반드시 changeset으로 영향 범위를 확인한 후 진행할 것.

### 1단계 — changeset 생성 (실행 안 함)

```bash
aws s3 sync iac/aws/cloudformation/ s3://private-devine-bucket/cloudformation/ --profile devine-new

aws cloudformation deploy \
  --template-file iac/aws/cloudformation/main.yaml \
  --stack-name devine-prod \
  --capabilities CAPABILITY_NAMED_IAM \
  --region ap-northeast-2 \
  --profile devine-new \
  --no-execute-changeset
```

### 2단계 — 영향 범위 확인

```bash
# changeset 이름 확인
aws cloudformation list-change-sets \
  --stack-name devine-prod \
  --profile devine-new --region ap-northeast-2 \
  --query 'Summaries[0].ChangeSetName' --output text

# 변경 리소스 확인 (ProdInstance가 포함되면 서비스 중단)
aws cloudformation describe-change-set \
  --stack-name devine-prod \
  --change-set-name <위에서 나온 이름> \
  --profile devine-new --region ap-northeast-2 \
  --query 'Changes[].{Action:ResourceChange.Action,Resource:ResourceChange.LogicalResourceId,Replace:ResourceChange.Replacement}' \
  --output table
```

### 3단계 — 실행

```bash
aws cloudformation execute-change-set \
  --stack-name devine-prod \
  --change-set-name <changeset 이름> \
  --profile devine-new --region ap-northeast-2
```

## EC2 초기화 (자동)

현재 **Nginx + 앱 서버(API / Realtime / AI)가 단일 인스턴스(ProdInstance)에 함께 구성**되어 있습니다.

`compute.yaml`의 `UserData`가 인스턴스 최초 부팅 시 S3에서 `setup-prod.sh`를 내려받아 자동 실행합니다.
초기화 로그는 인스턴스 내 `/var/log/devine-setup.log`에서 확인할 수 있습니다.

> **스크립트 경로 참고**
> - 레포 경로: `iac/aws/scripts/setup-prod.sh`
> - EC2 실행 경로: `/tmp/setup-prod.sh` (UserData가 S3에서 내려받아 실행)
> - `start.sh` 생성 위치: `/home/ubuntu/Devine_Deploy/start.sh` (setup-prod.sh가 인라인으로 생성)

초기화 완료 후 DNS 전파가 확인되면 아래 명령으로 인증서 발급 및 서비스를 시작합니다.

```bash
sudo ~/Devine_Deploy/start.sh
```

> **추후 로드밸런서(ALB) 도입 시**: Nginx를 별도 인스턴스 또는 ALB로 분리해야 합니다.
> `UserData` 및 `setup-prod.sh`를 앱 서버 전용으로 수정하고, Nginx/TLS 처리는 ALB + ACM으로 이관하세요.

## 리전 / 도메인

- 리전: `ap-northeast-2` (서울)
- 도메인: `devine.kr`
