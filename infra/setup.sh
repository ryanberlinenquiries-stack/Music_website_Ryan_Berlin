#!/usr/bin/env bash
# Provisions the AWS hosting for the site with the AWS CLI and wires the
# deploy workflow (.github/workflows/deploy-aws.yml) to it with `gh`.
#
#   - private S3 bucket (Origin Access Control is its only reader)
#   - CloudFront distribution in front of it (default *.cloudfront.net cert)
#   - IAM user + access key the workflow deploys as
#   - repo Actions secrets/variables the workflow reads
#
# Safe to re-run: anything that already exists is found and left alone (the
# bucket policy, IAM policy and repo variables are re-applied).
#
# Usage:
#   infra/setup.sh                      # create / reconcile everything
#   infra/setup.sh --rotate-key         # also replace the deploy access key
#
# Optional env:
#   SITE_URL=https://example.com        # default: the CloudFront URL
#   AMPLITUDE_API_KEY=...               # set the AMPLITUDE_API_KEY variable
#   AWS_PROFILE / AWS_REGION            # usual AWS CLI selection
#   YES=1                               # skip the account confirmation
set -euo pipefail

REGION="${AWS_REGION:-ap-southeast-2}"
NAME_PREFIX="ryan-berlin-site"
REPO="ryanberlinenquiries-stack/Music_website_Ryan_Berlin"
DIST_COMMENT="Ryan Berlin music website"

# AWS-managed CloudFront policies (fixed IDs, same in every account).
CACHE_POLICY_ID="658327ea-f89d-4fab-a63d-7e88639e58f6"     # Managed-CachingOptimized
HEADERS_POLICY_ID="67f7725c-6f97-4210-82d7-5512b31e9d03"   # Managed-SecurityHeadersPolicy

TAGS_KV=(Project=ryan-berlin Environment=jarrodfolino Stack=music-website
         ManagedBy=aws-cli App=ryan-berlin-site Component=frontend)

ROTATE_KEY=0
[[ "${1:-}" == "--rotate-key" ]] && ROTATE_KEY=1

export AWS_REGION="$REGION" AWS_PAGER=""
log() { printf '\033[1m==> %s\033[0m\n' "$*"; }

# Tag list in the JSON shapes the different APIs want.
tags_json() { # $1 = Key field name, $2 = Value field name
  local out="" kv
  for kv in "${TAGS_KV[@]}"; do
    out+="{\"$1\":\"${kv%%=*}\",\"$2\":\"${kv#*=}\"},"
  done
  echo "[${out%,}]"
}

command -v gh >/dev/null || { echo "gh CLI not found" >&2; exit 1; }
gh auth status >/dev/null 2>&1 || { echo "Run 'gh auth login' first" >&2; exit 1; }

ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
CALLER=$(aws sts get-caller-identity --query Arn --output text)
BUCKET="${NAME_PREFIX}-${ACCOUNT_ID}"

echo "AWS account: $ACCOUNT_ID ($CALLER), region $REGION"
echo "GitHub repo: $REPO"
if [[ "${YES:-}" != 1 ]]; then
  read -rp "Provision here? [y/N] " ans
  [[ "$ans" == [yY]* ]] || exit 1
fi

# --- S3 bucket ---------------------------------------------------------------
if aws s3api head-bucket --bucket "$BUCKET" 2>/dev/null; then
  log "Bucket $BUCKET exists"
else
  log "Creating bucket $BUCKET"
  aws s3api create-bucket --bucket "$BUCKET" \
    --create-bucket-configuration "LocationConstraint=$REGION" >/dev/null
fi
aws s3api put-bucket-ownership-controls --bucket "$BUCKET" \
  --ownership-controls 'Rules=[{ObjectOwnership=BucketOwnerEnforced}]'
aws s3api put-public-access-block --bucket "$BUCKET" \
  --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
aws s3api put-bucket-encryption --bucket "$BUCKET" \
  --server-side-encryption-configuration \
  '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'
aws s3api put-bucket-tagging --bucket "$BUCKET" \
  --tagging "{\"TagSet\":$(tags_json Key Value)}"

# --- CloudFront --------------------------------------------------------------
OAC_ID=$(aws cloudfront list-origin-access-controls \
  --query "OriginAccessControlList.Items[?Name=='${NAME_PREFIX}-oac'].Id | [0]" --output text)
if [[ "$OAC_ID" == None || -z "$OAC_ID" ]]; then
  log "Creating origin access control"
  OAC_ID=$(aws cloudfront create-origin-access-control \
    --origin-access-control-config \
    "Name=${NAME_PREFIX}-oac,SigningProtocol=sigv4,SigningBehavior=always,OriginAccessControlOriginType=s3" \
    --query OriginAccessControl.Id --output text)
else
  log "Origin access control $OAC_ID exists"
fi

DIST_ID=$(aws cloudfront list-distributions \
  --query "DistributionList.Items[?Comment=='${DIST_COMMENT}'].Id | [0]" --output text)
if [[ "$DIST_ID" == None || -z "$DIST_ID" ]]; then
  log "Creating CloudFront distribution"
  CONFIG=$(cat <<JSON
{
  "DistributionConfig": {
    "CallerReference": "${NAME_PREFIX}-$(date +%s)",
    "Comment": "${DIST_COMMENT}",
    "Enabled": true,
    "IsIPV6Enabled": true,
    "HttpVersion": "http2and3",
    "DefaultRootObject": "index.html",
    "PriceClass": "PriceClass_All",
    "Origins": {
      "Quantity": 1,
      "Items": [{
        "Id": "s3-site",
        "DomainName": "${BUCKET}.s3.${REGION}.amazonaws.com",
        "OriginAccessControlId": "${OAC_ID}",
        "S3OriginConfig": { "OriginAccessIdentity": "" }
      }]
    },
    "DefaultCacheBehavior": {
      "TargetOriginId": "s3-site",
      "ViewerProtocolPolicy": "redirect-to-https",
      "AllowedMethods": {
        "Quantity": 2, "Items": ["GET", "HEAD"],
        "CachedMethods": { "Quantity": 2, "Items": ["GET", "HEAD"] }
      },
      "Compress": true,
      "CachePolicyId": "${CACHE_POLICY_ID}",
      "ResponseHeadersPolicyId": "${HEADERS_POLICY_ID}"
    },
    "Restrictions": { "GeoRestriction": { "RestrictionType": "none", "Quantity": 0 } },
    "ViewerCertificate": { "CloudFrontDefaultCertificate": true }
  },
  "Tags": { "Items": $(tags_json Key Value | sed 's/"Component","Value":"frontend"/"Component","Value":"edge"/') }
}
JSON
)
  DIST_ID=$(aws cloudfront create-distribution-with-tags \
    --distribution-config-with-tags "$CONFIG" --query Distribution.Id --output text)
else
  log "Distribution $DIST_ID exists"
fi
DIST_DOMAIN=$(aws cloudfront get-distribution --id "$DIST_ID" \
  --query Distribution.DomainName --output text)
DIST_ARN="arn:aws:cloudfront::${ACCOUNT_ID}:distribution/${DIST_ID}"

log "Applying bucket policy"
aws s3api put-bucket-policy --bucket "$BUCKET" --policy "$(cat <<JSON
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "CloudFrontRead",
      "Effect": "Allow",
      "Principal": { "Service": "cloudfront.amazonaws.com" },
      "Action": "s3:GetObject",
      "Resource": "arn:aws:s3:::${BUCKET}/*",
      "Condition": { "StringEquals": { "AWS:SourceArn": "${DIST_ARN}" } }
    },
    {
      "Sid": "DenyInsecureTransport",
      "Effect": "Deny",
      "Principal": "*",
      "Action": "s3:*",
      "Resource": ["arn:aws:s3:::${BUCKET}", "arn:aws:s3:::${BUCKET}/*"],
      "Condition": { "Bool": { "aws:SecureTransport": "false" } }
    }
  ]
}
JSON
)"

# --- IAM deploy user ---------------------------------------------------------
USER_NAME="${NAME_PREFIX}-github-deploy"
if aws iam get-user --user-name "$USER_NAME" >/dev/null 2>&1; then
  log "IAM user $USER_NAME exists"
else
  log "Creating IAM user $USER_NAME"
  aws iam create-user --user-name "$USER_NAME" \
    --tags "$(tags_json Key Value | sed 's/"Component","Value":"frontend"/"Component","Value":"security"/')" >/dev/null
fi

aws iam put-user-policy --user-name "$USER_NAME" --policy-name deploy-site \
  --policy-document "$(cat <<JSON
{
  "Version": "2012-10-17",
  "Statement": [
    { "Sid": "ListSiteBucket", "Effect": "Allow",
      "Action": "s3:ListBucket", "Resource": "arn:aws:s3:::${BUCKET}" },
    { "Sid": "WriteSiteObjects", "Effect": "Allow",
      "Action": ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"],
      "Resource": "arn:aws:s3:::${BUCKET}/*" },
    { "Sid": "InvalidateCdn", "Effect": "Allow",
      "Action": ["cloudfront:CreateInvalidation", "cloudfront:GetInvalidation"],
      "Resource": "${DIST_ARN}" }
  ]
}
JSON
)"

OLD_KEYS=$(aws iam list-access-keys --user-name "$USER_NAME" \
  --query 'AccessKeyMetadata[].AccessKeyId' --output text)
if [[ -z "$OLD_KEYS" || "$ROTATE_KEY" == 1 ]]; then
  log "Creating access key and storing it in $REPO secrets"
  # The secret goes straight from AWS to GitHub; it is never written to disk.
  read -r KEY_ID KEY_SECRET < <(aws iam create-access-key --user-name "$USER_NAME" \
    --query 'AccessKey.[AccessKeyId,SecretAccessKey]' --output text)
  gh secret set AWS_ACCESS_KEY_ID     -R "$REPO" --body "$KEY_ID"
  gh secret set AWS_SECRET_ACCESS_KEY -R "$REPO" --body "$KEY_SECRET"
  unset KEY_SECRET
  for k in $OLD_KEYS; do
    log "Deleting old access key $k"
    aws iam delete-access-key --user-name "$USER_NAME" --access-key-id "$k"
  done
else
  log "Access key exists ($OLD_KEYS); pass --rotate-key to replace it"
fi

# --- Repo variables ----------------------------------------------------------
log "Setting $REPO Actions variables"
gh variable set AWS_S3_BUCKET                  -R "$REPO" --body "$BUCKET"
gh variable set AWS_CLOUDFRONT_DISTRIBUTION_ID -R "$REPO" --body "$DIST_ID"
gh variable set SITE_URL                       -R "$REPO" --body "${SITE_URL:-https://$DIST_DOMAIN}"
if [[ -n "${AMPLITUDE_API_KEY:-}" ]]; then
  gh variable set AMPLITUDE_API_KEY -R "$REPO" --body "$AMPLITUDE_API_KEY"
fi

log "Done"
echo "Bucket:       $BUCKET"
echo "Distribution: $DIST_ID (https://$DIST_DOMAIN, takes a few minutes to deploy)"
echo "Next push to main, or: gh workflow run deploy-aws.yml -R $REPO"
