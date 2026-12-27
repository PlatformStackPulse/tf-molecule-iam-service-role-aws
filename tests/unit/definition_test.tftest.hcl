# Unit tests for the typed `definition` input: mocked provider, plan only.
# Run with: terraform test -test-directory=tests/unit
#
# These check the trust and permissions documents the molecule writes, which are
# fully known at plan time.

mock_provider "aws" {}

override_module {
  target = module.role
  outputs = {
    enabled        = true
    role_arn       = "arn:aws:iam::123456789012:role/eg-test-thing"
    role_name      = "eg-test-thing"
    role_id        = "AROAEXAMPLEID123456"
    role_unique_id = "AROAEXAMPLEID123456"
  }
}

override_module {
  target = module.policy
  outputs = {
    enabled     = true
    policy_arn  = "arn:aws:iam::123456789012:policy/eg-test-thing"
    policy_name = "eg-test-thing"
    policy_id   = "ANPAEXAMPLEID123456"
  }
}

variables {
  namespace = "eg"
  stage     = "test"
  name      = "thing"

  federation_account_id = "111111111111"
}

run "service_trust_and_permissions" {
  command = plan

  variables {
    definition = {
      service = "lambda"
      grants  = [{ actions = ["s3:GetObject"], resources = ["arn:aws:s3:::example/*"] }]
    }
  }

  assert {
    condition = jsondecode(local.trust_policy).Statement == [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "lambda.amazonaws.com" }
    }]
    error_message = "A service role should trust only its own service."
  }

  assert {
    condition = jsondecode(local.permissions_policy).Statement == [{
      Effect   = "Allow"
      Action   = ["s3:GetObject"]
      Resource = ["arn:aws:s3:::example/*"]
    }]
    error_message = "Each grant should become one Allow statement."
  }

  assert {
    condition     = length(module.instance_profile) == 0
    error_message = "Only EC2 roles should get an instance profile."
  }
}

run "ec2_gets_an_instance_profile" {
  command = plan

  variables {
    definition = {
      service = "ec2"
      grants  = [{ actions = ["s3:GetObject"], resources = ["arn:aws:s3:::example/*"] }]
    }
  }

  assert {
    condition     = length(module.instance_profile) == 1
    error_message = "An EC2 role needs an instance profile."
  }
}

run "oidc_trust_checks_audience_and_subject" {
  command = plan

  variables {
    definition = {
      oidc = {
        issuer   = "token.actions.githubusercontent.com"
        audience = "sts.amazonaws.com"
        subjects = ["repo:example-org/releases:ref:refs/heads/main"]
      }
      grants = [{ actions = ["s3:GetObject"], resources = ["arn:aws:s3:::example/*"] }]
    }
  }

  assert {
    condition = jsondecode(local.trust_policy).Statement == [{
      Effect    = "Allow"
      Action    = "sts:AssumeRoleWithWebIdentity"
      Principal = { Federated = "arn:aws:iam::111111111111:oidc-provider/token.actions.githubusercontent.com" }
      Condition = { StringEquals = {
        "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
        "token.actions.githubusercontent.com:sub" = ["repo:example-org/releases:ref:refs/heads/main"]
      } }
    }]
    error_message = "OIDC trust should match the registered provider, audience and exact subject."
  }
}

run "saml_trust_checks_audience" {
  command = plan

  variables {
    definition = {
      saml   = { provider = "CorporateSSO", audience = "https://signin.aws.amazon.com/saml" }
      grants = [{ actions = ["s3:GetObject"], resources = ["arn:aws:s3:::example/*"] }]
    }
  }

  assert {
    condition = jsondecode(local.trust_policy).Statement == [{
      Effect    = "Allow"
      Action    = "sts:AssumeRoleWithSAML"
      Principal = { Federated = "arn:aws:iam::111111111111:saml-provider/CorporateSSO" }
      Condition = { StringEquals = { "SAML:aud" = "https://signin.aws.amazon.com/saml" } }
    }]
    error_message = "SAML trust should match the registered provider and the AWS sign-in audience."
  }
}

run "cross_account_trust_checks_external_id" {
  command = plan

  variables {
    definition = {
      principals  = ["arn:aws:iam::333333333333:role/AuditCollector"]
      external_id = "example-audit-tenant"
      grants      = [{ actions = ["s3:GetObject"], resources = ["arn:aws:s3:::example/*"] }]
    }
  }

  assert {
    condition = jsondecode(local.trust_policy).Statement == [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { AWS = ["arn:aws:iam::333333333333:role/AuditCollector"] }
      Condition = { StringEquals = { "sts:ExternalId" = "example-audit-tenant" } }
    }]
    error_message = "Cross-account trust should name the caller and check the external ID."
  }
}

run "rejects_two_trust_sources" {
  command = plan

  variables {
    definition = {
      service    = "lambda"
      principals = ["333333333333"]
      grants     = [{ actions = ["s3:GetObject"], resources = ["arn:aws:s3:::example/*"] }]
    }
  }

  expect_failures = [var.definition]
}

run "rejects_wildcard_oidc_subject" {
  command = plan

  variables {
    definition = {
      oidc = {
        issuer   = "token.actions.githubusercontent.com"
        audience = "sts.amazonaws.com"
        subjects = ["repo:example-org/*"]
      }
      grants = [{ actions = ["s3:GetObject"], resources = ["arn:aws:s3:::example/*"] }]
    }
  }

  expect_failures = [var.definition]
}

run "rejects_wildcard_principal" {
  command = plan

  variables {
    definition = {
      principals = ["*"]
      grants     = [{ actions = ["s3:GetObject"], resources = ["arn:aws:s3:::example/*"] }]
    }
  }

  expect_failures = [var.definition]
}

run "rejects_definition_with_raw_policy" {
  command = plan

  variables {
    policy = "{}"
    definition = {
      service = "lambda"
      grants  = [{ actions = ["s3:GetObject"], resources = ["arn:aws:s3:::example/*"] }]
    }
  }

  expect_failures = [var.definition]
}
