# Replace ACCOUNT_ID with the value printed by the bootstrap stack (output state_bucket).
bucket         = "xelta-tfstate-ACCOUNT_ID"
key            = "prod/terraform.tfstate"
region         = "ap-south-1"
dynamodb_table = "xelta-tfstate-lock"
encrypt        = true
