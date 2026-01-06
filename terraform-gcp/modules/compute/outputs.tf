output "vm_internal_ips" {
  value = { for k, inst in google_compute_instance.vms : k => inst.network_interface[0].network_ip }
}

output "loadgen_internal_ip" {
  value = google_compute_instance.vms["loadgen"].network_interface[0].network_ip
}
