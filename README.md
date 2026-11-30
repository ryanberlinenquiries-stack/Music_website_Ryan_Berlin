# Ryan Berlin — music website

Static single-page site (`index.html`) hosted on AWS: S3 + CloudFront, deployed
by `.github/workflows/deploy-aws.yml` on every push to `main`. Hosting setup is
in [`infra/`](infra/README.md).

Live: https://d1y7gdvhlc1jte.cloudfront.net

Absolute URLs in `index.html`, `sitemap.xml`, `robots.txt` and `llms.txt` are
written as `__SITE_URL__`; the deploy replaces that with the `SITE_URL` repo
variable, so don't hardcode the site address.

## TODO

### Custom domain (once it's registered)

- [ ] Decide the primary address: bare (`example.com`) or `www.example.com`
- [ ] Request an ACM certificate in **us-east-1** (CloudFront requires that region) covering both `example.com` and `www.example.com`, DNS validation
- [ ] Add ACM's validation CNAME record(s) at the DNS host and wait for the certificate to be issued
- [ ] On CloudFront distribution `E1R6I84IEPS0DM`: add both names as alternate domain names and switch the viewer certificate to the ACM one (SNI, TLSv1.2_2021)
- [ ] DNS: `www` → CNAME `d1y7gdvhlc1jte.cloudfront.net`; bare domain → Route 53 alias A/AAAA, or a registrar ALIAS/ANAME/flattened CNAME, or a registrar redirect to `www`
- [ ] Redirect the non-primary address to the primary one
- [ ] `gh variable set SITE_URL --body https://<domain>` then `gh workflow run deploy-aws.yml` (or re-run `SITE_URL=https://<domain> infra/setup.sh`)
- [ ] Check canonical / social preview / sitemap on the live site show the new domain
- [ ] Submit `https://<domain>/sitemap.xml` in Google Search Console
- [ ] Update the website link on Ryan's Spotify, Instagram, YouTube, etc.
- [ ] Turn off the old GitHub Pages site (or redirect it to the new domain)
- [ ] Optional: add a `DOMAIN=` option to `infra/setup.sh` to automate the cert + CloudFront alias steps
