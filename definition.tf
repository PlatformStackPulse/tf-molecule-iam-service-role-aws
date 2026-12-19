variable "definition" {
  description = "Role intent with one trust source and a list of Allow grants. Alternatively supply both JSON policies."
  type = object({
    service     = optional(string)
    oidc        = optional(object({ issuer = string, audience = string, subjects = list(string) }))
    saml        = optional(object({ provider = string, audience = string }))
    principals  = optional(list(string))
    external_id = optional(string)
    grants      = list(object({ actions = list(string), resources = list(string) }))
  })
  default = null

  validation {
    condition = var.definition == null ? (
      var.assume_role_policy != null && var.policy != null
    ) : var.assume_role_policy == null && var.policy == null
    error_message = "Supply either a definition or both assume_role_policy and policy."
  }

  validation {
    condition = var.definition == null ? true : (
      length([for present in [
        var.definition.service != null, var.definition.oidc != null,
        var.definition.saml != null, var.definition.principals != null
      ] : present if present]) == 1 &&
      (var.definition.service == null ? true : contains(["ec2", "lambda", "ecs-tasks"], var.definition.service)) &&
      length(var.definition.grants) > 0 && alltrue([for grant in var.definition.grants :
        length(grant.actions) > 0 && length(grant.resources) > 0
      ])
    )
    error_message = "Choose one trust source and provide at least one grant with actions and resources."
  }

  validation {
    condition = try(var.definition.oidc, null) == null ? true : (
      can(regex("^[a-z0-9-]+([.][a-z0-9-]+)+(/[A-Za-z0-9._-]+)*$", var.definition.oidc.issuer)) &&
      length(trimspace(var.definition.oidc.audience)) > 0 && length(var.definition.oidc.subjects) > 0 &&
      alltrue([for subject in var.definition.oidc.subjects : can(regex("^[^*?[:space:]]+$", subject))])
    )
    error_message = "OIDC requires an IAM issuer hostname/path, audience and exact subjects."
  }

  validation {
    condition = try(var.definition.saml, null) == null ? true : (
      can(regex("^[A-Za-z0-9._-]{1,128}$", var.definition.saml.provider)) &&
      can(regex("^https://([a-z0-9-]+[.])?signin[.]aws[.]amazon[.]com/saml(/acs/[a-zA-Z0-9-]+)?$", var.definition.saml.audience))
    )
    error_message = "Supply a registered SAML provider name and an AWS sign-in audience."
  }

  validation {
    condition = try(var.definition.principals, null) == null ? try(var.definition.external_id, null) == null : (
      length(var.definition.principals) > 0 && alltrue([for p in var.definition.principals :
        can(regex("^([0-9]{12}|arn:aws:iam::[0-9]{12}:(root|(user|role)/[A-Za-z0-9+=,.@_/-]+))$", p))
      ]) && (var.definition.external_id == null ? true : length(var.definition.external_id) <= 1224 && can(regex("^[A-Za-z0-9_+=,.@:/-]{2,}$", var.definition.external_id)))
    )
    error_message = "Use explicit AWS principals. An external ID applies only to delegated access."
  }
}

variable "federation_account_id" {
  description = "Account containing the registered identity provider for an OIDC or SAML definition."
  type        = string
  default     = null
  validation {
    condition = (try(var.definition.oidc, null) == null && try(var.definition.saml, null) == null
    ) || can(regex("^[0-9]{12}$", var.federation_account_id))
    error_message = "A federated definition needs its 12-digit provider account ID."
  }
}

locals {
  service = try(var.definition.service, null)
  oidc    = try(var.definition.oidc, null)
  saml    = try(var.definition.saml, null)

  trust_policy = var.definition == null ? var.assume_role_policy : jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      [for service in local.service[*] : {
        Effect    = "Allow"
        Action    = "sts:AssumeRole"
        Principal = { Service = "${service}.amazonaws.com" }
      }],
      [for oidc in local.oidc[*] : {
        Effect    = "Allow"
        Action    = "sts:AssumeRoleWithWebIdentity"
        Principal = { Federated = "arn:aws:iam::${var.federation_account_id}:oidc-provider/${oidc.issuer}" }
        Condition = { StringEquals = {
          "${oidc.issuer}:aud" = oidc.audience
          "${oidc.issuer}:sub" = oidc.subjects
        } }
      }],
      [for saml in local.saml[*] : {
        Effect    = "Allow"
        Action    = "sts:AssumeRoleWithSAML"
        Principal = { Federated = "arn:aws:iam::${var.federation_account_id}:saml-provider/${saml.provider}" }
        Condition = { StringEquals = { "SAML:aud" = saml.audience } }
      }],
      [for role in var.definition[*] : merge({
        Effect    = "Allow"
        Action    = "sts:AssumeRole"
        Principal = { AWS = role.principals }
      }, role.external_id == null ? {} : { Condition = { StringEquals = { "sts:ExternalId" = role.external_id } } }) if role.principals != null]
    )
  })

  permissions_policy = var.definition == null ? var.policy : jsonencode({
    Version   = "2012-10-17"
    Statement = [for grant in var.definition.grants : { Effect = "Allow", Action = grant.actions, Resource = grant.resources }]
  })
  with_instance_profile = var.definition == null ? var.create_instance_profile : local.service == "ec2"
}
