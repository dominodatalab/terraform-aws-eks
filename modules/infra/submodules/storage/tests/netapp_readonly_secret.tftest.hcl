# Regression test for the credentials secrets of the FSxN filesystems in netapp.tf.
#
# Every filesystem gets three secrets, "<deploy_id>-netapp-ontap-<fs-key>-<kind>": the fsxadmin
# login of the filesystem, the vsadmin login of its SVM, and the password of the read-only
# "domino-ontap-ro" login the data plane agent reads volume usage with. The base filesystem has no
# "<fs-key>" part: its kinds are "filesystem", "svm" and "readonly".
#
# The secrets are what the trident-volume-importer reads by ARN, so a kind that goes missing, or a
# name that drifts out of the "<deploy_id>-netapp-ontap-*" wildcard of the Trident IRSA policies,
# shows up as a Job that cannot start rather than as a plan error. These runs pin both.
#
# The read-only secret lives in its own resources (aws_secretsmanager_secret.netapp_readonly and
# its siblings), not in aws_secretsmanager_secret.netapp. An instance added to that one defers the
# read of data.aws_secretsmanager_secret_version.netapp_creds to apply time, because the data
# source depends on terraform_data.wait_for_secrets, and that plans an update of fsx_admin_password
# on every existing filesystem. A mocked plan has no existing state to show that, so these runs
# pin the structure that avoids it: which keys each resource holds.
#
# plan only, and credential free by design: mock_provider only. Applying would run the local-exec
# provisioners of terraform_data (they call the aws CLI), so nothing here applies. A secret's
# name is configuration, not a computed value, so it is known at plan time and needs no mocking.

mock_provider "aws" {
  mock_data "aws_partition" {
    defaults = {
      partition  = "aws"
      dns_suffix = "amazonaws.com"
    }
  }

  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "123456789012"
      arn        = "arn:aws:iam::123456789012:user/test"
    }
  }

  mock_data "aws_elb_service_account" {
    defaults = {
      arn = "arn:aws:iam::797873946194:root"
    }
  }

  # An IAM policy document's `json` has to parse, so the generated random string will not do.
  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }

  # What a secret's version reads back, so the jsondecode of the filesystem's password has
  # something to decode.
  mock_data "aws_secretsmanager_secret_version" {
    defaults = {
      secret_string = "{\"username\":\"fsxadmin\",\"password\":\"Password1234567\"}"
    }
  }
}

mock_provider "random" {}
mock_provider "null" {}

variables {
  deploy_id         = "test-deploy"
  region            = "us-west-2"
  use_fips_endpoint = false

  kms_info = {
    key_id  = "key-id"
    key_arn = "arn:aws:kms:us-west-2:123456789012:key/key-id"
    enabled = false
  }

  network_info = {
    vpc_id = "vpc-0123456789abcdef0"
    subnets = {
      private = [
        { name = "private-a", subnet_id = "subnet-0000000000000000a", az = "us-west-2a", az_id = "usw2-az1" },
        { name = "private-b", subnet_id = "subnet-0000000000000000b", az = "us-west-2b", az_id = "usw2-az2" },
      ]
    }
  }

  # The infra module's own defaults, written out because this variable is not defaulted here.
  storage = {
    filesystem_type = "netapp"
    netapp = {
      migrate_from_efs = {
        enabled  = false
        datasync = { enabled = false }
      }
      deployment_type                   = "SINGLE_AZ_1"
      storage_capacity                  = 1024
      throughput_capacity               = 128
      automatic_backup_retention_days   = 90
      daily_automatic_backup_start_time = "00:00"
      storage_capacity_autosizing = {
        enabled                    = false
        threshold                  = 70
        percent_capacity_increase  = 30
        notification_email_address = ""
      }
      volume = {
        create                     = true
        name_suffix                = "domino_shared_storage"
        storage_efficiency_enabled = true
        junction_path              = "/domino"
        size_in_megabytes          = 1048576
      }
      additional  = {}
      active      = "base"
      retire_base = false
    }
    s3                   = { create = false }
    ecr                  = { create = false }
    enable_remote_backup = false
    costs_enabled        = false
    workspace_audit      = { enabled = false, events_bucket_name = "", events_archive_bucket_name = "" }
  }
}

run "base_filesystem_has_filesystem_svm_and_readonly_secrets" {
  command = plan

  assert {
    condition     = toset(keys(aws_secretsmanager_secret.netapp)) == toset(["filesystem", "svm"])
    error_message = "aws_secretsmanager_secret.netapp should hold only the filesystem and svm secrets: an instance added there defers the netapp_creds read and plans an fsx_admin_password update on every existing filesystem."
  }

  assert {
    condition     = toset(keys(aws_secretsmanager_secret.netapp_readonly)) == toset(["readonly"])
    error_message = "The base filesystem should have exactly one read-only secret, in its own resource."
  }

  assert {
    condition     = aws_secretsmanager_secret.netapp_readonly["readonly"].name == "test-deploy-netapp-ontap-readonly"
    error_message = "The read-only secret should be named <deploy_id>-netapp-ontap-readonly, inside the Trident IRSA wildcard."
  }

  assert {
    condition     = toset(keys(random_password.netapp)) == toset(["filesystem", "svm"]) && toset(keys(random_password.netapp_readonly)) == toset(["readonly"])
    error_message = "Every secret should have its own generated password, the read-only one in its own resource."
  }

  assert {
    condition = (
      toset(keys(aws_secretsmanager_secret_version.netapp)) == toset(["filesystem", "svm"])
      && toset(keys(aws_secretsmanager_secret_version.netapp_readonly)) == toset(["readonly"])
    )
    error_message = "Every secret should have a version holding its login, the read-only one in its own resource."
  }

  # The read-only secret is never read back in Terraform, so it must not join the wait: the wait
  # is what the netapp_creds read depends on.
  assert {
    condition     = toset(keys(terraform_data.wait_for_secrets)) == toset(["filesystem", "svm"])
    error_message = "terraform_data.wait_for_secrets should cover only the secrets Terraform reads back."
  }

  assert {
    condition     = toset(keys(terraform_data.secrets_cleanup)) == toset(["filesystem", "svm", "readonly"])
    error_message = "Every secret, the read-only one included, should have its leftovers cleaned up before it is created."
  }
}

# The "readonly" kind must not be spelled in a way that contains another secret's name, because
# terraform_data.wait_for_secrets matches a name as a substring of the listing. "svm-readonly"
# would contain "svm".
run "no_secret_name_contains_another_secrets_name" {
  command = plan

  variables {
    storage = {
      filesystem_type = "netapp"
      netapp = {
        migrate_from_efs            = { enabled = false, datasync = { enabled = false } }
        deployment_type             = "SINGLE_AZ_1"
        storage_capacity            = 1024
        throughput_capacity         = 128
        storage_capacity_autosizing = { enabled = false, threshold = 70, percent_capacity_increase = 30, notification_email_address = "" }
        volume                      = { create = true, name_suffix = "domino_shared_storage", storage_efficiency_enabled = true, junction_path = "/domino", size_in_megabytes = 1048576 }
        additional = {
          "1" = {
            description                       = ""
            deployment_type                   = "SINGLE_AZ_1"
            storage_capacity                  = 1024
            throughput_capacity               = 128
            automatic_backup_retention_days   = 90
            daily_automatic_backup_start_time = "00:00"
            subnet_index                      = 0
            peering                           = false
            storage_capacity_autosizing       = { enabled = false, threshold = 70, percent_capacity_increase = 30, notification_email_address = "" }
            volume                            = { create = false, name_suffix = "domino_shared_storage", junction_path = "/domino", size_in_megabytes = 1048576 }
          }
        }
        active      = "base"
        retire_base = false
      }
      s3                   = { create = false }
      ecr                  = { create = false }
      enable_remote_backup = false
      costs_enabled        = false
      workspace_audit      = { enabled = false, events_bucket_name = "", events_archive_bucket_name = "" }
    }
  }

  # Across both resources: the clash to guard is "svm" against "svm-readonly", and those live in
  # different resources. The count keeps the check from passing on an empty list.
  assert {
    condition = length(concat(
      [for s in aws_secretsmanager_secret.netapp : s.name],
      [for s in aws_secretsmanager_secret.netapp_readonly : s.name],
    )) == 6
    error_message = "The base and the additional filesystem should have six secrets between them."
  }

  assert {
    condition = alltrue(flatten([
      for a in concat(
        [for s in aws_secretsmanager_secret.netapp : s.name],
        [for s in aws_secretsmanager_secret.netapp_readonly : s.name],
        ) : [
        for b in concat(
          [for s in aws_secretsmanager_secret.netapp : s.name],
          [for s in aws_secretsmanager_secret.netapp_readonly : s.name],
        ) : a == b || !strcontains(b, a)
      ]
    ]))
    error_message = "A secret's name must not contain another secret's name: wait_for_secrets matches names as substrings."
  }
}

run "additional_filesystem_has_its_own_three_secrets" {
  command = plan

  variables {
    storage = {
      filesystem_type = "netapp"
      netapp = {
        migrate_from_efs            = { enabled = false, datasync = { enabled = false } }
        deployment_type             = "SINGLE_AZ_1"
        storage_capacity            = 1024
        throughput_capacity         = 128
        storage_capacity_autosizing = { enabled = false, threshold = 70, percent_capacity_increase = 30, notification_email_address = "" }
        volume                      = { create = true, name_suffix = "domino_shared_storage", storage_efficiency_enabled = true, junction_path = "/domino", size_in_megabytes = 1048576 }
        additional = {
          "1" = {
            description                       = ""
            deployment_type                   = "SINGLE_AZ_1"
            storage_capacity                  = 1024
            throughput_capacity               = 128
            automatic_backup_retention_days   = 90
            daily_automatic_backup_start_time = "00:00"
            subnet_index                      = 0
            peering                           = false
            storage_capacity_autosizing       = { enabled = false, threshold = 70, percent_capacity_increase = 30, notification_email_address = "" }
            volume                            = { create = false, name_suffix = "domino_shared_storage", junction_path = "/domino", size_in_megabytes = 1048576 }
          }
        }
        active      = "base"
        retire_base = false
      }
      s3                   = { create = false }
      ecr                  = { create = false }
      enable_remote_backup = false
      costs_enabled        = false
      workspace_audit      = { enabled = false, events_bucket_name = "", events_archive_bucket_name = "" }
    }
  }

  assert {
    condition = toset(keys(aws_secretsmanager_secret.netapp)) == toset([
      "filesystem", "svm",
      "1-filesystem", "1-svm",
    ])
    error_message = "The base filesystem and the additional filesystem '1' should each have a filesystem and an svm secret in aws_secretsmanager_secret.netapp."
  }

  assert {
    condition     = toset(keys(aws_secretsmanager_secret.netapp_readonly)) == toset(["readonly", "1-readonly"])
    error_message = "The base filesystem and the additional filesystem '1' should each have a read-only secret, in its own resource."
  }

  assert {
    condition     = aws_secretsmanager_secret.netapp_readonly["1-readonly"].name == "test-deploy-netapp-ontap-1-readonly"
    error_message = "The additional filesystem's read-only secret should be named <deploy_id>-netapp-ontap-<key>-readonly."
  }
}

# Once the base filesystem is retired its three secrets go with it, and the replacement's remain.
run "retiring_the_base_filesystem_removes_only_its_secrets" {
  command = plan

  variables {
    storage = {
      filesystem_type = "netapp"
      netapp = {
        migrate_from_efs            = { enabled = false, datasync = { enabled = false } }
        deployment_type             = "SINGLE_AZ_1"
        storage_capacity            = 1024
        throughput_capacity         = 128
        storage_capacity_autosizing = { enabled = false, threshold = 70, percent_capacity_increase = 30, notification_email_address = "" }
        volume                      = { create = true, name_suffix = "domino_shared_storage", storage_efficiency_enabled = true, junction_path = "/domino", size_in_megabytes = 1048576 }
        additional = {
          "1" = {
            description                       = ""
            deployment_type                   = "SINGLE_AZ_1"
            storage_capacity                  = 1024
            throughput_capacity               = 128
            automatic_backup_retention_days   = 90
            daily_automatic_backup_start_time = "00:00"
            subnet_index                      = 0
            peering                           = false
            storage_capacity_autosizing       = { enabled = false, threshold = 70, percent_capacity_increase = 30, notification_email_address = "" }
            volume                            = { create = false, name_suffix = "domino_shared_storage", junction_path = "/domino", size_in_megabytes = 1048576 }
          }
        }
        active      = "1"
        retire_base = true
      }
      s3                   = { create = false }
      ecr                  = { create = false }
      enable_remote_backup = false
      costs_enabled        = false
      workspace_audit      = { enabled = false, events_bucket_name = "", events_archive_bucket_name = "" }
    }
  }

  assert {
    condition = (
      toset(keys(aws_secretsmanager_secret.netapp)) == toset(["1-filesystem", "1-svm"])
      && toset(keys(aws_secretsmanager_secret.netapp_readonly)) == toset(["1-readonly"])
    )
    error_message = "With the base filesystem retired only the additional filesystem's three secrets should remain."
  }
}
