-- Seed 01 - demo users and test documents (IDs start with DEMO / DTEST so they are easy to delete)
begin;

insert into public.users
    (user_id, name, organization_id, department, role, email, status, authority_level)
values
    ('DEMO005', 'Demo Finance Manager',   'ORG001', 'Finance',    'Finance Manager',  'financemgr@demo.com', 'Active', 4),
    ('DEMO006', 'Demo HR Manager',        'ORG001', 'HR',         'HR Manager',       'hr@demo.com',         'Active', 3),
    ('DEMO007', 'Demo IT Administrator',  'ORG001', 'IT',         'IT Administrator', 'itadmin@demo.com',    'Active', 4),
    ('DEMO008', 'Demo Legal Advisor',     'ORG001', 'Legal',      'Legal Advisor',    'legal@demo.com',      'Active', 3),
    ('DEMO009', 'Demo Operations Head',   'ORG001', 'Operations', 'Operations Head',  'ops@demo.com',        'Active', 4),
    ('DEMO010', 'Demo Tax Consultant',    'ORG001', 'Tax',        'Tax Consultant',   'tax@demo.com',        'Active', 3)
on conflict do nothing;

insert into public.documents
    (document_id, organization_id, document_name, document_type, subtype, issue_date,
     filing_period, expiry_date, renewal_required, authority, owner_user_id, classification, status)
values
    ('DTEST002','ORG001','TEST_GSTCert_Public.pdf',       'GST Certificate','Registration','2025-04-01',null,       null,        false,'GST Portal',           'DEMO001','Public',      'Active'),
    ('DTEST003','ORG001','TEST_GSTCert_Internal.pdf',     'GST Certificate','Amendment',   '2025-06-10',null,       null,        false,'GST Portal',           'DEMO003','Internal',    'Active'),
    ('DTEST004','ORG001','TEST_GSTR1_Sept2026.pdf',       'GST Return',     'GSTR-1',      '2026-10-10','September 2026',null,   false,'GST Portal',           'DEMO003','Internal',    'Filed'),
    ('DTEST005','ORG001','TEST_GSTR3B_July2025.pdf',      'GST Return',     'GSTR-3B',     '2025-08-18','July 2025',null,        false,'GST Portal',           'DEMO002','Public',      'Filed'),
    ('DTEST006','ORG001','TEST_License_Conf.pdf',         'License',        'Trade License','2025-01-15',null,      '2027-01-14',true, 'Municipal Corporation','DEMO002','Confidential','Active'),
    ('DTEST007','ORG001','TEST_License_Internal.pdf',     'License',        'Shop License','2024-03-01',null,       '2026-02-28',true, 'Labour Department',   'DEMO001','Internal',    'Expired'),
    ('DTEST008','ORG001','TEST_Certificate_Conf.pdf',     'Certificate',    'ISO',         '2025-05-20',null,       '2028-05-19',false,'ISO Body',            'DEMO001','Confidential','Active'),
    ('DTEST009','ORG001','TEST_Certificate_Public.pdf',   'Certificate',    'Incorporation','2020-02-02',null,      null,        false,'MCA',                 'DEMO003','Public',      'Active'),
    ('DTEST010','ORG001','TEST_AuditEvidence_Conf.pdf',   'Audit Evidence', 'Audit Notice','2026-03-05','NA',       null,        false,'Department of Revenue','DEMO004','Confidential','Pending Review'),
    ('DTEST011','ORG001','TEST_AuditEvidence_Internal.pdf','Audit Evidence','Working Paper','2026-04-12','NA',      null,        false,'Internal Audit',       'DEMO003','Internal',    'Active'),
    ('DTEST012','ORG088','TEST088_GSTR3B_Aug2026.pdf',    'GST Return',     'GSTR-3B',     '2026-09-20','August 2026',null,      false,'GST Portal',           'U041',   'Confidential','Filed'),
    ('DTEST013','ORG088','TEST088_License_Internal.pdf',  'License',        'Trade License','2025-02-01',null,      '2027-01-31',true, 'Municipal Corporation','U088',   'Internal',    'Active'),
    ('DTEST014','ORG088','TEST088_Certificate_Public.pdf','Certificate',    'ISO',         '2025-07-07',null,       '2028-07-06',false,'ISO Body',            'U097',   'Public',      'Active')
on conflict do nothing;

commit;
