terraform {
  backend "gcs" {
    bucket = "tfstate-mesh"
    prefix = "prod/terraform"
  }
}
