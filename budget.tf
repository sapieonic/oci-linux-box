# Emails you if the account ever spends real money, e.g. after someone
# creates a second VM that goes past the Always Free allowance.
resource "oci_budget_budget" "guard" {
  count = var.budget_alert_email == "" ? 0 : 1

  compartment_id = var.tenancy_ocid
  display_name   = "free-tier-guard"
  description    = "Alert when actual spend goes above zero-ish."
  amount         = var.budget_amount
  reset_period   = "MONTHLY"
  target_type    = "COMPARTMENT"
  targets        = [var.tenancy_ocid]
}

resource "oci_budget_alert_rule" "guard" {
  count = var.budget_alert_email == "" ? 0 : 1

  budget_id      = oci_budget_budget.guard[0].id
  display_name   = "spend-reached-budget"
  type           = "ACTUAL"
  threshold      = 100
  threshold_type = "PERCENTAGE"
  recipients     = var.budget_alert_email
  message        = "Your OCI account has started spending money. Check Billing > Cost Analysis for what is not Always Free."
}
