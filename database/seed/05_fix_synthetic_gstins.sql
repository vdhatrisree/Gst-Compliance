-- Seed 05 - Update synthetic test GSTINs to valid base-36 checksums
begin;

update public.organizations
set gstin = '29ABCDE1234F1ZW'
where gstin = '29ABCDE1234F1Z5';

update public.gst_compliance
set gstin = '29ABCDE1234F1ZW'
where gstin = '29ABCDE1234F1Z5';

update public.gst_compliance
set gstin = '27PQRSX5678L1ZW'
where gstin = '27PQRSX5678L1Z2';

commit;

