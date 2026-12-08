terraform {
  required_version = ">= 1.10"

  required_providers {
    aws    = { source = "hashicorp/aws", version = "~> 6.0" }
    random = { source = "hashicorp/random", version = "~> 3.6" }
    tls    = { source = "hashicorp/tls", version = "~> 4.0" }
  }

  backend "s3" {
    bucket       = "ci-renata-akhmetshina-8475-tfstate"
    key          = "platform/terraform.tfstate"
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region = var.region

  # Every resource gets the Project tag = my resource prefix
  default_tags {
    tags = {
      Project   = var.project_prefix
      Owner     = var.owner
      ManagedBy = "terraform"
      Course    = "CSS4005"
    }
  }
}
