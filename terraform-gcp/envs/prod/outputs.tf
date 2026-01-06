output "vm_internal_ips" { value = module.compute.vm_internal_ips }
output "loadgen_internal_ip" { value = module.compute.loadgen_internal_ip }
output "artifact_repo_url" { value = module.artifact.artifact_repo_url }
output "image_tag" { value = var.image_tag }
