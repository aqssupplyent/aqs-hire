-- AQS Hire: No. Job untuk job yang dihantar oleh pemandu ikut format syarikat (AQS/MM-YY/0001, AK12/MM-YY/0001)
-- Pemandu hanya nampak job sendiri, jadi nombor terakhir dikira di pelayan.
-- Jalankan sekali. Selamat dijalankan semula. Tampal semua sekali.
create or replace function public.job_no_max(p_org text, p_prefix text) returns int
language sql stable security definer set search_path = public as $$
  select case when not public.is_member(p_org) then 0 else coalesce(max(nullif(substring(data->>'no' from length(p_prefix) + 1), '')::int), 0) end
  from public.jobs
  where org = p_org and data->>'no' like p_prefix || '%' and substring(data->>'no' from length(p_prefix) + 1) ~ '^\d+$'
$$;
revoke all on function public.job_no_max(text, text) from public;
grant execute on function public.job_no_max(text, text) to authenticated;
