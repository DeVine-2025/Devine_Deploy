# DeVine Deploy

DeVine의 서버 구성, 배포 스크립트, 인프라 코드(Terraform)를 관리합니다. 애플리케이션 코드와 빌드는 `DeVine_BackEnd`, `DeVine_AI` 레포에 있습니다.

## 환경

| 환경 | 위치 | 도메인 | 배포 브랜치 | 이미지 |
|------|------|--------|-------------|--------|
| 운영 | AWS 서울 | `api.devine.kr` | `main` | x86, 태그 `<커밋 SHA>` |
| QA | OCI 춘천 | `dev.devine.kr` | `qa` | arm64, 태그 `qa-<커밋 SHA>` |

## 구성

환경마다 서비스 서버와 DB 서버가 한 대씩 있습니다. DB 서버는 프라이빗 서브넷에 있습니다.

```
[Client] → nginx :80/:443 ─┬→ api      :8080 (Spring Boot)
                           └→ realtime :8081 (Spring Boot, 채팅·SSE)

api            → ai :8000 (FastAPI, 외부 비공개)
api / realtime → PostgreSQL :5432, Valkey :6379 (DB 서버)
```

| nginx 경로 | 대상 | 제한(IP당) |
|------------|------|------------|
| `/ws/chat`, `/sse/` | realtime | 동시 연결 20개 |
| `/api/v1/chat/` | realtime | 초당 10회 |
| `/api/v1/reports/sync` | api | 분당 2회, 응답 대기 3분 |
| 그 외 | api | 초당 10회 |

## 폴더

```
service/                    서비스 서버 compose와 nginx 설정
├── docker-compose.yml        공통
├── docker-compose.aws.yml    운영에서 덧붙이는 설정(awslogs.yml은 CloudWatch 로그 전송)
├── docker-compose.oci.yml    QA에서 덧붙이는 설정
├── nginx/                    운영 nginx
└── nginx-nlb/                QA nginx
db/                         DB 서버 compose(PostgreSQL, Valkey)
iac/aws/envs/prod/          운영 Terraform
iac/aws/scripts/            운영 서버 스크립트와 시험(*.test.sh)
iac/oci/                    QA Terraform과 서버 스크립트
.github/workflows/          배포(BackEnd·AI가 호출), 백업 확인, 복원 검증
```

## 배포

BackEnd·AI 레포의 `main` 또는 `qa`에 병합하면 각 레포의 CD가 이미지를 만들고 이 레포의 배포 워크플로를 호출합니다.

1. 이미지를 빌드해 Docker Hub에 올립니다.
2. 운영은 GitHub Environment `prod` 승인을 기다립니다. QA는 바로 진행합니다.
3. 서버의 `deploy.sh`가 이 레포의 최신 `main`과 환경 변수를 받고, 서비스 하나를 새 이미지로 교체합니다.
4. 헬스 체크에 실패하면 직전 이미지로 되돌립니다.

- **이전 버전으로 되돌리기:** BackEnd·AI 레포의 Actions → CD → Run workflow에서 브랜치를 고르고 `image_tag`에 이전 태그를 넣습니다.
- **이 레포의 변경:** `main`에 병합해도 바로 반영되지 않고, 다음 서비스 배포 때 적용됩니다. nginx 이미지처럼 컨테이너를 다시 만들어야 하는 변경은 서버에서 따로 적용합니다.
- **주의:** 운영·QA 서버에서 `docker compose up`이나 `down`을 직접 실행하지 않습니다. 환경별 설정과 고정된 이미지 버전이 빠진 채로 뜹니다.

운영 서버의 현재 버전과 최근 배포 기록은 서버에서 확인합니다.

```bash
sudo -u ubuntu /usr/local/bin/devine-deploy.sh status
```

## 환경 변수

값은 이 레포나 S3에 두지 않습니다. 서버의 `.env`는 배포할 때마다 새로 만들어지므로 직접 고치지 않습니다.

- **운영:** AWS Parameter Store
- **QA:** OCI Vault

| 운영 경로 | 쓰는 곳 |
|-----------|---------|
| `/devine/prod/compose/*` | compose 치환용. 모든 컨테이너에 들어가므로 비밀값을 두지 않습니다 |
| `/devine/prod/common/*` | api, realtime |
| `/devine/prod/{api,realtime,ai}/*` | 각 서비스 |

운영에서 값을 바꾼 뒤 배포 없이 적용하려면 서버에서 해당 서비스만 다시 띄웁니다.

```bash
sudo -u ubuntu /usr/local/bin/devine-env.sh reload <api|realtime|ai>
```

## 인프라 변경

```bash
cd iac/aws/envs/prod        # QA는 iac/oci/envs/qa
cp terraform.tfvars.example terraform.tfvars   # 처음 한 번, 값 채우기
terraform init              # QA는 backend.hcl.example로 backend.hcl을 만들고 -backend-config=backend.hcl을 붙입니다
terraform plan
```

- `plan` 결과를 PR에 적고 리뷰를 받습니다. 삭제나 교체가 있으면 적용하지 않고 먼저 확인합니다.
- 공개 레포입니다. `terraform.tfvars`, 리소스 ID, 계정 ID, 서버 IP를 커밋이나 PR에 넣지 않습니다.

## 시험

Docker가 필요합니다. 스크립트를 고치면 같은 이름의 시험을 실행합니다.

```bash
bash iac/aws/scripts/deploy.test.sh
```

## 백업과 복구

- **DB 백업:** 매일 새벽 S3에 덤프하고, `backup-check` 워크플로가 매일 확인합니다.
- **복원 검증:** 매주 월요일 `restore-check` 워크플로가 임시 서버에 최신 덤프를 복원해 대조합니다.
- **서비스 서버 복구:** `iac/aws/scripts/setup-prod.sh`를 씁니다. 사용법은 파일 맨 위에 있습니다.
