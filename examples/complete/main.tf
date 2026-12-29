provider "aws" {
  region = "us-west-2"
}

module "tfstate_backend" {
  source = "../.."

  s3_bucket_name = "example-tfstate"

  default_tags = {
    Purpose = "tfstate"
  }
}

output "s3_bucket_id" {
  description = "Name of the state bucket."
  value       = module.tfstate_backend.s3_bucket_id
}
