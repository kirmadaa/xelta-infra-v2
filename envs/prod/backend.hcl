# The bucket is passed at init time (it contains the AWS account ID):
#   -backend-config=bucket=xelta-tfstate-<ACCOUNT_ID>
# CI and the Makefile do this automatically.
key          = "prod/terraform.tfstate"
region       = "ap-south-1"
encrypt      = true
use_lockfile = true
