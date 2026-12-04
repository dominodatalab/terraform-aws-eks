mock_provider "aws" {
  mock_data "aws_default_tags" {
    defaults = {
      tags = {}
    }
  }

  # The default node groups' launch templates check that each instance type supports their architecture.
  mock_data "aws_ec2_instance_type" {
    defaults = {
      supported_architectures = ["x86_64"]
      gpus                    = []
      neuron_devices          = []
    }
  }

  # aws_eks_addon validates addon_version as a version string.
  mock_data "aws_eks_addon_version" {
    defaults = {
      version = "v1.0.0-eksbuild.1"
    }
  }
}

variables {
  region = "us-west-2"

  ssh_key = {
    path          = "/dev/null"
    key_pair_name = "test-key"
  }

  kms_info = {
    key_id  = "00000000-0000-0000-0000-000000000000"
    key_arn = "arn:aws:kms:us-west-2:123456789012:key/00000000-0000-0000-0000-000000000000"
    enabled = true
  }

  network_info = {
    vpc_id = "vpc-00000000000000001"
    subnets = {
      public = [
        { name = "public-0", subnet_id = "subnet-00000000000000010", az = "us-west-2a", az_id = "usw2-az1" },
      ]
      private = [
        { name = "private-0", subnet_id = "subnet-00000000000000020", az = "us-west-2a", az_id = "usw2-az1" },
      ]
      pod = []
    }
  }

  eks_info = {
    k8s_pre_setup_sh_file = "/nonexistent/k8s-pre-setup.sh"
    cluster = {
      specs = {
        name     = "test-cluster"
        endpoint = "https://example.eks.amazonaws.com"
        kubernetes_network_config = {
          elastic_load_balancing = { enabled = false }
          ip_family              = "ipv4"
          service_ipv4_cidr      = "172.20.0.0/16"
          service_ipv6_cidr      = ""
        }
        certificate_authority = []
      }
      version           = "1.36"
      arn               = "arn:aws:eks:us-west-2:123456789012:cluster/test-cluster"
      security_group_id = "sg-00000000000000001"
      endpoint          = "https://example.eks.amazonaws.com"
      roles             = [{ name = "test-cluster", arn = "arn:aws:iam::123456789012:role/test-cluster" }]
      custom_roles      = []
      oidc = {
        arn = "arn:aws:iam::123456789012:oidc-provider/oidc.eks.us-west-2.amazonaws.com/id/TEST"
        url = "https://oidc.eks.us-west-2.amazonaws.com/id/TEST"
      }
    }
    nodes = {
      security_group_id = "sg-00000000000000002"
      roles             = [{ name = "test-nodes", arn = "arn:aws:iam::123456789012:role/test-nodes" }]
    }
    kubeconfig = {
      path       = "/dev/null"
      extra_args = ""
    }
  }
}

run "default_addons_exclude_metrics_server" {
  command = plan

  assert {
    condition     = !contains(keys(aws_eks_addon.pre_compute_addons), "metrics-server") && !contains(keys(aws_eks_addon.post_compute_addons), "metrics-server")
    error_message = "metrics-server is opt-in: the default cluster add-ons must not install it."
  }
}

run "metrics_server_is_created_after_nodes" {
  command = plan

  variables {
    eks_info = merge(var.eks_info, {
      cluster = merge(var.eks_info.cluster, {
        addons = ["kube-proxy", "coredns", "vpc-cni", "eks-pod-identity-agent", "metrics-server"]
      })
    })
  }

  assert {
    condition     = contains(keys(aws_eks_addon.post_compute_addons), "metrics-server")
    error_message = "metrics-server must wait for the node groups: its pods need nodes before the add-on goes ACTIVE."
  }

  assert {
    condition     = !contains(keys(aws_eks_addon.pre_compute_addons), "metrics-server")
    error_message = "metrics-server must not be created before the node groups."
  }

  assert {
    condition     = jsondecode(aws_eks_addon.post_compute_addons["metrics-server"].configuration_values).containerPort == 4443
    error_message = "metrics-server must listen on 4443, the port the node security group opens to the cluster API (ingress_cluster_4443)."
  }

  assert {
    condition     = jsondecode(aws_eks_addon.post_compute_addons["metrics-server"].configuration_values).nodeSelector == { "dominodatalab.com/calico-controlplane" = "true" }
    error_message = "metrics-server must select calico-controlplane nodes, which exist on both platform and karpenter node groups."
  }
}
