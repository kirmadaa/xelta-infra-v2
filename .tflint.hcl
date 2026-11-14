config {
  call_module_type = "local"
  force            = false
}

plugin "terraform" {
  enabled = true
  preset  = "all"
}

plugin "aws" {
  enabled = true
  version = "0.50.0"
  source  = "github.com/terraform-linters/tflint-ruleset-aws"
}

# Resource/variable names: snake_case everywhere.
rule "terraform_naming_convention" {
  enabled = true
  format  = "snake_case"
}

# Child modules inherit provider config from the root; they declare sources
# and minimum versions only (enforced by terraform_required_providers).
rule "terraform_module_version" {
  enabled = false # local modules only, no registry versions
}
