-- AQS Hire: job Lori Vendor dengan lebih dari satu lori sewa -> satu DO bagi setiap lori
-- Lori sewa pertama = DO utama (data->'do'); lori sewa kedua dan seterusnya = data->'doX'->'V:<no. lori>'.
-- Job hanya "Selesai" (melalui pautan PIC / vendor) bila SEMUA DO sudah ditandatangani.
-- Jalankan selepas 017 dan 018. Selamat dijalankan semula. Tampal semua sekali.

create or replace function public.job_do_complete(nd jsonb) returns boolean language sql immutable as $$
  with v as (
    select upper(btrim(regexp_replace(coalesce(ln->>'vPlate',''), '\s+', ' ', 'g'))) p, ord
    from jsonb_array_elements(case when jsonb_typeof(nd->'lines') = 'array' then nd->'lines' else '[]'::jsonb end) with ordinality t(ln, ord)
    where ln->>'assetId' = 'VENDOR' and btrim(coalesce(ln->>'vPlate','')) <> ''),
  f as (select p from v order by ord limit 1)
  select coalesce(nd->'do'->>'status','') = 'signed'
    and not exists (
      select 1 from jsonb_array_elements_text(case when jsonb_typeof(nd->'driverIds') = 'array' then nd->'driverIds' else '[]'::jsonb end) x
      where x <> '' and x <> coalesce(nd->>'driverId','') and coalesce(nd->'doX'->x->>'status','') <> 'signed')
    and not exists (
      select 1 from v
      where not (coalesce(nd->>'fleet','') = 'vendor' and v.p = (select p from f))
        and coalesce(nd->'doX'->('V:' || v.p)->>'status','') <> 'signed')
$$;

create or replace function public.job_done_guard() returns trigger language plpgsql as $$
begin
  if coalesce(new.updated_by,'') not in ('vendor-link','pic-link') then return new; end if;
  if public.job_do_complete(new.data) then
    if coalesce(new.data->>'status','') <> 'done' then
      new.data := new.data || jsonb_build_object('status','done','endDate', coalesce(nullif(new.data->>'endDate',''), to_char(now() at time zone 'Asia/Kuala_Lumpur','YYYY-MM-DD')));
    end if;
  elsif coalesce(new.data->>'status','') = 'done' and coalesce(old.data->>'status','') <> 'done' then
    new.data := new.data || jsonb_build_object('status', coalesce(nullif(old.data->>'status',''),'ongoing'))
      || case when coalesce(old.data->>'endDate','') = '' then jsonb_build_object('endDate','') else jsonb_build_object('endDate', old.data->>'endDate') end;
  end if;
  return new;
end $$;

drop trigger if exists job_done_guard on public.jobs;
create trigger job_done_guard before update on public.jobs for each row execute function public.job_done_guard();
