output "info" {
  description = <<EOF
    efs = {
      access_point      = EFS access point.
      file_system       = EFS file_system.
      security_group_id = EFS security group id.
    }
    netapp = The FSxN filesystem serving the cluster, selected by storage.netapp.active: svm
             (name, management_ip, nfs_ip, creds_secret_arn, readonly_creds_secret_arn),
             root_volume_name, filesystem (id, security_group_id, management_ip,
             creds_secret_arn) and volume (name). root_volume_name is the SVM's root
             volume as FSx creates it, which the volume importer needs and cannot derive from
             the deployment name once more than one SVM exists. svm.creds_secret_arn is the SVM's
             vsadmin login, filesystem.creds_secret_arn is the filesystem's fsxadmin login (the
             only one that can create an ONTAP account), and svm.readonly_creds_secret_arn holds
             the password of the read-only domino-ontap-ro login, which this module generates and
             stores but does not create on the SVM. Null when netapp is not deployed.
    netapp_additional = The same description, keyed by storage.netapp.additional key, for every
                        additional filesystem including the active one. Empty when none are
                        declared.
    netapp_base = The base FSxN filesystem, in the same shape, regardless of what
                  storage.netapp.active selects. For consumers that need reachability to a
                  filesystem rather than the one Trident is pointed at -- node security group
                  access has to exist for every filesystem that exists, not just the active one.
                  Null when netapp is not deployed, and once storage.netapp.retire_base has
                  destroyed the base filesystem.
    s3 = {
      buckets        = "S3 buckets name and arn"
      iam_policy_arn = S3 IAM Policy ARN.
    }
    ecr = {
      container_registry = ECR base registry URL. Grab the base AWS account ECR URL and add the deploy_id. Domino will append /environment and /model.
      iam_policy_arn     = ECR IAM Policy ARN.
      calico_image_registry = Image registry for Calico. Will be a pull through cache for Quay.io unless in GovCloud, China, or have FIPS enabled.
    }
  EOF
  value = {
    efs = var.storage.filesystem_type == "efs" || var.storage.netapp.migrate_from_efs.enabled ? {
      access_point      = aws_efs_access_point.eks[0]
      file_system       = aws_efs_file_system.eks[0]
      security_group_id = aws_security_group.efs[0].id
    } : null
    netapp            = local.deploy_netapp ? local.netapp_info : null
    netapp_additional = local.netapp_additional_info
    netapp_base       = local.deploy_netapp ? local.netapp_base_info : null
    s3 = {
      buckets = { for k, b in local.s3_buckets : k => {
        "bucket_name"               = b.bucket_name,
        "arn"                       = b.arn
        "domain_name"               = b.domain_name
        "regional_domain_name"      = b.regional_domain_name
        "fips_regional_domain_name" = b.fips_regional_domain_name
        }
      }
      iam_policy_arn = aws_iam_policy.s3.arn
    }
    ecr = local.create_ecr ? {
      container_registry    = join("/", concat(slice(split("/", aws_ecr_repository.this["environment"].repository_url), 0, 1), [var.deploy_id]))
      iam_policy_arn        = aws_iam_policy.ecr[0].arn
      calico_image_registry = local.supports_pull_through_cache ? "${data.aws_caller_identity.this.id}.dkr.ecr.${var.region}.amazonaws.com/${aws_ecr_pull_through_cache_rule.quay[0].ecr_repository_prefix}" : "quay.io"
    } : null
  }
}
