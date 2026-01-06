terraform {
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 5.0"
    }
  }
}

# Using root provider configuration; no provider block here to avoid legacy module restriction with count.

resource "google_billing_budget" "monthly" {
  billing_account = var.billing_account
  display_name    = "monthly-main-budget"
  amount {
    specified_amount {
      currency_code = "USD"
      units         = var.amount
    }
  }
  budget_filter {
    projects = ["projects/${var.project_id}"]
  }
  threshold_rules {
    threshold_percent = 0.5
  }
  threshold_rules {
    threshold_percent = 0.8
  }
  threshold_rules {
    threshold_percent = 1.0
  }
}
