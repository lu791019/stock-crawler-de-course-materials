output "vm_external_ip" {
  description = "練習 VM 的外部 IP"
  value       = google_compute_instance.lab.network_interface[0].access_config[0].nat_ip
}
