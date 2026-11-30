# AWS hosting

A private S3 bucket behind CloudFront (Origin Access Control), plus an IAM user
whose access key `.github/workflows/deploy-aws.yml` uses on pushes to `main`.
Everything is set up with the AWS CLI (`devbox shell` provides `awscli2`) and `gh`.

## Set up

You need AWS credentials for the target account and a `gh` login with write
access to the repo.

```sh
infra/setup.sh
# optional: SITE_URL=https://example.com AMPLITUDE_API_KEY=<key> infra/setup.sh
```

The script shows the account it's about to use and asks before changing
anything. Running it again is safe: it finds what already exists and re-applies
the policies and repo variables.

It creates or updates:

- the bucket `ryan-berlin-site-<account id>` (private, encrypted, readable only by the distribution)
- a CloudFront distribution (comment "Ryan Berlin music website") using the default `*.cloudfront.net` certificate
- the IAM user `ryan-berlin-site-github-deploy`, which can only sync to the bucket and invalidate the distribution
- the `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` secrets in the repo's Actions settings
- the `AWS_S3_BUCKET`, `AWS_CLOUDFRONT_DISTRIBUTION_ID`, `SITE_URL` and (if given) `AMPLITUDE_API_KEY` variables in the repo's Actions settings

At deploy time, `SITE_URL` replaces the `__SITE_URL__` placeholder in `index.html`,
`sitemap.xml`, `robots.txt` and `llms.txt`. For a custom domain, setting
`SITE_URL` is only the last step: the distribution also needs an ACM
certificate and alternate domain names, and DNS needs pointing at it. See the
TODO in the [root README](../README.md#todo).

## Rotate the deploy key

```sh
infra/setup.sh --rotate-key
```

This creates a new key, writes it to the GitHub secrets, then deletes the old one.

## Deploy

Push to `main`, or run `gh workflow run deploy-aws.yml -R ryanberlinenquiries-stack/Music_website_Ryan_Berlin`.
