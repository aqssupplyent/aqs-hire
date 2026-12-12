-- AQS Hire: pautan DO untuk pemandu lori sewa (baris LORI SEWA dalam job lori sendiri)
-- do_links.slot = 'V:<no. lori sewa>' -> DO disimpan di data->'doX'->slot
-- Jalankan selepas 015 dan 017. Selamat dijalankan semula. Tampal satu bahagian setiap kali.

-- Bahagian 1: lajur slot pada pautan vendor
alter table public.do_links add column if not exists slot text;

-- Bahagian 2: baca job dalam pautan (ikut slot lori sewa jika ada)
create or replace function public.vendor_jobs(p_token text) returns jsonb language plpgsql security definer set search_path = public as $$
declare l public.do_links%rowtype; c jsonb; ids text[]; arr jsonb := '[]'::jsonb; j record; cu jsonb; sl text; dd jsonb; vn text;
begin
  select * into l from public.do_links where token = p_token;
  if not found then return jsonb_build_object('error','not_found'); end if;
  if l.used_at is not null then return jsonb_build_object('error','used'); end if;
  if l.expires_at < now() then return jsonb_build_object('error','expired'); end if;
  ids := coalesce(l.job_ids, array[l.job_id]);
  sl := coalesce(l.slot, '');
  select data into c from public.config where org = l.org and id = 'company';
  for j in select id, data from public.jobs where org = l.org and id = any(ids) order by data->>'no' loop
    select data into cu from public.customers where org = l.org and id = j.data->>'customerId';
    if sl = '' then dd := j.data->'do'; vn := j.data->>'vendorName';
    else dd := j.data->'doX'->sl;
      select ln->>'vName' into vn from jsonb_array_elements(case when jsonb_typeof(j.data->'lines') = 'array' then j.data->'lines' else '[]'::jsonb end) ln
        where ln->>'assetId' = 'VENDOR' and 'V:' || upper(btrim(regexp_replace(coalesce(ln->>'vPlate',''), '\s+', ' ', 'g'))) = sl limit 1;
    end if;
    arr := arr || jsonb_build_array(jsonb_build_object('id', j.id, 'slot', sl,
      'done', coalesce(dd->>'status','') = 'signed', 'doNo', dd->>'no',
      'job', jsonb_build_object('no',j.data->>'no','site',j.data->>'site','po',j.data->>'po','pickup',j.data->>'pickup','dropoff',j.data->>'dropoff','load',j.data->>'load','time',j.data->>'time','supervisor',j.data->>'supervisor','startDate',j.data->>'startDate','customerId',j.data->>'customerId','vehicle',j.data->>'vehicle',
        'vendorName', vn,
        'vendorPlate', case when sl = '' then j.data->>'vendorPlate' else substr(sl, 3) end,
        'vendorDriver', case when sl = '' then j.data->>'vendorDriver' else '' end,
        'lines',j.data->'lines','status',j.data->>'status'),
      'customer', jsonb_build_object('name',cu->>'name','address',cu->>'address')));
  end loop;
  return jsonb_build_object('org', l.org, 'jobs', arr,
    'company', jsonb_build_object('name',c->>'name','regNo',c->>'regNo','address',c->>'address','phone',c->>'phone','email',c->>'email','logo',c->>'logo','doRemarks',c->>'doRemarks','doPad',c->'doPad','doNext',c->'doNext','invTemplate',c->>'invTemplate'));
end $$;
revoke all on function public.vendor_jobs(text) from public;
grant execute on function public.vendor_jobs(text) to anon, authenticated;

-- Bahagian 3: pemandu hantar DO (lori sewa -> doX[slot]; job Selesai bila semua DO lengkap)
create or replace function public.vendor_submit_job_do(p_token text, p_job_id text, p_do jsonb) returns jsonb language plpgsql security definer set search_path = public as $$
declare l public.do_links%rowtype; c jsonb; ids text[]; mx int; pad int; no text; rec jsonb; sl text; nd jsonb; alldone boolean;
begin
  select * into l from public.do_links where token = p_token for update;
  if not found then return jsonb_build_object('error','not_found'); end if;
  if l.used_at is not null then return jsonb_build_object('error','used'); end if;
  if l.expires_at < now() then return jsonb_build_object('error','expired'); end if;
  ids := coalesce(l.job_ids, array[l.job_id]);
  if not (p_job_id = any(ids)) then return jsonb_build_object('error','not_found'); end if;
  sl := coalesce(l.slot, '');
  if exists (select 1 from public.jobs where org = l.org and id = p_job_id and coalesce((case when sl = '' then data->'do' else data->'doX'->sl end)->>'status','') = 'signed') then return jsonb_build_object('error','already'); end if;
  if coalesce(p_do->'receiver'->>'name','') = '' or coalesce(p_do->'receiver'->>'sig','') = '' or coalesce(p_do->'issuer'->>'sig','') = '' then return jsonb_build_object('error','incomplete'); end if;
  if length(p_do::text) > 400000 then return jsonb_build_object('error','too_large'); end if;
  select data into c from public.config where org = l.org and id = 'company';
  mx := greatest(coalesce(nullif(c->>'doNext','')::int, case when l.org = 'aqs' then 20164 else 1 end) - 1, public.do_max(l.org));
  pad := coalesce(nullif(c->>'doPad','')::int, 0);
  no := (mx + 1)::text;
  if length(no) < pad then no := lpad(no, pad, '0'); end if;
  rec := p_do || jsonb_build_object('no', no, 'status', 'signed', 'submittedAt', now(), 'via', 'vendor_link');
  if sl = '' then
    update public.jobs set data = data || jsonb_build_object('do', rec, 'status', 'done', 'endDate', coalesce(nullif(data->>'endDate',''), rec->>'date'),
        'log', coalesce(data->'log','[]'::jsonb) || jsonb_build_array(jsonb_build_object('t', now(), 'by', 'Vendor: ' || coalesce(p_do->'issuer'->>'name',''), 'msg', 'DO ' || no || ' ditandatangani oleh ' || (p_do->'receiver'->>'name') || ' (pautan vendor)'))),
      updated_at = now(), updated_by = 'vendor-link'
    where org = l.org and id = p_job_id;
    if not exists (select 1 from public.jobs where org = l.org and id = any(ids) and coalesce(data->'do'->>'status','') <> 'signed') then
      update public.do_links set used_at = now() where token = p_token;
    end if;
  else
    select data into nd from public.jobs where org = l.org and id = p_job_id for update;
    nd := nd || jsonb_build_object('doX', coalesce(nd->'doX','{}'::jsonb) || jsonb_build_object(sl, rec), 'doDraftX', coalesce(nd->'doDraftX','{}'::jsonb) - sl,
      'log', coalesce(nd->'log','[]'::jsonb) || jsonb_build_array(jsonb_build_object('t', now(), 'by', 'Pemandu sewa: ' || coalesce(p_do->'issuer'->>'name',''), 'msg', 'DO ' || no || ' (' || substr(sl, 3) || ') ditandatangani oleh ' || (p_do->'receiver'->>'name') || ' (pautan pemandu sewa)')));
    alldone := coalesce(nd->'do'->>'status','') = 'signed' and not exists (
      select 1 from jsonb_array_elements_text(case when jsonb_typeof(nd->'driverIds') = 'array' then nd->'driverIds' else '[]'::jsonb end) x
      where x <> '' and x <> coalesce(nd->>'driverId','') and coalesce(nd->'doX'->x->>'status','') <> 'signed')
      and not exists (
      select 1 from jsonb_array_elements(case when jsonb_typeof(nd->'lines') = 'array' then nd->'lines' else '[]'::jsonb end) ln
      where coalesce(nd->>'fleet','') <> 'vendor' and ln->>'assetId' = 'VENDOR' and btrim(coalesce(ln->>'vPlate','')) <> ''
        and coalesce(nd->'doX'->('V:' || upper(btrim(regexp_replace(ln->>'vPlate', '\s+', ' ', 'g'))))->>'status','') <> 'signed');
    if alldone then nd := nd || jsonb_build_object('status', 'done', 'endDate', coalesce(nullif(nd->>'endDate',''), rec->>'date')); end if;
    update public.jobs set data = nd, updated_at = now(), updated_by = 'vendor-link' where org = l.org and id = p_job_id;
    update public.do_links set used_at = now() where token = p_token;
  end if;
  return jsonb_build_object('ok', true, 'no', no);
end $$;
revoke all on function public.vendor_submit_job_do(text, text, jsonb) from public;
grant execute on function public.vendor_submit_job_do(text, text, jsonb) to anon, authenticated;
