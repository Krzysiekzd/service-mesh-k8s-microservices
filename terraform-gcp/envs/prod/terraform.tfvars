project_id = " " #🐸
region     = "europe-central2"
zone       = "europe-central2-a"

vpc_cidr    = "10.10.0.0/16"
subnet_cidr = "10.10.0.0/20"

machine_type_control  = "n2-standard-2"
machine_type_app      = "n2-standard-2"
machine_type_data     = "n2-standard-4"
machine_type_loadgen  = "e2-standard-2"
boot_disk_gb          = 20
data_disk_gb          = 20

artifact_repo_name   = "containers"
artifact_repo_format = "DOCKER"

# Replace with your current public IP (x.x.x.x/32)
ssh_source_ip = "*/32" #🐸 

# Optional budget (uncomment and set if desired)
# billing_account = "000000-000000-000000"
# budget_amount   = 300

# Image tag for builds (used by helper scripts)
image_tag = "v1"
