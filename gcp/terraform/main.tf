resource "google_bigquery_dataset" "lab" {
  dataset_id  = "tf_lab"
  location    = "asia-east1"
  description = "Terraform 練習用"
}

resource "google_compute_firewall" "lab_web" {
  name          = "tf-lab-web"
  network       = "default"
  source_ranges = [var.my_ip]
  target_tags   = ["tf-lab"]

  allow {
    protocol = "tcp"
    ports    = ["8080"]
  }
}

resource "google_compute_instance" "lab" {
  name         = "tf-lab-vm"
  machine_type = var.machine_type
  tags         = google_compute_firewall.lab_web.target_tags

  boot_disk {
    initialize_params {
      image = "ubuntu-os-cloud/ubuntu-2404-lts-amd64"
      size  = 20
    }
  }

  network_interface {
    network = "default"
    access_config {} # 有這個區塊才會配外部 IP
  }

  service_account {
    scopes = ["cloud-platform"]
  }
}

resource "google_bigquery_dataset" "layer" {
  for_each = toset(["stage", "app"])

  dataset_id = "tf_lab_${each.key}"
  location   = "asia-east1"
}
