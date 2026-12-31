variable "project_id" {
  description = "你的 GCP 專案 ID"
  type        = string
}

variable "my_ip" {
  description = "允許連進 VM 的來源，格式是 你的IP/32"
  type        = string
}

variable "machine_type" {
  description = "練習 VM 的機型"
  type        = string
  default     = "e2-small"
}
