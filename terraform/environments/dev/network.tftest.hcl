mock_provider "aws" {}
run "network_layout" {
  command = plan
  module { source = "../../modules/network" }
  variables {
    prefix = "test-alumni"
    cidr   = "10.173.0.0/16"
  }
  assert {
    condition     = length(output.details.subnets) == 6 && alltrue([for k, n in { public_a = 1, public_b = 2, app_a = 11, app_b = 12, db_a = 21, db_b = 22 } : output.details.subnets[k].cidr == "10.173.${n}.0/24" && output.details.subnets[k].zone == "us-east-1${substr(k, -1, 1)}"])
    error_message = "Wrong subnet layout"
  }
}
