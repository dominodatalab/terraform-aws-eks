## Used to overwrite the `eks` variable passed through the `infra` outputs.

variable "eks" {
  description = <<EOF
    run_k8s_setup = Toggle to run the k8s setup.
    service_ipv4_cidr = CIDR for EKS cluster kubernetes_network_config.
    creation_role_name = Name of the role to import.
    k8s_version = EKS cluster k8s version.
    kube_scheduler_scoring_strategy = EKS kube-scheduler scoring strategy. Accepts MostAllocated or LeastAllocated. When unset, defaults to MostAllocated with Karpenter enabled and otherwise leaves the cluster's current scheduler configuration untouched. A strategy already applied stays until LeastAllocated is set explicitly.
    kubeconfig = {
      extra_args = Optional extra args when generating kubeconfig.
      path       = Fully qualified path name to write the kubeconfig file.
    }
    public_access = {
      enabled = Enable EKS API public endpoint.
      cidrs   = List of CIDR ranges permitted for accessing the EKS public endpoint.
    }
    Custom role maps for aws auth configmap
    custom_role_maps = {
      rolearn  = string
      username = string
      groups   = list(string)
    }
    master_role_names  = IAM role names to be added as masters in eks.
    cluster_addons     = EKS cluster addons. Adding metrics-server replaces the metrics-server Helm release; set metrics_server.install to false in the agent config.
    vpc_cni            = Configuration for AWS VPC CNI
    ssm_log_group_name = CloudWatch log group to send the SSM session logs to.
    identity_providers = Configuration for IDP(Identity Provider).
    oidc_provider = Configuration for OIDC provider.
  }
  EOF

  type = object({
    run_k8s_setup                   = optional(bool)
    service_ipv4_cidr               = optional(string)
    creation_role_name              = optional(string, null)
    k8s_version                     = optional(string)
    kube_scheduler_scoring_strategy = optional(string)
    kubeconfig = optional(object({
      extra_args = optional(string)
      path       = optional(string)
    }), {})
    public_access = optional(object({
      enabled = optional(bool)
      cidrs   = optional(list(string))
    }), {})
    custom_role_maps = optional(list(object({
      rolearn  = string
      username = string
      groups   = list(string)
    })))
    master_role_names  = optional(list(string))
    cluster_addons     = optional(list(string))
    ssm_log_group_name = optional(string)
    vpc_cni = optional(object({
      prefix_delegation = optional(bool)
      annotate_pod_ip   = optional(bool)
    }))
    identity_providers = optional(list(object({
      client_id                     = string
      groups_claim                  = optional(string)
      groups_prefix                 = optional(string)
      identity_provider_config_name = string
      issuer_url                    = optional(string)
      required_claims               = optional(map(string))
      username_claim                = optional(string)
      username_prefix               = optional(string)
    })))
    oidc_provider = optional(object({
      create = optional(bool, true)
      oidc = optional(object({
        id              = optional(string, null)
        arn             = optional(string, null)
        url             = optional(string, null)
        thumbprint_list = optional(list(string), null)
      }), null)
    }), {})
  })

  default = {}
}

variable "kms_info" {
  description = <<EOF
    Overrides the KMS key information. Meant for migrated configurations.
    {
      key_id  = KMS key id.
      key_arn = KMS key arn.
      enabled = KMS key is enabled.
    }
  EOF
  type = object({
    key_id  = string
    key_arn = string
    enabled = bool
  })
  default = null
}

variable "irsa_policies" {
  description = "Mappings for custom IRSA configurations."
  type = list(object({
    name                = string
    namespace           = string
    serviceaccount_name = string
    policy              = string #json
    pod_identity        = optional(bool, false)
  }))

  default = []
}

variable "filetask_objectstore" {
  description = <<EOF
    S3 Files dataset storage for Domino's s3-native filetask dataset tasks.

    `buckets` declares buckets that already exist and is used only to scope IAM -- nothing here
    creates a bucket, a file system, or a mount target. Each entry is:
      name        = bucket backing an S3 File System.
      prefix      = key prefix the file system is scoped to, omitted for a whole-bucket one.
      kms_key_arn = required only for an SSE-KMS bucket; must be a regional key ARN.

    `file_system_ids` scopes the s3files grant to named file systems. Omitted, the grant covers
    every file system in the account and region.
  EOF

  type = object({
    enabled             = optional(bool, false)
    namespace           = optional(string, "domino-compute")
    serviceaccount_name = optional(string, "domino-filetask-objectstore")
    file_system_ids     = optional(list(string), [])
    buckets = optional(list(object({
      name        = string
      prefix      = optional(string)
      kms_key_arn = optional(string)
    })), [])
  })

  default  = {}
  nullable = false
}

variable "filetask_archive" {
  description = <<EOF
    S3 archive storage for Domino's archive filetask types (validate-archive-s3, archive-s3,
    restore-s3).

    `buckets` declares buckets that already exist and is used only to scope IAM -- nothing here
    creates a bucket. Each entry is:
      name        = bucket holding archive repositories.
      prefix      = key prefix the archive pods may use, omitted for the whole bucket.
      kms_key_arn = required only for an SSE-KMS bucket; must be a regional key ARN.
  EOF

  type = object({
    enabled             = optional(bool, false)
    namespace           = optional(string, "domino-compute")
    serviceaccount_name = optional(string, "domino-filetask-archive")
    buckets = optional(list(object({
      name        = string
      prefix      = optional(string)
      kms_key_arn = optional(string)
    })), [])
  })

  default  = {}
  nullable = false
}

variable "irsa_external_dns" {
  description = <<EOF
    Config to enable irsa for external-dns
    use_cluster_oidc_idp = Toogle to set the oidc idp connector in the trust policy.
    Set to `true` if the cluster and the hosted zone are in different aws accounts.
    `rm_role_policy` used to facilitate the cleanup if a node attached policy was used previously.
  EOF

  type = object({
    enabled              = optional(bool, false)
    hosted_zone_name     = optional(string, null)
    hosted_zone_private  = optional(string, false)
    namespace            = optional(string, "domino-platform")
    serviceaccount_name  = optional(string, "external-dns")
    use_cluster_oidc_idp = optional(bool, true)
    rm_role_policy = optional(object({
      remove           = optional(bool, false)
      detach_from_role = optional(bool, false)
      policy_name      = optional(string, "")
    }), {})
  })

  default = {}
}

variable "use_fips_endpoint" {
  description = "Use aws FIPS endpoints"
  type        = bool
  default     = false
}

variable "external_deployments_operator" {
  description = "Config to create IRSA role for the external deployments operator."

  type = object({
    enabled                         = optional(bool, false)
    namespace                       = optional(string, "domino-compute")
    operator_service_account_name   = optional(string, "pham-juno-operator")
    operator_role_suffix            = optional(string, "external-deployments-operator")
    repository_suffix               = optional(string, "external-deployments")
    bucket_suffix                   = optional(string, "external-deployments")
    enable_assume_any_external_role = optional(bool, true)
    enable_in_account_deployments   = optional(bool, true)
  })

  default = {}
}

variable "flyte" {
  description = "Config to provision the flyte infrastructure."

  type = object({
    enabled                   = optional(bool, false)
    force_destroy_on_deletion = optional(bool, true)
    platform_namespace        = optional(string, "domino-platform")
    compute_namespace         = optional(string, "domino-compute")

  })
  default = {}
}

variable "karpenter" {
  description = <<EOF
    karpenter = {
      enabled = Toggle installation of Karpenter.
      namespace = Namespace to install Karpenter.
      version = Configure the version for Karpenter.
      delete_instances_on_destroy = Toggle to delete Karpenter instances on destroy.
      vm_memory_overhead_percent  = Configure the vm memory overhead percent for Karpenter, represented in decimal form (%/100), i.e 7.5% = 0.075.
    }
  EOF
  type = object({
    enabled                     = optional(bool, false)
    delete_instances_on_destroy = optional(bool, true)
    namespace                   = optional(string, "karpenter")
    version                     = optional(string, "1.14.3")
    vm_memory_overhead_percent  = optional(string, "0.075")
    #https://karpenter.sh/docs/upgrading/compatibility/#compatibility-matrix
    #https://github.com/aws/karpenter-provider-aws/releases
  })

  default = {}
}


variable "calico" {
  description = <<EOF
    calico = {
      enabled = Install Calico (policy-only, on top of the AWS VPC CNI). Set to false when another policy engine (for example Cilium in aws-cni chaining mode) is managed outside this module. Existing Calico installs are not removed; setting this to false only stops this module from installing or upgrading Calico.
      version = Configure the version for Calico
      image_registry = Configure the image registry for Calico
      node_selector = Configure the node selector for Calico control plane components
    }
  EOF

  type = object({
    enabled        = optional(bool, true)
    image_registry = optional(string, "quay.io")
    version        = optional(string, "v3.32.3")
    node_selector = optional(object({
      key   = optional(string, "dominodatalab.com/calico-controlplane")
      value = optional(string, "true")
    }), null)
  })

  default = {}
}
