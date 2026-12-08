# ---------------- personal variant (values live in terraform.tfvars) ----------------

variable "project_prefix" {
  description = "resource_prefix from my variant; used in every resource name and the Project tag"
  type        = string
}

variable "app_name" {
  description = "theme from my variant -> APP_NAME"
  type        = string
}

variable "owner" {
  description = "Student name and ID, shown by the app on / and /info"
  type        = string
}

variable "vpc_cidr" {
  type = string
  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0))
    error_message = "vpc_cidr must be a valid CIDR."
  }
}

variable "traffic_pattern" {
  type = string
  validation {
    condition     = contains(["steady", "spiky", "scheduled-peaks"], var.traffic_pattern)
    error_message = "traffic_pattern must be steady, spiky or scheduled-peaks."
  }
}

variable "rpo_minutes" {
  type = number
}

variable "rto_minutes" {
  type = number
}

variable "monthly_budget_usd" {
  type = number
}

variable "db_engine" {
  type = string
  validation {
    condition     = var.db_engine == "postgresql"
    error_message = "This platform implements the postgresql variant."
  }
}

variable "clickhouse_required" {
  type = bool
}

variable "cluster_type" {
  type = string
  validation {
    condition     = var.cluster_type == "k3s-on-autoscaled-vms"
    error_message = "This platform implements the k3s-on-autoscaled-vms variant."
  }
}

variable "hpa_cpu_target" {
  type = number
}

variable "password_min_length" {
  type = number
  validation {
    condition     = var.password_min_length >= 12 && var.password_min_length <= 16
    error_message = "password_min_length must be 12..16."
  }
}

variable "password_require_symbol" {
  type = bool
}

variable "alert_cpu_pct" {
  type = number
}

variable "alert_5xx_per_min" {
  type = number
}

variable "backup_retention_days" {
  type = number
}

# ---------------- environment ----------------

variable "region" {
  type    = string
  default = "us-east-1"
}

variable "zones" {
  description = "Two availability zones"
  type        = list(string)
  default     = ["us-east-1a", "us-east-1b"]
  validation {
    condition     = length(var.zones) == 2
    error_message = "Exactly two zones."
  }
}

variable "instance_profile_name" {
  description = "Learner Lab cannot create IAM roles: use the provided LabInstanceProfile (LabRole)"
  type        = string
  default     = "LabInstanceProfile"
}

variable "alert_email" {
  description = "Email for SNS alarm notifications (confirm the subscription email once)"
  type        = string
}

variable "enable_budget" {
  description = "AWS Budgets is not available in Learner Lab; set true in a real account"
  type        = bool
  default     = false
}

variable "k3s_channel" {
  description = "k3s release channel; server and agents install from the same channel"
  type        = string
  default     = "v1.33"
}

variable "node_instance_type" {
  type    = string
  default = "t3.small"
}

variable "db_instance_type" {
  type    = string
  default = "t3.micro"
}

variable "nat_instance_type" {
  description = "t3.micro: on t3.nano (512 MB) dnf is killed by the OOM killer while loading repo metadata"
  type        = string
  default     = "t3.micro"
}

variable "agent_min" {
  type    = number
  default = 2
}

variable "agent_max" {
  type    = number
  default = 4
}

variable "agent_zones" {
  description = "Indexes into var.zones that the agent ASG may use (zone-failure drill: [0])"
  type        = list(number)
  default     = [0, 1]
}
