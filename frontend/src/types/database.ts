export interface Organization {
  organization_id: string;
  organization_name: string;
  business_type: string;
  state: string;
  industry: string;
  gstin: string;
  registered_date: string;
  status: string;
}

export interface UserProfile {
  user_id: string;
  name: string;
  organization_id: string;
  department: string;
  role: string;
  email: string;
  status: string;
  authority_level: number;
  auth_user_id: string | null;
}

export interface RolePermission {
  role: string;
  action: string;
  allowed: boolean;
}

export interface DocumentRow {
  document_id: string;
  organization_id: string;
  document_name: string;
  document_type: string;
  subtype: string;
  issue_date: string;
  filing_period: string | null;
  expiry_date: string | null;
  renewal_required: boolean;
  authority: string;
  owner_user_id: string;
  classification: string;
  status: string;
  storage_path: string | null;
  file_hash: string | null;
  file_size: number | null;
  mime_type: string | null;
  encryption_scheme?: string | null;
  wrapped_dek?: Record<string, unknown> | null;
  policy_expr?: string | null;
  key_epoch?: number | null;
  ciphertext_hash?: string | null;
}

export interface LicenseRow {
  license_id: string;
  organization_id: string;
  license_type: string;
  license_number: string;
  issuing_authority: string;
  issue_date: string;
  expiry_date: string;
  renewal_required: boolean;
  renewal_period: string | null;
  grace_period: number | null;
  responsible_user: string;
  status: string;
  document_id: string;
}

export interface GstComplianceRow {
  gst_record_id: string;
  organization_id: string;
  gstin: string;
  return_type: string;
  financial_year: string;
  tax_period: string;
  due_date: string;
  filing_date: string | null;
  filing_status: string;
  taxable_value: number;
  cgst: number;
  sgst: number;
  igst: number;
  total_tax: number;
  document_id: string;
}

export interface RenewalRow {
  renewal_id: string;
  document_id: string;
  organization_id: string;
  compliance_type: string;
  expiry_date: string;
  reminder_1_days: number;
  reminder_2_days: number;
  reminder_3_days: number;
  grace_period: number;
  responsible_user: string;
  approval_status: string;
  renewal_status: string;
  escalation_level: number;
}

export interface NotificationRow {
  notification_id: string;
  renewal_id: string;
  recipient_user_id: string;
  alert_type: string;
  generated_at: string;
  sent_at: string | null;
  read_at: string | null;
  channel: string;
  status: string;
  escalation_level: number;
  retry_count?: number;
  max_retries?: number;
  next_retry_at?: string | null;
  last_error?: string | null;
  provider_message_id?: string | null;
}


export interface AccessDecision {
  allowed: boolean;
  reason_code: string;
  reason_text: string;
  matched_rule_id: string | null;
  layer: string;
  context?: {
    aal?: string;
    client_ip?: string;
    evaluated_at?: string;
  };
}

export interface ExtractionResultRow {
  extraction_id: string;
  document_id: string;
  organization_id: string;
  extracted_json: {
    gstin: string;
    return_type: string;
    tax_period: string;
    taxable_value: number;
    cgst: number;
    sgst: number;
    igst: number;
    total_tax: number;
    filing_date: string;
  };
  confidence: number;
  validation_flags: string[];
  status: 'pending_review' | 'confirmed' | 'rejected';
  reviewed_by: string | null;
  reviewed_at: string | null;
  gst_record_id: string | null;
  created_at: string;
}
