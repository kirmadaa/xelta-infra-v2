variable "name" {
  description = "Globally unique bucket name."
  type        = string
}

variable "force_destroy" {
  description = "Allow destroying the bucket while it still holds objects."
  type        = bool
  default     = false
}

variable "noncurrent_version_days" {
  description = "Days to keep non-current object versions."
  type        = number
  default     = 90
}

variable "tags" {
  description = "Tags for the bucket."
  type        = map(string)
  default     = {}
}
