-- Seed 03 - test rows for licenses, GST records, renewals, workflow events, notifications, audit logs
begin;

insert into public.licenses
    (license_id, organization_id, license_type, license_number, issuing_authority, issue_date,
     expiry_date, renewal_required, renewal_period, grace_period, responsible_user, status, document_id)
values
 ('LTEST001','ORG001','Trade License','TESTLIC-001','Municipal Corporation','2025-01-15','2027-01-14',true,'Annual',30,'DEMO002','Active','DTEST006'),
 ('LTEST002','ORG001','Shop License', 'TESTLIC-002','Labour Department',    '2024-03-01','2026-02-28',true,'Annual',15,'DEMO001','Expired','DTEST007'),
 ('LTEST003','ORG088','Trade License','TESTLIC-003','Municipal Corporation','2025-02-01','2027-01-31',true,'Annual',30,'U088',   'Active','DTEST013')
on conflict do nothing;

insert into public.gst_compliance
    (gst_record_id, organization_id, gstin, return_type, financial_year, tax_period, due_date,
     filing_date, filing_status, taxable_value, cgst, sgst, igst, total_tax, document_id)
values
 ('GTEST001','ORG001','29ABCDE1234F1Z5','GSTR-1', '2026-27','September 2026','2026-10-11','2026-10-10','Filed',100000,9000,9000,0,18000,'DTEST004'),
 ('GTEST002','ORG001','29ABCDE1234F1Z5','GSTR-3B','2025-26','July 2025',     '2025-08-20','2025-08-18','Filed',200000,18000,18000,0,36000,'DTEST005'),
 ('GTEST003','ORG088','27PQRSX5678L1Z2','GSTR-3B','2026-27','August 2026',   '2026-09-20','2026-09-20','Filed',150000,13500,13500,0,27000,'DTEST012')
on conflict do nothing;

insert into public.renewals
    (renewal_id, document_id, organization_id, compliance_type, expiry_date, grace_period,
     responsible_user, approval_status, renewal_status)
values
 ('RTEST001','DTEST006','ORG001','License Renewal','2027-01-14',30,'DEMO002','Pending','Not Started'),
 ('RTEST002','DTEST007','ORG001','License Renewal','2026-02-28',15,'DEMO001','In Review','Overdue'),
 ('RTEST003','DTEST013','ORG088','License Renewal','2027-01-31',30,'U088',   'Pending','Not Started')
on conflict do nothing;

insert into public.workflow_events
    (workflow_id, document_id, submitted_by, submitted_at, verified_by, verification_status, approved_at, comments)
values
 ('WTEST001','DTEST010','DEMO004', now(), null,     'Pending Review', null,  'Test event'),
 ('WTEST002','DTEST001','DEMO003', now(), 'DEMO002','Approved',        now(), 'Test event'),
 ('WTEST003','DTEST012','U041',    now(), null,     'Pending Review', null,  'Test event')
on conflict do nothing;

insert into public.notifications
    (notification_id, renewal_id, recipient_user_id, alert_type, generated_at, channel, status, escalation_level)
values
 ('NTEST001','RTEST001','DEMO002','Renewal Reminder', now(),'Email',  'Sent',0),
 ('NTEST002','RTEST001','DEMO003','Renewal Reminder', now(),'In-app', 'Pending',0),
 ('NTEST003','RTEST002','DEMO004','Overdue Alert',    now(),'SMS',    'Delivered',1),
 ('NTEST004','RTEST003','U088',   'Renewal Reminder', now(),'Email',  'Sent',0),
 ('NTEST005','RTEST003','U041',   'Renewal Reminder', now(),'In-app', 'Pending',0)
on conflict do nothing;

insert into public.audit_logs
    (log_id, "timestamp", user_id, organization_id, document_id, action, decision, reason, hash)
values
 ('ATEST001', now(), 'DEMO003','ORG001','DTEST004','READ','ALLOWED','Role permitted','testhash001'),
 ('ATEST002', now(), 'DEMO006','ORG001','DTEST006','READ','DENIED', 'ABAC deny rule','testhash002'),
 ('ATEST003', now(), 'U041',   'ORG088','DTEST012','READ','ALLOWED','Role permitted','testhash003')
on conflict do nothing;

commit;
