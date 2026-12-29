# Runs without AWS credentials: `tofu test` (or `terraform test`).

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }

  mock_resource "aws_iam_policy" {
    defaults = {
      arn = "arn:aws:iam::111111111111:policy/example-tfstate-replication"
    }
  }

  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::111111111111:role/example-tfstate-replication"
    }
  }
}

mock_provider "time" {}

mock_provider "local" {}

variables {
  s3_bucket_name = "example-tfstate"
}

run "bucket_is_safe_by_default" {
  command = plan

  assert {
    condition     = aws_s3_bucket.default[0].bucket == "example-tfstate"
    error_message = "The bucket must use s3_bucket_name."
  }

  assert {
    condition     = aws_s3_bucket.default[0].force_destroy == false
    error_message = "By default a bucket that holds state must not be destroyable."
  }

  assert {
    condition     = aws_s3_bucket_versioning.default[0].versioning_configuration[0].status == "Enabled"
    error_message = "Versioning must be on."
  }

  assert {
    condition     = one(one(aws_s3_bucket_server_side_encryption_configuration.default[0].rule).apply_server_side_encryption_by_default).sse_algorithm == "AES256"
    error_message = "The bucket must be encrypted with AES256 by default."
  }

  assert {
    condition = alltrue([
      aws_s3_bucket_public_access_block.default[0].block_public_acls,
      aws_s3_bucket_public_access_block.default[0].ignore_public_acls,
      aws_s3_bucket_public_access_block.default[0].block_public_policy,
      aws_s3_bucket_public_access_block.default[0].restrict_public_buckets,
    ])
    error_message = "All four public access blocks must be on by default."
  }

  assert {
    condition     = aws_s3_bucket_ownership_controls.default[0].rule[0].object_ownership == "BucketOwnerEnforced" && length(aws_s3_bucket_acl.default) == 0
    error_message = "ACLs must be off by default."
  }

  assert {
    condition     = length(aws_s3_bucket_logging.default) == 0 && length(aws_s3_bucket_replication_configuration.replication) == 0 && length(local_file.terraform_backend_config) == 0
    error_message = "Logging, replication and the backend config file must be off by default."
  }
}

run "policy_denies_unsafe_requests" {
  command = plan

  assert {
    condition     = length(aws_s3_bucket_policy.default) == 1
    error_message = "The bucket must have a policy."
  }

  assert {
    condition     = toset(data.aws_iam_policy_document.bucket_policy[0].statement[*].sid) == toset(["DenyIncorrectEncryptionHeader", "DenyUnEncryptedObjectUploads", "EnforceTlsRequestsOnly"])
    error_message = "The policy must cover TLS and encrypted uploads."
  }

  assert {
    condition     = alltrue([for s in data.aws_iam_policy_document.bucket_policy[0].statement : s.effect == "Deny"])
    error_message = "Every statement must be a Deny."
  }

  assert {
    condition = alltrue([
      for s in data.aws_iam_policy_document.bucket_policy[0].statement :
      s.resources == toset(["arn:aws:s3:::example-tfstate", "arn:aws:s3:::example-tfstate/*"]) &&
      one(s.condition).variable == "aws:SecureTransport" && one(s.condition).values == tolist(["false"])
      if s.sid == "EnforceTlsRequestsOnly"
    ])
    error_message = "The TLS statement must cover the bucket and its objects."
  }
}

run "unencrypted_uploads_can_be_allowed" {
  command = plan

  variables {
    prevent_unencrypted_uploads = false
  }

  assert {
    condition     = data.aws_iam_policy_document.bucket_policy[0].statement[*].sid == tolist(["EnforceTlsRequestsOnly"])
    error_message = "Only the TLS statement must be left."
  }
}

run "kms_encryption" {
  command = plan

  variables {
    sse_encryption    = "aws:kms"
    kms_master_key_id = "arn:aws:kms:us-west-2:111111111111:key/example"
  }

  assert {
    condition     = one(one(aws_s3_bucket_server_side_encryption_configuration.default[0].rule).apply_server_side_encryption_by_default).sse_algorithm == "aws:kms"
    error_message = "The bucket must use sse_encryption."
  }

  assert {
    condition     = one(one(aws_s3_bucket_server_side_encryption_configuration.default[0].rule).apply_server_side_encryption_by_default).kms_master_key_id == "arn:aws:kms:us-west-2:111111111111:key/example"
    error_message = "The bucket must use kms_master_key_id."
  }
}

run "access_logging" {
  command = plan

  variables {
    logging = [{ target_bucket = "example-logs", target_prefix = "tfstate/" }]
  }

  assert {
    condition     = aws_s3_bucket_logging.default[0].target_bucket == "example-logs" && aws_s3_bucket_logging.default[0].target_prefix == "tfstate/"
    error_message = "Access logs must go to the given bucket and prefix."
  }
}

run "acl_mode" {
  command = plan

  variables {
    bucket_ownership_enforced_enabled = false
  }

  assert {
    condition     = aws_s3_bucket_ownership_controls.default[0].rule[0].object_ownership == "BucketOwnerPreferred" && aws_s3_bucket_acl.default[0].acl == "private"
    error_message = "ACL mode must set a private ACL."
  }
}

run "replication" {
  command = plan

  variables {
    s3_replication_enabled = true
    s3_replica_bucket_arn  = "arn:aws:s3:::example-tfstate-replica"
  }

  assert {
    condition     = aws_iam_role.replication[0].name == "example-tfstate-replication"
    error_message = "The replication role must be named after the bucket."
  }

  assert {
    condition     = aws_s3_bucket_replication_configuration.replication[0].rule[0].destination[0].bucket == "arn:aws:s3:::example-tfstate-replica"
    error_message = "Replication must go to s3_replica_bucket_arn."
  }
}

run "disabled_creates_nothing" {
  command = plan

  variables {
    enabled                            = false
    s3_replication_enabled             = true
    terraform_backend_config_file_path = "."
  }

  assert {
    condition = length(concat(
      aws_s3_bucket.default[*].force_destroy,
      aws_s3_bucket_policy.default[*].bucket,
      aws_iam_role.replication[*].name,
      time_sleep.wait_for_aws_s3_bucket_settings[*].create_duration,
      local_file.terraform_backend_config[*].filename,
    )) == 0
    error_message = "enabled = false must create nothing."
  }

  assert {
    condition     = output.terraform_backend_config == "" && output.s3_bucket_id == null
    error_message = "The outputs must be empty when the module is disabled."
  }
}

run "bucket_can_be_skipped" {
  command = plan

  variables {
    bucket_enabled = false
  }

  assert {
    condition     = length(aws_s3_bucket.default) == 0 && length(aws_s3_bucket_policy.default) == 0
    error_message = "bucket_enabled = false must not create a bucket."
  }
}

run "rejects_long_bucket_name" {
  command = plan

  variables {
    s3_bucket_name = "a234567890123456789012345678901234567890123456789012345678901234"
  }

  expect_failures = [var.s3_bucket_name]
}

run "rejects_two_logging_targets" {
  command = plan

  variables {
    logging = [
      { target_bucket = "example-logs-1", target_prefix = "tfstate/" },
      { target_bucket = "example-logs-2", target_prefix = "tfstate/" },
    ]
  }

  expect_failures = [var.logging]
}

# These two apply against the mocks, because the config needs the bucket ID.
run "backend_config_uses_s3_locking" {
  assert {
    condition     = strcontains(output.terraform_backend_config, "use_lockfile = true")
    error_message = "The backend config must use S3 state locking."
  }

  assert {
    condition     = !strcontains(output.terraform_backend_config, "assume_role")
    error_message = "The backend config must leave out assume_role when role_arn is empty."
  }
}

run "backend_config_with_role" {
  variables {
    role_arn = "arn:aws:iam::111111111111:role/example-state-access"
  }

  assert {
    condition     = strcontains(output.terraform_backend_config, "role_arn = \"arn:aws:iam::111111111111:role/example-state-access\"")
    error_message = "The backend config must use role_arn."
  }
}
