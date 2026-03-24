# 🛍️ LUXE — Scalable E-Commerce Website on AWS Cloud

> **Internship Cloud Project** | Full-stack e-commerce platform deployed with production-grade AWS infrastructure: Auto Scaling, CloudFront CDN, ALB, and Amazon RDS.

![AWS](https://img.shields.io/badge/AWS-Cloud-FF9900?style=flat&logo=amazon-aws)
![Terraform](https://img.shields.io/badge/IaC-Terraform-7B42BC?style=flat&logo=terraform)
![Node.js](https://img.shields.io/badge/Backend-Node.js-339933?style=flat&logo=node.js)
![PostgreSQL](https://img.shields.io/badge/DB-PostgreSQL-4169E1?style=flat&logo=postgresql)

---

## 📐 Architecture Overview

```
User Request
     │
     ▼
┌──────────────────────────────────────┐
│  Route 53 (DNS)                      │
│  + ACM SSL Certificate               │
└──────────────┬───────────────────────┘
               │ HTTPS
               ▼
┌──────────────────────────────────────┐
│  CloudFront CDN                      │  ← 400+ global edge locations
│  + WAF (Rate limit, OWASP rules)     │  ← DDoS & bot protection
│  + S3 origin (static media)          │  ← /media/* long-cached assets
└──────────────┬───────────────────────┘
               │ Dynamic requests
               ▼
┌──────────────────────────────────────┐
│  Application Load Balancer (ALB)     │  ← HTTP → HTTPS redirect
│  Public subnets  |  Multi-AZ         │  ← Health checks on /health
└──────┬───────────────────┬───────────┘
       │ Round robin        │
       ▼                    ▼
┌────────────┐      ┌────────────┐
│  EC2 App   │      │  EC2 App   │  ←── Auto Scaling Group
│  (AZ-a)    │      │  (AZ-b)    │      Min: 2 | Max: 10
│  Node.js   │      │  Node.js   │      Scale OUT: CPU > 70%
└─────┬──────┘      └──────┬─────┘      Scale IN:  CPU < 30%
      │  Private subnet     │
      └──────────┬──────────┘
                 │
    ┌────────────┴─────────────┐
    │                          │
    ▼                          ▼
┌──────────────┐      ┌──────────────────┐
│  Amazon RDS  │      │  ElastiCache     │
│  PostgreSQL  │      │  Redis           │
│  Multi-AZ    │      │  Session & Cache │
│  db.t3.large │      │  cache.t3.micro  │
└──────────────┘      └──────────────────┘
         │
         ▼
┌──────────────┐
│  S3 Bucket   │  ← Product media, ALB access logs
│  + Versioning│
│  + Encryption│
└──────────────┘
```

---

## 🚀 AWS Services Used

| Service | Purpose | Configuration |
|---|---|---|
| **EC2** | App servers | t3.medium, Amazon Linux 2 |
| **Auto Scaling Group** | Dynamic scaling | Min 2, Max 10, CPU-based |
| **Application Load Balancer** | Traffic distribution | Multi-AZ, HTTPS only |
| **CloudFront** | Global CDN | All price class, gzip |
| **Amazon RDS** | PostgreSQL DB | Multi-AZ, automated backups |
| **ElastiCache** | Redis cache | Session store, API cache |
| **S3** | Object storage | Versioning, AES-256 encryption |
| **Route 53** | DNS + routing | Alias to CloudFront |
| **ACM** | SSL/TLS certificates | Auto-renewed |
| **WAF v2** | Web firewall | OWASP managed rules + rate limiting |
| **Secrets Manager** | DB credentials | Auto-rotation |
| **CloudWatch** | Monitoring + alarms | CPU, memory, custom metrics |
| **IAM** | Access control | Least-privilege EC2 role |

---

## 🗂️ Project Structure

```
luxe-ecommerce/
├── frontend/
│   └── index.html              # Full e-commerce UI (vanilla JS)
│
├── backend/
│   ├── server.js               # Express REST API
│   ├── schema.sql              # PostgreSQL schema + seed data
│   └── package.json
│
├── infrastructure/
│   ├── terraform/
│   │   ├── main.tf             # All AWS resources (VPC, ALB, ASG, RDS, CF)
│   │   ├── variables.tf
│   │   └── outputs.tf
│   └── scripts/
│       └── user_data.sh        # EC2 bootstrap script
│
└── README.md
```

---

## 🛠️ Deployment Guide

### Prerequisites
- AWS Account with appropriate permissions
- Terraform ≥ 1.5
- AWS CLI configured (`aws configure`)
- A registered domain in Route 53

### Step 1 — Bootstrap Terraform State

```bash
# Create S3 bucket for remote state
aws s3 mb s3://luxe-ecommerce-tfstate --region us-east-1

# Create DynamoDB table for state locking
aws dynamodb create-table \
  --table-name terraform-lock \
  --attribute-definitions AttributeName=LockID,AttributeType=S \
  --key-schema AttributeName=LockID,KeyType=HASH \
  --billing-mode PAY_PER_REQUEST \
  --region us-east-1
```

### Step 2 — Configure Variables

```bash
cd infrastructure/terraform

cat > terraform.tfvars <<EOF
aws_region       = "us-east-1"
environment      = "prod"
project_name     = "luxe-ecommerce"
domain_name      = "yourdomain.com"
instance_type    = "t3.medium"
db_instance_class = "db.t3.large"
EOF
```

### Step 3 — Deploy Infrastructure

```bash
terraform init
terraform plan -out=tfplan
terraform apply tfplan
```

### Step 4 — Database Setup

```bash
# Get RDS endpoint from outputs
RDS_HOST=$(terraform output -raw rds_endpoint)

# Run schema (from bastion or Systems Manager Session)
psql postgresql://luxeadmin:<password>@$RDS_HOST:5432/luxedb -f ../../backend/schema.sql
```

### Step 5 — Deploy Application

The EC2 `user_data.sh` script runs automatically on instance launch — it:
1. Installs Node.js 20
2. Fetches DB credentials from Secrets Manager
3. Clones the app from GitHub
4. Runs `npm ci` and DB migrations
5. Starts the app with PM2
6. Configures CloudWatch agent

### Step 6 — Update DNS

Point your domain's nameservers to the Route 53 hosted zone (the `terraform apply` output includes the CloudFront domain).

---

## 📊 Auto Scaling Policy

| Metric | Threshold | Action |
|---|---|---|
| CPU ≥ 70% for 4 min | Scale **OUT** +2 instances | Cooldown 5 min |
| CPU ≤ 30% for 6 min | Scale **IN** −1 instance | Cooldown 5 min |

---

## 🔐 Security

- All EC2 instances in **private subnets** — no public IP
- ALB is the only public-facing ingress point
- WAF rules: OWASP CRS + IP rate limiting (2000 req/15min)
- RDS in **isolated database subnet** — only accessible from EC2 SG
- All secrets stored in **AWS Secrets Manager** (never in environment variables or code)
- S3 buckets: **not public**, accessed via CloudFront OAC
- Data encrypted at rest (EBS gp3, RDS, S3) and in transit (TLS 1.2+)
- IAM: EC2 role uses **least privilege** — only S3 + Secrets Manager access

---

## 🧪 API Endpoints

| Method | Path | Description |
|---|---|---|
| GET | `/health` | ALB health check |
| GET | `/api/products` | List products (pagination, search, filter) |
| GET | `/api/products/:id` | Single product detail |
| GET | `/api/categories` | All categories |
| GET | `/api/cart/:sessionId` | Get cart |
| POST | `/api/cart/:sessionId/items` | Add item to cart |
| POST | `/api/orders` | Create order |
| POST | `/api/media/upload` | Upload product image to S3 |

---

## 💰 Estimated Monthly Cost (AWS)

| Service | Config | Est. Cost |
|---|---|---|
| EC2 (2× t3.medium) | On-Demand | ~$60 |
| RDS PostgreSQL | db.t3.large Multi-AZ | ~$130 |
| ALB | 2 LCUs | ~$20 |
| CloudFront | 1TB transfer | ~$85 |
| ElastiCache | cache.t3.micro | ~$15 |
| S3 | 50GB + requests | ~$5 |
| **Total (approx.)** | | **~$315/month** |

> *Use Savings Plans or Reserved Instances for 30–60% cost reduction in production.*

---

## 📸 Screenshots

- `frontend/index.html` — Open in browser for full UI preview
- Architecture diagram — see above

---

## 👤 Author

Built as part of a cloud engineering internship to demonstrate:
- AWS infrastructure design and deployment
- Infrastructure-as-Code with Terraform
- Full-stack application development
- Production security and scalability best practices

---

## 📄 License

MIT
