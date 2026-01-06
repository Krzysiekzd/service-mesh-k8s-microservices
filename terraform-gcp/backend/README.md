# backend/README.md

This Terraform module bootstraps the **remote state** backend on GCP (a GCS bucket with versioning).

> Run this **once** before using `envs/prod`.

## Usage

```bash
cd backend
terraform init
terraform apply -auto-approve \
  -var=project_id="<YOUR_PROJECT_ID>" \
  -var=bucket_name="tfstate-<your-suffix>" \
  -var=location="EU"
```

**Outputs**

- `state_bucket_name` – name of the created GCS bucket.

Then wire it in `envs/prod/backend.tf`:

```hcl
terraform {
  backend "gcs" {
    bucket = "tfstate-<your-suffix>"
    prefix = "prod/terraform"
  }
}
```
