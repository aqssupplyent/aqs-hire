-- AQS Hire: resit bayaran pelanggan pada invois (folder docs/<org>/payments)
-- Admin sudah boleh tanpa SQL ini. SQL ini hanya untuk staf yang ada akses Invois
-- tetapi tiada akses Aset atau Kos. Selamat dijalankan semula.
drop policy if exists docs_pay_insert on storage.objects;
create policy docs_pay_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'docs' and split_part(name,'/',2) = 'payments' and public.has_perm(split_part(name,'/',1),'invois'));
drop policy if exists docs_pay_read on storage.objects;
create policy docs_pay_read on storage.objects for select to authenticated
  using (bucket_id = 'docs' and split_part(name,'/',2) = 'payments' and public.has_perm(split_part(name,'/',1),'invois'));
