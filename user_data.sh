#!/bin/bash
# EC2 User Data — App Server Bootstrap
# Runs on every new instance launched by the ASG

set -e
exec > >(tee /var/log/user-data.log|logger -t user-data -s 2>/dev/console) 2>&1

echo "=== LUXE E-Commerce Bootstrap Starting ==="

# ── System Update ─────────────────────────────────────────
yum update -y
yum install -y gcc-c++ make git amazon-cloudwatch-agent

# ── Node.js 20 ────────────────────────────────────────────
curl -fsSL https://rpm.nodesource.com/setup_20.x | bash -
yum install -y nodejs

# ── Fetch DB credentials from Secrets Manager ─────────────
DB_SECRET=$(aws secretsmanager get-secret-value \
  --region ${aws_region} \
  --secret-id "${secret_arn}" \
  --query SecretString --output text)

DB_PASS=$(echo $DB_SECRET | python3 -c "import sys,json; print(json.load(sys.stdin)['password'])")

# ── Environment File ───────────────────────────────────────
cat > /opt/app/.env <<EOF
NODE_ENV=production
PORT=3000
DATABASE_URL=postgresql://${db_user}:$DB_PASS@${db_host}:5432/${db_name}
REDIS_URL=redis://${redis_host}:6379
AWS_REGION=${aws_region}
S3_BUCKET=${s3_bucket}
SESSION_SECRET=$(openssl rand -hex 32)
EOF

# ── Clone / Pull Application ───────────────────────────────
APP_DIR="/opt/app"
mkdir -p $APP_DIR

if [ ! -d "$APP_DIR/.git" ]; then
  git clone https://github.com/YOUR_ORG/luxe-ecommerce.git $APP_DIR
else
  cd $APP_DIR && git pull origin main
fi

cd $APP_DIR
npm ci --omit=dev

# ── Database Migration ─────────────────────────────────────
npm run db:migrate || echo "Migration skipped (may already be applied)"

# ── PM2 Process Manager ────────────────────────────────────
npm install -g pm2
pm2 start ecosystem.config.js --env production
pm2 startup systemd -u ec2-user --hp /home/ec2-user
pm2 save

# ── CloudWatch Agent ───────────────────────────────────────
cat > /opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json <<'CW'
{
  "logs": {
    "logs_collected": {
      "files": {
        "collect_list": [
          {
            "file_path": "/opt/app/logs/app.log",
            "log_group_name": "/luxe-ecommerce/app",
            "log_stream_name": "{instance_id}"
          },
          {
            "file_path": "/var/log/user-data.log",
            "log_group_name": "/luxe-ecommerce/bootstrap",
            "log_stream_name": "{instance_id}"
          }
        ]
      }
    }
  },
  "metrics": {
    "metrics_collected": {
      "mem": { "measurement": ["mem_used_percent"] },
      "disk": { "measurement": ["disk_used_percent"], "resources": ["/"] }
    }
  }
}
CW

/opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl \
  -a fetch-config \
  -m ec2 \
  -c file:/opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json \
  -s

echo "=== Bootstrap Complete ==="
