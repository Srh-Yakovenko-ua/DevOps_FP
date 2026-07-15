# Remote state stored in S3, with a DynamoDB table used for state locking.
#
# This is a PARTIAL backend configuration on purpose. Nothing account-specific
# is written here, because none of it can be:
#
#   * the bucket name is derived from the AWS account id (see locals.tf), so it
#     differs for every person who deploys this;
#   * the region, the lock table name and the state key all follow variables
#     the caller may change (aws_region, lock_table_name, project).
#
# A backend block cannot read variables - Terraform configures the backend
# before it evaluates anything else - so the values are supplied at init time
# with -backend-config instead. `make bootstrap` / `make init` build those flags
# from the same values they pass to Terraform, which keeps the two in step and
# keeps this project deployable into any account without editing a single file.
#
# Initializing by hand, without the Makefile:
#
#   terraform init \
#     -backend-config="bucket=devops-fp-tfstate-$(aws sts get-caller-identity --query Account --output text)" \
#     -backend-config="key=devops-fp/terraform.tfstate" \
#     -backend-config="region=us-west-2" \
#     -backend-config="dynamodb_table=terraform-locks"
terraform {
  backend "s3" {
    encrypt = true
  }
}
